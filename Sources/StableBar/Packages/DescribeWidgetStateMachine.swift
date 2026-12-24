import Foundation

/// Whether a widget is being written, what its writer said instead of writing one, and what went wrong. Its owner,
/// `DescribedWidgets`, asks the writer, checks and installs what it answers, and reports back.
struct DescribeWidgetStateMachine: StateMachine, Equatable {
    /// One version of a described widget.
    struct Version: Equatable, Sendable {
        let id: String
        let version: String
    }

    struct Request: Equatable, Sendable {
        /// What the person wrote. Empty for a fix they asked for with a click.
        let text: String
        /// The version the request changes. Nil for a new widget.
        var changing: Version?
        /// The part of its preview the text is about.
        var part: Part?
        /// What it stopped with on the bar, to fix.
        var error: String?
        var writer = WidgetWriter.claude
        /// The ID of the writer's model. Nil for its usual one.
        var model: String?
        /// How long that thinks. Nil for its usual time.
        var effort: WidgetWriter.Effort?
        /// What was said about it before, oldest first.
        var earlier: [Exchange] = []
    }

    /// What the person wrote, and what the writer said instead of writing a widget.
    struct Exchange: Equatable, Sendable {
        let text: String
        let reply: String
    }

    /// A block of a widget, which the person pointed at.
    struct Part: Equatable, Sendable {
        let name: String
        let block: ConfigurationValue
    }

    /// An answer StableBar refused, and why, for its writer to correct.
    struct Refusal: Equatable, Sendable {
        let answer: String
        let error: String
    }

    enum Mode: Equatable, Sendable {
        case idle
        /// `correcting` is the refused answer that went back.
        case writing(Request, correcting: Refusal?)
        /// The version waits to be looked at and put on the bar.
        case written(Request, Version)
        /// The writer wrote no widget, and says why.
        case answered(Request, reply: String)
        case failed(Request, error: String)
    }

    enum Event: Equatable {
        case ask(Request)
        case refused(Refusal)
        case installed(Version)
        case answered(String)
        case failed(String)
        /// A version went on the bar.
        case used(Version)
        case cancel
    }

    enum Effect: Equatable {
        case ask(Request, correcting: Refusal?)
        case stop
    }

    private(set) var mode = Mode.idle

    /// What is being worked on.
    var request: Request? {
        if case let .writing(request, _) = mode { request } else { nil }
    }

    /// What is being worked on, or was last.
    var lastRequest: Request? {
        switch mode {
        case .idle: nil
        case let .writing(request, _), let .written(request, _), let .answered(request, _), let .failed(request, _): request
        }
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch (mode, event) {
        case (.writing, .ask):
            return []
        case let (_, .ask(asked)):
            var request = asked
            switch mode {
            case let .answered(last, reply) where last.changing == asked.changing:
                request.earlier = last.earlier + [Exchange(text: last.text, reply: reply)]
            case let .failed(last, _) where last.changing == asked.changing:
                request.earlier = last.earlier
            default: break
            }
            mode = .writing(request, correcting: nil)
            return [.ask(request, correcting: nil)]
        case let (.writing(request, correcting), .refused(refusal)):
            // In a chat app, the person decides how often to try.
            guard correcting == nil || request.writer == .chat else {
                mode = .failed(request, error: "The widget it wrote doesn’t work in StableBar, also after a second try: \(refusal.error)")
                return []
            }
            mode = .writing(request, correcting: refusal)
            return [.ask(request, correcting: refusal)]
        case let (.writing(request, _), .installed(version)):
            mode = .written(request, version)
            return []
        case let (.writing(request, _), .answered(reply)):
            mode = .answered(request, reply: reply)
            return []
        case let (.writing(request, _), .failed(error)):
            mode = .failed(request, error: error)
            return []
        case (.writing, .cancel):
            mode = .idle
            return [.stop]
        case (.answered, .cancel), (.failed, .cancel):
            mode = .idle
            return []
        case let (.written(_, version), .used(used)) where version == used:
            mode = .idle
            return []
        case (_, .refused), (_, .installed), (_, .answered), (_, .failed), (_, .used), (_, .cancel):
            return []
        }
    }
}
