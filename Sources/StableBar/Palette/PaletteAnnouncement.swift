import Foundation

/// What VoiceOver says as the palette's focus moves, a switch flips or fails, or the results change, since the focus
/// stays in the search field while the arrows move it through the arms: the arm, the result and where it is in its arm,
/// such as "Commands, Dark Mode, switch, on, 2 of 9".
enum PaletteAnnouncement {
    typealias Machine = CommandPaletteStateMachine

    /// The arm's name, as its header shows it.
    static func name(of axis: Machine.Axis, _ machine: Machine) -> String {
        switch axis {
        case .center: "Search"
        case .north: machine.answer.map(name) ?? "World clock"
        case .south: "Apps & Windows"
        case .west: machine.scope == .clipboard ? "Clipboard" : "Memory"
        case .east: "Commands"
        }
    }

    static func name(of answer: PaletteAnswer) -> String {
        switch answer.kind {
        case .math: "Calculate"
        case .unit: "Convert"
        case .base: "Bases"
        case .color: "Color"
        }
    }

    /// What changed between `before` and `after` that VoiceOver should say, or nil when nothing it follows did. `clocks`
    /// are the world clock's places as it says them, such as "New York, 8:05 AM".
    static func change(from before: Machine, to after: Machine, clocks: [String] = []) -> String? {
        guard after.mode == .open else { return nil }
        if let (id, message) = after.errors.first(where: { before.errors[$0.key] != $0.value }) {
            let title = after.commands.first { $0.id == id }?.title ?? "Switch"
            return "\(title), \(message)"
        }
        guard before.mode != .open || before.axis != after.axis || before.selection != after.selection || before.chip != after.chip
            || before.selected?.isOn != after.selected?.isOn || before.scope != after.scope else { return nil }
        return focus(after, clocks: clocks)
    }

    /// Where the focus is: the answer or world clock's place on the north arm, or the result selected and its arm.
    static func focus(_ machine: Machine, clocks: [String] = []) -> String? {
        if machine.axis == .north || (machine.axis == .center && machine.selected?.answer != nil) {
            return north(machine, clocks: clocks)
        }
        guard let selected = machine.selected, let selection = machine.selection else {
            return machine.axis == .center ? summary(machine) : nil
        }
        let axis = machine.axis == .center ? Machine.arm(of: selected) : machine.axis
        let arm = machine.arms[axis]
        var parts = [name(of: axis, machine), selected.title]
        if let on = selected.isOn { parts += ["switch", on ? "on" : "off"] }
        if !selected.isEnabled { parts.append("dimmed") }
        if let error = machine.errors[selected.id] { parts.append(error) }
        if let position = arm.firstIndex(of: selection) { parts.append("\(position + 1) of \(arm.count)") }
        return parts.joined(separator: ", ")
    }

    /// The results for what's typed, said once typing pauses: the answer, how many results and the best match.
    static func summary(_ machine: Machine) -> String {
        var parts: [String] = []
        if let answer = machine.answer { parts += [name(of: answer), answer.value] }
        // The answer isn't one of the results counted.
        let count = machine.results.count { $0.command.answer == nil }
        parts.append(count == 0 ? "No results" : count == 1 ? "1 result" : "\(count) results")
        if let selected = machine.selected, selected.answer == nil { parts.append("best match \(selected.title)") }
        return parts.joined(separator: ", ")
    }

    private static func north(_ machine: Machine, clocks: [String]) -> String? {
        let count = machine.northCount
        guard count > 0 else { return nil }
        let chip = min(machine.chip, count - 1)
        let value: String
        if let answer = machine.answer {
            value = answer.choices[chip]
        } else {
            guard clocks.indices.contains(chip) else { return nil }
            value = clocks[chip]
        }
        return "\(name(of: .north, machine)), \(value), \(chip + 1) of \(count)"
    }
}
