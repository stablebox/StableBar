import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
@testable import StableBar

@MainActor private func renderedSize(of view: some View, proposedHeight: CGFloat? = nil) throws -> CGSize {
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    if let proposedHeight { renderer.proposedSize = ProposedViewSize(width: nil, height: proposedHeight) }
    let image = try #require(renderer.cgImage)
    return CGSize(width: Double(image.width) / 2, height: Double(image.height) / 2)
}

@MainActor private func renderedPixels(of view: some View) throws -> (width: Int, height: Int, rgba: [UInt8]) {
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    let image = try #require(renderer.cgImage)
    let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                         bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let data = try #require(context.data)
    return (image.width, image.height, Array(UnsafeRawBufferPointer(start: data, count: image.width * image.height * 4)))
}

@Test @MainActor func networkDefaultLayoutUsesStackedNetworkRatesAndIsMuchNarrowerThanInline() throws {
    let output = ScriptOutput(
        text: "↓1.2 MiB/s ↑240 KiB/s",
        icon: "network",
        fields: ["downloadValue": "1.2", "downloadUnit": "M", "uploadValue": "240", "uploadUnit": "K", "connection": "wifi"],
        values: ["download": 1_258_291, "upload": 245_760]
    )
    for json in [#"{"id":"net","type":"network","position":"right"}"#,
                 #"{"id":"net","type":"provider","provider":"wan","position":"right"}"#] {
        let widget = try JSONDecoder().decode(WidgetConfiguration.self, from: Data(json.utf8))
        let label = widget.label(output: output, activeApp: nil, date: .now)
        let providerType = widget.providerName == "wan" ? "network" : nil
        let layout = try #require(widget.defaultLayout(label, output: output, appIcon: false, providerType: providerType))
        guard case let .row(children) = layout.content, children.count == 1, case .networkRates = children[0].content else {
            Issue.record("Expected default network layout to draw a single networkRates block")
            return
        }
        let script = ScriptWidget()
        try script.accept(output)
        let liveLayout = try #require(widget.defaultLayout(script: script, providerType: providerType))
        guard case let .row(liveChildren) = liveLayout.content, liveChildren.count == 1, case .networkRates = liveChildren[0].content else {
            Issue.record("Expected live default network layout to draw a single networkRates block")
            return
        }
        let context = BlockContext(fillsWidth: false, open: { _ in }, runAction: { _, _ in })
        let stacked = try renderedSize(of: PopupBlockView(block: layout, inheritedStyle: WidgetStyle(fontSize: 13), fields: label.fields, context: context))
        let inlineBlock = try WidgetLayoutChoice.networkInline.layout.decoded(PopupBlock.self)
        let inline = try renderedSize(of: PopupBlockView(block: inlineBlock, inheritedStyle: WidgetStyle(fontSize: 13), fields: label.fields, context: context))
        #expect(stacked.width < inline.width * 0.5, "Stacked (\(stacked.width)) should be under half of inline (\(inline.width))")
    }
}

@Test(arguments: [
    ("system", 13.0),
    ("Menlo", 11.0),
    ("Lucida Grande", 13.0),
    ("Georgia", 13.0)
]) @MainActor func networkRatesKeepsExactFixedWidthAndSingleLineHeightAcrossRatesOfflineAndMeasuring(font: (name: String, size: Double)) throws {
    let style = WidgetStyle(fontName: font.name, fontSize: font.size)
    let block = PopupBlock(content: .networkRates)
    let samples: [[String: String]] = [
        ["uploadValue": "0", "uploadUnit": "B", "downloadValue": "0", "downloadUnit": "B", "connection": "wifi"],
        ["uploadValue": "999", "uploadUnit": "B", "downloadValue": "1.0", "downloadUnit": "K", "connection": "wifi"],
        ["uploadValue": "240", "uploadUnit": "K", "downloadValue": "1.2", "downloadUnit": "M", "connection": "wifi"],
        ["uploadValue": "84", "uploadUnit": "M", "downloadValue": "999", "downloadUnit": "M", "connection": "ethernet"],
        ["uploadValue": "0", "uploadUnit": "B", "downloadValue": "0", "downloadUnit": "B", "connection": "offline"]
    ]
    let context = BlockContext(fillsWidth: false, open: { _ in }, runAction: { _, _ in })
    let measured = try renderedSize(of: PopupBlockView(block: block, inheritedStyle: style, fields: [:], context: context)
        .environment(\.measuringBarWidths, true))
    let lineHeight = try renderedSize(of: Text(" ").font(WidgetAppearance(style, defaults: WidgetStyle()).font)).height
    #expect(abs(measured.height - lineHeight) <= 1, "\(font.name) keeps single-line height")
    for fields in samples {
        let size = try renderedSize(of: PopupBlockView(block: block, inheritedStyle: style, fields: fields, context: context))
        #expect(size.width == measured.width, "\(font.name) width stayed \(measured.width) for \(fields), got \(size.width)")
        #expect(size.height == measured.height, "\(font.name) height stayed \(measured.height) for \(fields), got \(size.height)")
    }
}

@Test @MainActor func mirroredGraphDrawsBothHalvesAndNeverFallsBackToSamplesWhenMissing() throws {
    let block = try JSONDecoder().decode(PopupBlock.self, from: Data(#"""
    {"type":"graph","height":16,"source":"downloadActivity","mirrorSource":"uploadActivity","lineWidth":1.2,"style":{"width":28}}
    """#.utf8))
    let style = WidgetStyle(foreground: HexColor(0xffffffff), accent: HexColor(0x0088ffff))

    let withData = BlockContext(
        samples: [0.9, 0.9, 0.9, 0.9],
        series: ["downloadActivity": [0.2, 0.6, 0.8, 0.7], "uploadActivity": [0.1, 0.3, 0.4, 0.2]],
        fillsWidth: false, open: { _ in }, runAction: { _, _ in }
    )
    let missingWithSamples = BlockContext(samples: [0.9, 0.9, 0.9, 0.9], series: [:], fillsWidth: false, open: { _ in }, runAction: { _, _ in })
    let empty = BlockContext(samples: [], series: [:], fillsWidth: false, open: { _ in }, runAction: { _, _ in })

    let drawn = try renderedPixels(of: PopupBlockView(block: block, inheritedStyle: style, fields: [:], context: withData))
    let missing = try renderedPixels(of: PopupBlockView(block: block, inheritedStyle: style, fields: [:], context: missingWithSamples))
    let blank = try renderedPixels(of: PopupBlockView(block: block, inheritedStyle: style, fields: [:], context: empty))

    #expect(drawn.width == 56 && drawn.height == 32)
    #expect(missing.rgba == blank.rgba, "Missing mirrored series must not fall back to script.samples")
    #expect(drawn.rgba != blank.rgba, "Populated mirrored series must draw visibly")
}

@Test func networkLayoutChoicesRoundTripPreserveStyledRowsAndKeepCustomLayoutsCustom() throws {
    let choices = WidgetLayoutChoice.network
    #expect(choices.map(\.title) == ["Stacked", "Stacked with sparkline", "Sparkline only", "Inline"])
    #expect(WidgetLayoutChoice.current(nil, in: choices, tokens: [:]) == choices[0])

    for choice in choices {
        #expect(WidgetLayoutChoice.current(choice.layout, in: choices, tokens: [:]) == choice)
        if case var .object(styled) = choice.layout {
            styled["style"] = .object(["spacing": .number(4)])
            #expect(WidgetLayoutChoice.current(.object(styled), in: choices, tokens: [:]) == choice)

            var conditioned = styled
            conditioned["hideWhen"] = .object(["field": .string("connection"), "equals": .string("offline")])
            #expect(WidgetLayoutChoice.current(.object(conditioned), in: choices, tokens: [:]) == nil)
        }
    }

    let custom = try JSONDecoder().decode(ConfigurationValue.self, from: Data(#"""
    {"type":"row","children":[{"type":"field","field":"downloadRate"}]}
    """#.utf8))
    #expect(WidgetLayoutChoice.current(custom, in: choices, tokens: [:]) == nil)
}

@Test @MainActor func switchingNetworkDisplayPresetsInSettingsLeavesNoStalePropertiesAndSupportsUndo() throws {
    let fixture = try ThemeGalleryFixture(#"{"widgets":[{"id":"net","type":"network","position":"right"}],"profiles":[{"name":"fern","configuration":{}}]}"#)
    defer { fixture.close() }
    let store = try fixture.store()
    defer { store.stop() }
    let editor = ConfigurationEditor(store: store)
    let before = try fixture.document()

    for choice in WidgetLayoutChoice.network {
        editor.set(["layout": choice.layout], for: "net")
        try editor.history.flush()
        #expect(editor.error == nil)
        let saved = editor.properties(for: "net")["layout"]
        #expect(WidgetLayoutChoice.current(saved, in: WidgetLayoutChoice.network, tokens: [:]) == choice, "\(choice.title)")
    }
    for _ in WidgetLayoutChoice.network { editor.undo() }
    #expect(try fixture.document() == before)
}

@Test @MainActor func networkLiveLeavesSkipUnchangedOutputUpdatesAndMeasuringReadsNoSlices() async throws {
    let script = ScriptWidget()
    let first = ScriptOutput(
        text: "↓1.2 MiB/s ↑240 KiB/s",
        icon: "network",
        fields: ["interface": "en0", "downloadRate": "1.2 MiB/s", "uploadRate": "240 KiB/s",
                 "downloadValue": "1.2", "downloadUnit": "M", "uploadValue": "240", "uploadUnit": "K",
                 "connection": "wifi"],
        lists: ["interfaces": [["name": "en0", "downloadRate": "1.2 MiB/s", "uploadRate": "240 KiB/s"]]],
        values: ["download": 1_258_291, "upload": 245_760],
        series: ["downloadActivity": [0.6], "uploadActivity": [0.46]]
    )
    try script.accept(first)

    let rawOnlyChange = ScriptOutput(
        text: "↓1.2 MiB/s ↑240 KiB/s",
        icon: "network",
        fields: ["interface": "en0, en1", "downloadRate": "1.2 MiB/s", "uploadRate": "240 KiB/s",
                 "downloadValue": "1.2", "downloadUnit": "M", "uploadValue": "240", "uploadUnit": "K",
                 "connection": "wifi"],
        lists: ["interfaces": [["name": "en0", "downloadRate": "1.2 MiB/s", "uploadRate": "240 KiB/s"],
                               ["name": "en1", "downloadRate": "0 B/s", "uploadRate": "0 B/s"]]],
        values: ["download": 1_260_100, "upload": 246_010],
        series: ["downloadActivity": [0.6, 0.61], "uploadActivity": [0.46, 0.47]]
    )

    try await confirmation("Compact rate fields stay quiet when only raw values, interfaces and series change", expectedCount: 0) { changed in
        withObservationTracking {
            _ = script.field("downloadValue")
            _ = script.field("downloadUnit")
            _ = script.field("uploadValue")
            _ = script.field("uploadUnit")
            _ = script.field("connection")
        } onChange: { changed() }
        try script.accept(rawOnlyChange)
    }

    let layout = try WidgetLayoutChoice.networkSparklineAndStacked.layout.decoded(PopupBlock.self)
    let needs = layout.dataNeeds(liveLeaves: true)
    #expect(needs.fields.isEmpty && needs.values.isEmpty && needs.series.isEmpty && !needs.readsSamples && !needs.readsAll)
}

@Test func barLinkCarriesNetworkWidgetWithStackedAndSparklineLayouts() throws {
    let widget: [String: ConfigurationValue] = [
        "id": .string("network"),
        "type": .string("network"),
        "position": .string("right"),
        "details": .bool(true),
        "layout": WidgetLayoutChoice.networkSparklineAndStacked.layout
    ]
    let carried = try #require(BarLink.carried(widget))
    #expect(carried["layout"] == WidgetLayoutChoice.networkSparklineAndStacked.layout)
    let decoded = try ConfigurationValue.object(carried).decoded(WidgetConfiguration.self)
    #expect(decoded.layout != nil)
}

@Test @MainActor func networkAccessibilityValueReportsOfflineOnlyForOfflineNetworkWidgets() {
    #expect(scriptAccessibilityValue(isNetwork: true, connection: "offline", text: "↓0 B/s ↑0 B/s", fallback: "") == "Offline")
    #expect(scriptAccessibilityValue(isNetwork: true, connection: "wifi", text: "↓1.2 MiB/s ↑240 KiB/s", fallback: "") == "↓1.2 MiB/s ↑240 KiB/s")
    #expect(scriptAccessibilityValue(isNetwork: true, connection: nil, text: "↓0 B/s ↑0 B/s", fallback: "") == "↓0 B/s ↑0 B/s")
    #expect(scriptAccessibilityValue(isNetwork: false, connection: "offline", text: "Idle", fallback: "") == "Idle")
    #expect(NetworkRatesView.accessibilitySummary(uploadValue: "240", uploadUnit: "K",
                                                  downloadValue: "1.2", downloadUnit: "M", offline: false) == "Upload 240 K, download 1.2 M")
    #expect(NetworkRatesView.accessibilitySummary(uploadValue: "0", uploadUnit: "B",
                                                  downloadValue: "0", downloadUnit: "B", offline: true) == "Offline")
    #expect(NetworkRatesView.accessibilitySummary(uploadValue: "", uploadUnit: "",
                                                  downloadValue: "", downloadUnit: "", offline: false) == "Upload —, download —")
}

@Test @MainActor func networkRatesHonorsConfiguredFontWeightInSystemFont() throws {
    let block = PopupBlock(content: .networkRates)
    let fields = ["uploadValue": "240", "uploadUnit": "K", "downloadValue": "1.2", "downloadUnit": "M", "connection": "wifi"]
    let context = BlockContext(fillsWidth: false, open: { _ in }, runAction: { _, _ in })
    let regular = try renderedPixels(of: PopupBlockView(block: block, inheritedStyle: WidgetStyle(foreground: HexColor(0xffffffff), fontSize: 13, fontWeight: "regular"), fields: fields, context: context))
    let bold = try renderedPixels(of: PopupBlockView(block: block, inheritedStyle: WidgetStyle(foreground: HexColor(0xffffffff), fontSize: 13, fontWeight: "bold"), fields: fields, context: context))
    #expect(regular.rgba != bold.rgba, "Configured fontWeight must affect networkRates in the system font")
}

@Test(arguments: [NetworkUnits.bytes, .bits]) func networkRatesDimBelowTheGraphsFloorInBothUnits(units: NetworkUnits) {
    func idle(_ bytes: Double) -> Bool {
        let rate = units.compactRate(bytes)
        return NetworkRatesView.isIdle(value: rate.value, unit: rate.unit)
    }
    for quiet in [0, 100, 125, 500, 990] {
        #expect(idle(Double(quiet)), "\(quiet) B/s is under the floor")
        #expect(NativeMetrics.networkActivity(Double(quiet)) == 0)
    }
    for busy in [1100, 5 * 1024, 240 * 1024, 5 * 1024 * 1024] {
        #expect(!idle(Double(busy)), "\(busy) B/s is over the floor")
        #expect(NativeMetrics.networkActivity(Double(busy)) > 0)
    }
}

@Test(arguments: [
    #"{"type":"field","field":"text","transition":"roll"}"#,
    #"{"type":"field","field":"text","scrollSpeed":30,"style":{"maxWidth":120}}"#,
    #"{"type":"row","hideWhen":{"field":"connection","equals":"offline"},"children":[{"type":"field","field":"downloadRate"}]}"#
]) @MainActor func choosingANetworkDisplayReplacesACustomLayout(custom: String) throws {
    let fixture = try ThemeGalleryFixture(#"{"widgets":[{"id":"net","type":"network","position":"right","layout":\#(custom)}],"profiles":[{"name":"fern","configuration":{}}]}"#)
    defer { fixture.close() }
    let store = try fixture.store()
    defer { store.stop() }
    let editor = ConfigurationEditor(store: store)
    let before = try fixture.document()

    for choice in WidgetLayoutChoice.network {
        editor.setDisplay(choice, for: "net")
        try editor.history.flush()
        #expect(editor.error == nil, "\(choice.title)")
        #expect(WidgetLayoutChoice.current(editor.properties(for: "net")["layout"], in: WidgetLayoutChoice.network, tokens: [:]) == choice,
                "\(choice.title)")
        #expect(store.configuration?.widgets.first { $0.id == "net" }?.layout?.transition == nil)
        editor.undo()
        try editor.history.flush()
        #expect(try fixture.document() == before)
    }
}

@Test @MainActor func voiceOverObservesOnlyTheValuesItReads() async throws {
    let script = ScriptWidget()
    try script.accept(ScriptOutput(text: "Ready", value: 0.25, fields: ["connection": "wifi"]))
    try await confirmation("A widget with text ignores its value and connection", expectedCount: 0) { changed in
        withObservationTracking {
            _ = scriptAccessibilityValue(isNetwork: false, connection: script.field("connection"), text: script.text, fallback: script.valuePercent)
        } onChange: { changed() }
        try script.accept(ScriptOutput(text: "Ready", value: 0.5, fields: ["connection": "offline"]))
    }
}
