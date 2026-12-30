import AppKit
import Observation

/// The widgets described in Settings › Generate a widget: each is a local package that the chosen `WidgetWriter` wrote, with a
/// version for every change asked for. Installing one runs nothing; adding it to the bar does.
@MainActor @Observable
final class DescribedWidgets {
    struct Version: Sendable {
        let manifest: WidgetPackageManifest
        let request: DescribedWidgetRequest
        let files: DescribedWidgetFiles
        /// Counts from 1, as people do.
        let number: Int
    }

    /// The version being written, as far as it is.
    struct Building {
        let started: Date
        /// What its writer's quickest model expects it to be, until the plan is written.
        var idea: String?
        var next: DescribedWidgetFiles.Field? = .reply
        var name: String?
        var inspection: WidgetPackageInspection?
    }

    /// The version a request changes.
    struct Previous: Sendable {
        let files: DescribedWidgetFiles
        /// The titles of its tokens that the person hasn't entered.
        let emptySecrets: [String]
    }

    /// The shortest interval of anything a described widget runs or reads, and of what contacts a website.
    nonisolated static let leastInterval = 1.0
    nonisolated static let leastWebInterval = 10.0

    /// The shortest interval of a `script` widget or of a provider of `type`, in a package that lists `hosts`.
    nonisolated static func leastInterval(of type: String, hosts: [String]) -> Double {
        type == DataSourceType.http.name || (["script", DataSourceType.command.name].contains(type) && !hosts.isEmpty) ? leastWebInterval : leastInterval
    }

    typealias Ask = @Sendable (DescribeWidgetStateMachine.Request, Previous?, DescribeWidgetStateMachine.Refusal?,
                               @escaping @MainActor @Sendable (DescribedWidgetDraft) async -> Void) async throws -> String
    typealias Idea = @Sendable (DescribeWidgetStateMachine.Request, Previous?) async throws -> String?

    private weak var library: PackageLibrary?
    private let client: PackageStoreClient
    private let packages: WidgetPackageStore
    @ObservationIgnored private let ask: Ask
    @ObservationIgnored private let idea: Idea
    @ObservationIgnored private var writing: Task<Void, Never>?
    private(set) var machine = DescribeWidgetStateMachine()
    private(set) var building = Building(started: .distantPast)
    /// Its text so far. Apart from `building`, since it changes many times a second.
    private(set) var draft = DescribedWidgetDraft()
    let choice: WidgetWriterChoice
    /// Package ID → its versions, oldest first.
    private(set) var widgets: [String: [Version]] = [:]
    private(set) var error: String?
    /// Counts the times the widgets were read, so an earlier read that ends later doesn't replace them.
    @ObservationIgnored private var loads = 0
    /// The text typed for a new widget, kept while Settings shows something else.
    var description = ""

    init(library: PackageLibrary, client: PackageStoreClient, packages: WidgetPackageStore, choice: WidgetWriterChoice = WidgetWriterChoice(),
         ask: @escaping Ask = askForWidget, idea: @escaping Idea = firstIdea) {
        self.library = library
        self.client = client
        self.packages = packages
        self.choice = choice
        self.ask = ask
        self.idea = idea
    }

    func load() async {
        guard let library, await library.loadInstalled() else { return }
        loads += 1
        let load = loads, packages = packages
        // Their record is a plain local one, since earlier releases can't read a record with an origin they don't know.
        let manifests = library.installed.filter { library.records[$0.id]?.isLocal == true }
        do {
            let versions = try await BlockingWork.run {
                try manifests.compactMap { manifest -> Version? in
                    let directory = try packages.directory(id: manifest.id, version: manifest.version)
                    // Someone can change the version of a folder they open.
                    guard isDescribedWidget(directory), let change = Int(manifest.version.split(separator: ".").last!) else { return nil }
                    let request = try JSONDecoder().decode(DescribedWidgetRequest.self,
                                                           from: Data(contentsOf: directory.appending(path: DescribedWidgetRequest.fileName)))
                    return Version(manifest: manifest, request: request, files: try DescribedWidgetFiles(in: directory), number: change + 1)
                }
            }
            guard load == loads else { return }
            widgets = Dictionary(grouping: versions, by: \.manifest.id).mapValues { versions in
                versions.sorted { $0.manifest.version.compare($1.manifest.version, options: .numeric) == .orderedAscending }
            }
            error = nil
        } catch {
            self.error = errorMessage(error)
        }
    }

    /// The version of a widget that's on the bar.
    func onBar(_ id: String) -> Version? {
        widgets[id]?.first { library?.isActive($0.manifest) == true }
    }

    /// The version of a widget that was written last, until it's on the bar.
    func ready(_ id: String) -> Version? {
        guard case let .written(_, version) = machine.mode, version.id == id, onBar(id)?.manifest.version != version.version else { return nil }
        return widgets[id]?.first { $0.manifest.version == version.version }
    }

    /// Whether the version on the bar has a fix, which waits to be used.
    func hasFix(for id: String) -> Bool {
        let version = onBar(id)?.manifest.version
        return widgets[id]?.contains { $0.request.isFix == true && $0.request.changing == version } == true
    }

    /// Asks the chosen writer for a new widget, or for a change to a version of one.
    func ask(_ text: String, changing: DescribeWidgetStateMachine.Version? = nil, part: DescribeWidgetStateMachine.Part? = nil) {
        var request = request(text)
        request.changing = changing
        request.part = part
        send(.ask(request))
    }

    private func request(_ text: String) -> DescribeWidgetStateMachine.Request {
        .init(text: text, writer: choice.writer, model: choice.model?.id, effort: choice.effort)
    }

    func send(_ event: DescribeWidgetStateMachine.Event) {
        for effect in machine.handle(event) {
            switch effect {
            case let .ask(request, refusal):
                building = refusal == nil ? Building(started: Date()) : Building(started: building.started, idea: building.idea)
                draft = DescribedWidgetDraft()
                writing = Task { [weak self] in
                    if request.writer == .chat { await self?.copyPrompt() } else { await self?.write(request, correcting: refusal) }
                }
            case .stop: writing?.cancel()
            }
        }
    }

    /// Copies what the chat app needs next once more.
    func copyPromptAgain() {
        writing?.cancel()
        writing = Task { [weak self] in await self?.copyPrompt() }
    }

    /// Copies what the chat app needs next: the request, or what was wrong with its answer.
    private func copyPrompt() async {
        guard case let .writing(request, refusal) = machine.mode else { return }
        do {
            let prompt = try await chatPrompt(request, changing: previous(of: request), correcting: refusal)
            try Task.checkCancellation()
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(prompt, forType: .string)
        } catch {
            if !Task.isCancelled { send(.failed(errorMessage(error))) }
        }
    }

    /// Takes the answer the person copied in the chat app.
    func paste(_ answer: String) {
        guard let request = machine.request else { return }
        writing?.cancel()
        writing = Task { [weak self] in await self?.finish(request, with: answer) }
    }

    /// Asks the chosen writer to fix the version of a widget that's on the bar, which stopped with `error`, or for what the
    /// person says about that. It gets the error without the widget's saved credentials.
    func fix(_ id: String, error: String, saying text: String = "", secret: @escaping @Sendable (String) throws -> String? = savedPackageSecret) async {
        guard let library else { return }
        library.configurationChanged()
        guard let manifest = onBar(id)?.manifest else { return }
        let accounts = library.secretAccounts(ofWidget: id)
        // Goes to the writer the button named, whichever is found meanwhile.
        var request = request(text)
        request.changing = .init(id: id, version: manifest.version)
        do {
            request.error = try await BlockingWork.run {
                try accounts.compactMap(secret).reduce(error) { $0.replacingOccurrences(of: $1, with: "•••") }
            }
            send(.ask(request))
        } catch {
            self.error = "StableBar couldn’t read the widget’s saved tokens to leave them out, so it sent nothing. \(errorMessage(error))"
        }
    }

    private func previous(of request: DescribeWidgetStateMachine.Request) async throws -> Previous? {
        guard let version = request.changing else { return nil }
        let directory = try packages.directory(id: version.id, version: version.version)
        let files = try await BlockingWork.run { try DescribedWidgetFiles(in: directory) }
        let manifest = try JSONDecoder().decode(WidgetPackageManifest.self, from: Data(files.package.utf8))
        return Previous(files: files, emptySecrets: manifest.emptySecrets(saved: try await client.savedSecrets(for: manifest)))
    }

    private func write(_ request: DescribeWidgetStateMachine.Request, correcting refusal: DescribeWidgetStateMachine.Refusal?) async {
        do {
            let previous = try await previous(of: request)
            async let _: Void = refusal == nil ? await showIdea(for: request, changing: previous) : ()
            let answer = try await ask(request, previous, refusal) { [weak self] in await self?.show($0, changing: previous?.files) }
            await finish(request, with: answer)
        } catch {
            if !Task.isCancelled { send(.failed(errorMessage(error))) }
        }
    }

    /// The writer's answer says the same in its plan, so one that fails is left out.
    private func showIdea(for request: DescribeWidgetStateMachine.Request, changing previous: Previous?) async {
        if let idea = try? await idea(request, previous), !Task.isCancelled { building.idea = idea }
    }

    private func finish(_ request: DescribeWidgetStateMachine.Request, with answer: String) async {
        do {
            let files = try DescribedWidgetFiles(answer: answer)
            if files.package.isEmpty, let reply = files.reply, !reply.isEmpty {
                if !Task.isCancelled { send(.answered(reply)) }
                return
            }
            let words = (request.earlier.map(\.text) + [request.text]).filter { !$0.isEmpty }.joined(separator: "\n")
            let version = try await install(files, id: request.changing?.id, for: DescribedWidgetRequest(
                text: words.isEmpty ? files.summary ?? "" : words, changing: request.changing?.version,
                part: request.part?.name, isFix: request.error == nil ? nil : true, writer: request.writer.name, plan: files.plan))
            if !Task.isCancelled {
                if request.changing == nil { description = "" }
                send(.installed(version))
                if let ready = ready(version.id), NSApp?.isActive == false {
                    FeedbackToast.shared.show("“\(ready.manifest.name)” is ready", detail: "See it in Settings → Generate a widget", duration: 4)
                }
            }
        } catch {
            if !Task.isCancelled { send(.refused(.init(answer: answer, error: errorMessage(error)))) }
        }
    }

    /// Shows what's written so far, over the version it changes, once there's enough of it to draw.
    private func show(_ draft: DescribedWidgetDraft, changing previous: DescribedWidgetFiles?) async {
        let hasMore = draft.finished.count != self.draft.finished.count
        self.draft = draft
        if building.next != draft.next { building.next = draft.next }
        guard hasMore, let package = draft.finished[.package],
              case let .string(name)? = try? JSONDecoder().decode([String: ConfigurationValue].self, from: Data(package.utf8))["name"] else { return }
        building.name = name
        guard let config = draft.finished[.config] else { return }
        let files = DescribedWidgetFiles(package: package, config: config,
                                         sample: draft.finished[.sample] ?? previous?.sample ?? #"{"states":[{"outputs":{}}]}"#, script: "")
        if let inspection = try? await inspect(files), !Task.isCancelled { building.inspection = inspection }
    }

    /// Shows a widget being written, or what its writer says instead, without a writer: what a render draws.
    func showSample(_ draft: DescribedWidgetDraft, of request: DescribeWidgetStateMachine.Request, idea: String?, reply: String?, started: Date) async {
        _ = machine.handle(.ask(request))
        building = Building(started: started, idea: idea)
        await show(draft, changing: nil)
        if let reply { _ = machine.handle(.answered(reply)) }
    }

    /// What `files` hold, for a preview: nothing is installed.
    func inspect(_ files: DescribedWidgetFiles) async throws -> WidgetPackageInspection {
        let packages = packages
        return try await BlockingWork.run {
            let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            try files.write(to: directory, version: "1.0.0", request: DescribedWidgetRequest(text: "", changing: nil))
            return try packages.inspect(directory)
        }
    }

    /// Adds the files of `answer` as the next version of the widget `id`, or as a new widget.
    @discardableResult func install(_ answer: DescribedWidgetFiles, id: String?, for request: DescribedWidgetRequest) async throws
        -> DescribeWidgetStateMachine.Version {
        let installed = try await client.installed()
        let changes = installed.filter { $0.id == id }.compactMap { Int($0.version.split(separator: ".").last!) }
        let version = "1.0.\((changes.max() ?? -1) + 1)"
        let taken = Set(installed.map(\.id))
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let packages = packages
        let (widget, files) = try await BlockingWork.run {
            let files = try answer.slowedDown()
            try files.write(to: directory, version: version, request: request)
            let package = try packages.inspect(directory)
            try files.check(package, id: id, taken: taken)
            return (package.manifest.id, files)
        }
        if !files.script.isEmpty {
            // Reads the script for mistakes without running it.
            let script = directory.appending(path: "widget.sh").path
            _ = try await runCommand(files.isZsh ? "/bin/zsh" : "/bin/bash", arguments: files.isZsh ? ["-fn", script] : ["-n", script])
        }
        try Task.checkCancellation()
        _ = try await client.install(directory, from: nil)
        await load()
        return .init(id: widget, version: version)
    }

    /// Adds the widget in a file that someone shared, and returns its ID. Nothing in it runs before it's on the bar.
    func open(_ file: URL) async throws -> String {
        let name = file.lastPathComponent
        let files: DescribedWidgetFiles, manifest: WidgetPackageManifest
        do {
            files = try await BlockingWork.run { try JSONDecoder().decode(DescribedWidgetFiles.self, from: Data(contentsOf: file)) }
            manifest = try JSONDecoder().decode(WidgetPackageManifest.self, from: Data(files.package.utf8))
        } catch {
            throw CommandFailure(message: "StableBar can’t read “\(name)”. \(errorMessage(error))")
        }
        guard try await !client.installed().contains(where: { $0.id == manifest.id }) else {
            throw CommandFailure(message: "You already have “\(manifest.name)”, or another widget with the ID \(manifest.id). Delete that one first to open “\(name)”.")
        }
        return try await install(files, id: nil, for: DescribedWidgetRequest(
            text: "Opened from “\(name)”", changing: nil, isShared: true, writer: "whoever shared it")).id
    }

    /// Deletes one version of a widget that has others and isn't on the bar as this one.
    func deleteVersion(_ manifest: WidgetPackageManifest) async {
        if machine.request == nil, machine.lastRequest?.changing == .init(id: manifest.id, version: manifest.version) { send(.cancel) }
        await library?.uninstall(manifest)
        await load()
    }

    /// Deletes a widget for good: every version, its settings, its saved credentials and what its script saved.
    func delete(_ id: String) async {
        if machine.lastRequest?.changing?.id == id { send(.cancel) }
        do {
            try await library?.deleteDescribed(id: id)
            await load()
        } catch {
            self.error = errorMessage(error)
        }
    }
}

/// Whether the package in `directory` was described in Settings.
func isDescribedWidget(_ directory: URL) -> Bool {
    FileManager.default.fileExists(atPath: directory.appending(path: DescribedWidgetRequest.fileName).path)
}
