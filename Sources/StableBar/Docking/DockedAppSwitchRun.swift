import CoreGraphics

/// What one switch between docked apps moves: the shape from the window that was out to the new one's frame, how far it
/// has faded from one window's picture to the other's, and the work that steps them. `DockedApps` owns it while the
/// switch runs.
@MainActor
final class DockedAppSwitchRun {
    let from: String
    let to: String
    let pids: [String: pid_t]
    /// Where each app's window slides out when nothing else moved it.
    let placements: [String: DockedAppPlacement]
    /// Each window's frame in AppKit's coordinates: the new app's placement, and where the window that was out really is.
    var frames: [String: CGRect]
    let atBottom: Bool
    let reduceMotion: Bool
    var path: DockedAppSwitchStateMachine.Path?
    private(set) var shape: FrameSpring
    /// 0 shows the picture of the window that was out, 1 the new one's.
    private(set) var fade = SpringValue(value: 0, target: 1)
    private(set) var opacity = SpringValue(value: 1, target: 1)
    var motion: Task<Void, Never>?
    /// The windows' pictures for the picture morph, and what shows them.
    var pictures: (from: CGImage, to: CGImage)?
    var overlay: DockedAppMorphOverlay?
    /// Whether the new app came forward under the pictures. Until then, hiding it races the step bringing it forward.
    var cameForward = false

    init(from: String, to: String, pids: [String: pid_t], placements: [String: DockedAppPlacement], atBottom: Bool,
         reduceMotion: Bool) {
        self.from = from
        self.to = to
        self.pids = pids
        self.placements = placements
        self.atBottom = atBottom
        self.reduceMotion = reduceMotion
        frames = placements.mapValues(\.frame)
        let start = frames[from] ?? .zero
        shape = FrameSpring(from: start, to: frames[to] ?? start)
    }

    /// Starts the shape at the window that was out, heading for the new one.
    func begin() {
        let start = frames[from] ?? .zero
        shape = FrameSpring(from: start, to: frames[to] ?? start)
        fade = SpringValue(value: 0, target: 1)
        opacity = SpringValue(value: 1, target: 1)
    }

    /// Heads for the app's window, or, when nil, slides toward the bar from where the shape is and fades out.
    func aim(at id: String?) {
        guard let id, let frame = frames[id] else {
            shape.target = shape.frame.offsetBy(dx: 0, dy: atBottom ? -DockedApps.slide : DockedApps.slide)
            opacity.target = 0
            return
        }
        shape.target = frame
        fade.target = id == to ? 1 : 0
        opacity.target = 1
    }

    func step(by seconds: Double) {
        shape.step(by: seconds, motion: .switchMorph)
        fade.step(by: seconds, motion: .switchMorph)
        opacity.step(by: seconds, motion: .switchMorph)
    }

    /// Under Reduce Motion the pictures stay where their windows are and only fade.
    var isSettled: Bool {
        (reduceMotion || shape.isSettled) && fade.isSettled(within: 0.01) && opacity.isSettled(within: 0.01)
    }
}
