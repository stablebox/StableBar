import SwiftUI

/// The steps that give StableBar Accessibility access from macOS 27.3, in a card beside System Settings.
struct AccessibilityStepsView: View {
    typealias Step = AccessibilityGuideState.Step

    /// Room for the card's shadow. It stays within the gap to System Settings, since the shadow catches clicks.
    static let shadowMargin = 16.0

    let mode: AccessibilityGuideState.Mode
    var width = AccessibilityGuideState.cardWidth
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The size that fits a card of `width` at every step, its shadow included.
    @MainActor static func largestSize(width: CGFloat) -> CGSize {
        let modes = Step.allCases.map(AccessibilityGuideState.Mode.step) + [.limited, .unknown]
        return modes.map { NSHostingView(rootView: AccessibilityStepsView(mode: $0, width: width) {}.card.padding(shadowMargin)).fittingSize }
            .reduce(.zero) { CGSize(width: max($0.width, $1.width), height: max($0.height, $1.height)) }
    }

    var body: some View {
        card.padding(Self.shadowMargin)
            .frame(maxHeight: .infinity, alignment: .top)
            .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: mode)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                Image(nsImage: StableBarIcon.image).resizable().frame(width: 28, height: 28)
                    .accessibilityHidden(true)
                Text("Allow StableBar").font(.system(size: 15, weight: .semibold))
                    .lineLimit(2).minimumScaleFactor(0.8).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Close")
            }
            VStack(alignment: .leading, spacing: 4) {
                row(.add, Text("Click **+** and choose **StableBar**"),
                    "Not in the menu? Click Choose App…\nAlready in the list? Remove it with − first.")
                row(.override, Text("Click **Override System Protections**"), mode == .limited
                    ? "Choose Apps isn’t enough. Click Done and enter your password to remove StableBar, then start again."
                    : "If the sheet names another app, click Cancel. Choose Apps isn’t enough: StableBar shows every app’s menus.")
                row(.review, Text("Click **OK** on all five items"), "Scroll to reach the last ones, then click Allow below them.")
                row(.confirm, Text("Enter your password"), nil)
            }
            Divider()
            Text("macOS shows this warning for any app with this access. StableBar uses it to show and open menus, and to keep windows clear of the bar.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: width)
        .background {
            RoundedRectangle(cornerRadius: 16).fill(SettingsPalette.group).shadow(color: .black.opacity(0.28), radius: 10, y: 4)
        }
        .overlay(RoundedRectangle(cornerRadius: 16).pixelBorder(SettingsPalette.groupBorder))
    }

    private var current: Step? {
        switch mode {
        case let .step(step): step
        case .limited: .override
        case .unknown: nil
        }
    }

    private func row(_ step: Step, _ title: Text, _ note: String?) -> some View {
        let done = current.map { step.rawValue < $0.rawValue } ?? false, isCurrent = step == current
        let tint = mode == .limited ? SettingsPalette.warning : Color.accentColor
        return HStack(alignment: .top, spacing: 10) {
            ZStack {
                Circle().fill(done ? SettingsPalette.success : isCurrent ? tint : Color.primary.opacity(0.1))
                Group {
                    if done { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)) }
                    else { Text(verbatim: "\(step.rawValue)").font(.system(size: 12, weight: .semibold)) }
                }
                .foregroundStyle(done || isCurrent ? Color.white : .secondary)
            }
            .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 3) {
                title.font(.system(size: 13)).foregroundStyle(done ? .secondary : .primary).fixedSize(horizontal: false, vertical: true).padding(.top, 3)
                if let note, isCurrent || mode == .unknown {
                    Text(note).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(isCurrent ? tint.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 9))
        .padding(.horizontal, -8)
        .accessibilityElement(children: .combine)
        .accessibilityValue(done ? "Done" : isCurrent ? "Current step" : "")
    }
}
