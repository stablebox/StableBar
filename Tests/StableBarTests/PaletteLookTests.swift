import AppKit
import Foundation
import Testing
@testable import StableBar

@Test @MainActor func thePaletteWearsTheThemesPopupStyle() throws {
    let configuration = try JSONDecoder().decode(Configuration.self, from: Data(#"""
    {"bar":{"appearance":"dark"},
     "defaults":{"accent":"#112233","fontName":"Menlo","cornerRadius":8},
     "popupDefaults":{"background":"#445566","borderColor":"#778899","borderWidth":2,"cornerRadius":4},
     "widgets":[]}
    """#.utf8))
    let look = PaletteLook(configuration, on: .laptop)
    #expect(look.style.accent == HexColor(0x112233ff), "The bar's accent reaches the palette as it reaches popups")
    #expect(look.style.fontName == "Menlo")
    #expect(look.style.background == .color(HexColor(0x445566ff)))
    #expect(look.cornerRadius == 4, "popupDefaults wins over the bar widgets' defaults")
    #expect(look.border?.width == 2)
    #expect(look.windowAppearance?.name == .darkAqua)
}

@Test @MainActor func aThemeWithoutAPopupStyleKeepsThePalettesOwnCard() throws {
    let configuration = try JSONDecoder().decode(Configuration.self, from: Data(#"{"widgets":[]}"#.utf8))
    let look = PaletteLook(configuration, on: .laptop)
    #expect(look.style.background == nil, "No background falls back to the popup material")
    #expect(look.border == nil, "No border keeps the card's lit edge")
    #expect(look.windowAppearance == nil, "The palette follows the system's light or dark mode")
}

@Test @MainActor func thePaletteTakesTheBarModesPopupStyle() throws {
    let configuration = try JSONDecoder().decode(Configuration.self, from: Data(#"""
    {"popupDefaults":{"accent":"#112233","states":{"mode":{"accent":"#aa0000"}}},"widgets":[]}
    """#.utf8))
    #expect(PaletteLook(configuration, on: .laptop).style.accent == HexColor(0x112233ff))
    #expect(PaletteLook(configuration, on: .laptop, mode: ModePresentation(mode: "resize")).style.accent == HexColor(0xaa0000ff))
}

@Test @MainActor func aThemeBorderWithNoWidthKeepsThePalettesLitEdge() throws {
    let configuration = try JSONDecoder().decode(Configuration.self, from: Data(#"""
    {"popupDefaults":{"borderColor":"#778899","borderWidth":0},"widgets":[]}
    """#.utf8))
    #expect(PaletteLook(configuration, on: .laptop).border == nil)
}
