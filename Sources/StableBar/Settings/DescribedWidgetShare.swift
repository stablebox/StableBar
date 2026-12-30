import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// A described widget in one file, which the app opens as a new widget.
    static let stableBarWidget = UTType(exportedAs: "org.stablebar.widget", conformingTo: .json)
}

/// A button that sends a version of a described widget to someone as a file, or offers it in the Store.
struct DescribedWidgetShareButton: View {
    let version: DescribedWidgets.Version
    let library: PackageLibrary
    @State private var isOpen = false

    var body: some View {
        Button { isOpen = true } label: { Image(systemName: "square.and.arrow.up") }
            .help("Share…")
            .accessibilityLabel("Share…")
            .popover(isPresented: $isOpen, arrowEdge: .bottom) { DescribedWidgetShare(version: version, library: library) }
    }
}

/// What the file holds and what stays on this Mac, with ways to send it, then the way to the Store.
struct DescribedWidgetShare: View {
    let version: DescribedWidgets.Version
    let library: PackageLibrary
    var offer = DescribedWidgetStoreOffer.Stage.checking
    @State private var anchor = NSView()

    /// Where the sent files go, emptied each time Share opens.
    private static let folder = FileManager.default.temporaryDirectory.appending(path: "Shared Widgets", directoryHint: .isDirectory)

    private var fileName: String { "\(version.manifest.name.replacing("/", with: "-")).stablebarwidget" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Share “\(version.manifest.name)”").font(.system(size: 13, weight: .semibold))
            VStack(alignment: .leading, spacing: 6) {
                row("doc", "Version \(version.number) in a file. Opening it on another Mac shows it in StableBar, to look at and add.")
                row("eye", "It can hold names from your description, such as a place or a server.")
                row("lock", "Your saved tokens, your settings and what you typed stay on this Mac.")
            }
            .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Save…", action: save)
                Button("Send…", action: send).buttonStyle(.borderedProminent).background(MenuAnchor(view: anchor))
            }
            .padding(.top, 2)
            Divider().padding(.vertical, 4)
            DescribedWidgetStoreOffer(version: version, library: library, stage: offer)
        }
        .font(.system(size: 12))
        .padding(16)
        .frame(width: 340)
        .onAppear { try? FileManager.default.removeItem(at: Self.folder) }
    }

    private func row(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).frame(width: 18)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = fileName
        panel.allowedContentTypes = [.stableBarWidget]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try JSONEncoder().encode(version.files).write(to: url) } catch { NSAlert(error: error).runModal() }
    }

    private func send() {
        // A folder of its own: a later file mustn't replace one that an app still sends.
        let folder = Self.folder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: fileName)
            try JSONEncoder().encode(version.files).write(to: file)
            NSSharingServicePicker(items: [file]).show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}

/// Prepares the pull request that offers the widget in the Store, up to the click on GitHub that sends it.
struct DescribedWidgetStoreOffer: View {
    enum Stage: Equatable {
        case checking
        /// The GitHub CLI is missing or signed out.
        case noAccount
        case ready(account: String, error: String? = nil)
        case preparing(account: String)
        case opened(URL)
    }

    let version: DescribedWidgets.Version
    let library: PackageLibrary
    @State var stage = Stage.checking
    @State private var category = WidgetCategory.utilities
    @State private var terminalError: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Offer it in the Store").font(.system(size: 13, weight: .semibold))
            if version.files.isZsh {
                text("Its script is written for zsh, which the Store doesn’t take. A new version in bash does the same.")
                trailing { Button("Rewrite in bash", action: rewrite) }
            } else {
                switch stage {
                case .checking: ProgressView().controlSize(.small)
                case .noAccount: signIn
                case let .ready(account, error): offer(account, error: error, isPreparing: false)
                case let .preparing(account): offer(account, error: nil, isPreparing: true)
                case let .opened(url):
                    text("The pull request is filled in, in your browser. Read it through and choose **Create pull request** to send it.")
                    trailing { Button("Open again") { NSWorkspace.shared.open(url) } }
                }
            }
        }
        .task {
            guard stage == .checking, !version.files.isZsh else { return }
            stage = await Feedback.gitHubAccount().map { .ready(account: $0) } ?? .noAccount
        }
    }

    @ViewBuilder private func offer(_ account: String, error: String?, isPreparing: Bool) -> some View {
        text("StableBar puts this version and its picture on GitHub as @\(account), where anyone can see them, and fills in a pull request. You send it from there, and a maintainer reads it before it’s in the Store.")
        if let error { StoreErrorLabel(error) }
        HStack {
            Picker("Category", selection: $category) {
                ForEach(WidgetCategory.allCases, id: \.self) { Text($0.title) }
            }
            .labelsHidden()
            .fixedSize()
            Spacer()
            if isPreparing { ProgressView().controlSize(.small) }
            Button("Prepare pull request") { Task { await prepare(as: account) } }
        }
        .disabled(isPreparing)
    }

    @ViewBuilder private var signIn: some View {
        let isInstalled = Feedback.gitHubCLI() != nil
        let brew = executableFile(named: "brew", path: shellEnvironment.withLock { $0["PATH", default: ""] })
        text("StableBar prepares the pull request with GitHub’s own command, gh. \(isInstalled ? "Sign in to it" : "Install it and sign in"), then open this again.")
        if let terminalError { StoreErrorLabel(terminalError) }
        trailing {
            if isInstalled || brew != nil {
                Button(isInstalled ? "Sign in in the terminal" : "Install in the terminal") {
                    runInTerminal((isInstalled ? "" : "brew install gh && ") + "gh auth login --hostname github.com --web")
                }
            } else {
                Link("Get gh", destination: URL(string: "https://cli.github.com")!)
            }
        }
    }

    private func text(_ text: LocalizedStringKey) -> some View {
        Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func trailing(@ViewBuilder _ content: () -> some View) -> some View {
        HStack {
            Spacer()
            content()
        }
    }

    private func prepare(as account: String) async {
        stage = .preparing(account: account)
        do {
            let inspection = try await library.described.inspect(version.files)
            let request = StorePullRequest(version: version, inspection: inspection, category: category, account: account,
                                           isOnBar: library.isActive(version.manifest))
            let url = try await request.prepare(picture: StorePullRequest.picture(of: inspection))
            NSWorkspace.shared.open(url)
            stage = .opened(url)
        } catch {
            stage = .ready(account: account, error: errorMessage(error))
        }
    }

    private func rewrite() {
        library.described.ask("Rewrite widget.sh in bash, for the Store. It does the same as now.",
                              changing: .init(id: version.manifest.id, version: version.manifest.version))
        dismiss()
    }

    private func runInTerminal(_ command: String) {
        do {
            try openInTerminal(command, script: FileManager.default.temporaryDirectory.appending(path: "StableBar-gh"))
        } catch {
            terminalError = errorMessage(error)
        }
    }
}
