import Foundation

/// Where a docked app's window slides out: the display, and its frame there in AppKit's coordinates.
struct DockedAppPlacement: Equatable, Sendable {
    let display: Int
    let frame: CGRect
}

/// Whether a docked app's real window is out under its icon or tucked away. Its owner, `DockedApps`, launches the app,
/// moves its window and hides it.
struct DockedAppStateMachine: StateMachine, Equatable {
    enum Mode: Equatable, Sendable {
        case tucked
        /// Launching the app and moving its window to the placement.
        case revealing(DockedAppPlacement)
        case revealed(DockedAppPlacement)
        /// Sliding back to hide this app, which new settings may have replaced since.
        case tucking(DockedAppSettings)
    }

    enum Event: Equatable {
        case toggle(DockedAppPlacement)
        case reveal(DockedAppPlacement)
        case tuck
        /// Tucks whatever `autoTuck` says, such as for a screen share.
        case forceTuck
        case revealFinished(succeeded: Bool)
        case tuckFinished
        /// The docked app came back to the front while tucking away, so it stays out at `placement`.
        case reactivated(DockedAppPlacement)
        /// An app came to the front: the docked app itself, or another.
        case appActivated(isDockedApp: Bool)
        /// Another docked app's window came out at `placement`, in front.
        case anotherCameOut(DockedAppPlacement)
        /// macOS unhid the app and brought it forward on its own, since the docked app out closed its last window.
        case broughtBack
        case escape
        /// The displays connected now.
        case displaysChanged(Set<Int>)
        /// The app quit, which took its window.
        case appTerminated
        /// Another station took the app's window: it came out there, or was docked there.
        case shownElsewhere
        /// The revealed window was minimized into the Dock, so it's no longer out without needing to hide the app.
        case windowMinimized
        /// The window was tiled or moved to another workspace in the window manager, so StableBar stops hiding it.
        case windowDetached
        /// The user moved the revealed window to `placement` (possibly onto another display) while keeping it docked.
        case windowMoved(DockedAppPlacement)
        /// The workspace showing this revealed window left view (e.g. switched workspaces in AeroSpace).
        /// `canHide` is false when the docked app is still active on an empty workspace, where hiding it would activate
        /// another workspace's app and yank focus back.
        case workspaceChanged(canHide: Bool)
        case configure(DockedAppSettings)
    }

    enum Effect: Equatable {
        /// Launches the app if needed, moves its window to the placement and brings it to the front.
        case reveal(DockedAppPlacement)
        /// Hides `settings`'s app; `immediate` skips any tuck glide, such as for a screen share or retargeting.
        /// `checkDetached` lets the owner skip hiding if the window manager already tiled or moved it elsewhere.
        case tuck(DockedAppSettings, immediate: Bool, checkDetached: Bool = false)
    }

    private(set) var mode = Mode.tucked
    private(set) var settings: DockedAppSettings

    init(settings: DockedAppSettings) {
        self.settings = settings
    }

    var isOut: Bool {
        switch mode {
        case .revealing, .revealed: true
        case .tucked, .tucking: false
        }
    }

    var placement: DockedAppPlacement? {
        switch mode {
        case let .revealing(placement), let .revealed(placement): placement
        case .tucked, .tucking: nil
        }
    }

    /// Whether a docked app coming out at `placement` swaps with this one: this app is out where the other comes out
    /// and would tuck once the other comes forward, so the other appears in place and this one hides at once.
    func givesWay(to placement: DockedAppPlacement) -> Bool {
        guard settings.autoTuck, case let .revealed(out) = mode else { return false }
        return out.display == placement.display && out.frame.intersects(placement.frame)
    }

    /// Whether a docked app starting to come out at `placement` sends this one back: it's still coming out on the same
    /// display and would tuck once the other comes forward, so the latest click wins.
    func isOvertaken(by placement: DockedAppPlacement) -> Bool {
        guard settings.autoTuck, case let .revealing(out) = mode else { return false }
        return out.display == placement.display
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case let .toggle(placement):
            return isOut ? tuck() : reveal(placement)
        case let .reveal(placement):
            switch mode {
            case .revealing: return []
            case let .revealed(current) where current == placement: return []
            default: return reveal(placement)
            }
        case .tuck:
            return tuck(immediate: false)
        case .forceTuck:
            // A tuck still sliding back hides at once, such as for a screen share.
            if case let .tucking(target) = mode { return [.tuck(target, immediate: true)] }
            return tuck(immediate: true)
        case let .revealFinished(succeeded):
            guard case let .revealing(placement) = mode else { return [] }
            mode = succeeded ? .revealed(placement) : .tucked
            return []
        case .tuckFinished:
            if case .tucking = mode { mode = .tucked }
            return []
        case let .reactivated(placement):
            guard case .tucking = mode else { return [] }
            mode = .revealed(placement)
            return []
        case let .appActivated(isDockedApp):
            guard !isDockedApp, settings.autoTuck, case .revealed = mode else { return [] }
            return tuck(immediate: false, checkDetached: true)
        case let .anotherCameOut(placement):
            // One docked window out at a time, whatever order macOS reports the apps coming forward in. A window
            // covered by the other hides at once, as in a swap; one still coming out goes on.
            guard settings.autoTuck, case .revealed = mode else { return [] }
            return tuck(immediate: givesWay(to: placement))
        case .broughtBack:
            // Closing a window shouldn't bring back the app tucked before it.
            guard mode == .tucked else { return [] }
            return [.tuck(settings, immediate: true)]
        case .escape:
            guard settings.tuckOnEscape, isOut else { return [] }
            return tuck()
        case let .displaysChanged(displays):
            guard let placement, !displays.contains(placement.display) else { return [] }
            return tuck()
        case .appTerminated, .shownElsewhere:
            mode = .tucked
            return []
        case .windowMinimized, .windowDetached:
            guard isOut else { return [] }
            mode = .tucked
            return []
        case let .windowMoved(placement):
            guard case .revealed = mode else { return [] }
            mode = .revealed(placement)
            return []
        case let .workspaceChanged(canHide):
            guard case .revealed = mode else { return [] }
            if settings.autoTuck, canHide { return tuck(immediate: true) }
            mode = .tucked
            return []
        case let .configure(settings):
            let retargeted = isOut && (settings.app != self.settings.app || settings.isPath != self.settings.isPath)
            let previous = self.settings
            self.settings = settings
            if retargeted {
                mode = .tucking(previous)
                return [.tuck(previous, immediate: true)]
            }
            return []
        }
    }

    private mutating func reveal(_ placement: DockedAppPlacement) -> [Effect] {
        mode = .revealing(placement)
        return [.reveal(placement)]
    }

    private mutating func tuck(immediate: Bool = false, checkDetached: Bool = false) -> [Effect] {
        guard isOut else { return [] }
        mode = .tucking(settings)
        return [.tuck(settings, immediate: immediate, checkDetached: checkDetached)]
    }
}

/// Where a docked window goes, in AppKit's coordinates, with the origin at the bottom left.
enum DockedAppLayout {
    /// The gap between the bar and the window, and between the window and the screen's edges.
    static let gap: CGFloat = 6
    static let defaultWidth: CGFloat = 900

    /// The bar's edge the window hangs from: below a bar at the top, above one at the bottom.
    enum Edge: Equatable, Sendable {
        /// A bar at the top, whose bottom is at this height.
        case below(CGFloat)
        /// A bar at the bottom, whose top is at this height.
        case above(CGFloat)
    }

    /// The window's frame for `settings`, under `icon` when it's known and placed there, on a screen whose visible area
    /// is `visible`.
    static func frame(for settings: DockedAppSettings, icon: CGRect?, edge: Edge, visible: CGRect) -> CGRect {
        let room: CGFloat = switch edge {
        case let .below(barBottom): barBottom - gap - (visible.minY + gap)
        case let .above(barTop): visible.maxY - gap - (barTop + gap)
        }
        let width = min(settings.width.map { CGFloat($0) } ?? defaultWidth, visible.width - 2 * gap)
        let height = max(min(settings.height.map { CGFloat($0) } ?? (visible.height * 0.6).rounded(), room), 1)
        let center = settings.placement == .pill ? icon?.midX ?? visible.midX : visible.midX
        let x = min(max(center - width / 2, visible.minX + gap), visible.maxX - gap - width)
        let y: CGFloat = switch edge {
        case let .below(barBottom): barBottom - gap - height
        case let .above(barTop): barTop + gap
        }
        return CGRect(x: x.rounded(), y: y.rounded(), width: width.rounded(), height: height.rounded())
    }

    /// `frame` in the coordinates Accessibility moves windows in, with the origin at the top left of the main screen,
    /// whose height is `mainHeight`.
    static func accessibilityFrame(_ frame: CGRect, mainHeight: CGFloat) -> CGRect {
        CGRect(x: frame.minX, y: mainHeight - frame.maxY, width: frame.width, height: frame.height)
    }

    /// Inverse of `accessibilityFrame(_:mainHeight:)`, converting Accessibility coordinates back to AppKit's.
    static func appKitFrame(from accessibilityFrame: CGRect, mainHeight: CGFloat) -> CGRect {
        CGRect(x: accessibilityFrame.minX, y: mainHeight - accessibilityFrame.maxY,
               width: accessibilityFrame.width, height: accessibilityFrame.height)
    }

    /// Clamps a window of `size` placed near `origin` so an app with a minimum size wider or taller than requested
    /// stays inside `visible` (in Accessibility coordinates), preserving `gap` when it fits with the gaps.
    static func clampedOrigin(for origin: CGPoint, size: CGSize, within visible: CGRect) -> CGPoint {
        let fitsWidthWithGaps = size.width <= visible.width - 2 * gap
        let minX = fitsWidthWithGaps ? visible.minX + gap : visible.minX
        let maxX = max(minX, (fitsWidthWithGaps ? visible.maxX - gap : visible.maxX) - size.width)
        let fitsHeightWithGap = size.height <= visible.height - gap
        let maxY = max(visible.minY, (fitsHeightWithGap ? visible.maxY - gap : visible.maxY) - size.height)
        let x = min(max(origin.x, minX), maxX)
        let y = min(max(origin.y, visible.minY), maxY)
        return CGPoint(x: x.rounded(), y: y.rounded())
    }
}
