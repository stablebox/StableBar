import AppKit

/// A link without the parameters that only track where it was shared or clicked, such as `utm_source` or `fbclid`.
enum CleanURL {
    private static let prefixes = ["utm_", "pk_", "mtm_", "hsa_", "_hs", "mc_", "oly_", "vero_"]
    private static let names: Set = [
        "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "twclid", "ttclid", "igshid", "igsh", "si",
        "mkt_tok", "li_fat_id", "epik", "s_cid", "rb_clickid", "wickedid", "_ga", "_gl", "_openstat", "ref_src", "ref_url", "spm",
    ]

    /// `url` without its tracking parameters, and how many it had.
    static func clean(_ url: URL) -> (url: URL, removed: Int) {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false), let items = components.percentEncodedQueryItems else {
            return (url, 0)
        }
        let kept = items.filter { item in
            let name = (item.name.removingPercentEncoding ?? item.name).lowercased()
            return !names.contains(name) && !prefixes.contains { name.hasPrefix($0) }
        }
        guard kept.count != items.count else { return (url, 0) }
        components.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        return (components.url ?? url, items.count - kept.count)
    }
}

/// Reads the front tab of a browser and runs JavaScript in it, through AppleScript, which macOS asks once per browser
/// to allow. Firefox and its relatives have no such dictionary.
enum BrowserScripting {
    enum Family: Equatable, Sendable {
        /// Safari's dictionary: a front document with a URL, and `do JavaScript`.
        case safari
        /// Chrome's dictionary, which Chromium browsers share: tabs with a URL, and `execute … javascript`.
        case chromium
    }

    static func family(_ bundleID: String) -> Family? {
        switch bundleID {
        case "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.kagi.kagimacOS": .safari
        case "com.google.Chrome", "com.google.Chrome.canary", "com.microsoft.edgemac", "company.thebrowser.Browser", "company.thebrowser.dia",
             "com.brave.Browser", "com.operasoftware.Opera", "com.vivaldi.Vivaldi", "org.chromium.Chromium", "com.ardia.browser": .chromium
        default: nil
        }
    }

    /// `text` as an AppleScript string.
    static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// The address of the front tab of the browser `bundleID`.
    static func frontURL(of bundleID: String) async throws -> URL {
        let script = switch family(bundleID) {
        case .safari: "return URL of front document"
        case .chromium: "return URL of active tab of front window"
        case nil: throw BrowserScriptingError.unsupported
        }
        let text = try await tell(bundleID, script).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), url.scheme != nil else { throw BrowserScriptingError.noPage }
        return url
    }

    /// Runs `javascript` in the front tab of the browser `bundleID` and returns what it gives back.
    static func run(javascript: String, in bundleID: String) async throws -> String {
        let script = switch family(bundleID) {
        case .safari: "do JavaScript \(quoted(javascript)) in front document"
        case .chromium: "execute active tab of front window javascript \(quoted(javascript))"
        case nil: throw BrowserScriptingError.unsupported
        }
        return try await tell(bundleID, script).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func tell(_ bundleID: String, _ script: String) async throws -> String {
        do {
            // Long enough for the person to answer macOS's request to allow it.
            let output = try await runCommand("/usr/bin/osascript", arguments: ["-e", "tell application id \(quoted(bundleID)) to \(script)"],
                                              timeout: 60)
            return String(decoding: output, as: UTF8.self)
        } catch let failure as CommandFailure {
            let message = String(decoding: failure.stderr, as: UTF8.self)
            if message.contains("-1743") { throw BrowserScriptingError.notAllowed }
            if message.localizedCaseInsensitiveContains("JavaScript") { throw BrowserScriptingError.javaScriptOff }
            throw failure
        }
    }
}

enum BrowserScriptingError: Error, Equatable {
    case unsupported, notAllowed, javaScriptOff, noPage
}

/// The contextual HUD's browser buttons: a clean copy of the front tab's address, and Picture in Picture.
@MainActor
enum HUDBrowser {
    static func copyCleanURL(of app: NSRunningApplication) {
        guard let bundleID = app.bundleIdentifier else { return }
        let name = app.localizedName ?? "the browser"
        Task {
            do {
                let cleaned = CleanURL.clean(try await BrowserScripting.frontURL(of: bundleID))
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(cleaned.url.absoluteString, forType: .string)
                let detail = (cleaned.url.host() ?? "") + cleaned.url.path()
                FeedbackToast.shared.show(cleaned.removed > 0 ? "Copied clean link" : "Copied link",
                                          detail: cleaned.removed > 0 ? "\(detail) · \(cleaned.removed) tracking removed" : detail,
                                          symbol: "link", tone: .positive)
            } catch {
                show(error, name: name, action: "copy the link")
            }
        }
    }

    /// Prefers the browser's own Picture in Picture menu item, then asks the page's playing video, or its largest.
    static func pictureInPicture(in app: NSRunningApplication) {
        guard let bundleID = app.bundleIdentifier else { return }
        let name = app.localizedName ?? "the browser"
        let pid = app.processIdentifier
        Task {
            let menus = await MenuCommands.read(pid: pid)
            if let item = menus.first(where: { $0.isEnabled && MenuCommands.normalized($0.title).contains("picture in picture") }) {
                MenuCommands.press(item.element)
                return
            }
            do {
                switch try await BrowserScripting.run(javascript: pictureInPictureScript, in: bundleID) {
                case "none": FeedbackToast.shared.show("No video on this page", symbol: "pip", tone: .neutral)
                case "exit": FeedbackToast.shared.show("Picture in Picture closed", symbol: "pip.exit", tone: .neutral)
                default: break
                }
            } catch {
                show(error, name: name, action: "start Picture in Picture")
            }
        }
    }

    private static let pictureInPictureScript = """
    (() => {
      if (document.pictureInPictureElement) { document.exitPictureInPicture(); return 'exit'; }
      const videos = [...document.querySelectorAll('video')];
      const video = videos.find(v => !v.paused) || videos.sort((a, b) => b.clientWidth * b.clientHeight - a.clientWidth * a.clientHeight)[0];
      if (!video) return 'none';
      if (video.webkitSetPresentationMode) { video.webkitSetPresentationMode('picture-in-picture'); return 'ok'; }
      video.requestPictureInPicture().catch(() => {});
      return 'ok';
    })()
    """

    private static func show(_ error: Error, name: String, action: String) {
        switch error as? BrowserScriptingError {
        case .unsupported:
            FeedbackToast.shared.show("\(name) can’t \(action) from StableBar", symbol: "exclamationmark.triangle.fill", tone: .warning)
        case .notAllowed:
            FeedbackToast.shared.show("Allow StableBar to control \(name)", detail: "Privacy & Security › Automation",
                                      symbol: "hand.raised.fill", tone: .warning)
        case .javaScriptOff:
            FeedbackToast.shared.show("Turn on JavaScript from Apple Events in \(name)", detail: "Its Develop or View › Developer menu",
                                      symbol: "hand.raised.fill", tone: .warning)
        case .noPage:
            FeedbackToast.shared.show("No page in front", symbol: "link", tone: .neutral)
        case nil:
            FeedbackToast.shared.show("Couldn’t \(action)", detail: errorMessage(error), symbol: "exclamationmark.triangle.fill", tone: .warning)
        }
    }
}
