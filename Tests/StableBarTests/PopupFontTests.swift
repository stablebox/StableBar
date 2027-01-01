import SwiftUI
import Testing
@testable import StableBar

@Suite struct PopupFontTests {
    @Test func aBuiltInPopupsTextTakesTheStylesFontAtItsOwnSize() throws {
        let set = WidgetAppearance(WidgetStyle(fontName: "Helvetica", fontSize: 20), defaults: WidgetStyle())
        let bold = try #require(WidgetFont.installed(name: "Helvetica", size: 11, weight: "bold"))
        #expect(set.font(size: 11, weight: .bold, design: .rounded) == Font(bold))
        #expect(bold.fontName == "Helvetica-Bold")
        #expect(set.withSystemFont.font(size: 11, weight: .bold) == .system(size: 11, weight: .bold, design: .default))
        let unset = WidgetAppearance(WidgetStyle(), defaults: WidgetStyle())
        #expect(unset.font(size: 34, weight: .medium, design: .rounded) == .system(size: 34, weight: .medium, design: .rounded))
    }

    @Test @MainActor func aBuiltInPopupGrowsForAWideFont() {
        let popup = EssentialsPopup.clock.popup(timeZone: nil)
        #expect(popup.width(in: WidgetStyle()) == 320)
        #expect(popup.width(in: WidgetStyle(fontName: "DIN Alternate")) == 320, "a narrow font leaves room")
        #expect((340...416).contains(popup.width(in: WidgetStyle(fontName: "Menlo"))))
        #expect(PopupConfiguration(style: WidgetStyle(width: 320), layout: PopupBlock(content: .text("A"))).width(in: WidgetStyle(fontName: "Menlo")) == 320)
    }
    @Test @MainActor func everyDrawingOfABuiltInPopupIsAsWideAsThePopup() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(#"{"defaults":{"fontName":"Menlo"},"widgets":[{"id":"clock","type":"clock","position":"right"}]}"#.utf8).write(to: url)
        let store = BarStore(configurationURL: url)
        defer { store.stop() }
        store.configurationStore.reloadConfiguration()
        let configuration = try #require(store.configuration)
        let popup = EssentialsPopup.clock.popup(timeZone: nil)
        let width = popup.width(in: WidgetStyle(fontName: "Menlo"))
        #expect(width > 320)
        #expect(NSHostingView(rootView: ThemeSampleBar(look: configuration).popup(.clock).fixedSize()).fittingSize.width == width)
        let opened = OpenedPopup(popup: popup, widget: configuration.widgets[0], store: store)
        #expect(NSHostingView(rootView: opened).fittingSize.width == width)
    }
}
