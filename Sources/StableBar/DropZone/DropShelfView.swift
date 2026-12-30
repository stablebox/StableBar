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

    /// An item the command palette showed on the shelf. Showing the same one again makes another, so it scrolls again.
    struct ShownItem: Equatable {
        let id: UUID
        private let request = UUID()

        init(_ id: UUID) { self.id = id }
    }

    private(set) var runningItems: [UUID: String] = [:] {
        didSet { if runningItems != oldValue { CommandPalette.shared.reloadShelf() } }
    }
    private(set) var batchStatus: String?
    var selectedIDs: Set<UUID> = []
    var isSelecting = false
    var prompt: InlinePrompt? {
        didSet {
            if prompt == nil { promptInput = "" }
            DropZone.shared.setShelfAcceptsKeyboard(prompt != nil)
        }
    }
    /// What's typed in the prompt's field.
    var promptInput = ""
    /// Marked until the pointer reaches it or the shelf closes.
    var shownItem: ShownItem?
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
        shownItem = nil
        dropTargeted = false
    }

    /// Shows `prompt` under its item, with `input` in its field.
    func ask(_ prompt: InlinePrompt, input: String = "") {
        promptInput = input
        self.prompt = prompt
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
    private let gestures = CardTrackpadGestures()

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

    override func sendEvent(_ event: NSEvent) {
        let zone = DropZone.shared
        guard zone.isShelfOpen, let trackpad = zone.store?.configuration?.trackpad, trackpad.enabled else { return super.sendEvent(event) }
        if event.type == .scrollWheel {
            let push = CardTrackpadGestures.Push(barAtBottom: zone.shelfAtBottom, sensitivity: trackpad.sensitivity, takesWheel: true,
                                                 carry: zone.pushShelf, close: zone.closeShelf)
            gestures.handle(event, in: self, push: push) { super.sendEvent($0) }
        } else if !gestures.takes(event, in: self) {
            super.sendEvent(event)
        }
    }

    // Allow the panel to reach the top edge of the screen so it fuses seamlessly with the notch.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// AppKit drop host wrapping `DropShelfView` so files, links, plain text and browser images can all be dropped directly
/// onto the open shelf while ignoring drags started from StableBar itself.
final class DropShelfHostView: NSView {
    init() {
        super.init(frame: .zero)
        wantsLayer = true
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
    private let shelf: DropShelfStore
    private let runner: DropShelfActionRunner
    private var zone: DropZone { .shared }
    private var metadata: DropShelfMetadataCache { .shared }
    @State private var hoveredID: UUID?
    @State private var copiedID: UUID?
    @State private var rotationPreview: ShelfRotationPreview?
    @State private var pinchPreview: ShelfPinchPreview?
    @State private var rowSwipe: ShelfRowSwipeState?
    @State private var pinchQuickLook = ShelfPinchQuickLookController()
    @State private var rowSwipeController = ShelfRowSwipeController()
    @FocusState private var promptFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.offscreenSnapshot) private var offscreen

    init(shelf: DropShelfStore = .shared, runner: DropShelfActionRunner = .shared) {
        self.shelf = shelf
        self.runner = runner
    }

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
                ScrollViewReader { scroll in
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
                    .onChange(of: runner.shownItem, initial: true) { _, shown in
                        if let shown { scroll.scrollTo(shown.id) }
                    }
                }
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
        // The end of a gesture never comes once the Shelf has closed under it.
        .onChange(of: zone.isShelfOpen) {
            rowSwipeController = ShelfRowSwipeController()
            rowSwipe = nil
            rotationPreview = nil
            pinchPreview = nil
        }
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
                DropShelfCommands.paste()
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
                DropShelfCommands.paste()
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
        let shown = runner.shownItem?.id == item.id
        let hovered = shown || hoveredID == item.id
        let copied = copiedID == item.id
        let selected = runner.selectedIDs.contains(item.id)
        let status = runner.runningItems[item.id]
        let fileInfo = item.fileURL.flatMap { metadata.info(for: $0) }
        let dragItems = selected && runner.selectedIDs.count > 1 ? activeBatchItems : [item]

        let activeSwipe = rowSwipe?.itemID == item.id ? rowSwipe : nil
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

            let trackpad = zone.store?.configuration?.trackpad ?? TrackpadConfiguration()
            let allowForceQuickLook = trackpad.enabled && trackpad.forceClick
            let activeRotation = rotationPreview?.itemID == item.id ? rotationPreview : nil
            let activePinch = pinchPreview?.itemID == item.id ? pinchPreview : nil
            let thumbScale: Double = if reduceMotion {
                1
            } else if let activePinch {
                activePinch.scale
            } else if activeRotation != nil {
                1.08
            } else {
                1
            }
            thumbnail(for: item, fileInfo: fileInfo)
                .rotationEffect(.degrees(activeRotation.map { reduceMotion ? Double($0.snappedDegrees) : $0.displayDegrees } ?? 0))
                .scaleEffect(thumbScale)
                .opacity(reduceMotion && activePinch != nil ? 0.7 : 1)
                .animation(reduceMotion ? nil : .interactiveSpring(response: 0.16, dampingFraction: 0.78), value: activeRotation)
                .animation(reduceMotion ? nil : .interactiveSpring(response: 0.14, dampingFraction: 0.8), value: activePinch)
                .overlay {
                    ShelfThumbnailClickOverlay(enabled: item.fileURL != nil, allowForceClick: allowForceQuickLook) {
                        if let url = item.fileURL {
                            zone.toggleQuickLook(for: url)
                        }
                    }
                }
                .help(item.fileURL != nil ? (allowForceQuickLook ? "Quick Look (or Force Click)" : "Quick Look") : item.title)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(item.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(item.textValue != nil ? .tail : .middle)
                    if let activeRotation {
                        badgePill(activeRotation.snappedDegrees == 0 ? "0°" : "\(activeRotation.snappedDegrees)°")
                    } else if let badge = item.badge {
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
                } else if let subtitle = item.subtitle(fileInfo: fileInfo) {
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
                }, onForceClick: allowForceQuickLook ? item.fileURL.map { url in
                    { zone.toggleQuickLook(for: url) }
                } : nil) { dragged in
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
                    if hovered, let quick = DropShelfCommands.primary(for: item) {
                        Button(action: quick.run) {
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
                        menu(DropShelfCommands.commands(for: item)) { run($0, for: item) }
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
                .fill(selected || shown ? Color.accentColor.opacity(0.14) : (hovered ? Color.primary.opacity(0.07) : .clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .pixelBorder(selected || shown ? Color.accentColor.opacity(0.45) : .clear)
        )
        // Only the Shelf's window hands events to these, so a mouse's wheel or a list that scrolls never moves a row.
        .background {
            let trackpad = zone.store?.configuration?.trackpad ?? TrackpadConfiguration()
            if trackpad.enabled && trackpad.shelfRotate, status == nil, let url = item.fileURL, item.isImage || item.isPDF {
                ShelfRotateCapture(
                    itemID: item.id,
                    onPreview: { rotationPreview = $0 },
                    onCommit: { turns in
                        let folder = shelf.folder
                        let isPDF = item.isPDF
                        let angleLabel = turns == 1 ? "90°" : (turns == 2 ? "180°" : "-90°")
                        runner.run(itemID: item.id, status: "Rotating \(isPDF ? "PDF" : "image") \(angleLabel)…") {
                            if isPDF {
                                try await DropShelfActions.rotatePDF(file: url, quarterTurns: turns, into: folder)
                            } else {
                                try await DropShelfActions.rotateImage(file: url, quarterTurns: turns, into: folder)
                            }
                        }
                    },
                    onReset: {
                        if rotationPreview?.itemID == item.id {
                            rotationPreview = nil
                        }
                    }
                )
            }
            if trackpad.enabled, status == nil, let url = item.fileURL {
                TrackpadMagnifyCapture { magnification, _, _, phase in
                    pinchQuickLook.handle(
                        magnification,
                        phase: phase,
                        itemID: item.id,
                        onPreview: { preview in
                            if let preview {
                                pinchPreview = preview
                            } else if pinchPreview?.itemID == item.id {
                                pinchPreview = nil
                            }
                        },
                        onOpen: { zone.openQuickLook(for: url) },
                        onClose: { zone.closeQuickLook() }
                    )
                }
            }
            if trackpad.enabled, status == nil {
                TrackpadScrollCapture(
                    accepts: { rowSwipeController.accepts($0, itemID: item.id) },
                    onScroll: { event in
                        rowSwipeController.handle(
                            event,
                            itemID: item.id,
                            onUpdate: { state in
                                if let state {
                                    rowSwipe = state
                                } else if rowSwipe?.itemID == item.id {
                                    rowSwipe = nil
                                }
                            },
                            onPin: {
                                withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.2)) {
                                    shelf.togglePin(item.id)
                                }
                            },
                            onRemove: {
                                withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.2)) {
                                    shelf.remove(item.id, allowUndo: true)
                                }
                            }
                        )
                    }
                )
            }
        }
        .offset(x: reduceMotion ? 0 : activeSwipe?.offset ?? 0)
        .animation(reduceMotion ? nil : .interactiveSpring(response: 0.22, dampingFraction: 0.82), value: activeSwipe)
        .background { if let activeSwipe { swipeAction(activeSwipe, on: item) } }
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .contentShape(Rectangle())
        .onHover { isOver in
            hoveredID = isOver ? item.id : (hoveredID == item.id ? nil : hoveredID)
            if isOver, shown { runner.shownItem = nil }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.15), value: hovered)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.15), value: selected)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.15), value: shown)
        .contextMenu {
            menu(DropShelfCommands.commands(for: item)) { run($0, for: item) }
        }
        .onChange(of: item.fileURL, initial: true) { _, url in
            if !offscreen, let url {
                metadata.loadIfNeeded(for: url)
            }
        }
    }

    /// What letting go of a swiped row does, in the room the row leaves, or as its tint when Reduce Motion keeps it still.
    @ViewBuilder
    private func swipeAction(_ swipe: ShelfRowSwipeState, on item: ShelfItem) -> some View {
        let pins = swipe.offset > 0
        let color = pins ? Color.orange : .red
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        if reduceMotion {
            shape.fill(color.opacity(swipe.armed == nil ? 0.16 : 0.4))
        } else {
            let width = max(abs(swipe.offset) - 4, 0)
            HStack(spacing: 4) {
                Image(systemName: pins ? (item.isPinned ? "pin.slash.fill" : "pin.fill") : "trash.fill")
                if width >= 56 { Text(pins ? (item.isPinned ? "Unpin" : "Pin") : "Remove") }
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(swipe.armed == nil ? color : .white)
            .frame(width: width, height: DropShelfPanel.rowHeight)
            .background(shape.fill(swipe.armed == nil ? color.opacity(0.16) : color))
            .clipped()
            .frame(maxWidth: .infinity, alignment: pins ? .leading : .trailing)
            .animation(.snappy(duration: 0.14), value: swipe.armed)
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

    // MARK: Inline prompt (Rename / Lock PDF)

    private func inlinePromptView(_ prompt: DropShelfActionRunner.InlinePrompt, for item: ShelfItem) -> some View {
        let isPassword: Bool = if case .lockPDF = prompt { true } else { false }
        let input = Binding { runner.promptInput } set: { runner.promptInput = $0 }
        return HStack(spacing: 6) {
            Group {
                if isPassword {
                    SecureField("PDF password…", text: input)
                } else {
                    TextField("File name…", text: input)
                }
            }
            .focused($promptFocused)
            .onAppear { promptFocused = true }
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
            .onSubmit { submitPrompt(prompt, for: item) }

            Button(isPassword ? "Lock" : "Rename") {
                submitPrompt(prompt, for: item)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(runner.promptInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Button {
                runner.prompt = nil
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
        let value = runner.promptInput
        runner.prompt = nil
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
        let commands = DropShelfCommands.commands(forAll: items)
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
                if let zip = commands.first(where: { $0.id == DropShelfCommands.ID.zip }) {
                    footerActionButton(title: "Zip", symbol: zip.symbol, action: zip.run)
                }
                if let merge = commands.first(where: { $0.id == DropShelfCommands.ID.mergePDFs }) {
                    footerActionButton(title: "Merge", symbol: merge.symbol, action: merge.run)
                } else if let combine = commands.first(where: { $0.id == DropShelfCommands.ID.imagesToPDF }) {
                    footerActionButton(title: "PDF", symbol: combine.symbol, action: combine.run)
                }
                Menu {
                    menu(commands) { $0.run() }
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

    // MARK: Menus

    /// `commands` as a menu's items, with a divider between groups and each submenu where its first command is.
    @ViewBuilder
    private func menu(_ commands: [DropShelfCommand], run: @escaping (DropShelfCommand) -> Void) -> some View {
        ForEach(Array(commands.enumerated()), id: \.element.id) { index, command in
            let previous = index > 0 ? commands[index - 1] : nil
            if let previous, previous.group != command.group { Divider() }
            if let submenu = command.submenu {
                if previous?.submenu != submenu {
                    Menu {
                        ForEach(commands.filter { $0.submenu == submenu }) { command in
                            if command.startsSection { Divider() }
                            Button(command.menuTitle ?? command.title) { run(command) }
                        }
                    } label: { Label(submenu.title, systemImage: submenu.symbol) }
                }
            } else {
                Button(role: command.isDestructive ? .destructive : nil) { run(command) } label: {
                    Label(command.title, systemImage: command.symbol)
                }
            }
        }
    }

    /// Runs `command` on `item` with what the row shows of it: the check after a copy, and rows that glide.
    private func run(_ command: DropShelfCommand, for item: ShelfItem) {
        guard command.group == .keep else {
            command.run()
            if command.id == DropShelfCommands.ID.copy { showCopied(item) }
            return
        }
        withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.2)) { command.run() }
    }

    private func copyItem(_ item: ShelfItem) {
        shelf.copy(item)
        showCopied(item)
    }

    private func showCopied(_ item: ShelfItem) {
        withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.18)) { copiedID = item.id }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            if copiedID == item.id {
                withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.18)) { copiedID = nil }
            }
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
    var onForceClick: (() -> Void)? = nil
    let onCompleted: ([ShelfItem]) -> Void

    func makeNSView(context: Context) -> ShelfDragNSView {
        ShelfDragNSView()
    }

    func updateNSView(_ view: ShelfDragNSView, context: Context) {
        view.items = items
        view.onTap = onTap
        view.onForceClick = onForceClick
        view.onCompleted = onCompleted
    }
}

final class ShelfDragNSView: NSView, NSDraggingSource {
    var items: [ShelfItem] = []
    var onTap: (() -> Void)?
    var onForceClick: (() -> Void)?
    var onCompleted: (([ShelfItem]) -> Void)?
    private var mouseDownEvent: NSEvent?
    private var draggedItems: [ShelfItem] = []
    private var pressureMachine = TrackpadPressureStateMachine()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        pressureConfiguration = NSPressureConfiguration(pressureBehavior: .primaryDeepClick)
    }

    required init?(coder: NSCoder) { nil }

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
        if onForceClick != nil {
            _ = pressureMachine.handle(.mouseDown(.deepClick))
        }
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
        _ = pressureMachine.handle(.dragged)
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

    override func pressureChange(with event: NSEvent) {
        guard onForceClick != nil else { return super.pressureChange(with: event) }
        let effects = pressureMachine.handle(.pressure(stage: event.stage, pressure: Double(event.pressure)))
        for effect in effects where effect == .triggerDeepClick {
            mouseDownEvent = nil
            Haptic.pop()
            onForceClick?()
        }
    }

    override func mouseUp(with event: NSEvent) {
        let effects = pressureMachine.handle(.mouseUp(pointerInsidePeek: false))
        if mouseDownEvent != nil {
            mouseDownEvent = nil
            if !effects.contains(.swallowClick) {
                onTap?()
            }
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
