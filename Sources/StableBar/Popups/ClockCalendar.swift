import SwiftUI

struct ClockMonth {
    let calendar: Calendar
    let month: Date
    let days: [Date?]
    /// Each row's week of the year, by the calendar's own rule, or nil for a row without days.
    let weeks: [Int?]
    /// The row holding the week of the `date` the month was made for, when the month shows it.
    let currentWeekRow: Int?

    init(date: Date, offset: Int, timeZone: TimeZone) {
        self.init(date: date, offset: offset, calendar: .autoupdatingCurrent, timeZone: timeZone)
    }

    init(date: Date, offset: Int, calendar: Calendar, timeZone: TimeZone) {
        var calendar = calendar
        calendar.timeZone = timeZone
        self.calendar = calendar
        let month = calendar.date(byAdding: .month, value: offset, to: calendar.dateInterval(of: .month, for: date)!.start)!
        self.month = month
        let leading = (calendar.component(.weekday, from: month) - calendar.firstWeekday + 7) % 7
        let count = calendar.range(of: .day, in: .month, for: month)!.count
        let days = (0..<42).map { index in
            (leading..<(leading + count)).contains(index) ? calendar.date(byAdding: .day, value: index - leading, to: month) : nil
        }
        self.days = days
        // Rows start on the calendar's first weekday, so each row is one week and any of its days names it.
        let rows = (0..<6).map { row in days[(row * 7)..<(row * 7 + 7)].compactMap(\.self) }
        weeks = rows.map { $0.first.map { calendar.component(.weekOfYear, from: $0) } }
        currentWeekRow = rows.firstIndex { $0.contains { calendar.isDate($0, equalTo: date, toGranularity: .weekOfYear) } }
    }
}

struct ClockCalendar: View {
    let timeZone: String?
    var weekNumbers = false
    let appearance: WidgetAppearance
    let openNotifications: () -> Void
    let openCalendar: () -> Void
    @State private var offset = 0
    @State private var swipeDirection = 0
    @State private var monthStepper = SteppedScrollMachine(configuration: .init(axis: .horizontal, stepDistance: 44,
                                                                                ignoreMomentum: true,
                                                                                allowDiscreteVerticalFallback: false))
    @State private var pinchAccumulator = 0.0
    @State private var pinchTriggered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.fixedDate) private var fixedDate
    @Environment(\.trackpadSettings) private var trackpadSettings

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = fixedDate ?? context.date
            let zone = timeZone.flatMap(TimeZone.init(identifier:)) ?? .autoupdatingCurrent
            let month = ClockMonth(date: now, offset: offset, timeZone: zone)
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(formatted(now, in: zone, pattern: nil))
                        .font(.system(size: 34, weight: .medium, design: .rounded)).monospacedDigit()
                    Text(formatted(now, in: zone, pattern: "EEEE, d MMMM yyyy")
                         + (weekNumbers ? "  ·  Week \(month.calendar.component(.weekOfYear, from: now))" : ""))
                        .font(.system(size: 12)).opacity(0.6)
                    if timeZone != nil {
                        Text(zone.identifier.replacingOccurrences(of: "_", with: " "))
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(appearance.accent)
                    }
                }
                Divider().overlay(appearance.foreground.opacity(0.12))
                HStack {
                    Text(formatted(month.month, in: zone, pattern: "MMMM yyyy")).font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Button { swipeDirection = -1; offset -= 1 } label: { Image(systemName: "chevron.left").frame(width: 24, height: 24).contentShape(Rectangle()) }
                        .buttonStyle(PressButtonStyle(depth: 0.08))
                        .help("Previous month").accessibilityLabel("Previous month")
                        .modifier(FocusRing(cornerRadius: appearance.cornerRadius))
                    Button { swipeDirection = 1; offset += 1 } label: { Image(systemName: "chevron.right").frame(width: 24, height: 24).contentShape(Rectangle()) }
                        .buttonStyle(PressButtonStyle(depth: 0.08))
                        .help("Next month").accessibilityLabel("Next month")
                        .modifier(FocusRing(cornerRadius: appearance.cornerRadius))
                }
                VStack(spacing: 5) {
                    HStack(spacing: 0) {
                        if weekNumbers { Color.clear.frame(width: Self.weekColumnWidth, height: 1) }
                        ForEach(0..<7) { index in
                            Text(month.calendar.veryShortStandaloneWeekdaySymbols[(month.calendar.firstWeekday - 1 + index) % 7])
                                .font(.system(size: 10, weight: .medium)).opacity(0.45).frame(maxWidth: .infinity)
                        }
                    }
                    VStack(spacing: 3) {
                        ForEach(0..<6) { row in
                            let current = weekNumbers && month.currentWeekRow == row
                            HStack(spacing: 0) {
                                if weekNumbers { weekNumber(month.weeks[row], current: current) }
                                ForEach(0..<7) { column in
                                    day(month.days[row * 7 + column], in: month, now: now)
                                }
                            }
                            .background {
                                if current { Capsule().fill(appearance.foreground.opacity(0.07)) }
                            }
                        }
                    }
                    .id(offset)
                    .transition(reduceMotion || swipeDirection == 0
                                ? .opacity
                                : .asymmetric(insertion: .move(edge: swipeDirection > 0 ? .trailing : .leading).combined(with: .opacity),
                                              removal: .move(edge: swipeDirection > 0 ? .leading : .trailing).combined(with: .opacity)))
                }
                .clipped()
                .background {
                    if trackpadSettings.enabled {
                        TrackpadScrollCapture(
                            accepts: { event in
                                if !event.hasPreciseScrollingDeltas { return event.scrollingDeltaX != 0 }
                                if monthStepper.mode != .idle { return true }
                                return abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) * 1.2
                            },
                            onScroll: { handleMonthScroll($0) }
                        )
                        TrackpadMagnifyCapture(enabled: offset != 0) { magnification, _, _, phase in
                            handleCalendarPinch(magnification, phase: phase)
                        }
                    }
                }
                .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: offset)
                Divider().overlay(appearance.foreground.opacity(0.12))
                HStack(spacing: 12) {
                    Button("Today") { swipeDirection = 0; offset = 0 }.disabled(offset == 0)
                        .modifier(FocusRing(cornerRadius: appearance.cornerRadius))
                    Spacer()
                    Button(action: openNotifications) { Label("Notifications", systemImage: "bell") }.help("Open Notification Center")
                        .modifier(FocusRing(cornerRadius: appearance.cornerRadius))
                    Button(action: openCalendar) { Label("Open Calendar", systemImage: "arrow.up.right") }
                        .modifier(FocusRing(cornerRadius: appearance.cornerRadius))
                }
                .buttonStyle(.borderless).font(.system(size: 12, weight: .medium)).imageScale(.small)
            }
        }
    }

    private static let weekColumnWidth: CGFloat = 26

    private func weekNumber(_ week: Int?, current: Bool) -> some View {
        Text(week.map(String.init) ?? "")
            .font(.system(size: 10, weight: current ? .semibold : .medium)).monospacedDigit()
            .foregroundStyle(current ? appearance.accent : appearance.foreground)
            .opacity(current ? 1 : 0.4)
            .frame(width: Self.weekColumnWidth, height: 28)
            .accessibilityLabel(week.map { "Week \($0)" } ?? "")
            .accessibilityHidden(week == nil)
    }

    @ViewBuilder private func day(_ date: Date?, in month: ClockMonth, now: Date) -> some View {
        if let date {
            let today = month.calendar.isDate(date, inSameDayAs: now)
            Text(String(month.calendar.component(.day, from: date)))
                .font(.system(size: 12, weight: today ? .semibold : .regular)).monospacedDigit()
                .foregroundStyle(today ? appearance.accentText : appearance.foreground)
                .frame(width: 28, height: 28)
                .background(today ? appearance.accent : .clear, in: Circle())
                .frame(maxWidth: .infinity)
        } else {
            Color.clear.frame(height: 28).frame(maxWidth: .infinity)
        }
    }

    private func formatted(_ date: Date, in zone: TimeZone, pattern: String?) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = zone
        if let pattern { formatter.dateFormat = pattern } else { formatter.timeStyle = .short }
        return formatter.string(from: date)
    }

    private func handleMonthScroll(_ event: NSEvent) {
        let sensitivity = min(max(trackpadSettings.sensitivity, TrackpadConfiguration.sensitivityRange.lowerBound),
                              TrackpadConfiguration.sensitivityRange.upperBound)
        monthStepper.configuration.stepDistance = 44 / sensitivity
        let effects = monthStepper.handle(.scroll(
            deltaX: event.trackpadWorkspaceHorizontalDelta,
            deltaY: event.trackpadPhysicalUpDelta,
            precise: event.hasPreciseScrollingDeltas,
            phase: event.trackpadScrollPhase,
            momentum: event.trackpadMomentumPhase
        ))
        for effect in effects {
            if case let .step(delta) = effect {
                swipeDirection = delta
                offset += delta
                Haptic.detent()
            }
        }
    }

    private func handleCalendarPinch(_ magnification: Double, phase: TrackpadScrollPhase) {
        if phase == .began {
            pinchAccumulator = 0
            pinchTriggered = false
        }
        if phase == .ended || phase == .cancelled {
            pinchAccumulator = 0
            pinchTriggered = false
            return
        }
        guard !pinchTriggered, offset != 0 else { return }
        pinchAccumulator += magnification
        if abs(pinchAccumulator) >= 0.16 {
            pinchTriggered = true
            swipeDirection = 0
            offset = 0
            Haptic.pop()
        }
    }
}
