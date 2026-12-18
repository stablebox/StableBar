import Foundation
import CryptoKit

struct RuntimeRequest: Codable {
    enum Action: String, Codable {
        case query, batch, reset, refresh, popup, openPopup, closePopup, focus, trigger, reload, customize, uninstallPackage, report, status, quit, hide, show, toggle
        case dock, palette, hud, shelf, reflex, sharing
        /// An event from a coding agent's hook, and a waiting hook asking for the user's answer, by its approval's `id`.
        case agent, agentAnswer
        /// The snippets and commands `StableBar --import` read, in its one edit, for the bar to add those it hasn't got.
        case importPalette
    }
    let action: Action
    var id: String?
    var version: String?
    var edits: [ConfigurationEdit]?
    var persist = false
    var environment: [String: String]?
    /// Seconds an `openPopup` stays open.
    var duration: Double?
    /// What a `dock` request does: `reveal`, `tuck`, or toggle without one; `open` or `close` for `palette`, toggle
    /// without one; `clear` or `dismiss` for `hud`; `open`, `close` or `clear` for `shelf`; `on`, `off`, `auto` or
    /// `toggle` for a `reflex`; `on` or `off` for `sharing`.
    var mode: String?
    var agentEvent: AgentHookRequest?
}

/// The command line exits with status 3 for it, so a script can tell it from a refused command.
struct BarNotRunning: LocalizedError {
    let url: URL
    var errorDescription: String? { "StableBar is not running with configuration \(url.path)." }
}

struct RuntimeResponse: Codable {
    var result: ConfigurationValue?
    var error: String?
}

@MainActor
final class RuntimeControl {
    private var port: CFMessagePort?
    private var source: CFRunLoopSource?
    private var url: URL?
    private var moveObserver: NSObjectProtocol?
    let handle: (RuntimeRequest) throws -> ConfigurationValue

    /// Posted after the configuration folder moves, such as into iCloud Drive. Commands find a bar by the path its
    /// configuration resolves to, so the bar names its port again.
    static let configurationFolderMoved = Notification.Name("StableBarConfigurationFolderMoved")

    init(handle: @escaping (RuntimeRequest) throws -> ConfigurationValue) { self.handle = handle }

    func start(url: URL) throws {
        var context = CFMessagePortContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        port = CFMessagePortCreateLocal(nil, Self.name(url) as CFString, { _, _, data, info in
            let input = data! as Data
            let output = MainActor.assumeIsolated {
                let control = Unmanaged<RuntimeControl>.fromOpaque(info!).takeUnretainedValue()
                let response: RuntimeResponse
                do {
                    let request = try JSONDecoder().decode(RuntimeRequest.self, from: input)
                    response = RuntimeResponse(result: try control.handle(request))
                } catch {
                    response = RuntimeResponse(error: errorMessage(error))
                }
                return try! JSONEncoder().encode(response)
            }
            return Unmanaged.passRetained(output as CFData)
        }, &context, nil)
        guard let port else { throw CommandFailure(message: "Another StableBar instance already controls this configuration.") }
        source = CFMessagePortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        self.url = url
        moveObserver = moveObserver ?? NotificationCenter.default.addObserver(
            forName: Self.configurationFolderMoved, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let url = self.url else { return }
                    self.stop()
                    try? self.start(url: url)
                }
            }
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CFMessagePortInvalidate(port) }
        source = nil
        port = nil
    }

    static func send(_ request: RuntimeRequest, url: URL) throws -> ConfigurationValue {
        guard let remote = CFMessagePortCreateRemote(nil, name(url) as CFString) else {
            throw BarNotRunning(url: url)
        }
        var reply: Unmanaged<CFData>?
        let status = CFMessagePortSendRequest(remote, 1, try JSONEncoder().encode(request) as CFData,
                                             5, 10, CFRunLoopMode.defaultMode.rawValue, &reply)
        guard status == kCFMessagePortSuccess, let reply else {
            throw CommandFailure(message: "StableBar control request failed (\(status)).")
        }
        let response = try JSONDecoder().decode(RuntimeResponse.self, from: reply.takeRetainedValue() as Data)
        if let error = response.error { throw CommandFailure(message: error) }
        return response.result!
    }

    static func isRunning(url: URL) -> Bool {
        CFMessagePortCreateRemote(nil, name(url) as CFString) != nil
    }

    private static func name(_ url: URL) -> String {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        let hash = SHA256.hash(data: Data(path.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return "com.stablebar.control.\(getuid()).\(hash)"
    }
}
