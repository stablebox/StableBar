/// The Sound details' mixer: the apps that play sound, the volume, boost, leveling, mute, output and rewind chosen for
/// each, and which of them StableBar plays back itself through a process tap. An app plays through a tap while its
/// choice differs from the default, while ducking lowers it or while it keeps its last seconds for a replay, and System
/// Audio Recording is allowed; the first change asks for it. Its owner, `AudioMixer`, reads CoreAudio, saves the
/// choices and runs the taps.
struct MixerState: StateMachine, Equatable {
    /// A process that talks to CoreAudio.
    struct Client: Equatable, Sendable {
        let object: UInt32
        /// Its bundle ID, or its name when it has none.
        let bundleID: String
        let name: String
        let playing: Bool
    }

    /// An app and the processes that play its sound, such as a browser and its helpers.
    struct App: Equatable, Sendable, Identifiable {
        let id: String
        let name: String
        let processes: [UInt32]
        let playing: Bool
        /// Whether it's a regular app, one with a Dock icon, rather than an agent or a helper of the system.
        let regular: Bool
    }

    struct Output: Equatable, Sendable {
        let uid: String
        let name: String
    }

    /// What the person chose for an app. The default plays as macOS does, without a tap.
    struct Setting: Codable, Equatable, Sendable {
        var volume = 1.0
        var muted = false
        /// The output device's UID, or nil for the default output.
        var output: String?
        /// Gain over the volume, from 1 to `AudioDSP.maximumBoost`; the limiter keeps a boosted app from clipping.
        var boost = 1.0
        /// Whether the leveler lifts the app's quiet passages and tames its loud ones.
        var normalize = false
        /// Whether the app keeps its last seconds in memory for a replay.
        var rewind = false

        var isDefault: Bool { volume == 1 && !muted && output == nil && boost == 1 && !normalize && !rewind }

        /// The gain its tap plays at. Loudness follows the square of the volume, closer to how ears hear a slider than
        /// the volume itself; the boost multiplies it.
        var gain: Double { muted ? 0 : volume * volume * boost }
    }

    enum Permission: Equatable, Sendable {
        case unknown, asking, allowed, denied
    }

    /// A tap StableBar runs for an app: the processes it mutes at the source, the output device it plays them on, at
    /// what gain, and whether it plays now.
    struct Tap: Equatable, Sendable {
        let processes: [UInt32]
        let output: String
        let gain: Double
        let playing: Bool
        /// The share of its gain ducking leaves it, 1 when it isn't ducked.
        var duck = 1.0
        var normalize = false
        /// Whether it writes the app's sound to the app's rewind buffer.
        var rewind = false
        /// How many seconds its rewind buffer keeps, so lowering or raising the setting resizes a running tap's ring.
        var rewindSeconds = AudioRewindBuffer.maximumSeconds
    }

    enum Event: Equatable {
        /// The processes that talk to CoreAudio, and the running regular apps' names by bundle ID.
        case processesChanged([Client], apps: [String: String])
        case outputsChanged([Output], defaultOutput: String?)
        /// What macOS says about System Audio Recording, such as after the person changed it in System Settings.
        case permissionChecked(Permission)
        case permissionAnswered(allowed: Bool)
        case setVolume(String, Double)
        case setMuted(String, Bool)
        /// An output device's UID, or nil for the default output.
        case setOutput(String, String?)
        case setBoost(String, Double)
        case setNormalize(String, Bool)
        case setRewind(String, Bool)
        /// The share of their gain ducking leaves apps, by ID. An app listed at 1 keeps its tap while it fades back up.
        case setDucking([String: Double])
        /// The apps that keep their last seconds besides those whose setting asks for it, such as from the
        /// configuration or during a call.
        case setRewindApps(Set<String>)
        /// How many seconds a rewind buffer keeps.
        case setRewindSeconds(Double)
        /// Non-persisted mutes claimed by transient callers such as Autopilot reflexes, never written to UserDefaults.
        case setTemporaryMuted(Set<String>)
        /// The person asked for System Audio Recording, such as from Settings, without changing an app.
        case requestPermission
        /// The app's tap couldn't start or play as `Tap` planned: it plays as macOS does until its processes or its
        /// output change. A failure of a plan since changed to other processes or another output changes nothing: the work
        /// queued for the change reports its own. The tap stops after the work already queued for it, which may have
        /// started the same plan again.
        case tapFailed(String, Tap)
    }

    enum Effect: Equatable {
        case askPermission
        case save([String: Setting])
        case stopTap(String)
        /// Starts the app's tap. One already running for the app stops once the new one mutes the app, so the app never
        /// plays at its full volume between them, or once the new one fails to start.
        case startTap(String, Tap)
        /// Changes the processes a running tap mutes and plays, without stopping it.
        case setProcesses(String, [UInt32])
        case setGain(String, Double)
        case setPlaying(String, Bool)
        case setDuck(String, Double)
        case setNormalize(String, Bool)
    }

    private(set) var apps: [App] = []
    private(set) var outputs: [Output] = []
    private(set) var defaultOutput: String?
    /// The apps whose choice isn't the default, by ID.
    private(set) var settings: [String: Setting]
    private(set) var permission = Permission.unknown
    private(set) var taps: [String: Tap] = [:]
    /// The share of their gain ducking leaves apps now, by ID.
    private(set) var ducked: [String: Double] = [:]
    /// The apps that keep their last seconds without their setting asking for it.
    private(set) var rewindApps: Set<String> = []
    private(set) var rewindSeconds = AudioRewindBuffer.maximumSeconds
    /// Transient mutes held by Autopilot reflexes, kept separate from saved user preferences.
    private(set) var temporaryMuted: Set<String> = []
    /// The taps that couldn't start, which aren't tried again as they were.
    private var failed: [String: Tap] = [:]

    init(settings: [String: Setting] = [:]) {
        self.settings = settings
    }

    /// The apps the mixer lists: the regular apps, those playing now, and those with a choice of their own.
    var shown: [App] { apps.filter { $0.regular || $0.playing || settings[$0.id] != nil } }

    func setting(_ id: String) -> Setting { settings[id] ?? Setting() }

    /// The output the app plays on: the one chosen for it while it's connected, otherwise the default output.
    func output(of id: String) -> String? {
        setting(id).output.flatMap { uid in outputs.contains { $0.uid == uid } ? uid : nil } ?? defaultOutput
    }

    /// Whether the app keeps its last seconds now.
    func rewinds(_ id: String) -> Bool { settings[id]?.rewind == true || rewindApps.contains(id) }

    /// Whether the app is muted by the user's choice or by a temporary reflex claim.
    func isMuted(_ id: String) -> Bool { settings[id]?.muted == true || temporaryMuted.contains(id) }

    /// Whether the app's chosen output is gone, so it plays on the default output for now.
    func fallsBack(_ id: String) -> Bool {
        settings[id]?.output.map { uid in !outputs.contains { $0.uid == uid } } ?? false
    }

    mutating func handle(_ event: Event) -> [Effect] {
        var effects: [Effect] = []
        switch event {
        case let .processesChanged(processes, running): apps = Self.apps(processes, running: running)
        case let .outputsChanged(outputs, defaultOutput):
            self.outputs = outputs
            self.defaultOutput = defaultOutput
        case let .permissionChecked(permission):
            if self.permission != .asking || permission != .unknown { self.permission = permission }
        case let .permissionAnswered(allowed): permission = allowed ? .allowed : .denied
        case let .setVolume(id, volume): effects = change(id) { $0.volume = min(max(volume, 0), 1) }
        case let .setMuted(id, muted): effects = change(id) { $0.muted = muted }
        case let .setOutput(id, output): effects = change(id) { $0.output = output }
        case let .setBoost(id, boost): effects = change(id) { $0.boost = min(max(boost, 1), AudioDSP.maximumBoost) }
        case let .setNormalize(id, normalize): effects = change(id) { $0.normalize = normalize }
        case let .setRewind(id, rewind): effects = change(id) { $0.rewind = rewind }
        case let .setDucking(ducked): self.ducked = ducked.mapValues { min(max($0, 0), 1) }
        case let .setRewindApps(apps): rewindApps = apps
        case let .setRewindSeconds(seconds): rewindSeconds = min(max(seconds, 1), AudioRewindBuffer.maximumSeconds)
        case let .setTemporaryMuted(apps): temporaryMuted = apps
        case .requestPermission:
            guard permission == .unknown else { break }
            permission = .asking
            effects = [.askPermission]
        case let .tapFailed(id, tap):
            guard let current = taps[id], current.processes == tap.processes, current.output == tap.output else { break }
            failed[id] = taps.removeValue(forKey: id)
            effects = [.stopTap(id)]
        }
        return effects + tapEffects()
    }

    /// The apps among `processes`. A process whose bundle ID extends a running regular app's, such as
    /// `com.google.Chrome.helper` for `com.google.Chrome`, counts as that app; any other is an app of its own, by its name.
    static func apps(_ processes: [Client], running: [String: String]) -> [App] {
        var found: [String: App] = [:]
        for process in processes {
            let id = running[process.bundleID] != nil ? process.bundleID
                : running.keys.filter { process.bundleID.hasPrefix($0 + ".") }.max { $0.count < $1.count } ?? process.bundleID
            let app = found[id]
            found[id] = App(id: id, name: running[id] ?? process.name, processes: (app?.processes ?? []) + [process.object],
                            playing: app?.playing == true || process.playing, regular: running[id] != nil)
        }
        return found.values.sorted { ($0.name.localizedLowercase, $0.id) < ($1.name.localizedLowercase, $1.id) }
    }

    /// Changes an app's choice and saves it, and asks for System Audio Recording the first time. While it's refused,
    /// the mixer changes nothing.
    private mutating func change(_ id: String, _ edit: (inout Setting) -> Void) -> [Effect] {
        guard permission != .denied else { return [] }
        var setting = setting(id)
        edit(&setting)
        settings[id] = setting.isDefault ? nil : setting
        guard permission == .unknown else { return [.save(settings)] }
        permission = .asking
        return [.save(settings), .askPermission]
    }

    /// Stops the taps no longer wanted, replaces those wanted on another output, and updates the rest.
    private mutating func tapEffects() -> [Effect] {
        let wanted = wantedTaps()
        var effects: [Effect] = []
        for id in taps.keys.sorted() where wanted[id] == nil {
            effects.append(.stopTap(id))
            taps[id] = nil
        }
        for (id, tap) in wanted.sorted(by: { $0.key < $1.key }) {
            // A tap gets its rewind buffer as it starts, so turning rewind on/off or changing its duration starts another.
            if let running = taps[id], running.output == tap.output, running.rewind == tap.rewind,
               !tap.rewind || running.rewindSeconds == tap.rewindSeconds {
                if running.processes != tap.processes { effects.append(.setProcesses(id, tap.processes)) }
                if running.gain != tap.gain { effects.append(.setGain(id, tap.gain)) }
                if running.duck != tap.duck { effects.append(.setDuck(id, tap.duck)) }
                if running.normalize != tap.normalize { effects.append(.setNormalize(id, tap.normalize)) }
                if running.playing != tap.playing { effects.append(.setPlaying(id, tap.playing)) }
            } else {
                effects.append(.startTap(id, tap))
                // Another plan for the app, such as a fallback output, so a failed one may work again later.
                failed[id] = nil
            }
            taps[id] = tap
        }
        return effects
    }

    private func wantedTaps() -> [String: Tap] {
        guard permission == .allowed, let defaultOutput else { return [:] }
        var wanted: [String: Tap] = [:]
        for app in apps {
            let duck = ducked[app.id]
            let tempMuted = temporaryMuted.contains(app.id)
            guard settings[app.id] != nil || duck != nil || rewindApps.contains(app.id) || tempMuted else { continue }
            let setting = setting(app.id)
            let output = output(of: app.id) ?? defaultOutput
            let gain = tempMuted ? 0 : setting.gain
            let tap = Tap(processes: app.processes, output: output, gain: gain, playing: app.playing, duck: duck ?? 1,
                          normalize: setting.normalize, rewind: rewinds(app.id), rewindSeconds: rewindSeconds)
            if let failed = failed[app.id], failed.processes == tap.processes, failed.output == tap.output { continue }
            wanted[app.id] = tap
        }
        return wanted
    }
}

extension MixerState.Setting {
    /// Settings saved before boost, leveling and rewind came have none of them.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        volume = try values.decodeIfPresent(Double.self, forKey: .volume) ?? 1
        muted = try values.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        output = try values.decodeIfPresent(String.self, forKey: .output)
        boost = try values.decodeIfPresent(Double.self, forKey: .boost) ?? 1
        normalize = try values.decodeIfPresent(Bool.self, forKey: .normalize) ?? false
        rewind = try values.decodeIfPresent(Bool.self, forKey: .rewind) ?? false
    }
}

/// An app's slider in the Sound details: up to `unity` it sets the volume, and past it the boost, up to
/// `AudioDSP.maximumBoost`. The slider's detent holds a drag at `unity`; `snap` only absorbs rounding.
enum MixerSliderScale {
    static let unity = 0.7
    static let snap = 0.001

    static func position(volume: Double, boost: Double) -> Double {
        boost > 1 ? unity + (min(boost, AudioDSP.maximumBoost) - 1) / (AudioDSP.maximumBoost - 1) * (1 - unity)
                  : min(max(volume, 0), 1) * unity
    }

    /// The volume a position plays at, in percent, as the slider shows it.
    static func percent(at position: Double) -> Int {
        let choice = setting(at: position)
        return Int((choice.volume * choice.boost * 100).rounded())
    }

    static func setting(at position: Double) -> (volume: Double, boost: Double) {
        let position = min(max(position, 0), 1)
        if abs(position - unity) <= snap { return (1, 1) }
        if position < unity { return (position / unity, 1) }
        let boost = 1 + (position - unity) / (1 - unity) * (AudioDSP.maximumBoost - 1)
        return (1, (boost * 20).rounded() / 20)
    }
}
