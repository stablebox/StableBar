import Foundation

enum EnergyMode: Int, CaseIterable, Sendable {
    case lowPower = 1
    case automatic = 0
    case highPower = 2

    var title: String {
        switch self {
        case .lowPower: "Low Power"
        case .automatic: "Automatic"
        case .highPower: "High Power"
        }
    }
}

enum EnergyModeSource: String, CaseIterable, Sendable {
    case battery = "Battery Power"
    case adapter = "AC Power"

    var title: String { self == .battery ? "On battery" : "On power adapter" }
    var flag: String { self == .battery ? "-b" : "-c" }
}

struct EnergyModeSettings: Equatable, Sendable {
    enum Setting: String, Sendable {
        case powerMode = "powermode"
        case lowPowerMode = "lowpowermode"
    }

    let source: EnergyModeSource
    let setting: Setting
    let selected: EnergyMode
    let supported: [EnergyMode]

    /// The current power source comes from pmset's capabilities; custom settings contain both sources.
    static func parse(custom: String, capabilities: String) -> Self? {
        let capabilities = capabilities.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard let source = EnergyModeSource.allCases.first(where: {
            capabilities.first == "Capabilities for \($0.rawValue):"
        }) else { return nil }
        let lines = custom.split(whereSeparator: \.isNewline)
        guard let start = lines.firstIndex(of: "\(source.rawValue):") else { return nil }
        let settings = lines.dropFirst(start + 1).prefix { $0.first?.isWhitespace == true }
        func value(_ setting: Setting) -> Int? {
            settings.lazy.compactMap { line -> Int? in
                let parts = line.split(whereSeparator: \.isWhitespace)
                guard parts.count >= 2, parts[0] == setting.rawValue else { return nil }
                return Int(parts[1])
            }.first
        }
        let setting: Setting = value(.powerMode) == nil ? .lowPowerMode : .powerMode
        guard let rawValue = value(setting), let selected = EnergyMode(rawValue: rawValue) else { return nil }
        let supported = EnergyMode.allCases.filter { mode in
            switch mode {
            case .automatic: true
            case .lowPower: capabilities.contains("lowpowermode") || capabilities.contains("powermode")
            case .highPower: setting == .powerMode && capabilities.contains("highpowermode")
            }
        }
        guard supported.count > 1, supported.contains(selected) else { return nil }
        return Self(source: source, setting: setting, selected: selected, supported: supported)
    }

    static func read() async throws -> Self? {
        async let custom = runCommand("/usr/bin/pmset", arguments: ["-g", "custom"])
        async let capabilities = runCommand("/usr/bin/pmset", arguments: ["-g", "cap"])
        return try await parse(custom: String(decoding: custom, as: UTF8.self),
                               capabilities: String(decoding: capabilities, as: UTF8.self))
    }

    func command(selecting mode: EnergyMode) -> String? {
        guard supported.contains(mode) else { return nil }
        return "/usr/bin/pmset \(source.flag) \(setting.rawValue) \(mode.rawValue)"
    }

    func select(_ mode: EnergyMode) async throws {
        guard let command = command(selecting: mode) else { throw CommandFailure(message: "This Energy Mode is unavailable.") }
        try await runWithAdministratorPrivileges(command, prompt: "StableBar wants to change Energy Mode to \(mode.title) (\(source.title.lowercased())).")
    }
}
