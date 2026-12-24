import AppKit

/// The command-line tool of a coding agent that StableBar runs itself. Every feature finds, installs and signs in to one
/// through this.
enum AgentTool: String, CaseIterable, Sendable {
    case claude, codex, antigravity

    var name: String { AgentKind(rawValue: rawValue)!.name }

    var maker: String {
        switch self {
        case .claude: "Anthropic"
        case .codex: "OpenAI"
        case .antigravity: "Google"
        }
    }

    /// The one the user's terminal runs, or nil when it isn't on this Mac. Run it with `terminalEnvironment`.
    var executable: URL? {
        let path = terminalEnvironment["PATH"]!
        switch self {
        case .claude: return executableFile(named: "claude", path: path)
        case .codex:
            if let codex = executableFile(named: "codex", path: path) { return codex }
            // The ChatGPT app brings a copy.
            let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex")
            return app.flatMap { executableFile(named: "codex", path: $0.appending(path: "Contents/Resources/codex-cli/bin").path) }
        case .antigravity: return executableFile(named: "agy", path: path)
        }
    }

    /// Its maker's own installer, which puts it in `~/.local/bin`, then its sign-in.
    var installCommand: String {
        switch self {
        case .claude: "curl -fsSL https://claude.ai/install.sh | bash && ~/.local/bin/claude auth login"
        case .codex: "curl -fsSL https://chatgpt.com/codex/install.sh | CODEX_NON_INTERACTIVE=1 sh && ~/.local/bin/codex login"
        case .antigravity: "curl -fsSL https://antigravity.google/cli/install.sh | bash && ~/.local/bin/agy login"
        }
    }

    /// Its own sign-in.
    var signInCommand: String {
        CommandLineTool.quoted(executable?.path ?? "") + (self == .claude ? " auth login" : " login")
    }
}
