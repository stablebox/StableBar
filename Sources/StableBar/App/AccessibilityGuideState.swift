import CoreGraphics

/// Where someone is in macOS 27.3's sheets for giving an app Accessibility access, read from the sheets' sizes: window
/// bounds are all that macOS tells an app without a permission. Its owner, `AccessibilityGuide`, polls the windows.
struct AccessibilityGuideState: StateMachine, Equatable {
    enum Step: Int, CaseIterable {
        case add = 1, override, review, confirm
    }

    enum Mode: Equatable {
        case step(Step)
        /// They took Choose Apps, which leaves StableBar without access.
        case limited
        /// A sheet of a size macOS 27.3 doesn't have, so the step can't be told.
        case unknown
    }

    enum Event {
        /// The sizes of the sheets over System Settings' window, polled.
        case sheets([CGSize])
    }

    enum Effect: Equatable {
        case show(Mode)
    }

    /// The polls in a row without a sheet that mean the sheets were closed, not that one is replacing another.
    static let pollsWithoutSheets = 30

    private(set) var mode = Mode.step(.add)
    private var emptyPolls = 0

    mutating func handle(_ event: Event) -> [Effect] {
        let before = mode
        switch event {
        case let .sheets(sizes):
            emptyPolls = sizes.isEmpty ? emptyPolls + 1 : 0
            mode = next(sizes.map(Sheet.init))
        }
        return mode == before ? [] : [.show(mode)]
    }

    private func next(_ sheets: [Sheet]) -> Mode {
        if sheets.contains(.other) { return .unknown }
        if sheets.contains(.review) { return .step(sheets.contains(.prompt) ? .confirm : .review) }
        if sheets.contains(.choice) { return .step(.override) }
        // ⓘ beside any app in the list opens the same sheet, so it means Choose Apps only right after the choice.
        if sheets.contains(.apps) { return mode == .step(.override) ? .limited : mode }
        return sheets.isEmpty && emptyPolls >= Self.pollsWithoutSheets ? .step(.add) : mode
    }

    /// System Settings' sheets by size. Their widths are fixed; the heights grow with the text of other languages.
    private enum Sheet {
        /// Override System Protections or Choose Apps, 540 by 338 points in English.
        case choice
        /// The warnings to confirm one by one, 540 by 600 points or more, and down to about 490 on a small screen.
        case review
        /// The apps an app may control, 460 points wide.
        case apps
        /// The password, 260 points wide.
        case prompt
        case other

        init(_ size: CGSize) {
            self = switch size.width {
            case ..<400: .prompt
            case 430..<490: .apps
            case 510..<570: size.height < 440 ? .choice : .review
            default: .other
            }
        }
    }
}

extension AccessibilityGuideState {
    /// Between the card and the window or a sheet, which the card's shadow fills.
    private static let gap = 16.0
    static let cardWidth = 312.0
    /// Its longest words still fit.
    static let narrowestCard = 170.0

    /// `cardWidth`, unless a small screen has less room beside the window: then the card covers the window's edge, and is
    /// as wide as the space beside the sheets, which macOS centers in the window, 540 points wide at most. Nil when even
    /// the narrowest card would cover a sheet's buttons, on screens less than 912 points wide.
    static func cardWidth(beside window: CGRect, on screen: CGRect) -> CGFloat? {
        let besideWindow = max(screen.maxX - window.maxX, window.minX - screen.minX) - gap
        let besideSheets = max(screen.maxX - window.midX, window.midX - screen.minX) - 270 - gap
        if besideWindow >= cardWidth { return cardWidth }
        return besideSheets >= narrowestCard ? min(besideSheets, cardWidth) : nil
    }

    /// Where a card of `size` goes, in AppKit's coordinates: level with the window's top, on its right or else its left,
    /// or over the edge that has more room.
    static func origin(of size: CGSize, beside window: CGRect, on screen: CGRect) -> CGPoint {
        let right = window.maxX + gap, left = window.minX - gap - size.width
        let x = if right + size.width <= screen.maxX { right }
            else if left >= screen.minX { left }
            else if screen.maxX - window.maxX >= window.minX - screen.minX { screen.maxX - size.width }
            else { screen.minX }
        return CGPoint(x: x, y: min(max(window.maxY - size.height, screen.minY), screen.maxY - size.height))
    }
}
