import SwiftUI

extension EnvironmentValues {
    /// The apps the Sound details' mixer lists in place of this Mac's, as in the Store's preview.
    @Entry var audioMixerSample: AudioMixer?
}

/// The Sound widget's details, in cards like Control Center's: the output and the input with their volume, mute and
/// devices, what plays in the Store's Now playing package, and the mixer, which sets each app's volume, mute, output,
/// boost and leveling, and replays the last seconds of the apps that keep them. Every color comes from the theme.
struct SoundDetails: View {
    let style: WidgetStyle
    let fields: [String: String]
    let context: BlockContext
    let appearance: WidgetAppearance
    @Environment(\.audioMixerSample) private var sample
    private var mixer: AudioMixer { sample ?? .shared }
    @State private var showsOutputs = false
    @State private var showsInputs = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            device(input: false, fields: fields, volume: context.values["volume"], devices: context.lists["devices"] ?? [],
                   showsDevices: $showsOutputs)
            if let input = context.providerOutput(DataSourceType.microphone.name) {
                device(input: true, fields: input.fields ?? [:], volume: input.values?["volume"], devices: input.lists?["devices"] ?? [],
                       showsDevices: $showsInputs)
            }
            if let playing = context.providerOutput(DataSourceType.nowPlaying.name)?.fields, let title = playing["title"], !title.isEmpty {
                card { music(title: title, fields: playing) }
            }
            if AudioMixer.isAvailable {
                card { apps }
            }
            link("Sound Settings…", "x-apple.systempreferences:com.apple.preference.sound")
        }
        .onAppear { mixer.start() }
    }

    /// The cards' corners, which the highlights inside them share, from the theme's.
    private var cardRadius: Double { max(appearance.cornerRadius - 2, 0) }

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: cardRadius).fill(appearance.foreground.opacity(0.07)))
    }

    private func title(_ text: String, detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(text).font(appearance.font(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
            if let detail, !detail.isEmpty { Text(detail).font(appearance.font(size: 11)).opacity(0.6).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func device(input: Bool, fields: [String: String], volume: Double?, devices: [[String: String]],
                        showsDevices: Binding<Bool>) -> some View {
        let muted = fields["muted"] == "true"
        let name = input ? "Microphone" : "Sound"
        return card {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        title(name, detail: fields["device"] ?? (input ? "No input" : "No output"))
                        if devices.count > 1 {
                            RoundButton(symbol: "chevron.down", active: false, label: showsDevices.wrappedValue ? "Hide devices" : "Show devices",
                                        iconRotation: showsDevices.wrappedValue ? 180 : 0, appearance: appearance) {
                                showsDevices.wrappedValue.toggle()
                            }
                        }
                    }
                    if volume != nil || fields["muted"] != nil {
                        HStack(spacing: 8) {
                            if let volume {
                                level(volume, title: input ? "Input volume" : "Volume",
                                      symbol: input ? "mic.fill" : (muted || volume <= 0.005 ? "speaker.slash.fill" : "speaker.wave.3.fill")) {
                                    context.runAction(.latest(.set(input ? .inputVolume : .volume)), ["VALUE": String($0)])
                                }
                            } else {
                                Spacer()
                            }
                            if fields["muted"] != nil {
                                RoundButton(symbol: input ? "mic.slash.fill" : "speaker.slash.fill", active: muted,
                                            label: muted ? "Unmute \(name.lowercased())" : "Mute \(name.lowercased())", appearance: appearance) {
                                    context.runAction(.set(input ? .inputMuted : .muted), ["VALUE": String(!muted)])
                                }
                            }
                        }
                    }
                }
                CollapsibleDetails(open: showsDevices.wrappedValue, radius: cardRadius, topGap: 10) {
                    VStack(spacing: 2) {
                        ForEach(devices, id: \.["id"]) { device in
                            let name = device["name"] ?? ""
                            SoundDeviceRow(name: name, symbol: Self.deviceSymbol(named: name, input: input),
                                           selected: device["selected"] == "true", radius: cardRadius, appearance: appearance) {
                                // Sent as a control's value, so the popup stays open as Control Center's does.
                                context.runAction(.selectAudioDevice(device["id"]!, input: input), ["VALUE": device["id"]!])
                            }
                        }
                    }
                    .hoverLens(appearance.foreground.opacity(0.1), cornerRadius: cardRadius)
                }
            }
        }
    }

    nonisolated static func deviceSymbol(named name: String, input: Bool) -> String {
        if input { return "mic.fill" }
        let lower = name.lowercased()
        let words = Set(lower.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpods pro") { return "airpodspro" }
        if words.contains("airpods") { return "airpods" }
        if words.contains("headphones") || words.contains("headphone") || words.contains("beats") { return "headphones" }
        if lower.contains("studio display") || lower.contains("pro display") || words.contains("display") || words.contains("hdmi") || words.contains("lg") {
            return "display"
        }
        if words.contains("macbook") { return "laptopcomputer" }
        if words.contains("homepod") { return "homepodmini.fill" }
        return "hifispeaker.fill"
    }

    /// A filled slider like Control Center's, drawn as the theme's slider role draws popup sliders. `set` takes its
    /// value; the block's own action stays unused.
    private func level(_ value: Double, title: String, symbol: String, height: Double = 28, detent: SliderDetent? = nil,
                       spokenValue: ((Double) -> String)? = nil, set: @escaping (Double) -> Void) -> some View {
        let block = PopupBlock(content: .filledSlider(title: title, source: "level", minimum: 0, maximum: 1, step: 0.01, endStop: nil,
                                                      icon: symbol, action: .set(.volume)),
                               role: .slider, style: WidgetStyle(iconSize: height * 0.43, height: height))
        return PopupBlockView(block: block, inheritedStyle: style, fields: [:],
                              context: BlockContext(values: ["level": value], roles: context.roles, continuousSliders: true, sliderDetent: detent,
                                                    sliderSpokenValue: spokenValue, open: { _ in },
                                                    runAction: { _, values in values["VALUE"].flatMap(Double.init).map(set) }))
    }

    /// What plays now in any app, as Control Center shows it.
    private func music(title: String, fields: [String: String]) -> some View {
        let playing = !(fields["playing"] ?? "").isEmpty
        return HStack(spacing: 8) {
            // The cover and the title bring the playing app forward.
            Button { if let app = fields["app"].flatMap(OpenTarget.init) { context.open(app) } } label: {
                HStack(spacing: 12) {
                    NowPlayingArtwork(path: fields["artwork"], playing: playing, radius: min(cardRadius, 8), appearance: appearance)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(title).font(appearance.font(size: 13, weight: .semibold)).lineLimit(1)
                            Equalizer(playing: playing, height: 10).foregroundStyle(appearance.accent).fixedSize()
                        }
                        if let artist = fields["artist"], !artist.isEmpty { Text(artist).font(appearance.font(size: 11)).opacity(0.6).lineLimit(1) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(4)
                .hoverFill(appearance.foreground.opacity(0.08), in: RoundedRectangle(cornerRadius: cardRadius))
                .contentShape(Rectangle())
            }
            .buttonStyle(PressButtonStyle(depth: 0.02))
            .padding(-4)
            .help("Open the playing app")
            .modifier(FocusRing(cornerRadius: cardRadius))
            HStack(spacing: 2) {
                MediaButton(command: .previousTrack, symbol: "backward.fill", label: "Previous", size: 13, nudgeDirection: -1,
                            appearance: appearance)
                    .disabled(fields["canPrevious"] == "")
                PlayPauseMediaButton(playing: playing, size: 18, appearance: appearance)
                MediaButton(command: .nextTrack, symbol: "forward.fill", label: "Next", size: 13, nudgeDirection: 1,
                            appearance: appearance)
                    .disabled(fields["canNext"] == "")
            }
        }
    }

    private var apps: some View {
        let state = mixer.state
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                title("Apps")
                Spacer(minLength: 4)
                if mixer.isDucking {
                    HStack(spacing: 4) {
                        Image(systemName: "waveform.badge.minus").font(.system(size: 10, weight: .semibold))
                        Text("Ducking").font(appearance.font(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 7).padding(.vertical, 2.5)
                    .background(Capsule().fill(appearance.accent.opacity(0.16)))
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
            }
            .animation(reduceMotion ? .easeOut(duration: 0.12) : .easeInOutCubic(duration: 0.24), value: mixer.isDucking)
            if state.shown.isEmpty { Text("No app is playing sound").font(appearance.font(size: 12)).opacity(0.6) }
            ForEach(state.shown) { app in
                appRow(app, state: state)
            }
            switch state.permission {
            case .denied:
                Text("Allow StableBar under System Audio Recording to change each app’s sound.").font(appearance.font(size: 11)).opacity(0.6)
                    .fixedSize(horizontal: false, vertical: true)
                link("Privacy Settings…", "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
            case .unknown where !state.shown.isEmpty:
                Text("Changing an app asks for System Audio Recording.").font(appearance.font(size: 11)).opacity(0.6)
                    .fixedSize(horizontal: false, vertical: true)
            default: EmptyView()
            }
        }
    }

    private func appRow(_ app: MixerState.App, state: MixerState) -> some View {
        let setting = state.setting(app.id)
        let output = state.outputs.first { $0.uid == setting.output }
        let tempMuted = state.temporaryMuted.contains(app.id)
        let effectiveMuted = setting.muted || tempMuted
        let isDucked = (state.ducked[app.id] ?? 1) < 0.99
        let icon = (appearance.appIcons == .pixel ? PixelIcons.source(for: app.id) : nil) ?? Self.appIcon(app.id)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                    .styledAppIcon(appearance.appIcons, image: icon, palette: appearance.appIconColors, color: appearance.foreground)
                Text(app.name).font(appearance.font(size: 12, weight: .medium)).lineLimit(1)
                if app.playing {
                    Equalizer(playing: true, height: 9).foregroundStyle(appearance.accent).fixedSize()
                }
                if setting.boost > 1.01 {
                    appBadge("\(Int((setting.boost * 100).rounded()))%", symbol: "bolt.fill")
                }
                if setting.normalize {
                    appBadge("Level", symbol: "waveform")
                }
                if mixer.replay.playingApp == app.id {
                    appBadge("Lowered", symbol: "speaker.wave.1.fill")
                } else if isDucked {
                    appBadge("Ducked", symbol: "waveform.badge.minus")
                }
                if tempMuted {
                    appBadge("Auto-muted", symbol: "sparkles")
                }
                Spacer(minLength: 4)
                if state.fallsBack(app.id) {
                    Text("Output not connected").font(appearance.font(size: 11)).opacity(0.6).lineLimit(1)
                } else if let output {
                    Text(output.name).font(appearance.font(size: 11)).opacity(0.6).lineLimit(1)
                }
            }
            .animation(reduceMotion ? .easeOut(duration: 0.12) : .easeInOutCubic(duration: 0.22), value: [setting.boost > 1.01, setting.normalize, isDucked, tempMuted])
            HStack(spacing: 8) {
                volumeAndBoost(app, setting: setting, muted: effectiveMuted)
                RoundButton(symbol: "speaker.slash.fill", active: effectiveMuted,
                            label: effectiveMuted ? "Unmute \(app.name)" : "Mute \(app.name)", size: 22, appearance: appearance) {
                    mixer.setMuted(!effectiveMuted, of: app.id)
                }
                Menu {
                    Picker("Output", selection: Binding(get: { setting.output }, set: { mixer.setOutput($0, of: app.id) })) {
                        Text("Default Output").tag(String?.none)
                        ForEach(state.outputs, id: \.uid) { device in
                            Text(device.name).tag(String?.some(device.uid))
                        }
                    }
                    .pickerStyle(.inline).labelsHidden()
                    Toggle("Level Loudness", isOn: Binding(get: { setting.normalize }, set: { mixer.setNormalize($0, of: app.id) }))
                    // On and fixed while the configuration keeps the app's sound, which the menu can't turn off.
                    Toggle("Keep Last \(Int(state.rewindSeconds.rounded())) Seconds for Replay",
                           isOn: Binding(get: { state.rewinds(app.id) }, set: { mixer.setRewind($0, of: app.id) }))
                        .disabled(state.rewindApps.contains(app.id))
                } label: {
                    RoundFace(symbol: "hifispeaker.fill", active: setting.output != nil || setting.normalize,
                              size: 22, appearance: appearance)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("Audio options for \(app.name)").accessibilityLabel("Audio options for \(app.name)")
            }
            .disabled(state.permission == .denied)
            if state.rewinds(app.id) {
                rewind(app)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .easeInOutCubic(duration: 0.24), value: state.rewinds(app.id))
    }

    /// The app's volume slider, which runs past a notch at 100% into the boost.
    private func volumeAndBoost(_ app: MixerState.App, setting: MixerState.Setting, muted: Bool) -> some View {
        let position = muted ? 0 : MixerSliderScale.position(volume: setting.volume, boost: setting.boost)
        let height = 20.0
        return level(position, title: "\(app.name) volume",
                     symbol: muted ? "speaker.slash.fill" : setting.boost > 1.01 ? "bolt.fill" : "speaker.wave.2.fill", height: height,
                     detent: SliderDetent(value: MixerSliderScale.unity), spokenValue: Self.spokenVolume) {
            let choice = MixerSliderScale.setting(at: $0)
            if choice.volume != setting.volume { mixer.setVolume(choice.volume, of: app.id) }
            if choice.boost != setting.boost { mixer.setBoost(choice.boost, of: app.id) }
        }
        .overlay(alignment: .topLeading) {
            GeometryReader { geometry in
                let cap = min(height, geometry.size.width / 2)
                let x = cap + MixerSliderScale.unity * (geometry.size.width - cap)
                let boosted = position > MixerSliderScale.unity + 0.001
                let atUnity = !muted && abs(position - MixerSliderScale.unity) < 0.001
                Rectangle()
                    .fill(boosted ? appearance.accentText.opacity(0.45) : appearance.foreground.opacity(atUnity ? 0.6 : 0.3))
                    .frame(width: atUnity ? 2 : 1, height: height * (atUnity ? 0.7 : 0.5))
                    .offset(x: x - (atUnity ? 1 : 0.5), y: height * (atUnity ? 0.15 : 0.25))
                Text("\(Int(((muted ? 0 : setting.volume * setting.boost) * 100).rounded()))%")
                    .font(appearance.font(size: 9.5, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(atUnity ? appearance.accent : appearance.foreground.opacity(boosted ? 0.9 : 0.45))
                    .frame(width: geometry.size.width - 6, height: height, alignment: .trailing)
            }
            .allowsHitTesting(false)
            .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.15), value: atUnityKey(position, muted: muted))
        }
    }

    private static func spokenVolume(_ position: Double) -> String { "\(MixerSliderScale.percent(at: position))%" }

    private func atUnityKey(_ position: Double, muted: Bool) -> Bool {
        !muted && abs(position - MixerSliderScale.unity) < 0.001
    }

    private func appBadge(_ text: String, symbol: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 8.5, weight: .semibold))
            Text(text).font(appearance.font(size: 9.5, weight: .semibold)).monospacedDigit()
        }
        .foregroundStyle(appearance.accent)
        .padding(.horizontal, 5.5).padding(.vertical, 1.5)
        .background(Capsule().fill(appearance.accent.opacity(0.15)))
        .fixedSize()
        .transition(.opacity.combined(with: .scale(scale: 0.9)))
    }

    /// Plays the app's last seconds again from memory, and shows how far a replay has played.
    private func rewind(_ app: MixerState.App) -> some View {
        let playingThisApp = if case let .playing(playing, _, _) = mixer.replay.mode { playing == app.id } else { false }
        return TimelineView(.periodic(from: .now, by: playingThisApp ? 0.2 : 1.0)) { _ in
            HStack(spacing: 8) {
                if case let .playing(playing, seconds, _) = mixer.replay.mode, playing == app.id {
                    let elapsed = min(mixer.replayElapsed ?? 0, seconds)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 4) {
                            Text("Replaying the last \(Int(seconds.rounded())) s").font(appearance.font(size: 11.5, weight: .medium)).lineLimit(1)
                            Spacer(minLength: 4)
                            Text("\(Int(elapsed.rounded())) / \(Int(seconds.rounded())) s")
                                .font(appearance.font(size: 10.5, weight: .medium)).monospacedDigit().opacity(0.6)
                        }
                        GeometryReader { geometry in
                            ZStack(alignment: .leading) {
                                Capsule().fill(appearance.foreground.opacity(0.12))
                                Capsule().fill(appearance.accent)
                                    .frame(width: max(geometry.size.width * elapsed / max(seconds, 0.1), 4))
                            }
                        }
                        .frame(height: 4)
                        .animation(reduceMotion ? .easeOut(duration: 0.12) : .easeInOutCubic(duration: 0.18), value: elapsed)
                    }
                    RoundButton(symbol: "stop.fill", active: true, label: "Stop the replay", size: 24, appearance: appearance) {
                        mixer.stopReplay()
                    }
                } else {
                    let buffered = mixer.rewindSeconds(of: app.id)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Missed something?").font(appearance.font(size: 11.5, weight: .medium)).lineLimit(1)
                        Text(buffered < 1 ? "Nothing kept yet" : "Last \(Int(buffered.rounded())) s kept")
                            .font(appearance.font(size: 10.5)).monospacedDigit().opacity(0.6)
                            .contentTransition(.numericText())
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    ForEach([15, 30], id: \.self) { seconds in
                        ReplayButton(seconds: seconds, ready: buffered >= 1, appName: app.name, appearance: appearance) {
                            mixer.replayRecentAudio(of: app.id, seconds: Double(seconds))
                        }
                    }
                }
            }
            .padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: min(cardRadius, 8), style: .continuous).fill(appearance.foreground.opacity(0.06)))
        }
    }

    static func appIcon(_ id: String) -> NSImage {
        NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.icon
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { NSWorkspace.shared.icon(forFile: $0.path) }
            ?? NSWorkspace.shared.icon(for: .unixExecutable)
    }

    private func link(_ title: String, _ target: String) -> some View {
        SoundLink(title: title, appearance: appearance) { context.open(OpenTarget(target)!) }
    }
}

/// A button like Control Center's, as round as the theme's corners, filled with its accent while what it turns on is on.
struct RoundButton: View {
    let symbol: String
    let active: Bool
    let label: String
    var size: Double = 28
    var iconRotation: Double = 0
    let appearance: WidgetAppearance
    let action: () -> Void

    var body: some View {
        Button(action: action) { RoundFace(symbol: symbol, active: active, size: size, iconRotation: iconRotation, appearance: appearance) }
            .buttonStyle(PressButtonStyle(depth: 0.08)).help(label).accessibilityLabel(label)
            .modifier(FocusRing(cornerRadius: min(appearance.cornerRadius, 14)))
    }
}

/// Replays an app's last seconds: filled with the accent once there's sound to play, and drawn faintly before, rather
/// than dimmed as a disabled control, which a dark theme's card made unreadable.
struct ReplayButton: View {
    let seconds: Int
    let ready: Bool
    let appName: String
    let appearance: WidgetAppearance
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: min(appearance.cornerRadius, 12), style: .continuous)
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "gobackward").font(.system(size: 10.5, weight: .bold))
                Text("\(seconds) s").font(appearance.font(size: 11.5, weight: .semibold)).monospacedDigit()
            }
            .foregroundStyle(ready ? appearance.accentText : appearance.foreground.opacity(0.45))
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(shape.fill(ready ? appearance.accent : appearance.foreground.opacity(0.08)))
            .overlay { shape.fill(appearance.accentText.opacity(ready && hovered ? 0.15 : 0)).hoverFade(hovered) }
            .contentShape(shape)
        }
        .buttonStyle(PressButtonStyle())
        .allowsHitTesting(ready)
        .onHover { hovered = $0 }
        .help(ready ? "Play the last \(seconds) seconds of \(appName) again" : "Nothing kept yet")
        .accessibilityLabel("Replay the last \(seconds) seconds of \(appName)")
        .accessibilityAddTraits(ready ? [] : .isStaticText)
        .modifier(FocusRing(cornerRadius: min(appearance.cornerRadius, 14)))
    }
}

/// What a round button shows, which lightens under the pointer.
struct RoundFace: View {
    let symbol: String
    let active: Bool
    var size: Double = 28
    var iconRotation: Double = 0
    let appearance: WidgetAppearance
    @State private var hovered = false
    @State private var fill: Spring
    @State private var turn: Spring
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(symbol: String, active: Bool, size: Double = 28, iconRotation: Double = 0, appearance: WidgetAppearance) {
        self.symbol = symbol
        self.active = active
        self.size = size
        self.iconRotation = iconRotation
        self.appearance = appearance
        _fill = State(initialValue: Spring(active ? 1 : 0, role: .morph, epsilon: 0.002, fades: true))
        _turn = State(initialValue: Spring(iconRotation, role: .press, epsilon: 0.1))
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: min(appearance.cornerRadius, size / 2))
        // The accent grows from the middle on a spring; reduced, it only fades.
        let filled = fill.value, reduced = SpringClock.shared.feel.reduced
        Image(systemName: symbol)
            .font(.system(size: size * 0.4, weight: .semibold))
            .rotationEffect(.degrees(turn.value))
            .foregroundStyle(active ? appearance.accentText : appearance.foreground)
            .frame(width: size, height: size)
            .background(shape.fill(appearance.foreground.opacity(hovered ? 0.18 : 0.1)))
            .background {
                shape.fill(appearance.accent)
                    .scaleEffect(reduced ? 1 : max(0, filled))
                    .opacity(min(1, max(0, reduced ? filled : filled * 3)))
            }
            .overlay { if active, hovered { shape.fill(appearance.accentText.opacity(0.15)) } }
            .scaleEffect(hovered && !reduceMotion ? 1.05 : 1)
            .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.18), value: hovered)
            .animation(.easeOut(duration: 0.15), value: active)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .onChange(of: active) { _, on in fill.to(on ? 1 : 0) }
            .onChange(of: iconRotation) { _, angle in withAnimation(nil) { turn.to(angle) } }
    }
}

/// Caches the current track's album artwork by its content-hashed file path so SwiftUI view updates and spring frames
/// read each file at most once.
@MainActor
enum NowPlayingArtworkCache {
    private static var cached: (path: String, image: NSImage?)?

    static func image(at path: String?) -> NSImage? {
        guard let path, !path.isEmpty else { return nil }
        if let cached, cached.path == path { return cached.image }
        let image = NSImage(contentsOfFile: path)
        cached = (path, image)
        return image
    }
}

/// Album artwork that settles slightly smaller while paused and grows back to full size on playback.
private struct NowPlayingArtwork: View {
    let path: String?
    let playing: Bool
    let radius: Double
    let appearance: WidgetAppearance
    @State private var scale: Spring

    init(path: String?, playing: Bool, radius: Double, appearance: WidgetAppearance) {
        self.path = path
        self.playing = playing
        self.radius = radius
        self.appearance = appearance
        _scale = State(initialValue: Spring(playing ? 1 : 0, role: .morph, epsilon: 0.002))
    }

    var body: some View {
        let travel = SpringClock.shared.feel.travel
        let factor = 1 - 0.1 * (1 - scale.value) * travel
        Group {
            if let image = NowPlayingArtworkCache.image(at: path) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                RoundedRectangle(cornerRadius: radius).fill(appearance.foreground.opacity(0.1))
                    .overlay { Image(systemName: "music.note").font(.system(size: 18)).opacity(0.5) }
            }
        }
        .frame(width: 44, height: 44)
        .clipShape(RoundedRectangle(cornerRadius: radius))
        .scaleEffect(factor)
        .onChange(of: playing) { _, playing in scale.to(playing ? 1 : 0) }
    }
}

/// Play's triangle, as two quads, folds into pause's two bars.
struct PlayPauseShape: Shape {
    var morph: Double
    private static let pause: [[CGPoint]] = [
        [.init(x: 5.5, y: 4), .init(x: 8.5, y: 4), .init(x: 8.5, y: 16), .init(x: 5.5, y: 16)],
        [.init(x: 11.5, y: 4), .init(x: 14.5, y: 4), .init(x: 14.5, y: 16), .init(x: 11.5, y: 16)],
    ]
    private static let play: [[CGPoint]] = [
        [.init(x: 6.5, y: 3.6), .init(x: 11.5, y: 6.75), .init(x: 11.5, y: 13.25), .init(x: 6.5, y: 16.4)],
        [.init(x: 11.5, y: 6.75), .init(x: 16.5, y: 10), .init(x: 16.5, y: 10), .init(x: 11.5, y: 13.25)],
    ]

    func path(in rect: CGRect) -> Path {
        let s = rect.width / 20
        let m = min(max(morph, -0.12), 1.12)
        var path = Path()
        for k in 0..<2 {
            let points = (0..<4).map { j in
                CGPoint(x: (Self.play[k][j].x + (Self.pause[k][j].x - Self.play[k][j].x) * m) * s + rect.minX,
                        y: (Self.play[k][j].y + (Self.pause[k][j].y - Self.play[k][j].y) * m) * s + rect.minY)
            }
            path.addLines(points)
            path.closeSubpath()
        }
        return path
    }
}

/// A play/pause button whose triangle morphs into pause's bars on a spring, responding immediately on click.
private struct PlayPauseMediaButton: View {
    let playing: Bool
    let size: Double
    let appearance: WidgetAppearance
    @State private var morph: Spring
    @State private var optimistic: Bool?
    @State private var toggleGeneration = 0
    @State private var reconcileTask: Task<Void, Never>?

    init(playing: Bool, size: Double, appearance: WidgetAppearance) {
        self.playing = playing
        self.size = size
        self.appearance = appearance
        _morph = State(initialValue: Spring(playing ? 1 : 0, role: .morph, epsilon: 0.002))
    }

    private var shown: Bool { optimistic ?? playing }

    var body: some View {
        let label = shown ? "Pause" : "Play"
        let value = SpringClock.shared.feel.reduced ? (shown ? 1.0 : 0.0) : morph.value
        Button {
            let next = !shown
            toggleGeneration += 1
            let generation = toggleGeneration
            optimistic = next
            morph.to(next ? 1 : 0)
            reconcileTask?.cancel()
            reconcileTask = nil
            Task {
                do {
                    try await NowPlaying.send(.togglePlayPause)
                    guard toggleGeneration == generation else { return }
                    // MediaRemote exits 0 even if the player ignores the toggle, so snap back if no update arrives.
                    reconcileTask = Task {
                        try? await Task.sleep(for: .seconds(1))
                        guard !Task.isCancelled, toggleGeneration == generation else { return }
                        optimistic = nil
                        morph.to(playing ? 1 : 0)
                    }
                } catch {
                    if toggleGeneration == generation {
                        optimistic = nil
                        morph.to(playing ? 1 : 0)
                    }
                }
            }
        } label: {
            PlayPauseShape(morph: value)
                .fill(appearance.foreground)
                .overlay(PlayPauseShape(morph: value).stroke(appearance.foreground, style: StrokeStyle(lineWidth: 1.2, lineJoin: .round)))
                .frame(width: size, height: size)
                .frame(width: 30, height: 30)
                .hoverFill(appearance.foreground.opacity(0.1), in: RoundedRectangle(cornerRadius: min(appearance.cornerRadius, 15)))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle(depth: 0.08)).help(label).accessibilityLabel(label)
        .modifier(FocusRing(cornerRadius: min(appearance.cornerRadius, 15)))
        .onChange(of: playing) { _, playing in
            reconcileTask?.cancel()
            reconcileTask = nil
            toggleGeneration += 1
            optimistic = nil
            morph.to(playing ? 1 : 0)
        }
        .onDisappear {
            reconcileTask?.cancel()
            reconcileTask = nil
            toggleGeneration += 1
        }
    }
}

/// A previous or next button, without a background until the pointer is over it, that nudges in its direction on click.
private struct MediaButton: View {
    let command: NowPlaying.Command
    let symbol: String
    let label: String
    let size: Double
    var nudgeDirection: Double = 0
    let appearance: WidgetAppearance
    @State private var nudge = Spring(0, role: .press, epsilon: 0.02)
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button {
            if nudgeDirection != 0, !SpringClock.shared.feel.reduced { nudge.kick(nudgeDirection * 90) }
            Task { try? await NowPlaying.send(command) }
        } label: {
            Image(systemName: symbol).font(.system(size: size)).opacity(isEnabled ? 1 : 0.3)
                .offset(x: nudge.value)
                .frame(width: 30, height: 30)
                .hoverFill(appearance.foreground.opacity(0.1), in: RoundedRectangle(cornerRadius: min(appearance.cornerRadius, 15)),
                           enabled: isEnabled)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle(depth: 0.08)).help(label).accessibilityLabel(label)
        .modifier(FocusRing(cornerRadius: min(appearance.cornerRadius, 15)))
    }
}

/// A link in the theme's accent, underlined under the pointer.
struct SoundLink: View {
    let title: String
    let appearance: WidgetAppearance
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title).font(appearance.font(size: 12, weight: .medium)).foregroundStyle(appearance.accent).underline(hovered)
                .padding(.vertical, 2).padding(.horizontal, 4).contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle())
        .onHover { hovered = $0 }
        .modifier(FocusRing(cornerRadius: appearance.cornerRadius))
    }
}

/// A device or choice row in a details card: a click selects it with a drawn checkmark, and the enclosing list glides
/// its hover lens beneath the pointer.
struct SoundDeviceRow: View {
    let name: String
    var symbol: String? = nil
    let selected: Bool
    /// The corners of its highlight, the card's.
    let radius: Double
    let appearance: WidgetAppearance
    let select: () -> Void

    var body: some View {
        Button {
            if !selected { Haptic.pop() }
            select()
        } label: {
            HStack(spacing: 8) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(selected ? appearance.accentText : appearance.foreground)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(selected ? AnyShapeStyle(appearance.accent) : AnyShapeStyle(appearance.foreground.opacity(0.12))))
                        .animation(.easeOut(duration: 0.2), value: selected)
                }
                Text(name).font(appearance.font(size: 12, weight: selected ? .semibold : .medium)).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                DrawnCheckmark(selected: selected, style: appearance.accent, size: 15, lineWidth: 2)
            }
            .padding(.horizontal, 6).padding(.vertical, symbol == nil ? 5 : 4)
            .hoverLensRow(fallbackFill: appearance.foreground.opacity(0.1), fallbackShape: RoundedRectangle(cornerRadius: radius))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle(depth: 0.025))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .modifier(FocusRing(cornerRadius: radius))
    }
}
