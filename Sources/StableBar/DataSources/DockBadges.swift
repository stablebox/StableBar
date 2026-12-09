import AppKit
import ApplicationServices
import os
import SwiftUI

/// How a workspace's app icons show an app's Dock badge.
enum DockBadgeStyle: String, Decodable, Sendable {
    case dot, count

    /// The text beside a small icon for the Dock's label: none in a dot, and a long label cut to three characters.
    func text(for label: String) -> String? {
        guard self == .count else { return nil }
        if let number = Int(label) { return number > 99 ? "99+" : label }
        return label.count > 3 ? label.prefix(2) + "…" : label
    }
}

/// Caches the Dock's PID and app URL-to-bundle-ID mappings across badge polls so each poll avoids
/// LaunchServices XPC and repeated `Info.plist` disk reads.
private final class DockBadgeCache: Sendable {
    private struct State: Sendable {
        var dockPID: pid_t?
        var bundleIDs: [URL: String] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func dockPID() -> pid_t? {
        if let cached = state.withLock({ $0.dockPID }) { return cached }
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier else {
            return nil
        }
        state.withLock { $0.dockPID = pid }
        return pid
    }

    func invalidateDockPID() {
        state.withLock { $0.dockPID = nil }
    }

    func bundleIdentifier(for url: URL) -> String? {
        if let cached = state.withLock({ $0.bundleIDs[url] }) { return cached }
        guard let id = Bundle(url: url)?.bundleIdentifier else { return nil }
        state.withLock { state in
            if state.bundleIDs.count >= 256 { state.bundleIDs.removeAll(keepingCapacity: true) }
            state.bundleIDs[url] = id
        }
        return id
    }
}

/// The Dock's badges for the workspace app icons, by bundle identifier.
@MainActor @Observable
final class DockBadges {
    var labels: [String: String] = [:] {
        didSet { syncCells() }
    }
    @ObservationIgnored private var currentLabels: [String: String] = [:]
    @ObservationIgnored private var cells: [String: ObservableCell<String?>] = [:]
    @ObservationIgnored private let cache = DockBadgeCache()
    /// Whether a bar that someone can see shows badges. The Dock posts nothing when a badge changes, so they're read
    /// again every few seconds.
    @ObservationIgnored var isWatching = false {
        didSet {
            guard isWatching != oldValue else { return }
            task?.cancel()
            let cache = cache
            task = isWatching ? Task { [weak self] in
                while !Task.isCancelled {
                    let labels: [String: String]? = (try? await BlockingWork.run {
                        struct Unreadable: Error {}
                        func value(_ name: String, of element: AXUIElement) throws -> CFTypeRef? {
                            AXUIElementSetMessagingTimeout(element, 0.1)
                            var value: CFTypeRef?
                            switch AXUIElementCopyAttributeValue(element, name as CFString, &value) {
                            case .success: return value
                            case .noValue, .attributeUnsupported: return nil
                            default: throw Unreadable()
                            }
                        }
                        func children(of element: AXUIElement) throws -> [AXUIElement] {
                            guard let children = try value(kAXChildrenAttribute, of: element) as? [AXUIElement] else { throw Unreadable() }
                            return children
                        }
                        func unpack(_ raw: AnyObject) throws -> AnyObject? {
                            if CFGetTypeID(raw) == AXValueGetTypeID() {
                                let axValue = raw as! AXValue
                                if AXValueGetType(axValue) == .axError {
                                    var error: AXError = .success
                                    AXValueGetValue(axValue, .axError, &error)
                                    if error == .noValue || error == .attributeUnsupported { return nil }
                                    throw Unreadable()
                                }
                            }
                            return raw
                        }
                        guard AXIsProcessTrusted() else { return [:] }
                        guard let pid = cache.dockPID() else { return nil }
                        let tileAttributes = [kAXSubroleAttribute, "AXStatusLabel", kAXURLAttribute] as CFArray
                        do {
                            var labels: [String: String] = [:]
                            for list in try children(of: AXUIElementCreateApplication(pid))
                            where try value(kAXRoleAttribute, of: list) as? String == kAXListRole {
                                for tile in try children(of: list) {
                                    AXUIElementSetMessagingTimeout(tile, 0.1)
                                    var values: CFArray?
                                    let status = AXUIElementCopyMultipleAttributeValues(tile, tileAttributes, [], &values)
                                    guard status == .success, let values, CFArrayGetCount(values) == 3 else { throw Unreadable() }
                                    let subrole = try unpack(Unmanaged<AnyObject>.fromOpaque(CFArrayGetValueAtIndex(values, 0)).takeUnretainedValue())
                                    guard (subrole as? String) == "AXApplicationDockItem" else { continue }
                                    let statusLabel = try unpack(Unmanaged<AnyObject>.fromOpaque(CFArrayGetValueAtIndex(values, 1)).takeUnretainedValue())
                                    guard let label = statusLabel as? String, !label.isEmpty else { continue }
                                    let rawURL = try unpack(Unmanaged<AnyObject>.fromOpaque(CFArrayGetValueAtIndex(values, 2)).takeUnretainedValue())
                                    guard let url = rawURL as? URL, let id = cache.bundleIdentifier(for: url) else { continue }
                                    labels[id] = label
                                }
                            }
                            return labels
                        } catch {
                            cache.invalidateDockPID()
                            return nil
                        }
                    }) ?? nil
                    guard !Task.isCancelled, let self else { return }
                    if let labels, labels != self.labels { self.labels = labels }
                    try? await Task.sleep(for: .seconds(5))
                }
            } : nil
        }
    }
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Observes only `bundleID`'s badge so another app's badge changing doesn't invalidate unrelated icons.
    func label(for bundleID: String) -> String? {
        if let cell = cells[bundleID] { return cell.value }
        let cell = ObservableCell(currentLabels[bundleID])
        cells[bundleID] = cell
        return cell.value
    }

    private func syncCells() {
        currentLabels = labels
        for (bundleID, cell) in cells { cell.set(labels[bundleID]) }
    }
}

/// The badge at an app icon's top trailing corner, sized to the icon: a dot, or the Dock's label in a capsule.
struct DockBadge: View {
    let style: DockBadgeStyle
    let label: String
    /// The icon's height, 14 points by default.
    let iconHeight: CGFloat

    var body: some View {
        let scale = iconHeight / 14
        Group {
            if let text = style.text(for: label) {
                Text(text)
                    .font(.system(size: 7 * scale, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 2 * scale)
                    .frame(minWidth: 9 * scale, minHeight: 9 * scale, maxHeight: 9 * scale)
                    .background(Color(nsColor: .systemRed), in: Capsule())
            } else {
                Circle().fill(Color(nsColor: .systemRed))
                    .frame(width: 6 * scale, height: 6 * scale)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
