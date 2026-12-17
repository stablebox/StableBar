import Foundation

/// How often and how lately each command ran, which orders the palette's commands: runs count for more the more lately
/// they were, so a command used often last month gives way to one used today.
struct PaletteUsage: Codable, Equatable, Sendable {
    struct Runs: Codable, Equatable, Sendable {
        var count: Double
        var last: Date
    }

    private(set) var runs: [String: Runs] = [:]

    /// The most commands it keeps, dropping the least used.
    static let limit = 200
    /// The runs counted in all before every count fades, as zsh's z ages its scores.
    static let fadeAfter = 1000.0

    /// Counts a run of the command with `id` at `now`.
    mutating func record(_ id: String, at now: Date) {
        runs[id] = Runs(count: (runs[id]?.count ?? 0) + 1, last: now)
        if runs.values.reduce(0, { $0 + $1.count }) > Self.fadeAfter {
            runs = runs.mapValues { Runs(count: $0.count * 0.9, last: $0.last) }.filter { $0.value.count >= 1 }
        }
        if runs.count > Self.limit {
            for id in ranked(at: now).dropFirst(Self.limit) { runs[id] = nil }
        }
    }

    mutating func forget(_ id: String) {
        runs[id] = nil
    }

    /// The commands' ids, the most used lately first.
    func ranked(at now: Date) -> [String] {
        runs.map { (id: $0.key, score: Self.score($0.value, at: now)) }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.id < $1.id }
            .map(\.id)
    }

    /// Runs weigh four times as much within the hour, twice within the day, half within the week and a quarter after.
    private static func score(_ runs: Runs, at now: Date) -> Double {
        let age = now.timeIntervalSince(runs.last)
        let weight = age < 3600 ? 4 : age < 86_400 ? 2 : age < 604_800 ? 0.5 : 0.25
        return runs.count * weight
    }
}
