import AppKit
import Foundation
import SwiftUI
import Testing
@testable import StableBar

@Test func cpuDotBandsFollowNormalOrange85To95AndRed96To100Thresholds() {
    let cases: [(Int, SystemHaloGlyph.Band, Int)] = [
        (0, .normal, 0), (4, .normal, 0),
        (5, .normal, 1), (21, .normal, 1),
        (22, .normal, 2), (42, .normal, 2),
        (43, .normal, 3), (63, .normal, 3),
        (64, .normal, 4), (84, .normal, 4),
        (85, .orange, 1), (87, .orange, 1),
        (88, .orange, 2), (90, .orange, 2),
        (91, .orange, 3), (93, .orange, 3),
        (94, .orange, 4), (95, .orange, 4),
        (96, .red, 1),
        (97, .red, 2),
        (98, .red, 3),
        (99, .red, 4), (100, .red, 4),
    ]
    for (percent, band, count) in cases {
        let dots = SystemHaloGlyph.cpuDots(for: percent)
        #expect(dots == SystemHaloGlyph.CPUDots(band: band, count: count), "CPU \(percent)%")
    }
    #expect(SystemHaloGlyph.wingBand(for: 84) == .normal)
    #expect(SystemHaloGlyph.wingBand(for: 85) == .orange)
    #expect(SystemHaloGlyph.wingBand(for: 95) == .orange)
    #expect(SystemHaloGlyph.wingBand(for: 96) == .red)
    #expect(SystemHaloGlyph.wingBand(for: 100) == .red)
}

@Test func headlineTracksCPUWhileCalmAndSpotlightsStrainedDiskOrMemory() {
    #expect(SystemHaloGlyph.headline(disk: 62, cpu: 42, memory: 58) == .init(channel: .cpu, percent: 42))
    #expect(SystemHaloGlyph.headline(disk: 84, cpu: 12, memory: 84) == .init(channel: .cpu, percent: 12))
    #expect(SystemHaloGlyph.headline(disk: 62, cpu: 91, memory: 58) == .init(channel: .cpu, percent: 91))
    #expect(SystemHaloGlyph.headline(disk: 62, cpu: 34, memory: 97) == .init(channel: .memory, percent: 97))
    #expect(SystemHaloGlyph.headline(disk: 97, cpu: 18, memory: 52) == .init(channel: .disk, percent: 97))
    #expect(SystemHaloGlyph.headline(disk: 90, cpu: 88, memory: 94) == .init(channel: .memory, percent: 94))
    #expect(SystemHaloGlyph.headline(disk: 95, cpu: 88, memory: 95) == .init(channel: .disk, percent: 95))
    #expect(SystemHaloGlyph.headline(disk: 91, cpu: 91, memory: 91) == .init(channel: .cpu, percent: 91))
}

@Test func systemHaloBlocksDecodeDefaultsCustomSourcesTextureAndRejectUnsupportedOptions() throws {
    let defaultBlock = try JSONDecoder().decode(PopupBlock.self, from: Data(#"{"type":"systemHalo"}"#.utf8))
    guard case let .systemHalo(cpu, disk, memory, textured) = defaultBlock.content else {
        Issue.record("Expected systemHalo block"); return
    }
    #expect(cpu == "cpu" && disk == "disk" && memory == "memory" && !textured)

    let custom = try JSONDecoder().decode(PopupBlock.self, from: Data(#"""
    {"type":"systemHalo","source":"sys.cpu","leftSource":"storage.disk","rightSource":"sys.memory","texture":true}
    """#.utf8))
    guard case let .systemHalo(c2, d2, m2, t2) = custom.content else {
        Issue.record("Expected custom systemHalo block"); return
    }
    #expect(c2 == "sys.cpu" && d2 == "storage.disk" && m2 == "sys.memory" && t2)

    let url = FileManager.default.temporaryDirectory.appending(path: "halo.json")
    var loader = ConfigurationLoader()
    for bad in [
        #"{"widgets":[{"id":"sys","type":"system","position":"right","layout":{"type":"systemHalo","transition":"fade"}}]}"#,
        #"{"widgets":[{"id":"sys","type":"system","position":"right","layout":{"type":"systemHalo","wrap":true}}]}"#,
        #"{"widgets":[{"id":"sys","type":"system","position":"right","layout":{"type":"systemHalo","shimmer":true}}]}"#,
    ] {
        #expect(throws: (any Error).self) { try loader.load(url, data: Data(bad.utf8)) }
    }
}

@Test func barLinksCarrySystemHaloLayouts() throws {
    let widget = try JSONDecoder().decode([String: ConfigurationValue].self, from: Data(#"""
    {"id":"sys","type":"system","position":"right","details":true,
     "layout":{"type":"row","children":[{"type":"systemHalo","texture":true}]}}
    """#.utf8))
    let carried = try #require(BarLink.carried(widget))
    #expect(carried["layout"] == widget["layout"])
}

@Test func nativeSystemMetricsIncludeStartupDiskUsage() async throws {
    let metrics = NativeMetrics()
    let provider = try ConfigurationValue.object(["type": .string("system")]).decoded(ProviderConfiguration.self)
    let output = try await BlockingWork.run { try metrics.system(provider) }
    let disk = try #require(output.values?["disk"])
    #expect((0...1).contains(disk))
    #expect(output.fields?["disk"] == String(Int((disk * 100).rounded())))
}

@Test func systemHaloDisplayIsOfferedOnlyForSystemAndRoundTripsTexture() throws {
    #expect(WidgetMetricDisplay.choices(for: "cpu").contains(.halo))
    #expect(WidgetMetricDisplay.choices(for: "memory").contains(.halo))
    #expect(!WidgetMetricDisplay.choices(for: "percent").contains(.halo))
    #expect(!WidgetMetricDisplay.choices(for: "volume").contains(.halo))
    #expect(!WidgetMetricDisplay.choices(for: "disk").contains(.halo))

    let clean = WidgetMetricDisplay.haloLayout(textured: false)
    let textured = WidgetMetricDisplay.haloLayout(textured: true)
    #expect(WidgetMetricDisplay.current(clean, sources: ["cpu"]) == .halo)
    #expect(WidgetMetricDisplay.current(textured, sources: ["cpu"]) == .halo)
    #expect(!WidgetMetricDisplay.haloTextured(clean))
    #expect(WidgetMetricDisplay.haloTextured(textured))

    // Custom source overrides stay marked custom so Settings doesn't overwrite them.
    let customSource: ConfigurationValue = .object([
        "type": .string("row"),
        "children": .array([.object(["type": .string("systemHalo"), "leftSource": .string("storage.disk")])])
    ])
    #expect(WidgetMetricDisplay.current(customSource, sources: ["cpu"]) == .custom)
}

@Test @MainActor func systemHaloSettingsEditsSupportTextureToggleProfileAndCleanSwitchAway() throws {
    let fixture = try ThemeGalleryFixture(#"{"widgets":[{"id":"sys","type":"system","position":"right","details":true}],"profiles":[{"name":"work","configuration":{}}]}"#)
    defer { fixture.close() }
    let store = try fixture.store()
    defer { store.stop() }
    let editor = ConfigurationEditor(store: store)
    editor.editBar(for: "work")
    let before = try fixture.document()

    editor.set(["layout": WidgetMetricDisplay.haloLayout(textured: false)], for: "sys")
    try editor.history.flush()
    #expect(editor.error == nil)
    #expect(WidgetMetricDisplay.current(editor.properties(for: "sys")["layout"], sources: ["cpu"]) == .halo)
    #expect(!WidgetMetricDisplay.haloTextured(editor.properties(for: "sys")["layout"]))

    editor.set(["layout": WidgetMetricDisplay.haloLayout(textured: true)], for: "sys")
    try editor.history.flush()
    #expect(editor.error == nil)
    #expect(WidgetMetricDisplay.haloTextured(editor.properties(for: "sys")["layout"]))

    // Switching back to the default graph leaves no stale halo keys behind.
    editor.set(["layout": try #require(WidgetMetricDisplay.graph.layout(for: ["cpu"]))], for: "sys")
    try editor.history.flush()
    #expect(editor.error == nil)
    #expect(WidgetMetricDisplay.current(editor.properties(for: "sys")["layout"], sources: ["cpu"]) == .graph)

    editor.undo()
    editor.undo()
    editor.undo()
    #expect(try fixture.document() == before)
}

@Test func systemHaloKeepsForegroundCleanOnCPUMemoryWarningsAndWarnsOnlyOnHeat() throws {
    let configuration = try ConfigurationValue.object([
        "providers": .object(["system": .object(["type": .string("system")])]),
        "widgets": .array([.object([
            "id": .string("sys"), "type": .string("system"), "position": .string("right"),
            "details": .bool(true), "layout": WidgetMetricDisplay.haloLayout(textured: false)
        ])])
    ]).decoded(Configuration.self)
    let widget = configuration.widgets[0]
    let layout = try #require(widget.layout)
    let high = ScriptOutput(text: "95%", icon: "cpu", fields: ["pressure": "normal", "thermal": "nominal"],
                            values: ["cpu": 0.95, "memory": 0.95, "disk": 0.5])
    let states = widgetDataStates(high, widget: widget, providers: configuration.providers)
    #expect(states.widget == nil)
    #expect(StyleStates(data: states.widget, parts: states.parts).scoped(to: layout).data == nil)

    var hot = high
    hot.fields!["thermal"] = "serious"
    let hotStates = widgetDataStates(hot, widget: widget, providers: configuration.providers)
    #expect(hotStates.widget == "warning")
}

/// Renders `glyph` at 2× in sRGB and returns its RGBA pixels.
@MainActor private func haloPixels(_ glyph: SystemHaloGlyph, foreground: Color = .white,
                                   scheme: ColorScheme = .dark) throws -> [(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8)] {
    let renderer = ImageRenderer(content: glyph.foregroundStyle(foreground).environment(\.colorScheme, scheme))
    renderer.scale = 2
    let image = try #require(renderer.cgImage)
    let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                         bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let bytes = UnsafeRawBufferPointer(start: try #require(context.data), count: image.width * image.height * 4)
    return stride(from: 0, to: bytes.count, by: 4).map { (bytes[$0], bytes[$0 + 1], bytes[$0 + 2], bytes[$0 + 3]) }
}

@Test @MainActor func systemHaloGlyphDrawsBandsTextureAndEmblemsCorrectly() throws {
    func green(_ pixels: [(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8)]) -> Int {
        pixels.filter { $0.alpha > 200 && $0.green > 170 && $0.red < 90 && $0.blue < 120 }.count
    }
    func orange(_ pixels: [(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8)]) -> Int {
        pixels.filter { $0.alpha > 200 && $0.red > 200 && (110...200).contains($0.green) && $0.blue < 60 }.count
    }
    func red(_ pixels: [(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8)]) -> Int {
        pixels.filter { $0.alpha > 200 && $0.red > 200 && $0.green < 95 && $0.blue < 90 }.count
    }

    let calmClean = try haloPixels(SystemHaloGlyph(cpu: 42, disk: 62, memory: 58, textured: false, diameter: 32))
    let calmTextured = try haloPixels(SystemHaloGlyph(cpu: 42, disk: 62, memory: 58, textured: true, diameter: 32))
    #expect(green(calmClean) > 0 && orange(calmClean) == 0 && red(calmClean) == 0)
    #expect(calmClean.count == calmTextured.count)
    // Calm state stays smooth even when the opt-in hatch texture is enabled.
    #expect(zip(calmClean, calmTextured).allSatisfy { $0 == $1 })

    let warnClean = try haloPixels(SystemHaloGlyph(cpu: 91, disk: 62, memory: 89, textured: false, diameter: 32))
    let warnTextured = try haloPixels(SystemHaloGlyph(cpu: 91, disk: 62, memory: 89, textured: true, diameter: 32))
    #expect(orange(warnClean) > 0 && red(warnClean) == 0)
    #expect(warnClean.count == warnTextured.count)
    #expect(orange(warnTextured) < orange(warnClean), "Opt-in /// cutout stripes remove orange fill along diagonal slashes")

    let critClean = try haloPixels(SystemHaloGlyph(cpu: 97, disk: 97, memory: 58, textured: false, diameter: 32))
    let critTextured = try haloPixels(SystemHaloGlyph(cpu: 97, disk: 97, memory: 58, textured: true, diameter: 32))
    #expect(red(critClean) > 0)
    #expect(critClean.count == critTextured.count)
    #expect(red(critTextured) < red(critClean), "Opt-in bright white cross-hatch overlays the red fill")

    // Different strained channels draw distinct center emblems and wing colors.
    let memStrain = try haloPixels(SystemHaloGlyph(cpu: 34, disk: 62, memory: 97, textured: false, diameter: 32))
    let diskStrain = try haloPixels(SystemHaloGlyph(cpu: 34, disk: 97, memory: 62, textured: false, diameter: 32))
    #expect(!zip(memStrain, diskStrain).allSatisfy { $0 == $1 })

    // Accessibility label reflects all three channels and high/critical cues.
    let labeled = SystemHaloGlyph(cpu: 97, disk: 62, memory: 89, textured: true, diameter: 22)
    #expect(labeled.accessibilityLabel == "System status, CPU 97 percent critical, Memory 89 percent high, Disk 62 percent")
    #expect(SystemHaloGlyph(cpuFraction: .nan, diskFraction: -0.5, memoryFraction: 1.5).accessibilityLabel
            == "System status, CPU 0 percent, Memory 100 percent critical, Disk 0 percent")
}

@Test @MainActor func systemHaloPaletteFollowsResolvedForegroundPolarityAcrossColorSchemes() throws {
    let darkInk = Color(.sRGB, red: 0.08, green: 0.09, blue: 0.10, opacity: 1)

    let darkBarDarkMode = try haloPixels(
        SystemHaloGlyph(cpu: 91, disk: 97, memory: 58, textured: false, diameter: 32, foreground: .white),
        foreground: .white, scheme: .dark
    )
    let darkBarLightMode = try haloPixels(
        SystemHaloGlyph(cpu: 91, disk: 97, memory: 58, textured: false, diameter: 32, foreground: .white),
        foreground: .white, scheme: .light
    )
    #expect(zip(darkBarDarkMode, darkBarLightMode).allSatisfy { $0 == $1 },
            "A dark bar in light mode keeps the bright dark-surface palette")

    let lightBarLightMode = try haloPixels(
        SystemHaloGlyph(cpu: 91, disk: 97, memory: 58, textured: false, diameter: 32, foreground: darkInk),
        foreground: darkInk, scheme: .light
    )
    let lightBarDarkMode = try haloPixels(
        SystemHaloGlyph(cpu: 91, disk: 97, memory: 58, textured: false, diameter: 32, foreground: darkInk),
        foreground: darkInk, scheme: .dark
    )
    #expect(zip(lightBarLightMode, lightBarDarkMode).allSatisfy { $0 == $1 },
            "A light bar in dark mode uses the darker light-surface palette")
    #expect(!zip(darkBarDarkMode, lightBarLightMode).allSatisfy { $0 == $1 })
}

@Test @MainActor func systemHaloWidgetAccessibilitySpeaksAllThreeChannels() throws {
    let json = #"""
    {"providers":{"system":{"type":"system"}},
     "widgets":[{"id":"sys","type":"system","position":"right","details":true,
                 "layout":{"type":"row","children":[{"type":"systemHalo"}]}}]}
    """#
    let config = try JSONDecoder().decode(Configuration.self, from: Data(json.utf8))
    let store = BarStore(configurationURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    store.configuration = config
    let script = ScriptWidget()
    store.widgetScripts.scripts = ["sys": script]
    store.barPresentation.preparePresentations()
    defer { store.stop() }

    try script.accept(ScriptOutput(
        text: "18%", icon: "cpu", value: 0.18,
        fields: ["cpu": "18", "memory": "58", "disk": "97"],
        values: ["cpu": 0.18, "memory": 0.58, "disk": 0.97]
    ))

    let widget = try #require(config.widgets.first)
    let tile = WidgetView(widget: widget, defaults: config.defaults, popupDefaults: config.popupDefaults, store: store,
                          monitor: 1, defaultAnimation: WidgetAnimation(), defaultTransition: .numeric)
    let expected = "System status, CPU 18 percent, Memory 58 percent, Disk 97 percent critical"
    #expect(tile.accessibilityValue(date: .now) == expected)

    let sources = try #require(widget.layout?.systemHaloSources)
    #expect(systemHaloAccessibilityValue(sources, script: script, temporaryFields: nil) == expected)
    // Temporary field overrides work too when a channel has no numeric value entry.
    #expect(systemHaloAccessibilityValue((cpu: "customCPU", disk: "disk", memory: "memory"), script: script,
                                         temporaryFields: ["customCPU": "0.89"])
            == "System status, CPU 89 percent high, Memory 58 percent, Disk 97 percent critical")
}
