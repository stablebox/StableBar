import AppKit
@preconcurrency import ScreenCaptureKit
import SwiftUI

/// How a Workspaces widget's window preview looks and opens, from the bar it's on.
struct WorkspacePreviewLook {
    /// The widget's tooltip style, which the preview is drawn in.
    let style: WidgetStyle
    let glass: GlassSettings
    let gap: Double
    let position: BarPosition
    let accent: Color
    /// How long the pointer rests on a cell before the preview opens.
    let delay: Duration
    /// Whether the preview may grow out of the bar's flow surface, as popups that morph do.
    let morphs: Bool
    let motion: BarMotion
    /// Closes a popup opened on hover and tells whether the preview may open: not over a popup opened by a click, or
    /// while the bar is edited.
    let opens: @MainActor () -> Bool
}

/// A Workspaces widget's window previews: it times the waits `WorkspacePreviewState` asks for, captures the windows,
/// keeps the preview's window while it's open and runs what its tiles ask for.
@MainActor
final class WorkspacePreviews {
    /// How long the pointer rests on a cell before its windows are captured.
    private static let rest = Duration.milliseconds(150)
    /// The preview on screen, of whichever widget: one at a time, since each holds its bar shown while it's open.
    private(set) static weak var shown: WorkspacePreviews?

    private var state = WorkspacePreviewState()
    private var timer: Task<Void, Never>?
    private var capture: Task<Void, Never>?
    /// The cells the pointer reached, by workspace, which a preview opens under.
    private var anchors: [String: NSView] = [:]
    private var workspaces: [Workspace] = []
    private var store: WorkspaceStore?
    private var look: WorkspacePreviewLook?
    private var preview: WorkspacePreview?
    private var panel: NSPanel?
    private(set) weak var bar: BarPanel?
    /// The bar's flow surface, which draws the card's glass while the preview is open on it.
    private weak var flow: FlowTooltip?
    private var monitors: [Any] = []
    private var motion = WorkspacePreviewMotion.current
    /// Where the pointer was at its last move over a cell, and when it was last checked for heading into the preview.
    private var pointer: CGPoint?
    private var aimedFrom: CGPoint?
    /// The card's frame on screen, as last drawn.
    private var card: CGRect?
    /// Counts closes, so one that finishes after the preview opened again leaves it alone.
    private var closes = 0

    func hover(_ inside: Bool, over workspace: Workspace, anchor: NSView, store: WorkspaceStore, look: WorkspacePreviewLook) {
        if inside {
            anchors[workspace.name] = anchor
            self.store = store
            self.look = look
            aimedFrom = NSEvent.mouseLocation
            send(.entered(workspace.name, aiming: aiming(from: pointer)))
        } else {
            send(.exited(workspace.name))
        }
    }

    func moved() {
        pointer = NSEvent.mouseLocation
    }

    func hoverCard(_ inside: Bool) {
        send(inside ? .enteredPreview : .exitedPreview)
    }

    /// Takes the card's frame in its window, as SwiftUI draws it.
    func cardMoved(to frame: CGRect) {
        guard let panel else { return }
        card = CGRect(x: panel.frame.minX + frame.minX, y: panel.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
        holdCard()
    }

    func click(_ window: WorkspaceWindow) { send(.tileClicked(window.id)) }

    func close(_ window: WorkspaceWindow) { send(.closeClicked(window.id)) }

    func minimize(_ window: WorkspaceWindow) { send(.minimizeClicked(window.id)) }

    /// Follows the widget's workspaces: the preview shows its workspace's windows as they change.
    func update(_ workspaces: [Workspace]) {
        self.workspaces = workspaces
        guard let name = state.workspace else { return }
        guard let workspace = workspaces.first(where: { $0.name == name }), !workspace.windows.isEmpty else {
            send(.emptied)
            return
        }
        guard let preview, workspace != preview.workspace else { return }
        withAnimation(motion.move) { preview.workspace = workspace }
        if panel != nil { startCapture() }
    }

    func dragBegan(fromPreview: Bool) {
        send(.dragBegan(fromPreview: fromPreview))
    }

    /// A window drag ended and its image came to rest.
    func dragSettled() {
        let empty = workspaces.first { $0.name == preview?.workspace.name }?.windows.isEmpty != false
        send(.dragSettled(inPreview: card?.contains(NSEvent.mouseLocation) == true, empty: empty))
    }

    func removed() {
        send(.removed)
    }

    private func send(_ event: WorkspacePreviewState.Event) {
        perform(state.handle(event))
    }

    private func perform(_ effects: [WorkspacePreviewState.Effect]) {
        for effect in effects {
            switch effect {
            case .startRest:
                watchClicks()
                wait(min(Self.rest, look!.delay)) { .restEnded }
            case .startDelay:
                wait(max(look!.delay - Self.rest, .zero)) { .delayEnded }
            case .startGrace:
                // As long as a hover popup waits before it closes.
                wait(.milliseconds(200)) { .graceEnded }
            case .startAimCheck:
                wait(.milliseconds(100)) { [weak self] in
                    defer { self?.aimedFrom = NSEvent.mouseLocation }
                    return .aimChecked(aiming: self?.aiming(from: self?.aimedFrom) == true)
                }
            case .cancelTimer:
                timer?.cancel()
                timer = nil
            case let .capture(name):
                motion = .current
                preview = WorkspacePreview(workspace: workspace(named: name))
                startCapture()
            case let .show(name):
                show(name)
            case .hide:
                hide()
            case .end:
                end()
            case let .focus(id):
                if let window = window(id) { store!.focus(window) }
            case let .close(id):
                if let window = window(id) { store!.close(window, minimizing: false) }
            case let .minimize(id):
                if let window = window(id) { store!.close(window, minimizing: true) }
            }
        }
    }

    private func wait(_ duration: Duration, then event: @escaping @MainActor () -> WorkspacePreviewState.Event) {
        timer?.cancel()
        timer = Task {
            do {
                try await Task.sleep(for: duration)
                // A wait that ran out while the main thread was busy resumes after a later cancel.
                try Task.checkCancellation()
            } catch { return }
            send(event())
        }
    }

    private func aiming(from previous: CGPoint?) -> Bool {
        guard let previous, let card else { return false }
        return WorkspacePreviewState.aims(NSEvent.mouseLocation, from: previous, at: card)
    }

    private func workspace(named name: String) -> Workspace {
        workspaces.first { $0.name == name }!
    }

    private func window(_ id: Int) -> WorkspaceWindow? {
        preview?.workspace.windows.first { $0.id == id }
    }

    private func show(_ name: String) {
        let anchor = anchors[name]!
        let window = anchor.window!
        let cell = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let workspace = workspace(named: name)
        let preview = preview!
        if let panel {
            let x = cell.midX - panel.frame.minX
            closes += 1
            withAnimation(preview.presented ? motion.move : motion.open) {
                if x != preview.anchor { preview.direction = x > preview.anchor ? 1 : -1 }
                preview.anchor = x
                preview.workspace = workspace
                preview.presented = true
            }
            holdCard()
        } else {
            guard look!.opens() else {
                send(.refused)
                return
            }
            open(preview, under: cell, of: window)
        }
        startCapture()
    }

    private func open(_ preview: WorkspacePreview, under cell: CGRect, of window: NSWindow) {
        let look = look!
        let visible = window.screen!.visibleFrame
        let edge = popupAttachmentEdge(anchor: cell, window: window.frame, geometry: (window as? BarPanel)?.barGeometry, position: look.position)
        flow = look.morphs && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? (window as? BarPanel)?.flow : nil
        // The clock is shared, so the preview sets the motion the tongue springs with, as a popup does.
        if flow != nil { SpringClock.shared.motion = look.motion }
        // On the flow surface the card hangs from the strip, within its ends.
        let (minX, span) = flow?.span ?? (visible.minX, visible.width)
        let gap = flow == nil ? look.gap : 0
        let width = WorkspacePreviewLayout.maxWidth(onScreen: span)
        let rows = workspaces.map { workspace in
            WorkspacePreviewLayout.rows(workspace.windows.map { _ in WorkspacePreviewLayout.widest }, maxWidth: width).count
        }.max()!
        // The most rows a workspace's tiles take once captures widen them, their titles, the card's padding, and room for
        // its shadow and spring, as far as the screen allows.
        let height = min(CGFloat(rows) * (WorkspacePreviewLayout.tileHeight + 32) + 80 + gap,
                         look.position == .bottom ? visible.maxY - edge : edge - visible.minY)
        let panel = PassiveBarPanel(contentRect: NSRect(x: minX, y: look.position == .bottom ? edge : edge - height,
                                                        width: span, height: height),
                                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Workspace preview"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        // The bar's level, so a tile dragged out of it rides above the bar into a cell.
        panel.level = window.level
        panel.collectionBehavior = window.collectionBehavior
        panel.appearance = flow?.appearance ?? window.appearance
        preview.anchor = cell.midX - minX
        preview.presented = false
        let backgrounds = PopupBackgrounds()
        backgrounds.hidden = flow != nil
        let host = NSHostingView(rootView: WorkspacePreviewStage(preview: preview, look: look, store: store!, width: span, height: height,
                                                                 gap: gap, backgrounds: backgrounds, motion: motion, owner: self))
        host.sizingOptions = []
        panel.contentView = host
        Self.shown?.removed()
        Self.shown = self
        // Set before the first layout, which reports where the card is.
        self.panel = panel
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        bar = window as? BarPanel
        bar?.hover?.hold(.preview, true)
        // Drawn shrunk first, or SwiftUI has nothing to grow it from.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.preview === preview, self.panel != nil else { return }
            withAnimation(self.motion.open) { preview.presented = true }
            self.holdCard()
        }
    }

    /// Hangs the bar's flow surface under the card while the preview shows.
    private func holdCard() {
        guard let flow, let panel, let card, preview!.presented else { return }
        flow.hold(card: card, in: panel, cornerRadius: CGFloat(WidgetAppearance(look!.style, defaults: WidgetStyle()).cornerRadius),
                  anchor: anchors[state.workspace!]!)
    }

    private func hide() {
        capture?.cancel()
        closes += 1
        let close = closes
        guard let preview, panel != nil else {
            DispatchQueue.main.async { [weak self] in if self?.closes == close { self?.send(.hidden) } }
            return
        }
        preview.hovered = nil
        flow?.letGo(card: panel!)
        withAnimation(motion.close, completionCriteria: .logicallyComplete) {
            preview.presented = false
        } completion: { [weak self] in
            if self?.closes == close { self?.send(.hidden) }
        }
    }

    private func end() {
        timer?.cancel()
        timer = nil
        capture?.cancel()
        capture = nil
        if let panel { flow?.drop(card: panel) }
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
        if Self.shown === self { Self.shown = nil }
        preview = nil
        pointer = nil
        aimedFrom = nil
        card = nil
        bar?.hover?.hold(.preview, false)
        bar = nil
        flow = nil
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
    }

    private func startCapture() {
        capture?.cancel()
        guard let preview, store!.source.capturesWindows else { return }
        let windows = preview.workspace.windows
        let animation = motion.move
        capture = Task { await preview.capture(windows, animation: animation) }
    }

    /// A click anywhere but in the preview stops its wait or closes it; on a cell, the cell's own button then switches
    /// workspaces.
    private func watchClicks() {
        let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                if let self, event.window !== self.panel { self.send(.clicked) }
            }
            return event
        }
        let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.send(.clicked) }
        }
        monitors = [local, global].compactMap { $0 }
    }
}

/// What a preview shows: its workspace's windows, the captures that take their app icons' place as they arrive, and
/// the windows' sizes, which shape their tiles. Each preview has its own, so one opening again starts empty.
@MainActor @Observable
final class WorkspacePreview {
    var workspace: Workspace
    private(set) var thumbnails: [Int: NSImage]
    private(set) var sizes: [Int: CGSize]
    var hovered: Int?
    /// Open, or shrunk into its cell.
    var presented = true
    /// Which way the pointer went to the cell shown last, -1 left and 1 right, which the tiles slide.
    var direction: CGFloat = 0
    /// The middle of the shown cell, from the leading edge of the preview's window.
    var anchor: CGFloat = 0

    init(workspace: Workspace, thumbnails: [Int: NSImage] = [:], sizes: [Int: CGSize] = [:]) {
        self.workspace = workspace
        self.thumbnails = thumbnails
        self.sizes = sizes
    }

    /// Captures each of `windows` the window server shows and that has no capture yet, once, at the size of its tile.
    /// A window on another Space, minimized or of a hidden app isn't on screen, and its capture would be stale or empty,
    /// so its tile keeps its app's icon.
    func capture(_ windows: [WorkspaceWindow], animation: Animation) async {
        let windows = windows.filter { thumbnails[$0.id] == nil }
        guard !windows.isEmpty, CGPreflightScreenCaptureAccess(),
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return }
        let onScreen = Dictionary(content.windows.map { (Int($0.windowID), $0) }, uniquingKeysWith: { first, _ in first })
        for window in windows where !Task.isCancelled {
            guard let shown = onScreen[window.id] else { continue }
            let filter = SCContentFilter(desktopIndependentWindow: shown)
            let tile = CGSize(width: WorkspacePreviewLayout.width(of: shown.frame.size), height: WorkspacePreviewLayout.tileHeight)
            // As large as the tile it fills, which crops a window wider or narrower than tiles go.
            let fill = max(tile.width / shown.frame.width, tile.height / shown.frame.height)
            let size = CGSize(width: (shown.frame.width * fill).rounded(), height: (shown.frame.height * fill).rounded())
            let configuration = SCStreamConfiguration()
            configuration.width = Int(size.width * CGFloat(filter.pointPixelScale))
            configuration.height = Int(size.height * CGFloat(filter.pointPixelScale))
            configuration.showsCursor = false
            guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration),
                  !Task.isCancelled else { continue }
            withAnimation(animation) {
                sizes[window.id] = shown.frame.size
                thumbnails[window.id] = NSImage(cgImage: image, size: size)
            }
        }
    }
}
