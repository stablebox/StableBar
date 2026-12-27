import AppKit
import SwiftUI
import Testing
@testable import StableBar

private func temporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

private func write(_ text: String, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
}

private func writeImage(width: Int, height: Int, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    try bitmap.representation(using: .png, properties: [:])!.write(to: url)
}

private final class Published: @unchecked Sendable { var value = false }

private let theme = #"{"id":"lake","name":"Lake","version":"1.0.0","kind":"theme","entry":"config.json"}"#

@Suite struct BarPictureTests {
    @Test func halvesPartAroundTheNotchAndTheWidgetsBesideIt() {
        let frames: [(position: WidgetPosition, span: ClosedRange<CGFloat>)] = [
            (.left, 0...120.4), (.notchLeft, 600...663), (.center, 900...980), (.right, 980...1512)]
        let layout = BarPictureLayout(width: 1512, notch: 663.5...848.5, frames: frames)
        #expect(layout.leftEnd == 121)
        #expect(layout.rightStart == 900, "beside a notch, center runs into right")
        #expect(layout.gap == 600...849)
    }

    @Test func halvesPartAroundTheMiddleWidgetsWithoutANotch() {
        let layout = BarPictureLayout(width: 1000, notch: nil, frames: [(.center, 420...500), (.notchRight, 500...560)])
        #expect(layout.leftEnd == nil)
        #expect(layout.rightStart == nil)
        #expect(layout.gap == 420...560)
        #expect(BarPictureLayout(width: 1000, notch: nil, frames: [(.left, 0...100), (.center, 400...400)]).gap == 500...500,
                "a widget without a width opens nothing")
    }

    @Test func aSpacerLeavesThePictureOpenAndMoreWidgetsCoversIt() throws {
        func unit(_ id: String, _ position: WidgetPosition, _ json: String) throws -> [BarUnit] {
            let widget = try JSONDecoder().decode(WidgetConfiguration.self, from: Data(#"{"id":"\#(id)","position":"\#(position.rawValue)",\#(json)}"#.utf8))
            return BarUnit.make(widgets: [widget], groups: [:])
        }
        let units = try unit("a", .left, #""type":"text","text":"A""#) + unit("gap", .left, #""type":"spacer""#)
        var plan = AdaptiveBarPlan()
        plan.placements = [units[0].id: BarPlacement(x: 10, width: 40), units[1].id: BarPlacement(x: 50, width: 300)]
        var layout = BarPictureLayout(width: 1000, notch: 400...600, units: units, plan: plan, overflowWidth: 30)
        #expect(layout.leftEnd == 50)
        plan.overflow = [BarOverflow(x: 58, atEnd: true, ids: ["b"]), BarOverflow(x: 700, atEnd: false, ids: ["c"])]
        layout = BarPictureLayout(width: 1000, notch: 400...600, units: units, plan: plan, overflowWidth: 30)
        #expect(layout.leftEnd == 88)
        #expect(layout.rightStart == 700)
    }

    @Test func shortImagesGrowByWholeNumbersAndTallOnesShrink() {
        let pixels = BarPictureScale(width: 100, height: 22, barHeight: 44)
        #expect(pixels.sharp)
        #expect(pixels.size == CGSize(width: 200, height: 44))
        #expect(BarPictureScale(width: 100, height: 22, barHeight: 40).size.height == 44, "it covers the height, and the bar cuts the rest")
        let photo = BarPictureScale(width: 400, height: 88, barHeight: 44)
        #expect(!photo.sharp)
        #expect(photo.size == CGSize(width: 200, height: 44))
    }

    @Test func pathsAreRelativeToTheFileThatNamesThem() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        for name in ["own.png", "shared/included.png", "dark.png", "notched.png"] {
            try writeImage(width: 4, height: 4, to: directory.appending(path: name))
        }
        let root = directory.appending(path: "config.json")
        try write(#"{"bar":{"picture":{"left":"included.png","right":"included.png"}}}"#, to: directory.appending(path: "shared/base.json"))
        try write(#"""
        {"includes":["shared/base.json"],"bar":{"picture":{"left":"own.png"}},"screens":{"laptop":{"bar":{"picture":{"left":"notched.png"}}}},
         "profiles":[{"name":"dark","when":{"appearance":"dark"},"configuration":{"bar":{"picture":{"right":null,"left":"dark.png"}}}}]}
        """#, to: root)
        var loader = ConfigurationLoader()
        let path = { (name: String) in directory.standardizedFileURL.appending(path: name).path }
        let light = try loader.load(root)
        #expect(light.bar.picture?.left == path("own.png"))
        #expect(light.bar.picture?.right == path("shared/included.png"))
        #expect(light.bar(on: .laptop).picture?.left == path("notched.png"))
        let dark = try loader.load(root, context: ConfigurationContext(appearance: "dark"))
        #expect(dark.bar.picture?.left == path("dark.png"))
        #expect(dark.bar.picture?.right == nil)
    }

    @Test func aPictureThatIsMissingOrNamesATokenIsAnError() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appending(path: "config.json")
        var loader = ConfigurationLoader()
        for picture in ["missing.png", "@token.lake", "https://example.com/lake.png"] {
            try write(#"{"tokens":{"lake":"lake.png"},"bar":{"picture":{"left":"\#(picture)"}}}"#, to: root)
            #expect(throws: (any Error).self, "\(picture)") { try loader.load(root) }
        }
        // An absolute path from a token has lost its file too, also as a whole picture or bar.
        try writeImage(width: 4, height: 4, to: directory.appending(path: "lake.png"))
        let lake = directory.standardizedFileURL.appending(path: "lake.png").path
        for bar in [#"{"picture":{"left":"@token.lake"}}"#, #"{"picture":"@token.picture"}"#, #""@token.bar""#] {
            try write(#"""
                {"tokens":{"lake":"\#(lake)","picture":{"left":"\#(lake)"},"bar":{"picture":{"left":"\#(lake)"}}},"bar":\#(bar)}
                """#, to: root)
            #expect(throws: (any Error).self, "\(bar)") { try loader.load(root) }
        }
        try write(#"{"bar":{"picture":null}}"#, to: root)
        #expect(try loader.load(root).bar.picture == nil)
    }

    @Test func aThemesPicturesStayInsideIt() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appending(path: "source")
        try writeImage(width: 4, height: 4, to: directory.appending(path: "outside.png"))
        try writeImage(width: 4, height: 4, to: source.appending(path: "pictures/left.png"))
        try write(theme, to: source.appending(path: "package.json"))
        let packages = WidgetPackageStore(directory: directory.appending(path: "packages"))
        for path in ["../outside.png", directory.appending(path: "outside.png").path, "~/outside.png", "pictures/missing.png"] {
            try write(#"{"bar":{"picture":{"left":"\#(path)"}}}"#, to: source.appending(path: "config.json"))
            #expect(throws: (any Error).self, "\(path)") { try packages.inspect(source) }
        }
        let outside = directory.standardizedFileURL.appending(path: "outside.png").path
        for theme in [#"{"tokens":{"p":"\#(outside)"},"bar":{"picture":{"left":"@token.p"}}}"#,
                      #"{"tokens":{"p":{"left":"\#(outside)"}},"profiles":[{"name":"a","configuration":{"bar":{"picture":"@token.p"}}}]}"#] {
            try write(theme, to: source.appending(path: "config.json"))
            #expect(throws: (any Error).self, "\(theme)") { try packages.inspect(source) }
        }
        try write(#"{"bar":{"picture":{"left":"pictures/left.png"}}}"#, to: source.appending(path: "config.json"))
        let inspection = try packages.inspect(source)
        #expect(!inspection.requiresReview)
        let installed = try packages.install(source)
        let root = directory.appending(path: "config.json")
        try write(#"{"theme":{"id":"lake","version":"1.0.0"}}"#, to: root)
        var loader = ConfigurationLoader()
        #expect(try loader.load(root).bar.picture?.left == installed.directory.standardizedFileURL.appending(path: "pictures/left.png").path)
    }

    @Test func aThemeCannotTakeAPathTheMainFileNames() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try writeImage(width: 4, height: 4, to: directory.appending(path: "own.png"))
        let own = directory.standardizedFileURL.appending(path: "own.png").path
        let installed = directory.appending(path: "packages/lake/1.0.0")
        let root = directory.appending(path: "config.json")
        try write(#"{"theme":{"id":"lake","version":"1.0.0"},"bar":{"picture":{"right":"own.png"}}}"#, to: root)
        for setting in ["", #","settings":{"p":{"type":"string","default":"\#(own)"}}"#] {
            try write(#"{"id":"lake","name":"Lake","version":"1.0.0","kind":"theme","entry":"config.json"\#(setting)}"#,
                      to: installed.appending(path: "package.json"))
            let reference = setting.isEmpty ? "@token.p" : "@setting.p"
            try write(#"{"tokens":{"p":"\#(own)"},"bar":{"picture":{"left":"\#(reference)"}}}"#, to: installed.appending(path: "config.json"))
            var loader = ConfigurationLoader()
            #expect(throws: (any Error).self, "\(reference)") { try loader.load(root) }
        }
    }

    @Test @MainActor func aTriedThemeShowsItsPicture() throws {
        let fixture = try ThemeGalleryFixture(#"{"screens":{"laptop":{"bar":{"height":50}}},"widgets":[]}"#)
        defer { fixture.close() }
        try writeImage(width: 4, height: 4, to: fixture.directory.appending(path: "sources/test-theme/day.png"))
        let choice = try fixture.theme(#"{"bar":{"picture":{"left":"day.png"}}}"#)
        let store = BarStore(configurationURL: fixture.url, themesDirectory: fixture.themes)
        defer { store.stop() }
        store.configurationStore.reloadConfiguration()
        #expect(store.configuration?.bar.picture == nil)
        try store.configurationStore.tryTheme(choice)
        let day = choice.directory.standardizedFileURL.appending(path: "day.png").path
        #expect(store.configuration?.bar.picture?.left == day)
        #expect(store.configuration?.bar(on: .laptop).picture?.left == day)
        store.configurationStore.endThemeTrial()
        #expect(store.configuration?.bar.picture == nil)
    }

    @Test func aChangedFileIsAnotherPicture() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appending(path: "config.json"), image = directory.appending(path: "left.png")
        try writeImage(width: 4, height: 4, to: image)
        try write(#"{"bar":{"picture":{"left":"left.png"}}}"#, to: root)
        var loader = ConfigurationLoader()
        let first = try loader.load(root).bar.picture
        #expect(try loader.load(root).bar.picture == first)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: image.path)
        #expect(try loader.load(root).bar.picture != first)

        // The file a link leads to is the one that changes.
        try FileManager.default.createSymbolicLink(atPath: directory.appending(path: "link.png").path, withDestinationPath: "left.png")
        try write(#"{"bar":{"picture":{"left":"link.png"}}}"#, to: root)
        let linked = try loader.load(root).bar.picture
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 120)], ofItemAtPath: image.path)
        #expect(try loader.load(root).bar.picture != linked)
    }

    @Test func aFileThatIsNotAnImageIsAnError() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appending(path: "config.json")
        try write("<svg/>", to: directory.appending(path: "lake.svg"))
        try write("Lake", to: directory.appending(path: "lake.txt"))
        try FileManager.default.createDirectory(at: directory.appending(path: "lake.png"), withIntermediateDirectories: true)
        for name in ["lake.svg", "lake.txt", "lake.png"] {
            try write(#"{"bar":{"picture":{"left":"\#(name)"}}}"#, to: root)
            var loader = ConfigurationLoader()
            let error = #expect(throws: (any Error).self, "\(name)") { try loader.load(root) }
            #expect(error.map(errorMessage)?.contains("isn't an image") == true, "\(name)")
        }
    }

    @Test func aPropertyOfANewerReleaseIsNotAPath() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try writeImage(width: 4, height: 4, to: directory.appending(path: "left.png"))
        let root = directory.appending(path: "config.json")
        for fit in ["cover", "@token.fit"] {
            try write(#"""
                {"$schema":"https://raw.githubusercontent.com/Seb-GRAF/StableBar/v0.10.0/stablebar.schema.json",
                 "tokens":{"fit":"cover"},"bar":{"picture":{"left":"left.png","fit":"\#(fit)"}}}
                """#, to: root)
            var loader = ConfigurationLoader()
            loader.appVersion = "0.9.0"
            #expect(try loader.load(root).bar.picture?.left == directory.standardizedFileURL.appending(path: "left.png").path)
            #expect(loader.skippedProperties == ["bar.picture.fit"])
            loader.appVersion = "0.10.0"
            let error = #expect(throws: (any Error).self, "\(fit)") { try loader.load(root) }
            #expect(error.map(errorMessage) == "bar.picture.fit: Unknown property.")
        }
    }

    @Test @MainActor func aReloadShowsAChangedFileAndLeavesTheRestAlone() throws {
        let fixture = try ThemeGalleryFixture(#"""
            {"bar":{"picture":{"left":"day.png"}},"screens":{"laptop":{"bar":{"picture":{"left":"laptop.png"}}}},"widgets":[]}
            """#)
        defer { fixture.close() }
        let day = fixture.directory.appending(path: "day.png"), laptop = fixture.directory.appending(path: "laptop.png")
        for image in [day, laptop] { try writeImage(width: 4, height: 4, to: image) }
        let store = BarStore(configurationURL: fixture.url, themesDirectory: fixture.themes)
        defer { store.stop() }
        store.configurationStore.reloadConfiguration()
        var shown = 0
        // Everything that starts over with a new configuration, such as scripts and popups, comes with this call.
        store.onConfigurationChange = { shown += 1 }
        func publishes(reloading change: () throws -> Void) rethrows -> Bool {
            let published = Published()
            withObservationTracking { _ = store.configuration } onChange: { published.value = true }
            try change()
            store.configurationStore.reloadConfiguration()
            return published.value
        }
        #expect(!publishes {})
        for (image, kind) in [(day, ScreenKind.monitor), (laptop, .laptop)] {
            let before = try #require(store.configuration)
            #expect(try publishes {
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: image.path)
            }, "\(kind)")
            for other in [ScreenKind.monitor, .laptop] {
                #expect((store.configuration?.bar(on: other).picture == before.bar(on: other).picture) == (other != kind), "\(kind), \(other)")
            }
        }
        #expect(!publishes {})
        #expect(shown == 0)
        #expect(store.configurationError == nil)
    }

    @Test @MainActor func aPreviewDoesNotReuseWhatItMayNotRead() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let left = directory.appending(path: "left.png")
        try writeImage(width: 4, height: 4, to: left)
        let picture = BarPicture(left: left.path), folders = [directory.appending(path: "in")]
        BarPictureImages(reading: picture, in: nil).remember()
        #expect(BarPictureImages.remembered(picture, in: nil)?.left != nil)
        #expect(BarPictureImages.remembered(picture, in: folders) == nil)
        BarPictureImages(reading: picture, in: folders).remember()
        #expect(BarPictureImages.remembered(picture, in: folders)?.left == nil)
        #expect(BarPictureImages.remembered(picture, in: nil)?.left != nil)
    }

    @Test @MainActor func aPictureDrawsAtAnyBarSize() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        for (name, width, height) in [("tall.png", 1, 4000), ("small.png", 4, 4)] {
            try writeImage(width: width, height: height, to: directory.appending(path: name))
        }
        for size in [CGSize(width: 400, height: 0), CGSize(width: 0, height: 40), CGSize(width: 400, height: 40)] {
            for name in ["tall.png", "small.png"] {
                let path = directory.appending(path: name).path
                let picture = BarPicture(left: path, middle: path, right: path, bank: path)
                BarPictureImages(reading: picture, in: nil).remember()
                let layout = BarPictureLayout(width: size.width, notch: nil, frames: [(.left, 0...50), (.center, 100...300)])
                let view = NSHostingView(rootView: BarPictureView(picture: picture, layout: layout, size: size, animation: nil))
                view.frame.size = CGSize(width: 400, height: 40)
                view.layoutSubtreeIfNeeded()
                view.cacheDisplay(in: view.bounds, to: try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds)))
            }
        }
    }

    @Test @MainActor func aFilledNotchTallerThanTheStripLeavesTheWidgetsInPlace() async throws {
        var frames: [CGRect] = []
        for fill in [false, true] {
            let configuration = try JSONDecoder().decode(Configuration.self, from: Data(#"""
                {"bar":{"height":24,"fillNotch":\#(fill)},"widgets":[{"id":"name","type":"text","text":"Hills","position":"left"}]}
                """#.utf8))
            var display = BarDisplay(id: 1, isBuiltIn: true, isMain: true, notch: 400...600)
            display.notchHeight = 60
            let bar = OffscreenBar(configuration: configuration, display: display, width: 1000)
            defer { bar.close() }
            await bar.settle()
            let widget = try #require(bar.anchors("name").first)
            frames.append(widget.convert(widget.bounds, to: bar.host))
        }
        #expect(frames[0] == frames[1])
    }

    @Test func imagesOutsideTheAllowedFoldersAreLeftOut() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let left = directory.appending(path: "in/left.png"), right = directory.appending(path: "right.png")
        try writeImage(width: 4, height: 4, to: left)
        try writeImage(width: 4, height: 4, to: right)
        let picture = BarPicture(left: left.path, right: right.path, bank: directory.appending(path: "none.png").path)
        let allowed = BarPictureImages(reading: picture, in: [directory.appending(path: "in")])
        #expect(allowed.left?.width == 4)
        #expect(allowed.right == nil)
        #expect(BarPictureImages(reading: picture, in: nil).right != nil)
        #expect(BarPictureImages(reading: picture, in: nil).bank == nil)
    }

    @Test @MainActor func aSavedThemeKeepsThePicturesAndASharedBarLeavesThemOut() async throws {
        let fixture = try ThemeGalleryFixture()
        defer { fixture.close() }
        for name in ["day.png", "night.png"] {
            try writeImage(width: 4, height: 4, to: fixture.directory.appending(path: "sources/test-theme/pictures/\(name)"))
        }
        try FileManager.default.createSymbolicLink(atPath: fixture.directory.appending(path: "sources/test-theme/pictures/linked.png").path,
                                                   withDestinationPath: "day.png")
        let choice = try fixture.theme(#"""
            {"bar":{"height":44,"picture":{"left":"pictures/day.png","right":"pictures/day.png","bank":"pictures/linked.png"}},
             "profiles":[{"name":"Night","when":{"appearance":"dark"},"configuration":{"bar":{"picture":{"left":"pictures/night.png"}}}}]}
            """#)
        try fixture.write(#"{"theme":{"id":"test-theme","version":"1"},"widgets":[{"id":"clock","type":"clock","position":"right"}]}"#, to: fixture.url)
        let store = BarStore(configurationURL: fixture.url, themesDirectory: fixture.themes)
        defer { store.stop() }
        store.configurationStore.reloadConfiguration()
        #expect(store.configuration?.bar.picture != nil)
        let shared = try BarLink.sharing(store, on: BarDisplay(id: 1, isBuiltIn: false, isMain: true, notch: nil))
        #expect(shared.look == "Test theme (shared)")
        let query = try #require(shared.link.fragment(percentEncoded: true))
        let carried = try #require(try BarLink(url: URL(string: "stablebar://bar?\(query)")!))
        #expect(!String(decoding: carried.theme.configuration, as: UTF8.self).contains("picture"))

        let gallery = ThemeGallery(store: store)
        await gallery.refresh()
        await gallery.save(choice, as: "My Lake")
        #expect(gallery.errors.isEmpty)
        #expect(gallery.selectedKey == "my-lake/1.0.0")
        let saved = try fixture.packages.directory(id: "my-lake", version: "1.0.0")
        let picture = try #require(store.configuration?.bar.picture)
        #expect(picture.right == saved.standardizedFileURL.appending(path: "pictures/day.png").path)
        #expect(FileManager.default.fileExists(atPath: saved.appending(path: "pictures/night.png").path))
        #expect(try FileManager.default.attributesOfItem(atPath: saved.appending(path: "pictures/linked.png").path)[.type] as? FileAttributeType == .typeRegular)
        #expect(try String(contentsOf: saved.appending(path: "config.json"), encoding: .utf8).contains(fixture.directory.lastPathComponent) == false)
    }

    @Test @MainActor func aThemeLinkCannotNamePictures() throws {
        let fixture = try ThemeGalleryFixture()
        defer { fixture.close() }
        let store = try fixture.store()
        defer { store.stop() }
        let link = ThemeLink(manifest: Data(theme.utf8), configuration: Data(#"{"bar":{"picture":{"left":"lake.png"}}}"#.utf8))
        #expect(throws: ThemeLinkError.self) { try ThemeLinkCandidate(link: link, store: store) }
    }
}
