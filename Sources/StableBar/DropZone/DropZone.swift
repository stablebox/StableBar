import AppKit
import SwiftUI

/// Runs the drop zone for all of StableBar: the bar passes it drags from other apps, it shows the overlay of targets
/// under the bar and the shelf, has `DropZoneStateMachine` decide, and runs the target dropped on. Callers can mask the
/// shelf with `maskShelf` during a screen share.
@MainActor @Observable
final class DropZone {
    static var shared = DropZone()
    /// What the bar takes from a drag: files, links, text and images.
    static let pasteboardTypes: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .string, .png, .tiff]

    private(set) var machine = DropZoneStateMachine()
    private(set) var configuration = DropZoneConfiguration()
    /// What the drag over the zone carries.
    private(set) var payload = DropPayload()
    @ObservationIgnored weak var store: BarStore?
    @ObservationIgnored private var overlay: DropZoneOverlayPanel?
    @ObservationIgnored private var shelf: DropShelfPanel?
    @ObservationIgnored private let overlayMotion = PanelMotion()
    @ObservationIgnored private let shelfMotion = PanelMotion()
    @ObservationIgnored private var overlayAtBottom = false
    @ObservationIgnored private var shelfAtBottom = false
    @ObservationIgnored private weak var bar: NSWindow?
    @ObservationIgnored private weak var shelfAnchor: NSView?
    @ObservationIgnored private var graceTimer: Task<Void, Never>?
    @ObservationIgnored private var outsideClicks: [Any] = []
    @ObservationIgnored private var pressedAt: CGPoint?

    func configure(_ configuration: DropZoneConfiguration) {
        self.configuration = configuration
        perform(machine.handle(.configure(overlay: configuration.enabled)))
    }

    /// Registers the Shelf pill's view so CLI (`--shelf --open`) and palette open directly under the pill.
    func register(shelfAnchor: NSView) {
        self.shelfAnchor = shelfAnchor
    }

    /// Hides the shelf and keeps drags from opening the overlay while `masked`, such as while the screen is shared.
    func maskShelf(_ masked: Bool) {
        DropShelfStore.shared.setMasked(masked)
        perform(machine.handle(.mask(masked)))
    }

    func clearShelf() { DropShelfStore.shared.clear() }

    func toggleShelf(anchor: NSView?) {
        if let anchor { shelfAnchor = anchor }
        perform(machine.handle(.toggleShelf))
    }

    func closeShelf() { perform(machine.handle(.closeShelf)) }

    var isShelfOpen: Bool { machine.mode == .shelfOpen }

    // MARK: Drags

    /// Whether the bar should take this drag: one from another app that carries something the zone can use. StableBar's
    /// own drags, such as moving widgets or workspace windows, stay with their views.
    static func takes(_ info: any NSDraggingInfo) -> Bool {
        info.draggingSource == nil && !payload(from: info.draggingPasteboard).isEmpty
    }

    static func payload(from pasteboard: NSPasteboard) -> DropPayload {
        var payload = DropPayload()
        let urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
        payload.files = urls.filter(\.isFileURL)
        payload.links = urls.filter { !$0.isFileURL }
        if payload.files.isEmpty {
            payload.imageData = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff)
        }
        if urls.isEmpty, payload.imageData == nil, let text = pasteboard.string(forType: .string), !text.isEmpty {
            payload.text = text
        }
        return payload
    }

    /// The bar's part of a drag: it arms the zone and reports the docked app's icon or the shelf pill under the pointer.
    func barDragUpdated(_ info: any NSDraggingInfo, slot: DropSlot?, bar: NSWindow) -> NSDragOperation {
        self.bar = bar
        payload = Self.payload(from: info.draggingPasteboard)
        let accepted = slot.flatMap { accepts($0) ? $0 : nil }
        perform(machine.handle(.dragMoved(accepted)))
        return canAcceptDrop && accepted != nil ? .copy : []
    }

    func overlayDragUpdated(_ info: any NSDraggingInfo, slot: DropSlot?) -> NSDragOperation {
        payload = Self.payload(from: info.draggingPasteboard)
        let accepted = slot.flatMap { accepts($0) ? $0 : nil }
        perform(machine.handle(.dragMoved(accepted)))
        return canAcceptDrop && accepted != nil ? .copy : []
    }

    func dragExited() { perform(machine.handle(.dragExited)) }
    func dragEnded() { perform(machine.handle(.dragEnded)) }

    func drop(_ info: any NSDraggingInfo, slot: DropSlot?) -> Bool {
        payload = Self.payload(from: info.draggingPasteboard)
        let accepted = slot.flatMap { accepts($0) ? $0 : nil }
        let effects = machine.handle(.dropped(accepted))
        perform(effects)
        return effects.contains { if case .run = $0 { true } else { false } }
    }

    private var canAcceptDrop: Bool {
        switch machine.mode {
        case .armed, .hoveringSlot: true
        case .idle, .processing, .shelfOpen, .masked: false
        }
    }

    func accepts(_ slot: DropSlot) -> Bool {
        switch slot {
        case .dockedApp: return !payload.files.isEmpty || !payload.links.isEmpty
        case let .target(id):
            if id == DropTarget.BuiltIn.shelf.rawValue, DropShelfStore.shared.isMasked { return false }
            return target(id).map(payload.accepts) ?? false
        }
    }

    /// The target with `id`; the shelf widget's pill takes drops for the shelf even when the overlay leaves it out.
    private func target(_ id: String) -> DropTarget? {
        configuration.targets.first { $0.id == id } ?? (id == DropTarget.BuiltIn.shelf.rawValue ? .builtIn(.shelf) : nil)
    }

    /// The targets the overlay shows, without the shelf while it's masked.
    var targets: [DropTarget] {
        configuration.targets.filter { !(DropShelfStore.shared.isMasked && $0 == .builtIn(.shelf)) }
    }

    var processing: DropSlot? {
        if case let .processing(slot) = machine.mode { slot } else { nil }
    }

    // MARK: Effects

    private func perform(_ effects: [DropZoneStateMachine.Effect]) {
        for effect in effects {
            switch effect {
            case .showOverlay: showOverlay()
            case .hideOverlay:
                if let overlay { overlayMotion.hide(overlay, travel: overlayAtBottom ? -8 : 8, duration: 0.16) }
            case .highlight: break
            case let .startGraceTimer(seconds, timer):
                graceTimer?.cancel()
                graceTimer = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(seconds))
                    guard !Task.isCancelled, let self else { return }
                    perform(machine.handle(.graceEnded(timer)))
                }
            case let .run(slot):
                let payload = payload
                let bar = bar
                // The target that took the drop, even if a configuration loads before it runs.
                let target: DropTarget? = if case let .target(id) = slot { target(id) } else { nil }
                Task { [weak self] in
                    await self?.run(slot, target: target, payload: payload, bar: bar)
                    guard let self else { return }
                    perform(machine.handle(.processingFinished))
                }
            case .showShelf: showShelf()
            case .hideShelf: hideShelf()
            }
        }
    }

    private func run(_ slot: DropSlot, target: DropTarget?, payload: DropPayload, bar: NSWindow?) async {
        do {
            switch slot {
            case let .dockedApp(id):
                try await DockedApps.shared.openURLs(payload.files + payload.links, inDockedApp: id)
                let name = DockedApps.shared.listDockedApps().first { $0.id == id }?.name ?? "Docked App"
                FeedbackToast.shared.show("Opened in \(name)", symbol: "dock.rectangle", tone: .positive, bar: bar)
            case let .target(id):
                guard let target else { return }
                switch target {
                case .builtIn(.shelf):
                    try await DropShelfStore.shared.add(payload)
                    FeedbackToast.shared.show("Added to Shelf", detail: "\(DropShelfStore.shared.items.count) on shelf",
                                              symbol: "tray.and.arrow.down.fill", tone: .positive, bar: bar)
                case .builtIn(.copy):
                    DropPipes.copy(payload)
                    let label = !payload.files.isEmpty ? "Copied path" : payload.imageData != nil ? "Copied image" : "Copied text"
                    FeedbackToast.shared.show(label, symbol: "doc.on.clipboard.fill", tone: .positive, bar: bar)
                case .builtIn(.image):
                    let (outputs, failures) = try await DropPipes.convertImages(payload, settings: configuration.image,
                                                                                 folder: DropShelfStore.shared.folder)
                    if outputs.isEmpty, let failure = failures.first { throw failure }
                    let folder = DropShelfStore.shared.folder.standardizedFileURL
                    let owned = Set(outputs.filter { $0.deletingLastPathComponent().standardizedFileURL == folder }.map(\.standardizedFileURL))
                    DropShelfStore.shared.add(outputs.map { ShelfItem(.file($0)) }, owned: owned)
                    let format = configuration.image.format.displayName
                    let saved = "Saved \(outputs.count == 1 ? format : "\(outputs.count) \(format)s")"
                    if let failure = failures.first {
                        NSSound.beep()
                        FeedbackToast.shared.show("\(saved), \(failures.count) failed", detail: errorMessage(failure),
                                                  symbol: "exclamationmark.triangle.fill", tone: .warning, duration: 2.8, bar: bar)
                    } else {
                        FeedbackToast.shared.show(saved, detail: "Metadata stripped · Added to Shelf", symbol: "photo.badge.checkmark",
                                                  tone: .positive, bar: bar)
                    }
                case .builtIn(.share):
                    await share(payload, from: id)
                case .builtIn(.airDrop):
                    if DropPipes.airDrop(payload) {
                        FeedbackToast.shared.show("Opened AirDrop", symbol: "dot.radiowaves.up.forward", tone: .positive, bar: bar)
                    } else {
                        NSSound.beep()
                        FeedbackToast.shared.show("AirDrop unavailable", symbol: "exclamationmark.triangle.fill", tone: .warning, bar: bar)
                    }
                case let .script(script):
                    try await DropPipes.run(script, payload: payload)
                    FeedbackToast.shared.show("Ran \(script.title)", symbol: script.symbol ?? "terminal.fill", tone: .positive, bar: bar)
                }
            }
        } catch {
            NSSound.beep()
            let message = errorMessage(error)
            FileHandle.standardError.write(Data("Drop zone: \(message)\n".utf8))
            FeedbackToast.shared.show("Drop failed", detail: message, symbol: "exclamationmark.triangle.fill", tone: .warning, duration: 2.8, bar: bar)
        }
    }

    /// Opens the share menu over the slot and waits for a choice, so the overlay stays under it.
    private func share(_ payload: DropPayload, from id: String) async {
        guard let overlay, let view = overlay.contentView, let index = targets.firstIndex(where: { $0.id == id }) else { return }
        let picker = NSSharingServicePicker(items: DropPipes.shareItems(payload))
        let delegate = SharePickerDelegate()
        picker.delegate = delegate
        await withCheckedContinuation { continuation in
            delegate.chosen = { continuation.resume() }
            picker.show(relativeTo: DropZoneLayout.frame(ofSlot: index), of: view, preferredEdge: .minY)
        }
        _ = delegate
    }

    private func showOverlay() {
        let overlay = overlay ?? DropZoneOverlayPanel()
        self.overlay = overlay
        let mouse = NSEvent.mouseLocation
        guard let screen = bar?.screen ?? NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) else { return }
        let size = DropZoneLayout.size(slots: targets.count)
        let barFrame = bar?.frame ?? CGRect(x: screen.frame.minX, y: screen.visibleFrame.maxY, width: screen.frame.width, height: 0)
        let atBottom = barFrame.midY < screen.frame.midY
        overlayAtBottom = atBottom
        let x = min(max(mouse.x - size.width / 2, screen.frame.minX + 8), screen.frame.maxX - size.width - 8)
        let y = atBottom ? barFrame.maxY + 6 : barFrame.minY - 6 - size.height
        overlay.level = (bar?.level).map { NSWindow.Level($0.rawValue + 1) } ?? .statusBar
        let frame = NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
        overlayMotion.show(overlay, frame: frame, travel: atBottom ? -10 : 10, duration: 0.2)
    }

    private func showShelf() {
        let shelf = shelf ?? DropShelfPanel()
        self.shelf = shelf
        let size = DropShelfPanel.size
        let mouse = NSEvent.mouseLocation
        let anchorWindow = shelfAnchor?.window?.isVisible == true ? shelfAnchor?.window : nil
        let screen = anchorWindow?.screen ?? NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        guard let screen else { return }
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID).map(Int.init)
        let fallbackBar = displayID.flatMap { store?.barPanel($0) }
        let barWindow = anchorWindow ?? fallbackBar
        let anchor = anchorWindow.flatMap { window in
            shelfAnchor.map { window.convertToScreen($0.convert($0.bounds, to: nil)) }
        }
        let barFrame = barWindow?.frame
        let atBottom = (barFrame?.midY ?? anchor?.midY).map { $0 < screen.frame.midY } ?? false
        shelfAtBottom = atBottom
        let midX = anchor?.midX ?? mouse.x
        let x = min(max(midX - size.width / 2, screen.visibleFrame.minX + 8), screen.visibleFrame.maxX - size.width - 8)
        let rawY: CGFloat = if atBottom {
            (anchor?.maxY ?? barFrame?.maxY ?? screen.visibleFrame.minY) + 6
        } else {
            (anchor?.minY ?? barFrame?.minY ?? screen.visibleFrame.maxY) - 6 - size.height
        }
        let y = min(max(rawY, screen.visibleFrame.minY + 8), screen.visibleFrame.maxY - size.height - 8)
        shelf.level = (barWindow?.level).map { NSWindow.Level($0.rawValue + 1) } ?? .statusBar
        let frame = NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
        shelfMotion.show(shelf, frame: frame, travel: atBottom ? -10 : 10, duration: 0.2)
        // A click anywhere else closes the shelf, as a popup closes. A press that becomes a drag, such as of a file
        // in Finder, leaves it open to take the drop.
        outsideClicks.forEach(NSEvent.removeMonitor)
        pressedAt = nil
        outsideClicks = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown]) { event in
                let type = event.type
                MainActor.assumeIsolated { DropZone.shared.clickedOutside(type, at: NSEvent.mouseLocation) }
            },
            NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
                MainActor.assumeIsolated {
                    let zone = DropZone.shared
                    if event.window !== zone.shelf, event.window !== zone.shelfAnchor?.window { zone.closeShelf() }
                }
                return event
            },
        ].compactMap { $0 }
    }

    private func clickedOutside(_ type: NSEvent.EventType, at location: CGPoint) {
        switch type {
        case .leftMouseDown: pressedAt = location
        case .leftMouseUp:
            if let pressedAt, hypot(location.x - pressedAt.x, location.y - pressedAt.y) < 5 { closeShelf() }
            pressedAt = nil
        default: closeShelf()
        }
    }

    private func hideShelf() {
        outsideClicks.forEach(NSEvent.removeMonitor)
        outsideClicks = []
        if let shelf { shelfMotion.hide(shelf, travel: shelfAtBottom ? -8 : 8, duration: 0.15) }
    }
}

private final class SharePickerDelegate: NSObject, NSSharingServicePickerDelegate {
    var chosen: (() -> Void)?

    func sharingServicePicker(_ picker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        chosen?()
        chosen = nil
    }
}

/// The overlay of drop targets under the bar. It takes drags but never the keyboard.
final class DropZoneOverlayPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(origin: .zero, size: DropZoneLayout.size(slots: 1)), styleMask: [.nonactivatingPanel, .borderless],
                   backing: .buffered, defer: true)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        contentView = DropZoneOverlayView()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Finds the slot under a drag by the overlay's layout and passes the drag to the drop zone.
final class DropZoneOverlayView: NSView {
    init() {
        super.init(frame: .zero)
        registerForDraggedTypes(DropZone.pasteboardTypes)
        let host = NSHostingView(rootView: DropZoneOverlayContent())
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        subviews.first?.frame = bounds
    }

    private func slot(_ info: any NSDraggingInfo) -> DropSlot? {
        let targets = DropZone.shared.targets
        return DropZoneLayout.slot(at: convert(info.draggingLocation, from: nil), slots: targets.count).map { .target(targets[$0].id) }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard DropZone.takes(sender) else { return [] }
        return DropZone.shared.overlayDragUpdated(sender, slot: slot(sender))
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { DropZone.shared.dragExited() }
    override func draggingEnded(_ sender: any NSDraggingInfo) { DropZone.shared.dragEnded() }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { DropZone.shared.drop(sender, slot: slot(sender)) }
}

private struct DropZoneOverlayContent: View {
    private var zone: DropZone { .shared }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: DropZoneLayout.gap) {
            ForEach(Array(zone.targets.enumerated()), id: \.offset) { _, target in
                let slot = DropSlot.target(target.id)
                let accepts = zone.payload.accepts(target)
                let active = zone.machine.slot == slot && accepts
                let busy = zone.processing == slot
                let look = Self.look(of: target, payload: zone.payload, image: zone.configuration.image)
                VStack(spacing: 6) {
                    if busy {
                        ProgressView().controlSize(.small).frame(height: 24)
                    } else {
                        Image(systemName: look.symbol)
                            .font(.system(size: 21, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? Color.accentColor : .primary)
                            .offset(y: active && !reduceMotion ? -2 : 0)
                            .frame(height: 24)
                    }
                    Text(look.title)
                        .font(.system(size: 11, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? .primary : .secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
                .frame(width: DropZoneLayout.slotSize.width, height: DropZoneLayout.slotSize.height)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(active ? Color.accentColor.opacity(0.24) : Color.primary.opacity(0.06))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .pixelBorder(active ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.06))
                )
                .scaleEffect(active && !reduceMotion ? 1.05 : 1)
                .opacity(accepts ? 1 : 0.34)
                .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.18), value: active)
                .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.18), value: busy)
            }
        }
        .padding(DropZoneLayout.padding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).pixelBorder(Color.primary.opacity(0.14)))
    }

    static func look(of target: DropTarget, payload: DropPayload, image: DropImageSettings) -> (symbol: String, title: String) {
        switch target {
        case .builtIn(.shelf): ("tray.and.arrow.down", "Shelf")
        case .builtIn(.copy): ("doc.on.clipboard", payload.files.isEmpty ? "Copy Text" : "Copy Path")
        case .builtIn(.image): ("photo.badge.arrow.down", "Save \(image.format.displayName)")
        case .builtIn(.share): ("square.and.arrow.up", "Share…")
        case .builtIn(.airDrop): ("dot.radiowaves.up.forward", "AirDrop")
        case let .script(script): (script.symbol ?? "terminal", script.title)
        }
    }
}

/// The shelf's window, under its widget's pill.
final class DropShelfPanel: NSPanel {
    static let size = CGSize(width: 320, height: 360)

    init() {
        super.init(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.nonactivatingPanel, .borderless],
                   backing: .buffered, defer: true)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        contentView = NSHostingView(rootView: DropShelfView())
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The shelf's items, to drag out, copy or remove, and a drop area for more.
private struct DropShelfView: View {
    private var shelf: DropShelfStore { .shared }
    @State private var targeted = false
    @State private var hoveredID: UUID?
    @State private var copiedID: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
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
                        .contentTransition(.numericText())
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.85)))
                }
                Spacer()
                Button("Clear") {
                    withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.22)) {
                        shelf.clear()
                    }
                }
                .disabled(shelf.items.isEmpty)
            }
            .padding(.horizontal, 14)
            .frame(height: 42)
            Divider().opacity(0.45)
            if shelf.items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: targeted ? "tray.and.arrow.down.fill" : "tray.and.arrow.down")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(targeted ? Color.accentColor : .secondary)
                        .scaleEffect(targeted && !reduceMotion ? 1.12 : 1)
                    Text(targeted ? "Drop to add to Shelf" : "Drop files or links here, or anything at the top of the screen.")
                        .font(.callout)
                        .foregroundStyle(targeted ? .primary : .secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(targeted ? Color.accentColor.opacity(0.1) : Color.primary.opacity(0.03))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(targeted ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.12),
                                style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                )
                .padding(12)
                .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.2), value: targeted)
            } else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(shelf.items) { item in
                            row(item)
                                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                        }
                    }
                    .padding(8)
                }
                .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.22), value: shelf.items)
            }
        }
        .frame(width: DropShelfPanel.size.width, height: DropShelfPanel.size.height)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .pixelBorder(targeted ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.14))
        )
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.18), value: targeted)
        .dropDestination(for: URL.self) { urls, _ in
            shelf.add(urls.map { ShelfItem($0.isFileURL ? .file($0) : .link($0)) })
            return !urls.isEmpty
        } isTargeted: { targeted = $0 }
    }

    private func row(_ item: ShelfItem) -> some View {
        let hovered = hoveredID == item.id
        let copied = copiedID == item.id
        return HStack(spacing: 8) {
            icon(item).frame(width: 24, height: 24)
            Text(item.title).font(.system(size: 12.5)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            Button {
                shelf.copy(item)
                withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.18)) { copiedID = item.id }
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.2))
                    if copiedID == item.id {
                        withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.18)) { copiedID = nil }
                    }
                }
            } label: {
                Image(systemName: copied ? "checkmark.circle.fill" : "doc.on.doc")
                    .font(.system(size: 12.5))
                    .foregroundStyle(copied ? Color.green : .secondary)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .help(copied ? "Copied" : "Copy")
            Button {
                withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.2)) {
                    shelf.remove(item.id)
                }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .opacity(hovered ? 0.9 : 0.45)
            }
            .buttonStyle(.plain)
            .help("Remove")
        }
        .padding(.horizontal, 9)
        .frame(height: 36)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(hovered ? Color.primary.opacity(0.08) : .clear)
        )
        .contentShape(Rectangle())
        .onHover { isOver in hoveredID = isOver ? item.id : (hoveredID == item.id ? nil : hoveredID) }
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.15), value: hovered)
        .onDrag { provider(item) }
    }

    @ViewBuilder
    private func icon(_ item: ShelfItem) -> some View {
        switch item.content {
        case let .file(url): Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().scaledToFit()
        case .link: Image(systemName: "link").foregroundStyle(.secondary)
        case .text: Image(systemName: "text.alignleft").foregroundStyle(.secondary)
        }
    }

    private func provider(_ item: ShelfItem) -> NSItemProvider {
        switch item.content {
        case let .file(url): NSItemProvider(contentsOf: url) ?? NSItemProvider(object: url as NSURL)
        case let .link(url): NSItemProvider(object: url as NSURL)
        case let .text(text): NSItemProvider(object: text as NSString)
        }
    }
}

/// The Shelf widget's pill: a tray with how many items wait on the shelf, tucked away while masked.
struct DropShelfPillView: View {
    let appearance: WidgetAppearance
    let padding: EdgeInsets
    private var shelf: DropShelfStore { .shared }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if !shelf.isMasked {
            HStack(spacing: 4) {
                Image(systemName: shelf.items.isEmpty ? "tray" : "tray.full")
                    .font(.system(size: appearance.iconSize))
                    .contentTransition(.symbolEffect(.replace))
                if !shelf.items.isEmpty {
                    Text("\(shelf.items.count)")
                        .font(appearance.font)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.85)))
                }
            }
            .foregroundStyle(appearance.foreground)
            .padding(padding)
            .animation(reduceMotion ? nil : .easeInOutCubic(duration: 0.22), value: shelf.items.count)
            .accessibilityLabel(shelf.items.isEmpty ? "Shelf" : "Shelf, \(shelf.items.count) items")
        }
    }
}
