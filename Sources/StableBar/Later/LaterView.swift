import AppKit
import SwiftUI

extension EnvironmentValues {
    /// What the Later widget and its popup show in place of what's kept on this Mac, as in the Store's preview.
    @Entry var laterSample: Later?
}

/// How Later writes times.
enum LaterTime {
    /// The time left, such as 1h 12m, 12m or, in the last minute, 45s.
    static func left(_ seconds: TimeInterval) -> String {
        guard seconds > 60 else { return "\(max(Int(seconds.rounded(.up)), 0))s" }
        let minutes = Int((seconds / 60).rounded(.up))
        return minutes < 60 ? "\(minutes)m" : minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
    }

    /// A time and, on another day, its day, such as 16:42, Tomorrow 09:00, Fri 14:00 or 5 Jan 09:00.
    static func label(_ date: Date, now: Date) -> String {
        [dayLabel(date, now: now), time(date)].compactMap { $0 }.joined(separator: " ")
    }

    /// The day of a date, or nil for today.
    private static func dayLabel(_ date: Date, now: Date) -> String? {
        let calendar = Calendar.autoupdatingCurrent
        if calendar.isDate(date, inSameDayAs: now) { return nil }
        if calendar.isDate(date, inSameDayAs: calendar.date(byAdding: .day, value: 1, to: now)!) { return "Tomorrow" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day!
        return date.formatted((2...6).contains(days) ? weekdayStyle : dayStyle)
    }

    /// When something is due, such as 2h · 16:42; nil for an idea.
    static func label(_ when: LaterReading.When?, now: Date) -> String? {
        switch when {
        case let .after(seconds): "\(left(seconds)) · \(label(now.addingTimeInterval(seconds), now: now))"
        case let .at(date): label(date, now: now)
        case nil: nil
        }
    }

    /// The same with how often it comes back, such as Every day 09:00, Every Fri 16:00, Weekdays 09:30 or Every 45m.
    static func label(_ reading: LaterReading, now: Date) -> String? {
        guard let repeats = reading.repeats, let when = reading.when else { return label(reading.when, now: now) }
        return label(repeats, from: when.date(from: now))
    }

    static func label(_ repeats: LaterRepeat, from first: Date) -> String {
        if repeats.unit == .second { return "Every \(left(Double(repeats.every)))" }
        let time = time(first), calendar = Calendar.autoupdatingCurrent
        let days = switch repeats.weekdays {
        case []: first.formatted(weekdayStyle)
        case LaterRepeat.onWeekdays.weekdays: "Weekdays"
        case LaterRepeat.onWeekends.weekdays: "Weekends"
        case let days: days.map { calendar.shortWeekdaySymbols[$0 - 1] }.joined(separator: ", ")
        }
        let date = switch repeats.unit {
        case .second, .day: ""
        case .week: days
        case .month: "on the \(ordinals.string(from: calendar.component(.day, from: first) as NSNumber)!)"
        case .year: first.formatted(dayStyle)
        }
        let start = switch (repeats.unit, repeats.every) {
        case (.day, 1): "Every day"
        case (.week, 1): repeats.weekdays.isEmpty ? "Every" : ""
        case (.month, 1): "Monthly"
        case (.year, 1): "Every"
        case let (unit, every): "Every \(every) \(unit.rawValue)s"
        }
        return [start, date, time].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// What a request does with `items`, such as Move to Fri 15:00, +5m · 14:47 or Found 3; once it `isDone`, Moved to Fri 15:00.
    static func label(_ request: LaterRequest, _ items: [LaterItem], now: Date, isDone: Bool = false) -> String {
        // One item says the very time it gets.
        let due = items.count == 1 ? request.applied(to: items[0], at: now).due : nil
        switch request.action {
        case let .move(when, saysTime):
            let date = due ?? when.date(from: now)
            return "\(isDone ? "Moved" : "Move") to \(saysTime || due != nil ? label(date, now: now) : dayLabel(date, now: now) ?? "Today")"
        case let .postpone(seconds): return (["+\(left(seconds))"] + [due.map { label($0, now: now) }].compactMap(\.self)).joined(separator: " · ")
        case .finish: return "Done"
        case .remove: return isDone ? "Removed" : "Remove"
        case .pause: return isDone ? "Paused" : "Pause"
        case .resume: return isDone ? "Resumed" : "Resume"
        case .find, .recall: return "Found \(request.ids.count)"
        }
    }

    /// One item's title, or how many there are.
    static func names(_ items: [LaterItem]) -> String { items.count == 1 ? items[0].title : "\(items.count) things" }

    /// The day something was done, such as Today, Yesterday or Mon 21 Dec.
    static func day(_ date: Date, now: Date) -> String {
        let calendar = Calendar.autoupdatingCurrent
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if calendar.isDate(date, inSameDayAs: calendar.date(byAdding: .day, value: -1, to: now)!) { return "Yesterday" }
        return date.formatted(longDayStyle)
    }

    /// With a 12-hour clock, a full hour is 9 AM: 9:00 AM doesn't fit everywhere.
    static func time(_ date: Date) -> String {
        let is12Hour = [.oneToTwelve, .zeroToEleven].contains(Locale.autoupdatingCurrent.hourCycle)
        return date.formatted(is12Hour && Calendar.autoupdatingCurrent.component(.minute, from: date) == 0 ? hourStyle : timeStyle)
    }
    /// The time that many minutes after midnight.
    static func time(minutes: Int) -> String {
        time(Calendar.autoupdatingCurrent.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: .now)!)
    }
    static func hour(_ date: Date) -> String { date.formatted(hourStyle) }
    static func weekday(_ date: Date) -> String { date.formatted(weekdayStyle) }

    private static let hourStyle = Date.FormatStyle().hour()
    private static let timeStyle = Date.FormatStyle(date: .omitted, time: .shortened)
    private static let weekdayStyle = Date.FormatStyle().weekday(.abbreviated)
    private static let dayStyle = Date.FormatStyle().day().month(.abbreviated)
    private static let longDayStyle = Date.FormatStyle().weekday(.abbreviated).day().month(.abbreviated)
    private static let ordinals = {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en")
        formatter.numberStyle = .ordinal
        return formatter
    }()
}

extension LaterTime {
    /// Each midnight before `date`, when its label reads differently.
    static func midnights(until date: Date) -> [Date] {
        let calendar = Calendar.autoupdatingCurrent, today = calendar.startOfDay(for: .now)
        return (0...7).map { calendar.date(byAdding: .day, value: -$0, to: calendar.startOfDay(for: date))! }.filter { $0 > today }.reversed()
    }
}

/// The moments the time left until `due` reads differently: each minute, then each second of the last one.
struct LaterSchedule: TimelineSchedule {
    let due: Date

    func entries(from start: Date, mode: Mode) -> AnyIterator<Date> {
        var next: Date? = start
        return AnyIterator {
            guard let date = next else { return nil }
            let left = due.timeIntervalSince(date)
            let step: TimeInterval = left > 60 ? 60 : 1
            next = left > 0 ? due.addingTimeInterval(-((left / step).rounded(.up) - 1) * step) : nil
            return date
        }
    }
}

/// The Later widget on the bar: what's due, else the next timer as a ring that empties, else a quiet bookmark.
struct LaterPillView: View {
    let appearance: WidgetAppearance
    let colors: AgentStatusColors
    let padding: EdgeInsets
    @Environment(\.laterSample) private var sample
    @Environment(\.fixedDate) private var fixedDate
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var later: Later { sample ?? .shared }

    var body: some View {
        let due = later.items.filter(\.rang)
        let shown = later.shown
        HStack(spacing: 5) {
            if let first = due.first {
                Image(systemName: "bell.fill").font(.system(size: appearance.iconSize)).foregroundStyle(colors.waiting)
                Text(first.title).font(appearance.font).lineLimit(1).frame(maxWidth: 160).fixedSize()
                if due.count > 1 {
                    Text("+\(due.count - 1)").font(appearance.font(size: max(appearance.iconSize - 3, 8), weight: .semibold)).monospacedDigit().opacity(0.6)
                }
            } else if let reminder = shown, reminder.kind == .reminder {
                Image(systemName: "bell").font(.system(size: appearance.iconSize))
                Text(reminder.title).font(appearance.font).lineLimit(1).frame(maxWidth: 160).fixedSize()
                TimelineView(.explicit(LaterTime.midnights(until: reminder.due!))) { _ in
                    Text(LaterTime.label(reminder.due!, now: fixedDate ?? .now)).font(appearance.font).monospacedDigit().lineLimit(1).opacity(0.7)
                }
            } else if let timer = shown {
                Image(systemName: "circle").font(.system(size: appearance.iconSize)).hidden().overlay {
                    LaterCountdown(item: timer) { now in
                        LaterRing(value: timer.remaining(at: now), size: appearance.iconSize, color: appearance.foreground)
                    }
                }
                LaterCountdown(item: timer) { now in
                    Text(LaterTime.left(timer.due!.timeIntervalSince(now))).font(appearance.font).monospacedDigit().lineLimit(1)
                }
            } else {
                Image(systemName: "bookmark").font(.system(size: appearance.iconSize))
            }
        }
        .foregroundStyle(appearance.foreground)
        .padding(padding)
        .modifier(LaterLanding(count: later.items.count))
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.3), value: due.map(\.id))
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.3), value: shown?.id)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(later.status.map { "Later, \($0)" } ?? "Later")
    }
}

/// Draws `content` again each time the time left of `item` reads differently.
private struct LaterCountdown<Content: View>: View {
    let item: LaterItem
    @ViewBuilder let content: (Date) -> Content
    @Environment(\.fixedDate) private var fixedDate

    var body: some View {
        if let still = item.pausedAt ?? fixedDate {
            content(still)
        } else {
            TimelineView(LaterSchedule(due: item.due!)) { context in content(context.date) }
        }
    }
}

private struct LaterRing: View {
    let value: Double
    let size: Double
    let color: Color

    var body: some View {
        ProgressRing(value: value, animation: WidgetAnimation(curve: .smooth, duration: 0.4), color: color,
                     track: AnyShapeStyle(color.opacity(0.22)), lineWidth: max(size * 0.16, 1.5), gap: 0)
            .frame(width: size, height: size)
    }
}

/// The widget takes in something newly kept: it swells slightly and glides back to rest, or fades with Reduce Motion on.
private struct LaterLanding: ViewModifier {
    let count: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var swell = 0.0

    func body(content: Content) -> some View {
        content
            .scaleEffect(reduceMotion ? 1 : 1 + swell * 0.1)
            .opacity(reduceMotion ? 1 - swell * 0.5 : 1)
            .onChange(of: count) { old, new in
                guard new > old else { return }
                withAnimation(.snappy(duration: 0.12)) { swell = 1 } completion: {
                    withAnimation(.spring(duration: 0.42, bounce: 0.14)) { swell = 0 }
                }
            }
    }
}

// MARK: Popup

/// The Later widget's popup: a composer, then what's due, what comes up and the ideas.
struct LaterDetails: View {
    /// Everything in the popup moves on the curve its edge does, so nothing slides against it.
    nonisolated static let motion = WidgetAnimation(curve: .smooth, duration: 0.34)

    let appearance: WidgetAppearance
    /// The popup's look under the pointer, which a row takes while hovered.
    let hover: WidgetAppearance
    let colors: AgentStatusColors
    @Environment(\.laterSample) private var sample
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.barPreview) private var preview
    @Environment(\.offscreenSnapshot) private var offscreen
    @Environment(\.popupNavigation) private var navigation
    /// Counts up to focus the field.
    @State private var focus = 0
    @State private var isTyping = false
    /// The item the arrow keys are on.
    @State private var selected: String?
    /// Whether what comes next into the list comes from the field.
    @State private var isKeeping = false

    /// What the popup's layout depends on.
    private struct Layout: Equatable {
        let items: [LaterItem]
        let draft: LaterStateMachine.Draft?
        let edit: LaterStateMachine.Edit?
        let undoable: LaterStateMachine.Undoable?
        let history: [LaterDone]
        let showsHistory: Bool
    }

    private var later: Later { sample ?? .shared }
    private var radius: Double { max(appearance.cornerRadius - 4, 8) }

    /// What the sentence asks about, which the list then shows alone.
    private var found: LaterRequest? { later.draft?.found }
    private var showsHistory: Bool { later.showsHistory && found == nil }
    private var items: [LaterItem] { found.map { found in later.items.filter { found.ids.contains($0.id) } } ?? later.items }
    private var foundDone: [LaterDone] { found.map { found in later.history.filter { found.ids.contains($0.id) } } ?? [] }
    private var due: [LaterItem] { items.filter(\.rang) }
    private var coming: [LaterItem] { items.filter { !$0.rang && $0.due != nil }.sorted { $0.due! < $1.due! } }
    private var ideas: [LaterItem] { items.filter { $0.due == nil }.reversed() }
    private var listed: [LaterItem] { showsHistory ? [] : due + coming + ideas }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LaterComposer(draft: later.draft, later: later, appearance: appearance, radius: radius, isFocused: isTyping && selected == nil, keep: keep) { field }
            if showsHistory {
                history(later.history)
            } else if later.items.isEmpty, found == nil {
                LaterExamples(context: later.context, appearance: appearance, radius: radius) { later.type($0) }.transition(.opacity)
            } else {
                if !items.isEmpty { list }
                if !foundDone.isEmpty { history(foundDone) }
            }
            if let undoable = later.undoable { undoLine(undoable).transition(.opacity) }
            if found == nil, later.showsHistory || !later.history.isEmpty { historyButtons.transition(.opacity) }
        }
        .foregroundStyle(appearance.foreground)
        .coordinateSpace(.named(LaterArrival.space))
        .animation(reduceMotion ? .easeOut(duration: 0.15) : Self.motion.value,
                   value: Layout(items: later.items, draft: later.draft, edit: later.edit, undoable: later.undoable, history: later.history, showsHistory: later.showsHistory))
        .onAppear {
            navigation?.cancel = goBack
            if !preview, !offscreen { later.popupOpened() }
        }
        .onDisappear {
            navigation?.cancel = nil
            later.popupClosed()
        }
    }

    private var field: some View {
        let placeholder = later.draft.map { $0.reading.kind == .timer ? "What’s it for? Optional" : "What about?" } ?? "Write anything, or “tom 9 invoice”"
        return Group {
            if preview || offscreen {
                LaterFieldPicture(draft: later.draft, placeholder: placeholder, fontName: appearance.fontName, fontSize: appearance.fontSize + 1, foreground: appearance.foreground,
                                  accent: appearance.accent)
            } else {
                LaterField(draft: later.draft, placeholder: placeholder, fontName: appearance.fontName, fontSize: appearance.fontSize + 1, foreground: appearance.foreground,
                           accent: appearance.accent, focus: focus, canUndoDone: later.undoable != nil,
                           onChange: {
                               selected = nil
                               // What a request hid comes back in its place, not from the field.
                               isKeeping = false
                               later.type($0)
                           },
                           onSubmit: { selected.map { later.beginEdit($0) } ?? keep() },
                           onTab: tab,
                           onDismiss: { $0 == .when ? later.choose(later.draft!.id, nil) : later.file(under: nil) },
                           onNudge: nudgeDraft, onMove: move, onSpace: finishSelected, onUndoDone: undo, onFocusChange: { isTyping = $0 })
            }
        }
    }

    private func undoLine(_ undoable: LaterStateMachine.Undoable) -> some View {
        HStack(spacing: 10) {
            switch undoable {
            case let .done(done):
                Text("Done: \(LaterTime.names(done.map(\.item)))").lineLimit(1).opacity(0.6)
                Spacer(minLength: 0)
                // Its circle ends only this time, so what ends the rest is offered here.
                if done.count == 1, let next = later.items.first(where: { $0.id == done[0].item.id }) {
                    Button("Stop Repeating") { later.stopRepeating(next.id) }.opacity(0.7)
                }
            case let .changed(items):
                Text("Changed: \(LaterTime.names(items))").lineLimit(1).opacity(0.6)
                Spacer(minLength: 0)
            case let .cleared(history):
                Text("Cleared \(history.count) from History").lineLimit(1).opacity(0.6)
                Spacer(minLength: 0)
            }
            Button("Undo", action: undo).fontWeight(.semibold)
        }
        .buttonStyle(PressButtonStyle())
        .font(appearance.font(size: appearance.fontSize - 1))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(appearance.foreground.opacity(0.05), in: RoundedRectangle(cornerRadius: radius - 2, style: .continuous))
    }

    private var historyButtons: some View {
        HStack {
            Button {
                selected = nil
                later.showsHistory.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: later.showsHistory ? "chevron.left" : "clock.arrow.circlepath").frame(width: 15)
                    Text(later.showsHistory ? "Back" : "History")
                }
                .contentShape(Rectangle())
            }
            Spacer()
            if later.showsHistory, !later.history.isEmpty {
                Button("Clear All") { later.clearHistory() }.transition(.opacity)
            }
        }
        .buttonStyle(PressButtonStyle())
        .font(appearance.font(size: appearance.fontSize - 1.5, weight: .medium))
        .opacity(0.55)
        .padding(.horizontal, 8)
    }

    private func history(_ done: [LaterDone]) -> some View {
        LaterHistory(done: done, days: later.configuration.historyDays, appearance: appearance, hover: hover, radius: radius) {
            isKeeping = false
            later.showsHistory = false
            later.restore($0)
        }
        .transition(.opacity)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(due) { row($0) }
            ForEach(coming) { row($0) }
            if !ideas.isEmpty, ideas.count < listed.count {
                Rectangle().fill(appearance.foreground.opacity(0.08)).frame(height: 1).padding(.horizontal, 6).padding(.vertical, 4)
            }
            ForEach(ideas) { row($0) }
        }
    }

    private func row(_ item: LaterItem) -> some View {
        // While the sentence is for a project, what's already filed under it stands out, as does what's due.
        let project = later.draft?.reading.project
        let dims = !item.rang && item.project != project && later.items.contains { $0.project != nil && $0.project == project }
        return LaterRow(item: item, edit: later.edit?.id == item.id ? later.edit : nil, later: later, appearance: appearance, hover: hover, colors: colors,
                        radius: radius, isSelected: selected == item.id) { focus += 1 }
            .opacity(dims ? 0.35 : 1)
            .transition(LaterArrival(travels: isKeeping && !reduceMotion, radius: radius - 1))
    }

    private func keep() {
        // What a request changed was in the list already.
        isKeeping = later.draft?.request == nil
        later.showsHistory = false
        later.submit()
        focus += 1
    }

    private func undo() {
        isKeeping = false
        later.undo()
    }

    private func tab() {
        if let draft = later.draft {
            if !draft.requests.isEmpty {
                later.acceptRequests()
            } else if let suggestion = draft.suggestion, draft.reading.when == nil { later.choose(draft.id, suggestion) }
        } else {
            move(1)
        }
    }

    private func move(_ step: Int) {
        let index = (listed.firstIndex { $0.id == selected } ?? -1) + step
        if index < listed.count { selected = index < 0 ? nil : listed[index].id }
    }

    private func finishSelected() {
        guard let index = listed.firstIndex(where: { $0.id == selected }) else { return }
        later.done(listed[index].id)
        selected = listed.isEmpty ? nil : listed[min(index, listed.count - 1)].id
    }

    /// Escape closes the time picker, leaves an edit, then the list; false once it can close the popup.
    private func goBack() -> Bool {
        if later.draft?.isPicking == true || later.edit?.isPicking == true {
            later.endPick()
        } else if later.edit != nil {
            later.cancelEdit()
            focus += 1
        } else if selected != nil {
            selected = nil
        } else if later.showsHistory {
            later.showsHistory = false
        } else {
            return false
        }
        return true
    }

    private func nudgeDraft(_ steps: Int, _ size: LaterTimeStep.Size) {
        guard let draft = later.draft, let when = LaterTimeStep.pressed(draft.reading.when, steps, size) else { return }
        later.choose(draft.id, when)
    }
}

private extension LaterTimeStep {
    /// `when` moved by an arrow key, which is felt.
    @MainActor static func pressed(_ when: LaterReading.When?, _ steps: Int, _ size: Size) -> LaterReading.When? {
        let result = nudge(when, by: steps, size: size, now: .now)
        result?.hitsEnd == false ? Haptic.detent() : Haptic.thunk()
        return result?.when
    }
}

/// How a row comes into the list: what was just kept lifts off the field as a card and is set down in its place, and the
/// rest fades in.
private struct LaterArrival: Transition {
    nonisolated static let space = "later"
    let travels: Bool
    let radius: Double

    func body(content: Content, phase: TransitionPhase) -> some View {
        let isLeavingField = travels && phase == .willAppear, card = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                // It covers the rows it passes.
                card.fill(.regularMaterial)
                    .shadow(color: .black.opacity(0.3), radius: 8, y: 3)
                    .opacity(isLeavingField ? 1 : 0)
                    .animation(.easeOut(duration: 0.16).delay(0.2), value: isLeavingField)
            }
            .opacity(phase.isIdentity ? 1 : 0)
            // It shows as it sets off, not halfway.
            .animation(.easeOut(duration: 0.1), value: phase.isIdentity)
            .visualEffect { view, proxy in view.offset(y: isLeavingField ? -proxy.frame(in: .named(Self.space)).minY : 0) }
    }
}

/// Sentences to try while nothing is kept, with what each becomes.
private struct LaterExamples: View {
    let context: LaterContext
    let appearance: WidgetAppearance
    let radius: Double
    let type: (String) -> Void
    @Environment(\.fixedDate) private var fixedDate
    @State private var hovered: String?

    var body: some View {
        let now = fixedDate ?? .now
        VStack(alignment: .leading, spacing: 2) {
            ForEach(["2hr", "tom 9 invoice", "every friday 16h timesheet", "Migrate app to Rust"], id: \.self) { text in
                let reading = LaterSentence.analyze(text, context, now: now).reading, strength = hovered == text ? 0.25 : 0
                Button { type(text) } label: {
                    HStack(spacing: 9) {
                        Image(systemName: reading.kind.symbol).fontWeight(.medium).opacity(0.4 + strength).frame(width: 15)
                        Text(text).fontWeight(.medium).opacity(0.76 + strength)
                        Spacer(minLength: 6)
                        Text(LaterTime.label(reading, now: now) ?? "Idea")
                            .opacity(0.45 + strength)
                    }
                    .font(appearance.font(size: appearance.fontSize - 1))
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(appearance.foreground.opacity(strength / 4), in: RoundedRectangle(cornerRadius: radius - 2, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressButtonStyle(depth: 0.02))
                .onHover { hovered = $0 ? text : nil }
            }
        }
        .animation(.easeOut(duration: 0.1), value: hovered)
    }
}

/// What's done, the latest first under its day, to keep again or copy.
private struct LaterHistory: View {
    let done: [LaterDone]
    /// How long they're kept.
    let days: Int
    let appearance: WidgetAppearance
    let hover: WidgetAppearance
    let radius: Double
    let restore: (LaterDone) -> Void
    @Environment(\.fixedDate) private var fixedDate

    var body: some View {
        let now = fixedDate ?? .now
        let groups = Dictionary(grouping: done) { Calendar.autoupdatingCurrent.startOfDay(for: $0.date) }.sorted { $0.key > $1.key }
        if groups.isEmpty {
            Text(days == 0 ? "History is off in this widget’s settings." : "Nothing done yet.")
                .font(appearance.font(size: appearance.fontSize - 1)).opacity(0.5).padding(.horizontal, 8).padding(.vertical, 6)
        } else {
            CappedScrollLayout(maxHeight: 340) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(groups, id: \.key) { day, done in
                            Text(LaterTime.day(day, now: now))
                                .font(appearance.font(size: appearance.fontSize - 2, weight: .semibold))
                                .opacity(0.5)
                                .padding(.horizontal, 8)
                                .padding(.top, day == groups[0].key ? 0 : 8)
                            ForEach(done.reversed()) { LaterHistoryRow(done: $0, appearance: appearance, hover: hover, radius: radius, restore: restore) }
                        }
                    }
                }
                .scrollIndicators(.never)
            }
        }
    }
}

private struct LaterHistoryRow: View {
    let done: LaterDone
    let appearance: WidgetAppearance
    let hover: WidgetAppearance
    let radius: Double
    let restore: (LaterDone) -> Void
    @State private var hovered = false

    var body: some View {
        let size = appearance.fontSize
        HStack(spacing: 9) {
            Image(systemName: "checkmark").font(.system(size: size - 3, weight: .semibold)).opacity(0.45).frame(width: 17)
            Text(done.item.title).font(appearance.font(size: size - 0.5, weight: .medium)).lineLimit(1).opacity(0.8)
            if let project = done.item.project, project != done.item.title {
                Text(project).font(appearance.font(size: size - 2.5)).lineLimit(1).opacity(0.45)
            }
            Spacer(minLength: 6)
            Text(LaterTime.time(done.date)).font(appearance.font(size: size - 1.5)).monospacedDigit().opacity(hovered ? 0 : 0.5).fixedSize()
                .frame(minWidth: 44, alignment: .trailing)
                .overlay(alignment: .trailing) {
                    HStack(spacing: 4) {
                        button("doc.on.doc", "Copy") { ClipboardHistory.shared.put(done.item.text, pasting: false) }
                        button("arrow.uturn.backward", "Keep again") { restore(done) }
                    }
                    .opacity(hovered ? 1 : 0)
                }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .foregroundStyle(hovered ? hover.foreground : appearance.foreground)
        .background(hover.background.opacity(hovered ? 1 : 0), in: RoundedRectangle(cornerRadius: radius - 1, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.1), value: hovered)
        .help(done.item.text)
    }

    private func button(_ symbol: String, _ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: appearance.fontSize - 1.5)).opacity(0.7).frame(width: 20, height: 17).contentShape(Rectangle()) }
            .buttonStyle(PressButtonStyle(depth: 0.1))
            .help(name)
            .accessibilityLabel("\(name): \(done.item.title)")
    }
}

/// Something kept: click its circle once it's done, its time for the time picker, or the rest to open it. What the
/// pointer brings out has its room already, so nothing moves under it.
private struct LaterRow: View {
    let item: LaterItem
    /// What's being changed while it's open.
    let edit: LaterStateMachine.Edit?
    let later: Later
    let appearance: WidgetAppearance
    let hover: WidgetAppearance
    let colors: AgentStatusColors
    let radius: Double
    /// Whether the arrow keys are on it.
    let isSelected: Bool
    /// Called when an edit ends here.
    let onEditEnd: () -> Void
    @State private var hovered = false
    @State private var onCircle = false
    @State private var finished = false
    @FocusState private var titleFocused: Bool
    @Environment(\.fixedDate) private var fixedDate
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var size: Double { appearance.fontSize }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius - 1, style: .continuous), active = hovered || isSelected || edit != nil
        HStack(alignment: .top, spacing: 9) {
            doneButton
            VStack(alignment: .leading, spacing: edit == nil ? 3 : 9) {
                if let edit {
                    title(edit).transition(.identity)
                    open(edit).transition(.opacity)
                } else {
                    Text(item.title).font(appearance.font(size: size, weight: .semibold)).lineLimit(2).strikethrough(finished).transition(.identity)
                    subtitle.transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { if edit == nil { later.beginEdit(item.id) } }
            if edit == nil {
                HStack(spacing: 5) { controls }.frame(height: 17).transition(.opacity)
            } else {
                LaterClearButton(fontSize: size, name: "the changes") {
                    later.cancelEdit()
                    onEditEnd()
                }
                .help("Drop the changes (Escape)")
                .transition(.opacity)
            }
        }
        .opacity(finished ? 0.45 : 1)
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .foregroundStyle(active && !item.rang ? hover.foreground : appearance.foreground)
        .background {
            if item.rang {
                shape.fill(colors.waiting.opacity(active ? 0.15 : 0.11))
            } else {
                shape.fill(hover.background).opacity(active ? 1 : 0)
            }
        }
        .overlay {
            if item.rang || isSelected { shape.pixelBorder(item.rang ? colors.waiting.opacity(0.28) : appearance.accent.opacity(0.38)) }
        }
        .clipShape(shape)
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.12), value: hovered)
        // One that repeats stays in the list for its next time.
        .onChange(of: item.due) { finished = false }
    }

    private var doneButton: some View {
        Button(action: finish) {
            ZStack {
                if item.kind == .timer, !item.rang {
                    // What's due keeps the color to itself.
                    let color = later.items.contains(where: \.rang) || item.pausedAt != nil ? appearance.foreground.opacity(0.6) : appearance.accent
                    LaterCountdown(item: item) { LaterRing(value: item.remaining(at: $0), size: size + 0.5, color: color) }
                } else {
                    Image(systemName: item.rang ? "bell.circle.fill" : "circle")
                        .font(.system(size: size + 1.5))
                        .foregroundStyle(item.rang ? colors.waiting : appearance.foreground.opacity(item.due == nil ? 0.36 : 0.52))
                }
            }
            .opacity(onCircle || finished ? 0 : 1)
            .overlay {
                Image(systemName: finished ? "checkmark.circle.fill" : "checkmark.circle")
                    .font(.system(size: size + 1.5))
                    .foregroundStyle(finished ? appearance.accent : appearance.foreground)
                    .opacity(onCircle || finished ? 1 : 0)
                    .scaleEffect(finished && !reduceMotion ? 1.12 : 1)
            }
            .frame(width: 17, height: 17)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle(depth: 0.12))
        .onHover { onCircle = $0 }
        .animation(.easeOut(duration: 0.1), value: onCircle)
        .help("Done")
        .accessibilityLabel("Done with \(item.title)")
    }

    /// The row is ticked off where it is before it leaves.
    private func finish() {
        guard !finished else { return }
        Haptic.detent()
        withAnimation(.snappy(duration: 0.24)) { finished = true } completion: { later.done(item.id) }
    }

    /// Its project and the first of its words, unless its title already says them.
    @ViewBuilder
    private var subtitle: some View {
        let project = item.project == item.title ? nil : item.project
        if project != nil || !words.isEmpty {
            HStack(spacing: 6) {
                if let project {
                    LaterProjectButton(project: project, later: later, fontSize: size - 2.5, appearance: appearance) { later.file(item.id, under: $0) }.fixedSize()
                }
                Text(words).font(appearance.font(size: size - 1)).opacity(0.56).lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private var controls: some View {
        let now = fixedDate ?? .now
        if item.rang {
            let snooze = LaterTime.left(Double(later.configuration.snooze) * 60)
            action("+\(snooze)") { later.snooze(item.id) }
                .accessibilityLabel("Remind me about \(item.title) in \(snooze)")
            action("Done", color: colors.waiting, perform: finish)
                .accessibilityLabel("Done with \(item.title)")
        } else if item.kind == .timer {
            button(item.pausedAt == nil ? "pause.fill" : "play.fill", item.pausedAt == nil ? "Pause" : "Resume", shows: hovered || item.pausedAt != nil) {
                later.togglePause(item.id)
            }
            LaterCountdown(item: item) { date in
                time(item.when(at: date)!, now: date, label: LaterTime.left(item.due!.timeIntervalSince(date)))
            }
            .opacity(item.pausedAt == nil ? 1 : 0.6)
        } else if let when = item.when(at: now) {
            time(when, now: now)
        } else {
            button("doc.on.doc", "Copy", shows: hovered) { ClipboardHistory.shared.put(item.text, pasting: false) }
        }
    }

    private func time(_ when: LaterReading.When, now: Date, label: String? = nil) -> some View {
        LaterTimeChip(when: when, repeats: item.repeats, now: now, fontSize: size - 1, appearance: appearance, label: label) {
            later.beginEdit(item.id, isPicking: true)
        } onChange: {
            later.choose(item.id, $0)
        }
    }

    private func button(_ symbol: String, _ name: String, shows: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: size - 1.5)).opacity(0.65).frame(width: 18, height: 17).contentShape(Rectangle()) }
            .buttonStyle(PressButtonStyle(depth: 0.1))
            .opacity(shows ? 1 : 0)
            .help(name)
            .accessibilityLabel("\(name) \(item.title)")
    }

    private func action(_ title: String, color: Color? = nil, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title)
                .font(appearance.font(size: size - 1.5, weight: color == nil ? .medium : .semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(color?.opacity(0.24) ?? appearance.foreground.opacity(0.09), in: Capsule())
                .overlay(Capsule().pixelBorder(color?.opacity(0.48) ?? appearance.foreground.opacity(0.14)))
        }
        .buttonStyle(PressButtonStyle(depth: 0.08))
    }

    // MARK: Open

    private func title(_ edit: LaterStateMachine.Edit) -> some View {
        TextField("Title", text: Binding { edit.title } set: { title in change { $0.title = title } }, axis: .vertical)
            .textFieldStyle(.plain)
            .font(appearance.font(size: size, weight: .semibold))
            .lineLimit(1...4)
            .focused($titleFocused)
            .onAppear { titleFocused = true }
            .onSubmit(keep)
            .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                guard press.modifiers.contains(.option) else { return .ignored }
                let steps = press.key == .upArrow ? 1 : -1
                if let when = LaterTimeStep.pressed(reading(edit, now: .now).when, steps, press.modifiers.contains(.shift) ? .shift : .normal) {
                    choose(when, as: nil)
                }
                return .handled
            }
    }

    @ViewBuilder
    private func open(_ edit: LaterStateMachine.Edit) -> some View {
        let now = fixedDate ?? .now, reading = reading(edit, now: now)
        VStack(alignment: .leading, spacing: 9) {
            if !words.isEmpty {
                Text(item.text).font(appearance.font(size: size - 1)).opacity(0.7).lineLimit(12).textSelection(.enabled)
            }
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    LaterWhenChips(reading: reading, now: now, fontSize: size - 1.5, appearance: appearance) { kind in
                        if kind == edit.kind {
                            change { $0.isPicking.toggle() }
                        } else {
                            choose(kind.firstWhen(timer: later.configuration.timer, now: now), as: kind, picking: true)
                        }
                    } choose: {
                        choose($0, as: $1)
                    }
                    LaterProjectButton(project: edit.project, later: later, fontSize: size - 1.5, appearance: appearance, clears: true) { project in
                        change { $0.project = project }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: keep) {
                    Text("Keep").fontWeight(.semibold).fixedSize().padding(.horizontal, 10).padding(.vertical, 3.5)
                        .background(appearance.accent.opacity(0.28), in: Capsule())
                }
                .buttonStyle(PressButtonStyle(depth: 0.08))
                .layoutPriority(2)
            }
            .font(appearance.font(size: size - 1.5))
            if edit.isPicking, reading.when != nil {
                LaterTimePicker(reading, hours: later.configuration.hours, now: now, appearance: appearance) {
                    choose($0, as: edit.kind)
                } repeat: {
                    set(reading.repeating($0, now: now))
                }
                .id(edit.kind)
                .transition(.opacity)
            }
        }
    }

    private func choose(_ when: LaterReading.When?, as kind: LaterReading.Kind?, picking: Bool? = nil) {
        set(reading(edit!, now: .now).due(when, as: kind), picking: picking)
    }

    /// What `edit` makes of the item.
    private func reading(_ edit: LaterStateMachine.Edit, now: Date) -> LaterReading {
        LaterReading(kind: edit.kind, title: edit.title, when: edit.when ?? item.scheduled(at: now), repeats: edit.repeats, project: edit.project)
    }

    private func set(_ reading: LaterReading, picking: Bool? = nil) {
        change {
            $0.when = .some(reading.when)
            $0.kind = reading.kind
            $0.repeats = reading.repeats
            $0.isPicking = reading.when != nil && (picking ?? $0.isPicking)
        }
    }

    private func change(_ change: (inout LaterStateMachine.Edit) -> Void) {
        var edit = edit!
        change(&edit)
        later.change(edit)
    }

    private func keep() {
        later.commitEdit()
        onEditEnd()
    }

    /// The person's own words, or, when an idea's title already gives them, what follows it.
    private var words: String {
        guard item.kind == .idea || item.text.count > item.title.count * 2 + 20 else { return "" }
        let rest = item.text.range(of: item.title, options: .caseInsensitive).map { item.text[$0.upperBound...] } ?? item.text[...]
        return rest.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
