import Foundation
import Testing
@testable import StableBar

@Suite struct BarHoverRevealTests {
    private let monitor = BarHoverStateMachine.Target(
        id: 2, screen: CGRect(x: -1440, y: 200, width: 1440, height: 900),
        bar: CGRect(x: -1440, y: 1060, width: 1440, height: 32), opensUpward: false)

    @Test func onlyTheSelectedScreenRevealsAtItsOwnEdgeAndStaysOpenAcrossTheOffset() {
        var state = BarHoverStateMachine()
        let registered = state.sample(CGPoint(x: 300, y: 1099), targets: [monitor], held: [])
        #expect(registered)
        #expect(!state.hides(1))
        #expect(state.hides(2))
        let movedOverHiddenBar = state.sample(CGPoint(x: -200, y: 1080), targets: [monitor], held: [])
        #expect(!movedOverHiddenBar)
        let reachedEdge = state.sample(CGPoint(x: -200, y: 1098), targets: [monitor], held: [])
        #expect(reachedEdge)
        #expect(!state.hides(2))
        let crossedOffset = state.sample(CGPoint(x: -200, y: 1094), targets: [monitor], held: [])
        #expect(!crossedOffset)
        let enteredBar = state.sample(CGPoint(x: -200, y: 1064), targets: [monitor], held: [])
        #expect(!enteredBar)
        let leftBar = state.sample(CGPoint(x: -200, y: 1059), targets: [monitor], held: [])
        #expect(leftBar)
        #expect(state.hides(2))
    }

    @Test func openPopupCanHoldItsBarAfterThePointerLeavesButNotAfterItCloses() {
        var state = BarHoverStateMachine()
        _ = state.sample(CGPoint(x: -200, y: 1099), targets: [monitor], held: [])
        let movedWhilePopupOpen = state.sample(CGPoint(x: -200, y: 700), targets: [monitor], held: [2])
        #expect(!movedWhilePopupOpen)
        #expect(!state.hides(2))
        let closedPopup = state.sample(CGPoint(x: -200, y: 700), targets: [monitor], held: [])
        #expect(closedPopup)
        #expect(state.hides(2))
        let removedDisplay = state.sample(CGPoint(x: -200, y: 700), targets: [], held: [])
        #expect(removedDisplay)
        #expect(!state.hides(2))
    }

    @Test func aBottomBarUsesTheBottomEdgeEvenWhenItsDisplayIsAboveAnother() {
        let bottom = BarHoverStateMachine.Target(
            id: 3, screen: CGRect(x: 0, y: 1000, width: 1120, height: 750),
            bar: CGRect(x: 0, y: 1006, width: 1120, height: 32), opensUpward: true)
        var state = BarHoverStateMachine()
        _ = state.sample(CGPoint(x: 120, y: 1000), targets: [bottom], held: [])
        #expect(state.hides(3))
        let reachedBottomEdge = state.sample(CGPoint(x: 120, y: 1001), targets: [bottom], held: [])
        #expect(reachedBottomEdge)
        let enteredBottomBar = state.sample(CGPoint(x: 120, y: 1030), targets: [bottom], held: [])
        #expect(!enteredBottomBar)
        let leftBottomBar = state.sample(CGPoint(x: 120, y: 1040), targets: [bottom], held: [])
        #expect(leftBottomBar)
        #expect(state.hides(3))
    }

    @MainActor @Test func displaySelectionInheritsAndCanBeOverriddenByScreenKind() throws {
        let fixture = try ThemeGalleryFixture(#"""
        {"bar":{"revealOnHover":"external"},
         "screens":{"monitor":{"bar":{"revealOnHover":[2]}},"vertical":{"bar":{"revealOnHover":[]}}},
         "widgets":[]}
        """#)
        defer { fixture.close() }
        let store = try fixture.store()
        defer { store.stop() }
        #expect(store.configuration?.bar(on: .laptop).revealOnHover == .groups(.external))
        #expect(store.configuration?.bar(on: .monitor).revealOnHover == .groups(.ids([2])))
        #expect(store.configuration?.bar(on: .vertical).revealOnHover == .groups(.ids([])))
        let selection = try #require(store.configuration?.bar(on: .monitor).revealOnHover)
        #expect(selection.includes(BarDisplay(id: 2, isBuiltIn: false, isMain: false, notch: nil), uuid: nil, activeID: 1))
        #expect(!selection.includes(BarDisplay(id: 3, isBuiltIn: false, isMain: false, notch: nil), uuid: nil, activeID: 1))
    }

    @Test func aSelectedMonitorKeepsItsSettingWhenDisplayNumbersChange() throws {
        let id = try #require(UUID(uuidString: "A1000000-0000-0000-0000-000000000001"))
        let bar = try JSONDecoder().decode(BarSettings.self, from: Data(#"""
        {"revealOnHover":{"displays":["A1000000-0000-0000-0000-000000000001"]}}
        """#.utf8))
        let main = BarDisplay(id: 1, isBuiltIn: false, isMain: true, notch: nil)
        let secondary = BarDisplay(id: 2, isBuiltIn: false, isMain: false, notch: nil)
        #expect(bar.revealOnHover.includes(main, uuid: id, activeID: 1))
        #expect(bar.revealOnHover.includes(secondary, uuid: id, activeID: 1))
        #expect(!bar.revealOnHover.includes(main, uuid: UUID(), activeID: 1))
        #expect(!bar.revealOnHover.includes(main, uuid: nil, activeID: 1))
    }

    @Test func hoverRevealDefaultsToOffAndRejectsInvalidSelectors() throws {
        let standard = try JSONDecoder().decode(BarSettings.self, from: Data("{}".utf8))
        #expect(standard.revealOnHover == .groups(.ids([])))
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(BarSettings.self, from: Data(#"{"revealOnHover":true}"#.utf8))
        }
        #expect(SettingsSearchResult.barPlacement.matches("hover"))
        #expect(!savedThemeBarProperties.contains("revealOnHover"))
    }
}
