import AppKit
import SwiftUI

/// Runs the floating notes window: a panel above every app and Space that takes typing without bringing StableBar to
/// the front. `FloatingNotesStateMachine` decides what it shows and when to save; this owner holds the panel, the save
/// timer and the files in `FloatingNotesFolder`.
@MainActor @Observable
final class FloatingNotes {
    static var shared = FloatingNotes()
    /// The window's size until it's resized.
    static let size = CGSize(width: 380, height: 420)

    private(set) var machine = FloatingNotesStateMachine()
    /// Whether the card is drawn full size and opaque, which springs after the panel shows and before it hides.
    private(set) var presented = false
    /// Squeezes the card, and lets it spring back, when switching notes runs past the first or the last; with Reduce
    /// Motion it dims the card instead.
    private(set) var edgePush: CGFloat = 0
    @ObservationIgnored private let folder: FloatingNotesFolder
    @ObservationIgnored private var panel: PopupPanel?
    @ObservationIgnored private var keys: Any?
    @ObservationIgnored private var saveTimer: Task<Void, Never>?
    @ObservationIgnored private var saving = LatestWrite<FloatingNotesStateMachine.Changes>()
    /// Called once the saves under way have finished, so StableBar can quit.
    @ObservationIgnored private var saved: (@MainActor () -> Void)?

    init(folder: FloatingNotesFolder = FloatingNotesFolder(url: FloatingNotesFolder.root)) {
        self.folder = folder
    }

    /// Reads the notes saved, once.
    func load() { send(.load) }
    func toggle() { send(.toggle(at: .now)) }
    /// Shows note `id`; a window already shown takes the keyboard back from the app in front.
    func show(_ id: String) {
        send(.show(id, at: .now))
        if machine.isShown { panel?.makeKeyAndOrderFront(nil) }
    }
    func newNote() {
        send(.newNote(at: .now))
        if machine.isShown { panel?.makeKeyAndOrderFront(nil) }
    }
    func delete(_ id: String) { send(.delete(id, at: .now)) }
    func edit(_ text: String) { send(.edit(text)) }
    func step(_ delta: Int) { send(.step(delta)) }

    /// Calls `done` once the changes typed and the saves under way are saved; false when nothing waits, and `done`
    /// isn't called.
    func finishSaving(done: @escaping @MainActor () -> Void) -> Bool {
        send(.flush)
        guard saving.mode != .idle else { return false }
        saved = done
        return true
    }

    /// Shows the first of `texts` without a window or files, for a scene drawn offscreen.
    func showSample(_ texts: [String]) {
        _ = machine.handle(.load)
        _ = machine.handle(.loaded(texts.enumerated().map { .init(id: String($0.offset), text: $0.element) }))
        _ = machine.handle(.show(nil, at: .now))
        presented = true
    }

    private func send(_ event: FloatingNotesStateMachine.Event) {
        perform(machine.handle(event))
    }

    private func perform(_ effects: [FloatingNotesStateMachine.Effect]) {
        for effect in effects {
            switch effect {
            case .load:
                let folder = folder
                Task {
                    let (notes, failures) = (try? await BlockingWork.run { folder.load() }) ?? ([], [])
                    if !failures.isEmpty {
                        FeedbackToast.shared.show("Couldn’t read some of your notes", detail: failures.joined(separator: "\n"), symbol: "note.text",
                                                  tone: .warning)
                    }
                    send(.loaded(notes))
                }
            case .show: show()
            case .hide: hide()
            case let .startSaveTimer(timer):
                saveTimer?.cancel()
                saveTimer = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(1), tolerance: .milliseconds(100))
                    guard !Task.isCancelled else { return }
                    self?.send(.paused(timer))
                }
            case let .save(changes):
                saveTimer?.cancel()
                saveTimer = nil
                save(saving.handle(.set(changes)))
            case .edge:
                NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
                withAnimation(.snappy(duration: 0.12)) { edgePush = 1 } completion: {
                    withAnimation(.spring(duration: 0.3, bounce: 0.4)) { self.edgePush = 0 }
                }
            }
        }
    }

    /// Writes the notes off the main thread; while one save runs, only the latest waits, which holds every change not
    /// saved yet.
    private func save(_ effects: [LatestWrite<FloatingNotesStateMachine.Changes>.Effect]) {
        for case let .write(changes) in effects {
            let folder = folder
            Task {
                do {
                    try await BlockingWork.run { try folder.save(changes) }
                    send(.saved(changes))
                } catch {
                    FeedbackToast.shared.show("Couldn’t save your notes", detail: errorMessage(error), symbol: "note.text", tone: .warning)
                }
                save(saving.handle(.finished))
                if saving.mode == .idle, let saved {
                    self.saved = nil
                    saved()
                }
            }
        }
    }

    private var animation: Animation {
        CommandPalette.shared.motion.feel.reduced ? .easeOut(duration: 0.15) : .spring(duration: 0.3, bounce: 0.2)
    }

    private func show() {
        let panel = panel ?? makePanel()
        self.panel = panel
        panel.appearance = CommandPalette.shared.look.windowAppearance
        panel.makeKeyAndOrderFront(nil)
        withAnimation(animation) { presented = true }
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.handleKey(event) ?? false } ? nil : event
        }
    }

    private func hide() {
        if let keys { NSEvent.removeMonitor(keys) }
        keys = nil
        withAnimation(animation) { presented = false } completion: {
            // Shown again while it faded out.
            guard !self.machine.isShown else { return }
            self.panel?.orderOut(nil)
        }
    }

    private func makePanel() -> PopupPanel {
        let panel = PopupPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Floating Notes"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.minSize = NSSize(width: 260, height: 180)
        panel.onEscape = { [weak self] in self?.send(.hide) }
        panel.contentView = PopupRevealView(content: NSHostingView(rootView: FloatingNotesView(notes: self, palette: .shared)), size: Self.size)
        let edges = PopupResizeEdges(frame: panel.contentView!.bounds, inset: 0) { panel, frame in
            panel.setFrame(frame, display: true)
        }
        edges.resizable = .all
        panel.contentView!.addSubview(edges)
        panel.resizeEdges = edges
        if !panel.setFrameUsingName(Self.frameName), let visible = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: visible.maxX - Self.size.width - 24, y: visible.maxY - 24))
        }
        panel.setFrameAutosaveName(Self.frameName)
        return panel
    }

    private static let frameName = "StableBarFloatingNotes"

    /// ⌘N makes a note, ⌘[ and ⌘] switch to the one before or after, and ⇧⌘⌫ deletes the one shown; Escape, which the
    /// panel takes itself, hides the window.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard event.window === panel else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch (modifiers, event.charactersIgnoringModifiers) {
        case ([.command], "n"): newNote()
        case ([.command], "["): send(.step(-1))
        case ([.command], "]"): send(.step(1))
        // Held down, the keys would delete one note after another.
        case ([.command, .shift], _) where event.keyCode == 51: if !event.isARepeat { delete(machine.note!.id) }
        default: return false
        }
        return true
    }
}

/// The folder that holds each note as a Markdown file of its own, readable only by its user.
struct FloatingNotesFolder: Sendable {
    static let root = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Application Support/StableBar/Notes", directoryHint: .isDirectory)

    let url: URL

    /// The notes saved, newest first, none when nothing was saved, and why each note that couldn't be read wasn't.
    func load() -> (notes: [FloatingNotesStateMachine.Note], failures: [String]) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return ([], []) }
        var notes: [FloatingNotesStateMachine.Note] = []
        var failures: [String] = []
        for name in names.filter({ $0.hasSuffix(".md") }).sorted(by: >) {
            do {
                notes.append(.init(id: String(name.dropLast(3)), text: try String(contentsOf: url.appending(path: name), encoding: .utf8)))
            } catch {
                failures.append("\(name): \(errorMessage(error))")
            }
        }
        return (notes, failures)
    }

    /// Writes the notes changed and removes the files of the notes deleted or emptied. Other files stay as they are, such
    /// as notes another StableBar saved or ones that couldn't be read.
    func save(_ changes: FloatingNotesStateMachine.Changes) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for note in changes.written {
            let file = url.appending(path: "\(note.id).md")
            try Data(note.text.utf8).write(to: file, options: .atomic)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        // A note deleted or emptied before it was ever saved has no file.
        for id in changes.removed where manager.fileExists(atPath: url.appending(path: "\(id).md").path) {
            try manager.removeItem(at: url.appending(path: "\(id).md"))
        }
    }
}
