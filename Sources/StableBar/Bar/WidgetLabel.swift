import AppKit
import os

/// What a widget shows: its text and icon, and the fields its layout blocks read, which add
/// `text` and `icon` to the output's own fields.
struct WidgetLabel: Equatable, Sendable {
    var text: String
    var icon: String?
    var fields: [String: String]
}

extension WidgetConfiguration {
    /// This widget's label: a text widget's text, a clock's time at `date`, with its format's date and time parts
    /// as the `date` and `time` fields, the frontmost app's name (`activeApp`, else Desktop), or its script or
    /// provider output. The bar, the More widgets menu and Diagnostics all read it here. Workspaces and spacers have
    /// no text.
    func label(output: ScriptOutput?, activeApp: String?, date: Date) -> WidgetLabel {
        var icon = self.icon
        var fields = output?.fields ?? [:]
        let text: String
        switch content {
        case let .text(value):
            text = value
        case let .clock(format):
            let formatted = ClockFormatterCache.shared.format(date, format: format, timeZoneID: timeZone)
            text = formatted.text
            fields["date"] = formatted.date
            fields["time"] = formatted.time
        case .activeApp:
            text = activeApp ?? "Desktop"
        case .controlCenter, .menuBarItems:
            text = ""
            icon = icon ?? content.symbol
        case .quickToggles:
            text = output?.text ?? ""
            icon = icon ?? content.symbol
        case .script, .provider:
            text = output?.text ?? "…"
            icon = output?.icon ?? icon
        case .stableBar:
            text = ""
        case .workspaces, .appMenu, .appleMenu, .spacer, .contextualHUD, .dropShelf, .dockedApp, .agents, .later:
            return WidgetLabel(text: "", icon: icon, fields: fields)
        }
        fields["text"] = text
        fields["icon"] = icon ?? ""
        return WidgetLabel(text: text, icon: icon, fields: fields)
    }

    /// `format`'s date and time patterns. The time runs from its first hour, minute, second, day-period or zone letter
    /// to its last, with the literal text that touches its end, such as `分`; the date is the rest, without the spaces between it and the time and the quoted text there that
    /// touches the time or stands apart from the date, such as `'T'` or ` 'at' `. Quoted text that touches the date, such
    /// as `'日'`, is part of it.
    fileprivate static func clockFormatParts(_ format: String) -> (date: String, time: String) {
        var quote: String.Index?
        var quotes: [Range<String.Index>] = []
        var time: Range<String.Index>?
        for index in format.indices {
            if format[index] == "'" {
                if let start = quote {
                    // `''` inside quoted text is an apostrophe, so quotes that touch are one.
                    if let last = quotes.last, last.upperBound == start {
                        quotes[quotes.count - 1] = last.lowerBound..<format.index(after: index)
                    } else {
                        quotes.append(start..<format.index(after: index))
                    }
                }
                quote = quote == nil ? index : nil
            } else if quote == nil, "abBhHkKmsSAzZOvVXx".contains(format[index]) {
                time = (time?.lowerBound ?? index)..<format.index(after: index)
            }
        }
        guard var time else { return (format, "") }
        var suffix = time.upperBound
        while suffix < format.endIndex, !format[suffix].isWhitespace, !(format[suffix].isASCII && format[suffix].isLetter) {
            if let quoted = quotes.first(where: { $0.lowerBound == suffix }) {
                if format[format.index(after: quoted.lowerBound)].isWhitespace { break }
                suffix = quoted.upperBound
            } else {
                suffix = format.index(after: suffix)
            }
        }
        time = time.lowerBound..<suffix
        var end = time.lowerBound
        while end > format.startIndex {
            if format[format.index(before: end)].isWhitespace {
                end = format.index(before: end)
            } else if let quoted = quotes.first(where: { $0.upperBound == end }), end == time.lowerBound
                        || quoted.lowerBound == format.startIndex || format[format.index(before: quoted.lowerBound)].isWhitespace {
                end = quoted.lowerBound
            } else {
                break
            }
        }
        var start = time.upperBound
        while start < format.endIndex {
            if format[start].isWhitespace {
                start = format.index(after: start)
            } else if let quoted = quotes.first(where: { $0.lowerBound == start }), start == time.upperBound
                        || quoted.upperBound == format.endIndex || format[quoted.upperBound].isWhitespace {
                start = quoted.upperBound
            } else {
                break
            }
        }
        let date = [format[..<end], format[start...]].filter { !$0.isEmpty }.joined(separator: " ")
        return (date, String(format[time]))
    }
}

extension BarStore {
    /// `widget`'s label from its current output. Only active-app widgets read the frontmost app, so
    /// switching apps redraws no other widget.
    func label(for widget: WidgetConfiguration, date: Date = .now) -> WidgetLabel {
        let output = if case .quickToggles = widget.content { QuickToggles.shared.keepAwake.barOutput(at: date) }
            else { widgetScripts.scripts[widget.id]?.output }
        return widget.label(output: output, activeApp: widget.content == .activeApp ? appWatcher.activeApp?.localizedName : nil, date: date)
    }
}

extension WidgetConfiguration {
    /// The colors of macOS's own privacy indicators, which the privacy widget lights its icons with.
    private static let microphoneColor = HexColor(light: 0xff9500ff, dark: 0xff9f0aff)
    private static let cameraColor = HexColor(light: 0x34c759ff, dark: 0x30d158ff)

    /// The blocks a widget without `layout` draws, matching the look built-in widgets had before
    /// they were drawn through blocks: its icon and text in a row at least a line of text tall, after
    /// a 40 × 16 graph for output with a `value`, or after the app's icon for the active app.
    /// `providerType` is the type of the widget's provider, else its name is. Battery draws only its
    /// battery, its percentage left to the tooltip, or its icon and text on a Mac without one; sound
    /// (`audio`) draws its icon, with the volume only while a change shows it; privacy its microphone and camera, lit while
    /// in use and dimmed otherwise, or with `hideWhenIdle` only those in use. `appIcon` says whether
    /// the frontmost app has one. Workspaces, spacers and scripts without output have none.
    func defaultLayout(_ label: WidgetLabel, output: ScriptOutput?, appIcon: Bool, providerType: String? = nil) -> PopupBlock? {
        let icon = label.icon.map { _ in PopupBlock(content: .symbol(name: "", source: "icon")) }
        let text = PopupBlock(content: .field("text"), hideWhenEmpty: "text")
        switch content {
        case .quickToggles:
            // While Keep awake is on, a cup and the time it has left.
            return PopupBlock(content: .row([icon,
                                             PopupBlock(content: .symbol(name: QuickTile.keepAwake.symbol, source: nil), hideWhenEmpty: "keepAwake"),
                                             PopupBlock(content: .field("text"), hideWhenEmpty: "text")].compactMap { $0 }),
                              keepsLineHeight: true)
        case .text, .controlCenter, .menuBarItems:
            return PopupBlock(content: .row([icon, text].compactMap { $0 }), keepsLineHeight: true)
        case .clock:
            return PopupBlock(content: .row([icon, PopupBlock(content: .field("text"), hideWhenEmpty: "text")].compactMap { $0 }),
                              keepsLineHeight: true)
        case .activeApp:
            let app = appIcon ? PopupBlock(content: .appIcon) : nil
            return PopupBlock(content: .row([app, PopupBlock(content: .field("text"), monospacedDigits: false)].compactMap { $0 }))
        case .provider where (providerType ?? providerName) == DataSourceType.audio.name:
            guard output != nil else { return nil }
            let field = AudioMonitor.changedVolumeField
            let volume = PopupBlock(content: .field(field), hideWhenEmpty: field, transition: transition == nil ? .numeric : nil)
            let speaker = label.icon.map { _ in PopupBlock(content: .symbol(name: "", source: "icon"), widestSymbol: AudioMonitor.widestIcon) }
            return PopupBlock(content: .row([speaker, volume].compactMap { $0 }), keepsLineHeight: true)
        case .provider where (providerType ?? providerName) == DataSourceType.privacy.name:
            guard let output else { return nil }
            let muted = output.fields?["muted"] == "true"
            let icons = [("microphone", muted ? "mic.slash" : "mic", Self.microphoneColor), ("camera", "video", Self.cameraColor)]
                .compactMap { field, symbol, color -> PopupBlock? in
                    let inUse = output.fields?[field] == "true"
                    guard inUse || !hideWhenIdle else { return nil }
                    return PopupBlock(content: .symbol(name: symbol, source: nil), style: inUse ? WidgetStyle(foreground: color) : WidgetStyle(opacity: 0.5))
                }
            return PopupBlock(content: .row(icons), keepsLineHeight: true)
        case .provider where (providerType ?? providerName) == DataSourceType.battery.name && output?.fields?["present"] != "false":
            guard output != nil else { return nil }
            return PopupBlock(content: .row([PopupBlock(content: .battery(source: "percent"))]), keepsLineHeight: true)
        case .provider where (providerType ?? providerName) == DataSourceType.inputSource.name
            && output?.fields?["label"] == InputSourceLabel.icon.rawValue && output?.fields?["image"]?.isEmpty == false:
            return PopupBlock(content: .row([PopupBlock(content: .inputSourceIcon(source: "image"))]), keepsLineHeight: true)
        case .provider where (providerType ?? providerName) == "calendar" && details:
            let symbol = PopupBlock(content: .symbol(name: "calendar", source: nil))
            guard output?.fields?["phase"] != "none" else { return PopupBlock(content: .row([symbol]), keepsLineHeight: true) }
            return PopupBlock(content: .row([
                symbol,
                PopupBlock(content: .row([
                    // As wide as the title, so the row doesn't split its width evenly and cut the countdown short.
                    PopupBlock(content: .field("text"), style: WidgetStyle(maxWidth: 180), monospacedDigits: false, fitsWidth: true),
                    PopupBlock(content: .text("·"), hideWhenEmpty: "countdown"),
                    PopupBlock(content: .field("countdown"), hideWhenEmpty: "countdown")
                ]), style: WidgetStyle(spacing: 3))
            ]), keepsLineHeight: true)
        case .provider where (providerType ?? providerName) == DataSourceType.network.name:
            guard output != nil else { return nil }
            return PopupBlock(content: .row([PopupBlock(content: .networkRates)]), keepsLineHeight: true)
        case .script, .provider:
            guard let output else { return nil }
            let type = providerType ?? providerName
            let graph = output.value == nil || type == "battery" ? nil
                : PopupBlock(content: .graph(height: 16, source: nil, mirrorSource: nil, lineWidth: 1.2), style: WidgetStyle(width: 40))
            let label = PopupBlock(content: .row([icon, text].compactMap { $0 }), keepsLineHeight: true)
            return PopupBlock(content: .row([graph, label].compactMap { $0 }))
        case .workspaces, .appMenu, .appleMenu, .stableBar, .spacer, .contextualHUD, .dropShelf, .dockedApp, .agents, .later:
            return nil
        }
    }

    /// The default layout for a `.script` or `.provider` widget, observing only the output slices that
    /// choose its structure instead of the whole `ScriptOutput`.
    @MainActor
    func defaultLayout(script: ScriptWidget?, providerType: String? = nil, temporaryFields: [String: String]? = nil) -> PopupBlock? {
        guard let script else { return nil }
        let resolvedIcon: String? = if let temporary = temporaryFields?["icon"] {
            temporary.isEmpty ? nil : temporary
        } else {
            script.icon ?? self.icon
        }
        let icon = resolvedIcon.map { _ in PopupBlock(content: .symbol(name: "", source: "icon")) }
        let text = PopupBlock(content: .field("text"), hideWhenEmpty: "text")
        let type = providerType ?? providerName
        switch content {
        case .provider where type == DataSourceType.audio.name:
            let field = AudioMonitor.changedVolumeField
            let volume = PopupBlock(content: .field(field), hideWhenEmpty: field, transition: transition == nil ? .numeric : nil)
            let speaker = resolvedIcon.map { _ in PopupBlock(content: .symbol(name: "", source: "icon"), widestSymbol: AudioMonitor.widestIcon) }
            return PopupBlock(content: .row([speaker, volume].compactMap { $0 }), keepsLineHeight: true)
        case .provider where type == DataSourceType.privacy.name:
            let muted = script.field("muted") == "true"
            let icons = [("microphone", muted ? "mic.slash" : "mic", Self.microphoneColor), ("camera", "video", Self.cameraColor)]
                .compactMap { field, symbol, color -> PopupBlock? in
                    let inUse = script.field(field) == "true"
                    guard inUse || !hideWhenIdle else { return nil }
                    return PopupBlock(content: .symbol(name: symbol, source: nil), style: inUse ? WidgetStyle(foreground: color) : WidgetStyle(opacity: 0.5))
                }
            return PopupBlock(content: .row(icons), keepsLineHeight: true)
        case .provider where type == DataSourceType.battery.name && script.field("present") != "false":
            return PopupBlock(content: .row([PopupBlock(content: .battery(source: "percent"))]), keepsLineHeight: true)
        case .provider where type == DataSourceType.inputSource.name
            && script.field("label") == InputSourceLabel.icon.rawValue && script.field("image")?.isEmpty == false:
            return PopupBlock(content: .row([PopupBlock(content: .inputSourceIcon(source: "image"))]), keepsLineHeight: true)
        case .provider where type == "calendar" && details:
            let symbol = PopupBlock(content: .symbol(name: "calendar", source: nil))
            guard script.field("phase") != "none" else { return PopupBlock(content: .row([symbol]), keepsLineHeight: true) }
            return PopupBlock(content: .row([
                symbol,
                PopupBlock(content: .row([
                    PopupBlock(content: .field("text"), style: WidgetStyle(maxWidth: 180), monospacedDigits: false, fitsWidth: true),
                    PopupBlock(content: .text("·"), hideWhenEmpty: "countdown"),
                    PopupBlock(content: .field("countdown"), hideWhenEmpty: "countdown")
                ]), style: WidgetStyle(spacing: 3))
            ]), keepsLineHeight: true)
        case .provider where type == DataSourceType.network.name:
            return PopupBlock(content: .row([PopupBlock(content: .networkRates)]), keepsLineHeight: true)
        case .script, .provider:
            let graph = !script.hasValue || type == "battery" ? nil
                : PopupBlock(content: .graph(height: 16, source: nil, mirrorSource: nil, lineWidth: 1.2), style: WidgetStyle(width: 40))
            let label = PopupBlock(content: .row([icon, text].compactMap { $0 }), keepsLineHeight: true)
            return PopupBlock(content: .row([graph, label].compactMap { $0 }))
        default:
            return nil
        }
    }
}

extension WidgetLabel {
    /// This label with `fields` shown over its own. A `text` or `icon` field replaces the text or
    /// icon; an empty `icon` hides it.
    func overlaid(by fields: [String: String]?) -> WidgetLabel {
        guard let fields else { return self }
        var label = self
        label.fields.merge(fields) { $1 }
        if let text = fields["text"] { label.text = text }
        if let icon = fields["icon"] { label.icon = icon.isEmpty ? nil : icon }
        return label
    }
}

private final class ClockFormatterCache: @unchecked Sendable {
    private struct Key: Hashable {
        let format: String
        let timeZoneID: String?
    }

    private struct Entry {
        let full: DateFormatter
        let date: DateFormatter
        let time: DateFormatter
    }

    static let shared = ClockFormatterCache()
    private let cache = OSAllocatedUnfairLock<[Key: Entry]>(uncheckedState: [:])

    private init() {
        for name in [NSLocale.currentLocaleDidChangeNotification, Notification.Name.NSSystemTimeZoneDidChange] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.cache.withLock { $0.removeAll(keepingCapacity: true) }
            }
        }
    }

    func format(_ date: Date, format: String, timeZoneID: String?) -> (text: String, date: String, time: String) {
        let key = Key(format: format, timeZoneID: timeZoneID)
        return cache.withLock { entries in
            let entry: Entry
            if let cached = entries[key] {
                entry = cached
            } else {
                if entries.count >= 64 { entries.removeAll(keepingCapacity: true) }
                let timeZone = timeZoneID.flatMap(TimeZone.init(identifier:)) ?? .autoupdatingCurrent
                let parts = WidgetConfiguration.clockFormatParts(format)
                let make = { (pattern: String) -> DateFormatter in
                    let formatter = DateFormatter()
                    formatter.dateFormat = pattern
                    formatter.timeZone = timeZone
                    return formatter
                }
                entry = Entry(full: make(format), date: make(parts.date), time: make(parts.time))
                entries[key] = entry
            }
            return (entry.full.string(from: date), entry.date.string(from: date), entry.time.string(from: date))
        }
    }
}
