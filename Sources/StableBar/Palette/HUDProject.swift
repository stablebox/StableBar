import AppKit
@preconcurrency import ApplicationServices

/// Where the project of a front window is: the file or folder its document names, such as an editor's open file or a
/// terminal's working directory, or the path its title shows.
enum ProjectFolder {
    /// The file or folder the window names, which may not exist. `document` is the window's `AXDocument`.
    static func candidate(document: String?, title: String?, home: String) -> URL? {
        if let document, !document.isEmpty {
            guard let url = URL(string: document), url.isFileURL else { return nil }
            return url
        }
        guard let title, let match = title.firstMatch(of: #/(?:^|\s)(~(?:/\S*)?|/\S+)/#) else { return nil }
        let path = String(match.output.1)
        return URL(filePath: path.hasPrefix("~") ? home + path.dropFirst() : path)
    }

    /// The folder of the front window of the app `pid`, if it names one that exists. It waits on the app.
    static func read(pid: pid_t) -> URL? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let window = value as! AXUIElement
        func string(_ name: String) -> String? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(window, name as CFString, &value) == .success ? value as? String : nil
        }
        guard let candidate = candidate(document: string(kAXDocumentAttribute), title: string(kAXTitleAttribute),
                                        home: NSHomeDirectory()) else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory) else { return nil }
        return isDirectory.boolValue ? candidate : candidate.deletingLastPathComponent()
    }
}

/// A git repository's state as `git status --porcelain=v2 --branch` tells it.
struct GitStatus: Equatable, Sendable {
    /// The branch, or the commit's first seven characters when none is checked out.
    let branch: String
    /// The commit checked out, or nil before the first one.
    let commit: String?
    /// The files changed, staged or not, and those git doesn't track yet.
    let changes: Int
    let ahead: Int
    let behind: Int

    init(branch: String, commit: String?, changes: Int, ahead: Int, behind: Int) {
        self.branch = branch
        self.commit = commit
        self.changes = changes
        self.ahead = ahead
        self.behind = behind
    }

    init?(porcelain: String) {
        var head: String?, commit: String?, changes = 0, ahead = 0, behind = 0
        for line in porcelain.split(separator: "\n") {
            guard line.hasPrefix("# ") else {
                changes += 1
                continue
            }
            let parts = line.dropFirst(2).split(separator: " ")
            switch parts.first {
            case "branch.oid": commit = parts.dropFirst().first.map(String.init).flatMap { $0 == "(initial)" ? nil : $0 }
            case "branch.head": head = parts.dropFirst().first.map(String.init)
            case "branch.ab":
                ahead = parts.dropFirst().first.flatMap { Int($0.dropFirst()) } ?? 0
                behind = parts.dropFirst(2).first.flatMap { Int($0.dropFirst()) } ?? 0
            default: break
            }
        }
        guard let head else { return nil }
        self.init(branch: head == "(detached)" ? String((commit ?? "").prefix(7)) : head, commit: commit, changes: changes,
                  ahead: ahead, behind: behind)
    }

    /// Whether `branch` pastes into a shell as one plain word, and not as an option. Git allows names such as `$(curl…|sh)`
    /// or `--upload-pack=…`, which a downloaded repository could check out for a pasted branch to run.
    static func isPlainName(_ branch: String) -> Bool {
        let special = CharacterSet(charactersIn: "$`'\";&|<>(){}\\!*?[]~#").union(.whitespacesAndNewlines).union(.controlCharacters)
        return !branch.isEmpty && !branch.hasPrefix("-") && branch.unicodeScalars.allSatisfy { !special.contains($0) }
    }

    /// The `owner/name` of a GitHub repository at the remote `remote`, as `gh` takes it.
    static func gitHubRepository(remote: String) -> String? {
        let remote = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = remote.firstMatch(of: #/github\.com[:/]([^/\s]+)/([^/\s]+?)(?:\.git)?/?$/#) else { return nil }
        return "\(match.output.1)/\(match.output.2)"
    }
}

/// The GitHub Actions runs on a commit, added up: running while any runs, failed when any failed, else passed.
struct CIStatus: Equatable, Sendable {
    enum State: Equatable, Sendable {
        case running, failed, passed
    }

    let state: State
    /// The workflows that decide the state, such as the ones failing.
    let workflows: [String]
    /// The first of those runs' page.
    let url: URL?

    /// From `gh run list --json status,conclusion,workflowName,url`; nil when no run passed, failed or runs.
    init?(runs: Data) {
        struct Run: Decodable {
            let status: String
            let conclusion: String
            let workflowName: String
            let url: String
        }
        guard let runs = try? JSONDecoder().decode([Run].self, from: runs) else { return nil }
        let failures: Set = ["failure", "timed_out", "startup_failure", "action_required"]
        let running = runs.filter { $0.status != "completed" }
        let failed = runs.filter { $0.status == "completed" && failures.contains($0.conclusion) }
        let passed = runs.filter { $0.status == "completed" && $0.conclusion == "success" }
        let (state, deciding): (State, [Run]) = if !running.isEmpty {
            (.running, running)
        } else if !failed.isEmpty {
            (.failed, failed)
        } else {
            (.passed, passed)
        }
        guard !deciding.isEmpty else { return nil }
        self.state = state
        var seen = Set<String>()
        workflows = deciding.map(\.workflowName).filter { seen.insert($0).inserted }
        url = deciding.first.flatMap { URL(string: $0.url) }
    }
}

/// The git branch and GitHub Actions state of the project in the front window, for the contextual HUD's `git` and `ci`
/// buttons. It follows the window every few seconds, since a tab or a `cd` changes it without the app changing, and
/// asks GitHub through `gh` at most once a minute, more often while a run is going.
@MainActor @Observable
final class HUDProject {
    private(set) var folder: URL?
    private(set) var git: GitStatus?
    private(set) var ci: CIStatus?
    /// The repository's root, which a click on the branch opens.
    private(set) var root: URL?
    @ObservationIgnored private var watching: (pid: pid_t, ci: Bool)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var repoMeta: (folder: URL, root: URL, repository: String?, expiresAt: ContinuousClock.Instant)?

    /// Follows the front window of the app `pid`, asking GitHub too when `ci`; nil stops.
    func watch(pid: pid_t?, ci: Bool) {
        let wanted = pid.map { (pid: $0, ci: ci) }
        guard wanted?.pid != watching?.pid || wanted?.ci != watching?.ci else { return }
        task?.cancel()
        task = nil
        let previous = watching?.pid
        watching = wanted
        guard let wanted else {
            clear()
            return
        }
        if wanted.pid != previous { clear() }
        task = Task { [weak self] in
            var checks = CICheckStateMachine()
            var asked = ContinuousClock.now
            while !Task.isCancelled {
                let folder = try? await BlockingWork.run { ProjectFolder.read(pid: wanted.pid) }
                guard !Task.isCancelled, let self else { return }
                let now = ContinuousClock.now
                let cachedMeta: (root: URL?, repository: String?)? = if let resolvedFolder = folder ?? nil,
                    let cached = self.repoMeta, cached.folder == resolvedFolder, now < cached.expiresAt {
                    (root: cached.root, repository: cached.repository)
                } else {
                    nil
                }
                let status = await Self.status(in: folder ?? nil, cachedMeta: cachedMeta)
                guard !Task.isCancelled else { return }
                if cachedMeta == nil, let resolvedFolder = folder ?? nil, let root = status?.root {
                    // Expire earlier when no origin remote was found so newly added remotes or transient failures recover.
                    let ttl: Duration = status?.repository != nil ? .seconds(60) : .seconds(15)
                    self.repoMeta = (resolvedFolder, root, status?.repository, now.advanced(by: ttl))
                } else if folder == nil {
                    self.repoMeta = nil
                }
                self.update(folder: folder ?? nil, git: status?.git, root: status?.root)
                let event: CICheckStateMachine.Event = if wanted.ci, let commit = status?.git.commit, let repository = status?.repository {
                    .project(repository: repository, commit: commit, running: self.ci?.state == .running, sinceAsked: asked.duration(to: .now))
                } else {
                    .none
                }
                for effect in checks.handle(event) {
                    switch effect {
                    case let .ask(repository, commit):
                        asked = .now
                        let ci = await Self.ci(commit: commit, repository: repository)
                        guard !Task.isCancelled else { return }
                        if ci != self.ci { self.ci = ci }
                    case .clear:
                        if self.ci != nil { self.ci = nil }
                    }
                }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func clear() {
        folder = nil
        git = nil
        ci = nil
        root = nil
        repoMeta = nil
    }

    private func update(folder: URL?, git: GitStatus?, root: URL?) {
        if folder != self.folder { self.folder = folder }
        if git != self.git { self.git = git }
        if root != self.root { self.root = root }
        if git == nil, ci != nil { ci = nil }
    }

    private static func status(in folder: URL?, cachedMeta: (root: URL?, repository: String?)? = nil) async -> (git: GitStatus, root: URL?, repository: String?)? {
        guard let folder, let git = await GitTool.executable() else { return nil }
        let run = { (arguments: [String]) in
            try? await runCommand(git, arguments: GitTool.safely + ["-C", folder.path] + arguments, timeout: 5)
        }
        guard let config = await run(["config", "--list", "--show-scope", "-z"]), !GitTool.runsCommands(config: config),
              let output = await run(["status", "--porcelain=v2", "--branch", "--untracked-files=all", "--ignore-submodules=all"]),
              let status = GitStatus(porcelain: String(decoding: output, as: UTF8.self)) else { return nil }
        if let cachedMeta {
            return (status, cachedMeta.root, cachedMeta.repository)
        }
        let root = await run(["rev-parse", "--show-toplevel"])
            .map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : URL(filePath: $0, directoryHint: .isDirectory) }
        let remote = await run(["remote", "get-url", "origin"]).map { String(decoding: $0, as: UTF8.self) }
        return (status, root, remote.flatMap(GitStatus.gitHubRepository))
    }

    private static func ci(commit: String, repository: String) async -> CIStatus? {
        let path = shellEnvironment.withLock { $0["PATH"] } ?? ""
        guard let gh = executableFile(named: "gh", path: path + ":/opt/homebrew/bin:/usr/local/bin") else { return nil }
        let output = try? await runCommand(gh.path, arguments: ["run", "list", "--repo", repository, "--commit", commit, "--limit", "30",
                                                                "--json", "status,conclusion,workflowName,url"],
                                           timeout: 20, environment: shellEnvironment.withLock { $0 })
        return output.flatMap(CIStatus.init(runs:))
    }
}

/// Finds a `git` to run without macOS offering to install the developer tools, as `/usr/bin/git` does when they're
/// missing.
enum GitTool {
    /// What every git StableBar runs on its own starts with. A repository's config can name a command for `status` to run,
    /// `core.fsmonitor`, and StableBar reads any project a window shows, such as one just downloaded; nor does it take
    /// the index's lock from the editor in front, or use a bare repository it only happens to be inside of.
    static let safely = ["-c", "core.fsmonitor=false", "-c", "safe.bareRepository=explicit", "--no-optional-locks"]

    /// Git LFS's filters, which a repository's own config often names.
    private static let lfsFilters: Set = ["git-lfs clean -- %f", "git-lfs smudge -- %f", "git-lfs filter-process"]

    /// Whether the repository's own config, as `git config --list --show-scope -z` lists it, names a filter command,
    /// which `status` runs on a file whose index entry is stale, such as in an unpacked archive's `.git`, or a command for
    /// Git LFS's filter to run. The person's
    /// global and system config are theirs, so their filters, such as Git LFS's, are trusted.
    static func runsCommands(config: Data) -> Bool {
        let fields = String(decoding: config, as: UTF8.self).split(separator: "\0", omittingEmptySubsequences: false)
        return stride(from: 0, to: fields.count - 1, by: 2).contains { index in
            guard ["local", "worktree"].contains(fields[index]) else { return false }
            let entry = fields[index + 1].split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let key = entry[0].lowercased(), value = entry.count > 1 ? String(entry[1]) : ""
            // Git LFS's own filter runs the repository's extensions and transfer agents.
            if key.hasPrefix("lfs.extension.") || key.hasPrefix("lfs.customtransfer.") { return true }
            guard key.hasPrefix("filter."), ["clean", "smudge", "process"].contains(where: { key.hasSuffix(".\($0)") }) else { return false }
            return !lfsFilters.contains(value)
        }
    }

    private static let found = Task<String?, Never> {
        let path = shellEnvironment.withLock { $0["PATH"] } ?? ""
        if let git = executableFile(named: "git", path: path + ":/opt/homebrew/bin:/usr/local/bin"), git.path != "/usr/bin/git" {
            return git.path
        }
        guard let developer = try? await runCommand("/usr/bin/xcode-select", arguments: ["-p"], timeout: 5) else { return nil }
        let tools = String(decoding: developer, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return FileManager.default.isExecutableFile(atPath: tools + "/usr/bin/git") ? "/usr/bin/git" : nil
    }

    static func executable() async -> String? { await found.value }
}
