import AppKit
import CoreBluetooth
import CoreWLAN
import IOBluetooth

/// What the Quick toggles' panel shows and changes, for all of StableBar: each toggle's state while the panel is open,
/// the displays, Keep awake, what the tools just did, the Wi-Fi networks nearby and the Mac's addresses. There is one,
/// since Keep awake, the displays' dimming and the camera mirror outlive the panel.
@MainActor @Observable
final class QuickToggles {
    /// Made on first use: setting it, as a scene does, reads nothing from the Mac.
    static var shared: QuickToggles {
        get {
            if let existing { return existing }
            let toggles = QuickToggles()
            existing = toggles
            return toggles
        }
        set { existing = newValue }
    }
    private(set) static var existing: QuickToggles?

    /// Each toggle's state. A toggle this Mac can't change is missing, and its tile hides.
    private(set) var states: [QuickTile: Bool] = [:]
    let displays: DisplayControls
    // A newly opened panel can overlap one that is fading out.
    @ObservationIgnored private var hdrPanels = 0
    /// Night Shift's warmth, from 0 to 1; nil on a Mac without Night Shift.
    private(set) var nightShiftStrength: Double?
    /// The interface macOS sends traffic through and its address, the public address once asked for, and the last speed
    /// test.
    private(set) var localAddress: (interface: String, address: String)?
    private(set) var publicAddress: String?
    private(set) var fetchesPublicAddress = false
    private(set) var speedTest: NetworkDetails.SpeedTest?
    private(set) var testsSpeed = false
    /// The network the public address and the speed test are for.
    @ObservationIgnored private var network: [String?] = []
    let camera = CameraMirror()
    /// Whether macOS lets StableBar turn Bluetooth on and off, which it asks the first time Bluetooth's button is clicked.
    private(set) var bluetoothAccess = CBManagerAuthorization.notDetermined
    /// Paired Bluetooth devices from IOBluetooth once authorized; nil before authorization or when a scene supplies only provider output.
    private(set) var bluetoothDevices: [BluetoothDevice]?
    private(set) var bluetoothConnection = BluetoothConnection()
    @ObservationIgnored private var bluetoothRecentOrder: [String: Double] = [:]
    /// How long a device keeps the state StableBar set when no `bluetooth` provider reading agrees with it.
    private static let bluetoothHoldLimit = Duration.seconds(10)
    @ObservationIgnored private var bluetoothRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var bluetoothReadGeneration: UInt64 = 0
    @ObservationIgnored private var bluetoothReadInFlight = false
    let keepAwake: KeepAwake
    /// The color the color picker just copied, in sRGB, for a few seconds.
    private(set) var pickedColor: NSColor?
    /// The tool that just did its job, whose button shows a checkmark for a moment.
    private(set) var done: QuickTile?
    /// The volumes Eject Disks ejects, read as the panel opens.
    private(set) var ejectable: [DiskVolume] = []
    /// The networks nearby, from the last scan or CoreWLAN's, nil before either.
    private(set) var networks: [WiFiNetwork]?
    private(set) var scanning = false
    private(set) var join = WiFiJoin()
    /// Why the last change failed.
    private(set) var error: String?
    /// The toggles and actions under way, whose tiles keep what they show until they're done.
    private(set) var running: Set<QuickTile> = []
    /// Whether it reads and changes the Mac, which a scene's sample doesn't.
    @ObservationIgnored private var acts = true
    @ObservationIgnored private var popupDetailsLoaded = false
    /// The tile whose details a scene draws open.
    @ObservationIgnored private(set) var opensExpanded: QuickTile?

    init() {
        keepAwake = KeepAwake()
        displays = DisplayControls()
    }

    /// Quick toggles showing these, which never read or change the Mac, for drawing scenes.
    init(sample states: [QuickTile: Bool], displays: DisplayControls, nightShiftStrength: Double?,
         keepAwake: KeepAwakeState, pickedColor: NSColor?, ejectable: [DiskVolume], networks: [WiFiNetwork]?, scanning: Bool,
         localAddress: (interface: String, address: String)?, publicAddress: String?, speedTest: NetworkDetails.SpeedTest?,
         expanded: QuickTile?, bluetoothDevices: [BluetoothDevice]? = nil,
         bluetoothConnection: BluetoothConnection = BluetoothConnection()) {
        self.states = states
        self.displays = displays
        self.nightShiftStrength = nightShiftStrength
        self.localAddress = localAddress
        self.publicAddress = publicAddress
        self.speedTest = speedTest
        bluetoothAccess = .allowedAlways
        self.bluetoothDevices = bluetoothDevices
        self.bluetoothConnection = bluetoothConnection
        self.keepAwake = KeepAwake(sample: keepAwake)
        self.pickedColor = pickedColor
        self.ejectable = ejectable
        self.networks = networks
        self.scanning = scanning
        opensExpanded = expanded
        acts = false
        popupDetailsLoaded = true
    }

    /// Populates toggle states and popup-only network/Night Shift details before the Quick Toggles panel's first frame.
    func prepareForPopup() {
        guard acts, !popupDetailsLoaded else { return }
        read()
    }

    /// Reads every toggle now and each second after, until the panel closes and cancels it: macOS posts nothing when
    /// most of them change.
    func follow(includeBluetooth: Bool = false, includeHDR: Bool = false) async {
        guard acts else { return }
        error = nil
        readEjectable()
        if includeHDR { hdrPanels += 1 }
        displays.read(includeHDR: includeHDR)
        // A display plugged in or out, or given another resolution elsewhere.
        let observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                                              queue: .main) { [displays] _ in
            MainActor.assumeIsolated { displays.read(includeHDR: includeHDR) }
        }
        defer {
            NotificationCenter.default.removeObserver(observer)
            if includeHDR {
                hdrPanels -= 1
                if hdrPanels == 0 { displays.clearHDR() }
            }
        }
        while !Task.isCancelled {
            read()
            displays.readBuiltIn()
            if includeBluetooth, !bluetoothConnection.isBusy,
               bluetoothAccess == .allowedAlways, bluetoothDevices != nil, states[.bluetooth] == true {
                refreshPairedBluetoothDevices()
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    /// Reads each toggle's state now, for the command palette and Autopilot, skipping popup-only network and Night Shift
    /// strength reads.
    func readStates(includeMicrophone: Bool = true) {
        readToggleStates(includeMicrophone: includeMicrophone)
    }

    /// Reads toggle states with preferences, Bluetooth and CoreAudio off the main thread, then merges CoreBrightness
    /// on the main actor. Returns whether `states` changed.
    @discardableResult
    func refreshStatesAsync(includeMicrophone: Bool = true) async -> Bool {
        guard acts else { return false }
        let background = try? await BlockingWork.run {
            Self.readBackgroundToggleStates(includeMicrophone: includeMicrophone)
        }
        guard let background else { return false }
        return applyToggleStates(background.states, bluetoothAccess: background.bluetoothAccess,
                                 includeMicrophone: includeMicrophone)
    }

    private func read() {
        readToggleStates(includeMicrophone: true)
        readPopupDetails()
    }

    private func readToggleStates(includeMicrophone: Bool = true) {
        let background = Self.readBackgroundToggleStates(includeMicrophone: includeMicrophone)
        _ = applyToggleStates(background.states, bluetoothAccess: background.bluetoothAccess,
                              includeMicrophone: includeMicrophone)
    }

    private func applyToggleStates(_ backgroundStates: [QuickTile: Bool], bluetoothAccess access: CBManagerAuthorization,
                                   includeMicrophone: Bool) -> Bool {
        var states = backgroundStates
        if !includeMicrophone, let existing = self.states[.microphone] {
            states[.microphone] = existing
        }
        states[.nightShift] = PrivateAPI.nightShiftEnabled()
        states[.trueTone] = PrivateAPI.trueTone("available") == true ? PrivateAPI.trueTone("enabled") : nil
        if access != bluetoothAccess {
            bluetoothAccess = access
            if access != .allowedAlways, bluetoothDevices != nil { bluetoothDevices = nil }
            if [.denied, .restricted].contains(access) { _ = bluetoothConnection.handle(.cleared) }
        }
        for tile in running { states[tile] = self.states[tile] }
        guard states != self.states else { return false }
        self.states = states
        return true
    }

    private nonisolated static func readBackgroundToggleStates(includeMicrophone: Bool) -> (states: [QuickTile: Bool], bluetoothAccess: CBManagerAuthorization) {
        var states: [QuickTile: Bool] = [
            .darkMode: preference("AppleInterfaceStyle", in: kCFPreferencesAnyApplication as String) == "Dark",
            .dockAutohide: flag("autohide", in: "com.apple.dock") ?? false,
            .desktopIcons: !(flag("CreateDesktop", in: "com.apple.finder") ?? true),
            .hiddenFiles: flag("AppleShowAllFiles", in: "com.apple.finder", synchronize: false) ?? false
        ]
        if includeMicrophone {
            states[.microphone] = AudioMonitor.isMuted(input: true)
        }
        let access = CBManager.authorization
        // Reading the power through IOBluetooth asks for access, so until it's allowed the bluetooth provider's shows.
        if access == .allowedAlways, let power = PrivateAPI.bluetoothPowerState { states[.bluetooth] = power() == 1 }
        return (states, access)
    }

    private func readPopupDetails() {
        popupDetailsLoaded = true
        let warmth = PrivateAPI.nightShiftStrength()
        if warmth != nightShiftStrength { nightShiftStrength = warmth }
        let ipv4 = NetworkDetails.globalIPv4()
        let local = ipv4.local
        if local?.address != localAddress?.address || local?.interface != localAddress?.interface { localAddress = local }
        let network = Self.network(local, router: ipv4.router)
        if network != self.network {
            self.network = network
            publicAddress = nil
            speedTest = nil
        }
    }

    /// What tells the network through `local` apart, so a result from another one is dropped: two networks can hand out
    /// the same address, so the router and the Wi-Fi network's name, which Location Services allows, count too.
    private static func network(_ local: (interface: String, address: String)?, router: String?) -> [String?] {
        [local?.interface, local?.address, router, local.flatMap { CWWiFiClient.shared().interface(withName: $0.interface)?.ssid() }]
    }

    private static func currentNetwork() -> [String?] {
        let ipv4 = NetworkDetails.globalIPv4()
        return network(ipv4.local, router: ipv4.router)
    }

    /// Turns `tile` off when `on`, as it shows now, or on. Its work ends with why it failed, if it did.
    @discardableResult
    func toggle(_ tile: QuickTile, from on: Bool) -> Task<String?, Never>? {
        guard acts, !running.contains(tile) else { return nil }
        states[tile] = !on
        return run(tile) { try await self.set(tile, !on) }
    }

    private func set(_ tile: QuickTile, _ on: Bool) async throws {
        switch tile {
        case .darkMode: try await Self.tell("System Events", "tell appearance preferences to set dark mode to \(on)")
        case .dockAutohide: try await Self.tell("System Events", "tell dock preferences to set autohide to \(on)")
        case .desktopIcons: try await Self.setFinderFlag("CreateDesktop", !on)
        case .hiddenFiles: try await Self.setFinderFlag("AppleShowAllFiles", on)
        case .nightShift:
            if !PrivateAPI.setNightShift(on) { throw CommandFailure(message: "macOS didn't change Night Shift.") }
        case .trueTone:
            if !PrivateAPI.setTrueTone(on) { throw CommandFailure(message: "macOS didn't change True Tone.") }
        case .bluetooth:
            // The first time, macOS asks whether StableBar may use Bluetooth.
            if !on {
                _ = bluetoothConnection.handle(.cleared)
                bluetoothRefreshTask?.cancel()
                bluetoothRefreshTask = nil
                bluetoothReadGeneration &+= 1
                bluetoothReadInFlight = false
            }
            if let set = PrivateAPI.setBluetoothPowerState { try await BlockingWork.run { set(on ? 1 : 0) } }
            if on { refreshPairedBluetoothDevices(force: true) }
        case .microphone: try AudioMonitor.setMuted(on, input: true)
        default: break
        }
    }

    func setMirrored(_ on: Bool) {
        attempt { try displays.setMirrored(on) }
    }

    func setMode(_ mode: DisplayModeOption, of display: CGDirectDisplayID) {
        attempt { try displays.setMode(mode, of: display) }
    }

    func setHDR(_ on: Bool, of display: CGDirectDisplayID) {
        guard acts, !running.contains(.brightness) else { return }
        run(.brightness) { try await self.displays.setHDR(on, of: display) }
    }

    private func attempt(_ change: () throws -> Void) {
        do {
            try change()
            error = nil
        } catch let failure {
            error = errorMessage(failure)
        }
    }

    func setNightShiftStrength(_ level: Double) {
        guard acts else { return }
        if PrivateAPI.setNightShiftStrength(level) { nightShiftStrength = level } else { error = "macOS didn't change Night Shift’s warmth." }
    }

    /// Asks `NetworkDetails.publicAddressService` for the public address, only when the person asks.
    func showPublicAddress() {
        guard acts, !fetchesPublicAddress else { return }
        fetchesPublicAddress = true
        let started = Self.currentNetwork()
        Task {
            do {
                let address = try await NetworkDetails.publicAddress()
                if Self.currentNetwork() == started { publicAddress = address }
            } catch let failure {
                error = errorMessage(failure)
            }
            fetchesPublicAddress = false
        }
    }

    func testSpeed() {
        guard acts, !testsSpeed else { return }
        testsSpeed = true
        let started = Self.currentNetwork()
        Task {
            do {
                let test = try await NetworkDetails.speedTest()
                if Self.currentNetwork() == started { speedTest = test }
            } catch let failure {
                error = errorMessage(failure)
            }
            testsSpeed = false
        }
    }

    /// Runs a tool, and returns its work when it can fail, which ends with why it failed, if it did.
    @discardableResult
    func press(_ tile: QuickTile) -> Task<String?, Never>? {
        guard acts, !running.contains(tile) else { return nil }
        switch tile {
        case .doNotDisturb:
            return run(tile) { try Self.pressDoNotDisturbKey() }
        case .lockScreen:
            let failure = lockScreen()
            error = failure
            return Task { failure }
        case .sleepDisplay:
            return run(tile) { _ = try await runCommand("/usr/bin/pmset", arguments: ["displaysleepnow"]) }
        case .screenSaver:
            OpenTarget("com.apple.ScreenSaver.Engine")!.open()
        case .screenshot:
            OpenTarget("com.apple.screenshot.launcher")!.open()
        case .colorPicker:
            NSColorSampler().show { [weak self] color in
                guard let color = color?.usingColorSpace(.sRGB) else { return }
                MainActor.assumeIsolated {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(Self.hex(color), forType: .string)
                    self?.showPicked(color)
                }
            }
        case .cameraMirror:
            return run(tile) { try await self.camera.toggle() }
        case .clearClipboard:
            NSPasteboard.general.clearContents()
            flash(tile)
        case .hideApps:
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular { app.hide() }
        case .emptyTrash:
            return run(tile) { try await Self.tell("Finder", "empty trash") }
        case .ejectDisks:
            // Read now: the command palette presses it without the panel, which reads them while it's open.
            return run(tile) {
                let volumes = try await BlockingWork.run { try SystemVolumes().read() }.others.filter(\.ejectable)
                try await Self.ejectDrives(of: volumes, with: .live)
            }
        default:
            break
        }
        return nil
    }

    /// Presses the Do Not Disturb key, F6 on Apple's keyboards: macOS has no call that switches a Focus, nor one that tells
    /// whether one is on.
    private static func pressDoNotDisturbKey() throws {
        guard AXIsProcessTrusted() else {
            throw CommandFailure(message: "Allow StableBar in System Settings → Privacy & Security → \(MacOSVersion().accessibilityName) to switch Do Not Disturb.")
        }
        for keyDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 178, keyDown: keyDown) else {
                throw CommandFailure(message: "macOS couldn't send the Do Not Disturb key. Try again.")
            }
            event.flags = .maskSecondaryFn
            event.post(tap: .cghidEventTap)
        }
    }

    /// Ejects the drives of `volumes`, each once since ejecting a drive ejects its other volumes too, and then says which
    /// it couldn't.
    static func ejectDrives(of volumes: [DiskVolume], with ejector: VolumeEjector) async throws {
        var drives = Set<String>()
        var failures: [String] = []
        for volume in volumes where volume.drive.map({ drives.insert($0).inserted }) ?? true {
            do {
                try await ejector.eject(volume.path, .drive)
            } catch {
                failures.append("\(volume.name): \(errorMessage(error))")
            }
        }
        if !failures.isEmpty { throw CommandFailure(message: failures.joined(separator: "\n")) }
    }

    private func showPicked(_ color: NSColor) {
        pickedColor = color
        Task {
            try? await Task.sleep(for: .seconds(4))
            if pickedColor == color { pickedColor = nil }
        }
    }

    private func flash(_ tile: QuickTile) {
        done = tile
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if done == tile { done = nil }
        }
    }

    private func readEjectable() {
        Task {
            ejectable = (try? await BlockingWork.run { try SystemVolumes().read() })?.others.filter(\.ejectable) ?? []
        }
    }

    /// Runs `work` for `tile`, shows why it failed, and reads again once it's done. The task ends with why it failed, if
    /// it did, since `error` may have changed by the time its caller looks.
    @discardableResult
    private func run(_ tile: QuickTile, _ work: @escaping () async throws -> Void) -> Task<String?, Never> {
        running.insert(tile)
        return Task {
            var failure: String?
            do {
                try await work()
                error = nil
                if tile.group == .tools { flash(tile) }
            } catch let caught {
                failure = errorMessage(caught)
                error = failure
            }
            running.remove(tile)
            read()
            if tile == .ejectDisks { readEjectable() }
            return failure
        }
    }

    /// Shows the networks nearby at once, from the last scan or else CoreWLAN's, then scans again.
    func showNetworks() {
        guard acts else { return }
        if networks == nil, let interface = CWWiFiClient.shared().interface(), let cached = interface.cachedScanResults() {
            networks = WiFiNetwork.list(Self.networks(cached, on: interface), joined: interface.ssid())
        }
        scan()
    }

    /// Scans for the networks nearby, which CoreWLAN blocks for a few seconds, and updates the list in place.
    private func scan() {
        guard !scanning else { return }
        scanning = true
        Task {
            do {
                let (found, joined) = try await BlockingWork.run {
                    guard let interface = CWWiFiClient.shared().interface() else { throw CommandFailure(message: "This Mac has no Wi-Fi.") }
                    return (Self.networks(try interface.scanForNetworks(withName: nil), on: interface), interface.ssid())
                }
                networks = WiFiNetwork.merged(networks ?? [], with: found, joined: joined)
                error = nil
            } catch let failure {
                error = errorMessage(failure)
            }
            scanning = false
        }
    }

    /// The networks in `found` that have a name, which CoreWLAN gives only with Location access, saved or not.
    private nonisolated static func networks(_ found: Set<CWNetwork>, on interface: CWInterface) -> [WiFiNetwork] {
        let known = Set((interface.configuration()?.networkProfiles.array as? [CWNetworkProfile] ?? []).compactMap(\.ssid))
        return found.compactMap { network in
            guard let ssid = network.ssid, !ssid.isEmpty else { return nil }
            return WiFiNetwork(ssid: ssid, rssi: network.rssiValue, secure: !network.supportsSecurity(.none), known: known.contains(ssid))
        }
    }

    func choose(_ network: WiFiNetwork) { perform(join.handle(.choose(network))) }
    func submit(password: String) { perform(join.handle(.submit(password: password))) }
    func cancelJoin() { _ = join.handle(.cancel) }

    func bluetoothDeviceList(from provider: ScriptOutput?) -> [BluetoothDevice] {
        BluetoothDevice.merged(paired: bluetoothDevices, provider: Bluetooth.devices(from: provider), recentOrder: bluetoothRecentOrder,
                               settled: bluetoothConnection.settled)
    }

    /// Reads paired devices from IOBluetooth only when access is already granted, so opening the popup never prompts.
    func showBluetoothDevices() {
        refreshPairedBluetoothDevices()
    }

    func closeBluetoothDevices() {
        _ = bluetoothConnection.handle(.closed)
    }

    func reconcileBluetooth(from provider: ScriptOutput?) {
        _ = bluetoothConnection.handle(.providerRead(Bluetooth.devices(from: provider)))
        _ = bluetoothConnection.handle(.reconcile(bluetoothDeviceList(from: provider)))
    }

    private func refreshPairedBluetoothDevices(force: Bool = false) {
        guard acts else { return }
        let access = CBManager.authorization
        if access != bluetoothAccess { bluetoothAccess = access }
        guard access == .allowedAlways else {
            if bluetoothDevices != nil { bluetoothDevices = nil }
            return
        }
        if !force && (bluetoothReadInFlight || bluetoothConnection.isBusy) { return }
        bluetoothReadInFlight = true
        bluetoothReadGeneration &+= 1
        let generation = bluetoothReadGeneration
        Task { [weak self] in
            let result = try? await BlockingWork.run { Self.readPairedBluetoothDevicesPassive() }
            guard let self, self.bluetoothReadGeneration == generation else { return }
            self.bluetoothReadInFlight = false
            guard let result else { return }
            if result.access != self.bluetoothAccess { self.bluetoothAccess = result.access }
            guard let found = result.devices else {
                if result.access != .allowedAlways, self.bluetoothDevices != nil { self.bluetoothDevices = nil }
                return
            }
            if found != self.bluetoothDevices { self.bluetoothDevices = found }
            _ = self.bluetoothConnection.handle(.reconcile(found))
        }
    }

    /// Connects or disconnects `device` via IOBluetooth. Returns `false` if Bluetooth access is denied or restricted.
    @discardableResult
    func toggleBluetoothDevice(_ device: BluetoothDevice, onRefresh: @escaping @MainActor () -> Void) -> Bool {
        let access = CBManager.authorization
        if access != bluetoothAccess { bluetoothAccess = access }
        guard ![.denied, .restricted].contains(access) else { return false }
        guard acts else { return true }
        let effects = bluetoothConnection.handle(.toggle(device))
        for effect in effects {
            let operation: UInt64, id: String, address: String, name: String, connect: Bool
            switch effect {
            case let .connect(op, deviceID, deviceAddress, deviceName):
                (operation, id, address, name, connect) = (op, deviceID, deviceAddress, deviceName, true)
            case let .disconnect(op, deviceID, deviceAddress, deviceName):
                (operation, id, address, name, connect) = (op, deviceID, deviceAddress, deviceName, false)
            case .applySuccess, .refreshPaired, .expireHold:
                continue
            }
            // Invalidate any in-flight paired-device read started before this toggle so it cannot revert the result.
            bluetoothReadGeneration &+= 1
            bluetoothReadInFlight = false
            Task { [weak self] in
                do {
                    let (confirmed, updated) = try await BlockingWork.run {
                        (try Self.setBluetoothConnection(address: address, name: name, connect: connect),
                         Self.readPairedBluetoothDevices())
                    }
                    if !confirmed, !(await Self.confirmChange(to: connect, of: id) {
                        (try? await Bluetooth.read()).map(Bluetooth.devices(from:))
                    }) {
                        throw CommandFailure(message: BluetoothConnection.failureMessage(connect ? .connect : .disconnect, name: name))
                    }
                    guard let self else { return }
                    let updatedAccess = CBManager.authorization
                    if updatedAccess != self.bluetoothAccess { self.bluetoothAccess = updatedAccess }
                    if [.denied, .restricted].contains(updatedAccess) {
                        _ = self.bluetoothConnection.handle(.denied(operation: operation))
                        self.bluetoothDevices = nil
                        return
                    }
                    let outcome = self.bluetoothConnection.handle(.succeeded(operation: operation, id: id, connected: connect))
                    guard outcome.contains(.applySuccess(id: id, connected: connect)) else { return }
                    for case let .expireHold(holdOperation, holdID) in outcome {
                        Task { [weak self] in
                            try? await Task.sleep(for: Self.bluetoothHoldLimit)
                            _ = self?.bluetoothConnection.handle(.holdExpired(operation: holdOperation, id: holdID))
                        }
                    }
                    self.bluetoothReadGeneration &+= 1
                    self.bluetoothReadInFlight = false
                    if let updated {
                        let settled = updated.map { $0.id == id ? $0.withConnected(connect) : $0 }
                        if settled != self.bluetoothDevices { self.bluetoothDevices = settled }
                    } else if let existing = self.bluetoothDevices {
                        let settled = existing.map { $0.id == id ? $0.withConnected(connect) : $0 }
                        if settled != existing { self.bluetoothDevices = settled }
                    }
                    let now = Date.now.timeIntervalSince1970
                    self.bluetoothRecentOrder[id] = max(now, (self.bluetoothRecentOrder.values.max() ?? 0) + 0.001)
                    onRefresh()
                    if connect {
                        self.bluetoothRefreshTask?.cancel()
                        self.bluetoothRefreshTask = Task { [weak self] in
                            try? await Task.sleep(for: .seconds(1.5))
                            guard !Task.isCancelled, self != nil else { return }
                            onRefresh()
                        }
                    }
                } catch let failure {
                    guard let self else { return }
                    let updatedAccess = CBManager.authorization
                    if updatedAccess != self.bluetoothAccess { self.bluetoothAccess = updatedAccess }
                    if [.denied, .restricted].contains(updatedAccess) {
                        _ = self.bluetoothConnection.handle(.denied(operation: operation))
                        self.bluetoothDevices = nil
                        return
                    }
                    let outcome = self.bluetoothConnection.handle(.failed(operation: operation, id: id, message: errorMessage(failure)))
                    if outcome.contains(.refreshPaired) {
                        self.refreshPairedBluetoothDevices(force: true)
                        onRefresh()
                    }
                }
            }
        }
        return true
    }

    /// Reads the devices until one reading shows `id` in the requested state, at most `attempts` times. A headset's
    /// audio stops at once, but its link takes about two seconds more to close, and `system_profiler` lists it until then.
    /// A failed read has nothing to contradict the change, so it confirms it.
    static func confirmChange(to connected: Bool, of id: String, attempts: Int = 10, interval: Duration = .milliseconds(500),
                              read: () async -> [BluetoothDevice]?) async -> Bool {
        for attempt in 0..<attempts {
            if attempt > 0 { try? await Task.sleep(for: interval) }
            guard let devices = await read() else { return true }
            if BluetoothConnection.reading(devices, confirms: connected, for: id) { return true }
        }
        return false
    }

    private nonisolated static func readPairedBluetoothDevicesPassive() -> (access: CBManagerAuthorization, devices: [BluetoothDevice]?) {
        let access = CBManager.authorization
        guard access == .allowedAlways else { return (access, nil) }
        return (access, readPairedBluetoothDevices())
    }

    private nonisolated static func readPairedBluetoothDevices() -> [BluetoothDevice]? {
        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return nil }
        return paired.compactMap { device in
            let rawAddress = device.addressString ?? ""
            let address = rawAddress.isEmpty ? nil : BluetoothDevice.normalize(address: rawAddress)
            let name = device.nameOrAddress ?? rawAddress
            guard !name.isEmpty else { return nil }
            let id = address ?? name
            let icon = Bluetooth.icon(majorClass: device.deviceClassMajor, minorClass: device.deviceClassMinor, name: name)
            return BluetoothDevice(
                id: id,
                address: address,
                name: name,
                icon: icon,
                connected: device.isConnected(),
                battery: "",
                batteryDetail: "",
                level: nil,
                lastUsed: device.recentAccessDate()?.timeIntervalSince1970
            )
        }
    }

    /// Returns whether IOBluetooth shows the new state; when it doesn't, a `system_profiler` reading has to.
    private nonisolated static func setBluetoothConnection(address: String, name: String, connect: Bool) throws -> Bool {
        let normalized = BluetoothDevice.normalize(address: address)
        let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
        guard let device = paired.first(where: { $0.addressString.map(BluetoothDevice.normalize(address:)) == normalized }) else {
            throw CommandFailure(message: "Couldn’t find \(name).")
        }
        if connect {
            if device.isConnected() { return true }
            let status = device.openConnection()
            if device.isConnected() { return true }
            if status != kIOReturnSuccess { throw CommandFailure(message: BluetoothConnection.failureMessage(.connect, name: name)) }
            return false
        }
        // `isConnected()` can say false for a device that is connected (#1136), so close it either way.
        let wasConnected = device.isConnected()
        let status = device.closeConnection()
        guard wasConnected else { return false }
        if !device.isConnected() { return true }
        if status != kIOReturnSuccess { throw CommandFailure(message: BluetoothConnection.failureMessage(.disconnect, name: name)) }
        return false
    }

    private func perform(_ effects: [WiFiJoin.Effect]) {
        guard acts else { return }
        for case let .join(ssid, password) in effects {
            Task {
                do {
                    try await BlockingWork.run {
                        guard let interface = CWWiFiClient.shared().interface(),
                              let network = try interface.scanForNetworks(withName: ssid).max(by: { $0.rssiValue < $1.rssiValue }) else {
                            throw CommandFailure(message: "\(ssid) is out of range.")
                        }
                        try interface.associate(to: network, password: password)
                    }
                    _ = join.handle(.joined)
                    scan()
                } catch let failure {
                    _ = join.handle(.failure(failure))
                }
            }
        }
    }

    /// An sRGB color as `#RRGGBB`.
    static func hex(_ color: NSColor) -> String {
        String(format: "#%02X%02X%02X", Int((color.redComponent * 255).rounded()), Int((color.greenComponent * 255).rounded()),
               Int((color.blueComponent * 255).rounded()))
    }

    /// Another app's preference, read again rather than from the cache: Finder, the Dock and System Settings write them.
    private nonisolated static func preference(_ key: String, in domain: String) -> String? {
        CFPreferencesAppSynchronize(domain as CFString)
        return CFPreferencesCopyAppValue(key as CFString, domain as CFString) as? String
    }

    /// Another app's preference as a flag, however it was written, such as `YES` by `defaults write`; nil when unset.
    private nonisolated static func flag(_ key: String, in domain: String, synchronize: Bool = true) -> Bool? {
        if synchronize { CFPreferencesAppSynchronize(domain as CFString) }
        var valid: DarwinBoolean = false
        let value = CFPreferencesGetAppBooleanValue(key as CFString, domain as CFString, &valid)
        return valid.boolValue ? value : nil
    }

    /// Sends `command` to `app` through AppleScript, which macOS asks the person to allow once per app.
    private static func tell(_ app: String, _ command: String) async throws {
        _ = try await runCommand("/usr/bin/osascript", arguments: ["-e", "tell application \"\(app)\" to \(command)"], timeout: 120)
    }

    /// Finder reads its preferences only as it starts, so this restarts it while it runs: macOS opens it again after it
    /// quits this way.
    private static func setFinderFlag(_ key: String, _ value: Bool) async throws {
        CFPreferencesSetAppValue(key as CFString, value as CFBoolean, "com.apple.finder" as CFString)
        CFPreferencesAppSynchronize("com.apple.finder" as CFString)
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").isEmpty else { return }
        _ = try await runCommand("/usr/bin/killall", arguments: ["Finder"])
    }
}
