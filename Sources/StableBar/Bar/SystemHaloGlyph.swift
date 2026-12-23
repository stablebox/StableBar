import SwiftUI

/// A circular Twin-Wing Halo system indicator: Disk on the left wing, Memory on the right wing,
/// four curved CPU dots along the bottom, a top percentage numeral and a center hardware emblem
/// that spotlights whichever channel is under strain. An opt-in hatch texture overlays diagonal
/// `///` stripes at 85–95% and bright cross-hatching at 96–100% for colorblind contrast.
struct SystemHaloGlyph: View {
    enum Band: Equatable, Sendable {
        case normal, orange, red
    }

    enum Channel: Equatable, Sendable {
        case cpu, disk, memory
    }

    enum DotKind: Equatable, Sendable {
        case dim, normal, orange, red
    }

    struct CPUDots: Equatable, Sendable {
        let band: Band
        let count: Int
    }

    struct Headline: Equatable, Sendable {
        let channel: Channel
        let percent: Int
    }

    struct Palette: Equatable {
        let darkSurface: Bool
        let foreground: Color.Resolved

        init(darkSurface: Bool, foreground: Color.Resolved) {
            self.darkSurface = darkSurface
            self.foreground = foreground
        }

        /// Follows the bar's own surface, read from its text color, so a dark bar in light mode keeps the bright colors.
        init(foreground: Color, in environment: EnvironmentValues) {
            let resolved = foreground.resolve(in: environment)
            self.init(darkSurface: readsLight(resolved, in: environment.colorScheme), foreground: resolved)
        }

        var green: CGColor {
            darkSurface
                ? CGColor(srgbRed: 48 / 255, green: 209 / 255, blue: 88 / 255, alpha: 1)
                : CGColor(srgbRed: 22 / 255, green: 163 / 255, blue: 74 / 255, alpha: 1)
        }

        var orange: CGColor {
            darkSurface
                ? CGColor(srgbRed: 255 / 255, green: 171 / 255, blue: 0 / 255, alpha: 1)
                : CGColor(srgbRed: 224 / 255, green: 123 / 255, blue: 0 / 255, alpha: 1)
        }

        var red: CGColor {
            darkSurface
                ? CGColor(srgbRed: 255 / 255, green: 69 / 255, blue: 58 / 255, alpha: 1)
                : CGColor(srgbRed: 220 / 255, green: 38 / 255, blue: 38 / 255, alpha: 1)
        }

        var trackOpacity: Double { darkSurface ? 0.24 : 0.18 }

        func wingColor(for band: Band) -> CGColor {
            switch band {
            case .normal: green
            case .orange: orange
            case .red: red
            }
        }
    }

    let cpu: Int
    let disk: Int
    let memory: Int
    let textured: Bool
    let diameter: Double
    let foreground: Color
    let animation: WidgetAnimation

    // `ImageRenderer` evaluates views synchronously without running async `.task`s and draws a
    // placeholder for any `NSViewRepresentable` in its tree, so mount the live Core Animation
    // host only once mounted in a window.
    @State private var live = false
    @Environment(\.self) private var environment
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.measuringBarWidths) private var measuring
    @Environment(\.fixedDate) private var fixedDate
    @Environment(\.offscreenSnapshot) private var offscreen

    init(cpu: Int, disk: Int, memory: Int, textured: Bool = false, diameter: Double = 22,
         foreground: Color = .primary, animation: WidgetAnimation = WidgetAnimation()) {
        self.cpu = min(max(cpu, 0), 100)
        self.disk = min(max(disk, 0), 100)
        self.memory = min(max(memory, 0), 100)
        self.textured = textured
        self.diameter = diameter.isFinite ? max(diameter, 12) : 22
        self.foreground = foreground
        self.animation = animation
    }

    init(cpuFraction: Double, diskFraction: Double, memoryFraction: Double, textured: Bool = false, diameter: Double = 22,
         foreground: Color = .primary, animation: WidgetAnimation = WidgetAnimation()) {
        self.init(cpu: Self.percent(from: cpuFraction),
                  disk: Self.percent(from: diskFraction),
                  memory: Self.percent(from: memoryFraction),
                  textured: textured,
                  diameter: diameter,
                  foreground: foreground,
                  animation: animation)
    }

    var size: CGSize { CGSize(width: diameter, height: diameter) }

    /// Converts a 0…1 fraction into a clamped 0…100 whole percentage.
    nonisolated static func percent(from fraction: Double) -> Int {
        guard fraction.isFinite else { return 0 }
        return Int((min(max(fraction, 0), 1) * 100).rounded())
    }

    /// Band for a wing arc (Disk or Memory): calm 0–84%, orange 85–95%, red 96–100%.
    nonisolated static func wingBand(for percent: Int) -> Band {
        if percent >= 96 { return .red }
        if percent >= 85 { return .orange }
        return .normal
    }

    /// Four-dot CPU progression across three bands:
    /// - 0–84%: white dots (<5% = 0, 5–21 = 1, 22–42 = 2, 43–63 = 3, 64–84 = 4)
    /// - 85–95%: orange dots (85–87 = 1, 88–90 = 2, 91–93 = 3, 94–95 = 4)
    /// - 96–100%: red dots (96 = 1, 97 = 2, 98 = 3, 99–100 = 4)
    nonisolated static func cpuDots(for cpuPercent: Int) -> CPUDots {
        let v = min(max(cpuPercent, 0), 100)
        if v >= 96 { return CPUDots(band: .red, count: min(max(v - 95, 1), 4)) }
        if v >= 85 {
            switch v {
            case ...87: return CPUDots(band: .orange, count: 1)
            case ...90: return CPUDots(band: .orange, count: 2)
            case ...93: return CPUDots(band: .orange, count: 3)
            default: return CPUDots(band: .orange, count: 4)
            }
        }
        if v < 5 { return CPUDots(band: .normal, count: 0) }
        if v <= 21 { return CPUDots(band: .normal, count: 1) }
        if v <= 42 { return CPUDots(band: .normal, count: 2) }
        if v <= 63 { return CPUDots(band: .normal, count: 3) }
        return CPUDots(band: .normal, count: 4)
    }

    /// Tracks CPU while calm; spotlights Disk or Memory once one crosses 85% and outranks CPU.
    nonisolated static func headline(disk: Int, cpu: Int, memory: Int) -> Headline {
        let diskStrain = disk >= 85 ? disk : -1
        let memStrain = memory >= 85 ? memory : -1
        let cpuStrain = cpu >= 85 ? cpu : -1
        if diskStrain > cpuStrain && diskStrain >= memStrain { return Headline(channel: .disk, percent: disk) }
        if memStrain > cpuStrain && memStrain > diskStrain { return Headline(channel: .memory, percent: memory) }
        return Headline(channel: .cpu, percent: cpu)
    }

    nonisolated static func accessibilityLabel(cpu: Int, disk: Int, memory: Int) -> String {
        let cpu = min(max(cpu, 0), 100)
        let disk = min(max(disk, 0), 100)
        let memory = min(max(memory, 0), 100)
        func describe(_ name: String, _ value: Int) -> String {
            let suffix = value >= 96 ? " critical" : value >= 85 ? " high" : ""
            return "\(name) \(value) percent\(suffix)"
        }
        return "System status, \(describe("CPU", cpu)), \(describe("Memory", memory)), \(describe("Disk", disk))"
    }

    var accessibilityLabel: String {
        Self.accessibilityLabel(cpu: cpu, disk: disk, memory: memory)
    }

    var body: some View {
        Group {
            if live, !measuring, fixedDate == nil, !offscreen {
                SystemHaloLayer(cpu: cpu, disk: disk, memory: memory, textured: textured,
                                diameter: diameter, foreground: foreground,
                                animation: animation, reduceMotion: reduceMotion)
            } else {
                Canvas { context, _ in
                    context.withCGContext { drawing.draw(cpu: cpu, disk: disk, memory: memory, in: $0) }
                }
                .task {
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    live = true
                }
            }
        }
        .frame(width: diameter, height: diameter)
        .accessibilityElement()
        .accessibilityLabel(accessibilityLabel)
    }

    private var drawing: SystemHaloDrawing {
        SystemHaloDrawing(diameter: diameter, palette: Palette(foreground: foreground, in: environment), textured: textured)
    }

    // MARK: - CPU dots

    static let dotAngles: [Double] = [123, 101, 79, 57]

    struct DotSpec: Equatable {
        let kind: DotKind
        let opacity: Double
        let radiusFactor: Double
    }

    static func dotSpec(index: Int, dots: CPUDots, trackOpacity: Double) -> DotSpec {
        switch dots.band {
        case .normal:
            if index < dots.count {
                return DotSpec(kind: .normal, opacity: 1.0, radiusFactor: 1.50)
            }
            return DotSpec(kind: .dim, opacity: trackOpacity, radiusFactor: 1.36)
        case .orange:
            if index < dots.count {
                return DotSpec(kind: .orange, opacity: 1.0, radiusFactor: 1.56)
            }
            return DotSpec(kind: .normal, opacity: 0.90, radiusFactor: 1.44)
        case .red:
            if index < dots.count {
                return DotSpec(kind: .red, opacity: 1.0, radiusFactor: 1.60)
            }
            return DotSpec(kind: .orange, opacity: 0.96, radiusFactor: 1.48)
        }
    }
}
