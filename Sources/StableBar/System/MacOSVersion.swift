import Foundation

/// The macOS version used for feature availability, replaceable in tests and offscreen scenes.
struct MacOSVersion: Sendable {
    let major: Int
    let minor: Int

    /// The version of the Mac it runs on.
    init() {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        self.init(major: version.majorVersion, minor: version.minorVersion)
    }

    init(major: Int, minor: Int = 0) {
        self.major = major
        self.minor = minor
    }

    /// Notification clearance depends on the Accessibility structure introduced in macOS 26.
    var supportsNotificationClearance: Bool { major >= 26 }

    /// From macOS 27.3, an app gets Accessibility access only from the + menu below the list, then a few sheets. The
    /// list took a dragged app before.
    var addsAppsFromMenu: Bool { (major, minor) >= (27, 3) }

    /// What System Settings calls Accessibility access, its list in Privacy & Security included. macOS 27.3 also has a
    /// list named Accessibility, only for the assistive apps Apple approves.
    var accessibilityName: String {
        addsAppsFromMenu ? "System & App Protection Override" : major >= 27 ? "Device Control and Data Access" : "Accessibility"
    }
}
