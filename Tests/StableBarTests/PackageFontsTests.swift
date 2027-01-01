import AppKit
import SwiftUI
import Testing
@testable import StableBar

/// Writes a font no Mac has: a copy of one of macOS's with each name in `names` replaced by another that is as long.
private func writeFont(_ names: [String: String], copying file: String, to url: URL) throws {
    var font = try Data(contentsOf: URL(filePath: "/System/Library/Fonts/Supplemental/\(file).ttf"))
    for (own, name) in names {
        try #require(name.utf8.count == own.utf8.count && name != own)
        for encoding in [String.Encoding.utf8, .utf16BigEndian] {
            let own = try #require(own.data(using: encoding)), new = try #require(name.data(using: encoding))
            while let range = font.range(of: own) { font.replaceSubrange(range, with: new) }
        }
    }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try font.write(to: url)
}

private func writeFont(named name: String, to url: URL) throws { try writeFont(["Silom": name], copying: "Silom", to: url) }

private func manifest(_ fonts: String, version: String = "1") -> String {
    #"{"id":"test-theme","name":"Test theme","version":"\#(version)","kind":"theme","entry":"config.json","fonts":\#(fonts)}"#
}

/// Each test names a font of its own, as what one registers stays available to the others.
@Suite struct PackageFontsTests {
    private final class Bar: Sendable {}
    /// Each test's own, as tests run at the same time.
    private let bar = Bar()

    private func directory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func fonts(_ json: String, in directory: URL) throws -> PackageFonts.Source {
        PackageFonts.Source(fonts: try JSONDecoder().decode([PackageFont].self, from: Data(json.utf8)), directory: directory)
    }

    /// The file that text in `name` draws from.
    private func file(of name: String, weight: String = "regular") throws -> URL {
        let font = try #require(WidgetFont.installed(name: name, size: 13, weight: weight))
        return try #require(CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL).resolvingSymlinksInPath()
    }

    @Test func aSelectedThemesFontDrawsTextInItsStep() throws {
        let fixture = try ThemeGalleryFixture(#"{"theme":{"id":"test-theme","version":"1"},"widgets":[]}"#)
        defer { fixture.close() }
        let source = fixture.directory.appending(path: "sources/test-theme")
        try writeFont(named: "Siloa", to: source.appending(path: "fonts/pixel.ttf"))
        try fixture.write(manifest(#"[{"file":"fonts/pixel.ttf","sizeStep":8}]"#), to: source.appending(path: "package.json"))
        try fixture.write(#"{"defaults":{"fontName":"Siloa","fontSize":13}}"#, to: source.appending(path: "config.json"))
        _ = try fixture.packages.install(source)
        #expect(WidgetFont.installed(name: "Siloa", size: 13, weight: "regular") == nil, "installing a theme doesn't load its fonts")

        var loader = ConfigurationLoader()
        #expect(try loader.load(fixture.url).defaults.fontName == "Siloa")
        #expect(WidgetFont.installed(name: "Siloa", size: 13, weight: "regular") == nil, "reading a configuration doesn't either")
        PackageFonts.use(loader.packageFonts, for: bar)
        let sizes = [3.0, 8, 9, 13, 16, 21].map { WidgetFont.installed(name: "Siloa", size: $0, weight: "regular")?.pointSize }
        #expect(sizes == [8, 8, 16, 16, 16, 24])
        #expect(WidgetFont.installed(name: "Siloa", size: 13, weight: "bold")?.familyName == "Siloa")
        #expect(RollingFontSpec(name: "Siloa", size: 13).makeNSFont().pointSize == 16)
    }

    @Test func aFontWithoutAStepKeepsItsSize() throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try writeFont(named: "Silob", to: directory.appending(path: "a.ttf"))
        PackageFonts.use([try fonts(#"[{"file":"a.ttf"}]"#, in: directory)], for: bar)
        #expect(WidgetFont.installed(name: "Silob", size: 13, weight: "regular")?.pointSize == 13)
        #expect(WidgetFont.installed(name: "Helvetica", size: 13, weight: "regular")?.pointSize == 13)
    }

    @Test func anUpdatedThemesFontReplacesTheOldOne() throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var specs: Set<RollingFontSpec> = []
        for (index, version) in ["1", "2", "1"].enumerated() {
            let package = directory.appending(path: version)
            try writeFont(named: "Siloc", to: package.appending(path: "a.ttf"))
            let source = try fonts(#"[{"file":"a.ttf","sizeStep":\#(7 + index)}]"#, in: package)
            #expect(PackageFonts.use([source], for: bar), "text in the old font, or in the system font before it, is drawn again")
            #expect(!PackageFonts.use([source], for: bar))
            #expect(try file(of: "Siloc") == package.appending(path: "a.ttf").resolvingSymlinksInPath())
            #expect(WidgetFont.installed(name: "Siloc", size: 5, weight: "regular")?.pointSize == CGFloat(7 + index))
            specs.insert(RollingFontSpec(name: "Siloc", size: 5))
        }
        #expect(specs.count == 3, "rolling text doesn't reuse the old font's glyphs")
    }

    @Test func aFamilysFacesCanComeInSeveralFiles() throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        for face in ["", " Bold"] {
            try writeFont(["Trebuchet": "Pixelfont"], copying: "Trebuchet MS\(face)", to: directory.appending(path: "a\(face).ttf"))
        }
        let source = try fonts(#"[{"file":"a.ttf","sizeStep":8},{"file":"a Bold.ttf","sizeStep":10}]"#, in: directory)
        for _ in 1...2 {
            PackageFonts.use([source], for: bar)
            #expect(try file(of: "Pixelfont MS").lastPathComponent == "a.ttf")
            #expect(try file(of: "Pixelfont MS", weight: "bold").lastPathComponent == "a Bold.ttf")
            #expect(WidgetFont.installed(name: "Pixelfont MS", size: 7, weight: "regular")?.pointSize == 10)
        }
    }

    @Test func packagesInUseTogetherDontTakeTurnsWithAFontsName() throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let sources = try ["widget", "theme"].map { name in
            try writeFont(named: "Siloh", to: directory.appending(path: "\(name)/a.ttf"))
            return try fonts(#"[{"file":"a.ttf"}]"#, in: directory.appending(path: name))
        }
        for isNew in [true, false] {
            #expect(PackageFonts.use(sources, for: bar) == isNew)
            #expect(try file(of: "Siloh").path.hasSuffix("/theme/a.ttf"))
        }
    }

    @Test func aPreviewLeavesTheFontInUse() throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let sources = try ["used", "previewed"].map { name in
            try writeFont(named: "Siloi", to: directory.appending(path: "\(name)/a.ttf"))
            return try fonts(#"[{"file":"a.ttf"}]"#, in: directory.appending(path: name))
        }
        PackageFonts.use([sources[0]], for: bar)
        PackageFonts.preview(sources[1])
        #expect(try file(of: "Siloi").path.hasSuffix("/used/a.ttf"))
        PackageFonts.preview(try fonts(#"[{"file":"a.ttf","sizeStep":20}]"#, in: sources[0].directory))
        #expect(WidgetFont.installed(name: "Siloi", size: 13, weight: "regular")?.pointSize == 13)
        try FileManager.default.removeItem(at: sources[0].directory)
        PackageFonts.preview(sources[1])
        #expect(try file(of: "Siloi").path.hasSuffix("/previewed/a.ttf"), "a package that is gone keeps no name")
    }

    @Test func aPackageTheBarLeftKeepsNoName() throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let sources = try ["left", "previewed"].map { name in
            try writeFont(named: "Silol", to: directory.appending(path: "\(name)/a.ttf"))
            return try fonts(#"[{"file":"a.ttf"}]"#, in: directory.appending(path: name))
        }
        PackageFonts.use([sources[0]], for: bar)
        #expect(!PackageFonts.use([], for: bar))
        #expect(try file(of: "Silol").path.hasSuffix("/left/a.ttf"), "text that still fades out keeps its font")
        PackageFonts.preview(sources[1])
        #expect(try file(of: "Silol").path.hasSuffix("/previewed/a.ttf"))
    }

    /// Of fonts with the same name, a theme's wins over a widget's, and the main theme's over a screen's.
    @Test(arguments: [false, true]) func aScreensThemeComesBetweenTheWidgetsAndTheMainTheme(hasMainTheme: Bool) throws {
        let main = hasMainTheme ? #""theme":{"id":"main-theme","version":"1"},"# : ""
        let fixture = try ThemeGalleryFixture(#"""
            {\#(main)"packages":[{"id":"widget","version":"1"}],"widgets":[],
             "screens":{"monitor":{"theme":{"id":"screen-theme","version":"1"}}}}
            """#)
        defer { fixture.close() }
        for (id, kind) in [("widget", "widgets"), ("screen-theme", "theme"), ("main-theme", "theme")] {
            let source = fixture.directory.appending(path: "sources/\(id)")
            try writeFont(named: "Silon", to: source.appending(path: "a.ttf"))
            try fixture.write(#"{"id":"\#(id)","name":"T","version":"1","kind":"\#(kind)","entry":"config.json","fonts":[{"file":"a.ttf"}]}"#,
                              to: source.appending(path: "package.json"))
            try fixture.write(kind == "theme" ? "{}" : #"{"widgets":[{"id":"w","type":"text","text":"A","position":"left"}]}"#,
                              to: source.appending(path: "config.json"))
            _ = try fixture.packages.install(source)
        }
        var loader = ConfigurationLoader()
        _ = try loader.load(fixture.url)
        let packages = loader.packageFonts.map { $0.directory.deletingLastPathComponent().lastPathComponent }
        #expect(packages == ["widget", "screen-theme"] + (hasMainTheme ? ["main-theme"] : []))
    }

    @Test @MainActor func endingAThemeTrialBringsTheFontBack() async throws {
        let fixture = try ThemeGalleryFixture(#"{"theme":{"id":"test-theme","version":"1"},"widgets":[{"id":"a","type":"text","text":"Wide text","position":"left"}]}"#)
        defer { fixture.close() }
        // The second version draws the same name with other, narrower letters.
        let installed = try [("1", "Silom"), ("2", "Arial")].map { version, original in
            let source = fixture.directory.appending(path: "sources/\(version)")
            try writeFont([original: "Siloj"], copying: original, to: source.appending(path: "a.ttf"))
            try fixture.write(manifest(#"[{"file":"a.ttf"}]"#, version: version), to: source.appending(path: "package.json"))
            try fixture.write(#"{"defaults":{"fontName":"Siloj"}}"#, to: source.appending(path: "config.json"))
            return try fixture.packages.install(source)
        }
        let store = BarStore(configurationURL: fixture.url, themesDirectory: fixture.themes)
        defer { store.stop() }
        store.configurationStore.reloadConfiguration()
        #expect(try file(of: "Siloj").path.hasSuffix("/1/a.ttf"))

        let host = NSHostingView(rootView: BarView(store: store, display: BarDisplay(id: 1, isBuiltIn: false, isMain: true, notch: nil)))
        host.frame = NSRect(x: 0, y: 0, width: 800, height: 32)
        let window = NSWindow(contentRect: NSRect(x: -9000, y: -6000, width: 800, height: 32), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        func anchor(in view: NSView) -> PopupAnchorView? { view as? PopupAnchorView ?? view.subviews.lazy.compactMap(anchor).first }
        func width() -> CGFloat {
            host.layoutSubtreeIfNeeded()
            return anchor(in: host)?.frame.width ?? 0
        }
        try await awaitCondition { width() > 0 }
        let popupAnchor = anchor(in: host), wide = width()

        try store.configurationStore.tryTheme(ThemeChoice(manifest: installed[1].manifest, directory: installed[1].directory, isBundled: false))
        #expect(try file(of: "Siloj").path.hasSuffix("/2/a.ttf"))
        // No style changed, so nothing but the font makes the bar draw its text again.
        try await awaitCondition { width() < wide }
        #expect(anchor(in: host) === popupAnchor, "a pinned popup keeps the widget it returns to")
        store.configurationStore.endThemeTrial()
        #expect(try file(of: "Siloj").path.hasSuffix("/1/a.ttf"))
        try await awaitCondition { width() == wide }
    }

    @Test @MainActor func aFontThatArrivesLaterIsDrawn() throws {
        let fixture = try ThemeGalleryFixture(#"{"theme":{"id":"test-theme","version":"1"},"widgets":[]}"#)
        defer { fixture.close() }
        let source = fixture.directory.appending(path: "source")
        try writeFont(named: "Silok", to: source.appending(path: "fonts/a.ttf"))
        try fixture.write(manifest(#"[{"file":"fonts/a.ttf"}]"#), to: source.appending(path: "package.json"))
        try fixture.write(#"{"defaults":{"fontName":"Silok"}}"#, to: source.appending(path: "config.json"))
        let font = try fixture.packages.install(source).directory.appending(path: "fonts/a.ttf")
        let away = fixture.directory.appending(path: "a.ttf")
        try FileManager.default.moveItem(at: font, to: away)
        let store = BarStore(configurationURL: fixture.url, themesDirectory: fixture.themes)
        defer { store.stop() }
        store.configurationStore.reloadConfiguration()
        #expect(store.configurationError == nil)
        #expect(WidgetFont.installed(name: "Silok", size: 13, weight: "regular") == nil)
        #expect(store.configurationStore.configurationLoader.dependencies.contains { $0.path.hasSuffix("/fonts/a.ttf") })
        let drawn = store.barPresentation.textGeneration
        try FileManager.default.moveItem(at: away, to: font)
        store.configurationStore.reloadConfiguration()
        #expect(WidgetFont.installed(name: "Silok", size: 13, weight: "regular") != nil)
        #expect(store.barPresentation.textGeneration == drawn + 1)
    }

    /// `fontName` takes a family or a face, so a family can't have the name of one of macOS's faces either.
    @Test func aFamilyCanNotTakeTheNameOfAFaceOfMacOS() throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let font = directory.appending(path: "a.ttf")
        try writeFont(["Arial Narrow": "Verdana-Bold", "ArialNarrow": "PixelNarrow"], copying: "Arial Narrow", to: font)
        #expect { try PackageFonts.names(in: font, file: "a.ttf") } throws: {
            if case WidgetPackageError.systemFont("Verdana-Bold") = $0 { true } else { false }
        }
    }

    @Test func aPackageNamesOnlyFontFilesInsideIt() throws {
        let fixture = try ThemeGalleryFixture()
        defer { fixture.close() }
        let source = fixture.directory.appending(path: "sources/test-theme")
        try writeFont(named: "Silod", to: fixture.directory.appending(path: "outside.ttf"))
        for name in ["a.ttf", "fonts/b.ttf", "large.ttf"] { try writeFont(named: "Silod", to: source.appending(path: name)) }
        let large = try FileHandle(forWritingTo: source.appending(path: "large.ttf"))
        try large.truncate(atOffset: UInt64(PackageFonts.maximumBytes) + 1)
        try large.close()
        try FileManager.default.copyItem(at: URL(filePath: "/System/Library/Fonts/Supplemental/Silom.ttf"), to: source.appending(path: "macos.ttf"))
        try fixture.write("{}", to: source.appending(path: "config.json"))
        for font in [#"{"file":"missing.ttf"}"#, #"{"file":"../../outside.ttf"}"#, #"{"file":"config.json"}"#, #"{"file":"a.ttf","sizeStep":0}"#,
                     #"{"file":"a.ttf","name":"Silod"}"#, #"{}"#, #"{"file":"fonts/../a.ttf"}"#, #"{"file":"fonts"}"#, #"{"file":"large.ttf"}"#,
                     #"{"file":"macos.ttf"}"#, Array(repeating: #"{"file":"a.ttf"}"#, count: 17).joined(separator: ",")] {
            try fixture.write(manifest("[\(font)]"), to: source.appending(path: "package.json"))
            #expect(throws: (any Error).self, "\(font)") { try fixture.packages.inspect(source) }
        }
        try fixture.write(manifest(#"[{"file":"a.ttf"}]"#), to: source.appending(path: "package.json"))
        #expect(try !fixture.packages.inspect(source).requiresReview)
        #expect(NSFont(name: "Silod", size: 13) == nil, "a review doesn't load a font")
    }

    @Test @MainActor func aSavedThemeKeepsTheFonts() async throws {
        let fixture = try ThemeGalleryFixture(#"{"theme":{"id":"test-theme","version":"1"},"widgets":[]}"#)
        defer { fixture.close() }
        let source = fixture.directory.appending(path: "sources/test-theme")
        try writeFont(named: "Siloe", to: source.appending(path: "fonts/pixel.ttf"))
        // Both paths name the same file.
        let listed = manifest(#"[{"file":"fonts/pixel.ttf","sizeStep":8},{"file":"./fonts/pixel.ttf","sizeStep":8}],"minimumVersion":"0.1.0""#)
        try fixture.write(listed, to: source.appending(path: "package.json"))
        try fixture.write(#"{"defaults":{"fontName":"Siloe"}}"#, to: source.appending(path: "config.json"))
        let installed = try fixture.packages.install(source)
        let store = BarStore(configurationURL: fixture.url, themesDirectory: fixture.themes)
        defer { store.stop() }
        store.configurationStore.reloadConfiguration()
        let gallery = ThemeGallery(store: store)
        await gallery.refresh()
        await gallery.save(ThemeChoice(manifest: installed.manifest, directory: installed.directory, isBundled: false), as: "My Pixels")
        #expect(gallery.errors.isEmpty)
        let saved = try fixture.packages.directory(id: "my-pixels", version: "1.0.0")
        #expect(try fixture.packages.manifest(at: saved).fonts == installed.manifest.fonts)
        #expect(try fixture.packages.manifest(at: saved).minimumVersion == "0.1.0")
        #expect(FileManager.default.contentsEqual(atPath: saved.appending(path: "fonts/pixel.ttf").path,
                                                  andPath: source.appending(path: "fonts/pixel.ttf").path))
    }

    @Test @MainActor func aPreviewAndATriedThemeLoadTheFonts() throws {
        let fixture = try ThemeGalleryFixture()
        defer { fixture.close() }
        let store = BarStore(configurationURL: fixture.url, themesDirectory: fixture.themes)
        defer { store.stop() }
        store.configurationStore.reloadConfiguration()
        for (id, name) in [("preview-theme", "Silof"), ("tried-theme", "Silog")] {
            let source = fixture.directory.appending(path: "sources/\(id)")
            try writeFont(named: name, to: source.appending(path: "a.ttf"))
            try fixture.write(#"{"id":"\#(id)","name":"T","version":"1","kind":"theme","entry":"config.json","fonts":[{"file":"a.ttf"}]}"#,
                              to: source.appending(path: "package.json"))
            try fixture.write(#"{"defaults":{"fontName":"\#(name)"}}"#, to: source.appending(path: "config.json"))
            let choice = ThemeChoice(manifest: try fixture.packages.manifest(at: source), directory: source, isBundled: false)
            #expect(WidgetFont.installed(name: name, size: 13, weight: "regular") == nil)
            if id == "preview-theme" {
                _ = try ThemePreview(choice: choice, themesDirectory: fixture.themes)
            } else {
                try store.configurationStore.tryTheme(choice)
            }
            #expect(WidgetFont.installed(name: name, size: 13, weight: "regular") != nil, "\(id)")
        }
    }

    @Test @MainActor func aThemeLinkCannotNameFonts() throws {
        let fixture = try ThemeGalleryFixture()
        defer { fixture.close() }
        let store = try fixture.store()
        defer { store.stop() }
        let link = ThemeLink(manifest: Data(manifest(#"[{"file":"a.ttf"}]"#).utf8), configuration: Data("{}".utf8))
        #expect(throws: ThemeLinkError.self) { try ThemeLinkCandidate(link: link, store: store) }
    }
}
