import CoreGraphics
import Testing
@testable import StableBar

/// System Settings' sheets as macOS 27.3 (26C62) sizes them.
private enum Sheet {
    static let choice = CGSize(width: 540, height: 338)
    static let review = CGSize(width: 540, height: 600)
    static let apps = CGSize(width: 460, height: 343)
    static let password = CGSize(width: 260, height: 385)
}

private func mode(after sheets: [[CGSize]]) -> AccessibilityGuideState.Mode {
    var state = AccessibilityGuideState()
    for sizes in sheets { _ = state.handle(.sheets(sizes)) }
    return state.mode
}

private let withoutSheets = Array(repeating: [CGSize](), count: AccessibilityGuideState.pollsWithoutSheets)

@Test func accessibilityGuideFollowsMacOSThroughItsSheets() {
    var state = AccessibilityGuideState()
    #expect(state.mode == .step(.add))
    #expect(state.handle(.sheets([])).isEmpty)
    #expect(state.handle(.sheets([Sheet.choice])) == [.show(.step(.override))])
    #expect(state.handle(.sheets([Sheet.choice])).isEmpty)
    #expect(state.handle(.sheets([Sheet.review])) == [.show(.step(.review))])
    #expect(state.handle(.sheets([Sheet.password, Sheet.review])) == [.show(.step(.confirm))])
}

@Test func accessibilityGuideKeepsItsStepWhileOneSheetReplacesAnother() {
    #expect(mode(after: [[Sheet.choice]] + withoutSheets.dropLast()) == .step(.override))
    #expect(mode(after: [[Sheet.choice]] + withoutSheets) == .step(.add))
    // Sheets apart from each other never add up to the wait.
    #expect(mode(after: [[Sheet.choice]] + withoutSheets.dropLast() + [[Sheet.choice]] + withoutSheets.dropLast()) == .step(.override))
}

@Test func accessibilityGuideExplainsThatChooseAppsIsNotEnough() {
    #expect(mode(after: [[Sheet.choice], [], [Sheet.apps]]) == .limited)
    // Done asks for the password to remove an app without any to control, then the list is back.
    let closed = [[Sheet.choice], [Sheet.apps], [], [Sheet.password]] + withoutSheets
    #expect(mode(after: closed.dropLast()) == .limited)
    #expect(mode(after: closed) == .step(.add))
    // Removing StableBar with − asks for the password too.
    #expect(mode(after: closed + [[Sheet.password]]) == .step(.add))
    // The same sheet opens from ⓘ beside any app in the list.
    #expect(mode(after: withoutSheets + [[Sheet.apps]]) == .step(.add))
}

@Test func accessibilityGuideShowsEveryNoteBesideASheetItDoesNotKnow() {
    #expect(mode(after: [[CGSize(width: 700, height: 420)]]) == .unknown)
    #expect(mode(after: [[CGSize(width: 700, height: 420)]] + withoutSheets) == .step(.add))
}

@Test func accessibilityGuideTakesLongerTextInOtherLanguages() {
    #expect(mode(after: [[CGSize(width: 540, height: 402)]]) == .step(.override))
    #expect(mode(after: [[CGSize(width: 540, height: 631)]]) == .step(.review))
    // It also grows as its items are confirmed.
    #expect(mode(after: [[Sheet.review], [CGSize(width: 540, height: 669)]]) == .step(.review))
}

@Test func accessibilityGuideSitsBesideSystemSettings() {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 870), card = CGSize(width: 312, height: 340)
    func origin(_ window: CGRect) -> CGPoint { AccessibilityGuideState.origin(of: card, beside: window, on: screen) }
    // Level with the window's top, on its right while that has room.
    #expect(origin(CGRect(x: 350, y: 186, width: 740, height: 625)) == CGPoint(x: 1106, y: 471))
    #expect(origin(CGRect(x: 600, y: 186, width: 740, height: 625)) == CGPoint(x: 272, y: 471))
    // Without room on either side it covers the window's edge, on the side with more room, and stays on the screen.
    let narrow = CGRect(x: 0, y: 0, width: 1200, height: 870)
    #expect(AccessibilityGuideState.origin(of: card, beside: CGRect(x: 250, y: 186, width: 740, height: 625), on: narrow) == CGPoint(x: 0, y: 471))
    #expect(origin(CGRect(x: 350, y: -400, width: 740, height: 625)).y == 0)
}

@Test func accessibilityGuideKnowsTheReviewOnASmallScreen() {
    // 1024 by 665 points, then 1024 by 640.
    #expect(mode(after: [[Sheet.choice], [CGSize(width: 540, height: 513)]]) == .step(.review))
    #expect(mode(after: [[Sheet.choice], [CGSize(width: 540, height: 488)]]) == .step(.review))
}

@Test func accessibilityGuideNeverCoversASheet() throws {
    // System Settings, 740 points wide, centered on the widths of MacBooks' scaled sizes, and off center.
    // 928 is 1024 with the Dock on the side.
    for screenWidth in [928, 1024, 1147, 1200, 1280, 1352, 1440, 1512, 1920] as [CGFloat] {
        let screen = CGRect(x: 0, y: 0, width: screenWidth, height: 640)
        for shift in [-140, -60, 0, 60, 140] as [CGFloat] {
            let window = CGRect(x: (screenWidth - 740) / 2 + shift, y: 5, width: 740, height: 625)
            guard window.minX >= 0, window.maxX <= screenWidth else { continue }
            let width = try #require(AccessibilityGuideState.cardWidth(beside: window, on: screen), "\(screenWidth) \(shift)")
            let x = AccessibilityGuideState.origin(of: CGSize(width: width, height: 340), beside: window, on: screen).x
            // With the 16 points of shadow around the card, which take clicks too.
            #expect(x - 16 >= window.midX + 270 || x + width + 16 <= window.midX - 270, "\(screenWidth) \(shift)")
            #expect(x >= 0 && x + width <= screenWidth)
        }
    }
    // Too small for the card beside a sheet, which then has the screen for itself.
    let tiny = CGRect(x: 0, y: 0, width: 800, height: 600)
    #expect(AccessibilityGuideState.cardWidth(beside: CGRect(x: 30, y: 5, width: 740, height: 560), on: tiny) == nil)
    let wide = CGRect(x: 0, y: 0, width: 1440, height: 870)
    #expect(AccessibilityGuideState.cardWidth(beside: CGRect(x: 350, y: 186, width: 740, height: 625), on: wide) == 312)
}

@Test func widgetsWithoutAccessNameTheListOfTheMac() {
    let status = WidgetStatus.accessNeeded(.accessibility)
    #expect(status.detail(on: MacOSVersion(major: 26)) == "Allow StableBar in Privacy & Security → Accessibility to use this widget.")
    #expect(status.detail(on: MacOSVersion(major: 27, minor: 3))
        == "Allow StableBar in Privacy & Security → System & App Protection Override to use this widget.")
    #expect(WidgetStatus.accessNeeded(.calendars).detail(on: MacOSVersion(major: 27, minor: 3)) == "Allow Calendars access to use this widget.")
}

@Test func macOSNamesAccessibilityByVersion() {
    #expect(MacOSVersion(major: 26, minor: 5).accessibilityName == "Accessibility")
    #expect(MacOSVersion(major: 27).accessibilityName == "Device Control and Data Access")
    #expect(MacOSVersion(major: 27, minor: 2).accessibilityName == "Device Control and Data Access")
    #expect(MacOSVersion(major: 27, minor: 3).accessibilityName == "System & App Protection Override")
    #expect(MacOSVersion(major: 28).accessibilityName == "System & App Protection Override")
    #expect(!MacOSVersion(major: 27, minor: 2).addsAppsFromMenu)
    #expect(MacOSVersion(major: 27, minor: 3).addsAppsFromMenu)
}
