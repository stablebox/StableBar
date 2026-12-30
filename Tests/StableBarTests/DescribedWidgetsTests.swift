import Foundation
import Testing
@testable import StableBar

private typealias Machine = DescribeWidgetStateMachine

private func answer(_ files: DescribedWidgetFiles) -> String { String(decoding: try! JSONEncoder().encode(files), as: UTF8.self) }

private func files(id: String = "my-tested-train", widget: String? = nil, name: String = "Train", script: String = "") -> DescribedWidgetFiles {
    let type = script.isEmpty ? #""type":"clock""# : #""type":"script","command":"\"$PACKAGE_DIR/widget.sh\"""#
    return DescribedWidgetFiles(package: #"{"id":"\#(id)","name":"\#(name)","settings":{"city":{"type":"string","default":"Bern"}}}"#,
                                config: #"{"widgets":[{"id":"\#(widget ?? id)","position":"right",\#(type)}]}"#,
                                sample: #"{"states":[{"outputs":{}}]}"#, script: script)
}

/// Stands in for Claude Code or another writer: gives its answers in order and keeps what it was asked.
private actor Writer {
    struct Call: Sendable { let request: Machine.Request; let previous: DescribedWidgets.Previous?; let refusal: Machine.Refusal? }
    private var answers: [String]
    private(set) var calls: [Call] = []

    init(_ answers: [DescribedWidgetFiles]) { self.answers = answers.map(StableBarTests.answer) }
    init(texts: [String]) { answers = texts }

    func answer(_ call: Call) -> String {
        calls.append(call)
        return answers.removeFirst()
    }
}

/// Stands in for GitHub: holds the Store's repository and keeps what it was asked.
private actor StoreRepository {
    private let isMaintainer: Bool, trainAuthor: String?, hasBranch: Bool
    private(set) var calls: [String] = []
    private(set) var files: [String: [String: ConfigurationValue]] = [:]

    init(isMaintainer: Bool = false, trainAuthor: String? = nil, hasBranch: Bool = false) {
        self.isMaintainer = isMaintainer
        self.trainAuthor = trainAuthor
        self.hasBranch = hasBranch
    }

    static let readme = """
    <!-- packages -->
    | Preview | Package | Access |
    | --- | --- | --- |
    | <img src="packages/tested/preview.png" width="260" alt=""> | **[Tested](packages/tested)**<br>One. | Runs commands |
    | <img src="packages/tested-train/preview.png" width="260" alt=""> | **[Old name](packages/tested-train)**<br>Two. | Runs commands |
    | <img src="packages/weather/preview.png" width="260" alt=""> | **[Weather](packages/weather)**<br>Three. | Runs commands |
    <!-- /packages -->

    """

    func answer(_ method: String, _ path: String, _ body: [String: ConfigurationValue]?) throws -> Data {
        calls.append("\(method) \(path)")
        func content(_ text: String) -> String { #"{"content":"\#(Data(text.utf8).base64EncodedString())"}"# }
        let taken = trainAuthor != nil
        let answer = switch path.replacing("repos/", with: "") {
        case "stablebox/stablebar-packages": #"{"permissions":{"push":\#(isMaintainer)}}"#
        case "stablebox/stablebar-packages/forks": #"{"full_name":"octocat/stablebar-packages"}"#
        case "stablebox/stablebar-packages/contents/packages?ref=main1": #"[{"name":"weather"}\#(taken ? #",{"name":"tested-train"}"# : "")]"#
        case "stablebox/stablebar-packages/contents/packages/tested-train/package.json?ref=main1":
            content(#"{"id":"tested-train","name":"Train","version":"1.0.0","entry":"config.json","author":"\#(trainAuthor!)"}"#)
        case "stablebox/stablebar-packages/contents/listing.json?ref=main1":
            content("{\n  \"weather\": { \"category\": \"utilities\", \"symbol\": \"cloud.sun\" }\n}\n")
        case "stablebox/stablebar-packages/contents/README.md?ref=main1": content(Self.readme)
        case let path where path.hasSuffix("branches/main"): #"{"commit":{"sha":"main1","commit":{"tree":{"sha":"tree1"}}}}"#
        case let path where path.hasSuffix("git/refs") && hasBranch: throw CommandFailure(message: "Reference already exists")
        case let path where path.hasSuffix("git/trees"): try keep(body!)
        case let path where ["git/blobs", "git/commits", "git/refs", "git/refs/heads/widget/tested-train"].contains(where: path.hasSuffix):
            #"{"sha":"new1"}"#
        default: throw CommandFailure(message: "Not Found")
        }
        return Data(answer.utf8)
    }

    private func keep(_ body: [String: ConfigurationValue]) throws -> String {
        for file in try body["tree"]!.decoded([[String: ConfigurationValue]].self) { files[try file["path"]!.decoded(String.self)] = file }
        return #"{"sha":"new1"}"#
    }

    func text(_ path: String) throws -> String { try #require(files[path]?["content"]).decoded(String.self) }
}

@Suite @MainActor struct DescribedWidgetsTests {
    private func described(_ fixture: ThemeGalleryFixture, _ store: BarStore, _ writer: Writer) -> (PackageLibrary, DescribedWidgets) {
        let client = PackageStoreClient(packages: fixture.packages, indexURL: fixture.directory.appending(path: "index.json"))
        let library = PackageLibrary(store: store, client: client), choice = scratchChoice()
        choice.showSample()
        return (library, DescribedWidgets(library: library, client: client, packages: fixture.packages, choice: choice, ask: { request, previous, refusal, _ in
            await writer.answer(.init(request: request, previous: previous, refusal: refusal))
        }, idea: { _, _ in nil }))
    }

    private func ask(_ described: DescribedWidgets, _ request: Machine.Request) async throws {
        described.send(.ask(request))
        try await awaitCondition { described.machine.request == nil }
    }

    @Test func aChangeMakesANewVersionAndLeavesTheBarAlone() async throws {
        let fixture = try ThemeGalleryFixture()
        defer { fixture.close() }
        let store = try fixture.store()
        defer { store.stop() }
        let writer = Writer([files(), files(name: "Red train")])
        let (library, described) = described(fixture, store, writer)
        described.description = "The next train"
        try await ask(described, .init(text: "The next train"))
        #expect(described.description.isEmpty)
        #expect(described.machine.mode == .written(.init(text: "The next train"), .init(id: "my-tested-train", version: "1.0.0")))
        try await ask(described, .init(text: "Make it red", changing: .init(id: "my-tested-train", version: "1.0.0")))
        let versions = try #require(described.widgets["my-tested-train"])
        #expect(versions.map(\.manifest.version) == ["1.0.0", "1.0.1"])
        #expect(versions.map(\.request.text) == ["The next train", "Make it red"])
        #expect(versions.map(\.request.changing) == [nil, "1.0.0"])
        #expect(await writer.calls.last?.previous?.files.config == files().config)
        // Earlier releases read the record, and refuse one with a property value they don't know.
        #expect(library.records["my-tested-train"] == .local)
        #expect(try fixture.document() == ["widgets": .array([])])

        #expect(described.ready("my-tested-train")?.number == 2)
        described.send(.used(.init(id: "my-tested-train", version: "1.0.0")))
        #expect(described.ready("my-tested-train")?.number == 2)
        described.send(.used(.init(id: "my-tested-train", version: "1.0.1")))
        #expect(described.ready("my-tested-train") == nil)
    }

    @Test func aRefusedAnswerGoesBackOnceWithItsError() async throws {
        let fixture = try ThemeGalleryFixture()
        defer { fixture.close() }
        let store = try fixture.store()
        defer { store.stop() }
        let wrong = answer(files(widget: "train"))
        let writer = Writer(texts: [wrong, "Here it is:\n```json\n\(answer(files()))\n```", "I can’t do that.", wrong])
        let (library, described) = described(fixture, store, writer)
        try await ask(described, .init(text: "The next train"))
        #expect(await writer.calls.last?.refusal == .init(answer: wrong, error: "config.json: It needs exactly one widget, with the id my-tested-train."))
        #expect(described.widgets.keys.sorted() == ["my-tested-train"])
        try await ask(described, .init(text: "Another train"))
        #expect(await writer.calls.count == 4)
        guard case let .failed(request, _) = described.machine.mode else { Issue.record("It gave up without saying so."); return }
        #expect(request.text == "Another train")
        #expect(library.installed.map(\.version) == ["1.0.0"])
    }

    @Test(arguments: [
        (files(id: "train"), "package.json: The id needs to be my- and then lowercase letters, digits and dashes."),
        (files(id: "my-clock"), "package.json: The id my-clock is taken. Choose another."),
        (DescribedWidgetFiles(package: files().package, config: files(script: "date").config, sample: files().sample, script: ""),
         "widget.sh: It can’t be empty, since config.json runs it."),
        (DescribedWidgetFiles(package: files().package, config: files().config.replacing("{\"widgets\"", with: #"{"providers":{"log":{"type":"stream","command":"log stream"}},"widgets""#),
                              sample: files().sample, script: ""),
         "config.json: Use a script widget with an interval in place of a stream provider."),
    ])
    fileprivate func anAnswerThatDeleteOrTheBarCouldNotHandleIsRefused(_ answer: DescribedWidgetFiles, error: String) throws {
        let fixture = try ThemeGalleryFixture()
        defer { fixture.close() }
        let directory = fixture.directory.appending(path: "answer")
        try answer.write(to: directory, version: "1.0.0", request: .init(text: "", changing: nil))
        let package = try fixture.packages.inspect(directory)
        #expect { try answer.check(package, id: nil, taken: ["my-clock"]) } throws: { errorMessage($0) == error }
    }

    @Test func aFixGetsTheErrorWithoutTheSavedToken() async throws {
        let fixture = try ThemeGalleryFixture()
        defer { fixture.close() }
        let store = try fixture.store()
        defer { store.stop() }
        var first = files(), fixed = files()
        first = DescribedWidgetFiles(package: #"{"id":"my-tested-train","name":"Train","settings":{"token":{"type":"secret"}}}"#,
                                     // It still gets a token that only an earlier version asked for.
                                     config: first.config.replacing(#""type""#, with: #""environment":{"TOKEN":"@setting.token","OLD":"@secret.my-tested-train/old"},"type""#),
                                     sample: first.sample, script: "")
        fixed = DescribedWidgetFiles(package: first.package, config: first.config, sample: first.sample, script: "")
        fixed.summary = "Handles no trains"
        let writer = Writer([first, fixed])
        let (library, described) = described(fixture, store, writer)
        try await ask(described, .init(text: "The next train"))
        await library.selectInstalled(try #require(described.widgets["my-tested-train"]?.first?.manifest))
        await library.add(try #require(library.draft))

        await described.fix("my-tested-train", error: "500") { _ in throw CommandFailure(message: "The Keychain is locked.") }
        #expect(described.machine.request == nil)
        #expect(described.error?.contains("so it sent nothing") == true)
        await described.fix("my-tested-train", error: "GET /trains?token=s3cret&old=0ld: 500") { ["my-tested-train/token": "s3cret", "my-tested-train/old": "0ld"][$0] }
        try await awaitCondition { described.machine.request == nil }
        #expect(await writer.calls.last?.request.error == "GET /trains?token=•••&old=•••: 500")
        let fix = try #require(described.widgets["my-tested-train"]?.last)
        #expect(fix.request.text == "Handles no trains")
        #expect(fix.request.isFix == true)
        #expect(described.onBar("my-tested-train")?.manifest.version == "1.0.0")
        #expect(described.hasFix(for: "my-tested-train"))
    }

    @Test func aReplyChangesNothingAndComesBackWithItsAnswer() async throws {
        let fixture = try ThemeGalleryFixture()
        defer { fixture.close() }
        let store = try fixture.store()
        defer { store.stop() }
        func reply(_ text: String) -> String {
            var files = DescribedWidgetFiles(package: "", config: "", sample: "", script: "")
            files.reply = text
            return answer(files)
        }
        let withToken = DescribedWidgetFiles(package: #"{"id":"my-tested-train","name":"Train","settings":{"token":{"type":"secret","title":"Train token"}}}"#,
                                             config: files().config, sample: files().sample, script: "")
        let writer = Writer(texts: [reply("Which city?"), answer(withToken), reply("Enter your Train token."), answer(withToken), reply("Which size?")])
        let (library, described) = described(fixture, store, writer)
        try await ask(described, .init(text: "The next train"))
        #expect(described.machine.mode == .answered(.init(text: "The next train"), reply: "Which city?"))
        #expect(library.installed.isEmpty)
        try await ask(described, .init(text: "Bern"))
        #expect(await writer.calls.last?.request.earlier == [.init(text: "The next train", reply: "Which city?")])
        #expect(described.widgets["my-tested-train"]?.map(\.request.text) == ["The next train\nBern"])

        let first = Machine.Version(id: "my-tested-train", version: "1.0.0")
        try await ask(described, .init(text: "It stays empty", changing: first))
        #expect(await writer.calls.last?.previous?.emptySecrets == ["Train token"])
        #expect(await writer.calls.last?.request.earlier == [])
        #expect(described.widgets["my-tested-train"]?.count == 1)
        // Dismissed, it isn't part of what's asked next.
        described.send(.cancel)
        try await ask(described, .init(text: "Bigger", changing: first))
        #expect(await writer.calls.last?.request.earlier == [])

        try await ask(described, .init(text: "Bigger still", changing: first))
        await described.delete(first.id)
        #expect(described.machine.mode == .idle)
    }

    @Test func aSharedFileOpensAsANewWidgetButNotOverOneThatIsThere() async throws {
        let sender = try ThemeGalleryFixture(), receiver = try ThemeGalleryFixture()
        defer { sender.close(); receiver.close() }
        let senderStore = try sender.store(), receiverStore = try receiver.store()
        defer { senderStore.stop(); receiverStore.stop() }
        let (sentLibrary, sent) = described(sender, senderStore, Writer([files(), files(name: "Red train")]))
        let (receivedLibrary, received) = described(receiver, receiverStore, Writer([]))
        try await ask(sent, .init(text: "The train from my home"))
        try await ask(sent, .init(text: "Make it red", changing: .init(id: "my-tested-train", version: "1.0.0")))
        #expect(sentLibrary.installed.count == 2)
        let file = receiver.directory.appending(path: "Red train.stablebarwidget")
        try JSONEncoder().encode(try #require(sent.widgets["my-tested-train"]?.last?.files)).write(to: file)
        #expect(try !String(contentsOf: file, encoding: .utf8).contains("my home"))

        #expect(try await received.open(file) == "my-tested-train")
        let opened = try #require(received.widgets["my-tested-train"])
        #expect(opened.map(\.manifest.version) == ["1.0.0"])
        #expect(opened[0].manifest.name == "Red train")
        #expect(opened[0].request.isShared == true)
        #expect(try receiver.document() == ["widgets": .array([])])
        await #expect { _ = try await received.open(file) } throws: { errorMessage($0).hasPrefix("You already have “Red train”") }
        #expect(receivedLibrary.installed.count == 1)
    }

    private func prepare(_ repository: StoreRepository, script: String = "") async throws -> URL {
        let fixture = try ThemeGalleryFixture()
        defer { fixture.close() }
        let store = try fixture.store()
        defer { store.stop() }
        let (library, described) = described(fixture, store, Writer([files(script: script)]))
        try await ask(described, .init(text: "The train from my home"))
        let version = try #require(described.widgets["my-tested-train"]?.last)
        let request = StorePullRequest(version: version, inspection: try await described.inspect(version.files), category: .time, account: "octocat",
                                       isOnBar: library.isActive(version.manifest), gitHub: { try await repository.answer($0, $1, $2) })
        return try await request.prepare(picture: Data("picture".utf8))
    }

    @Test func aPullRequestHoldsOnlyThePackageAndItsLines() async throws {
        let repository = StoreRepository()
        let url = try await prepare(repository, script: "#!/bin/bash\necho my-tested-train")
        #expect(await Set(repository.files.keys) == Set(["package.json", "config.json", "sample.json", "widget.sh", "preview.png"]
            .map { "packages/tested-train/\($0)" } + ["listing.json", "README.md"]))
        #expect(await repository.files["packages/tested-train/widget.sh"]?["mode"] == .string("100755"))
        #expect(try await repository.text("packages/tested-train/widget.sh") == "#!/bin/bash\necho tested-train")
        let manifest = try JSONDecoder().decode(WidgetPackageManifest.self, from: Data(await repository.text("packages/tested-train/package.json").utf8))
        #expect(manifest.id == "tested-train")
        #expect(manifest.author == "octocat")
        #expect(manifest.screenshot == "preview.png")
        #expect(try await repository.text("listing.json") == """
        {
          "tested-train": { "category": "time", "symbol": "calendar" },
          "weather": { "category": "utilities", "symbol": "cloud.sun" }
        }

        """)
        let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(url.path == "/stablebox/stablebar-packages/compare/main...octocat:widget/tested-train")
        #expect(query.first { $0.name == "title" }?.value == "feat: add the Train widget")
        #expect(query.allSatisfy { $0.value?.contains("my home") == false })
        #expect(await repository.calls.contains("POST repos/octocat/stablebar-packages/git/refs"))
    }

    @Test func anUpdateReplacesThePackagesRowAndItsBranch() async throws {
        let repository = StoreRepository(isMaintainer: true, trainAuthor: "octocat", hasBranch: true)
        let url = try await prepare(repository)
        let rows = try await repository.text("README.md").components(separatedBy: "\n").filter { $0.contains("<img") }
        #expect(rows.map { $0.firstMatch(of: /\*\*\[(.*)\]/).map { String($0.1) } } == ["Train", "Tested", "Weather"])
        #expect(url.path == "/stablebox/stablebar-packages/compare/main...stablebox:widget/tested-train")
        #expect(url.query()?.contains("title=feat%3A%20update%20the%20Train%20widget") == true)
        #expect(await repository.calls.last == "PATCH repos/stablebox/stablebar-packages/git/refs/heads/widget/tested-train")
        #expect(await !repository.calls.contains { $0.hasSuffix("/forks") })
    }

    @Test func anIDSomeoneElseHasInTheStoreGetsTheAccountsName() async throws {
        let repository = StoreRepository(trainAuthor: "someone")
        _ = try await prepare(repository)
        let config = try JSONDecoder().decode(Configuration.self, from: Data(await repository.text("packages/octocat-tested-train/config.json").utf8))
        #expect(config.widgets.map(\.id) == ["octocat-tested-train"])
        #expect(await !repository.files.keys.contains { $0.hasPrefix("packages/tested-train/") })
    }

    @Test func deletingAVersionKeepsTheOthersAndTheBar() async throws {
        let fixture = try ThemeGalleryFixture()
        defer { fixture.close() }
        let store = try fixture.store()
        defer { store.stop() }
        let (library, described) = described(fixture, store, Writer([files(), files(name: "Red train"), files(name: "Blue train")]))
        try await ask(described, .init(text: "The next train"))
        try await ask(described, .init(text: "Red", changing: .init(id: "my-tested-train", version: "1.0.0")))
        await library.selectInstalled(try #require(described.widgets["my-tested-train"]?.first?.manifest))
        await library.add(try #require(library.draft))
        await described.deleteVersion(try #require(described.widgets["my-tested-train"]?.last?.manifest))
        #expect(described.widgets["my-tested-train"]?.map(\.request.text) == ["The next train"])
        #expect(described.onBar("my-tested-train")?.number == 1)
        #expect(library.selections.map(\.settings) == [["city": .string("Bern")]])
        // The next one takes the number of the deleted one, and none of what was kept of it.
        try await ask(described, .init(text: "Blue", changing: .init(id: "my-tested-train", version: "1.0.0")))
        let next = try #require(described.widgets["my-tested-train"]?.last?.manifest)
        await library.selectInstalled(next)
        #expect(next.version == "1.0.1")
        #expect(library.draft?.inspection.manifest.name == "Blue train")
    }

    @Test func deletingLeavesNothingOfTheWidget() async throws {
        let fixture = try ThemeGalleryFixture()
        defer { fixture.close() }
        let store = try fixture.store()
        defer { store.stop() }
        let state = ScriptStateFolder(url: fixture.directory.appending(path: "state")), own = state.folder(ofDescribed: "my-tested-train")
        store.widgetScripts.stateFolder = state
        // A widget written by hand can use the same name.
        try fixture.write("", to: state.url.appending(path: "my-tested-train.json"))
        let script = files(script: #"echo "$STABLEBAR_STATE_DIR""#)
        let (library, described) = described(fixture, store, Writer([script, script]))
        try await ask(described, .init(text: "The next train"))
        try await ask(described, .init(text: "Bigger", changing: .init(id: "my-tested-train", version: "1.0.0")))
        let added = try #require(described.widgets["my-tested-train"]?.first?.manifest)
        await library.selectInstalled(added)
        await library.add(try #require(library.draft))
        #expect(store.configuration?.widgets.map(\.id) == ["my-tested-train"])
        try await awaitCondition { store.widgetScripts.scripts["my-tested-train"]?.output.text == own.url.path }
        library.removeDescribed(added)
        #expect(store.configuration?.widgets.isEmpty == true)
        #expect(described.widgets["my-tested-train"]?.count == 2)
        #expect(library.selections.map(\.settings) == [["city": .string("Bern")]])

        await described.delete("my-tested-train")
        #expect(described.error == nil)
        #expect(described.widgets.isEmpty)
        #expect(try fixture.document()["packages"] == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.packages.directory.appending(path: "my-tested-train").path))
        #expect(!FileManager.default.fileExists(atPath: own.url.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: state.url.path) == ["my-tested-train.json"])
    }

    @Test func deletingAWidgetThatAnIncludedFileAddsIsRefusedBeforeAnythingGoes() async throws {
        let fixture = try ThemeGalleryFixture(#"{"includes":["shared.json"],"widgets":[]}"#)
        defer { fixture.close() }
        let shared = fixture.directory.appending(path: "shared.json")
        try fixture.write("{}", to: shared)
        let store = try fixture.store()
        defer { store.stop() }
        let (library, described) = described(fixture, store, Writer([files(), files()]))
        try await ask(described, .init(text: "The next train"))
        try await ask(described, .init(text: "Bigger", changing: .init(id: "my-tested-train", version: "1.0.0")))
        try fixture.write(#"{"packages":[{"id":"my-tested-train","version":"1.0.1"}]}"#, to: shared)
        store.configurationStore.reloadConfiguration()
        #expect(store.configuration?.widgets.map(\.id) == ["my-tested-train"])
        await described.delete("my-tested-train")
        #expect(described.error == "A file that your configuration includes also adds “Train”. Take it out of that file first.")
        #expect(await library.loadInstalled())
        #expect(library.installed.count == 2)
    }

    @Test(arguments: [false, true]) func deletingTakesTheSettingsOfAWidgetOnTheBarOrOfAnUninstalledVersion(uninstalls: Bool) async throws {
        let fixture = try ThemeGalleryFixture()
        defer { fixture.close() }
        let store = try fixture.store()
        defer { store.stop() }
        let (library, described) = described(fixture, store, Writer([files(), files()]))
        try await ask(described, .init(text: "The next train"))
        try await ask(described, .init(text: "Bigger", changing: .init(id: "my-tested-train", version: "1.0.0")))
        let added = try #require(described.widgets["my-tested-train"]?.first?.manifest)
        await library.selectInstalled(added)
        await library.add(try #require(library.draft))
        if uninstalls { await library.uninstall(added) }
        #expect(library.selections.map(\.settings) == [["city": .string("Bern")]])
        await described.delete("my-tested-train")
        #expect(described.error == nil)
        #expect(described.widgets.isEmpty)
        #expect(store.configuration?.widgets.isEmpty == true)
        #expect(try fixture.document()["packages"] == nil)
        #expect(try fixture.document()["widgetOverrides"] == nil)
    }
}

@Test func whatWasSaidOutlivesAFailedTryButStaysWithItsWidget() {
    var machine = Machine()
    let train = Machine.Request(text: "Fix it", changing: .init(id: "my-train", version: "1.0.0"))
    let said = [Machine.Exchange(text: "Fix it", reply: "Enter your token.")]
    _ = machine.handle(.ask(train))
    #expect(machine.handle(.answered("Enter your token.")).isEmpty)
    _ = machine.handle(.ask(train))
    #expect(machine.request?.earlier == said)
    _ = machine.handle(.failed("Offline"))
    _ = machine.handle(.ask(train))
    #expect(machine.request?.earlier == said)
    _ = machine.handle(.answered("Enter your token."))
    _ = machine.handle(.ask(.init(text: "Fix it", changing: .init(id: "my-train", version: "1.0.1"))))
    #expect(machine.request?.earlier == [])
    _ = machine.handle(.answered("Which stop?"))
    _ = machine.handle(.ask(.init(text: "Bern", changing: .init(id: "my-train", version: "1.0.1"))))
    _ = machine.handle(.failed("Offline"))
    // Started anew.
    _ = machine.handle(.cancel)
    #expect(machine.mode == .idle)
}

@Test func cancelingStopsTheWriterAndIgnoresWhatItAnswersAfter() {
    var machine = Machine()
    let request = Machine.Request(text: "The next train")
    #expect(machine.handle(.ask(request)) == [.ask(request, correcting: nil)])
    #expect(machine.handle(.ask(.init(text: "Another"))).isEmpty)
    #expect(machine.handle(.cancel) == [.stop])
    #expect(machine.handle(.installed(.init(id: "my-tested-train", version: "1.0.0"))).isEmpty)
    #expect(machine.mode == .idle)
}

@Test func aChatAppGetsAsManyTriesAsThePersonGivesIt() {
    var machine = Machine()
    let request = Machine.Request(text: "The next train", writer: .chat)
    _ = machine.handle(.ask(request))
    for text in ["no", "still no"] {
        let refusal = Machine.Refusal(answer: text, error: "The answer has no JSON object.")
        #expect(machine.handle(.refused(refusal)) == [.ask(request, correcting: refusal)])
    }
    #expect(machine.request == request)
}

@Test func antigravitysModelsAreListedOnceWithTheirEfforts() {
    let models = antigravityModels("""
        gemini-4-neon-high\tGemini Neon (High)
        gemini-4-neon-low\tGemini Neon (Low)
        gemini-pro-orchestrator\tOrchestrator (Carbon)
        claude-opus-5-5-medium\tClaude Opus 5.5 (Medium)
        gemini-4-neon-xhigh\tGemini Neon (XHigh)
        gemini-5\tGemini 5

        """)
    #expect(models == [.init(id: "gemini-4-neon", name: "Gemini Neon", efforts: [.low, .high, .xhigh]),
                       .init(id: "claude-opus-5-5", name: "Claude Opus 5.5", efforts: [.medium]),
                       .init(id: "gemini-5", name: "Gemini 5")])
}

@Test @MainActor func anAntigravityModelSavedWithItsEffortIsKept() throws {
    let choice = scratchChoice(saved: ["widgetWriter": "antigravity", "widgetWriterModels": ["antigravity": "gemini-helium-high", "claude": "opus"]])
    #expect(choice.model(of: .antigravity)?.id == "gemini-helium")
    #expect(choice.effort(of: .antigravity, with: .init(id: "gemini-helium", name: "Gemini Helium")) == .high)
    #expect(choice.model(of: .claude)?.id == "opus")
}

@MainActor private func scratchChoice(saved: [String: Any] = [:]) -> WidgetWriterChoice {
    let defaults = UserDefaults(suiteName: UUID().uuidString)!
    for (key, value) in saved { defaults.set(value, forKey: key) }
    return WidgetWriterChoice(assistants: Assistants(defaults: defaults), defaults: defaults)
}

@Test @MainActor func aSavedWriterStaysWhateverTheDefaultAssistantIs() {
    let saved: [String: Any] = ["widgetWriter": "claude", "widgetWriterModels": ["claude": "haiku"]]
    let choice = scratchChoice(saved: saved), assistants = choice.assistants
    assistants.showSample()
    #expect(choice.writer == .claude && choice.model?.id == "haiku" && choice.effort == .medium)
    assistants.prefer(.codex)
    #expect(choice.writer == .claude && choice.model?.id == "haiku")
    assistants.prefer(.claude, model: "opus", effort: .high)
    #expect(choice.model?.id == "haiku" && choice.effort == .medium)
    choice.useDefault()
    #expect(choice.writer == .claude && choice.model?.id == "opus" && choice.effort == .high)
    // One that isn't on this Mac can't write.
    assistants.prefer(.antigravity)
    #expect(choice.writer == .claude && choice.model?.id == "sonnet" && choice.effort == .medium)
}

@Test @MainActor func aDisconnectedAssistantIsLeftOutUntilItIsConnectedAgain() {
    let defaults = UserDefaults(suiteName: UUID().uuidString)!
    defaults.set("claude", forKey: "widgetWriter")
    let assistants = Assistants(defaults: defaults), choice = WidgetWriterChoice(assistants: assistants, defaults: defaults)
    assistants.showSample()
    assistants.prefer(.claude, model: "opus")
    assistants.disconnect(.claude)
    #expect(assistants.preferred == nil && assistants.model == nil)
    #expect(choice.writer == .chat)
    #expect(Assistants(defaults: defaults).statuses == [.claude: .disconnected])
    assistants.connect(.claude)
    #expect(choice.writer == .claude)
    #expect(Assistants(defaults: defaults).statuses.isEmpty)
}

@Test @MainActor func paletteQuestionsUseTheModelOfTheDefaultAssistant() {
    let assistants = scratchChoice().assistants
    let claude = ["-p", "--permission-mode", "plan", "--no-session-persistence"]
    let codex = ["exec", "--skip-git-repo-check", "--ephemeral", "-s", "read-only", "-C", NSHomeDirectory()]
    #expect(PaletteAgents.arguments(for: .claude, "why", assistants: assistants) == claude + ["--", "why"])
    #expect(PaletteAgents.arguments(for: .codex, "why", assistants: assistants) == codex + ["--", "why"])
    assistants.prefer(.codex, model: "gpt-6-astra", effort: .high)
    #expect(PaletteAgents.arguments(for: .claude, "why", assistants: assistants) == claude + ["--", "why"])
    #expect(PaletteAgents.arguments(for: .codex, "why", assistants: assistants)
        == codex + ["-m", "gpt-6-astra", "-c", "model_reasoning_effort=\"high\"", "--", "why"])
}

@Test func claudeCodeSaysWhyItGaveNoWidget() throws {
    var stream = ClaudeCodeStream()
    _ = try stream.read(Data(#"{"type":"result","is_error":true,"subtype":"success","result":"Not logged in · Please run /login"}"#.utf8))
    #expect { try stream.answer() } throws: { errorMessage($0) == "Claude Code: Not logged in · Please run /login" }
}

@Test func anAnswerShowsAsItIsWritten() {
    let answer = #"{"plan":"Zürich \"HB\" 🚆","package":"{\"name\": \"Z\u00fcrich\"}","config":"a\nb"}"#
    var seen: [String] = []
    for end in answer.indices {
        let draft = DescribedWidgetDraft(String(answer[..<end]))
        if draft.writing == .plan { seen.append(draft.text) }
    }
    #expect(seen.last == #"Zürich "HB" 🚆"#)
    #expect(zip(seen, seen.dropFirst()).allSatisfy { $1.hasPrefix($0) })
    let draft = DescribedWidgetDraft("Here it is, \"done\":\n" + answer.dropLast(3))
    #expect(draft.finished == [.plan: #"Zürich "HB" 🚆"#, .package: #"{"name": "Zürich"}"#])
    #expect(draft.writing == .config)
    #expect(draft.text == "a\n")
}

@Test func claudeCodeStartingOverClearsWhatItWrote() throws {
    var stream = ClaudeCodeStream()
    let piece = #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"partial_json":"{\"plan\":\"A\""}}}"#
    #expect(try stream.read(Data(piece.utf8))?.finished == [.plan: "A"])
    _ = try stream.read(Data(#"{"type":"stream_event","event":{"type":"content_block_start"}}"#.utf8))
    #expect(try stream.read(Data(piece.utf8))?.finished == [.plan: "A"])
}

@Test func aDescribedWidgetRefreshesNoFasterThanItMay() throws {
    func intervals(_ package: String) throws -> [Double?] {
        let files = DescribedWidgetFiles(package: package, config: #"""
            {"widgets":[{"id":"my-page","position":"right","type":"script","command":"date","interval":0.001}],
             "providers":{"page":{"type":"http","interval":0.001},"cpu":{"type":"system","interval":0.1},"slow":{"type":"system","interval":30}}}
            """#, sample: "", script: "")
        let root = try JSONDecoder().decode([String: ConfigurationValue].self, from: Data(try files.slowedDown().config.utf8))
        guard case let .array(widgets)? = root["widgets"], case let .object(widget)? = widgets.first, case let .object(providers)? = root["providers"] else { return [] }
        return try [.object(widget), providers["page"]!, providers["cpu"]!, providers["slow"]!].map { value in
            guard case let .object(object) = value else { return nil }
            return try object["interval"]?.decoded(Double.self)
        }
    }
    #expect(try intervals("{}") == [1, 10, 1, 30])
    #expect(try intervals(#"{"hosts":["example.com"]}"#) == [10, 10, 1, 30])
}

@Test func anAppTheDescriptionNamesComesWithItsAppleScript() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    for name in ["Ardia", "Ar"] {
        let contents = folder.appending(path: "\(name).app/Contents")
        try FileManager.default.createDirectory(at: contents.appending(path: "Resources"), withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": "com.example.\(name)", "OSAScriptingDefinition": "App.sdef"]
        try PropertyListEncoder().encode(info).write(to: contents.appending(path: "Info.plist"))
        try Data(#"<dictionary><suite><class name="window"><property name="title"/><element type="tab"/></class></suite></dictionary>"#.utf8)
            .write(to: contents.appending(path: "Resources/App.sdef"))
    }
    let apps = try namedApps(in: "the focused tab of ardia’s browser", folders: [folder])
    #expect(apps == [NamedApp(name: "Ardia", bundleID: "com.example.Ardia", classes: ["window: title, elements of tab"])])
}

@Suite struct DescribedWidgetEditTests {
    private let files = DescribedWidgetFiles(package: "{}", config: #"""
        {
          "widgets": [{ "id": "my-tested-train", "position": "right", "type": "clock", "popupName": "trains" }],
          "popups": { "trains": { "style": {}, "layout": { "type": "column", "children": [
            { "type": "text", "text": "Trains" },
            { "type": "list", "source": "trains", "row": { "type": "row", "children": [
              { "type": "field", "field": "time", "style": { "fontWeight": "semibold" } },
              { "type": "field", "field": "delay", "style": { "foreground": "#e5533d", "width": 28 } }
            ] } }
          ] } } }
        }
        """#, sample: "", script: "")

    private func row(of files: DescribedWidgetFiles) throws -> [PopupBlock] {
        let configuration = try JSONDecoder().decode(Configuration.self, from: Data(files.config.utf8))
        guard case let .column(blocks)? = configuration.popups["trains"]?.layout.content, case let .list(_, row, _) = blocks[1].content,
              case let .row(children) = row.content else { return [] }
        return children
    }

    @Test func aClickChangesOnlyThePartItPointsAt() throws {
        var delay = try #require(DescribedWidgetEdit(BlockPath(root: .popup, steps: [1, 0, 1]), name: "Delay", in: files))
        delay.toggle(.green)
        delay.toggleBold()
        #expect(delay.summary == "Green, bold")
        let children = try row(of: delay.edited())
        #expect(children.map(\.style.fontWeight) == ["semibold", "bold"])
        #expect(children[1].style.width == 28)
        #expect(children[0].style.foreground == nil)
        delay.toggle(.green)
        delay.toggleBold()
        #expect(delay.summary.isEmpty)
        #expect(delay.block == delay.original)
    }

    @Test func hidingTakesThePartOutOfItsRow() throws {
        var time = try #require(DescribedWidgetEdit(BlockPath(root: .popup, steps: [1, 0, 0]), name: "Time", in: files))
        time.hide()
        let children = try row(of: time.edited())
        #expect(children.count == 1)
        #expect(children.first?.style.width == 28)
    }

    @Test func aWidgetWithoutALayoutChangesAsAWhole() throws {
        var tile = try #require(DescribedWidgetEdit(BlockPath(root: .tile), name: "On the bar", in: files))
        #expect(!tile.canHide)
        tile.toggle(.red)
        let configuration = try JSONDecoder().decode(Configuration.self, from: Data(tile.edited().config.utf8))
        #expect(configuration.widgets[0].style.foreground != nil)
        #expect(DescribedWidgetEdit(BlockPath(root: .layout), name: "Clock", in: files) == nil)
    }
}

@Test func theScriptShowsWhatAFixTookOutAndPutIn() {
    let lines = ScriptLine.lines(of: "a\nB\nc\nd", since: "a\nb\nc")
    #expect(lines == [ScriptLine(text: "a"), ScriptLine(text: "b", change: .removed), ScriptLine(text: "B", change: .added),
                      ScriptLine(text: "c"), ScriptLine(text: "d", change: .added)])
}
