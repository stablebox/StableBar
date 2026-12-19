import AppKit
import SwiftUI

/// The Included, Yours and Store themes as cards. A view of its own, so a preview, download or error that arrives redraws
/// the gallery, not the rest of Appearance.
struct ThemeGalleryGrid: View {
    let editor: ConfigurationEditor
    let screen: ScreenKind?
    let screenTheme: WidgetPackageSelection?
    let themesInUse: Set<String>
    let appearance: BarAppearance

    private var gallery: ThemeGallery { editor.gallery }

    var body: some View {
        let sections = gallerySections
        let items = sections.flatMap(\.items)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(sections, id: \.title) { section in
                Text(section.title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                    .padding(.top, 8).padding(.horizontal, 2)
                let columns = [GridItem(.adaptive(minimum: 200), spacing: 10)]
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(section.items) { card($0) }
                }
            }
            ForEach(items) { item in
                if let error = gallery.error(for: item.id) {
                    Label("\(item.title): \(error)", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            if gallery.storeUnavailable {
                Text("The Store is unavailable. Your installed themes are ready to use.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var gallerySections: [(title: String, items: [ThemeItem])] {
        let installed = gallery.choices.onePerTheme(keeping: Set([gallery.selectedKey] + (screenTheme.map { [$0.key] } ?? [])))
            .filter { !$0.isBundled }
        let isYours = { (choice: ThemeChoice) in [.installed, .local, .saved, .themeLink, .barLink, .retired].contains(gallery.source(of: choice)) }
        let yours = installed.filter(isYours)
        let fromSources = installed.filter { !isYours($0) }.map(ThemeItem.installed)
            + gallery.storeThemes.map(ThemeItem.store)
        return [("Included", gallery.choices.filter(\.isBundled).map(ThemeItem.installed)),
                ("Yours", yours.map(ThemeItem.installed).sorted { $0.title < $1.title }),
                ("Store", fromSources.sorted { $0.title < $1.title })].filter { !$0.items.isEmpty }
    }

    private func card(_ item: ThemeItem) -> ThemeCard {
        let look = gallery.previews[item.id]
        switch item {
        case let .installed(choice):
            let selected = screenTheme.map { $0.enabled ? $0.key : "built-in" } ?? gallery.selectedKey
            return ThemeCard(title: choice.isLegacy ? choice.title : choice.manifest.name, look: look, appearance: appearance,
                             isSelected: selected == choice.key,
                             isEdited: gallery.editedThemes.contains(choice.manifest.id), showsPopup: true,
                             progress: gallery.progress[item.id], error: gallery.error(for: item.id), source: gallery.source(of: choice),
                             showInFinder: choice.isBundled ? nil : { NSWorkspace.shared.activateFileViewerSelecting([choice.directory]) },
                             delete: choice.isBundled ? nil : { Task { await gallery.delete(choice) } }, inUse: themesInUse.contains(choice.key)) {
                gallery.select(choice, on: screen, everyBar: editor.themeChangesEveryBar)
            }
        case let .store(entry):
            return ThemeCard(title: entry.name, look: look, appearance: appearance, showsPopup: true,
                             progress: gallery.progress[item.id],
                             error: gallery.error(for: item.id), isStore: true,
                             source: entry.sourceID == PackageSource.storeID ? nil : .privateSource(gallery.sourceName(entry.sourceID))) {
                Task { await gallery.get(entry, on: screen, everyBar: editor.themeChangesEveryBar) }
            }
        }
    }
}

private enum ThemeItem: Identifiable {
    case installed(ThemeChoice)
    case store(PackageIndex.Entry)

    var id: String {
        switch self {
        case let .installed(choice): choice.key
        case let .store(entry): entry.key
        }
    }

    var title: String {
        switch self {
        case let .installed(choice): choice.title
        case let .store(entry): entry.name
        }
    }
}
