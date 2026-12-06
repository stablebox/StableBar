import AppKit
@preconcurrency import ScreenCaptureKit

/// Pictures of docked apps' windows for the picture morph. macOS keeps a hidden app's last picture, so the new app's
/// window can be captured before it shows.
enum DockedWindowPicture {
    /// A window as ScreenCaptureKit lists it, with its frame in Accessibility's coordinates.
    struct Candidate: Equatable {
        let id: CGWindowID
        let pid: pid_t
        let layer: Int
        let frame: CGRect
    }

    /// The app's ordinary window within 2 points of `frame`.
    static func pick(_ windows: [Candidate], pid: pid_t, frame: CGRect) -> CGWindowID? {
        windows.first { window in
            window.pid == pid && window.layer == 0
                && [(window.frame.minX, frame.minX), (window.frame.minY, frame.minY), (window.frame.width, frame.width),
                    (window.frame.height, frame.height)].allSatisfy { abs($0 - $1) <= 2 }
        }?.id
    }

    /// A picture of the app's window at `frame`, in Accessibility's coordinates, or nil without Screen Recording access,
    /// which this never asks for.
    static func capture(pid: pid_t, frame: CGRect) async -> CGImage? {
        guard CGPreflightScreenCaptureAccess(), let window = await window(pid: pid, frame: frame) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = CGFloat(filter.pointPixelScale)
        let configuration = SCStreamConfiguration()
        configuration.width = Int(window.frame.width * scale)
        configuration.height = Int(window.frame.height * scale)
        configuration.showsCursor = false
        configuration.backgroundColor = .clear
        configuration.ignoreShadowsSingleWindow = true
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }

    /// The app's window at `frame`. A window just moved can take a few tens of milliseconds to show where it went.
    private static func window(pid: pid_t, frame: CGRect) async -> SCWindow? {
        for attempt in 0..<4 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(30)) }
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            else { return nil }
            let candidates = content.windows.map {
                Candidate(id: $0.windowID, pid: $0.owningApplication?.processID ?? 0, layer: $0.windowLayer, frame: $0.frame)
            }
            if let id = pick(candidates, pid: pid, frame: frame) { return content.windows.first { $0.windowID == id } }
        }
        return nil
    }
}
