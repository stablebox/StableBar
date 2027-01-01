import SwiftUI

extension EnvironmentValues {
    /// The toggles the Quick toggles' panel shows in place of this Mac's, as in the Store's preview.
    @Entry var quickTogglesSample: QuickToggles?
}

/// The Quick toggles widget's panel, in cards like the Sound details' and in the theme's colors. A tile this Mac can't use
/// hides.
struct QuickTogglesDetails: View {
    let tiles: [QuickTile]
    let style: WidgetStyle
    let context: BlockContext
    let appearance: WidgetAppearance
    private let toggles: QuickToggles
    /// Wi-Fi, Bluetooth, the network or Keep awake, whose details show.
    @State private var expanded: QuickTile?
    /// The display whose resolutions show.
    @State private var expandedDisplay: CGDirectDisplayID?
    @State private var confirmsTrash = false
    /// Whether Bluetooth's button was clicked while macOS doesn't let StableBar turn it on or off.
    @State private var explainsBluetooth = false
    /// Whether the Bluetooth list shows paired devices beyond the five most recently used.
    @State private var showsAllBluetoothDevices = false
    /// Whether Keep awake lists the apps it can wait for.
    @State private var choosesApp = false
    @State private var password = ""
    /// Each wide toggle's frame in its card, which its details grow out of.
    @State private var pillFrames: [QuickTile: CGRect] = [:]
    /// Keeps the last picked colour visible while its banner collapses after `toggles.pickedColor` clears.
    @State private var lastPickedColor: NSColor?
    @FocusState private var typesPassword: Bool
    @Environment(\.fixedDate) private var fixedDate

    init(tiles: [QuickTile], style: WidgetStyle, context: BlockContext, appearance: WidgetAppearance, toggles: QuickToggles) {
        self.tiles = tiles
        self.style = style
        self.context = context
        self.appearance = appearance
        self.toggles = toggles
        toggles.prepareForPopup()
        // A join left asking for a password opens with the networks shown.
        _expanded = State(initialValue: toggles.opensExpanded ?? (toggles.join.mode == .idle ? nil : .wifi))
        _expandedDisplay = State(initialValue: toggles.displays.opensExpanded)
        _lastPickedColor = State(initialValue: toggles.pickedColor)
    }

    var body: some View {
        let shown = tiles.filter(isShown)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(groups(of: shown), id: \.self) { group in
                let members = shown.filter { $0.group == group }
                switch group {
                case .connectivity: connectivity(members)
                case .keepAwake: keepAwakeCard
                case .display: displayCard(members)
                case .system: card { switches(members) }
                case .tools: tools(members)
                }
            }
            if let error = toggles.error {
                Label(error, systemImage: "exclamationmark.triangle").font(.system(size: 11)).opacity(0.7)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(appearance.foreground)
        .tint(appearance.accent)
        .task {
            if tiles.contains(.bluetooth) {
                context.refreshProvider(DataSourceType.bluetooth.name)
                toggles.showBluetoothDevices()
            }
            await toggles.follow(includeBluetooth: tiles.contains(.bluetooth), includeHDR: tiles.contains(.brightness))
        }
        .onChange(of: bluetooth) { _, output in
            guard tiles.contains(.bluetooth) else { return }
            toggles.showBluetoothDevices()
            toggles.reconcileBluetooth(from: output)
        }
        .onDisappear {
            toggles.closeBluetoothDevices()
        }
        .onChange(of: toggles.bluetoothAccess) { _, access in
            if access == .denied { explainsBluetooth = true }
        }
    }

    /// The groups of `shown`, in the order their first tile comes.
    private func groups(of shown: [QuickTile]) -> [QuickTile.Group] {
        var groups: [QuickTile.Group] = []
        for tile in shown where !groups.contains(tile.group) { groups.append(tile.group) }
        return groups
    }

    private func isShown(_ tile: QuickTile) -> Bool {
        switch tile {
        case .wifi: wifi != nil
        case .bluetooth: bluetooth != nil
        case .network, .keepAwake: true
        case .brightness: !toggles.displays.displays.isEmpty
        case .mirror: toggles.displays.displays.count > 1
        case .lockScreen: PrivateAPI.lockScreenImmediate != nil
        case .ejectDisks: !toggles.ejectable.isEmpty
        case _ where tile.group == .tools: true
        default: toggles.states[tile] != nil
        }
    }

    private var wifi: [String: String]? { context.providerOutput(DataSourceType.wifi.name).map { $0.fields ?? [:] } }
    /// The bluetooth provider's power and devices, which macOS shares without the access turning Bluetooth on or off needs.
    private var bluetooth: ScriptOutput? { context.providerOutput(DataSourceType.bluetooth.name) }
    private var mergedBluetoothDevices: [BluetoothDevice] {
        isOn(.bluetooth) ? toggles.bluetoothDeviceList(from: bluetooth) : []
    }
    private var connectedBluetoothDevices: [BluetoothDevice] {
        mergedBluetoothDevices.filter(\.connected)
    }

    /// The cards' corners, which the highlights inside them share, from the theme's.
    private var cardRadius: Double { max(appearance.cornerRadius - 2, 0) }

    private static let cardSpace = "quick-toggles-card"

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .coordinateSpace(.named(Self.cardSpace))
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: cardRadius).fill(appearance.foreground.opacity(0.07)))
    }

    private func isOn(_ tile: QuickTile) -> Bool {
        switch tile {
        case .wifi: wifi?["power"] == "on"
        case .bluetooth: toggles.states[.bluetooth] ?? (bluetooth?.fields?["power"] == "on")
        case .keepAwake: toggles.keepAwake.state.mode != .off
        case .mirror: toggles.displays.mirrored
        default: toggles.states[tile] == true
        }
    }

    /// What a wide toggle says under its name.
    private func status(_ tile: QuickTile) -> String {
        switch tile {
        case .wifi:
            let name = wifi?["ssid"] ?? ""
            return !isOn(.wifi) ? "Off" : !name.isEmpty ? name : wifi?["rssi"] != nil ? "Connected" : "Not connected"
        case .bluetooth:
            guard isOn(.bluetooth) else { return "Off" }
            let connected = connectedBluetoothDevices
            if connected.isEmpty { return "On" }
            if connected.count == 1 {
                return expanded == .bluetooth ? "1 device" : connected[0].name
            }
            return "\(connected.count) devices"
        case .network:
            return toggles.localAddress?.address ?? "Offline"
        case .keepAwake:
            let state = toggles.keepAwake.state
            switch state.mode {
            case .off: return "Off"
            case _ where state.holding == nil: return "Paused on battery"
            case .on(.minutes, _):
                let minutes = state.minutesLeft(at: fixedDate ?? .now)!
                return minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min left" : "\(minutes) min left"
            case let .on(.appQuits(app), _): return "Until \(app.name) quits"
            case .on: return "Until turned off"
            }
        default:
            return isOn(tile) ? "On" : "Off"
        }
    }

    /// Optional tinted suffix beside a wide toggle's status, such as Bluetooth's lowest connected battery while collapsed.
    private func statusSuffix(_ tile: QuickTile) -> (text: String, color: Color)? {
        guard tile == .bluetooth, isOn(.bluetooth), expanded != .bluetooth else { return nil }
        guard let lowest = connectedBluetoothDevices.compactMap(\.level).min() else { return nil }
        return ("· \(lowest)%", batteryColor(level: lowest, defaultOpacity: 0.6))
    }

    private func batteryColor(level: Int?, defaultOpacity: Double) -> Color {
        guard let level else { return appearance.foreground.opacity(defaultOpacity) }
        if level <= 10 { return context.stateAccents["critical"] ?? .red }
        if level <= 20 { return context.stateAccents["warning"] ?? .orange }
        return appearance.foreground.opacity(defaultOpacity)
    }

    private func toggle(_ tile: QuickTile) {
        switch tile {
        case .wifi: context.runAction(.set(.wifiPower), ["VALUE": String(!isOn(.wifi))])
        case .keepAwake: if isOn(.keepAwake) { toggles.keepAwake.turnOff() } else { toggles.keepAwake.turnOn(.turnedOff) }
        case .network: expand(.network)
        case .mirror: toggles.setMirrored(!isOn(.mirror))
        case .bluetooth:
            guard ![.denied, .restricted].contains(toggles.bluetoothAccess) else {
                explainsBluetooth = true
                return
            }
            let change = toggles.toggle(.bluetooth, from: isOn(.bluetooth))
            Task {
                _ = await change?.value
                context.refreshProvider(DataSourceType.bluetooth.name)
                if toggles.bluetoothAccess == .denied { explainsBluetooth = true }
            }
        default: toggles.toggle(tile, from: isOn(tile))
        }
    }

    /// Shows or hides the details of Wi-Fi, Bluetooth, the network or Keep awake.
    private func expand(_ tile: QuickTile) {
        expanded = expanded == tile ? nil : tile
        if expanded == .wifi { toggles.showNetworks() }
        if expanded == .bluetooth {
            toggles.showBluetoothDevices()
            context.refreshProvider(DataSourceType.bluetooth.name)
        }
    }

    private func expandable(_ tile: QuickTile) -> Bool {
        tile == .keepAwake || tile == .network || isOn(tile)
    }

    // MARK: Cards

    private func connectivity(_ members: [QuickTile]) -> some View {
        card {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(runs(members, apart: .network), id: \.self) { run in
                        if run == [.network] {
                            pill(.network)
                        } else {
                            HStack(spacing: 8) { ForEach(run, id: \.self) { pill($0) } }
                        }
                    }
                }
                CollapsibleDetails(open: explainsBluetooth, radius: cardRadius, topGap: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Allow StableBar under Bluetooth to connect devices or turn it on or off from here.").font(.system(size: 11)).opacity(0.6)
                            .fixedSize(horizontal: false, vertical: true)
                        link("Privacy & Security…", "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")
                    }
                }
                ForEach(members, id: \.self) { details(of: $0, topGap: 10) }
            }
        }
    }

    private var keepAwakeCard: some View {
        card {
            VStack(alignment: .leading, spacing: 0) {
                if case .on(.minutes, _) = toggles.keepAwake.state.mode {
                    // Counts the minutes left down while the panel stays open.
                    TimelineView(.periodic(from: .now, by: 30)) { _ in pill(.keepAwake) }
                } else {
                    pill(.keepAwake)
                }
                details(of: .keepAwake, topGap: 10)
            }
        }
    }

    private func details(of tile: QuickTile, topGap: Double) -> some View {
        ExpandingDetails(open: expanded == tile && expandable(tile), tile: pillFrames[tile], space: Self.cardSpace,
                         appearance: appearance, radius: cardRadius, topGap: topGap) {
            switch tile {
            case .wifi: networks(wifi ?? [:])
            case .bluetooth: bluetoothDevices
            case .network: networkDetails
            default: keepAwakeOptions
            }
        }
    }

    /// Each display's brightness, the display's switches, and Night Shift's warmth while it's on.
    private func displayCard(_ members: [QuickTile]) -> some View {
        let warmth = members.contains(.nightShift) && isOn(.nightShift) ? toggles.nightShiftStrength : nil
        return card {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(runs(members, apart: .brightness), id: \.self) { run in
                        if run == [.brightness] {
                            ForEach(toggles.displays.displays) { display(row: $0) }
                        } else {
                            switches(run)
                        }
                    }
                }
                CollapsibleDetails(open: warmth != nil, radius: cardRadius, topGap: 10) {
                    slider("Night Shift warmth", symbol: QuickTile.nightShift.symbol) {
                        level(warmth ?? toggles.nightShiftStrength ?? 0.5, title: "Night Shift warmth", symbol: "thermometer.sun.fill") {
                            toggles.setNightShiftStrength($0)
                        }
                    }
                }
            }
        }
    }

    /// `members` in their order, `wide`, which a card draws across, alone, and the tiles between in runs.
    private func runs(_ members: [QuickTile], apart wide: QuickTile) -> [[QuickTile]] {
        var runs: [[QuickTile]] = []
        for tile in members {
            if tile == wide || runs.last == nil || runs.last == [wide] { runs.append([tile]) } else { runs[runs.count - 1].append(tile) }
        }
        return runs
    }

    @ViewBuilder private func switches(_ members: [QuickTile]) -> some View {
        if !members.isEmpty {
            // Up to three in a row, four in two.
            rows(members, columns: members.count == 4 ? 2 : min(members.count, 3), spacing: 6) { tile in
                Chip(title: tile.title, symbol: tile.symbol, help: tile.help,
                     on: isOn(tile), radius: min(cardRadius, 8), appearance: appearance) { toggle(tile) }
            }
        }
    }

    /// A display's name, and its resolution, which opens the others, over its brightness.
    private func display(row display: DisplayControls.Display) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            slider(display.name, symbol: display.builtIn ? "laptopcomputer" : "display") {
                level(display.level, title: "\(display.name) brightness", symbol: QuickTile.brightness.symbol) {
                    toggles.displays.setLevel($0, of: display.id)
                }
            } accessory: {
                if display.modes.count > 1, let mode = display.mode {
                    ResolutionButton(label: "\(mode.width) × \(mode.height)", expanded: expandedDisplay == display.id) {
                        expandedDisplay = expandedDisplay == display.id ? nil : display.id
                    }
                }
            }
            if let hdr = display.hdr {
                Chip(title: "HDR", symbol: "sun.max", help: "High Dynamic Range for \(display.name)",
                     on: hdr, radius: min(cardRadius, 8), appearance: appearance) {
                    toggles.setHDR(!hdr, of: display.id)
                }
                .disabled(toggles.displays.changingHDR != nil)
                .overlay(alignment: .trailing) {
                    if toggles.displays.changingHDR == display.id { Spinner(size: 14).padding(.trailing, 8) }
                }
                .padding(.top, 6)
            }
            CollapsibleDetails(open: expandedDisplay == display.id, radius: cardRadius, topGap: 6) {
                VStack(spacing: 2) {
                    ForEach(display.modes) { mode in
                        SoundDeviceRow(name: resolution(mode, among: display.modes), selected: mode == display.mode, radius: cardRadius,
                                       appearance: appearance) { toggles.setMode(mode, of: display.id) }
                    }
                }
                .hoverLens(appearance.foreground.opacity(0.1), cornerRadius: cardRadius)
            }
        }
    }

    /// A mode's size, and at the ends and for the default, what System Settings calls it.
    private func resolution(_ mode: DisplayModeOption, among modes: [DisplayModeOption]) -> String {
        let size = "\(mode.width) × \(mode.height)"
        if mode == modes.first { return "\(size) · Larger Text" }
        if mode == modes.last { return "\(size) · More Space" }
        return mode.isDefault ? "\(size) · Default" : size
    }

    /// A slider under its name.
    private func slider(_ title: String, symbol: String, @ViewBuilder _ slider: () -> some View,
                        @ViewBuilder accessory: () -> some View = { EmptyView() }) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: symbol).frame(width: 14)
                Text(title).lineLimit(1)
                Spacer(minLength: 4)
                accessory()
            }
            .font(.system(size: 11, weight: .medium))
            .opacity(0.7)
            slider()
        }
    }

    private func tools(_ members: [QuickTile]) -> some View {
        card {
            VStack(alignment: .leading, spacing: 0) {
                // Up to 7 in a row, more in two even rows.
                rows(members, columns: members.count > 7 ? (members.count + 1) / 2 : members.count, spacing: 8) { tile in
                    ToolButton(tile: tile, done: toggles.done == tile, busy: toggles.running.contains(tile), appearance: appearance,
                               hover: context.hoverMenuBarItem) { press(tile) }
                }
                CollapsibleDetails(open: confirmsTrash, radius: cardRadius, topGap: 10) { trashQuestion }
                CollapsibleDetails(open: toggles.pickedColor != nil, radius: cardRadius, topGap: 10) {
                    if let color = toggles.pickedColor ?? lastPickedColor {
                        HStack(spacing: 6) {
                            Circle().fill(Color(nsColor: color)).frame(width: 12, height: 12)
                                .overlay(Circle().pixelBorder(appearance.foreground.opacity(0.25)))
                            Text("Copied \(QuickToggles.hex(color))").font(.system(size: 11, weight: .medium)).monospacedDigit()
                        }
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Capsule().fill(appearance.foreground.opacity(0.1)))
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .onChange(of: toggles.pickedColor) { _, color in
            if let color { lastPickedColor = color }
        }
    }

    /// `tiles` in rows of `columns`, each as wide as the others, the last row's too. Not a lazy grid: the popup scrolls its
    /// content, and while its height animates, a lazy grid would drop the tiles its scroll view clips and add them again
    /// apart from their card.
    private func rows<Cell: View>(_ tiles: [QuickTile], columns: Int, spacing: Double,
                                  @ViewBuilder cell: @escaping (QuickTile) -> Cell) -> some View {
        VStack(spacing: spacing) {
            ForEach(Array(stride(from: 0, to: tiles.count, by: columns)), id: \.self) { start in
                let row = tiles[start..<min(start + columns, tiles.count)]
                HStack(spacing: spacing) {
                    ForEach(row, id: \.self) { cell($0).frame(maxWidth: .infinity) }
                    ForEach(row.count..<columns, id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 0) }
                }
            }
        }
    }

    private func press(_ tile: QuickTile) {
        switch tile {
        case .emptyTrash:
            confirmsTrash = true
        case .lockScreen, .sleepDisplay, .screenSaver, .screenshot, .hideApps:
            context.close()
            toggles.press(tile)
        default:
            toggles.press(tile)
        }
    }

    // MARK: Wide toggles

    /// Wi-Fi, Bluetooth or Keep awake as a pill: its button turns it on or off, and its name opens its details.
    private func pill(_ tile: QuickTile) -> some View {
        // Without its private call, Bluetooth still lists its devices, but its button can't turn it on or off.
        let fixed = tile == .bluetooth && PrivateAPI.setBluetoothPowerState == nil
        return HStack(spacing: 8) {
            RoundButton(symbol: tile == .wifi && !isOn(.wifi) ? "wifi.slash" : tile.symbol, active: isOn(tile),
                        label: "\(tile.title): \(status(tile))", appearance: appearance) { toggle(tile) }
                .disabled(fixed)
                .modifier(BarTooltip(text: tile == .network ? (expanded == .network ? "Hide Details" : "Show Details")
                                         : fixed ? "\(tile.title) \(isOn(tile) ? "On" : "Off")"
                                         : "Turn \(tile.title) \(isOn(tile) ? "Off" : "On")", hover: context.hoverMenuBarItem))
            PillLabel(title: tile.title, status: status(tile), statusSuffix: statusSuffix(tile), expanded: expanded == tile,
                      expandable: expandable(tile), radius: cardRadius, appearance: appearance) { expand(tile) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.cardSpace)) } action: { pillFrames[tile] = $0 }
    }

    // MARK: Details

    /// The network joined, then the networks this Mac knows and the others in range, as Control Center lists them. They
    /// show at once from the last scan, and a new scan updates them in place.
    private func networks(_ fields: [String: String]) -> some View {
        let all = toggles.networks ?? []
        let known = all.filter(\.known)
        let others = all.filter { !$0.known }
        return VStack(alignment: .leading, spacing: 2) {
            if let name = fields["ssid"], !name.isEmpty {
                NetworkRow(network: WiFiNetwork(ssid: name, rssi: fields["rssi"].flatMap(Int.init) ?? -100, secure: false, known: true),
                           current: true, joining: false, radius: cardRadius, appearance: appearance) {}
            }
            if fields["access"] != "granted" {
                Text("Allow StableBar under Location Services to see the networks’ names.").font(.system(size: 11)).opacity(0.6)
                    .fixedSize(horizontal: false, vertical: true)
                link("Privacy Settings…", "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")
            } else {
                if !known.isEmpty {
                    sectionTitle("Known Networks")
                    ForEach(known) { network(row: $0) }
                }
                HStack(spacing: 6) {
                    sectionTitle("Other Networks")
                    if toggles.scanning { Spinner().padding(.top, 6) }
                }
                if others.isEmpty, !toggles.scanning {
                    Text("None in range").font(.system(size: 12)).opacity(0.6).padding(.horizontal, 6).padding(.vertical, 4)
                }
                ForEach(others) { network(row: $0) }
            }
            link("Wi-Fi Settings…", "x-apple.systempreferences:com.apple.wifi-settings-extension").padding(.top, 4)
        }
        .hoverLens(appearance.foreground.opacity(0.1), cornerRadius: cardRadius)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .semibold)).opacity(0.6).padding(.horizontal, 6).padding(.top, 6)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func network(row network: WiFiNetwork) -> some View {
        NetworkRow(network: network, current: false, joining: toggles.join.mode == .joining(network.ssid, secured: network.secure),
                   radius: cardRadius, appearance: appearance) {
            // A password typed for one network never goes to another.
            if case let .asking(ssid, _) = toggles.join.mode, ssid != network.ssid { password = "" }
            toggles.choose(network)
        }
        if case let .asking(ssid, wrong) = toggles.join.mode, ssid == network.ssid {
            passwordField(wrong: wrong, known: network.known)
        }
        if case let .failed(ssid, message) = toggles.join.mode, ssid == network.ssid {
            Text(message).font(.system(size: 11)).opacity(0.6).padding(.leading, 38).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Asks for a network's password. macOS joins a network it saved only from its own Wi-Fi menu and settings: no public
    /// call or command uses the saved password.
    private func passwordField(wrong: Bool, known: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(wrong ? "That password didn’t work. Try again."
                 : known ? "macOS keeps saved passwords to itself, so enter it here, or join from Wi-Fi Settings." : "Enter its password.")
                .font(.system(size: 11)).opacity(0.6).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                SecureField("Password", text: $password)
                    .textFieldStyle(.plain).font(.system(size: 12))
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: min(cardRadius, 6)).fill(appearance.foreground.opacity(0.1)))
                    .focused($typesPassword)
                    .onSubmit(joinWithPassword)
                    .onAppear { typesPassword = true }
                AccentButton(title: "Join", appearance: appearance, action: joinWithPassword)
                    .disabled(password.isEmpty)
                Button("Cancel") {
                    password = ""
                    toggles.cancelJoin()
                }
                .buttonStyle(PressButtonStyle()).font(.system(size: 12, weight: .medium)).opacity(0.7)
            }
        }
        .padding(.leading, 38).padding(.vertical, 4)
    }

    private func joinWithPassword() {
        guard !password.isEmpty else { return }
        toggles.submit(password: password)
        password = ""
    }

    private var bluetoothDevices: some View {
        let all = mergedBluetoothDevices
        let connected = all.filter(\.connected)
        let disconnected = all.filter { !$0.connected }
        let shownDisconnected = Array(disconnected.prefix(5))
        let extraDisconnected = Array(disconnected.dropFirst(5))
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text("My Devices").font(.system(size: 11, weight: .semibold)).opacity(0.6)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if !disconnected.isEmpty {
                    Text("Last used").font(.system(size: 10)).opacity(0.45)
                }
            }
            .padding(.horizontal, 6).padding(.bottom, 2)
            if all.isEmpty {
                Text("No devices paired").font(.system(size: 12)).opacity(0.6)
                    .padding(.horizontal, 6).padding(.vertical, 4)
            }
            ForEach(connected) { device in
                bluetoothRow(device)
            }
            if !connected.isEmpty, !disconnected.isEmpty {
                Rectangle().fill(appearance.foreground.opacity(0.06)).frame(height: 1)
                    .padding(.horizontal, 6).padding(.vertical, 4)
            }
            ForEach(shownDisconnected) { device in
                bluetoothRow(device)
            }
            if !extraDisconnected.isEmpty {
                CollapsibleDetails(open: showsAllBluetoothDevices, radius: cardRadius, topGap: 2) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(extraDisconnected) { device in
                            bluetoothRow(device)
                        }
                    }
                }
                SoundLink(title: showsAllBluetoothDevices ? "Show Fewer" : "Show All (\(disconnected.count))", appearance: appearance) {
                    showsAllBluetoothDevices.toggle()
                }
                .padding(.top, 2)
            }
            link("Bluetooth Settings…", "x-apple.systempreferences:com.apple.BluetoothSettings").padding(.top, 4)
        }
        .hoverLens(appearance.foreground.opacity(0.1), cornerRadius: cardRadius)
    }

    @ViewBuilder private func bluetoothRow(_ device: BluetoothDevice) -> some View {
        let pending = if case let .pending(id, _, _) = toggles.bluetoothConnection.mode { id == device.id } else { false }
        let failure: String? = if case let .failed(id, _, message) = toggles.bluetoothConnection.mode, id == device.id { message } else { nil }
        let busy = toggles.bluetoothConnection.isBusy
        BluetoothDeviceRow(device: device, pending: pending, disabled: busy,
                           batteryColor: batteryColor(level: device.level, defaultOpacity: 0.76),
                           criticalColor: context.stateAccents["critical"] ?? .red, radius: cardRadius, appearance: appearance) {
            let allowed = toggles.toggleBluetoothDevice(device) {
                context.refreshProvider(DataSourceType.bluetooth.name)
            }
            if !allowed { explainsBluetooth = true }
        }
        if let failure {
            Text(failure).font(.system(size: 11)).opacity(0.6).padding(.leading, 42)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The Mac's local address, its public one once asked for, and a speed test, which works on any connection.
    private var networkDetails: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let local = toggles.localAddress {
                address("Local IP", "\(local.address) · \(local.interface)", copying: local.address)
            }
            if let address = toggles.publicAddress {
                self.address("Public IP", address, copying: address)
            } else {
                HStack(spacing: 6) {
                    Text("Public IP").opacity(0.6)
                    Spacer()
                    if toggles.fetchesPublicAddress { Spinner() }
                    SoundLink(title: "Show", appearance: appearance) { toggles.showPublicAddress() }
                }
            }
            if let test = toggles.speedTest {
                info("Speed", [test.download.map { "↓ \(NetworkUnits.bits.rate($0 / 8))" }, test.upload.map { "↑ \(NetworkUnits.bits.rate($0 / 8))" }]
                    .compactMap { $0 }.joined(separator: "  "))
                if let responsiveness = test.responsiveness, let rpm = Int(exactly: responsiveness.rounded(.towardZero)) {
                    info("Responsiveness", "\(rpm) RPM")
                }
            }
            if toggles.testsSpeed {
                HStack(spacing: 6) {
                    Spinner()
                    Text("Testing the speed…").opacity(0.6)
                }
            } else {
                SoundLink(title: toggles.speedTest == nil ? "Test Speed" : "Test Again", appearance: appearance) { toggles.testSpeed() }
                    .padding(.horizontal, -4)
            }
        }
        .font(.system(size: 12))
    }

    private func info(_ title: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Text(title).opacity(0.6)
            Spacer()
            Text(verbatim: value).monospacedDigit().lineLimit(1)
        }
    }

    private func address(_ title: String, _ value: String, copying copied: String) -> some View {
        HStack(spacing: 6) {
            Text(title).opacity(0.6)
            Spacer()
            Text(verbatim: value).monospacedDigit().lineLimit(1).textSelection(.enabled)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(copied, forType: .string)
            } label: {
                Image(systemName: "doc.on.doc").font(.system(size: 11)).opacity(0.6).contentShape(Rectangle())
            }
            .buttonStyle(PressButtonStyle(depth: 0.08)).accessibilityLabel("Copy \(title)")
        }
    }

    private var keepAwakeOptions: some View {
        let keepAwake = toggles.keepAwake
        let chosen: KeepAwakeState.Until? = if case let .on(until, _) = keepAwake.state.mode { until } else { nil }
        let choices: [(String, String, KeepAwakeState.Until)] = [("15 min", "15 minutes", .minutes(15)), ("1 h", "1 hour", .minutes(60)),
                                                                  ("4 h", "4 hours", .minutes(240)), ("∞", "Until turned off", .turnedOff)]
        return VStack(alignment: .leading, spacing: 8) {
            KeepAwakeDurationControl(choices: choices, chosen: chosen, radius: min(cardRadius, 8), appearance: appearance) { until in
                keepAwake.turnOn(until)
            }
            VStack(alignment: .leading, spacing: 0) {
                SoundLink(title: "Until an app quits…", appearance: appearance) {
                    choosesApp.toggle()
                }
                .padding(.horizontal, -4)
                CollapsibleDetails(open: choosesApp, radius: cardRadius, topGap: 8) {
                    VStack(spacing: 2) {
                        ForEach(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }, id: \.processIdentifier) { app in
                            let name = app.localizedName ?? app.bundleIdentifier ?? "App"
                            SoundDeviceRow(name: name, selected: chosen == .appQuits(KeepAwakeState.App(pid: app.processIdentifier, name: name)),
                                           radius: cardRadius, appearance: appearance) {
                                keepAwake.turnOn(.appQuits(KeepAwakeState.App(pid: app.processIdentifier, name: name)))
                            }
                        }
                    }
                    .hoverLens(appearance.foreground.opacity(0.1), cornerRadius: cardRadius)
                }
            }
            option("Let the display sleep", keepAwake.state.options.displaySleeps) { on in
                var options = keepAwake.state.options
                options.displaySleeps = on
                keepAwake.setOptions(options)
            }
            option("Only while on power", keepAwake.state.options.onPowerOnly) { on in
                var options = keepAwake.state.options
                options.onPowerOnly = on
                keepAwake.setOptions(options)
            }
        }
    }

    private func option(_ title: String, _ on: Bool, set: @escaping (Bool) -> Void) -> some View {
        HStack {
            Text(title).font(.system(size: 12))
            Spacer()
            PhysicalSwitch(isOn: on, label: title, appearance: appearance, onChange: set)
        }
    }

    private var trashQuestion: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Empty the Trash? Its items are deleted for good.").font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                AccentButton(title: "Empty Trash", appearance: appearance) {
                    confirmsTrash = false
                    toggles.press(.emptyTrash)
                }
                Button("Cancel") { confirmsTrash = false }
                    .buttonStyle(PressButtonStyle()).font(.system(size: 12, weight: .medium)).opacity(0.7)
            }
        }
    }

    /// A filled slider like Control Center's, drawn as the theme's slider role draws popup sliders, as in the Sound
    /// details.
    private func level(_ value: Double, title: String, symbol: String, set: @escaping (Double) -> Void) -> some View {
        let block = PopupBlock(content: .filledSlider(title: title, source: "level", minimum: 0, maximum: 1, step: 0.01, endStop: nil,
                                                      icon: symbol, action: .set(.volume)),
                               role: .slider, style: WidgetStyle(iconSize: 12, height: 28))
        return PopupBlockView(block: block, inheritedStyle: style, fields: [:],
                              context: BlockContext(values: ["level": value], roles: context.roles, continuousSliders: true, open: { _ in },
                                                    runAction: { _, values in values["VALUE"].flatMap(Double.init).map(set) }))
    }

    private func link(_ title: String, _ target: String) -> some View {
        SoundLink(title: title, appearance: appearance) { context.open(OpenTarget(target)!) }
    }
}

/// A display's current resolution and a spring chevron that opens the other modes.
private struct ResolutionButton: View {
    let label: String
    let expanded: Bool
    let action: () -> Void
    @State private var turn: Spring

    init(label: String, expanded: Bool, action: @escaping () -> Void) {
        self.label = label
        self.expanded = expanded
        self.action = action
        _turn = State(initialValue: Spring(expanded ? 180 : 0, role: .press, epsilon: 0.1))
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(verbatim: label).monospacedDigit()
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(turn.value))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle())
        .onChange(of: expanded) { _, expanded in
            withAnimation(nil) { turn.to(expanded ? 180 : 0) }
        }
    }
}

/// A wide toggle's name and what it's doing, which opens its details, with a chevron that says so.
private struct PillLabel: View {
    let title: String
    let status: String
    var statusSuffix: (text: String, color: Color)? = nil
    let expanded: Bool
    let expandable: Bool
    let radius: Double
    let appearance: WidgetAppearance
    let action: () -> Void
    /// The chevron's angle in degrees.
    @State private var turn: Spring
    @State private var hovered = false

    init(title: String, status: String, statusSuffix: (text: String, color: Color)? = nil, expanded: Bool, expandable: Bool,
         radius: Double, appearance: WidgetAppearance, action: @escaping () -> Void) {
        self.title = title
        self.status = status
        self.statusSuffix = statusSuffix
        self.expanded = expanded
        self.expandable = expandable
        self.radius = radius
        self.appearance = appearance
        self.action = action
        _turn = State(initialValue: Spring(expanded ? 180 : 0, role: .press, epsilon: 0.1))
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    HStack(spacing: 3) {
                        Text(status).font(.system(size: 11)).monospacedDigit().opacity(0.6).lineLimit(1)
                        if let statusSuffix {
                            Text(statusSuffix.text).font(.system(size: 11, weight: .medium)).monospacedDigit()
                                .foregroundStyle(statusSuffix.color).lineLimit(1).fixedSize()
                        }
                    }
                }
                Spacer(minLength: 2)
                if expandable {
                    // A fill would draw a box inside the tile's card, so the chevron alone answers the pointer.
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).opacity(hovered ? 0.9 : 0.5)
                        .hoverFade(hovered)
                        .rotationEffect(.degrees(turn.value))
                }
            }
            .padding(4)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
        }
        .buttonStyle(PressButtonStyle(depth: 0.02))
        .padding(-4)
        .disabled(!expandable)
        .accessibilityLabel(title).accessibilityValue(statusSuffix.map { "\(status) \($0.text)" } ?? status)
        .modifier(FocusRing(cornerRadius: radius))
        .onChange(of: expanded) { _, expanded in
            // With motion off the spring jumps, which mustn't take on the ease the expand runs under.
            withAnimation(nil) { turn.to(expanded ? 180 : 0) }
        }
    }
}

/// A setting as a switch: its symbol and one-line name, tinted with the theme's accent while it's on. A tint keeps the
/// name in the theme's text color, which a light accent such as yellow would wash out.
private struct Chip: View {
    let title: String
    let symbol: String
    let help: String
    let on: Bool
    let radius: Double
    let appearance: WidgetAppearance
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).frame(width: 14)
                    .foregroundStyle(on ? appearance.accent : appearance.foreground)
                Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
            }
            .padding(.horizontal, 7)
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: radius)
                .fill(on ? appearance.accent.opacity(hovered ? 0.3 : 0.22) : appearance.foreground.opacity(hovered ? 0.14 : 0.09)))
            .overlay { if on { RoundedRectangle(cornerRadius: radius).pixelBorder(appearance.accent.opacity(0.6)) } }
            .hoverFade(hovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle())
        .tileTilt()
        .onHover { hovered = $0 }
        .accessibilityLabel(help).accessibilityValue(on ? "On" : "Off").accessibilityAddTraits(.isToggle)
        .modifier(FocusRing(cornerRadius: radius))
    }
}

/// A tool's round button, which never stays on: a checkmark shows for a moment once it's done. It shows only its symbol,
/// and its name in StableBar's tooltip.
private struct ToolButton: View {
    let tile: QuickTile
    let done: Bool
    let busy: Bool
    let appearance: WidgetAppearance
    let hover: (String, NSView, Bool) -> Void
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            RoundFace(symbol: done ? "checkmark" : tile.symbol, active: false, size: 34, appearance: appearance)
                .opacity(busy ? 0.4 : 1)
                .overlay { if busy { Spinner(size: 14) } }
        }
        .buttonStyle(PressButtonStyle(depth: 0.08)).accessibilityLabel(tile.help)
        .disabled(busy)
        .modifier(BarTooltip(text: tile.title, hover: hover))
        .modifier(FocusRing(cornerRadius: min(appearance.cornerRadius, 17)))
    }
}

/// Shows `text` in StableBar's tooltip under the view while the pointer rests on it, as the bar's widgets do: an app
/// that's never in front gets no system tooltips.
struct BarTooltip: ViewModifier {
    let text: String
    /// Shows or hides a tooltip under a view.
    let hover: (String, NSView, Bool) -> Void
    @State private var anchor = NSView()

    func body(content: Content) -> some View {
        content
            .background(MenuAnchor(view: anchor))
            .onHover { hover(text, anchor, $0) }
            .onDisappear { hover(text, anchor, false) }
    }
}

/// A spinner drawn by SwiftUI. AppKit's, like any AppKit view in the panel, would draw what comes after it in layers of
/// their own, which move apart from their cards as the panel grows and shrinks.
private struct Spinner: View {
    var size = 10.0
    @Environment(\.fixedDate) private var fixedDate

    var body: some View {
        TimelineView(.animation(paused: fixedDate != nil)) { context in
            Circle().trim(from: 0, to: 0.7)
                .stroke(style: StrokeStyle(lineWidth: max(size / 7, 1.2), lineCap: .round))
                .rotationEffect(.degrees((fixedDate ?? context.date).timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360))
                .frame(width: size, height: size)
                .opacity(0.6)
        }
        .accessibilityLabel("In progress")
    }
}

/// Keep awake's duration choices with a spring pill that leads with its front edge and can be dragged across durations.
private struct KeepAwakeDurationControl: View {
    let choices: [(title: String, label: String, until: KeepAwakeState.Until)]
    let chosen: KeepAwakeState.Until?
    let radius: Double
    let appearance: WidgetAppearance
    let choose: (KeepAwakeState.Until) -> Void
    @State private var model: PhysicalSegmentModel
    @State private var shown: Spring
    @State private var frames: [Int: CGRect] = [:]
    @State private var hovered: Int?

    init(choices: [(title: String, label: String, until: KeepAwakeState.Until)], chosen: KeepAwakeState.Until?,
         radius: Double, appearance: WidgetAppearance, choose: @escaping (KeepAwakeState.Until) -> Void) {
        self.choices = choices
        self.chosen = chosen
        self.radius = radius
        self.appearance = appearance
        self.choose = choose
        let index = chosen.flatMap { until in choices.firstIndex { $0.until == until } }
        _model = State(initialValue: PhysicalSegmentModel(selected: index ?? 0))
        _shown = State(initialValue: Spring(index != nil ? 1 : 0, role: .press, epsilon: 0.005, fades: true))
    }

    private var selectedIndex: Int? {
        chosen.flatMap { until in choices.firstIndex { $0.until == until } }
    }

    var body: some View {
        let press = PressSink.look(amount: model.press.value, depth: 0.05, feel: SpringClock.shared.feel)
        let inner = max(radius - 2, 0)
        HStack(spacing: 2) {
            ForEach(Array(choices.enumerated()), id: \.offset) { i, choice in
                Text(choice.title)
                    .font(.system(size: 12, weight: .medium)).monospacedDigit()
                    .frame(maxWidth: .infinity).padding(.vertical, 5)
                    .background {
                        if hovered == i, selectedIndex != i {
                            RoundedRectangle(cornerRadius: inner).fill(appearance.foreground.opacity(0.08))
                        }
                    }
                    .hoverFade(hovered == i)
                    .onHover { inside in
                        if inside { hovered = i } else if hovered == i { hovered = nil }
                    }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("keep-awake-durations")) } action: { frame in
                        frames[i] = frame
                        if frames.count == choices.count {
                            let geometry = SegmentGeometry(frames: choices.indices.compactMap { frames[$0] })
                            model.measured(geometry, selecting: selectedIndex ?? model.selected)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(choice.label)
                    .accessibilityAddTraits(selectedIndex == i ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { select(i) }
            }
        }
        .padding(2)
        .background(alignment: .topLeading) {
            if let rect = model.pill {
                let alpha = min(1, max(0, shown.value))
                RoundedRectangle(cornerRadius: inner)
                    .fill(appearance.accent.opacity(0.22))
                    .overlay { RoundedRectangle(cornerRadius: inner).pixelBorder(appearance.accent.opacity(0.6)) }
                    .frame(width: max(rect.width, 0), height: max(rect.height, 0))
                    .scaleEffect(press.scale)
                    .opacity(press.opacity * alpha)
                    .offset(x: rect.minX, y: rect.minY)
                    .allowsHitTesting(false)
            }
        }
        .background(RoundedRectangle(cornerRadius: radius).fill(appearance.foreground.opacity(0.08)))
        .coordinateSpace(.named("keep-awake-durations"))
        .contentShape(Rectangle())
        .physicalPress(began: { model.begin($0.x) }, changed: {
            if selectedIndex != nil { model.move($0.x) }
        }, ended: { _, inside, cancelled in
            if cancelled || (!model.dragging && !inside) {
                model.cancel()
            } else if selectedIndex == nil {
                // Starting from unselected, place the pill straight on the tapped segment with a single tick.
                if let i = model.end(haptic: false), choices.indices.contains(i) {
                    model.place(i, haptic: true)
                    shown.to(1)
                    choose(choices[i].until)
                }
            } else if let i = model.end(), choices.indices.contains(i) {
                shown.to(1)
                choose(choices[i].until)
            }
        })
        .focusable(interactions: .activate)
        .modifier(FocusRing(cornerRadius: radius))
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            let current = selectedIndex ?? (press.key == .rightArrow ? -1 : choices.count)
            let next = min(max(current + (press.key == .rightArrow ? 1 : -1), 0), choices.count - 1)
            select(next)
            return .handled
        }
        .onChange(of: selectedIndex) { old, index in
            if let index {
                if old == nil {
                    model.place(index, haptic: false)
                } else if index != model.selected {
                    model.select(index, haptic: false)
                }
                shown.to(1)
            } else {
                shown.to(0)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Keep awake duration")
    }

    private func select(_ i: Int) {
        guard choices.indices.contains(i) else { return }
        if selectedIndex == nil {
            model.place(i, haptic: true)
        } else {
            model.select(i)
        }
        shown.to(1)
        choose(choices[i].until)
    }
}

/// A network in the Wi-Fi details: its signal in a circle, filled with the accent for the network joined, its name, and
/// whether it's secured or saved. A click joins it.
private struct NetworkRow: View {
    let network: WiFiNetwork
    let current: Bool
    let joining: Bool
    let radius: Double
    let appearance: WidgetAppearance
    let select: () -> Void

    var body: some View {
        if current {
            row.accessibilityElement(children: .combine).accessibilityValue("Connected")
        } else {
            Button(action: select) {
                row
                    .hoverLensRow(fallbackFill: appearance.foreground.opacity(0.1), fallbackShape: RoundedRectangle(cornerRadius: radius))
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressButtonStyle(depth: 0.02))
            .accessibilityLabel(network.ssid)
            .accessibilityValue(network.secure ? "Secured" : "")
            .modifier(FocusRing(cornerRadius: radius))
        }
    }

    private var row: some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi", variableValue: network.signal).font(.system(size: 10, weight: .semibold))
                .foregroundStyle(current ? appearance.accentText : appearance.foreground)
                .frame(width: 24, height: 24)
                .background(Circle().fill(current ? AnyShapeStyle(appearance.accent) : AnyShapeStyle(appearance.foreground.opacity(0.1))))
            Text(network.ssid).font(.system(size: 12, weight: current ? .semibold : .regular)).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if joining {
                Spinner()
            } else if network.secure {
                Image(systemName: "lock.fill").font(.system(size: 10)).opacity(0.5)
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 3)
    }
}

/// A Bluetooth device row modeled on System Settings' My Devices: status and battery sit directly under the name
/// while a Connect or Disconnect button stays visible at rest.
private struct BluetoothDeviceRow: View {
    let device: BluetoothDevice
    let pending: Bool
    let disabled: Bool
    let batteryColor: Color
    let criticalColor: Color
    let radius: Double
    let appearance: WidgetAppearance
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let pillRadius = min(radius, 6)
        let actionLabel = device.connected ? "Disconnect" : "Connect"
        let pillForeground: Color = if hovered && !disabled {
            device.connected ? criticalColor : appearance.accent
        } else {
            appearance.foreground
        }
        let pillFill: Color = if hovered && !disabled {
            (device.connected ? criticalColor : appearance.accent).opacity(0.18)
        } else {
            appearance.foreground.opacity(0.08)
        }
        let pillBorder: Color = if hovered && !disabled {
            (device.connected ? criticalColor : appearance.accent).opacity(0.38)
        } else {
            appearance.foreground.opacity(0.14)
        }

        return Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: device.icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(device.connected ? appearance.accentText : appearance.foreground.opacity(0.78))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(device.connected ? AnyShapeStyle(appearance.accent) : AnyShapeStyle(appearance.foreground.opacity(0.1))))
                    .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.2), value: device.connected)

                VStack(alignment: .leading, spacing: 1) {
                    Text(device.name)
                        .font(.system(size: 12, weight: device.connected ? .semibold : .regular))
                        .foregroundStyle(appearance.foreground.opacity(device.connected ? 1 : 0.86))
                        .lineLimit(1)
                    if device.connected {
                        let multiPartBattery = device.batteryDetail.contains("·")
                        HStack(spacing: 4) {
                            if !multiPartBattery {
                                Text("Connected")
                                    .font(.system(size: 10.5))
                                    .opacity(0.6)
                                    .layoutPriority(1)
                            }
                            if device.level != nil || !device.batteryDetail.isEmpty {
                                if !multiPartBattery {
                                    Text("·").font(.system(size: 10.5)).opacity(0.48)
                                }
                                HStack(spacing: 4) {
                                    if let level = device.level {
                                        BatteryGlyph(level: Double(level) / 100, power: .battery, needsService: false, iconSize: 11)
                                    }
                                    if !device.batteryDetail.isEmpty {
                                        Text(device.batteryDetail)
                                            .font(.system(size: 10.5, weight: .medium))
                                            .monospacedDigit()
                                            .lineLimit(1)
                                    }
                                }
                                .foregroundStyle(batteryColor)
                            }
                        }
                    } else {
                        Text("Not Connected")
                            .font(.system(size: 10.5))
                            .opacity(0.55)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if pending {
                    Spinner(size: 12)
                        .padding(.horizontal, 8)
                } else {
                    Text(actionLabel)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(pillForeground)
                        .opacity(disabled ? 0.45 : 1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: pillRadius).fill(pillFill))
                        .overlay { RoundedRectangle(cornerRadius: pillRadius).pixelBorder(pillBorder) }
                        .fixedSize()
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 5)
            .hoverLensRow(fallbackFill: appearance.foreground.opacity(0.1), fallbackShape: RoundedRectangle(cornerRadius: radius))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle(depth: 0.02))
        .disabled(pending || disabled)
        .onHover { hovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(device.name)
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(pending ? "In progress" : disabled ? "Busy" : actionLabel)
        .modifier(FocusRing(cornerRadius: radius))
    }

    private var accessibilityValue: String {
        guard device.connected else { return "Not Connected" }
        guard !device.batteryDetail.isEmpty else { return "Connected" }
        return "Connected, \(device.batteryDetail)"
    }
}

/// A button filled with the theme's accent, for what a question confirms.
struct AccentButton: View {
    let title: String
    let appearance: WidgetAppearance
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(appearance.accentText)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(appearance.accent, in: RoundedRectangle(cornerRadius: min(appearance.cornerRadius, 6)))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle())
        .modifier(FocusRing(cornerRadius: appearance.cornerRadius))
    }
}
