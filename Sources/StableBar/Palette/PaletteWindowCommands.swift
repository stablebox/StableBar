import AppKit
@preconcurrency import ApplicationServices

/// A place for a window on its screen.
enum WindowArrangement: String, CaseIterable, Sendable {
    case leftThird, centerThird, rightThird, leftTwoThirds, rightTwoThirds, center, almostMaximize

    var title: String {
        switch self {
        case .leftThird: "Left Third"
        case .centerThird: "Center Third"
        case .rightThird: "Right Third"
        case .leftTwoThirds: "Left Two Thirds"
        case .rightTwoThirds: "Right Two Thirds"
        case .center: "Center"
        case .almostMaximize: "Almost Maximize"
        }
    }

    var symbol: String {
        switch self {
        case .leftThird: "rectangle.leftthird.inset.filled"
        case .centerThird: "rectangle.split.3x1"
        case .rightThird: "rectangle.rightthird.inset.filled"
        case .leftTwoThirds: "rectangle.lefthalf.inset.filled"
        case .rightTwoThirds: "rectangle.righthalf.inset.filled"
        case .center: "rectangle.center.inset.filled"
        case .almostMaximize: "rectangle.inset.filled"
        }
    }

    /// Where `window` goes on a screen whose visible frame is `visible`, both in Accessibility's coordinates.
    func frame(for window: CGRect, in visible: CGRect) -> CGRect {
        let third = (visible.width / 3).rounded()
        return switch self {
        case .leftThird: CGRect(x: visible.minX, y: visible.minY, width: third, height: visible.height)
        case .centerThird: CGRect(x: visible.minX + third, y: visible.minY, width: third, height: visible.height)
        case .rightThird: CGRect(x: visible.maxX - third, y: visible.minY, width: third, height: visible.height)
        case .leftTwoThirds: CGRect(x: visible.minX, y: visible.minY, width: visible.width - third, height: visible.height)
        case .rightTwoThirds: CGRect(x: visible.minX + third, y: visible.minY, width: visible.width - third, height: visible.height)
        case .center: CGRect(x: (visible.midX - window.width / 2).rounded(), y: (visible.midY - window.height / 2).rounded(),
                             width: window.width, height: window.height)
        case .almostMaximize: visible.insetBy(dx: (visible.width * 0.05).rounded(), dy: (visible.height * 0.05).rounded())
        }
    }
}

/// A window's place in a saved layout, in Accessibility's coordinates.
struct SavedWindow: Codable, Equatable, Sendable {
    let bundleID: String
    let title: String
    let frame: CGRect
}

struct WindowLayout: Codable, Equatable, Sendable {
    let name: String
    let windows: [SavedWindow]
}

/// The palette's commands that arrange the window in front, of the app that was in front when it opened, and save and
/// restore where every window is.
@MainActor
enum PaletteWindowCommands {
    private static let layoutsKey = "paletteWindowLayouts"

    static func entries(target: NSRunningApplication?) -> [PaletteEntry] {
        var entries = WindowArrangement.allCases.map { arrangement in
            PaletteEntry(command: command("arrange:\(arrangement.rawValue)", arrangement.title, symbol: arrangement.symbol, target: target)) {
                move(target, arrangement.title) { window, screens in
                    arrangement.frame(for: window, in: screens[screenIndex(of: window, in: screens)])
                }
            }
        }
        entries.append(PaletteEntry(command: command("arrange:nextDisplay", "Move to Next Display", symbol: "display.2", target: target)) {
            move(target, "Move to Next Display") { window, screens in nextDisplayFrame(window, screens: screens) }
        })
        var resize = command("arrange:resize", "Resize…", symbol: "arrow.up.left.and.arrow.down.right", target: target)
        resize.argument = "Width × height, such as 1280x800"
        entries.append(PaletteEntry(command: resize, runWithInput: { input in
            guard let size = typedSize(input) else {
                return PaletteSystemCommands.warn("Resize", "Type a width and a height, such as 1280x800.")
            }
            move(target, "Resize") { window, screens in
                resized(window, to: size, within: screens[screenIndex(of: window, in: screens)])
            }
        }) {})
        var save = PaletteCommand(id: "layout:save", title: "Save Window Layout…", kind: .system, symbol: "square.and.arrow.down",
                                  keywords: ["windows", "arrangement"])
        save.argument = "The layout’s name"
        save.listedBeforeTyping = .whenRecent
        entries.append(PaletteEntry(command: save, runWithInput: { saveLayout($0) }) {})
        for layout in layouts() {
            var command = PaletteCommand(id: "layout:restore:\(layout.name)", title: "Restore Layout “\(layout.name)”", kind: .system,
                                         subtitle: "\(layout.windows.count) windows", symbol: "rectangle.3.group", keywords: ["windows"])
            command.actions = [PaletteCommand.Action(id: "delete", title: "Delete Layout", symbol: "trash")]
            command.listedBeforeTyping = .whenRecent
            entries.append(PaletteEntry(command: command, perform: { _ in
                storeLayouts(layouts().filter { $0.name != layout.name })
            }) {
                restore(layout)
            })
        }
        return entries
    }

    /// A command that acts on the front window of `target`.
    private static func command(_ id: String, _ title: String, symbol: String, target: NSRunningApplication?) -> PaletteCommand {
        var command = PaletteCommand(id: id, title: title, kind: .system, subtitle: target?.localizedName, symbol: symbol,
                                     keywords: ["window", "arrange", "move"])
        command.listedBeforeTyping = .whenRecent
        return command
    }

    // MARK: Geometry, in Accessibility's coordinates

    /// The index of the screen, of `screens`, that holds most of `window`.
    nonisolated static func screenIndex(of window: CGRect, in screens: [CGRect]) -> Int {
        let areas = screens.map { screen in
            let overlap = screen.intersection(window)
            return overlap.isNull ? 0 : overlap.width * overlap.height
        }
        return areas.firstIndex(of: areas.max()!)!
    }

    /// Where `window` goes on the screen after its own, at the same place and size relative to the screen.
    nonisolated static func nextDisplayFrame(_ window: CGRect, screens: [CGRect]) -> CGRect {
        let index = screenIndex(of: window, in: screens)
        let from = screens[index], to = screens[(index + 1) % screens.count]
        let scaleX = to.width / from.width, scaleY = to.height / from.height
        return CGRect(x: (to.minX + (window.minX - from.minX) * scaleX).rounded(), y: (to.minY + (window.minY - from.minY) * scaleY).rounded(),
                      width: (window.width * scaleX).rounded(), height: (window.height * scaleY).rounded())
    }

    /// The size typed, such as 1280x800, 1280 x 800 or 1280×800.
    nonisolated static func typedSize(_ text: String) -> CGSize? {
        guard let match = text.wholeMatch(of: /\s*(\d+)\s*[xX×]\s*(\d+)\s*/), let width = Int(match.1), let height = Int(match.2),
              width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    /// `window` at `size`, its top left corner kept unless that would leave `visible`, and no larger than `visible`.
    nonisolated static func resized(_ window: CGRect, to size: CGSize, within visible: CGRect) -> CGRect {
        let width = min(size.width, visible.width), height = min(size.height, visible.height)
        return CGRect(x: min(max(window.minX, visible.minX), visible.maxX - width), y: min(max(window.minY, visible.minY), visible.maxY - height),
                      width: width, height: height)
    }

    /// For each saved window's title, the index of the window of `current` it restores: one with the same title first,
    /// then the first left, in order; nil once none is left.
    nonisolated static func matches(_ saved: [String], to current: [String]) -> [Int?] {
        var taken = Set<Int>()
        var found: [Int?] = saved.map { title in
            guard let index = current.indices.first(where: { !taken.contains($0) && current[$0] == title }) else { return nil }
            taken.insert(index)
            return index
        }
        for position in found.indices where found[position] == nil {
            guard let index = current.indices.first(where: { !taken.contains($0) }) else { break }
            taken.insert(index)
            found[position] = index
        }
        return found
    }

    // MARK: Accessibility

    /// Moves the front window of `target` to the frame `place` gives from its frame and the screens' visible frames.
    private static func move(_ target: NSRunningApplication?, _ title: String,
                             to place: @escaping @Sendable (CGRect, [CGRect]) -> CGRect) {
        guard AXIsProcessTrusted() else { return PaletteSystemCommands.warn(title, "Allow StableBar under Privacy & Security › Accessibility.") }
        guard let target else { return PaletteSystemCommands.warn(title, "No app is in front.") }
        let pid = target.processIdentifier
        let screens = visibleFrames()
        Task {
            let found = try? await BlockingWork.run { () -> (window: DockedWindowElement, frame: CGRect)? in
                guard let window = DockedWindow.front(pid: pid), let frame = readFrame(of: window.element) else { return nil }
                return (window, frame)
            }
            guard let found else {
                return PaletteSystemCommands.warn(title, "\(target.localizedName ?? "The app") has no window in front.")
            }
            await setFrames([(found.window, place(found.frame, screens))])
        }
    }

    /// The screens' visible frames in Accessibility's coordinates, whose origin is the main screen's top left corner.
    private static func visibleFrames() -> [CGRect] {
        let mainHeight = NSScreen.screens[0].frame.height
        return NSScreen.screens.map { DockedAppLayout.accessibilityFrame($0.visibleFrame, mainHeight: mainHeight) }
    }

    nonisolated private static func readFrame(of window: AXUIElement) -> CGRect? {
        guard let origin = DockedWindow.origin(of: DockedWindowElement(element: window)), let size = DockedWindow.size(of: window) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    nonisolated private static func setFrames(_ placements: [(window: DockedWindowElement, frame: CGRect)]) async {
        _ = try? await BlockingWork.run {
            for placement in placements {
                var origin = placement.frame.origin, size = placement.frame.size
                // macOS pushes a window that doesn't fit yet back onto its screen, so it moves again once it has its size.
                AXUIElementSetAttributeValue(placement.window.element, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &origin)!)
                AXUIElementSetAttributeValue(placement.window.element, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
                AXUIElementSetAttributeValue(placement.window.element, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &origin)!)
            }
        }
    }

    /// Nil when the app doesn't answer.
    nonisolated private static func appWindows(pid: pid_t) -> [AXUIElement]? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        return DockedWindow.windows(of: app)
    }

    // MARK: Layouts

    private static func layouts() -> [WindowLayout] {
        UserDefaults.standard.data(forKey: layoutsKey).flatMap { try? JSONDecoder().decode([WindowLayout].self, from: $0) } ?? []
    }

    private static func storeLayouts(_ layouts: [WindowLayout]) {
        UserDefaults.standard.set(try! JSONEncoder().encode(layouts), forKey: layoutsKey)
    }

    /// Saves where every visible window of every app is, replacing a layout of the same name.
    private static func saveLayout(_ name: String) {
        guard AXIsProcessTrusted() else {
            return PaletteSystemCommands.warn("Save Window Layout", "Allow StableBar under Privacy & Security › Accessibility.")
        }
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isHidden }
            .compactMap { app in app.bundleIdentifier.map { (pid: app.processIdentifier, bundleID: $0, name: app.localizedName ?? $0) } }
        Task {
            let read = (try? await BlockingWork.run {
                apps.map { app in
                    appWindows(pid: app.pid).flatMap { windows -> [SavedWindow]? in
                        var saved: [SavedWindow] = []
                        for window in windows {
                            var minimized: CFTypeRef?, title: CFTypeRef?
                            AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimized)
                            if minimized as? Bool == true { continue }
                            // Standard windows always have a frame, so one that can't be read counts as the app not answering.
                            guard let frame = readFrame(of: window) else { return nil }
                            AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title)
                            saved.append(SavedWindow(bundleID: app.bundleID, title: title as? String ?? "", frame: frame))
                        }
                        return saved
                    }
                }
            }) ?? []
            // An app that doesn't answer keeps the windows the layout saved before held for it.
            let silent = zip(apps, read).filter { $0.1 == nil }.map(\.0)
            let kept = (layouts().first { $0.name == name }?.windows ?? []).filter { saved in silent.contains { $0.bundleID == saved.bundleID } }
            let windows = read.compactMap { $0 }.flatMap { $0 } + kept
            storeLayouts(layouts().filter { $0.name != name } + [WindowLayout(name: name, windows: windows)])
            let detail = silent.isEmpty ? "\(windows.count) windows"
                : "\(silent.map(\.name).joined(separator: ", ")) didn’t answer, so the windows saved before stay"
            FeedbackToast.shared.show("Layout “\(name)” saved", detail: detail, symbol: "rectangle.3.group", tone: silent.isEmpty ? .positive : .warning)
        }
    }

    /// Puts each window of `layout` back, skipping the apps that aren't running.
    private static func restore(_ layout: WindowLayout) {
        guard AXIsProcessTrusted() else {
            return PaletteSystemCommands.warn("Restore Layout", "Allow StableBar under Privacy & Security › Accessibility.")
        }
        let apps = Dictionary(grouping: layout.windows, by: \.bundleID).map { bundleID, saved in
            (pids: NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).map(\.processIdentifier), saved: saved)
        }
        Task {
            let placements = (try? await BlockingWork.run {
                apps.flatMap { app -> [(window: DockedWindowElement, frame: CGRect)] in
                    let current = app.pids.flatMap { appWindows(pid: $0) ?? [] }
                    let titles = current.map { window -> String in
                        var title: CFTypeRef?
                        AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title)
                        return title as? String ?? ""
                    }
                    return zip(app.saved, matches(app.saved.map(\.title), to: titles)).compactMap { saved, index in
                        index.map { (DockedWindowElement(element: current[$0]), saved.frame) }
                    }
                }
            }) ?? []
            await setFrames(placements)
        }
    }
}
