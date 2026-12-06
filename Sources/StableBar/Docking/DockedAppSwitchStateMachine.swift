import Foundation

/// How a switch from one docked app's window to another's plays out: preparing the new window, morphing the shape,
/// turning it around or toward the bar on a click, and where it lands. `DockedApps` performs its effects.
struct DockedAppSwitchStateMachine: StateMachine, Equatable {
    enum Path: Equatable, Sendable {
        /// StableBar's overlay morphs pictures of both windows.
        case picture
        /// The new app's real window takes the old one's frame and reshapes to its own.
        case frame
    }

    /// `from`'s window was out and `to`'s comes out; `target` is the app the shape heads for now, nil toward the bar.
    struct Pair: Equatable, Sendable {
        let from: String
        let to: String
        var target: String?
    }

    enum Mode: Equatable, Sendable {
        case idle
        /// Placing `to`'s hidden window and, for pictures, capturing both windows.
        case preparing(Pair)
        case morphing(Pair, Path)
        /// The shape settled and its app comes forward, or the pictures fade onto it.
        case landing(Pair, Path)
    }

    enum Event: Equatable {
        case start(from: String, to: String)
        /// The new window is ready to show along `Path`, or nil when it can't be placed.
        case prepared(Path?)
        /// A click or command brings out one of the switch's apps.
        case reveal(String)
        /// A click or command tucks one of the switch's apps away.
        case tuck(String)
        case settled
        /// The app the switch landed on is in front, with the pictures gone.
        case landed
        /// A reveal of the docked app `by`, which ends a landing on any other app.
        case overtaken(by: String)
        /// Another app came forward: the app the switch heads for goes toward the bar when `tucks`, as it would once out,
        /// and a landing ends.
        case anotherAppCameForward(tucks: Bool)
        /// An app of the switch quit or was undocked, its display went, or every docked app tucks at once.
        case cancel
    }

    enum Effect: Equatable {
        case prepare(from: String, to: String)
        /// Shows the shape over `from`'s window and hides `from`.
        case begin(from: String, to: String, path: Path)
        /// Turns the shape toward the app's frame, or toward the bar when nil.
        case aim(at: String?)
        /// `shown` is out and `hidden` are tucked away; `path` is nil when nothing had moved yet.
        case finish(shown: String?, hidden: [String], path: Path?)
        /// Reveals `to` and tucks `from` as if there were no switch.
        case fallBack(from: String, to: String)
        /// Hides both apps at once and takes the shape away.
        case clear([String], path: Path?)
        /// Takes `id` from those counted out, as the switch now tucks it.
        case handOff(String)
        /// Takes the pictures away at once and stops waiting for `shown` to come forward; the landing then hands its
        /// apps over without the switch.
        case interrupt(shown: String?)
    }

    /// A docked app as a reveal sees it, to tell whether the reveal switches from it.
    struct Candidate: Equatable, Sendable {
        let id: String
        let mode: DockedAppStateMachine.Mode
        let autoTuck: Bool
        let isActive: Bool
    }

    private(set) var mode = Mode.idle

    /// The switch's two apps, or none while no switch runs.
    var apps: [String] {
        switch mode {
        case .idle: []
        case let .preparing(pair), let .morphing(pair, _), let .landing(pair, _): [pair.from, pair.to]
        }
    }

    /// The apps whose reveals and tucks steer the switch rather than play on their own: none once it lands.
    var steered: [String] {
        if case .landing = mode { [] } else { apps }
    }

    /// The app the switch heads for or lands on, nil toward the bar or while no switch runs.
    var target: String? {
        switch mode {
        case .idle: nil
        case let .preparing(pair), let .morphing(pair, _), let .landing(pair, _): pair.target
        }
    }

    /// The docked app whose window a reveal of `target` at `placement` morphs from: one that is out on the same display,
    /// in front and tucks once another app comes forward. Nil when the target isn't running yet or is out itself.
    static func source(for target: String, at placement: DockedAppPlacement, targetRunning: Bool, among candidates: [Candidate]) -> String? {
        guard targetRunning else { return nil }
        if let own = candidates.first(where: { $0.id == target }), own.mode != .tucked, own.mode != .tucking { return nil }
        return candidates.first { candidate in
            guard candidate.id != target, candidate.autoTuck, candidate.isActive,
                  case let .revealed(out) = candidate.mode else { return false }
            return out.display == placement.display
        }?.id
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch (mode, event) {
        case let (.idle, .start(from, to)):
            mode = .preparing(Pair(from: from, to: to, target: to))
            return [.prepare(from: from, to: to)]
        case let (.preparing(pair), .prepared(path)):
            mode = .idle
            switch pair.target {
            case pair.to:
                guard let path else { return [.fallBack(from: pair.from, to: pair.to)] }
                mode = .morphing(pair, path)
                return [.begin(from: pair.from, to: pair.to, path: path)]
            case pair.from: return [.finish(shown: pair.from, hidden: [pair.to], path: nil)]
            default: return [.finish(shown: nil, hidden: [pair.from, pair.to], path: nil)]
            }
        case let (.preparing(pair), .reveal(id)):
            guard let next = pair.revealing(id) else { return [] }
            mode = .preparing(next)
            return []
        case let (.preparing(pair), .tuck(id)):
            guard id == pair.target else { return [] }
            mode = .preparing(Pair(from: pair.from, to: pair.to, target: nil))
            return []
        case let (.morphing(pair, path), .reveal(id)):
            guard let next = pair.revealing(id) else { return [] }
            mode = .morphing(next, path)
            return [.aim(at: id)]
        case let (.morphing(pair, path), .tuck(id)):
            guard id == pair.target else { return [] }
            mode = .morphing(Pair(from: pair.from, to: pair.to, target: nil), path)
            return [.aim(at: nil)]
        case let (.morphing(pair, path), .settled):
            mode = .landing(pair, path)
            return [.finish(shown: pair.target, hidden: [pair.from, pair.to].filter { $0 != pair.target }, path: path)]
        case (.landing, .landed):
            mode = .idle
            return []
        case let (.landing(pair, _), .overtaken(id)):
            guard id != pair.target else { return [] }
            mode = .idle
            return [.interrupt(shown: pair.target)]
        case let (.landing(pair, _), .anotherAppCameForward):
            mode = .idle
            return [.interrupt(shown: pair.target)]
        case let (.preparing(pair), .anotherAppCameForward(tucks)):
            guard tucks, let target = pair.target else { return [] }
            mode = .preparing(Pair(from: pair.from, to: pair.to, target: nil))
            return [.handOff(target)]
        case let (.morphing(pair, path), .anotherAppCameForward(tucks)):
            guard tucks, let target = pair.target else { return [] }
            mode = .morphing(Pair(from: pair.from, to: pair.to, target: nil), path)
            return [.handOff(target), .aim(at: nil)]
        case let (.preparing(pair), .cancel):
            mode = .idle
            return [.clear([pair.from, pair.to], path: nil)]
        case let (.morphing(pair, path), .cancel), let (.landing(pair, path), .cancel):
            mode = .idle
            return [.clear([pair.from, pair.to], path: path)]
        default:
            return []
        }
    }
}

private extension DockedAppSwitchStateMachine.Pair {
    /// The pair heading for `id` instead, or nil when `id` isn't one of its apps or is already where it heads.
    func revealing(_ id: String) -> Self? {
        guard id == from || id == to, id != target else { return nil }
        return Self(from: from, to: to, target: id)
    }
}

/// Which way a switch plays: pictures only when the widget asks for them and StableBar may already capture the screen,
/// since a click must never ask for access.
enum DockedAppSwitchPath {
    static func choose(morph: DockedAppMorph, capturesAllowed: Bool) -> DockedAppSwitchStateMachine.Path {
        morph == .picture && capturesAllowed ? .picture : .frame
    }

    /// Where the new window waits under the pictures while the first one hides: the part both windows share, which the
    /// shape covers all the way. Nil when they share too little for a window to shrink to.
    static func cover(from: CGRect, to: CGRect) -> CGRect? {
        let shared = from.intersection(to)
        guard !shared.isNull, shared.width >= 100, shared.height >= 100 else { return nil }
        return shared
    }

    /// What to ask a window for when it made `cover` into `placed`, as Terminal rounds to whole lines: `cover` less what
    /// stuck out, from the same top-left corner, in AppKit's coordinates.
    static func refit(_ cover: CGRect, placed: CGRect) -> CGRect {
        let width = cover.width - max(0, placed.width - cover.width)
        let height = cover.height - max(0, placed.height - cover.height)
        return CGRect(x: cover.minX, y: cover.maxY - height, width: width, height: height)
    }
}
