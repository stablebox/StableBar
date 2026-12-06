import Foundation

/// The configurations read for the latest contexts since the files last changed, so a front app or screens that match
/// the same profiles as one of them show the bar without reading the files again.
struct ProfileCompositions {
    static let limit = 6

    private struct Entry {
        let context: ConfigurationContext
        let configuration: Configuration
        let loader: ConfigurationLoader
    }

    /// The latest first.
    private var entries: [Entry] = []

    /// What was read for a context that matches the same profiles as `context`.
    mutating func composition(for context: ConfigurationContext) -> (configuration: Configuration, loader: ConfigurationLoader)? {
        guard let index = entries.firstIndex(where: { !$0.loader.profilesMayChange(from: $0.context, to: context) }) else { return nil }
        let entry = entries.remove(at: index)
        entries.insert(entry, at: 0)
        return (entry.configuration, entry.loader)
    }

    mutating func remember(_ configuration: Configuration, loader: ConfigurationLoader, for context: ConfigurationContext) {
        entries.removeAll { !$0.loader.profilesMayChange(from: $0.context, to: context) }
        entries.insert(Entry(context: context, configuration: configuration, loader: loader), at: 0)
        entries = Array(entries.prefix(Self.limit))
    }

    mutating func forget() {
        entries = []
    }
}
