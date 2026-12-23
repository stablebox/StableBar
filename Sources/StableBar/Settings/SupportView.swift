import AppKit
import SwiftUI

extension EnvironmentValues {
    /// What Star on GitHub shows instead of asking `gh`, so a scene draws the same page everywhere.
    @Entry var starRequestSample: StarRequest.State?
}

/// Settings › Support StableBar: StableBar's Ko-fi page and a star on GitHub.
struct SupportView: View {
    @Environment(\.starRequestSample) private var sample
    @State private var starRequest = StarRequest(defaults: nil)

    var body: some View {
        VStack(spacing: 0) {
            SettingsPageHeader(CustomizationSection.support.rawValue)
            Divider()
            SettingsScrollView(maxWidth: 520) { _ in
                VStack(spacing: 0) {
                    Image(nsImage: StableBarIcon.image)
                        .resizable()
                        .frame(width: 96, height: 96)
                        .accessibilityHidden(true)
                    Text("Enjoying StableBar?")
                        .font(.system(size: 20, weight: .semibold))
                        .padding(.top, 12)
                    Text("It's free and open source, with no ads and no analytics. If it's useful to you, you can buy us a coffee on Ko-fi.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 400)
                        .padding(.top, 6)
                    Button {
                        NSWorkspace.shared.open(URL(string: "https://ko-fi.com/stablebar")!)
                    } label: {
                        Label("Buy us a coffee", systemImage: "cup.and.saucer.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .padding(.top, 18)
                    LabeledContent {
                        starButton
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("A star on GitHub helps too")
                            Text(starHint).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .labeledContentStyle(GroupRowStyle())
                    .padding(.top, -1)
                    .settingsCard()
                    .padding(.top, 32)
                }
                .font(.system(size: 13))
                .padding(.vertical, 36)
            }
        }
        .animation(.easeOut(duration: 0.12), value: starRequest.state)
        .task {
            if let sample {
                starRequest = StarRequest(sample: sample)
            } else {
                await starRequest.refresh()
            }
        }
    }

    private var starButton: some View {
        Button {
            Task { await starRequest.star() }
        } label: {
            Label {
                Text(isStarred ? "Starred on GitHub" : "Star on GitHub")
            } icon: {
                if starRequest.isStarring {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: isStarred ? "star.fill" : "star")
                }
            }
        }
        .disabled(starRequest.isStarring || starRequest.state == .checking)
        .help(starRequest.help)
    }

    private var starHint: String {
        if case let .thanked(account) = starRequest.state { return "Thanks for the star, @\(account)!" }
        return "It helps other people find StableBar."
    }

    /// A request without defaults is answered only by a star.
    private var isStarred: Bool {
        switch starRequest.state {
        case .thanked, .answered: true
        default: false
        }
    }
}
