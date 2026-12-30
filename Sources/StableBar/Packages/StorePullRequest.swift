import SwiftUI

/// A pull request that offers a described widget in the Store, ready but for the click that sends it: a branch on GitHub
/// with the package, its picture and its lines in the Store's lists, made as the account the GitHub CLI is signed in to.
@MainActor struct StorePullRequest {
    /// Sends one request to GitHub's REST API and returns its answer.
    typealias GitHub = @Sendable (_ method: String, _ path: String, _ body: [String: ConfigurationValue]?) async throws -> Data

    nonisolated static let repositoryPath = "stablebox/stablebar-packages"

    let version: DescribedWidgets.Version
    let inspection: WidgetPackageInspection
    let category: WidgetCategory
    let account: String
    let isOnBar: Bool
    var gitHub: GitHub = gitHubCLI

    private struct Repository: Decodable {
        struct Permissions: Decodable { let push: Bool }
        let permissions: Permissions
    }

    private struct Branch: Decodable {
        struct Commit: Decodable {
            struct Details: Decodable { let tree: Object }
            let sha: String
            let commit: Details
        }
        let commit: Commit
    }

    private struct Object: Decodable { let sha: String }

    /// Puts the branch on GitHub and returns the page with the pull request filled in.
    func prepare(picture: Data) async throws -> URL {
        let store = Self.repositoryPath
        let main = try await send(Branch.self, "GET", "repos/\(store)/branches/main").commit
        let (id, isUpdate) = try await storeID(at: main.sha)
        let files = try storeFiles(id: id)
        let manifest = try JSONDecoder().decode(WidgetPackageManifest.self, from: Data(files.package.utf8))
        let listing = try await text("listing.json", at: main.sha), readme = try await text("README.md", at: main.sha)

        // Someone who can push to the Store's repository needs no fork, and a fork under its old owner would end the
        // redirect that installed copies still use.
        let target = try await send(Repository.self, "GET", "repos/\(store)").permissions.push ? store : fork()
        let folder = "packages/\(id)"
        let blob = try await send(Object.self, "POST", "repos/\(target)/git/blobs", [
            "content": .string(picture.base64EncodedString()), "encoding": .string("base64")
        ])
        func file(_ path: String, _ text: String, mode: String = "100644") -> ConfigurationValue {
            .object(["path": .string(path), "mode": .string(mode), "type": .string("blob"), "content": .string(text)])
        }
        var tree = [
            file("\(folder)/package.json", files.package), file("\(folder)/config.json", files.config), file("\(folder)/sample.json", files.sample),
            .object(["path": .string("\(folder)/preview.png"), "mode": .string("100644"), "type": .string("blob"), "sha": .string(blob.sha)]),
            file("listing.json", try Self.listing(listing, adding: id, category: category, symbol: symbol)),
            file("README.md", Self.readme(readme, listing: manifest))
        ]
        if !files.script.isEmpty { tree.append(file("\(folder)/widget.sh", files.script, mode: "100755")) }
        let title = "feat: \(isUpdate ? "update" : "add") the \(manifest.name) widget"
        let newTree = try await send(Object.self, "POST", "repos/\(target)/git/trees", ["base_tree": .string(main.commit.tree.sha), "tree": .array(tree)])
        let commit = try await send(Object.self, "POST", "repos/\(target)/git/commits", [
            "message": .string(title), "tree": .string(newTree.sha), "parents": .array([.string(main.sha)])
        ])
        let branch = "widget/\(id)"
        do {
            _ = try await gitHub("POST", "repos/\(target)/git/refs", ["ref": .string("refs/heads/\(branch)"), "sha": .string(commit.sha)])
        } catch {
            // The branch is there from an earlier version, whose pull request then shows this one.
            _ = try await gitHub("PATCH", "repos/\(target)/git/refs/heads/\(branch)", ["sha": .string(commit.sha), "force": .bool(true)])
        }
        let pictureURL = "https://raw.githubusercontent.com/\(target)/\(commit.sha)/\(folder)/preview.png"
        let query = [("expand", "1"), ("title", title), ("body", description(manifest, picture: pictureURL, isUpdate: isUpdate))]
            .map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: Feedback.unreserved)!)" }.joined(separator: "&")
        return URL(string: "https://github.com/\(store)/compare/main...\(target.prefix { $0 != "/" }):\(branch)?\(query)")!
    }

    // MARK: The package

    /// The widget's ID without the `my-` of a described one, after the account's name when someone else's package has it.
    private func storeID(at commit: String) async throws -> (id: String, isUpdate: Bool) {
        struct Folder: Decodable { let name: String }
        let id = String(version.manifest.id.trimmingPrefix("my-")), ownID = "\(account.lowercased())-\(id)"
        let taken = try await send([Folder].self, "GET", "repos/\(Self.repositoryPath)/contents/packages?ref=\(commit)").map(\.name)
        guard taken.contains(id) else { return (id, false) }
        let manifest = try JSONDecoder().decode(WidgetPackageManifest.self, from: Data(await text("packages/\(id)/package.json", at: commit).utf8))
        return manifest.author == account ? (id, true) : (ownID, taken.contains(ownID))
    }

    /// The package as the Store lists it.
    private func storeFiles(id: String) throws -> DescribedWidgetFiles {
        let files = version.files, old = version.manifest.id
        var manifest = try JSONDecoder().decode([String: ConfigurationValue].self, from: Data(files.package.replacing(old, with: id).utf8))
        manifest["author"] = .string(account)
        manifest["repository"] = .string("https://github.com/\(Self.repositoryPath)")
        manifest["screenshot"] = .string("preview.png")
        // The README's script lists an empty one as “Needs” nothing.
        for name in ["requires", "permissions", "hosts"] where manifest[name] == .array([]) { manifest[name] = nil }
        return DescribedWidgetFiles(package: String(decoding: try configurationData(manifest), as: UTF8.self) + "\n",
                                    config: files.config.replacing(old, with: id), sample: files.sample.replacing(old, with: id),
                                    script: files.script.replacing(old, with: id))
    }

    /// The SF Symbol that stands for the widget in the Store.
    private var symbol: String {
        inspection.widgets[0].icon.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil ? nil : $0 } ?? category.symbol
    }

    /// The widget with its sample on a card over a plain background, as the README's other previews.
    static func picture(of inspection: WidgetPackageInspection) async throws -> Data {
        let look = try JSONDecoder().decode(Configuration.self, from: Data(#"{"widgets":[]}"#.utf8))
        let tile = StoreWidgetScene(data: PackagePreviewData(inspection), symbol: "cube", state: 0, look: look, scheme: .light).tile
            .padding(.horizontal, 6)
            .background(.white, in: RoundedRectangle(cornerRadius: 10))
        let size = NSSize(width: 260, height: 72)
        let drawn = tile.scaleEffect(min(1, 240 / NSHostingView(rootView: tile).fittingSize.width))
            .frame(width: size.width, height: size.height)
            .background(Color(red: 0.918, green: 0.922, blue: 0.945))
        return try await OffscreenSnapshot.png(drawn, size: size, pixels: NSSize(width: 520, height: 144), dark: false, settle: .still, name: "The picture")
    }

    // MARK: The Store's lists

    /// `listing.json` with the package, unless it's there already.
    private static func listing(_ text: String, adding id: String, category: WidgetCategory, symbol: String) throws -> String {
        var listing = try JSONDecoder().decode([String: [String: String]].self, from: Data(text.utf8))
        if listing[id] == nil { listing[id] = ["category": category.rawValue, "symbol": symbol] }
        let lines = listing.sorted { $0.key < $1.key }.map { #"  "\#($0)": { "category": "\#($1["category"]!)", "symbol": "\#($1["symbol"]!)" }"# }
        return "{\n\(lines.joined(separator: ",\n"))\n}\n"
    }

    /// The README with the package's row in its table, as `scripts/update-readme.sh` there writes it: CI compares them.
    private static func readme(_ text: String, listing manifest: WidgetPackageManifest) -> String {
        let folder = "packages/\(manifest.id)"
        let access = [manifest.kind == nil ? "Runs commands" : "No commands"] + access(manifest)
        let row = "| <img src=\"\(folder)/preview.png\" width=\"260\" alt=\"\"> | **[\(manifest.name)](\(folder))**<br>\(manifest.description ?? "null") | \(access.joined(separator: "<br>")) |"
        func listed(_ line: String) -> String? { line.firstMatch(of: /\*\*\[.*\]\((packages\/[^)]+)\)\*\*<br>/).map { String($0.1) } }
        var lines = text.components(separatedBy: "\n")
        lines.removeAll { listed($0) == folder }
        // The script lists the folders with their slash, which sorts after a dash.
        let index = lines.firstIndex { $0 == "<!-- /packages -->" || listed($0).map { "\($0)/" > "\(folder)/" } == true }
        lines.insert(row, at: index ?? lines.endIndex)
        return lines.joined(separator: "\n")
    }

    private static func access(_ manifest: WidgetPackageManifest) -> [String] {
        [("Needs ", manifest.requires), ("Permissions: ", manifest.permissions.map(\.rawValue)), ("Contacts ", manifest.hosts)]
            .filter { !$0.1.isEmpty }.map { $0 + $1.joined(separator: ", ") }
    }

    /// The pull request's text, in the parts of the repository's template.
    private func description(_ manifest: WidgetPackageManifest, picture: String, isUpdate: Bool) -> String {
        let commands = inspection.commands.isEmpty ? ["Runs no commands"] : inspection.commands.map { "Runs `\($0)`" }
        return """
        ## Package

        <img src="\(picture)" width="260" alt="">

        **\(manifest.name)**: \(manifest.description ?? "")

        ## Changes

        \(isUpdate ? "Updates it to version \(manifest.version)." : "The first version in the Store.")

        ## Access

        \((commands + Self.access(manifest)).map { "- \($0)" }.joined(separator: "\n"))

        ## Testing

        StableBar\(AppVersion.release.map { " \($0)" } ?? "") read the package and drew the picture above from its sample. \
        \(isOnBar ? "This version is on my bar." : "This version isn't on my bar yet.") I haven't run `scripts/check-package.sh`.

        Written by \(version.request.writer ?? "an AI assistant") through StableBar's Generate a widget.
        """
    }

    // MARK: GitHub

    private func fork() async throws -> String {
        struct Fork: Decodable { let fullName: String }
        let fork = try await send(Fork.self, "POST", "repos/\(Self.repositoryPath)/forks", [:]).fullName
        // GitHub answers before it has copied the repository.
        for _ in 0..<30 {
            if (try? await gitHub("GET", "repos/\(fork)/branches/main", nil)) != nil { break }
            try await Task.sleep(for: .seconds(1))
        }
        return fork
    }

    private func text(_ path: String, at commit: String) async throws -> String {
        struct File: Decodable { let content: String }
        let file = try await send(File.self, "GET", "repos/\(Self.repositoryPath)/contents/\(path)?ref=\(commit)")
        return String(decoding: Data(base64Encoded: file.content, options: .ignoreUnknownCharacters) ?? Data(), as: UTF8.self)
    }

    private func send<Answer: Decodable>(_ type: Answer.Type, _ method: String, _ path: String,
                                         _ body: [String: ConfigurationValue]? = nil) async throws -> Answer {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(type, from: await gitHub(method, path, body))
    }

    nonisolated static let gitHubCLI: GitHub = { method, path, body in
        guard let gh = Feedback.gitHubCLI() else { throw CommandFailure(message: "The GitHub CLI was not found.") }
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try configurationData(body ?? [:]).write(to: file)
        return try await runCommand(gh.path, arguments: ["api", "--hostname", "github.com", "--method", method, path]
            + (body == nil ? [] : ["--input", file.path]), timeout: 60)
    }
}
