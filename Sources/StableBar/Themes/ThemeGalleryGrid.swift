import AppKit
import SwiftUI

/// The Included, Yours and Store themes, as the Store's wall shows them. A view of its own, so a preview, download or error that
/// arrives redraws the gallery, not the rest of Appearance.
struct ThemeGalleryGrid: View {
    let editor: ConfigurationEditor
    let pictures: StorePictures
    let screen: ScreenKind?
    let screenTheme: WidgetPackageSelection?
    let themesInUse: Set<String>
    let appearance: BarAppearance
    let width: CGFloat
    @Environment(\.displayScale) private var displayScale
    @Environment(\.offscreenSnapshot) private var offscreen

    /// What the pictures are drawn from; nil for a theme that's still loading.
    private struct Drawn: Equatable {
        let themes: [String?]
        let style: StorePictures.Style
    }

    private var gallery: ThemeGallery { editor.gallery }

    var body: some View {
        let sections = gallerySections
        let items = sections.flatMap(\.items)
        // Offscreen drawings are twice their size in points.
        let style = StorePictures.Style(document: [:], dark: appearance == .dark, scale: offscreen ? 2 : displayScale)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(sections, id: \.title) { section in
                Text(section.title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                    .padding(.top, 8).padding(.horizontal, 2)
                StoreColumns {
                    ForEach(section.items) { item in
                        let entry = entry(item)
                        card(item, entry: entry)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("wall")) } action: { entry.picture.place = $0 }
                    }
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
        .coordinateSpace(.named("wall"))
        .onGeometryChange(for: CGRect.self) { $0.bounds(of: .scrollView) ?? .zero } action: { pictures.visible = $0 }
        .onChange(of: Drawn(themes: items.map { gallery.previews[$0.id] == nil ? nil : $0.id }, style: style), initial: true) {
            draw(items.map(entry), style: style)
        }
    }

    private func draw(_ entries: [StoreWallEntry], style: StorePictures.Style) {
        guard let look = editor.store.configuration else { return }
        pictures.draw(StorePictures.Job(drawings: entries.filter(\.isDrawable).map {
            StorePictures.Drawing(picture: $0.picture, content: $0.content, version: $0.version)
        }, isLoading: entries.isEmpty || entries.contains(where: \.isLoading), look: look, style: style))
    }

    private func entry(_ item: ThemeItem) -> StoreWallEntry {
        let content: StoreStage.Content = if let preview = gallery.previews[item.id] {
            .theme(preview)
        } else if gallery.error(for: item.id) != nil {
            .unavailable(symbol: item.storeItem.symbol)
        } else {
            .loading
        }
        return StoreWallEntry(item: item.storeItem, picture: pictures.picture(item.storeItem.id, isTheme: true), content: content,
                              version: item.version)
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

    private func card(_ item: ThemeItem, entry: StoreWallEntry) -> ThemeCard {
        let column = StoreColumns.width(in: width)
        switch item {
        case let .installed(choice):
            let selected = screenTheme.map { $0.enabled ? $0.key : "built-in" } ?? gallery.selectedKey
            return ThemeCard(title: choice.isLegacy ? choice.title : choice.manifest.name, entry: entry, width: column,
                             isSelected: selected == choice.key, isEdited: gallery.editedThemes.contains(choice.manifest.id),
                             progress: gallery.progress[item.id], source: gallery.source(of: choice),
                             showInFinder: choice.isBundled ? nil : { NSWorkspace.shared.activateFileViewerSelecting([choice.directory]) },
                             delete: choice.isBundled ? nil : { Task { await gallery.delete(choice) } }, inUse: themesInUse.contains(choice.key)) {
                gallery.select(choice, on: screen, everyBar: editor.themeChangesEveryBar)
            }
        case let .store(theme):
            return ThemeCard(title: theme.name, entry: entry, width: column, progress: gallery.progress[item.id], isStore: true,
                             source: theme.sourceID == PackageSource.storeID ? nil : .privateSource(gallery.sourceName(theme.sourceID))) {
                Task { await gallery.get(theme, on: screen, everyBar: editor.themeChangesEveryBar) }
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

    var storeItem: StoreItem {
        switch self {
        case let .installed(choice): .theme(choice)
        case let .store(entry): .entry(entry)
        }
    }

    /// Of its picture, which the Store draws too. An installed theme's ID already has its version.
    var version: String {
        switch self {
        case .installed: ""
        case let .store(entry): entry.version
        }
    }

    var title: String {
        switch self {
        case let .installed(choice): choice.title
        case let .store(entry): entry.name
        }
    }
}
