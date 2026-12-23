import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// A described widget in one file, which the app opens as a new widget.
    static let stableBarWidget = UTType(exportedAs: "org.stablebar.widget", conformingTo: .json)
}

/// A button that sends a version of a described widget to someone as a file.
struct DescribedWidgetShareButton: View {
    let version: DescribedWidgets.Version
    @State private var isOpen = false

    var body: some View {
        Button { isOpen = true } label: { Image(systemName: "square.and.arrow.up") }
            .help("Share…")
            .accessibilityLabel("Share…")
            .popover(isPresented: $isOpen, arrowEdge: .bottom) { DescribedWidgetShare(version: version).padding(16).frame(width: 340) }
    }
}

/// What the file holds and what stays on this Mac, with ways to send it.
struct DescribedWidgetShare: View {
    let version: DescribedWidgets.Version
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
        }
        .font(.system(size: 12))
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
