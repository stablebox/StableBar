import AVFoundation

/// The microphone's level, live, for the contextual HUD's `micLevel` meter. It listens only while another app records,
/// such as a call: opening the microphone otherwise would light macOS's microphone indicator and switch AirPods to
/// call quality. `AudioMonitor` leaves StableBar out of the apps it sees recording, so the meter stops with the call.
@MainActor @Observable
final class HUDMicrophone {
    /// From 0, silence or below -50 dB, to 1, full scale.
    private(set) var level = 0.0
    private(set) var machine = HUDMicrophoneStateMachine()
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var configurationChange: NSObjectProtocol?

    var listening: Bool { machine.mode == .listening }

    func watch(_ watches: Bool) {
        // The process objects that let `AudioMonitor` leave StableBar out came with macOS 14.2.
        guard #available(macOS 14.2, *) else { return }
        let access: HUDMicrophoneStateMachine.Access = switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .allowed
        case .notDetermined: .notAsked
        default: .denied
        }
        perform(machine.handle(.watch(watches, access)))
    }

    private func perform(_ effects: [HUDMicrophoneStateMachine.Effect]) {
        for effect in effects {
            switch effect {
            case .ask:
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    Task { @MainActor in
                        let microphone = ContextualHUD.shared.microphoneLevel
                        microphone.perform(microphone.machine.handle(.answered(granted: granted)))
                    }
                }
            case .start: perform(machine.handle(.started(start())))
            case .stop: stop()
            }
        }
    }

    private func start() -> Bool {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return false }
        input.installTap(onBus: 0, bufferSize: 2048, format: format, block: Self.tap())
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            return false
        }
        self.engine = engine
        // A new input device stops the engine; start over on it.
        configurationChange = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                                                     queue: .main) { _ in
            MainActor.assumeIsolated {
                let microphone = ContextualHUD.shared.microphoneLevel
                microphone.perform(microphone.machine.handle(.deviceChanged))
            }
        }
        return true
    }

    private func stop() {
        if let configurationChange { NotificationCenter.default.removeObserver(configurationChange) }
        configurationChange = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        level = 0
    }

    fileprivate func heard(_ peak: Double) {
        guard listening else { return }
        let next = Self.level(after: level, heard: peak)
        if next != level { level = next }
    }

    /// The level after hearing `peak`: it rises at once and falls back gently, as a level meter's needle does. It rests
    /// at 0 below 0.05, where a step would fall by less than the 0.01 worth redrawing and never get there.
    nonisolated static func level(after level: Double, heard peak: Double) -> Double {
        let next = max(peak, level * 0.78)
        let shown = next < 0.05 ? 0 : next
        return abs(shown - level) > 0.01 ? shown : level
    }

    /// Made outside the main actor, since the engine calls it on its own audio thread.
    private nonisolated static func tap() -> AVAudioNodeTapBlock {
        { buffer, _ in
            guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return }
            let frames = Int(buffer.frameLength)
            // The loudest channel, since a multichannel interface may carry the voice on any one of them.
            var rms: Float = 0
            for channel in 0..<Int(buffer.format.channelCount) {
                let samples = channels[channel]
                var sum: Float = 0
                for index in 0..<frames { sum += samples[index] * samples[index] }
                rms = max(rms, (sum / Float(frames)).squareRoot())
            }
            let decibels = 20 * log10(max(Double(rms), 1e-6))
            let level = min(max((decibels + 50) / 50, 0), 1)
            DispatchQueue.main.async { MainActor.assumeIsolated { ContextualHUD.shared.microphoneLevel.heard(level) } }
        }
    }
}
