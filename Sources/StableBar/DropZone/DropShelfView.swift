import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Runs single-item and batch shelf actions, tracking inline progress, selection, and inline text prompts.
@MainActor @Observable
final class DropShelfActionRunner {
    static var shared = DropShelfActionRunner()

    enum InlinePrompt: Equatable {
        case rename(UUID)
        case lockPDF(UUID)

        var itemID: UUID {
            switch self {
            case let .rename(id), let .lockPDF(id): id
            }
        }
    }

    private(set) var runningItems: [UUID: String] = [:]
    private(set) var batchStatus: String?
    var selectedIDs: Set<UUID> = []
    var isSelecting = false
    var prompt: InlinePrompt? {
        didSet {
            DropZone.shared.setShelfAcceptsKeyboard(prompt != nil)
        }
    }
    var dropTargeted = false

    private struct PendingBatch {
        let status: String
        let copyTextResult: Bool
        let files: [DropFileReference]
        let operation: @MainActor ([DropFileReference]) async throws -> ShelfActionOutput
    }

    @ObservationIgnored private var itemTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var itemTokens: [UUID: UUID] = [:]
    @ObservationIgnored private var batchTask: Task<Void, Never>?
    @ObservationIgnored private var batchToken: UUID?
    @ObservationIgnored private var activeBatchLabel: String?
    @ObservationIgnored private var batchQueue: [PendingBatch] = []

    func reset() {
        itemTasks.values.forEach { $0.cancel() }
        itemTasks = [:]
        itemTokens = [:]
        batchTask?.cancel()
        batchTask = nil
        batchToken = nil
        activeBatchLabel = nil
        batchQueue = []
        runningItems = [:]
        batchStatus = nil
        selectedIDs = []
        isSelecting = false
        prompt = nil
        dropTargeted = false
    }

    func pruneSelection(keeping validIDs: Set<UUID>) {
        for id in Array(itemTasks.keys) where !validIDs.contains(id) {
            cancel(itemID: id)
        }
        let filtered = selectedIDs.intersection(validIDs)
        if filtered != selectedIDs { selectedIDs = filtered }
        if validIDs.count < 2, selectedIDs.isEmpty, isSelecting {
            isSelecting = false
        }
        if let prompt, !validIDs.contains(prompt.itemID) {
            self.prompt = nil
        }
    }

    func toggleSelection(_ id: UUID) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
            isSelecting = true
        }
    }

    func toggleSelectMode(items: [ShelfItem]) {
        if isSelecting {
            isSelecting = false
            selectedIDs = []
        } else {
            isSelecting = true
            if selectedIDs.isEmpty, !items.isEmpty {
                selectedIDs = Set(items.map(\.id))
            }
        }
    }

    func cancel(itemID: UUID) {
        itemTasks[itemID]?.cancel()
        itemTasks.removeValue(forKey: itemID)
        itemTokens.removeValue(forKey: itemID)
        runningItems.removeValue(forKey: itemID)
    }

    func cancelBatch() {
        batchTask?.cancel()
        batchTask = nil
        batchToken = nil
        activeBatchLabel = nil
        batchQueue.removeAll()
        batchStatus = nil
    }

    /// Runs an action tied to one shelf item, showing progress on its row and reporting results or errors.
    func run(itemID: UUID, status: String, copyTextResult: Bool = false,
             operation: @escaping @MainActor () async throws -> ShelfActionOutput) {
        itemTasks[itemID]?.cancel()
        let token = UUID()
        itemTokens[itemID] = token
        runningItems[itemID] = status
        let bar = DropZone.shared.shelfToastBar
        itemTasks[itemID] = Task { @MainActor [weak self] in
            defer {
                if self?.itemTokens[itemID] == token {
                    self?.itemTasks.removeValue(forKey: itemID)
                    self?.itemTokens.removeValue(forKey: itemID)
                    self?.runningItems.removeValue(forKey: itemID)
                }
            }
            do {
                let output = try await operation()
                guard !Task.isCancelled, self?.itemTokens[itemID] == token else {
                    Self.discardOwnedFiles(output.ownedFiles)
                    return
                }
                self?.apply(output, copyTextResult: copyTextResult, bar: bar)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self?.itemTokens[itemID] == token else { return }
                NSSound.beep()
                let message = errorMessage(error)
                FileHandle.standardError.write(Data("Drop shelf action: \(message)\n".utf8))
                FeedbackToast.shared.show("Action failed", detail: message,
                                          symbol: "exclamationmark.triangle.fill", tone: .warning, duration: 2.8, bar: bar)
            }
        }
    }

    /// Runs a batch action over multiple shelf items, queueing behind any active batch so concurrent drops never
    /// silently discard in-progress work. `operation` gets references to `files`, to look up when their turn comes.
    func runBatch(status: String, files: [URL], copyTextResult: Bool = false,
                  operation: @escaping @MainActor ([DropFileReference]) async throws -> ShelfActionOutput) {
        let job = PendingBatch(status: status, copyTextResult: copyTextResult,
                               files: files.map(DropFileReference.init), operation: operation)
        if batchTask != nil {
            batchQueue.append(job)
            updateBatchStatus()
            return
        }
        startBatch(job)
    }

    /// Runs `perFile` over every URL, preserving partial successes when individual files fail and deleting partial
    /// owned files if the task is cancelled mid-loop. `keptTitle` counts the files whose original was kept.
    static func collectPerFile(
        _ files: [DropFileReference],
        toastTitle: (Int) -> String,
        keptTitle: (Int) -> String = { "\($0) unchanged" },
        toastSymbol: String,
        perFile: @escaping @MainActor (URL) async throws -> ShelfActionOutput
    ) async throws -> ShelfActionOutput {
        var outputs: [ShelfItem] = []
        var owned: Set<URL> = []
        var failures: [any Error] = []
        var kept: [ShelfActionOutput] = []
        for file in files {
            if Task.isCancelled {
                discardOwnedFiles(owned)
                throw CancellationError()
            }
            do {
                let res = try await perFile(try file.resolve())
                outputs.append(contentsOf: res.items)
                owned.formUnion(res.ownedFiles)
                if res.keptOriginal { kept.append(res) }
            } catch is CancellationError {
                discardOwnedFiles(owned)
                throw CancellationError()
            } catch {
                failures.append(error)
            }
        }
        if Task.isCancelled {
            discardOwnedFiles(owned)
            throw CancellationError()
        }
        if outputs.isEmpty, let failure = failures.first { throw failure }
        let made = outputs.count - kept.reduce(0) { $0 + $1.items.count }
        let onlyKept = made == 0 && kept.count == 1 ? kept[0] : nil
        let detail: String? = if let firstFailure = failures.first {
            "\(failures.count) failed: \(errorMessage(firstFailure))"
        } else if let onlyKept {
            onlyKept.toastDetail
        } else if made > 0, !kept.isEmpty {
            keptTitle(kept.count)
        } else {
            outputs.count == 1 ? outputs[0].detail : nil
        }
        let title = made == 0 && !kept.isEmpty ? onlyKept?.toastTitle ?? keptTitle(kept.count) : toastTitle(made)
        return ShelfActionOutput(items: outputs, ownedFiles: owned,
                                 toastTitle: title,
                                 toastDetail: detail,
                                 toastSymbol: toastSymbol)
    }

    private func startBatch(_ job: PendingBatch) {
        let token = UUID()
        batchToken = token
        activeBatchLabel = job.status
        updateBatchStatus()
        let bar = DropZone.shared.shelfToastBar
        batchTask = Task { @MainActor [weak self] in
            do {
                let output = try await job.operation(job.files)
                guard !Task.isCancelled, self?.batchToken == token else {
                    Self.discardOwnedFiles(output.ownedFiles)
                    self?.finishBatch(token: token)
                    return
                }
                self?.apply(output, copyTextResult: job.copyTextResult, bar: bar)
            } catch is CancellationError {
                self?.finishBatch(token: token)
                return
            } catch {
                if !Task.isCancelled, self?.batchToken == token {
                    NSSound.beep()
                    let message = errorMessage(error)
                    FileHandle.standardError.write(Data("Drop shelf batch: \(message)\n".utf8))
                    FeedbackToast.shared.show("Action failed", detail: message,
                                              symbol: "exclamationmark.triangle.fill", tone: .warning, duration: 2.8, bar: bar)
                }
            }
            self?.finishBatch(token: token)
        }
    }

    private func finishBatch(token: UUID) {
        guard batchToken == token else { return }
        batchTask = nil
        batchToken = nil
        activeBatchLabel = nil
        if !batchQueue.isEmpty {
            let next = batchQueue.removeFirst()
            startBatch(next)
        } else {
            batchStatus = nil
        }
    }

    private func updateBatchStatus() {
        guard let label = activeBatchLabel else {
            batchStatus = nil
            return
        }
        batchStatus = batchQueue.isEmpty ? label : "\(label) (+\(batchQueue.count) queued)"
    }

    static func discardOwnedFiles(_ urls: Set<URL>) {
        guard !urls.isEmpty else { return }
        Task.detached(priority: .utility) {
            for url in urls {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private func apply(_ output: ShelfActionOutput, copyTextResult: Bool, bar: NSWindow?) {
        if !output.items.isEmpty {
            DropShelfStore.shared.add(output.items, owned: output.ownedFiles)
            if copyTextResult, let firstText = output.items.first?.textValue {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(firstText, forType: .string)
            }
        }
        if let title = output.toastTitle {
            FeedbackToast.shared.show(title, detail: output.toastDetail, symbol: output.toastSymbol, tone: .positive, bar: bar)
        }
    }
}

/// The shelf's window, under its widget's pill or morphed in place from the drop zone.
final class DropShelfPanel: NSPanel {
    static let width: CGFloat = 356
    static let emptyHeight: CGFloat = 194
    static let maxHeight: CGFloat = 440
    static let rowHeight: CGFloat = 50

    /// Temporarily enabled while an inline Rename or Lock PDF field is active.
    var acceptsKeyboard = false

    static func size(itemCount: Int) -> CGSize {
        size(itemCount: itemCount, hasFooter: itemCount >= 2, hasUndo: false, hasPrompt: false)
    }

    static func size(itemCount: Int, hasFooter: Bool, hasUndo: Bool, hasPrompt: Bool) -> CGSize {
        let undoExtra: CGFloat = hasUndo ? 34 : 0
        let footerExtra: CGFloat = hasFooter ? 44 : 0
        let promptExtra: CGFloat = hasPrompt ? 42 : 0
        let height: CGFloat
        if itemCount == 0 {
            height = emptyHeight + undoExtra + footerExtra
        } else {
            let content = 43 + 16 + CGFloat(itemCount) * (rowHeight + 4) + undoExtra + footerExtra + promptExtra
            height = min(max(content, 128), maxHeight)
        }
        return CGSize(width: width, height: height)
    }

    init() {
        super.init(contentRect: NSRect(origin: .zero, size: Self.size(itemCount: 0)),
                   styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        contentView = DropShelfHostView()
    }

    override var canBecomeKey: Bool { acceptsKeyboard }
    override var canBecomeMain: Bool { false }

    // Allow the panel to reach the top edge of the screen so it fuses seamlessly with the notch.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// AppKit drop host wrapping `DropShelfView` so files, links, plain text and browser images can all be dropped directly
/// onto the open shelf while ignoring drags started from StableBar itself.
final class DropShelfHostView: NSView {
    init() {
        super.init(frame: .zero)
        registerForDraggedTypes(DropZone.pasteboardTypes)
        let host = NSHostingView(rootView: DropShelfView())
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        subviews.first?.frame = bounds
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard !DropShelfStore.shared.isMasked, DropZone.takes(sender) else {
            DropShelfActionRunner.shared.dropTargeted = false
            return []
        }
        DropShelfActionRunner.shared.dropTargeted = true
        return .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        DropShelfActionRunner.shared.dropTargeted = false
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        DropShelfActionRunner.shared.dropTargeted = false
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        DropShelfActionRunner.shared.dropTargeted = false
        guard !DropShelfStore.shared.isMasked, DropZone.takes(sender) else { return false }
        let payload = DropZone.payload(from: sender.draggingPasteboard)
        guard !payload.isEmpty else { return false }
        let bar = DropZone.shared.shelfToastBar
        Task { @MainActor in
            do {
                try await DropShelfStore.shared.add(payload)
            } catch {
                NSSound.beep()
                let message = errorMessage(error)
                FeedbackToast.shared.show("Drop failed", detail: message,
                                          symbol: "exclamationmark.triangle.fill", tone: .warning, duration: 2.8, bar: bar)
            }
        }
        return true
    }
}

/// The shelf's items: thumbnails, metadata, quick actions, multi-select, batch drag-out, paste, pin, and undo.
struct DropShelfView: View {
    private var shelf: DropShelfStore { .shared }
    private var zone: DropZone { .shared }
    private var runner: DropShelfActionRunner { .shared }
    private var metadata: DropShelfMetadataCache { .shared }
    @State private var hoveredID: UUID?
    @State private var copiedID: UUID?
    @State private var promptInput = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.offscreenSnapshot) private var offscreen

    private var activeBatchItems: [ShelfItem] {
        if !runner.selectedIDs.isEmpty {
            return shelf.items.filter { runner.selectedIDs.contains($0.id) }
        }
        return shelf.items
    }

    private var showsFooter: Bool {
        shelf.items.count >= 2 || !runner.selectedIDs.isEmpty || runner.batchStatus != nil
    }

    var body: some View {
        let size = DropShelfPanel.size(itemCount: shelf.items.count,
                                       hasFooter: showsFooter,
                                       hasUndo: shelf.undoState != nil,
                                       hasPrompt: runner.prompt != nil)
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().opacity(0.45)
            if let undo = shelf.undoState {
                undoBar(undo)
                Divider().opacity(0.35)
            }
            if shelf.items.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(shelf.items) { item in
                            VStack(spacing: 4) {
                                row(item)
                                if let prompt = runner.prompt, prompt.itemID == item.id {
                                    inlinePromptView(prompt, for: item)
                                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                                }
                            }
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                        }
                    }
                    .padding(8)
                }
                .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.22), value: shelf.items)
            }
            if showsFooter {
                Divider().opacity(0.45)
                footerBar
            }
        }
        .frame(width: size.width, height: size.height)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .pixelBorder(runner.dropTargeted ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.14))
        )
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.18), value: runner.dropTargeted)
        .onChange(of: shelf.items) { _, items in
            runner.pruneSelection(keeping: Set(items.map(\.id)))
            zone.refreshShelfPanelSize()
        }
        .onChange(of: shelf.undoState) { _, _ in zone.refreshShelfPanelSize() }
        .onChange(of: runner.prompt) { _, _ in zone.refreshShelfPanelSize() }
        .onChange(of: runner.selectedIDs) { _, _ in zone.refreshShelfPanelSize() }
        .onChange(of: runner.batchStatus) { _, _ in zone.refreshShelfPanelSize() }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            Text("Shelf").font(.headline)
            if !shelf.items.isEmpty {
                Text("\(shelf.items.count)")
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
            }
            Spacer()
            headerIconButton(symbol: "doc.on.clipboard", help: "Paste from clipboard") {
                pasteClipboard()
            }
            if shelf.items.count >= 2 {
                headerIconButton(symbol: runner.isSelecting ? "checklist.checked" : "checklist",
                                 active: runner.isSelecting,
                                 help: runner.isSelecting ? "Done selecting" : "Select multiple items") {
                    withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.18)) {
                        runner.toggleSelectMode(items: shelf.items)
                    }
                }
            }
            if zone.showsTuckButton {
                headerIconButton(symbol: zone.shelfAtBottom ? "chevron.down" : "chevron.up",
                                 help: "Tuck to bar edge") {
                    zone.closeShelf()
                }
            }
            let onlyPinned = !shelf.items.isEmpty && !shelf.hasUnpinnedItems
            Button(onlyPinned ? "Clear Pinned" : "Clear") {
                let clearPinned = onlyPinned || NSEvent.modifierFlags.contains(.option)
                withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.22)) {
                    shelf.clear(includePinned: clearPinned, allowUndo: true)
                }
            }
            .disabled(shelf.items.isEmpty)
            .help(onlyPinned
                  ? "Clear pinned items"
                  : (shelf.items.contains(where: \.isPinned)
                     ? "Clear unpinned items (Option-click to clear pinned too)"
                     : "Clear shelf"))
        }
        .padding(.horizontal, 12)
        .frame(height: 42)
    }

    private func headerIconButton(symbol: String, active: Bool = false, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(active ? Color.accentColor : .secondary)
                .frame(width: 24, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(active ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06))
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func undoBar(_ undo: DropShelfStore.UndoState) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.uturn.backward.circle.fill")
                .font(.system(size: 12.5))
                .foregroundStyle(Color.accentColor)
            Text(undo.label)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Button("Undo") {
                withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.2)) {
                    shelf.undo()
                }
            }
            .buttonStyle(.plain)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(Color.accentColor)
            Button {
                withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.16)) {
                    shelf.commitUndo()
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(.horizontal, 12)
        .frame(height: 33)
        .background(Color.accentColor.opacity(0.07))
    }

    // MARK: Empty state

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: runner.dropTargeted ? "tray.and.arrow.down.fill" : "tray.and.arrow.down")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(runner.dropTargeted ? Color.accentColor : .secondary)
                .scaleEffect(runner.dropTargeted && !reduceMotion ? 1.12 : 1)
            Text(runner.dropTargeted ? "Drop to add to Shelf" : "Drop files, images, links or text here — or paste from clipboard.")
                .font(.callout)
                .foregroundStyle(runner.dropTargeted ? .primary : .secondary)
                .multilineTextAlignment(.center)
            Button {
                pasteClipboard()
            } label: {
                Label("Paste from Clipboard", systemImage: "doc.on.clipboard")
                    .font(.system(size: 11.5, weight: .medium))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.primary.opacity(0.07)))
            }
            .buttonStyle(.plain)
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(runner.dropTargeted ? Color.accentColor.opacity(0.1) : Color.primary.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(runner.dropTargeted ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.12),
                        style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
        )
        .padding(12)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.2), value: runner.dropTargeted)
    }

    // MARK: Row

    private func row(_ item: ShelfItem) -> some View {
        let hovered = hoveredID == item.id
        let copied = copiedID == item.id
        let selected = runner.selectedIDs.contains(item.id)
        let status = runner.runningItems[item.id]
        let fileInfo = item.fileURL.flatMap { metadata.info(for: $0) }
        let dragItems = selected && runner.selectedIDs.count > 1 ? activeBatchItems : [item]

        return HStack(spacing: 8) {
            if runner.isSelecting {
                Button {
                    withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.16)) {
                        runner.toggleSelection(item.id)
                    }
                } label: {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 14))
                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
            }

            thumbnail(for: item, fileInfo: fileInfo)
                .onTapGesture {
                    if let url = item.fileURL {
                        zone.toggleQuickLook(for: url)
                    }
                }
                .help(item.fileURL != nil ? "Quick Look" : item.title)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(item.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(item.textValue != nil ? .tail : .middle)
                    if let badge = item.badge {
                        badgePill(badge)
                    }
                }
                if let status {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text(status)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } else if let subtitle = subtitle(for: item, fileInfo: fileInfo) {
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .overlay {
                ShelfNativeDragSource(items: dragItems, onTap: {
                    if runner.isSelecting || NSEvent.modifierFlags.contains(.command) {
                        withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.16)) {
                            runner.toggleSelection(item.id)
                        }
                    }
                }) { dragged in
                    handleDragCompleted(dragged)
                }
            }

            if status != nil {
                Button {
                    runner.cancel(itemID: item.id)
                } label: {
                    Image(systemName: "xmark.circle")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Cancel")
            } else {
                HStack(spacing: 5) {
                    if hovered, let quick = primaryQuickAction(for: item) {
                        Button(action: quick.action) {
                            Image(systemName: quick.symbol)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 22, height: 22)
                                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.accentColor.opacity(0.14)))
                        }
                        .buttonStyle(.plain)
                        .help(quick.title)
                    }

                    Menu {
                        itemActionMenu(for: item)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 13))
                            .opacity(hovered ? 0.9 : 0.52)
                            .frame(width: 20, height: 20)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Quick Actions")

                    Button {
                        copyItem(item)
                    } label: {
                        Image(systemName: copied ? "checkmark.circle.fill" : "doc.on.doc")
                            .font(.system(size: 12.5))
                            .foregroundStyle(copied ? Color.green : .secondary)
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.plain)
                    .help(copied ? "Copied" : "Copy")

                    Button {
                        withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.2)) {
                            shelf.remove(item.id, allowUndo: true)
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .opacity(hovered ? 0.9 : 0.4)
                            .frame(width: 18, height: 20)
                    }
                    .buttonStyle(.plain)
                    .help("Remove")
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: DropShelfPanel.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(0.14) : (hovered ? Color.primary.opacity(0.07) : .clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .pixelBorder(selected ? Color.accentColor.opacity(0.45) : .clear)
        )
        .contentShape(Rectangle())
        .onHover { isOver in hoveredID = isOver ? item.id : (hoveredID == item.id ? nil : hoveredID) }
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.15), value: hovered)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.15), value: selected)
        .contextMenu {
            if status != nil {
                Button("Cancel Action") { runner.cancel(itemID: item.id) }
            } else {
                itemActionMenu(for: item)
            }
        }
        .onChange(of: item.fileURL, initial: true) { _, url in
            if !offscreen, let url {
                metadata.loadIfNeeded(for: url)
            }
        }
    }

    @ViewBuilder
    private func thumbnail(for item: ShelfItem, fileInfo: DropShelfFileInfo?) -> some View {
        ZStack(alignment: .topTrailing) {
            Group {
                switch item.content {
                case let .file(url):
                    if let thumb = metadata.thumbnail(for: url) {
                        ZStack {
                            if fileInfo?.hasAlpha == true || item.badge == "No BG" {
                                TransparencyCheckerboard()
                            }
                            Image(nsImage: thumb)
                                .resizable()
                                .scaledToFill()
                        }
                        .frame(width: 34, height: 34)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .pixelBorder(Color.primary.opacity(0.12))
                        )
                    } else {
                        let icon = FileManager.default.fileExists(atPath: url.path)
                            ? NSWorkspace.shared.icon(forFile: url.path)
                            : NSWorkspace.shared.icon(for: item.fileType ?? .data)
                        Image(nsImage: icon)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 32, height: 32)
                    }
                case .link:
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.accentColor.opacity(0.12))
                        .frame(width: 34, height: 34)
                        .overlay {
                            Image(systemName: "link")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                        }
                case .text:
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.07))
                        .frame(width: 34, height: 34)
                        .overlay {
                            Image(systemName: "text.alignleft")
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                }
            }
            .frame(width: 34, height: 34)

            if item.isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(3)
                    .background(Circle().fill(Color.orange))
                    .offset(x: 3, y: -3)
            }
        }
    }

    private func badgePill(_ text: String) -> some View {
        let tint: Color = if text.hasPrefix("-") {
            .green
        } else if text == "No BG" {
            .purple
        } else if text == "OCR" || text == "QR" {
            .blue
        } else if text == "Locked" {
            .orange
        } else {
            .accentColor
        }
        return Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(tint.opacity(0.15)))
            .fixedSize()
    }

    private func subtitle(for item: ShelfItem, fileInfo: DropShelfFileInfo?) -> String? {
        if let detail = item.detail, !detail.isEmpty { return detail }
        if let info = fileInfo?.subtitle, !info.isEmpty { return info }
        switch item.content {
        case let .file(url):
            let ext = url.pathExtension.uppercased()
            return ext.isEmpty ? nil : ext
        case let .link(url):
            return url.absoluteString
        case let .text(text):
            let chars = text.count
            return chars == 1 ? "1 character" : "\(chars) characters"
        }
    }

    // MARK: Inline prompt (Rename / Lock PDF)

    private func inlinePromptView(_ prompt: DropShelfActionRunner.InlinePrompt, for item: ShelfItem) -> some View {
        let isPassword: Bool = if case .lockPDF = prompt { true } else { false }
        return HStack(spacing: 6) {
            Group {
                if isPassword {
                    SecureField("PDF password…", text: $promptInput)
                } else {
                    TextField("File name…", text: $promptInput)
                }
            }
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
            .onSubmit { submitPrompt(prompt, for: item) }

            Button(isPassword ? "Lock" : "Rename") {
                submitPrompt(prompt, for: item)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(promptInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Button {
                runner.prompt = nil
                promptInput = ""
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Cancel")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    private func submitPrompt(_ prompt: DropShelfActionRunner.InlinePrompt, for item: ShelfItem) {
        let value = promptInput
        runner.prompt = nil
        promptInput = ""
        guard let url = item.fileURL else { return }
        switch prompt {
        case .lockPDF:
            let folder = shelf.folder
            runner.run(itemID: item.id, status: "Locking PDF…") {
                try await DropShelfActions.encryptPDF(file: url, password: value, into: folder)
            }
        case .rename:
            runner.run(itemID: item.id, status: "Renaming…") {
                let (oldURL, renamed, stillPresent) = try await DropShelfStore.shared.renameOwnedItem(item.id, to: value)
                DropShelfMetadataCache.shared.invalidate(oldURL)
                guard stillPresent else { return ShelfActionOutput() }
                return ShelfActionOutput(toastTitle: "Renamed", toastDetail: renamed.lastPathComponent, toastSymbol: "pencil")
            }
        }
    }

    // MARK: Footer (Batch Actions & Drag All)

    private var footerBar: some View {
        let items = activeBatchItems
        let fileURLs = items.compactMap(\.fileURL)
        let imageURLs = shelf.orderedByAddition(items.filter(\.isImage)).compactMap(\.fileURL)
        let pdfURLs = shelf.orderedByAddition(items.filter(\.isPDF)).compactMap(\.fileURL)
        let dragLabel = runner.selectedIDs.isEmpty
            ? "Drag All (\(items.count))"
            : "Drag \(items.count) Selected"

        return HStack(spacing: 6) {
            if let status = runner.batchStatus {
                ProgressView().controlSize(.mini)
                Text(status)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button("Cancel") { runner.cancelBatch() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
            } else {
                ShelfMultiDragPill(title: dragLabel, items: items) { dragged in
                    handleDragCompleted(dragged)
                }
                Spacer(minLength: 4)
                if !fileURLs.isEmpty {
                    footerActionButton(title: "Zip", symbol: "doc.zipper") {
                        let folder = shelf.folder
                        runner.runBatch(status: "Zipping \(fileURLs.count) items…", files: fileURLs) { files in
                            try await DropShelfActions.zipFiles(files.resolved(), into: folder)
                        }
                    }
                }
                if pdfURLs.count >= 2 {
                    footerActionButton(title: "Merge", symbol: "doc.on.doc") {
                        let folder = shelf.folder
                        runner.runBatch(status: "Merging \(pdfURLs.count) PDFs…", files: pdfURLs) { files in
                            try await DropShelfActions.mergePDFs(files: files.resolved(), into: folder)
                        }
                    }
                } else if imageURLs.count >= 2 {
                    footerActionButton(title: "PDF", symbol: "doc.richtext") {
                        let folder = shelf.folder
                        runner.runBatch(status: "Creating PDF…", files: imageURLs) { files in
                            try await DropShelfActions.imagesToPDF(files: files.resolved(), into: folder)
                        }
                    }
                }
                Menu {
                    batchActionMenu(items: items, fileURLs: fileURLs, imageURLs: imageURLs, pdfURLs: pdfURLs)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 13.5))
                        .opacity(0.65)
                        .frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More batch actions")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 43)
    }

    private func footerActionButton(title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold))
                Text(title).font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }

    // MARK: Primary hover action

    private func primaryQuickAction(for item: ShelfItem) -> (symbol: String, title: String, action: () -> Void)? {
        let folder = shelf.folder
        if item.isImage, let url = item.fileURL {
            return ("wand.and.stars", "Remove Background", {
                runner.run(itemID: item.id, status: "Removing background…") {
                    try await DropShelfActions.removeBackground(file: url, into: folder)
                }
            })
        }
        if item.isPDF, let url = item.fileURL {
            let quality = zone.configuration.shelf.pdfQuality
            return ("arrow.down.right.and.arrow.up.left", "Reduce PDF Size (\(quality.displayName))", {
                runner.run(itemID: item.id, status: "Reducing PDF size…") {
                    try await DropShelfActions.reducePDFSize(file: url, quality: quality, into: folder)
                }
            })
        }
        if item.isVideo, let url = item.fileURL {
            let preset = zone.configuration.shelf.videoPreset
            return ("film", "Compress Video (\(preset.displayName))", {
                runner.run(itemID: item.id, status: "Compressing video…") {
                    try await DropShelfActions.compressVideo(file: url, preset: preset, into: folder)
                }
            })
        }
        if item.isZip, let url = item.fileURL {
            return ("archivebox", "Unzip", {
                runner.run(itemID: item.id, status: "Extracting archive…") {
                    try await DropShelfActions.unzipFile(url, into: folder)
                }
            })
        }
        if let link = item.linkURL {
            return ("sparkles", "Clean Link", {
                cleanLink(item, url: link)
            })
        }
        if let text = item.textValue {
            return ("doc.text", "Save as .txt", {
                runner.run(itemID: item.id, status: "Saving text…") {
                    try await DropShelfActions.saveTextAsFile(text, title: item.title, extension: "txt", into: folder)
                }
            })
        }
        return nil
    }

    // MARK: Item action menu

    @ViewBuilder
    private func itemActionMenu(for item: ShelfItem) -> some View {
        let folder = shelf.folder

        if item.isImage, let url = item.fileURL {
            Button {
                runner.run(itemID: item.id, status: "Removing background…") {
                    try await DropShelfActions.removeBackground(file: url, into: folder)
                }
            } label: { Label("Remove Background", systemImage: "wand.and.stars") }

            Button {
                runner.run(itemID: item.id, status: "Extracting text…", copyTextResult: true) {
                    try await DropShelfActions.extractText(from: url)
                }
            } label: { Label("Extract Text (OCR)", systemImage: "text.viewfinder") }

            Menu {
                ForEach(DropImageSettings.Format.allCases.filter(DropImageConverter.canWrite), id: \.self) { format in
                    Button("Convert to \(format.displayName)") {
                        runner.run(itemID: item.id, status: "Saving as \(format.displayName)…") {
                            try await DropShelfActions.convertImage(file: url, format: format,
                                                                    quality: zone.configuration.image.quality, into: folder)
                        }
                    }
                }
                Divider()
                ForEach([1920, 1080], id: \.self) { px in
                    Button("Resize to \(px) px") {
                        let format = zone.configuration.image.format
                        runner.run(itemID: item.id, status: "Resizing to \(px) px…") {
                            try await DropShelfActions.convertImage(file: url, format: format,
                                                                    quality: zone.configuration.image.quality, maxSize: px, into: folder)
                        }
                    }
                }
                Button("Resize 50%") {
                    let format = zone.configuration.image.format
                    runner.run(itemID: item.id, status: "Resizing 50%…") {
                        try await DropShelfActions.convertImage(file: url, format: format,
                                                                quality: zone.configuration.image.quality, scale: 0.5, into: folder)
                    }
                }
            } label: { Label("Convert & Resize", systemImage: "photo.badge.arrow.down") }

            Button {
                runner.run(itemID: item.id, status: "Stripping metadata…") {
                    try await DropShelfActions.stripImageMetadata(file: url, into: folder)
                }
            } label: { Label("Strip Metadata (EXIF/GPS)", systemImage: "eye.slash") }

            Button {
                runner.run(itemID: item.id, status: "Rotating image…") {
                    try await DropShelfActions.rotateImage(file: url, clockwise: true, into: folder)
                }
            } label: { Label("Rotate 90° Right", systemImage: "rotate.right") }

            Button {
                runner.run(itemID: item.id, status: "Creating PDF…") {
                    try await DropShelfActions.imagesToPDF(files: [url], into: folder)
                }
            } label: { Label("Save as PDF", systemImage: "doc.richtext") }

            Button {
                runner.run(itemID: item.id, status: "Scanning QR code…", copyTextResult: true) {
                    try await DropShelfActions.scanBarcodes(file: url)
                }
            } label: { Label("Scan QR / Barcode", systemImage: "qrcode.viewfinder") }

            Divider()
        } else if item.isPDF, let url = item.fileURL {
            Menu {
                ForEach(DropShelfSettings.PDFQuality.allCases, id: \.self) { quality in
                    Button("\(quality.displayName) (\(Int(quality.dpi)) DPI)") {
                        runner.run(itemID: item.id, status: "Reducing PDF size…") {
                            try await DropShelfActions.reducePDFSize(file: url, quality: quality, into: folder)
                        }
                    }
                }
            } label: { Label("Reduce PDF Size", systemImage: "arrow.down.right.and.arrow.up.left") }

            Button {
                runner.run(itemID: item.id, status: "Extracting text…", copyTextResult: true) {
                    try await DropShelfActions.extractText(from: url)
                }
            } label: { Label("Extract Text (OCR)", systemImage: "text.viewfinder") }

            Button {
                runner.run(itemID: item.id, status: "Exporting pages…") {
                    try await DropShelfActions.exportPDFPagesAsImages(file: url, into: folder)
                }
            } label: { Label("Export Pages as PNG", systemImage: "photo.on.rectangle.angled") }

            if metadata.info(for: url)?.pageCount != 1 {
                Button {
                    runner.run(itemID: item.id, status: "Splitting PDF…") {
                        try await DropShelfActions.splitPDF(file: url, into: folder)
                    }
                } label: { Label("Split Pages", systemImage: "rectangle.split.2x1") }
            }

            Button {
                runner.run(itemID: item.id, status: "Rotating PDF…") {
                    try await DropShelfActions.rotatePDF(file: url, clockwise: true, into: folder)
                }
            } label: { Label("Rotate 90° Right", systemImage: "rotate.right") }

            Button {
                runner.run(itemID: item.id, status: "Stripping metadata…") {
                    try await DropShelfActions.stripPDFMetadata(file: url, into: folder)
                }
            } label: { Label("Strip Metadata", systemImage: "eye.slash") }

            Button {
                promptInput = ""
                runner.prompt = .lockPDF(item.id)
            } label: { Label("Lock with Password…", systemImage: "lock") }

            Divider()
        } else if item.isVideo, let url = item.fileURL {
            Menu {
                ForEach(DropShelfSettings.VideoPreset.allCases, id: \.self) { preset in
                    Button("Compress (\(preset.displayName))") {
                        runner.run(itemID: item.id, status: "Compressing video…") {
                            try await DropShelfActions.compressVideo(file: url, preset: preset, into: folder)
                        }
                    }
                }
            } label: { Label("Compress Video", systemImage: "film") }

            Button {
                runner.run(itemID: item.id, status: "Creating GIF…") {
                    try await DropShelfActions.videoToGIF(file: url, into: folder)
                }
            } label: { Label("Convert to GIF", systemImage: "photo.stack") }

            Button {
                runner.run(itemID: item.id, status: "Removing audio…") {
                    try await DropShelfActions.stripAudio(file: url, into: folder)
                }
            } label: { Label("Mute (Strip Audio)", systemImage: "speaker.slash") }

            Button {
                runner.run(itemID: item.id, status: "Extracting audio…") {
                    try await DropShelfActions.extractAudio(file: url, into: folder)
                }
            } label: { Label("Extract Audio (M4A)", systemImage: "waveform") }

            Divider()
        } else if item.isZip, let url = item.fileURL {
            Button {
                runner.run(itemID: item.id, status: "Extracting archive…") {
                    try await DropShelfActions.unzipFile(url, into: folder)
                }
            } label: { Label("Unzip", systemImage: "archivebox") }

            Divider()
        } else if let link = item.linkURL {
            Button {
                cleanLink(item, url: link)
            } label: { Label("Clean Tracking Parameters", systemImage: "sparkles") }

            Button {
                runner.run(itemID: item.id, status: "Generating QR…") {
                    try await DropShelfActions.generateQRCode(for: link.absoluteString, label: item.title, into: folder)
                }
            } label: { Label("Generate QR Code", systemImage: "qrcode") }

            Button {
                let md = "[\(item.title)](\(link.absoluteString))"
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(md, forType: .string)
                FeedbackToast.shared.show("Copied Markdown link", symbol: "doc.on.clipboard.fill", tone: .positive, bar: zone.shelfToastBar)
            } label: { Label("Copy Markdown Link", systemImage: "link") }

            Button {
                NSWorkspace.shared.open(link)
            } label: { Label("Open in Browser", systemImage: "safari") }

            Divider()
        } else if let text = item.textValue {
            Button {
                runner.run(itemID: item.id, status: "Saving .txt…") {
                    try await DropShelfActions.saveTextAsFile(text, title: item.title, extension: "txt", into: folder)
                }
            } label: { Label("Save as .txt File", systemImage: "doc.text") }

            Button {
                runner.run(itemID: item.id, status: "Saving .md…") {
                    try await DropShelfActions.saveTextAsFile(text, title: item.title, extension: "md", into: folder)
                }
            } label: { Label("Save as .md File", systemImage: "doc.richtext") }

            Button {
                runner.run(itemID: item.id, status: "Generating QR…") {
                    try await DropShelfActions.generateQRCode(for: text, label: item.title, into: folder)
                }
            } label: { Label("Generate QR Code", systemImage: "qrcode") }

            if DropShelfActions.isJSON(text) {
                Button {
                    formatJSONItem(item, text: text)
                } label: { Label("Format JSON", systemImage: "curlybraces") }
            }

            Divider()
        }

        // Universal file actions
        if let url = item.fileURL {
            Button {
                zone.toggleQuickLook(for: url)
            } label: { Label("Quick Look", systemImage: "eye") }

            if !item.isZip {
                Button {
                    runner.run(itemID: item.id, status: "Compressing…") {
                        try await DropShelfActions.zipFiles([url], into: folder)
                    }
                } label: { Label("Compress (Zip)", systemImage: "doc.zipper") }
            }

            if item.canSaveBesideOriginal, let source = item.sourceURL {
                Button {
                    saveBesideOriginal(file: url, source: source)
                } label: { Label("Save Beside Original", systemImage: "square.and.arrow.down") }
            }

            if shelf.isOwned(url) {
                Button {
                    promptInput = url.lastPathComponent
                    runner.prompt = .rename(item.id)
                } label: { Label("Rename…", systemImage: "pencil") }
            }

            Button {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } label: { Label("Reveal in Finder", systemImage: "folder") }

            Button {
                NSWorkspace.shared.open(url)
            } label: { Label("Open", systemImage: "arrow.up.forward.app") }

            Divider()
        }

        // Custom user scripts from dropZone.targets matching this item
        let matchingScripts = customScripts(matching: [item])
        if !matchingScripts.isEmpty {
            ForEach(matchingScripts, id: \.id) { script in
                Button {
                    runCustomScript(script, items: [item], itemID: item.id)
                } label: { Label(script.title, systemImage: script.symbol ?? "terminal") }
            }
            Divider()
        }

        // Share / Copy / Pin / Remove
        Button {
            zone.shareShelfItems([item])
        } label: { Label("Share…", systemImage: "square.and.arrow.up") }

        if item.fileURL != nil || item.linkURL != nil {
            Button {
                airDrop([item])
            } label: { Label("AirDrop", systemImage: "dot.radiowaves.up.forward") }
        }

        Button {
            copyItem(item)
        } label: { Label(item.fileURL != nil ? "Copy File" : "Copy", systemImage: "doc.on.doc") }

        if item.fileURL != nil {
            Button {
                shelf.copyPaths([item])
                FeedbackToast.shared.show("Copied path", symbol: "doc.on.clipboard.fill", tone: .positive, bar: zone.shelfToastBar)
            } label: { Label("Copy Path", systemImage: "link") }
        }

        Divider()

        Button {
            withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.2)) {
                shelf.togglePin(item.id)
            }
        } label: { Label(item.isPinned ? "Unpin" : "Pin to Top", systemImage: item.isPinned ? "pin.slash" : "pin") }

        Button(role: .destructive) {
            withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.2)) {
                shelf.remove(item.id, allowUndo: true)
            }
        } label: { Label("Remove", systemImage: "trash") }
    }

    // MARK: Batch action menu

    @ViewBuilder
    private func batchActionMenu(items: [ShelfItem], fileURLs: [URL], imageURLs: [URL], pdfURLs: [URL]) -> some View {
        let folder = shelf.folder

        if !fileURLs.isEmpty {
            Button {
                runner.runBatch(status: "Zipping \(fileURLs.count) items…", files: fileURLs) { files in
                    try await DropShelfActions.zipFiles(files.resolved(), into: folder)
                }
            } label: { Label("Zip \(fileURLs.count) Files", systemImage: "doc.zipper") }
        }

        if pdfURLs.count >= 2 {
            Button {
                runner.runBatch(status: "Merging \(pdfURLs.count) PDFs…", files: pdfURLs) { files in
                    try await DropShelfActions.mergePDFs(files: files.resolved(), into: folder)
                }
            } label: { Label("Merge \(pdfURLs.count) PDFs", systemImage: "doc.on.doc") }
        }

        if !pdfURLs.isEmpty {
            Button {
                let quality = zone.configuration.shelf.pdfQuality
                runner.runBatch(status: "Reducing \(pdfURLs.count) PDF\(pdfURLs.count == 1 ? "" : "s")…", files: pdfURLs) { files in
                    try await DropShelfActionRunner.collectPerFile(
                        files,
                        toastTitle: { "Reduced \($0) PDF\($0 == 1 ? "" : "s")" },
                        keptTitle: { "\($0) PDF\($0 == 1 ? "" : "s") already compact" },
                        toastSymbol: "arrow.down.right.and.arrow.up.left"
                    ) { url in
                        try await DropShelfActions.reducePDFSize(file: url, quality: quality, into: folder)
                    }
                }
            } label: { Label("Reduce \(pdfURLs.count) PDF\(pdfURLs.count == 1 ? "" : "s")", systemImage: "arrow.down.right.and.arrow.up.left") }
        }

        if !imageURLs.isEmpty {
            Button {
                runner.runBatch(status: "Removing background (\(imageURLs.count))…", files: imageURLs) { files in
                    try await DropShelfActionRunner.collectPerFile(
                        files,
                        toastTitle: { "Removed \($0) background\($0 == 1 ? "" : "s")" },
                        toastSymbol: "wand.and.stars"
                    ) { url in
                        try await DropShelfActions.removeBackground(file: url, into: folder)
                    }
                }
            } label: { Label("Remove Background (\(imageURLs.count) Images)", systemImage: "wand.and.stars") }

            if imageURLs.count >= 2 {
                Button {
                    runner.runBatch(status: "Combining \(imageURLs.count) images…", files: imageURLs) { files in
                        try await DropShelfActions.imagesToPDF(files: files.resolved(), into: folder)
                    }
                } label: { Label("Combine Images to PDF", systemImage: "doc.richtext") }
            }

            Button {
                let settings = zone.configuration.image
                runner.runBatch(status: "Optimizing \(imageURLs.count) images…", files: imageURLs) { files in
                    try await DropShelfActionRunner.collectPerFile(
                        files,
                        toastTitle: { "Optimized \($0) image\($0 == 1 ? "" : "s")" },
                        toastSymbol: "photo.badge.arrow.down"
                    ) { url in
                        try await DropShelfActions.convertImage(file: url, format: settings.format,
                                                                quality: settings.quality, maxSize: settings.maxSize, into: folder)
                    }
                }
            } label: { Label("Optimize \(imageURLs.count) Images (\(zone.configuration.image.format.displayName))", systemImage: "photo.badge.arrow.down") }
        }

        let scripts = customScripts(matching: items)
        if !scripts.isEmpty {
            Divider()
            ForEach(scripts, id: \.id) { script in
                Button {
                    runCustomScript(script, items: items, itemID: nil)
                } label: { Label(script.title, systemImage: script.symbol ?? "terminal") }
            }
        }

        Divider()

        Button {
            zone.shareShelfItems(items)
        } label: { Label("Share…", systemImage: "square.and.arrow.up") }

        if !fileURLs.isEmpty || items.contains(where: { $0.linkURL != nil }) {
            Button {
                airDrop(items)
            } label: { Label("AirDrop", systemImage: "dot.radiowaves.up.forward") }
        }

        Button {
            shelf.copyPaths(items)
            FeedbackToast.shared.show("Copied \(items.count) paths", symbol: "doc.on.clipboard.fill", tone: .positive, bar: zone.shelfToastBar)
        } label: { Label("Copy Paths", systemImage: "doc.on.clipboard") }

        if !runner.selectedIDs.isEmpty {
            Divider()
            Button(role: .destructive) {
                let ids = runner.selectedIDs
                runner.selectedIDs = []
                runner.isSelecting = false
                withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.2)) {
                    shelf.remove(ids, allowUndo: true)
                }
            } label: { Label("Remove \(runner.selectedIDs.count) Selected", systemImage: "trash") }
        }
    }

    // MARK: Action helpers

    private func pasteClipboard() {
        let bar = zone.shelfToastBar
        Task { @MainActor in
            do {
                let count = try await shelf.paste()
                if count == 0 {
                    FeedbackToast.shared.show("Nothing new on clipboard", symbol: "doc.on.clipboard", tone: .neutral, bar: bar)
                }
            } catch {
                NSSound.beep()
                FeedbackToast.shared.show("Paste failed", detail: errorMessage(error),
                                          symbol: "exclamationmark.triangle.fill", tone: .warning, duration: 2.8, bar: bar)
            }
        }
    }

    private func copyItem(_ item: ShelfItem) {
        shelf.copy(item)
        withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.18)) { copiedID = item.id }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            if copiedID == item.id {
                withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.18)) { copiedID = nil }
            }
        }
    }

    private func cleanLink(_ item: ShelfItem, url: URL) {
        let cleaned = DropShelfActions.cleanLink(url)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(cleaned.url.absoluteString, forType: .string)
        if cleaned.removed > 0 {
            let badge = "-\(cleaned.removed) tracking"
            let updated = ShelfItem(.link(cleaned.url), id: item.id, isPinned: item.isPinned,
                                    badge: badge, detail: cleaned.url.absoluteString)
            shelf.replace(item.id, with: updated)
            FeedbackToast.shared.show("Cleaned link", detail: "Removed \(cleaned.removed) tracking parameter\(cleaned.removed == 1 ? "" : "s")",
                                      symbol: "sparkles", tone: .positive, bar: zone.shelfToastBar)
        } else {
            FeedbackToast.shared.show("Link already clean", detail: "Copied to clipboard",
                                      symbol: "checkmark.circle.fill", tone: .positive, bar: zone.shelfToastBar)
        }
    }

    private func formatJSONItem(_ item: ShelfItem, text: String) {
        let bar = zone.shelfToastBar
        do {
            let formatted = try DropShelfActions.formatJSON(text)
            let updated = ShelfItem(.text(formatted), id: item.id, isPinned: item.isPinned,
                                    badge: "JSON", detail: "Formatted · copied")
            shelf.replace(item.id, with: updated)
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(formatted, forType: .string)
            FeedbackToast.shared.show("Formatted JSON", detail: "Copied to clipboard",
                                      symbol: "curlybraces", tone: .positive, bar: bar)
        } catch {
            NSSound.beep()
            FeedbackToast.shared.show("Invalid JSON", detail: errorMessage(error),
                                      symbol: "exclamationmark.triangle.fill", tone: .warning, duration: 2.8, bar: bar)
        }
    }

    private func saveBesideOriginal(file: URL, source: URL) {
        let bar = zone.shelfToastBar
        Task { @MainActor in
            do {
                let saved = try await DropShelfActions.saveBesideOriginal(file: file, source: source)
                FeedbackToast.shared.show("Saved beside original", detail: saved.lastPathComponent,
                                          symbol: "square.and.arrow.down", tone: .positive, bar: bar)
            } catch {
                NSSound.beep()
                FeedbackToast.shared.show("Couldn't save", detail: errorMessage(error),
                                          symbol: "exclamationmark.triangle.fill", tone: .warning, duration: 2.8, bar: bar)
            }
        }
    }

    private func airDrop(_ items: [ShelfItem]) {
        let payload = Self.payload(for: items)
        if DropPipes.airDrop(payload) {
            FeedbackToast.shared.show("Opened AirDrop", symbol: "dot.radiowaves.up.forward", tone: .positive, bar: zone.shelfToastBar)
        } else {
            NSSound.beep()
            FeedbackToast.shared.show("AirDrop unavailable", symbol: "exclamationmark.triangle.fill", tone: .warning, bar: zone.shelfToastBar)
        }
    }

    private func customScripts(matching items: [ShelfItem]) -> [DropScript] {
        let payload = Self.payload(for: items)
        return zone.configuration.targets.compactMap { target -> DropScript? in
            guard case let .script(script) = target, payload.accepts(target) else { return nil }
            return script
        }
    }

    private func runCustomScript(_ script: DropScript, items: [ShelfItem], itemID: UUID?) {
        let payload = Self.payload(for: items).limited(to: script)
        let work: @MainActor ([DropFileReference]) async throws -> ShelfActionOutput = { files in
            try await DropPipes.runWhenDue(script, payload: payload, files: files, targets: zone.configuration.targets)
            return ShelfActionOutput(toastTitle: "Ran \(script.title)", toastSymbol: script.symbol ?? "terminal.fill")
        }
        if let itemID {
            let files = payload.files.map(DropFileReference.init)
            runner.run(itemID: itemID, status: "Running \(script.title)…") { try await work(files) }
        } else {
            runner.runBatch(status: "Running \(script.title)…", files: payload.files, operation: work)
        }
    }

    private func handleDragCompleted(_ dragged: [ShelfItem]) {
        guard zone.configuration.shelf.autoRemoveAfterDrag else { return }
        let removable = Set(dragged.filter { !$0.isPinned }.map(\.id))
        guard !removable.isEmpty else { return }
        // Retain dragged-out temp files until quit so receiving apps (browsers, Mail, Slack) can finish uploading them.
        withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.2)) {
            shelf.remove(removable, allowUndo: true, retainOwnedFilesUntilQuit: true)
        }
    }

    static func payload(for items: [ShelfItem]) -> DropPayload {
        var payload = DropPayload()
        var texts: [String] = []
        for item in items {
            switch item.content {
            case let .file(url): payload.files.append(url)
            case let .link(url): payload.links.append(url)
            case let .text(text): texts.append(text)
            }
        }
        if !texts.isEmpty { payload.text = texts.joined(separator: "\n") }
        return payload
    }
}

/// Subtle checkerboard pattern drawn behind transparent image cutouts.
private struct TransparencyCheckerboard: View {
    var body: some View {
        Canvas { context, size in
            let cell: CGFloat = 5
            let cols = Int(ceil(size.width / cell))
            let rows = Int(ceil(size.height / cell))
            for row in 0..<rows {
                for col in 0..<cols where (row + col).isMultiple(of: 2) {
                    context.fill(Path(CGRect(x: CGFloat(col) * cell, y: CGFloat(row) * cell, width: cell, height: cell)),
                                 with: .color(Color.primary.opacity(0.11)))
                }
            }
        }
    }
}

/// Native multi-item drag handle pill in the shelf footer ("Drag All (N)" / "Drag N Selected").
private struct ShelfMultiDragPill: View {
    let title: String
    let items: [ShelfItem]
    let onCompleted: ([ShelfItem]) -> Void

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 11, weight: .semibold))
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color.accentColor))
        .overlay {
            ShelfNativeDragSource(items: items, onCompleted: onCompleted)
        }
        .help("Drag into any app or Finder")
    }
}

/// Transparent AppKit `NSDraggingSource` overlay that starts a real multi-item macOS drag session (supporting multiple
/// files, links, and text together, and reporting successful drops back for auto-remove).
private struct ShelfNativeDragSource: NSViewRepresentable {
    let items: [ShelfItem]
    var onTap: (() -> Void)? = nil
    let onCompleted: ([ShelfItem]) -> Void

    func makeNSView(context: Context) -> ShelfDragNSView {
        ShelfDragNSView()
    }

    func updateNSView(_ view: ShelfDragNSView, context: Context) {
        view.items = items
        view.onTap = onTap
        view.onCompleted = onCompleted
    }
}

final class ShelfDragNSView: NSView, NSDraggingSource {
    var items: [ShelfItem] = []
    var onTap: (() -> Void)?
    var onCompleted: (([ShelfItem]) -> Void)?
    private var mouseDownEvent: NSEvent?
    private var draggedItems: [ShelfItem] = []

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
    }

    override func rightMouseDown(with event: NSEvent) {
        nextResponder?.rightMouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard !items.isEmpty, let start = mouseDownEvent else {
            super.mouseDragged(with: event)
            return
        }
        let delta = hypot(event.locationInWindow.x - start.locationInWindow.x,
                          event.locationInWindow.y - start.locationInWindow.y)
        guard delta >= 3 else { return }
        mouseDownEvent = nil
        draggedItems = items
        let localPoint = convert(event.locationInWindow, from: nil)
        let draggingItems: [NSDraggingItem] = items.enumerated().map { index, item in
            let writer: any NSPasteboardWriting = switch item.content {
            case let .file(url): url as NSURL
            case let .link(url): url as NSURL
            case let .text(text): text as NSString
            }
            let dragging = NSDraggingItem(pasteboardWriter: writer)
            let icon: NSImage = switch item.content {
            case let .file(url):
                DropShelfMetadataCache.shared.thumbnail(for: url) ?? NSWorkspace.shared.icon(forFile: url.path)
            case .link:
                NSImage(systemSymbolName: "link", accessibilityDescription: nil) ?? NSImage()
            case .text:
                NSImage(systemSymbolName: "text.alignleft", accessibilityDescription: nil) ?? NSImage()
            }
            let offset = CGFloat(min(index, 4)) * 3
            let frame = NSRect(x: localPoint.x - 18 + offset, y: localPoint.y - 18 - offset, width: 36, height: 36)
            dragging.setDraggingFrame(frame, contents: icon)
            return dragging
        }
        beginDraggingSession(with: draggingItems, event: start, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        if mouseDownEvent != nil {
            mouseDownEvent = nil
            onTap?()
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // Always copy so dragging a shelf item into Finder never moves or deletes the user's original or pinned file.
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        let finished = draggedItems
        draggedItems = []
        if operation != [] {
            onCompleted?(finished)
        }
    }
}
