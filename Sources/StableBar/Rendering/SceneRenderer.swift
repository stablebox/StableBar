import AppKit
import Foundation
import os
import SwiftUI

/// Draws scene files offscreen. A scene's store is built the way the tests build theirs: its
/// configuration is read and its widgets get the scene's sample outputs, so no command, provider,
/// window manager or network request runs, and nothing asks for a permission.
@MainActor
enum SceneRenderer {
    /// A store showing `scene` in `appearance`, which runs nothing. `directory` holds the local Store
    /// index. A configuration path is relative to `sceneURL`, and an inline configuration reads as if it
    /// were `<scene>.configuration.json` beside it, so its includes resolve there and Settings shows the
    /// same path on every run. A scene's packages are installed in `directory`, and since packages are read
    /// from beside the configuration, its inline configuration is then written there.
    static func store(for scene: SceneFile, at sceneURL: URL, in directory: URL, themes: URL?,
                      appearance: SceneFile.Appearance = .light) throws -> BarStore {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let folder = sceneURL.deletingLastPathComponent()
        let configurationURL: URL
        let data: Data?
        switch scene.configuration {
        case let .inline(document):
            let name = "\(sceneURL.deletingPathExtension().lastPathComponent).configuration.json"
            let encoded = try JSONEncoder().encode(document)
            if scene.packages.isEmpty {
                configurationURL = folder.appending(path: name)
            } else {
                // A package's settings are read from the configuration file.
                configurationURL = directory.appending(path: name)
                try encoded.write(to: configurationURL)
            }
            data = encoded
        case let .file(path):
            configurationURL = URL(filePath: path, relativeTo: folder).standardizedFileURL
            data = nil
        }
        let packages = WidgetPackageStore(directory: directory.appending(path: "packages"))
        for path in scene.packages {
            let source = URL(filePath: path, relativeTo: folder).standardizedFileURL
            let id = try packages.manifest(at: source).id
            let listed = scene.storeIndex.contains { if case let .object(entry) = $0 { entry["id"] == .string(id) } else { false } }
            var record = scene.barLink == nil && scene.draw != .shareLink && !listed ? PackageInstallRecord.local : PackageInstallRecord(.store)
            record.origin = scene.packageOrigins[path]
            _ = try packages.install(source, record: record)
        }
        let store = BarStore(configurationURL: configurationURL, themesDirectory: themes)
        var loader = ConfigurationLoader()
        loader.themesDirectory = themes
        let context = ConfigurationContext(appearance: appearance.rawValue)
        let configuration = try loader.load(configurationURL, data: data, context: context)
        store.showWithoutRunning(configuration, loader: loader, context: context, setup: ScreenSetup([display]))

        var providers: [String: ScriptWidget] = [:]
        for widget in configuration.widgets where widget.enabled {
            switch widget.content {
            case let .provider(name):
                let script = try providers[name] ?? sample(scene, keys: [widget.id, name])
                providers[name] = script
                store.widgetScripts.scripts[widget.id] = script
            case .script:
                store.widgetScripts.scripts[widget.id] = try sample(scene, keys: [widget.id])
            default:
                break
            }
        }
        for (id, error) in scene.errors {
            store.widgetScripts.scripts[id]?.error = error
            store.widgetScripts.scripts[id]?.diagnostics.lastUpdated = DocsImages.date.addingTimeInterval(-14 * 60)
        }
        AudioMixer.shared = AudioMixer(sample: scene.mixer?.state ?? MixerState(), rewind: scene.mixer?.rewind ?? [:],
                                       replay: scene.mixer?.replay.map { ($0.app, $0.seconds, $0.elapsed) })
        QuickToggles.shared = quickToggles(scene.quickToggles)
        Autopilot.shared = Autopilot(sample: configuration.autopilot)
        AgentSessions.shared = AgentSessions(sample: scene.agents.enumerated().map { agentSession($1, id: $0) }, configuration: configuration.agents)
        Later.shared = later(scene.later, configuration: configuration.later)
        AgentSessions.shared.expanded = Set(scene.agents.indices.filter { scene.agents[$0].expanded }.map(String.init))
        DockedApps.shared = DockedApps(sample: configuration.widgets, open: Set(scene.dock?.open ?? []), revealed: Set(scene.dock?.revealed ?? []),
                                       revealing: Set(scene.dock?.revealing ?? []))
        DockStation.shared = DockStation(sampleDragging: scene.dock?.dragging ?? false, hovered: scene.dock?.hovered,
                                         justDocked: scene.dock?.justDocked,
                                         iconDrag: scene.dock?.pulled.map {
                                             DockStation.IconDrag(entry: $0.entry, display: display.id, translation: CGSize(width: $0.x, height: $0.y),
                                                                  torn: $0.torn)
                                         })
        // The Sound details read their providers by name, and a provider no widget shows, such as the microphone behind
        // them, takes its sample by name.
        store.widgetScripts.providers = providers
        for name in scene.outputs.keys where providers[name] == nil && !configuration.widgets.contains(where: { $0.id == name }) {
            store.widgetScripts.providers[name] = try sample(scene, keys: [name])
        }
        store.workspaceStore.source = configuration.workspaceSource
        store.workspaceStore.desktopShortcuts = DesktopShortcuts(read: {
            Dictionary(uniqueKeysWithValues: scene.desktopShortcuts.map { number in
                (String(117 + number), ["enabled": true, "value": ["parameters": [65535, number, 262144]]] as [String: Any])
            })
        })
        if let workspaces = scene.workspaces {
            store.workspaceStore.workspaces = try workspaceSnapshot(workspaces: JSONEncoder().encode(workspaces),
                                                                    windows: JSONEncoder().encode(scene.windows ?? []),
                                                                    focusedWindow: scene.focusedWindow)
        }
        if let spaces = scene.yabaiSpaces {
            let bundleIDs = try Dictionary(uniqueKeysWithValues: scene.yabaiApps.map { key, bundleID in
                guard let pid = Int32(exactly: key) else { throw CommandFailure(message: "yabaiApps: \(key) isn't a process ID.") }
                return (pid, bundleID)
            })
            store.workspaceStore.workspaces = try yabaiSnapshot(spaces: JSONEncoder().encode(spaces),
                                                                windows: JSONEncoder().encode(scene.yabaiWindows ?? []),
                                                                displays: Data(#"[{"id":1,"index":1}]"#.utf8), screenIDs: [1],
                                                                bundleIDs: bundleIDs)
        }
        store.workspaceStore.dockBadges.labels = scene.dockBadges
        store.workspaceStore.refreshDesktopShortcuts()
        store.appWatcher.activeApp = SampleApp(bundleIdentifier: scene.activeApp ?? "com.apple.finder")
        if let items = scene.menuBarItems {
            store.appMenu.showSampleMenuBarItems(items.map { item in
                let image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)
                    ?? NSImage(systemSymbolName: "menubar.rectangle", accessibilityDescription: nil)!
                image.isTemplate = true
                return MenuBarItem(entry: AppMenuEntry(title: item.title, element: AXUIElementCreateSystemWide(), isEnabled: true,
                                                       isChecked: false, hasSubmenu: false, icon: image),
                                   bundleID: item.bundleID, appName: item.app ?? item.title, identifier: item.identifier)
            })
        }
        if let appMenus = scene.appMenus {
            store.barEditing.setupAppMenus = appMenus.titles
            store.appMenu.hidesAccessWarning = true
        }
        store.windowClearance.checkManagerGap = { configuration in
            let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
            return scene.windowsUnderBar.flatMap {
                var gap = managerGap($0, windows: [screen], displays: [WindowClearanceDisplay(frame: screen, visibleFrame: screen, configuration: configuration,
                                                                                              display: display, desktopTop: screen.maxY)],
                                     menuBarHides: true)
                let file = switch $0 {
                case .yabai: ".yabairc"
                case .omniwm: ".config/omniwm/settings.toml"
                default: ".config/aerospace/aerospace.toml"
                }
                gap?.configuration = FileManager.default.homeDirectoryForCurrentUser.appending(path: file)
                return gap
            }
        }
        // Crashes and Send feedback read these samples, never the crash reports of the Mac that draws.
        let crashes = directory.appending(path: "DiagnosticReports")
        try FileManager.default.createDirectory(at: crashes, withIntermediateDirectories: true)
        if scene.section == .crashes { try writeCrashSamples(to: crashes) }
        guard let crashDefaults = SceneDefaults(suiteName: "org.stablebar.scene") else {
            throw CommandFailure(message: "crashes: No defaults to draw with.")
        }
        let now = DocsImages.date
        // Unexpected quits reads these samples, never the quit history of the Mac that draws.
        let quitFolder = directory.appending(path: "Quits", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: quitFolder)
        let quits = QuitHistory(directory: quitFolder)
        if scene.section == .quits { writeQuitSamples(to: quits, now: now) }
        store.crashReports = CrashReports(directories: [crashes], defaults: crashDefaults, quitHistory: quits, now: { now })
        try DocsImages.offline(store, in: directory)
        try JSONEncoder().encode(ConfigurationValue.object(["packages": .array(scene.storeIndex)])).write(to: directory.appending(path: "index.json"))
        store.barPresentation.preparePresentations()
        if let path = scene.themeLink {
            let source = URL(filePath: path, relativeTo: folder).standardizedFileURL
            let link = ThemeLink(manifest: try Data(contentsOf: source.appending(path: "package.json")),
                                 configuration: try Data(contentsOf: source.appending(path: "config.json")))
            _ = store.receive([link.link])
            if let message = store.pendingLinks.themeError { throw CommandFailure(message: "themeLink: \(message)") }
        }
        if let path = scene.barLink {
            // The Store lists the packages it installed, so the card reads them without downloading anything.
            let listed = try packages.list().map { manifest in
                ConfigurationValue.object(["id": .string(manifest.id), "name": .string(manifest.name), "version": .string(manifest.version),
                                           "kind": manifest.kind.map { .string($0.rawValue) } ?? .null,
                                           "archive": .string("\(manifest.id).tar.gz"), "sha256": .string("")])
            }
            try JSONEncoder().encode(ConfigurationValue.object(["packages": .array(listed)])).write(to: directory.appending(path: "index.json"))
            let link = try BarLink(payload: Data(contentsOf: URL(filePath: path, relativeTo: folder).standardizedFileURL))
            _ = store.receive([try link.url()])
            if let message = store.pendingLinks.barError { throw CommandFailure(message: "barLink: \(message)") }
            store.pendingLinks.bar!.unticked = Set(scene.untickedWidgets)
        }
        return store
    }

    struct Report {
        var failures = 0
    }

    /// What `--render-scenes` draws: a single scene file in this process, and several each in a process of its own,
    /// as many at a time as the Mac has cores, up to six.
    static func render(_ inputs: [URL], to output: URL) async -> Report {
        guard sceneFiles(in: inputs).count > 1, let executable = Bundle.main.executableURL else {
            return await renderAll(inputs, to: output)
        }
        return await renderEach(inputs, to: output, processes: min(ProcessInfo.processInfo.activeProcessorCount, 6),
                                draw: drawInProcess(executable))
    }

    /// Draws every scene file in `inputs`, a folder standing for its `*.json` files at any depth, to
    /// `<name>-<appearance>.png` in `output`, and writes `scenes.json` there: each scene's images, or
    /// the error that stopped it. A scene's name is its file name; a second scene with the same name,
    /// ignoring case, is an error. Times are drawn in UTC.
    static func renderAll(_ inputs: [URL], to output: URL) async -> Report {
        DocsImages.useUTC()
        let work = FileManager.default.temporaryDirectory.appending(path: "stablebar-scenes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        guard makeFolder(output) else { return Report(failures: 1) }
        let (scenes, duplicates) = named(sceneFiles(in: inputs))
        var report = Report(failures: duplicates.count)
        var entries = duplicates
        for (name, file) in scenes {
            do {
                let scene = try SceneFile.read(file)
                let wallpaper = try scene.wallpaper.map { path in
                    guard let image = NSImage(contentsOf: URL(filePath: path, relativeTo: file.deletingLastPathComponent()).standardizedFileURL) else {
                        throw CommandFailure(message: "wallpaper: Couldn't read the image \(path).")
                    }
                    return image
                }
                var images: [ConfigurationValue] = []
                for appearance in scene.appearances {
                    let store = try store(for: scene, at: file, in: work.appending(path: "\(name)-\(appearance.rawValue)"),
                                          themes: bundledThemesDirectory, appearance: appearance)
                    defer { store.stop() }
                    let described = store.packageLibrary.described
                    described.choice.showSample()
                    if !scene.packages.isEmpty { await described.load() }
                    if let describing = scene.describing {
                        var draft = DescribedWidgetDraft()
                        if let written = describing.answer {
                            let files = try DescribedWidgetFiles(in: URL(filePath: written.package, relativeTo: file.deletingLastPathComponent()))
                            let texts = ["package": files.package, "config": files.config, "sample": files.sample, "script": files.script].merging(written.notes) { $1 }
                            var answer = "{"
                            for field in DescribedWidgetFiles.Field.allCases {
                                let text = texts[field.rawValue] ?? "", isLast = field == written.writing
                                let value = String(decoding: try JSONEncoder().encode(isLast ? String(text.prefix(text.count / 2)) : text), as: UTF8.self)
                                answer += "\"\(field.rawValue)\":\(isLast ? String(value.dropLast()) : value + ",")"
                                if isLast { break }
                            }
                            draft = DescribedWidgetDraft(answer)
                        }
                        draft.thoughts = describing.thoughts ?? 0
                        let changing = scene.package.flatMap { described.widgets[$0]?.last?.manifest }
                        await described.showSample(draft, of: .init(text: describing.text, changing: changing.map { .init(id: $0.id, version: $0.version) }, model: "sonnet"),
                                                   idea: describing.idea, reply: describing.reply, started: DocsImages.date.addingTimeInterval(-14))
                    }
                    let image = "\(name)-\(appearance.rawValue).png"
                    try await draw(scene, store: store, appearance: appearance, wallpaper: wallpaper, to: output.appending(path: image))
                    images.append(.string(image))
                }
                entries[name] = .object(["images": .array(images)])
            } catch {
                report.failures += 1
                entries[name] = .object(["error": .string(errorMessage(error))])
            }
        }
        if !writeReport(entries, to: output) { report.failures += 1 }
        return report
    }

    /// Draws the scene files in `inputs` as `renderAll` does, each in a process of its own, `processes` at a time. What
    /// a process has drawn can change what it draws later, such as which version of the app's icon an image gets, so
    /// each scene's images depend on that scene alone. `draw` draws one scene file to a folder as `--render-scenes`
    /// does, and returns its exit status.
    static func renderEach(_ inputs: [URL], to output: URL, processes: Int,
                           draw: @escaping @Sendable (_ scene: URL, _ folder: URL) async -> Int32) async -> Report {
        let work = FileManager.default.temporaryDirectory.appending(path: "stablebar-scenes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        guard makeFolder(output) else { return Report(failures: 1) }
        let (scenes, duplicates) = named(sceneFiles(in: inputs))
        var report = Report(failures: duplicates.count)
        var entries = duplicates
        await withTaskGroup(of: (name: String, folder: URL, status: Int32).self) { group in
            var next = 0, running = 0
            while true {
                while running < max(processes, 1), next < scenes.count {
                    let (name, file) = scenes[next]
                    let folder = work.appending(path: "\(next)")
                    next += 1
                    running += 1
                    group.addTask { (name, folder, await draw(file, folder)) }
                }
                guard let drawn = await group.next() else { break }
                running -= 1
                let entry = collect(drawn.name, from: drawn.folder, status: drawn.status, to: output)
                if case let .object(fields) = entry, fields["error"] != nil { report.failures += 1 }
                entries[drawn.name] = entry
            }
        }
        if !writeReport(entries, to: output) { report.failures += 1 }
        return report
    }

    /// Runs `--render-scenes` for one scene file in another process of `executable`, and returns its exit status.
    nonisolated private static func drawInProcess(_ executable: URL) -> @Sendable (URL, URL) async -> Int32 {
        { scene, folder in
            await withCheckedContinuation { continuation in
                let process = Process()
                process.executableURL = executable
                process.arguments = ["--render-scenes", folder.path, scene.path]
                process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    FileHandle.standardError.write(Data("\(scene.lastPathComponent): \(errorMessage(error))\n".utf8))
                    continuation.resume(returning: -1)
                }
            }
        }
    }

    /// The entry the process that drew `name` wrote to `folder`, with its images moved to `output`, or why it has none.
    private static func collect(_ name: String, from folder: URL, status: Int32, to output: URL) -> ConfigurationValue {
        guard let data = try? Data(contentsOf: folder.appending(path: "scenes.json")),
              case let .object(scenes)? = try? JSONDecoder().decode([String: ConfigurationValue].self, from: data)["scenes"],
              let entry = scenes[name] else {
            return .object(["error": .string("Drawing \(name) stopped with status \(status) before it reported.")])
        }
        guard case let .object(fields) = entry, case let .array(images)? = fields["images"] else { return entry }
        for case let .string(image) in images {
            let target = output.appending(path: image)
            do {
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(at: folder.appending(path: image), to: target)
            } catch {
                return .object(["error": .string("\(image): \(errorMessage(error))")])
            }
        }
        return entry
    }

    /// `files` with their names, and an error entry for each file named like an earlier one, ignoring case: their images
    /// would be one file on a disk that ignores case, as macOS's does by default.
    private static func named(_ files: [URL]) -> (scenes: [(name: String, file: URL)], duplicates: [String: ConfigurationValue]) {
        var scenes: [(name: String, file: URL)] = []
        var duplicates: [String: ConfigurationValue] = [:]
        var names: [String: String] = [:]
        for file in files {
            let name = file.deletingPathExtension().lastPathComponent
            // Folded as APFS compares names, which lowercasing doesn't do for all of them: `Straße` and `STRASSE` are one.
            let key = name.folding(options: .caseInsensitive, locale: nil)
            if let other = names[key] {
                let message = other == name ? "Another scene is also named \(name)." : "Another scene is named \(other), which differs only in case."
                duplicates[file.path] = .object(["error": .string(message)])
            } else {
                names[key] = name
                scenes.append((name, file))
            }
        }
        return (scenes, duplicates)
    }

    private static func makeFolder(_ folder: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return true
        } catch {
            FileHandle.standardError.write(Data("\(errorMessage(error))\n".utf8))
            return false
        }
    }

    /// Writes `entries` to `scenes.json` in `output`, and returns whether it could.
    private static func writeReport(_ entries: [String: ConfigurationValue], to output: URL) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(["scenes": ConfigurationValue.object(entries)]).write(to: output.appending(path: "scenes.json"))
            return true
        } catch {
            FileHandle.standardError.write(Data("scenes.json: \(errorMessage(error))\n".utf8))
            return false
        }
    }

    /// The scene files `inputs` name, sorted: files as given, and the `*.json` files at any depth in folders.
    private static func sceneFiles(in inputs: [URL]) -> [URL] {
        inputs.flatMap { input -> [URL] in
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: input.path, isDirectory: &isFolder), isFolder.boolValue else { return [input] }
            let files = FileManager.default.enumerator(at: input, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "json" } ?? []
            return files.sorted { $0.path < $1.path }
        }
    }

    static let display = BarDisplay(id: 1, isBuiltIn: false, isMain: true, notch: nil)

    /// Draws what `scene` asks for, from `store`, in one appearance, to the PNG file `url`.
    static func draw(_ scene: SceneFile, store: BarStore, appearance: SceneFile.Appearance, wallpaper: NSImage? = nil, to url: URL) async throws {
        guard let configuration = store.configuration else { throw CommandFailure(message: "The scene has no configuration.") }
        let dark = appearance == .dark
        let width = CGFloat(scene.width ?? 1100)
        let macOSVersion = scene.macOSVersion
        switch scene.draw {
        case .bar:
            if let moving = scene.moving {
                let shown = store.barEditing.widgets(on: display, sampleAppMenus: !store.barEditing.setupAppMenus.isEmpty)
                guard shown.contains(where: { $0.id == moving.widget }),
                      store.barEditing.pickUp(moving.widget, on: display.id) != nil else {
                    throw CommandFailure(message: "moving: The bar shows no widget \(moving.widget).")
                }
                store.barEditing.insertion = BarEditInsertion(displayID: display.id, position: moving.to, before: nil, index: 0, x: 0)
            }
            let approach = scene.dropZone?.approach
            let height = CGFloat(scene.height ?? configuration.barGeometry(for: display).panelHeight + (approach == nil ? 0 : DropZoneBulgePanel.height))
            let view = if let id = scene.widget {
                AnyView(try barWithPopup(of: id, store: store, preview: scene.workspacePreview, width: width))
            } else if let approach {
                AnyView(barWithBulge(store: store, approach: approach, width: width))
            } else {
                AnyView(bar(store))
            }
            let content = view.background { backdrop(wallpaper, dark: dark) }
                .environment(\.sampleHoveredAppMenu, scene.appMenus?.hovered)
            try await OffscreenSnapshot.write(drawn(content, with: scene.accessibilityDisplay),
                                              size: NSSize(width: width, height: height), dark: dark, to: url)
        case .editBar:
            store.barEditing.begin()
            let height = CGFloat(scene.height ?? configuration.barGeometry(for: display).panelHeight)
            try await OffscreenSnapshot.write(drawn(bar(store).background { OffscreenSnapshot.backdrop(dark: dark) }, with: []),
                                              size: NSSize(width: width, height: height), dark: dark, to: url)
        case .popup:
            let look = configuration.look(on: .monitor)
            let id = scene.widget ?? ""
            guard let widget = look.widgets.first(where: { $0.id == id }) else {
                throw CommandFailure(message: "widget: The configuration has no widget \(id).")
            }
            var samplePopup: PopupConfiguration?
            if scene.menu == nil, scene.menuBarItems != nil,
               case let .menuBarItems(_, _, _, _, hidden, columns) = widget.content {
                let leftOut = (widget.drawsMenuBarItems ? widget.shownMenuBarItems.references : []) + hidden.references
                let filtered = store.appMenu.menuBarItems.filter { item in !leftOut.contains { $0.matches(item) } }
                samplePopup = AppMenu.menuBarItemsPopup(filtered, columns: columns)
            }
            guard let popup = scene.menu.map({ AppMenu.popup($0.map(menuEntry)) }) ?? widgetPopup(widget, store: store) ?? samplePopup else {
                throw CommandFailure(message: "widget: \(id) has no popup.")
            }
            let navigation = PopupNavigation()
            if let view = scene.view {
                guard popup.views[view] != nil else { throw CommandFailure(message: "view: \(id)'s popup has no view \(view).") }
                navigation.view = view
            }
            try await drawPopup(popup, of: widget, store: store, navigation: navigation, height: CGFloat(scene.height ?? 600), dark: dark,
                                accessibilityDisplay: scene.accessibilityDisplay, wallpaper: wallpaper, to: url)
        case .update:
            store.update = AppUpdate.sample(star: (scene.starRequest ?? .repository).state)
            let popup = AppUpdate.popup
            try await drawPopup(popup, of: AppUpdate.tile(.available), store: store, height: CGFloat(scene.height ?? (popup.height ?? 420) + 48),
                                dark: dark, accessibilityDisplay: [], wallpaper: nil, to: url)
        case .settings:
            let editor = ConfigurationEditor(store: store)
            editor.xray = scene.xray
            if let id = scene.widget {
                guard configuration.widgets.contains(where: { $0.id == id }) else {
                    throw CommandFailure(message: "widget: The configuration has no widget \(id).")
                }
                editor.showWidget(id)
                switch scene.tab ?? .content {
                case .content, .members: editor.widgetTab = .content
                case .style: editor.widgetTab = .style
                case .behavior: editor.widgetTab = .behavior
                case .look, .placement: break
                }
            } else if let group = scene.group {
                guard configuration.widgets.contains(where: { $0.group == group }) else {
                    throw CommandFailure(message: "group: No widget in the configuration is in group \(group).")
                }
                editor.showGroup(group)
                switch scene.tab ?? .members {
                case .style: editor.groupTab = .style
                case .behavior: editor.groupTab = .behavior
                default: editor.groupTab = .members
                }
            } else if let tab = scene.tab, tab.isBarTab {
                editor.section = tab == .placement ? .position : .appearance
                editor.appearanceTab = .bar
            } else {
                switch scene.section ?? .general {
                case .general: editor.section = .general
                case .screens: editor.section = .screens
                case .motion: editor.section = .motion
                case .workspaces: editor.section = .workspaces
                case .assistants: editor.section = .assistants
                case .permissions: editor.section = .permissions
                case .configuration: editor.section = .configuration
                case .autopilot:
                    editor.section = .labs
                    editor.labsFeature = .autopilot
                case .commandPalette:
                    editor.section = .labs
                    editor.labsFeature = .commandPalette
                case .describeWidget:
                    editor.section = .labs
                    editor.labsFeature = .describeWidget
                    editor.describedPage = scene.package.map(DescribedPage.widget) ?? (scene.describing == nil ? nil : .new)
                case .bar: editor.section = .widgets
                case .theme: editor.section = .appearance
                case .profiles: editor.section = .profiles
                case .packages:
                    editor.section = .packages
                    editor.selectedPackageID = scene.package
                    if let shown = scene.store {
                        store.packageLibrary.filter = shown.tab
                        store.packageLibrary.group = shown.group.map(StoreGroup.category) ?? .everything
                        store.packageLibrary.search = shown.search
                    }
                case .labs: editor.section = .labs
                case .help:
                    editor.section = .help
                    editor.expandedQuestion = HelpQuestion.all[0].id
                case .feedback:
                    editor.showFeedback()
                    editor.feedback = feedbackDraft
                case .crashes:
                    editor.showCrashes()
                case .quits:
                    editor.showCrashes()
                    editor.diagnosticSelection = .quits
                case .support: editor.section = .support
                }
            }
            let waitsForThemes = editor.section == .appearance
            let waitsForCrashes = scene.widget == nil && scene.section == .crashes
            let waitsForQuits = scene.widget == nil && scene.section == .quits
            let library = store.packageLibrary
            // A package widget's Content tab loads the package's settings, which a busy Mac can take seconds to do.
            let widgetPackage = scene.widget.flatMap { id in
                (scene.tab ?? .content) == .content && !store.builtInWidgetIDs.contains(id) ? store.widgetPackageIDs[id] : nil
            }
            let move = settingsApplicationMove(for: scene)
            let iCloud = FileManager.default.temporaryDirectory.appending(path: "stablebar-icloud-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: iCloud) }
            let iCloudSample = try scene.iCloudFiles.map { try sampleICloudSync(holding: $0, in: iCloud, store: store) }
            store.barEditing.setupIsOpen = scene.applicationMove == .setupOpen
            let pictures = StorePictures()
            let settings = SettingsView(store: store, editor: editor, applicationMove: move, storePictures: pictures)
                .environment(\.macOSVersion, macOSVersion).background(Color(nsColor: .windowBackgroundColor))
                .environment(\.feedbackSample, feedbackSample)
                .environment(\.starRequestSample, (scene.starRequest ?? .repository).state)
                .environment(\.calendarsSample, calendarsSample)
                .environment(\.sceneWallpaper, wallpaper)
                .environment(\.storeItemInFront, scene.store?.open)
                .environment(\.pointedPart, scene.pointedPart)
                .environment(\.storeLayout, scene.store?.layout ?? .grid)
                .environment(\.workspaceManagersSample, Set(scene.workspaceManagers ?? WorkspaceSource.windowManagers))
                .environment(\.iCloudSyncSample, iCloudSample)
                // A popover is a window of its own, so the panel lies over the page, under its button.
                .overlay(alignment: .topLeading) {
                    if let writer = scene.writerPanel {
                        WidgetWriterPanel(choice: library.described.choice, shown: writer)
                            .background(SettingsPalette.background, in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).pixelBorder(SettingsPalette.groupBorder))
                            .shadow(radius: 12, y: 4)
                            .offset(x: 289, y: 200)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if scene.sharesWidget, let version = scene.package.flatMap({ library.described.widgets[$0]?.last }) {
                        DescribedWidgetShare(version: version, library: library, offer: .ready(account: "octocat"))
                            .background(SettingsPalette.background, in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).pixelBorder(SettingsPalette.groupBorder))
                            .shadow(radius: 12, y: 4)
                            .offset(x: -16, y: 48)
                    }
                }
            try await OffscreenSnapshot.write(drawn(settings, with: []),
                                              size: NSSize(width: CGFloat(scene.width ?? 1080), height: CGFloat(scene.height ?? 760)),
                                              dark: dark, ready: {
                (!waitsForThemes || (!editor.gallery.choices.isEmpty && editor.gallery.choices.allSatisfy { editor.gallery.previews[$0.key] != nil }))
                    && (store.pendingLinks.theme.map { editor.gallery.previews[$0.choice.linkedPreviewKey] != nil } ?? true)
                    && (store.pendingLinks.bar.map { $0.entries != nil } ?? true)
                    // Crashes marks what it shows as seen once it has read the reports.
                    && (!waitsForCrashes || (!store.crashReports.reports.isEmpty && store.crashReports.unseen.isEmpty))
                    && (!waitsForQuits || !store.crashReports.quits.isEmpty)
                    && (editor.labsFeature != .describeWidget || library.described.widgets.count == Set(library.installed.map(\.id)).count
                        && (scene.package != nil || library.previews.count == library.described.widgets.count))
                    // The Store selects an included widget once it has loaded.
                    && (scene.package.map { id in
                        WidgetAddCatalog.builtIns.contains { $0.id == id } ? !library.loadedSources.isEmpty : library.draft?.inspection.manifest.id == id
                    } ?? true)
                    && (scene.store == nil && !(waitsForThemes && editor.appearanceTab == .themes) || pictures.isComplete)
                    && (widgetPackage.map { id in
                        library.error != nil || library.draft.map { $0.inspection.manifest.id == id && library.isActive($0) } == true
                    } ?? true)
            }, to: url)
        case .uninstall:
            try await OffscreenSnapshot.write(uninstallSheet(scene, store: store),
                                              size: NSSize(width: 520, height: CGFloat(scene.height ?? 460)), dark: dark, to: url)
        case .barLinkReview:
            let candidate = store.pendingLinks.bar!
            await candidate.loadStore()
            await candidate.use()
            guard !candidate.reviews.isEmpty else { throw CommandFailure(message: "barLink: No package the link needs asks for a review.") }
            try await OffscreenSnapshot.write(BarLinkReview(candidate: candidate, store: store).background(Color(nsColor: .windowBackgroundColor)),
                                              size: NSSize(width: 540, height: CGFloat(scene.height ?? 540)), dark: dark, to: url)
        case .accessibilityGuide where macOSVersion.addsAppsFromMenu:
            let cardWidth = min(max(CGFloat(scene.width ?? 360) - 48, AccessibilityGuideState.narrowestCard), AccessibilityGuideState.cardWidth)
            try await OffscreenSnapshot.write(AccessibilityStepsView(mode: scene.guideStep.mode, width: cardWidth) {}
                .padding(8).background(Color(nsColor: .windowBackgroundColor)),
                                              size: NSSize(width: CGFloat(scene.width ?? 360), height: CGFloat(scene.height ?? 420)), dark: dark, to: url)
        case .accessibilityGuide:
            try await OffscreenSnapshot.write(AccessibilityGuideView {}
                .padding(24).background(Color(nsColor: .windowBackgroundColor)),
                                              size: NSSize(width: CGFloat(scene.width ?? 408), height: CGFloat(scene.height ?? 181)), dark: dark, to: url)
        case .share, .shareLink, .sharePost, .shareDock:
            let share = BarShare(store: store, display: display, screen: CGSize(width: 1512, height: 982), menuBar: setupMenuBarHeight,
                                 wallpaper: wallpaper)
            share.format.screen = scene.shareScreen
            share.format.preset = scene.sharePreset
            if scene.draw == .shareDock {
                // The panel draws the image before it steps aside for the dock.
                await share.draw(fixedDate: DocsImages.date, colorScheme: dark ? .dark : .light)
                try await OffscreenSnapshot.write(BarShareDock(share: share).frame(maxWidth: .infinity, maxHeight: .infinity)
                                                    .background { backdrop(wallpaper, dark: dark) },
                                                  size: NSSize(width: CGFloat(scene.width ?? 560), height: CGFloat(scene.height ?? 140)), dark: dark,
                                                  ready: { share.image != nil }, to: url)
            } else {
                try await OffscreenSnapshot.write(BarShareView(share: share, showsLink: scene.draw == .shareLink, showsDetails: scene.draw == .shareLink,
                                                               showsPost: scene.draw == .sharePost),
                                                  size: NSSize(width: CGFloat(scene.width ?? 680), height: CGFloat(scene.height ?? 460)),
                                                  dark: dark, ready: { share.image != nil }, to: url)
            }
        case .palette:
            let palette = CommandPalette()
            let sample = scene.palette ?? SceneFile.Palette()
            let clockCount = sample.clocks ? CommandPalette.clockPlaces(at: DocsImages.date).count : 0
            let ids = sample.commands.enumerated().map { $1.kind == .stableBar && $1.fallback ? CommandPaletteStateMachine.laterID : "scene:\($0)" }
            palette.showSample(sample.commands.enumerated().map { index, command in
                var sampled = PaletteCommand(id: ids[index], title: command.title, kind: command.kind, path: command.path,
                                             subtitle: command.subtitle, shortcut: command.shortcut, symbol: command.symbol,
                                             isEnabled: command.enabled, isOn: command.on)
                sampled.isFallback = command.fallback
                sampled.argument = command.argument
                sampled.actions = command.actions.enumerated().map { PaletteCommand.Action(id: "scene:\(index):\($0)", title: $1.title,
                                                                                            symbol: $1.symbol, shortcut: $1.shortcut) }
                return sampled
            }, query: sample.query, look: PaletteLook(store.configuration, on: ScreenKind(Self.display),
                                                       mode: store.barPresentation.modePresentation(on: ScreenKind(Self.display))),
                               clocks: clockCount,
                               input: sample.commands.enumerated().lazy.compactMap { index, command in command.input.map { (ids[index], $0) } }.first,
                               reply: sample.reply, showsActions: sample.showsActions,
                               favorites: sample.commands.indices.filter { sample.commands[$0].favorite }.map { ids[$0] },
                               recents: sample.commands.indices.filter { sample.commands[$0].suggested }.map { ids[$0] },
                               later: Later.shared.context, kept: Later.shared.contents)
            // The palette wears the theme's own light or dark, as its panel does on screen; the wallpaper stays the scene's.
            let paletteScheme = palette.look.appearance?.colorScheme ?? (dark ? .dark : .light)
            try await OffscreenSnapshot.write(CommandPaletteView(palette: palette, focusOnAppear: false, insetsForMotion: false,
                                                                 fixedClockDate: DocsImages.date)
                                                .environment(\.colorScheme, paletteScheme)
                                                .padding(24).background { backdrop(wallpaper, dark: dark) },
                                              size: NSSize(width: CGFloat(scene.width ?? CommandPalettePanel.size.width + 48),
                                                           height: CGFloat(scene.height ?? palette.cardHeight + 48)),
                                              dark: dark, to: url)
        case .notes:
            let palette = CommandPalette()
            palette.showSample([], query: "", look: PaletteLook(store.configuration, on: ScreenKind(Self.display),
                                                                mode: store.barPresentation.modePresentation(on: ScreenKind(Self.display))))
            let notes = FloatingNotes()
            notes.showSample(scene.notes)
            try await OffscreenSnapshot.write(FloatingNotesView(notes: notes, palette: palette, focusOnAppear: false)
                                                .environment(\.colorScheme, palette.look.appearance?.colorScheme ?? (dark ? .dark : .light))
                                                .frame(width: FloatingNotes.size.width, height: FloatingNotes.size.height)
                                                .padding(24).background { backdrop(wallpaper, dark: dark) },
                                              size: NSSize(width: CGFloat(scene.width ?? FloatingNotes.size.width + 48),
                                                           height: CGFloat(scene.height ?? FloatingNotes.size.height + 48)),
                                              dark: dark, to: url)
        case .storeStage:
            let content: StoreStage.Content
            var state = 0
            if let id = scene.package {
                await store.packageLibrary.loadInstalled()
                guard let manifest = store.packageLibrary.installed.first(where: { $0.id == id }) else {
                    throw CommandFailure(message: "package: No package \(id) is installed.")
                }
                let preview = try await store.packageLibrary.preview(manifest)
                content = preview.theme.map { .theme($0) } ?? .widgets(preview, symbol: "shippingbox")
                if let name = scene.sampleState {
                    guard let index = preview.sample?.states.firstIndex(where: { $0.name == name }) else {
                        throw CommandFailure(message: "sampleState: The package's sample has no state \(name).")
                    }
                    state = index
                }
            } else {
                let id = scene.widget ?? ""
                guard let widget = configuration.widgets.first(where: { $0.id == id }) else {
                    throw CommandFailure(message: "widget: The configuration has no widget \(id).")
                }
                content = .widgets(PackagePreviewData(widgets: [widget], popups: configuration.popups, providers: configuration.providers),
                                   symbol: widget.content.symbol)
            }
            let stage = StoreStage(content: content, look: configuration, state: state).environment(\.sceneWallpaper, wallpaper)
            try await OffscreenSnapshot.write(drawn(stage, with: []),
                                              size: NSSize(width: CGFloat(scene.width ?? 600), height: CGFloat(scene.height ?? StoreStage.height)),
                                              dark: dark, to: url)
        case .dropZone, .shelf, .shelfTab:
            try await drawDropZone(scene, configuration: configuration.dropZone, wallpaper: wallpaper, dark: dark, to: url)
        case .setup:
            try await drawSetup(scene.setup ?? SceneFile.Setup(), move: scene.applicationMove, store: store, macOSVersion: macOSVersion,
                                wallpaper: wallpaper,
                                size: NSSize(width: CGFloat(scene.width ?? 1512), height: CGFloat(scene.height ?? 982)),
                                dark: dark, to: url)
        }
    }

    /// Existing scenes keep reading the app location as before; only move scenes override their controls.
    static func settingsApplicationMove(for scene: SceneFile) -> ApplicationMoveController? {
        scene.applicationMove.map { ApplicationMoveController.sample($0) }
    }

    /// The sample display's macOS menu bar height in setup scenes.
    private static let setupMenuBarHeight = 30.0

    /// Draws setup's tour at `setup`'s step, over a stand-in for the Mac that reads and changes nothing on it, with the
    /// bar above it once it has taken over from its copy. The scene's choices are made once the tour shows, as a person
    /// makes them, so the tour sees the menu bar hide or show: from Allow on, Automation's Allow has been clicked unless
    /// the scene says otherwise.
    private static func drawSetup(_ setup: SceneFile.Setup, move: SceneFile.ApplicationMove?, store: BarStore,
                                  macOSVersion: MacOSVersion, wallpaper: NSImage?, size: NSSize, dark: Bool, to url: URL) async throws {
        guard let defaults = SceneDefaults(suiteName: "org.stablebar.scene") else {
            throw CommandFailure(message: "setup: No defaults to draw with.")
        }
        var hides = setup.menuBarHides
        var system = SetupSystem()
        system.macOSVersion = macOSVersion
        system.automationAccess = { _ in setup.automation ? .allowed : .denied }
        system.setMenuBarHidden = { hides = $0 }
        system.menuBarHides = { hides }
        system.isTrusted = { setup.accessibility }
        system.calendarAccess = { setup.calendars ? .fullAccess : .notDetermined }
        system.defaults = defaults
        system.workspaceSource = { $0 ?? .spaces }
        system.windowManagerRuns = { false }
        system.hasBattery = { setup.battery }
        system.isInApplications = { setup.inApplications }
        system.previewsOnTheBar = false
        system.suggestedPackages = { _ in setup.suggested }
        system.storePackages = { _ in setup.storeWidgets }
        let session = SetupSession(store: store, system: system,
                                   applicationMove: .sample(move, inApplications: setup.inApplications))
        session.step = setup.step
        store.appMenu.hidesAccessWarning = true
        store.barEditing.setupIsOpen = true
        let choices = SetupChoices()
        let backdrop = SetupBackdrop()
        let view = ZStack(alignment: .top) {
            SetupDesktop(backdrop: backdrop)
            SetupTourView(session: session, display: display, menuBarHeight: { hides ? 0 : setupMenuBarHeight }, dock: 0,
                          backdrop: backdrop, wallpaper: nil, close: {}, cover: {}, reveal: {}, lower: {}, editBar: {})
            SetupChrome(session: session, store: store)
        }
        .environment(\.sceneWallpaper, wallpaper)
        .task {
            if [.allow, .done].contains(setup.step) && setup.automationAsked { await session.place(.top) }
            await session.loadStoreWidgets()
            // A new configuration starts with Everyday chosen already.
            if let preset = setup.preset, session.preset != preset { session.toggle(preset) }
            await session.loadSuggestions()
            choices.made = true
        }
        try await OffscreenSnapshot.write(drawn(view, with: []), size: size, dark: dark, ready: {
            choices.made && backdrop.images != nil && !session.themePreviews.isEmpty
        }, to: url)
    }

    /// Whether a setup scene's choices are made, which its drawing waits for.
    @MainActor private final class SetupChoices {
        var made = false
    }

    /// The stand-in Mac's desktop, which shows once the tour's backdrop fades at Done: its wallpaper, as the tour draws it.
    private struct SetupDesktop: View {
        let backdrop: SetupBackdrop

        var body: some View {
            if let images = backdrop.images {
                Image(decorative: images.sharp, scale: 1).resizable()
            }
        }
    }

    /// The bar above setup's tour where its configuration puts it, once it has taken the menu bar's place or setup has
    /// reached its end, and the macOS menu bar over the top of the screen at the end while it shows. Until then, the
    /// tour covers both and draws its own copy of the bar. The tour places the bar from the same configuration and the
    /// same menu bar, so the two agree.
    private struct SetupChrome: View {
        let session: SetupSession
        let store: BarStore

        var body: some View {
            let menuBar = session.menuBarHides ? 0 : setupMenuBarHeight
            let settings = store.configuration?.onScreen(ScreenKind(display)).bar
            ZStack(alignment: .top) {
                if session.step != .done && session.placementPhase != .placed(.top) {
                    Color.clear
                } else if let settings, settings.position == .bottom {
                    bar(store).padding(.bottom, settings.offset)
                } else {
                    bar(store).padding(.top, settings?.top(menuBar: menuBar) ?? 0)
                }
                if !session.menuBarHides && session.step == .done {
                    Rectangle().fill(.black.opacity(0.5)).frame(height: setupMenuBarHeight)
                }
            }
        }
    }

    /// The bar swelling toward a drag from another app `approach` points away, under the bar's middle.
    private static func barWithBulge(store: BarStore, approach: Double, width: CGFloat) -> some View {
        let configuration = store.configuration!
        let geometry = configuration.barGeometry(for: display)
        let upward = configuration.look(on: .monitor).bar.position == .bottom
        let bulge = DropZoneBulge()
        bulge.approach(proximity: 1 - approach / DropZoneStateMachine.approachReach, x: width / 2)
        return ZStack(alignment: upward ? .bottom : .top) {
            if let look = DropZoneLook.resolve(store: store, kind: .monitor, menuBar: nil) {
                DropZoneBulgeView(bulge: bulge, look: look, upward: upward, originX: 0, bar: geometry.visibleRect(width: width))
                    .frame(width: width, height: DropZoneBulgePanel.height)
                    .padding(upward ? .bottom : .top, geometry.visibleBottom)
            }
            BarView(store: store, display: display)
                .environment(\.screenKind, .monitor)
                .frame(height: geometry.panelHeight)
        }
        .frame(maxHeight: .infinity, alignment: upward ? .bottom : .top)
    }

    /// The bar on the edge it sits on, with the popup of the widget `id` open under it, or above it at the bottom. A
    /// widget without a popup shows its hover controls in their tooltip instead, and a Workspaces widget given `preview`
    /// that workspace's window preview, wrapped as on a screen `width` wide.
    private static func barWithPopup(of id: String, store: BarStore, preview: SceneFile.WorkspacePreviewSample?,
                                     width: CGFloat) throws -> some View {
        let configuration = store.configuration!
        let look = configuration.look(on: .monitor)
        guard let widget = look.widgets.first(where: { $0.id == id }) else {
            throw CommandFailure(message: "widget: The configuration has no widget \(id).")
        }
        let defaults = look.popupDefaults.popupStyle(over: look.defaults)
        let open: AnyView
        let gap: Double
        var center: (CGRect) -> CGFloat = { $0.midX }
        if let preview {
            guard let workspace = store.workspaceStore.workspaces.first(where: { $0.name == preview.workspace }) else {
                throw CommandFailure(message: "workspacePreview: The scene has no workspace \(preview.workspace).")
            }
            let windows = workspace.windows.filter { preview.captured[$0.id] != nil }
            let sample = WorkspacePreview(workspace: workspace,
                                          thumbnails: Dictionary(uniqueKeysWithValues: windows.map { ($0.id, standInCapture(of: $0, size: preview.captured[$0.id]!)) }),
                                          sizes: preview.captured)
            sample.hovered = preview.hovered
            let style = tooltipStyle(defaults: defaults, widget: widget.tooltipStyle,
                                     states: StyleStates(mode: store.barPresentation.modePresentation(on: .monitor)))
            let accent = WidgetAppearance(store.barPresentation.presentations[id]!.style(on: .monitor).style(hovered: false),
                                          defaults: WidgetStyle()).accent
            open = AnyView(WorkspacePreviewCard(preview: sample, style: style, glass: look.bar.glass, accent: accent,
                                                store: store.workspaceStore, maxWidth: WorkspacePreviewLayout.maxWidth(onScreen: width))
                .fixedSize())
            gap = look.bar.popupGap(inPopup: false)
        } else if let popup = widgetPopup(widget, store: store) {
            open = AnyView(OpenedPopup(popup: popup, widget: widget, store: store))
            gap = popup.gap(below: look.bar)
            let popupWidth = CGFloat(popup.style.width ?? 360)
            center = { popup.x(width: popupWidth, under: $0, on: CGRect(x: 0, y: 0, width: width, height: 0)) + popupWidth / 2 }
        } else if widget.hoverLayout != nil
                    || widget.layout == nil && configuration.providerType(of: widget) == DataSourceType.audio.name
                    && store.widgetScripts.scripts[id]?.output.values?["volume"] != nil {
            let style = tooltipStyle(defaults: defaults, widget: widget.tooltipStyle,
                                     states: StyleStates(mode: store.barPresentation.modePresentation(on: .monitor)))
            let appearance = WidgetAppearance(style, defaults: WidgetStyle())
            let shadowInset = CGFloat(appearance.shadowRadius * 2 + 2)
            let states = store.barPresentation.presentations[id]?.style(on: .monitor).blockStates(open: false) ?? StyleStates()
            open = AnyView(TooltipWidth(maxWidth: TooltipWidth.widgetMaxWidth - shadowInset * 2) {
                    HoverControls(widget: widget, store: store, style: LayoutStyle(inherited: style, states: states, tracksHover: true),
                                  runAction: { _, _ in })
                        .font(appearance.font)
                        .foregroundStyle(appearance.foreground)
                        .padding(.horizontal, appearance.paddingHorizontal)
                        .padding(.vertical, appearance.paddingVertical)
                }
                .modifier(PopupBackground(style: style, glass: look.bar.glass, backgrounds: PopupBackgrounds()))
                .fixedSize())
            gap = look.bar.popupGap(inPopup: false)
        } else {
            throw CommandFailure(message: "widget: \(id) has no popup or hover controls.")
        }
        let geometry = configuration.barGeometry(for: display)
        let upward = look.bar.position == .bottom
        let edge = upward ? geometry.panelHeight - geometry.drawingBottom - gap : geometry.drawingBottom + gap
        return BarView(store: store, display: display)
            .environment(\.screenKind, .monitor)
            .frame(height: geometry.panelHeight)
            .overlayPreferenceValue(BarAnchorPreference.self) { anchors in
                GeometryReader { proxy in
                    if let anchor = anchors.widgets[id] {
                        open
                            .environment(\.screenKind, .monitor)
                            .shadow(color: .black.opacity(0.28), radius: 18, y: 8)
                            .frame(width: 0, height: 0, alignment: upward ? .bottom : .top)
                            .offset(x: center(proxy[anchor.bounds]), y: edge)
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: upward ? .bottom : .top)
    }

    /// What a scene shows in place of a window's capture, which it doesn't take: a window of `size`, scaled to its tile,
    /// holding its app's icon.
    private static func standInCapture(of window: WorkspaceWindow, size: CGSize) -> NSImage {
        let size = CGSize(width: WorkspacePreviewLayout.width(of: size), height: WorkspacePreviewLayout.tileHeight)
        let icon = WorkspaceAppIcons().image(for: window.app.bundleID, size: NSSize(width: 36, height: 36), scale: 2)
        let renderer = ImageRenderer(content: VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0).frame(width: 6, height: 6) }
            }
            .frame(maxWidth: .infinity, minHeight: 16, alignment: .leading)
            .padding(.horizontal, 7)
            .background(Color(white: 0.86))
            Color(white: 0.97).overlay { icon.map { Image(nsImage: $0) } }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 8)))
        renderer.scale = 2
        return renderer.nsImage!
    }

    /// `widget`'s popup over the backdrop, with its shadow, as the bar opens it.
    private static func drawPopup(_ popup: PopupConfiguration, of widget: WidgetConfiguration, store: BarStore,
                                  navigation: PopupNavigation = PopupNavigation(), height: CGFloat, dark: Bool,
                                  accessibilityDisplay: [SceneFile.AccessibilityDisplay], wallpaper: NSImage?, to url: URL) async throws {
        let opened = try openedPopup(popup, of: widget, store: store, navigation: navigation)
        try await OffscreenSnapshot.write(drawn(opened.view.background { backdrop(wallpaper, dark: dark) }, with: accessibilityDisplay),
                                          size: NSSize(width: opened.width, height: height), dark: dark, to: url)
    }

    /// The popup of the widget `id`, as `openedPopup(_:of:store:navigation:)` gives it.
    static func openedPopup(of id: String, store: BarStore) throws -> (view: some View, width: CGFloat) {
        guard let widget = store.configuration?.look(on: .monitor).widgets.first(where: { $0.id == id }),
              let popup = widgetPopup(widget, store: store) else {
            throw CommandFailure(message: "widget: \(id) has no popup.")
        }
        return try openedPopup(popup, of: widget, store: store)
    }

    /// `widget`'s popup with its shadow, as the bar opens it, and the width of the two with the space around them.
    private static func openedPopup(_ popup: PopupConfiguration, of widget: WidgetConfiguration, store: BarStore,
                                    navigation: PopupNavigation = PopupNavigation()) throws -> (view: some View, width: CGFloat) {
        guard let look = store.configuration?.look(on: .monitor) else { throw CommandFailure(message: "The scene has no configuration.") }
        let style = popup.baseStyle(widget: widget, defaults: look.popupDefaults.popupStyle(over: look.defaults))
        let popupWidth = popup.width(in: style)
        let view = PopupView(popup: popup, style: style, store: store, widget: widget, navigation: navigation)
            .environment(\.screenKind, .monitor)
            .frame(width: popupWidth)
            .fixedSize(horizontal: false, vertical: true)
            .shadow(color: .black.opacity(0.28), radius: 18, y: 8)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        return (view, popupWidth + 48)
    }

    /// The scene's wallpaper, filling the drawing from its top edge, or the tour's backdrop without one.
    /// Draws the drop zone's overlay, shelf or shelf tab with the scene's sample in fresh copies of the zone and the
    /// shelf, which those views read, and puts the app's back afterwards.
    private static func drawDropZone(_ scene: SceneFile, configuration: DropZoneConfiguration, wallpaper: NSImage?, dark: Bool,
                                     to url: URL) async throws {
        let sample = scene.dropZone ?? SceneFile.DropZone()
        for id in [sample.hover, sample.processing].compactMap(\.self) where !configuration.targets.contains(where: { $0.id == id }) {
            throw CommandFailure(message: "dropZone: The configuration's drop zone has no target \(id).")
        }
        let (zone, shelf, runner) = (DropZone.shared, DropShelfStore.shared, DropShelfActionRunner.shared)
        defer { (DropZone.shared, DropShelfStore.shared, DropShelfActionRunner.shared) = (zone, shelf, runner) }
        // Filled before the zone exists, so its watch on the shelf never shows the tab's panel.
        DropShelfActionRunner.shared = DropShelfActionRunner()
        DropShelfStore.shared = DropShelfStore()
        let items = sample.items.map { item in
            switch item {
            case let .file(name, badge, detail):
                ShelfItem(.file(URL(filePath: "/Users/Shared").appending(path: name)), badge: badge, detail: detail)
            case let .link(link): ShelfItem(.link(link))
            case let .text(text): ShelfItem(.text(text))
            }
        }
        // The shelf puts the last item it's given on top.
        DropShelfStore.shared.add(items.reversed())
        DropShelfActionRunner.shared.shownItem = sample.shown.map { .init(items[$0].id) }
        DropZone.shared = DropZone()
        // A 1512 by 982 point screen with a 32 point bar on top, or at the bottom for a bottom tab, and a notch under its camera.
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let bar = sample.tab == .bottomAttached ? CGRect(x: 0, y: 0, width: 1512, height: 32) : CGRect(x: 0, y: 950, width: 1512, height: 32)
        let notch: ClosedRange<CGFloat>? = sample.tab == .underNotch ? 656...856 : nil
        DropZone.shared.showSample(sample, configuration: configuration)
        let size: CGSize
        let content: AnyView
        switch scene.draw {
        case .dropZone:
            size = DropZoneLayout.size(slots: DropZone.shared.targets.count)
            content = AnyView(DropZoneOverlayContent().frame(width: size.width, height: size.height))
        case .shelf:
            size = DropShelfPanel.size(itemCount: sample.items.count)
            content = AnyView(DropShelfView())
        default:
            let state = DropShelfEdgeTabState(style: sample.tab, topInset: sample.tab == .underNotch ? bar.height : 0)
            let measured = NSHostingView(rootView: DropShelfEdgeTabContent(state: state)).fittingSize
            size = DropShelfEdgeTabLayout.place(size: CGSize(width: measured.width, height: DropShelfEdgeTabLayout.height), screenFrame: screen,
                                                visibleFrame: screen, barFrame: bar, notch: notch, notchHeight: bar.height,
                                                barIsFloating: sample.tab == .floating).frame.size
            content = AnyView(DropShelfEdgeTabContent(state: state).frame(width: size.width, height: size.height))
        }
        try await OffscreenSnapshot.write(content.padding(24).background { backdrop(wallpaper, dark: dark) },
                                          size: NSSize(width: CGFloat(scene.width ?? size.width + 48), height: CGFloat(scene.height ?? size.height + 48)),
                                          dark: dark, to: url)
    }

    @ViewBuilder private static func backdrop(_ wallpaper: NSImage?, dark: Bool) -> some View {
        if let wallpaper {
            Color.clear.overlay(alignment: .top) { Image(nsImage: wallpaper).resizable().scaledToFill() }
        } else {
            OffscreenSnapshot.backdrop(dark: dark)
        }
    }

    /// `view` with the Accessibility display settings `settings` names on and the others off, since an offscreen drawing
    /// would otherwise read them from the Mac that draws it.
    static func drawn(_ view: some View, with settings: [SceneFile.AccessibilityDisplay]) -> some View {
        view.environment(\._accessibilityReduceTransparency, settings.contains(.reduceTransparency))
            .environment(\._colorSchemeContrast, settings.contains(.increaseContrast) ? .increased : .standard)
    }

    /// A bug as someone writes it in Send feedback.
    private static let feedbackDraft = Feedback(
        kind: .bug, title: "The clock disappears after waking from sleep",
        answers: ["what-happens": "After the Mac wakes from sleep, the clock widget is gone from the bar until I reload the configuration.",
                  "steps": "1. Put the Mac to sleep with an external display connected\n2. Wake it",
                  "expected": "The clock shows the time again, as the other widgets do."])

    /// Send feedback's sample Mac: signed in to the GitHub CLI, with Claude Code installed.
    private static let feedbackSample = FeedbackSample(
        report: BugReport(version: "0.11.0 (Stable, build 470)", system: "26.1 (25B78), arm64", mac: "Mac16,8, Apple M4 Pro",
                          displays: ["Built-in Retina Display: built-in, 1512×982 points at 2x, notch, main"],
                          configuration: "~/.config/stablebar/config.json, valid, 7 widgets in 1 file", theme: "default (bundled)",
                          packages: [], workspaceTool: "macOS Spaces", crashes: [],
                          live: BugReport.Live(access: ["Accessibility allowed", "Calendars allowed"], workspaces: "",
                                               profiles: [], problems: [])),
        account: "octocat", agents: [.claude])

    /// A folder linked to a sample iCloud Drive holding `names`, with the bar's files moved into that folder, so Settings
    /// shows sync on and the conflict copies among `names`.
    private static func sampleICloudSync(holding names: [String], in directory: URL,
                                         store: BarStore) throws -> (sync: ICloudSync, files: Set<URL>) {
        let sync = ICloudSync(folder: directory.appending(path: "stablebar"), drive: directory.appending(path: "iCloud Drive"))
        try FileManager.default.createDirectory(at: sync.synced, withIntermediateDirectories: true)
        for name in names {
            let file = sync.synced.appending(path: name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }
        try FileManager.default.createSymbolicLink(at: sync.folder, withDestinationURL: sync.synced)
        let root = store.configurationStore.configurationURL.deletingLastPathComponent().standardizedFileURL.path + "/"
        let files = store.configurationStore.files.compactMap { url -> URL? in
            let path = url.standardizedFileURL.path
            return path.hasPrefix(root) ? sync.folder.appending(path: String(path.dropFirst(root.count))) : nil
        }
        return (sync, Set(files))
    }

    /// The Calendars control's sample Mac: an iCloud account, and a Google account whose main calendar takes its address.
    private static let calendarsSample = ["iCloud": ["Family", "Home", "Work"], "jane@example.com": ["Holidays", "jane@example.com"]]

    /// Quits for Unexpected quits in Status: one loginwindow asked for while the Mac slept, one a script asked for, and
    /// one from the menu, which the list leaves out.
    private static func writeQuitSamples(to history: QuitHistory, now: Date) {
        history.append(QuitRecord(date: now.addingTimeInterval(-4 * 24 * 3600), cause: .menu, version: "0.19.0"), now: now)
        history.append(QuitRecord(date: now.addingTimeInterval(-3 * 24 * 3600 + 1200), cause: .appleEvent,
                                  sender: QuitRecord.Sender(pid: 8121, name: "osascript", path: "/usr/bin/osascript",
                                                            parent: "zsh (8090)"),
                                  version: "0.19.0"), now: now)
        history.append(QuitRecord(date: now.addingTimeInterval(-5 * 3600), cause: .appleEvent,
                                  sender: QuitRecord.Sender(pid: 412, name: "loginwindow", bundleID: "com.apple.loginwindow",
                                                            path: "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow",
                                                            parent: "launchd (1)"),
                                  conditions: ["system asleep", "displays asleep"], version: "0.19.0"), now: now)
    }

    /// Crash reports as macOS writes them, for Crashes in Status: one of a release, one of a development build, and one
    /// of a launch that dyld stopped, which Crashes leaves out.
    private static func writeCrashSamples(to folder: URL) throws {
        func write(_ name: String, version: String, captured: String, exception: [String: Any], termination: [String: Any],
                   message: String?, frames: [[String: Any]]) throws {
            let header: [String: Any] = [
                "app_name": "StableBar", "name": "StableBar", "bug_type": "309", "incident_id": name, "app_version": version,
                "build_version": version.isEmpty ? "" : "470", "os_version": "macOS 26.1 (25B78)"
            ]
            var body: [String: Any] = [
                "captureTime": captured, "modelCode": "Mac16,8", "exception": exception, "termination": termination, "faultingThread": 0,
                "threads": [["triggered": true, "queue": "com.apple.main-thread", "frames": frames]],
                "usedImages": [["name": "StableBar"], ["name": "libswiftCore.dylib"], ["name": "dyld"]]
            ]
            if let message { body["asi"] = ["libswiftCore.dylib": [message]] }
            let data = try JSONSerialization.data(withJSONObject: header, options: .sortedKeys) + Data("\n".utf8)
                + JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
            try data.write(to: folder.appending(path: "StableBar-\(name).ips"))
        }
        try write("2026-10-22-081240", version: "0.11.0", captured: "2026-10-22 08:12:40.5125 +0000",
                  exception: ["type": "EXC_BREAKPOINT", "signal": "SIGTRAP"],
                  termination: ["namespace": "SIGNAL", "indicator": "Trace/BPT trap: 5", "code": 5],
                  message: "WidgetPopup.swift:50: Fatal error: Unexpectedly found nil while unwrapping an Optional value",
                  frames: [["imageIndex": 1, "imageOffset": 4096, "symbol": "_assertionFailure(_:_:file:line:flags:)", "symbolLocation": 276],
                           ["imageIndex": 0, "imageOffset": 6_192_548, "symbol": "WidgetPopup.toggle(_:widget:defaults:store:anchor:)",
                            "symbolLocation": 1308, "sourceFile": "WidgetPopup.swift", "sourceLine": 50]])
        try write("2026-10-21-174503", version: "", captured: "2026-10-21 17:45:03.0841 +0000",
                  exception: ["type": "EXC_BAD_ACCESS", "signal": "SIGSEGV", "subtype": "KERN_INVALID_ADDRESS at 0x0000000000000010"],
                  termination: ["namespace": "SIGNAL", "indicator": "Segmentation fault: 11", "code": 11], message: nil,
                  frames: [["imageIndex": 0, "imageOffset": 2_210_140, "symbol": "ConfigurationLoader.load(_:data:context:)",
                            "symbolLocation": 912, "sourceFile": "ConfigurationLoader.swift", "sourceLine": 214]])
        try write("2026-10-22-090211", version: "", captured: "2026-10-22 09:02:11.3307 +0000",
                  exception: ["type": "EXC_CRASH", "signal": "SIGABRT"],
                  termination: ["namespace": "DYLD", "indicator": "Library missing", "code": 1,
                                "details": ["(terminated at launch; ignore backtrace)"],
                                "reasons": ["Library not loaded: @rpath/Sparkle.framework/Versions/B/Sparkle"]],
                  message: nil, frames: [["imageIndex": 2, "imageOffset": 25_424, "symbol": "dyld4::prepare(dyld4::APIs&, mach_o::UnsafeHeader const*)",
                                          "symbolLocation": 4004],
                                         ["imageIndex": 2, "imageOffset": 6_356, "symbol": "start", "symbolLocation": 2840]])
    }

    /// A Mac where StableBar changed everything Uninstall puts back: the sheet's sample.
    private static let uninstallSample = UninstallSnapshot(
        menuBarHides: true, turnedOnMenuBarAutoHide: true, opensAtLogin: true,
        commands: [URL(filePath: "/usr/local/bin/stablebar")], hasKeychainItems: true,
        configuration: URL(filePath: NSHomeDirectory()).appending(path: ".config/stablebar", directoryHint: .isDirectory),
        app: URL(filePath: "/Applications/StableBar.app", directoryHint: .isDirectory), asksForPassword: true)

    /// The Uninstall sheet, confirming or listing the step that failed: the password prompt for the command, cancelled.
    private static func uninstallSheet(_ scene: SceneFile, store: BarStore) -> some View {
        let snapshot = uninstallSample
        let outcomes = snapshot.stepsBeforeQuit(UninstallOptions(snapshot)).map { step in
            UninstallOutcome(step: step, error: step == .command(snapshot.commands[0]) ? "Cancelled." : nil)
        }
        let phase: UninstallFlow.Phase = scene.uninstall == .failed ? .finished(outcomes, finishing: true) : .confirming
        return UninstallSheet(controller: UninstallController(store: store, flow: UninstallFlow(snapshot: snapshot, phase: phase)))
            .frame(maxHeight: .infinity, alignment: .top)
            .background(SettingsPalette.background)
    }

    /// An app menu's entry for a scene's sample menu item, which nothing presses.
    private static func menuEntry(_ item: SceneFile.MenuItem) -> AppMenuEntry {
        AppMenuEntry(title: item.title, element: AXUIElementCreateSystemWide(), isEnabled: item.enabled, isChecked: item.checked || item.mixed,
                     isMixed: item.mixed, hasSubmenu: item.submenu, shortcut: MenuShortcut(character: item.key, virtualKey: item.virtualKey,
                                                                      glyph: item.glyph, modifiers: item.modifiers))
    }

    static func bar(_ store: BarStore) -> some View {
        BarView(store: store, display: display)
            .environment(\.screenKind, .monitor)
            .frame(maxHeight: .infinity, alignment: .top)
    }

    /// The Quick toggles showing the scene's sample, or none of the toggles without one, so a scene never reads the Mac.
    static func agentSession(_ sample: SceneFile.Agent, id: Int) -> AgentSession {
        var machine = AgentSessionMachine()
        var events = [AgentSessionMachine.Event.prompted] + Array(repeating: .subagentStarted, count: sample.subagents)
        if sample.done { events.append(.stopped) }
        if let error = sample.error { events.append(.failed(error)) }
        events += sample.asks.map { .asked(AgentApproval(id: UUID(), call: AgentToolCall(name: $0.tool, input: $0.input), rules: $0.always ?? [], asked: .now)) }
        for event in events { _ = machine.handle(event) }
        return AgentSession(id: String(id), agent: sample.agent.name, project: sample.project, branch: sample.branch, cwd: "/Users/you/\(sample.project)",
                            task: sample.task, reply: sample.reply, machine: machine,
                            since: DocsImages.date.addingTimeInterval(Double(-sample.minutes * 60)),
                            host: sample.window.map { AgentHost(pid: 0, bundleID: "com.apple.Terminal", name: "Terminal", windowID: $0) },
                            subthreads: sample.threads.enumerated().map { index, thread in
                                AgentSubthread(id: String(index), title: thread.title, status: thread.error ? .failed : thread.done ? .done : .working)
                            })
    }

    static func later(_ sample: SceneFile.Later, configuration: LaterConfiguration = LaterConfiguration()) -> Later {
        func item(_ kept: SceneFile.Later.Kept, id: Int) -> LaterItem {
            let started = DocsImages.date.addingTimeInterval(Double(-kept.minutes * 60))
            let reading = LaterSentence.analyze(kept.text, LaterContext(projects: sample.projects, hours: configuration.hours), now: started).reading
            var item = LaterItem(id: String(id), text: kept.text, reading: reading, at: started)
            if kept.paused { item.pausedAt = DocsImages.date }
            return item
        }
        let history = sample.done.enumerated().map { LaterDone(item: item($1, id: -$0 - 1), date: DocsImages.date.addingTimeInterval(Double(-$1.minutes * 60))) }
        let later = Later(sample: LaterContents(items: sample.kept.enumerated().map { item($1, id: $0) }, history: history, projects: sample.projects),
                          configuration: configuration, typed: sample.typed, picking: sample.picking, things: sample.things, asks: sample.asks,
                          editing: sample.editing.map(String.init), at: DocsImages.date)
        later.showsHistory = sample.showsHistory
        return later
    }

    static func quickToggles(_ sample: SceneFile.QuickToggles?) -> QuickToggles {
        var keepAwake = KeepAwakeState()
        if let minutes = sample?.keepAwakeMinutes {
            // Turned on earlier for the shortest duration that leaves that many minutes, so the panel shows that duration chosen.
            let chosen = [15, 60, 240].first { $0 >= minutes } ?? minutes
            _ = keepAwake.handle(.turnOn(.minutes(chosen), now: DocsImages.date.addingTimeInterval(Double(minutes - chosen) * 60)))
        }
        let disks = (sample?.disks ?? []).map { name in
            DiskVolume(name: name, path: "/Volumes/\(name)", format: "", total: 1, available: 1, isLocal: true, ejectable: true, drive: name)
        }
        let samples = sample?.displays.isEmpty == false ? sample!.displays
            : sample?.brightness.map { [.init(name: "Built-in Retina Display", builtIn: true, level: $0, ownBrightness: true, modes: [])] } ?? []
        let displays = samples.enumerated().map { index, display in
            let modes = display.modes.enumerated().map { number, size in
                let points = size.split(separator: "x").compactMap { Int($0) }
                return DisplayModeOption(id: Int32(number), width: points[0], height: points[1], pixelWidth: points[0] * 2, pixelHeight: points[1] * 2,
                                         refreshRate: 60, usable: true, isDefault: size == display.defaultMode)
            }
            return DisplayControls.Display(id: CGDirectDisplayID(index + 1), name: display.name, builtIn: display.builtIn, level: display.level,
                                           ownBrightness: display.ownBrightness, modes: modes,
                                           mode: display.current.flatMap { display.modes.firstIndex(of: $0) }.map { modes[$0] })
        }
        let expandedDisplay = samples.firstIndex { $0.name == sample?.expandedDisplay }.map { CGDirectDisplayID($0 + 1) }
        let network = sample?.network
        let toggles = QuickToggles(sample: sample?.states ?? [:],
                                   displays: DisplayControls(sample: displays, mirrored: sample?.mirrored ?? false, expanded: expandedDisplay),
                                   nightShiftStrength: sample?.nightShiftStrength,
                                   keepAwake: keepAwake, pickedColor: sample?.pickedColor.map { NSColor($0.color) }, ejectable: disks,
                                   networks: sample?.networks, scanning: sample?.scanning ?? false,
                                   localAddress: network.map { ($0.interface, $0.address) }, publicAddress: network?.publicAddress,
                                   speedTest: network?.speedTest, expanded: sample?.expanded)
        if let network = sample?.networks?.first(where: { $0.ssid == sample?.asking }) { toggles.choose(network) }
        return toggles
    }

    /// A script that never runs, showing the scene's output and history for the first of `keys` that
    /// has them, or an empty output.
    private static func sample(_ scene: SceneFile, keys: [String]) throws -> ScriptWidget {
        let script = ScriptWidget()
        try script.accept(keys.lazy.compactMap({ scene.outputs[$0] }).first.map(output) ?? ScriptOutput(text: ""))
        if let samples = keys.lazy.compactMap({ scene.history[$0] }).first { script.samples = samples }
        return script
    }

    /// A sample output: an object as a script prints it, or plain text.
    static func output(_ sample: ConfigurationValue) throws -> ScriptOutput {
        if case let .string(text) = sample { return try ScriptOutput.read(Data(text.utf8)) }
        return try ScriptOutput.read(JSONEncoder().encode(sample))
    }
}

/// The preferences setup reads and writes while a scene draws it, kept in memory, so drawing leaves nothing on disk.
private final class SceneDefaults: UserDefaults, @unchecked Sendable {
    private let values = OSAllocatedUnfairLock<[String: Any]>(uncheckedState: [:])

    override func object(forKey defaultName: String) -> Any? { values.withLockUnchecked { $0[defaultName] } }
    override func set(_ value: Any?, forKey defaultName: String) { values.withLockUnchecked { $0[defaultName] = value } }
    override func removeObject(forKey defaultName: String) { values.withLockUnchecked { $0[defaultName] = nil } }
}
