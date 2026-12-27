import Foundation

/// What VoiceOver says as the palette's selection moves, a notation chip changes, a switch flips or fails, ⌘K's actions
/// open or their selection moves, or the results change, since keyboard focus stays in the search field.
enum PaletteAnnouncement {
    typealias Machine = CommandPaletteStateMachine

    static func name(of answer: PaletteAnswer) -> String {
        switch answer.kind {
        case .math: "Calculate"
        case .unit: "Convert"
        case .base: "Bases"
        case .color: "Color"
        case .time: "Time"
        case .date: "Date"
        case .currency: "Currency"
        case .later: if case .ask = answer.later { answer.command.verb! } else { "Save for Later" }
        }
    }

    /// What changed between `before` and `after` that VoiceOver should say, or nil when nothing it follows did.
    static func change(from before: Machine, to after: Machine) -> String? {
        guard after.mode == .open, after.reply == nil else { return nil }
        if let (id, message) = after.errors.first(where: { before.errors[$0.key] != $0.value }) {
            let title = after.commands.first { $0.id == id }?.title ?? "Switch"
            return "\(title), \(message)"
        }
        guard before.mode != .open || before.selection != after.selection || before.chip != after.chip
            || before.selected?.isOn != after.selected?.isOn || before.scope != after.scope
            || before.actionSelection != after.actionSelection else { return nil }
        if let action = after.actionSelection {
            return "Actions, \(after.actions[action].title), \(action + 1) of \(after.actions.count)"
        }
        return focus(after)
    }

    /// What is selected now: the answer and its active notation, or the selected command with its section and position.
    static func focus(_ machine: Machine) -> String? {
        guard let selected = machine.selected, let selection = machine.selection else {
            return summary(machine)
        }
        if let answer = selected.answer {
            let choices = answer.choices
            let chip = min(machine.chip, max(choices.count - 1, 0))
            let value = choices.indices.contains(chip) ? choices[chip] : answer.value
            if choices.count > 1 {
                return "\(name(of: answer)), \(value), \(chip + 1) of \(choices.count)"
            }
            return "\(name(of: answer)), \(value)"
        }
        var parts: [String] = []
        if machine.scope == .clipboard {
            parts.append("Clipboard")
        } else {
            parts.append(Machine.section(of: selected).title)
        }
        parts.append(selected.title)
        if let on = selected.isOn { parts += ["switch", on ? "on" : "off"] }
        if !selected.isEnabled { parts.append("dimmed") }
        if let error = machine.errors[selected.id] { parts.append(error) }
        if let group = machine.sections.first(where: { $0.range.contains(selection) }) {
            parts.append("\(selection - group.range.lowerBound + 1) of \(group.count)")
        } else {
            let listStart = machine.listStartIndex
            let listCount = max(machine.results.count - listStart, 0)
            if selection >= listStart, listCount > 0 {
                parts.append("\(selection - listStart + 1) of \(listCount)")
            }
        }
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
}
