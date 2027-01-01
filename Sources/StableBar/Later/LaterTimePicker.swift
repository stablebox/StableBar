import AppKit
import SwiftUI

/// Sets a time without typing one: a timer's length, or a reminder's day and time.
struct LaterTimePicker: View {
    let kind: LaterReading.Kind
    let when: LaterReading.When
    let repeats: LaterRepeat?
    let hours: LaterHours
    let now: Date
    let appearance: WidgetAppearance
    let choose: (LaterReading.When) -> Void
    let `repeat`: (LaterRepeat?) -> Void
    /// The seven days shown, counted from the first ones.
    @State private var week: Int

    /// Where a timer's ruler stops: each minute of the first hour, then further apart, up to a day.
    private static let durations: [TimeInterval] = Array(stride(from: 60, through: 3600, by: 60)) + Array(stride(from: 3900, through: 14400, by: 300))
        + Array(stride(from: 16200, through: 86400, by: 1800))

    /// For what `reading` says, which is a timer or a reminder.
    init(_ reading: LaterReading, hours: LaterHours, now: Date, appearance: WidgetAppearance, choose: @escaping (LaterReading.When) -> Void,
         repeat: @escaping (LaterRepeat?) -> Void) {
        kind = reading.kind
        when = reading.when!
        repeats = reading.repeats
        self.hours = hours
        self.now = now
        self.appearance = appearance
        self.choose = choose
        self.repeat = `repeat`
        let days = Calendar.autoupdatingCurrent.dateComponents([.day], from: Self.firstDay(now: now), to: when.date(from: now)).day!
        _week = State(initialValue: max(days, 0) / 7)
    }

    var body: some View {
        VStack(spacing: 9) {
            if kind == .timer { timer } else { reminder }
            HStack(spacing: 4) {
                ForEach(kind == .timer ? Self.timerRepeats : Self.reminderRepeats, id: \.name) { name, repeats in
                    // A timer starts over for as long as it runs.
                    LaterChoice(isChosen: kind == .timer ? (repeats == nil) == (self.repeats == nil) : repeats == self.repeats, appearance: appearance) {
                        self.repeat(kind == .timer && repeats != nil ? LaterRepeat(every: Int(when.date(from: now).timeIntervalSince(now)), unit: .second) : repeats)
                    } label: {
                        Text(name)
                    }
                }
            }
        }
        .padding(.top, 2)
    }

    private static let timerRepeats: [(name: String, repeats: LaterRepeat?)] = [("Once", nil), ("Starts over when done", LaterRepeat(unit: .second))]
    private static let reminderRepeats: [(name: String, repeats: LaterRepeat?)] = [
        ("Once", nil), ("Daily", LaterRepeat(unit: .day)), ("Mon–Fri", .onWeekdays), ("Weekly", LaterRepeat(unit: .week)), ("Monthly", LaterRepeat(unit: .month))
    ]

    // MARK: Timer

    @ViewBuilder
    private var timer: some View {
        let seconds = when.date(from: now).timeIntervalSince(now)
        HStack(spacing: 4) {
            ForEach([5, 10, 15, 25, 45, 60, 120], id: \.self) { minutes in
                let duration = TimeInterval(minutes * 60)
                LaterChoice(isChosen: duration == seconds, appearance: appearance) { choose(.after(duration)) } label: {
                    Text(LaterTime.left(duration)).monospacedDigit()
                }
            }
        }
        LaterRuler(ticks: Self.durations.count, position: Self.durations.firstIndex { $0 >= seconds } ?? Self.durations.count - 1, appearance: appearance) { tick in
            let duration = Self.durations[tick]
            let step: TimeInterval = duration <= 3600 ? 300 : duration <= 14400 ? 1800 : 7200
            return duration.truncatingRemainder(dividingBy: step) == 0 ? duration < 3600 ? "\(Int(duration / 60))" : LaterTime.left(duration) : nil
        } onMove: {
            choose(.after(Self.durations[$0]))
        }
        .accessibilityLabel("Timer length")
        .accessibilityValue(LaterTime.left(seconds))
    }

    // MARK: Reminder

    private static let calendar = Calendar.autoupdatingCurrent
    private var date: Date { when.date(from: now) }

    /// The first quarter hour of today still to come; 96 once there's none.
    private static func firstQuarter(now: Date) -> Int { quarter(of: now) + 1 }
    private static func quarter(of date: Date) -> Int { calendar.component(.hour, from: date) * 4 + calendar.component(.minute, from: date) / 15 }
    /// Today, or tomorrow in the last minutes of the day.
    private static func firstDay(now: Date) -> Date {
        calendar.date(byAdding: .day, value: firstQuarter(now: now) > 95 ? 1 : 0, to: calendar.startOfDay(for: now))!
    }

    @ViewBuilder
    private var reminder: some View {
        let today = Self.calendar.startOfDay(for: now), first = Self.firstDay(now: now), quarter = Self.quarter(of: date)
        // What's overdue moves to the first day that's left.
        let lowest = max(date, first) < Self.calendar.date(byAdding: .day, value: 1, to: today)! ? Self.firstQuarter(now: now) : 0
        HStack(spacing: 2) {
            page("chevron.left", "Earlier days", by: -1).disabled(week == 0)
            ForEach(0..<7) { index in
                let day = Self.calendar.date(byAdding: .day, value: week * 7 + index, to: first)!
                LaterChoice(isChosen: Self.calendar.isDate(day, inSameDayAs: date), appearance: appearance) { choose(day, quarter: quarter) } label: {
                    VStack(spacing: 1) {
                        Text(day == today ? "Today" : LaterTime.weekday(day)).font(appearance.font(size: appearance.fontSize - 4)).opacity(0.7)
                        Text("\(Self.calendar.component(.day, from: day))").monospacedDigit()
                    }
                }
                .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
            }
            page("chevron.right", "Later days", by: 1)
        }
        HStack(spacing: 4) {
            ForEach([(hours.morning, "sunrise"), (12 * 60, "sun.max"), (hours.afternoon, "sun.haze"), (hours.evening, "moon")], id: \.1) { minutes, symbol in
                LaterChoice(isChosen: Self.calendar.component(.minute, from: date) % 15 == 0 && quarter == minutes / 15, appearance: appearance) {
                    choose(date, quarter: minutes / 15)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: symbol).opacity(0.6)
                        Text(LaterTime.time(minutes: minutes)).monospacedDigit()
                    }
                }
                .disabled(minutes / 15 < lowest)
                .opacity(minutes / 15 < lowest ? 0.35 : 1)
            }
        }
        LaterRuler(ticks: 96, lowest: lowest, position: quarter, appearance: appearance) { tick in
            tick % 4 == 0 ? LaterTime.hour(Self.calendar.date(bySettingHour: tick / 4, minute: 0, second: 0, of: now)!) : nil
        } onMove: {
            choose(date, quarter: $0)
        }
        .accessibilityLabel("Time of day")
        .accessibilityValue(LaterTime.time(date))
    }

    private func page(_ symbol: String, _ name: String, by step: Int) -> some View {
        Button { week += step } label: {
            Image(systemName: symbol).font(.system(size: appearance.fontSize - 4, weight: .semibold)).opacity(0.55).frame(width: 14, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle(depth: 0.1))
        .help(name)
        .accessibilityLabel(name)
    }

    private func choose(_ day: Date, quarter: Int) { choose(.at(Self.time(quarter, on: day, now: .now))) }

    /// The quarter hour on `day`, or the next one still to come.
    static func time(_ quarter: Int, on day: Date, now: Date) -> Date {
        let day = max(day, firstDay(now: now)), quarter = calendar.isDate(day, inSameDayAs: now) ? max(quarter, firstQuarter(now: now)) : quarter
        return calendar.date(bySettingHour: quarter / 4, minute: quarter % 4 * 15, second: 0, of: day)!
    }
}

/// One of the picker's choices.
private struct LaterChoice<Label: View>: View {
    let isChosen: Bool
    let appearance: WidgetAppearance
    let choose: () -> Void
    @ViewBuilder let label: Label
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Button {
            Haptic.detent()
            choose()
        } label: {
            label
                .font(appearance.font(size: appearance.fontSize - 2, weight: isChosen ? .semibold : .medium))
                .lineLimit(1)
                .opacity(isChosen || hovered ? 1 : 0.72)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .background(isChosen ? appearance.accent.opacity(0.26) : appearance.foreground.opacity(hovered ? 0.12 : 0.06), in: shape)
                .contentShape(shape)
        }
        .buttonStyle(PressButtonStyle(depth: 0.06))
        .onHover { hovered = $0 }
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// A scale that slides under a fixed mark as it's dragged or scrolled, and comes to rest on a tick.
private struct LaterRuler: View {
    let ticks: Int
    var lowest = 0
    let position: Int
    let appearance: WidgetAppearance
    /// What a tick says below it; the others are short.
    let label: (Int) -> String?
    let onMove: (Int) -> Void
    /// The tick under the mark, with where it is between two.
    @State private var offset: Spring
    /// Where the scale was when the pointer took hold of it.
    @State private var grabbed: Double?
    @State private var atEnd = false
    @State private var hovered = false
    @State private var width = 0.0

    private static let spacing = 9.0

    init(ticks: Int, lowest: Int = 0, position: Int, appearance: WidgetAppearance, label: @escaping (Int) -> String?, onMove: @escaping (Int) -> Void) {
        self.ticks = ticks
        self.lowest = lowest
        self.position = position
        self.appearance = appearance
        self.label = label
        self.onMove = onMove
        _offset = State(initialValue: Spring(Double(position), role: .follow, epsilon: 0.01))
    }

    var body: some View {
        Canvas { context, size in
            let middle = size.width / 2, reach = Int(middle / Self.spacing) + 4, center = Int(offset.value.rounded())
            for tick in max(center - reach, 0)..<min(max(center + reach, 1), ticks) {
                let x = middle + (Double(tick) - offset.value) * Self.spacing, text = label(tick)
                let strength = max(1 - abs(x - middle) / middle, 0) * (tick < lowest ? 0.3 : 1)
                context.fill(Path(roundedRect: CGRect(x: x - 0.5, y: 3, width: 1, height: text == nil ? 6 : 11), cornerRadius: 0.5),
                             with: .color(appearance.foreground.opacity((text == nil ? 0.4 : 0.75) * strength)))
                if let text {
                    context.draw(Text(text).font(appearance.font(size: appearance.fontSize - 4)).monospacedDigit()
                        .foregroundStyle(appearance.foreground.opacity(0.75 * strength)), at: CGPoint(x: x, y: 24))
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 32)
        .overlay(alignment: .top) { Capsule().fill(appearance.accent).frame(width: 2.5, height: 17) }
        .contentShape(Rectangle())
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
        .onHover { hovered = $0 }
        .modifier(LaterScroll(isHovered: hovered, onScroll: scroll))
        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
            let start = grabbed ?? offset.value
            grabbed = start
            slide(to: start - value.translation.width / Self.spacing)
        }.onEnded { value in
            let start = grabbed!
            grabbed = nil
            if abs(value.translation.width) < 3 {
                settle(at: start + (value.location.x - width / 2) / Self.spacing)
            } else {
                settle(at: start - value.predictedEndTranslation.width / Self.spacing, velocity: -value.velocity.width / Self.spacing)
            }
        })
        .onChange(of: position) {
            if grabbed == nil, abs(offset.target - Double(position)) > 0.5 { offset.to(Double(position)) }
        }
        .accessibilityElement()
        .accessibilityAdjustableAction { settle(at: Double(position + ($0 == .increment ? 1 : -1))) }
    }

    private func within(_ value: Double) -> Double { min(max(value, Double(lowest)), Double(ticks - 1)) }

    /// Follows the pointer, and resists past either end.
    private func slide(to value: Double) {
        let held = within(value), tick = Int(held.rounded())
        offset.jump(held + rubberBand(value - held, limit: 3))
        // The end is felt once, on reaching it.
        if held != value, !atEnd { Haptic.thunk() }
        atEnd = held != value
        guard tick != position else { return }
        if !atEnd { Haptic.detent() }
        onMove(tick)
    }

    private func settle(at value: Double, velocity: Double? = nil) {
        let tick = within(value).rounded()
        atEnd = false
        offset.to(tick, velocity: velocity)
        if Int(tick) != position { onMove(Int(tick)) }
    }

    private func scroll(_ event: NSEvent) {
        let moved = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) ? event.scrollingDeltaY : -event.scrollingDeltaX
        guard event.hasPreciseScrollingDeltas else { return settle(at: offset.target + (moved > 0 ? 1 : -1)) }
        if event.phase == .ended || event.phase == .cancelled || event.momentumPhase == .ended {
            settle(at: offset.value)
        } else if moved != 0 {
            slide(to: offset.value + moved / Self.spacing)
        }
    }
}

/// Takes scrolling over a view, instead of the popup under it.
struct LaterScroll: ViewModifier {
    let isHovered: Bool
    let onScroll: (NSEvent) -> Void
    @State private var monitor = LaterScrollMonitor()

    func body(content: Content) -> some View {
        // Each event starts from what the one before changed.
        monitor.onScroll = onScroll
        return content
            .onChange(of: isHovered) { isHovered ? monitor.start() : monitor.stop() }
            .onDisappear { monitor.stop() }
    }
}

@MainActor
private final class LaterScrollMonitor {
    var onScroll: ((NSEvent) -> Void)!
    private var token: Any?

    func start() {
        token = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated { self?.onScroll(event) }
            return nil
        }
    }

    func stop() {
        if let token { NSEvent.removeMonitor(token) }
        token = nil
    }
}
