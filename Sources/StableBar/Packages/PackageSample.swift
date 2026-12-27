import Foundation

/// What the Store draws a package's widgets with, from the optional `sample.json` beside `package.json`: the output each
/// script would print, in one or more states. Nothing in the package runs for a preview.
struct PackageSample: Decodable, Sendable {
    enum Focus: String, Decodable, Sendable { case bar, popup }

    struct State: Decodable, Sendable {
        /// Labels the state when there are several.
        let name: String?
        /// What each script widget, by id, and each script provider, by name, prints in this state.
        let outputs: [String: ScriptOutput]

        enum CodingKeys: String, CodingKey, CaseIterable { case name, outputs }

        init(name: String, outputs: [String: ScriptOutput]) {
            self.name = name
            self.outputs = outputs
        }

        init(from decoder: Decoder) throws {
            try decoder.rejectUnknownKeys(CodingKeys.self)
            let values = try decoder.container(keyedBy: CodingKeys.self)
            name = try values.decodeIfPresent(String.self, forKey: .name)
            outputs = try values.decode([String: ScriptOutput].self, forKey: .outputs)
        }
    }

    /// What the Store shows first: the widget on the bar, or its popup open. Without it, the popup when the widget has one.
    let focus: Focus?
    /// The first is shown first.
    private(set) var states: [State]

    enum CodingKeys: String, CodingKey, CaseIterable { case focus, states }

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        focus = try values.decodeIfPresent(Focus.self, forKey: .focus)
        states = try values.decode([State].self, forKey: .states)
    }

    /// The sample with what the widget shows on the bar now, `outputs`, before its own states.
    func onBar(_ outputs: [String: ScriptOutput]) -> PackageSample {
        var sample = self
        sample.states = [State(name: "On your bar", outputs: outputs)] + states.map { State(name: $0.name ?? "Sample", outputs: $0.outputs) }
        return sample
    }

    /// The sample in `data`. `$PACKAGE_DIR` in it is `directory`, as a script's output has it.
    init(_ data: Data, directory: URL) throws {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            let path = try encoder.encode(directory.path).dropFirst().dropLast()
            self = try JSONDecoder().decode(PackageSample.self, from: data.replacing(Data("$PACKAGE_DIR".utf8), with: path))
        } catch {
            throw WidgetPackageError.invalidSample(errorMessage(error))
        }
        guard !states.isEmpty else { throw WidgetPackageError.invalidSample("states: It needs at least one state.") }
        if states.count > 1, states.contains(where: { $0.name == nil }) {
            throw WidgetPackageError.invalidSample("states: Each state needs a name when there are several.")
        }
    }

    /// The sample in `directory`, or nil when it has none. Throws when the file is malformed, or names a widget or provider
    /// other than the script widgets and script providers among `widgets` and `providers`.
    static func read(in directory: URL, widgets: [WidgetConfiguration], providers: [String: ProviderConfiguration]) throws -> PackageSample? {
        guard FileManager.default.fileExists(atPath: directory.appending(path: "sample.json").path) else { return nil }
        let sample = try PackageSample(Data(contentsOf: packageFile("sample.json", inside: directory)), directory: directory)
        let scripts = widgets.filter { if case .script = $0.content { true } else { false } }.map(\.id)
            + providers.filter { [DataSourceType.command.name, DataSourceType.stream.name, DataSourceType.http.name].contains($0.value.type) }.keys
        for name in sample.states.flatMap(\.outputs.keys).sorted() where !scripts.contains(name) {
            throw WidgetPackageError.unknownSampleOutput(name)
        }
        return sample
    }
}

extension WidgetPackageInspection {
    /// Throws what is wrong with the package's sample, for its author. Loading a package ignores a sample it can't read,
    /// since a preview must not keep the package from working.
    func checkSample() throws {
        _ = try PackageSample.read(in: directory, widgets: widgets, providers: providers)
    }
}
