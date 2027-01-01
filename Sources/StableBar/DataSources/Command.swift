import Darwin
import Foundation
import os

/// What every script and tool runs with: the login shell's environment, or the app's own until that's been read. Its `PATH`
/// ends with the folders of `withToolFolders` and those only the user's terminal has, so what works there is found here.
let shellEnvironment = OSAllocatedUnfairLock(initialState: withToolFolders(ProcessInfo.processInfo.environment))
/// Posted once `shellEnvironment` holds the login shell's environment instead of the app's own.
let loginShellEnvironmentLoaded = Notification.Name("StableBarLoginShellEnvironmentLoaded")
/// Posted once `terminalEnvironment` holds the terminal's, and `shellEnvironment` its folders.
let terminalEnvironmentLoaded = Notification.Name("StableBarTerminalEnvironmentLoaded")

/// A shell starts with the app's own, as it does in a terminal: many profiles put a folder first only when the `PATH` they get
/// doesn't have it.
private let startingPath = ["PATH": ProcessInfo.processInfo.environment["PATH", default: ""]]

/// Reads the environment a login shell exports. Right after login, a profile that runs `brew shellenv`,
/// keychain lookups or nvm can take far longer than usual, so a failed read is retried with backoff
/// until one succeeds: until then, commands get the app's own launchd `PATH`.
func readLoginShellEnvironment(shell: String = "/bin/zsh", timeout: Double = 60,
                               retryDelay: Double = 10) async throws -> [String: String] {
    var failures = 0
    while true {
        do {
            let output = try await runCommand(shell, arguments: ["-lc", "/usr/bin/env -0"], timeout: timeout, environment: startingPath)
            return environmentVariables(output)
        } catch {
            try Task.checkCancellation()
            failures += 1
            FileHandle.standardError.write(Data("Couldn't read the login shell's environment: \(errorMessage(error))\n".utf8))
            try await Task.sleep(for: .seconds(providerRetryDelay(interval: retryDelay, failures: failures)))
        }
    }
}

/// The environment of the user's terminal, with what their shell sets only when it's interactive, such as in `.zshrc`. Nil
/// when the shell doesn't answer.
func readTerminalEnvironment(shell: String = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh",
                             timeout: Double = 15) async -> [String: String]? {
    // A profile can print something of its own before and after.
    let mark = "__STABLEBAR__"
    guard let output = try? await runCommand(shell, arguments: ["-l", "-i", "-c", "printf \(mark); /usr/bin/env -0; printf \(mark)"], timeout: timeout,
                                             // Oh My Zsh can update itself when a shell starts.
                                             environment: startingPath.merging(["DISABLE_AUTO_UPDATE": "true"]) { $1 }),
          let start = output.range(of: Data(mark.utf8)), let end = output.range(of: Data(mark.utf8), in: start.upperBound..<output.endIndex)
    else { return nil }
    return environmentVariables(output[start.upperBound..<end.lowerBound])
}

private let readTerminal = OSAllocatedUnfairLock<[String: String]?>(initialState: nil)

/// What coding agents are found and run with, as in the user's terminal: one installed with npm needs the `node` that comes
/// first there, and a sign-in can depend on a variable such as `CLAUDE_CONFIG_DIR`. Scripts get only the `PATH`, since what
/// else `.zshrc` sets, such as a token, is meant for the terminal.
var terminalEnvironment: [String: String] { readTerminal.withLock { $0 } ?? shellEnvironment.withLock { $0 } }

/// Reads `terminalEnvironment` anew, and adds its folders to the `PATH` of `shellEnvironment`.
@MainActor func loadTerminalEnvironment() async {
    guard let variables = await readTerminalEnvironment(), !Task.isCancelled else { return }
    let isFirst = readTerminal.withLock { terminal in
        defer { terminal = withToolFolders(variables) }
        return terminal == nil
    }
    shellEnvironment.withLock { $0 = adding(variables["PATH", default: ""].split(separator: ":").map(String.init), toPathOf: $0) }
    // Not each time the `PATH` grows: a version manager such as fnm gives every shell a folder of its own.
    if isFirst { NotificationCenter.default.post(name: terminalEnvironmentLoaded, object: nil) }
}

/// What `env -0` printed.
private func environmentVariables(_ output: Data) -> [String: String] {
    // A shell's hooks can print after it.
    let variables = output.split(separator: 0).map { $0.split(separator: UInt8(ascii: "="), maxSplits: 1, omittingEmptySubsequences: false) }
        .filter { $0.count == 2 }
    return Dictionary(variables.map { (String(decoding: $0[0], as: UTF8.self), String(decoding: $0[1], as: UTF8.self)) }) { $1 }
}

/// `variables` with the folders at the end of its `PATH` that Homebrew and installers of coding agents use, which people
/// often add only in `.zshrc`, or for Claude Code's oldest one, as an alias.
func withToolFolders(_ variables: [String: String]) -> [String: String] {
    adding(["\(NSHomeDirectory())/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(NSHomeDirectory())/.claude/local"], toPathOf: variables)
}

/// `variables` with those of `folders` its `PATH` doesn't have at the end of it, so nothing found before changes.
func adding(_ folders: [String], toPathOf variables: [String: String]) -> [String: String] {
    // An empty folder stands for the one a command runs in.
    let path = variables["PATH"].map { $0.split(separator: ":", omittingEmptySubsequences: false).map(String.init) } ?? []
    return variables.merging(["PATH": (path + folders.filter { !path.contains($0) }).joined(separator: ":")]) { $1 }
}

extension Task {
    /// Whether the task finishes within `duration`. It keeps running either way.
    func finishes(within duration: Duration) async -> Bool {
        let (results, continuation) = AsyncStream.makeStream(of: Bool.self)
        Task<Void, Never> {
            _ = await result
            continuation.yield(true)
        }
        Task<Void, Never> {
            try? await Task<Never, Never>.sleep(for: duration)
            continuation.yield(false)
        }
        for await finished in results { return finished }
        return false
    }
}

/// The first executable file called `name` in the directories of `path`, a `PATH` value.
func executableFile(named name: String, path: String) -> URL? {
    path.split(separator: ":").lazy.map { URL(filePath: String($0)).appending(path: name) }.first {
        FileManager.default.isExecutableFile(atPath: $0.path)
            && (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true
    }
}

struct CommandFailure: LocalizedError {
    let message: String
    var stdout = Data()
    var stderr = Data()
    var timedOut = false
    /// Only a completed, unsuccessful exit is definitive; a timeout or signal leaves the outcome unknown.
    var exitStatus: Int32?
    var cpuTime = 0.0
    var errorDescription: String? { message }
}

struct CommandResult: Sendable {
    var stdout: Data
    var stderr: Data
    var cpuTime: Double = 0
}

/// Runs `executable` in `directory`, or in StableBar's own working folder when nil.
func runCommand(_ executable: String, arguments: [String], timeout: Double = 10,
                environment: [String: String] = [:], directory: String? = nil) async throws -> Data {
    try await runCommandResult(executable, arguments: arguments, timeout: timeout, environment: environment, directory: directory).stdout
}

/// macOS asks the user to approve the command with administrator privileges.
func runWithAdministratorPrivileges(_ script: String, prompt: String) async throws {
    do {
        _ = try await runCommand("/usr/bin/osascript", arguments: [
            "-e", "on run argv",
            "-e", "do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges",
            "-e", "end run",
            script, prompt
        ], timeout: 600)
    } catch let failure as CommandFailure where String(decoding: failure.stderr, as: UTF8.self).contains("(-128)") {
        throw CancellationError()
    }
}

func runCommandResult(_ executable: String, arguments: [String], timeout: Double = 10,
                      environment: [String: String] = [:], directory: String? = nil) async throws -> CommandResult {
    let command = CommandProcess()
    let result = try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            command.start(executable, arguments: arguments, timeout: timeout, environment: environment, directory: directory,
                          continuation: continuation)
        }
    } onCancel: {
        command.cancel()
    }
    try Task.checkCancellation()
    return result
}

/// The lines `executable` prints. While one is being used, only the newest waits, unless `keepsEveryLine`.
func commandLines(_ executable: String, arguments: [String], timeout: Double? = nil, environment: [String: String] = [:],
                  directory: String? = nil, keepsEveryLine: Bool = false) -> AsyncThrowingStream<CommandResult, Error> {
    AsyncThrowingStream(bufferingPolicy: keepsEveryLine ? .unbounded : .bufferingNewest(1)) { updates in
        let command = CommandProcess()
        let task = Task {
            do {
                _ = try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { continuation in
                        command.start(executable, arguments: arguments, timeout: timeout, environment: environment, directory: directory,
                                      onLine: { updates.yield($0) }, continuation: continuation)
                    }
                } onCancel: {
                    command.cancel()
                }
                updates.finish()
            } catch {
                updates.finish(throwing: error)
            }
        }
        updates.onTermination = { _ in task.cancel() }
    }
}

private final class CommandProcess: @unchecked Sendable {
    private let queue = DispatchQueue(label: "StableBar.Command")
    private var continuation: CheckedContinuation<CommandResult, Error>?
    private var onLine: (@Sendable (CommandResult) -> Void)?
    private var processGroup: pid_t = 0
    private var processSource: DispatchSourceProcess?
    private var outputSources: [DispatchSourceRead] = []
    private var timer: DispatchSourceTimer?
    private var stdout = Data()
    private var stderr = Data()
    private var lastLine = Data()
    private var cpuTime = 0.0
    private var closedStreams = 0
    private var exitStatus: Int32?
    private var failure: Error?

    func start(_ executable: String, arguments: [String], timeout: Double?, environment: [String: String], directory: String? = nil,
               onLine: (@Sendable (CommandResult) -> Void)? = nil,
               continuation: CheckedContinuation<CommandResult, Error>) {
        queue.async { [self] in
            self.continuation = continuation
            self.onLine = onLine
            if let failure {
                self.continuation = nil
                continuation.resume(throwing: failure)
                return
            }
            let output = Pipe()
            let errors = Pipe()
            let pipes = [output, errors]
            var actions: posix_spawn_file_actions_t?
            var attributes: posix_spawnattr_t?
            posix_spawn_file_actions_init(&actions)
            posix_spawnattr_init(&attributes)
            defer {
                posix_spawn_file_actions_destroy(&actions)
                posix_spawnattr_destroy(&attributes)
            }
            posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT |
                                                       POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
            posix_spawnattr_setpgroup(&attributes, 0)
            var signals = sigset_t()
            sigemptyset(&signals)
            posix_spawnattr_setsigmask(&attributes, &signals)
            sigfillset(&signals)
            posix_spawnattr_setsigdefault(&attributes, &signals)
            posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
            posix_spawn_file_actions_adddup2(&actions, output.fileHandleForWriting.fileDescriptor, STDOUT_FILENO)
            posix_spawn_file_actions_adddup2(&actions, errors.fileHandleForWriting.fileDescriptor, STDERR_FILENO)
            if let directory { posix_spawn_file_actions_addchdir_np(&actions, directory) }
            var variables = shellEnvironment.withLock { $0 }
            variables.merge(environment) { _, value in value }
            var argv = ([executable] + arguments).map { strdup($0) } + [nil]
            var envp = variables.map { strdup("\($0.key)=\($0.value)") } + [nil]
            defer {
                argv.forEach { free($0) }
                envp.forEach { free($0) }
            }
            let result = posix_spawn(&processGroup, executable, &actions, &attributes, &argv, &envp)
            for pipe in pipes { pipe.fileHandleForWriting.closeFile() }
            guard result == 0 else {
                for pipe in pipes { pipe.fileHandleForReading.closeFile() }
                processGroup = 0
                self.continuation = nil
                continuation.resume(throwing: CommandFailure(message: String(cString: strerror(result))))
                return
            }
            for (index, pipe) in pipes.enumerated() {
                let handle = pipe.fileHandleForReading
                let source = DispatchSource.makeReadSource(fileDescriptor: handle.fileDescriptor, queue: queue)
                source.setEventHandler { [self] in
                    var buffer = [UInt8](repeating: 0, count: 8192)
                    let count = read(handle.fileDescriptor, &buffer, buffer.count)
                    if count == -1 && errno == EINTR { return }
                    if count == -1 {
                        terminate(CommandFailure(message: String(cString: strerror(errno))))
                        return
                    }
                    if count == 0 {
                        outputSources[index].cancel()
                        closedStreams += 1
                        finish()
                    } else if failure == nil {
                        let size = index == 0 ? stdout.count : stderr.count
                        if onLine != nil && index == 0 {
                            stdout.append(buffer, count: count)
                            while let newline = stdout.firstIndex(of: 10) {
                                let line = Data(stdout[..<newline])
                                stdout.removeSubrange(...newline)
                                if line.count > 1_048_576 {
                                    terminate(CommandFailure(message: "Provider line exceeded 1 MiB."))
                                    return
                                }
                                if !line.isEmpty {
                                    lastLine = line
                                    onLine!(CommandResult(stdout: line, stderr: stderr))
                                }
                            }
                            if stdout.count > 1_048_576 {
                                terminate(CommandFailure(message: "Provider line exceeded 1 MiB."))
                            }
                        } else if onLine != nil {
                            stderr.append(buffer, count: count)
                            stderr = Data(stderr.suffix(16_384))
                        } else if size + count > 1_048_576 {
                            terminate(CommandFailure(message: "Command output exceeded 1 MiB."))
                        } else if index == 0 {
                            stdout.append(buffer, count: count)
                        } else {
                            stderr.append(buffer, count: count)
                        }
                    }
                }
                source.setCancelHandler { handle.closeFile() }
                outputSources.append(source)
                source.resume()
            }
            let process = DispatchSource.makeProcessSource(identifier: processGroup, eventMask: .exit, queue: queue)
            process.setEventHandler { [self] in
                var status: Int32 = 0
                var usage = rusage()
                while wait4(processGroup, &status, 0, &usage) == -1 && errno == EINTR {}
                cpuTime = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
                    + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
                exitStatus = status
                processSource!.cancel()
                if onLine != nil {
                    kill(-processGroup, SIGKILL)
                    self.timer?.schedule(deadline: .now() + 1)
                }
                finish()
            }
            processSource = process
            process.resume()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: timeout.map { .now() + $0 } ?? .distantFuture)
            timer.setEventHandler { [self] in
                let message = timeout.map { "Command timed out after \($0) seconds." }
                    ?? "Provider exited while a child kept its output open."
                terminate(CommandFailure(message: message, timedOut: timeout != nil))
            }
            self.timer = timer
            timer.resume()
        }
    }

    func cancel() {
        queue.async { self.terminate(CancellationError()) }
    }

    private func terminate(_ error: Error) {
        if failure == nil { failure = error }
        if processGroup != 0 {
            kill(-processGroup, SIGKILL)
            if exitStatus == nil { kill(processGroup, SIGKILL) }
            for source in outputSources { source.cancel() }
            closedStreams = 2
            finish()
        }
    }

    private func finish() {
        guard let exitStatus, closedStreams == 2 else { return }
        let continuation = continuation!
        self.continuation = nil
        processGroup = 0
        timer!.cancel()
        timer = nil
        processSource = nil
        outputSources.removeAll()
        if var failure = failure as? CommandFailure {
            failure.stdout = onLine == nil ? stdout : lastLine
            failure.stderr = stderr
            failure.cpuTime = cpuTime
            continuation.resume(throwing: failure)
        } else if let failure {
            continuation.resume(throwing: failure)
        } else if exitStatus != 0 {
            let message = String(decoding: stderr.isEmpty ? stdout : stderr, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let status = exitStatus & 0x7f == 0
                ? "Command exited with status \(exitStatus >> 8)."
                : "Command terminated by signal \(exitStatus & 0x7f)."
            continuation.resume(throwing: CommandFailure(message: message.isEmpty ? status : message,
                                                       stdout: onLine == nil ? stdout : lastLine, stderr: stderr,
                                                       exitStatus: exitStatus & 0x7f == 0 ? exitStatus >> 8 : nil, cpuTime: cpuTime))
        } else {
            if let onLine, !stdout.isEmpty {
                onLine(CommandResult(stdout: stdout, stderr: stderr, cpuTime: cpuTime))
            }
            continuation.resume(returning: CommandResult(stdout: stdout, stderr: stderr, cpuTime: cpuTime))
        }
    }
}
