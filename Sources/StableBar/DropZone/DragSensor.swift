import AppKit

/// Senses a drag from another app before it reaches the bar, so the bar can answer it on its way. macOS tells a window
/// about a drag only once the drag is over it, so while the left button is down after a press in another app, this reads
/// the drag pasteboard 60 times a second: a drag that starts writes to it, and its types say what it carries.
@MainActor
final class DragSensor {
    struct Reading: Equatable {
        /// The pointer, in screen coordinates.
        var location: CGPoint
        /// Whether the drag carries something the drop zone takes.
        var takeable: Bool
    }

    /// The mouse and the drag pasteboard; `live` reads macOS's.
    struct System {
        var pressed: @MainActor () -> Bool
        var changeCount: @MainActor () -> Int
        var types: @MainActor () -> [NSPasteboard.PasteboardType]
        var location: @MainActor () -> CGPoint
        /// Whether a press starts a timer that polls; without one, only `poll` reads.
        var ticks = true

        static var live: System {
            System(pressed: { NSEvent.pressedMouseButtons & 1 != 0 },
                   changeCount: { NSPasteboard(name: .drag).changeCount },
                   // Only the types: reading a drag's data from another app can ask the user for permission.
                   types: { NSPasteboard(name: .drag).types ?? [] },
                   location: { NSEvent.mouseLocation })
        }
    }

    /// Called on each tick of a drag, and with nil once when it ends.
    var onReading: ((Reading?) -> Void)?
    private(set) var isSensing = false
    private let system: System
    private var monitor: Any?
    private var timer: Timer?
    /// The drag pasteboard's change count when its types were last read, or at the press.
    private var countRead = 0
    /// Whether the drag carries something the zone takes, read again whenever the pasteboard changes.
    private var takeable: Bool?

    init(system: System = .live) {
        self.system = system
    }

    /// Watches for presses in other apps. StableBar's own presses never reach a global monitor, so its own drags, such as
    /// moving widgets or workspace windows, aren't sensed.
    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            MainActor.assumeIsolated { self?.pressBegan() }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        end()
    }

    func pressBegan() {
        // A release and the next press can both fall between two ticks: end the drag that the release ended.
        if takeable != nil { onReading?(nil) }
        countRead = system.changeCount()
        takeable = nil
        isSensing = true
        guard system.ticks, timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer.tolerance = 1.0 / 600
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func poll() {
        guard isSensing else { return }
        guard system.pressed() else {
            let wasDragging = takeable != nil
            end()
            if wasDragging { onReading?(nil) }
            return
        }
        let count = system.changeCount()
        if count != countRead {
            let types = system.types()
            // A drag clears the pasteboard before it writes to it, so an empty one is read again on the next tick.
            if !types.isEmpty { countRead = count }
            if !types.isEmpty || takeable != nil { takeable = !Set(types).isDisjoint(with: DropZone.pasteboardTypes) }
        }
        guard let takeable else { return }
        onReading?(Reading(location: system.location(), takeable: takeable))
    }

    private func end() {
        timer?.invalidate()
        timer = nil
        isSensing = false
        takeable = nil
    }
}
