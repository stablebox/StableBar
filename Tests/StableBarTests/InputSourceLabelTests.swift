import AppKit
import Foundation
import Testing
@testable import StableBar

/// A square image, 4 × 4 by default, transparent where `draw` doesn't paint.
private func image(side: Double = 4, _ draw: @escaping (NSRect) -> Void) -> NSImage {
    NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
        draw(rect)
        return true
    }
}

@Test func inputSourceProvidersReadTheirLabel() throws {
    func provider(_ json: String) throws -> ProviderConfiguration {
        try JSONDecoder().decode(ProviderConfiguration.self, from: Data(json.utf8))
    }
    #expect(try provider(#"{"type":"inputSource"}"#).label == .language)
    #expect(try provider(#"{"type":"inputSource","label":"icon"}"#).label == .icon)
    #expect(ProviderConfiguration(type: "inputSource").label == .language)
    #expect(throws: DecodingError.self) { try provider(#"{"type":"inputSource","label":"flag"}"#) }
}

@Test func inputSourceTextNamesTheSourceOnlyWhenItsIconShows() {
    func text(_ language: String, _ name: String, image: String = "", label: InputSourceLabel) -> String {
        InputSourceMonitor.text(language: language, name: name, image: image, label: label)
    }
    #expect(text("ja", "Hiragana", image: "/Hiragana.tiff", label: .icon) == "Hiragana")
    #expect(text("ja", "Hiragana", image: "/Hiragana.tiff", label: .language) == "JA")
    #expect(text("fr", "Swiss French", label: .icon) == "FR")
    #expect(text("zh-Hans", "Pinyin – Simplified", label: .language) == "ZH")
    #expect(text("", "Unicode Hex Input", label: .icon) == "Unicode Hex Input")
}

@Test func inputSourceIconsAreFilesThatLoadTryingOtherExtensions() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let tiff = try #require(image { NSColor.black.setFill(); $0.insetBy(dx: 1, dy: 1).fill() }.tiffRepresentation)
    try tiff.write(to: folder.appending(path: "Hiragana.tiff"))
    try tiff.write(to: folder.appending(path: "2SetKorean.tiff"))
    try Data().write(to: folder.appending(path: "Empty.tiff"))
    let jpeg = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .jpeg, properties: [:]))
    try jpeg.write(to: folder.appending(path: "Mode.jpg"))

    #expect(InputSourceMonitor.iconPath(declared: nil) == "")
    #expect(InputSourceMonitor.iconPath(declared: folder.appending(path: "Hiragana.tiff")) == folder.appending(path: "Hiragana.tiff").path)
    #expect(InputSourceMonitor.iconPath(declared: folder.appending(path: "2SetKorean.png")) == folder.appending(path: "2SetKorean.tiff").path)
    #expect(InputSourceMonitor.iconPath(declared: folder.appending(path: "Mode.png")) == folder.appending(path: "Mode.jpg").path)
    #expect(InputSourceMonitor.iconPath(declared: folder.appending(path: "Empty.tiff")) == "")
    #expect(InputSourceMonitor.iconPath(declared: folder.appending(path: "Missing.png")) == "")
}

@Test func inputSourceWidgetsDrawTheInputMenuIconOrElseTheirLanguage() throws {
    let widget = try JSONDecoder().decode(WidgetConfiguration.self, from: Data(#"{"id":"keys","type":"inputSource","position":"right"}"#.utf8))
    let cases = [("icon", "/Hiragana.tiff", true), ("icon", "", false), ("language", "/Hiragana.tiff", false)]
    for (label, image, drawsIcon) in cases {
        let output = try JSONDecoder().decode(ScriptOutput.self, from: Data(
            #"{"text":"JA","icon":"keyboard","fields":{"label":"\#(label)","image":"\#(image)"}}"#.utf8))
        let layout = try #require(widget.defaultLayout(widget.label(output: output, activeApp: nil, date: .now), output: output, appIcon: false))
        guard case let .row(children) = layout.content else {
            Issue.record("\(label) \(image) draws a row")
            continue
        }
        var source: String?
        if children.count == 1, case let .inputSourceIcon(field) = children[0].content { source = field }
        #expect((source != nil) == drawsIcon, "\(label) \(image)")
        if let source { #expect(source == "image") }
    }
}

@Test @MainActor func inputSourceIconsAreTintedOnlyWhenTheyAreMasks() {
    let glyph = image { NSColor.black.setFill(); $0.insetBy(dx: 1, dy: 1).fill() }
    let faintGray = image { NSColor(white: 0.5, alpha: 0.5).setFill(); $0.fill() }
    let faintWhiteGlyph = image { NSColor(white: 1, alpha: 0.1).setFill(); $0.insetBy(dx: 1, dy: 1).fill() }
    let faintBlackOnWhite = image { rect in
        NSColor(white: 1, alpha: 0.2).setFill()
        rect.fill()
        NSColor(white: 0, alpha: 0.2).setFill()
        rect.insetBy(dx: 1, dy: 1).fill()
    }
    let opaque = image { NSColor.black.setFill(); $0.fill() }
    let blackOnWhite = image { rect in
        NSColor.white.setFill()
        rect.fill()
        NSColor.black.setFill()
        rect.insetBy(dx: 1, dy: 1).fill()
    }
    let badgeWithGlyph = image { rect in
        NSColor.white.setFill()
        rect.insetBy(dx: 0.5, dy: 0.5).fill()
        NSColor.black.setFill()
        rect.insetBy(dx: 1.5, dy: 1.5).fill()
    }
    let red = image { NSColor.systemRed.setFill(); $0.insetBy(dx: 1, dy: 1).fill() }
    let faintAccent = image { rect in
        NSColor.black.setFill()
        rect.insetBy(dx: 1, dy: 1).fill()
        NSColor(red: 1, green: 0, blue: 0, alpha: 0.02).setFill()
        NSRect(x: 0, y: 0, width: 1, height: 1).fill()
    }
    #expect(InputSourceImages.isMask(glyph))
    #expect(InputSourceImages.isMask(faintGray))
    #expect(InputSourceImages.isMask(faintWhiteGlyph))
    #expect(!InputSourceImages.isMask(faintBlackOnWhite))
    #expect(!InputSourceImages.isMask(opaque))
    #expect(!InputSourceImages.isMask(blackOnWhite))
    #expect(!InputSourceImages.isMask(badgeWithGlyph))
    #expect(!InputSourceImages.isMask(red))
    #expect(!InputSourceImages.isMask(faintAccent))
}

@Test @MainActor func largeInputSourceIconsAreJudgedAtSymbolSize() {
    #expect(InputSourceImages.maskSize(width: 32, height: 32) == (32, 32))
    #expect(InputSourceImages.maskSize(width: 64, height: 64) == (64, 64))
    #expect(InputSourceImages.maskSize(width: 4096, height: 4096) == (64, 64))
    #expect(InputSourceImages.maskSize(width: 2048, height: 512) == (64, 16))
    #expect(InputSourceImages.maskSize(width: 1, height: 4096) == (1, 64))

    let glyph = image(side: 1024) { NSColor(white: 0.2, alpha: 1).setFill(); $0.insetBy(dx: 256, dy: 256).fill() }
    let red = image(side: 1024) { NSColor.systemRed.setFill(); $0.insetBy(dx: 256, dy: 256).fill() }
    let thinRedStroke = image(side: 1024) { rect in
        NSColor.black.setFill()
        rect.insetBy(dx: 256, dy: 256).fill()
        NSColor.systemRed.setFill()
        NSRect(x: 100, y: 0, width: 4, height: 1024).fill()
    }
    let blackOnWhite = image(side: 1024) { rect in
        NSColor.white.setFill()
        rect.fill()
        NSColor.black.setFill()
        rect.insetBy(dx: 256, dy: 256).fill()
    }
    #expect(InputSourceImages.isMask(glyph))
    #expect(!InputSourceImages.isMask(red))
    #expect(!InputSourceImages.isMask(thinRedStroke))
    #expect(!InputSourceImages.isMask(blackOnWhite))
}
