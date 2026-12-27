import AppKit
import Foundation
import SwiftUI

/// A fixed amount of work for the bar. `StableBar --measure FILE` does it offscreen and prints what it cost, so two
/// builds given the same file can be compared. scripts/compare-performance.sh does that with the files in `performance`.
struct Workload: Decodable {
    /// What works, set up as a scene is, so nothing runs: a `bar` scene takes the updates, a `popup` scene opens its
    /// widget's popup again and again.
    var scene: SceneFile
    /// Outputs by widget ID or provider name, as the scene's `outputs`, applied in order and then from the start again.
    var updates: [[String: ConfigurationValue]]
    /// How many updates to apply, or how many times to open the popup.
    var count: Int
    /// The seconds after each update, in which the motion it started runs.
    var interval: Double

    enum CodingKeys: String, CodingKey, CaseIterable { case scene, updates, count, interval }

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        scene = try values.decode(SceneFile.self, forKey: .scene)
        updates = try values.decodeIfPresent([[String: ConfigurationValue]].self, forKey: .updates) ?? []
        count = try values.decode(Int.self, forKey: .count)
        interval = try values.decodeIfPresent(Double.self, forKey: .interval) ?? 0
        guard [.bar, .popup].contains(scene.draw), updates.isEmpty == (scene.draw == .popup) else {
            throw DecodingError.dataCorruptedError(forKey: .scene, in: values,
                                                   debugDescription: "A workload draws a bar and has updates, or draws a popup and has none.")
        }
        guard scene.draw == .bar || (scene.menu == nil && scene.menuBarItems == nil && scene.view == nil) else {
            throw DecodingError.dataCorruptedError(forKey: .scene, in: values,
                                                   debugDescription: "A workload opens the widget's own popup: its scene has no menu, menuBarItems or view.")
        }
        guard count > 0, interval >= 0, interval <= 60 else {
            throw DecodingError.dataCorruptedError(forKey: .count, in: values,
                                                   debugDescription: "A workload's count is at least 1, and its interval 0 to 60 seconds.")
        }
    }

    static func read(_ url: URL) throws -> Workload {
        try JSONDecoder().decode(Workload.self, from: Data(contentsOf: url))
    }
}

@MainActor
enum WorkloadRunner {
    /// What the process spent. Instructions hardly depend on how fast the Mac is or what else it does, unlike CPU time.
    struct Cost: Encodable, Equatable {
        /// 0 on a virtual Mac, which doesn't count them.
        var instructions: UInt64
        var cpuSeconds: Double
        /// How many times the bar's or the popup's views were laid out.
        var layouts: Int

        static func - (after: Cost, before: Cost) -> Cost {
            Cost(instructions: after.instructions - before.instructions, cpuSeconds: after.cpuSeconds - before.cpuSeconds,
                 layouts: after.layouts - before.layouts)
        }
    }

    struct Report: Encodable {
        /// From the start of the process until the bar has settled, or a first popup has opened and closed.
        var launch: Cost
        var work: Cost
        /// The most memory the process used, in bytes.
        var peakMemory: UInt64
    }

    /// Does `workload`, read from `url`, in an offscreen window.
    static func run(_ workload: Workload, at url: URL, themes: URL? = bundledThemesDirectory) async throws -> Report {
        // Without this, App Nap slows a process that shows no window.
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Measuring a workload")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let directory = FileManager.default.temporaryDirectory.appending(path: "stablebar-workload-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try SceneRenderer.store(for: workload.scene, at: url, in: directory, themes: themes, appearance: .dark)
        defer { store.stop() }
        let layouts = LayoutCount()
        switch workload.scene.draw {
        case .popup:
            func openAndClose() async throws {
                let popup = try SceneRenderer.openedPopup(of: workload.scene.widget ?? "", store: store)
                let window = show(popup.view, size: NSSize(width: popup.width, height: CGFloat(workload.scene.height ?? 600)), counting: layouts)
                await settle(layouts)
                window.orderOut(nil)
            }
            // The first one also loads fonts and symbols.
            try await openAndClose()
            let launch = usage(layouts)
            for _ in 0..<workload.count { try await openAndClose() }
            return report(launch: launch, layouts)
        default:
            let updates = try workload.updates.map { update in
                try update.map { key, value in
                    guard let script = store.widgetScripts.scripts[key] ?? store.widgetScripts.providers[key] else {
                        throw CommandFailure(message: "updates: The scene has no script or provider \(key).")
                    }
                    return (script, try SceneRenderer.output(value))
                }
            }
            let height = store.configuration!.barGeometry(for: SceneRenderer.display).panelHeight
            let window = show(SceneRenderer.bar(store), size: NSSize(width: CGFloat(workload.scene.width ?? 1512), height: height), counting: layouts)
            defer { window.orderOut(nil) }
            await settle(layouts)
            let launch = usage(layouts)
            for index in 0..<workload.count {
                for (script, output) in updates[index % updates.count] { try script.accept(output) }
                try await Task.sleep(for: .seconds(workload.interval))
            }
            await settle(layouts)
            return report(launch: launch, layouts)
        }
    }

    /// Shows `content` as on screen, with its motion whatever the Mac's own Reduce Motion says.
    private static func show(_ content: some View, size: NSSize, counting layouts: LayoutCount) -> NSWindow {
        let view = CountingHostingView(rootView: AnyView(SceneRenderer.drawn(content, with: [])
            .environment(\.offline, true)
            .transformEnvironment(\.self) { $0._accessibilityReduceMotion = false }))
        view.layouts = layouts
        return OffscreenSnapshot.show(view, size: size, dark: true)
    }

    /// Waits until ten checks in a row saw no layout, or for 200 checks: views that never hold still are a cost to report.
    private static func settle(_ layouts: LayoutCount) async {
        var quiet = 0
        for _ in 0..<200 where quiet < 10 {
            let before = layouts.count
            try? await Task.sleep(for: .milliseconds(20))
            quiet = layouts.count == before ? quiet + 1 : 0
        }
    }

    private static func report(launch: Cost, _ layouts: LayoutCount) -> Report {
        Report(launch: launch, work: usage(layouts) - launch, peakMemory: processUsage().ri_lifetime_max_phys_footprint)
    }

    private static func usage(_ layouts: LayoutCount) -> Cost {
        let usage = processUsage()
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let nanoseconds = Double(usage.ri_user_time + usage.ri_system_time) * Double(timebase.numer) / Double(timebase.denom)
        return Cost(instructions: usage.ri_instructions, cpuSeconds: nanoseconds / 1e9, layouts: layouts.count)
    }

    private static func processUsage() -> rusage_info_v4 {
        var usage = rusage_info_v4()
        _ = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return usage
    }
}

/// How many times a workload's views were laid out, over every window it showed.
@MainActor private final class LayoutCount {
    var count = 0
}

private final class CountingHostingView: NSHostingView<AnyView> {
    var layouts: LayoutCount?

    override func layout() {
        layouts?.count += 1
        super.layout()
    }
}
