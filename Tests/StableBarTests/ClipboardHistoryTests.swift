import Foundation
@testable import StableBar
import Testing

private typealias History = ClipboardHistoryStateMachine

private func watching(_ configuration: ClipboardHistoryConfiguration = ClipboardHistoryConfiguration(enabled: true)) -> History {
    var history = History()
    _ = history.handle(.configure(configuration))
    return history
}

/// Copies `text` as `copy` describes, and returns what the history did.
@discardableResult
private func copy(_ text: String?, _ copy: History.Copy = .init(app: "com.apple.Safari", appName: "Safari"), into history: inout History,
                  at date: Date = Date(timeIntervalSince1970: 1000)) -> [History.Effect] {
    let effects = history.handle(.changed(copy))
    guard effects == [.read] else { return effects }
    return history.handle(.read(text, at: date))
}

@Test func theClipboardHistoryWatchesOnlyWhileItsOn() {
    var history = History()
    #expect(history.handle(.configure(ClipboardHistoryConfiguration())).isEmpty)
    #expect(history.handle(.changed(.init())).isEmpty)
    #expect(history.handle(.configure(ClipboardHistoryConfiguration(enabled: true))) == [.watch(true)])
    #expect(history.mode == .watching)
    copy("hello", into: &history)
    #expect(history.entries.map(\.text) == ["hello"])
    #expect(history.handle(.configure(ClipboardHistoryConfiguration())) == [.watch(false)])
    #expect(history.mode == .off && history.entries.isEmpty)
}

@Test func theClipboardHistoryKeepsTheNewestCopyFirstOnce() {
    var history = watching()
    copy("one", into: &history)
    copy("two", .init(app: "com.microsoft.VSCode", appName: "Code"), into: &history)
    copy("one", into: &history, at: Date(timeIntervalSince1970: 2000))
    #expect(history.entries.map(\.text) == ["one", "two"])
    #expect(history.entries[0].appName == "Safari" && history.entries[1].app == "com.microsoft.VSCode")
    #expect(history.entries[0].date == Date(timeIntervalSince1970: 2000))
    // Blank text, no text and text too long to keep aren't kept.
    copy("  \n", into: &history)
    copy(nil, into: &history)
    copy(String(repeating: "a", count: History.longest + 1), into: &history)
    #expect(history.entries.count == 2)
    // A read with no copy waiting keeps nothing.
    #expect(history.handle(.read("stray", at: .now)).isEmpty && history.entries.count == 2)
}

@Test func theClipboardHistoryLeavesOutSecrets() {
    var history = watching(ClipboardHistoryConfiguration(enabled: true).ignoring(["com.tinyspeck.slackmacgap"]))
    // Marked as secret by the app that copied it.
    #expect(copy("hunter2", .init(types: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"]), into: &history).isEmpty)
    #expect(copy("123456", .init(types: ["public.utf8-plain-text", "org.nspasteboard.TransientType"]), into: &history).isEmpty)
    // Copied from a password manager, or an app the person ignores.
    #expect(copy("hunter2", .init(app: "com.1password.1password"), into: &history).isEmpty)
    #expect(copy("hunter2", .init(app: "com.apple.Passwords"), into: &history).isEmpty)
    #expect(copy("dm", .init(app: "com.tinyspeck.slackmacgap"), into: &history).isEmpty)
    // Copied while a password field has the keyboard.
    #expect(copy("hunter2", .init(app: "com.apple.Safari", secureInput: true), into: &history).isEmpty)
    // Text that only looks like a key is kept.
    copy("ghp_abcdefghijklmnopqrstuvwxyz0123456789", into: &history)
    #expect(history.entries.map(\.text) == ["ghp_abcdefghijklmnopqrstuvwxyz0123456789"])
}

@Test func theClipboardHistoryWaitsWhileMacOSAsksBeforeEachRead() {
    var history = watching()
    // macOS asks before each read: nothing is read, and the person is told once.
    #expect(history.handle(.changed(.init(access: .asks))) == [.askForAccess])
    #expect(history.mode == .needsAccess)
    #expect(history.handle(.changed(.init(access: .asks))).isEmpty)
    #expect(history.handle(.changed(.init(access: .denied))).isEmpty)
    // Once StableBar may paste from other apps, it reads again.
    copy("back", into: &history)
    #expect(history.mode == .watching && history.entries.map(\.text) == ["back"])
}

@Test func choosingACopyPastesItAndMovesItToTheTop() {
    var history = watching()
    copy("one", into: &history)
    copy("two", into: &history)
    let one = history.entries[1].id
    #expect(history.handle(.choose(one, at: Date(timeIntervalSince1970: 3000))) == [.paste("one")])
    #expect(history.entries.map(\.text) == ["one", "two"] && history.entries[0].id == one)
    #expect(history.handle(.choose(999, at: .now)).isEmpty)
}

@Test func theClipboardHistoryForgetsOldCopiesAndKeepsItsLimit() {
    var configuration = ClipboardHistoryConfiguration(enabled: true)
    configuration.limit = 5
    configuration.hours = 2
    var history = watching(configuration)
    let start = Date(timeIntervalSince1970: 0)
    for index in 0..<7 { copy("copy \(index)", into: &history, at: start.addingTimeInterval(Double(index) * 3600)) }
    #expect(history.entries.map(\.text) == ["copy 6", "copy 5", "copy 4", "copy 3", "copy 2"])
    _ = history.handle(.expire(start.addingTimeInterval(6 * 3600 + 60)))
    #expect(history.entries.map(\.text) == ["copy 6", "copy 5"])
    _ = history.handle(.clear)
    #expect(history.entries.isEmpty && history.mode == .watching)
}

@Test func aClipboardPreviewIsOneShortLine() {
    #expect(ClipboardPreview.title("  let a = 1\n\n\tlet b = 2  ") == "let a = 1 let b = 2")
    #expect(ClipboardPreview.title(String(repeating: "word ", count: 100), length: 12) == "word word w…")
}

// MARK: The palette's clipboard scope

@Test func thePaletteOpensOnTheClipboardAndSwitchesBack() {
    var palette = CommandPaletteStateMachine()
    #expect(palette.handle(.toggle(.clipboard)) == [.show, .loadCommands])
    #expect(palette.scope == .clipboard)
    // The palette's own shortcut switches to everything without closing.
    #expect(palette.handle(.toggle(.everything)) == [.loadCommands])
    #expect(palette.scope == .everything && palette.isLoading)
    #expect(palette.handle(.open(.everything)).isEmpty)
    #expect(palette.handle(.open(.clipboard)) == [.loadCommands])
    #expect(palette.handle(.toggle(.clipboard)) == [.hide])
    #expect(palette.mode == .closed)
}

@Test func theClipboardScopeFindsEveryWordAndKeepsTheNewestFirst() {
    var palette = CommandPaletteStateMachine()
    _ = palette.handle(.open(.clipboard))
    let copies = [
        PaletteCommand(id: "clipboard:3", title: "Café au lait", kind: .clipboard),
        PaletteCommand(id: "clipboard:2", title: "git push origin main", kind: .clipboard, keywords: ["git push origin main\n--force"]),
        PaletteCommand(id: "clipboard:1", title: "Main street 4", kind: .clipboard),
    ]
    _ = palette.handle(.commandsLoaded(copies, finished: true))
    #expect(palette.results.map(\.command.id) == ["clipboard:3", "clipboard:2", "clipboard:1"])
    _ = palette.handle(.queryChanged("MAIN"))
    #expect(palette.results.map(\.command.id) == ["clipboard:2", "clipboard:1"])
    _ = palette.handle(.queryChanged("force push"))
    #expect(palette.results.map(\.command.id) == ["clipboard:2"])
    #expect(palette.results[0].titleMatches == Array(4..<8))
    _ = palette.handle(.queryChanged("cafe"))
    #expect(palette.results.map(\.command.id) == ["clipboard:3"] && palette.results[0].titleMatches == [0, 1, 2, 3])
    // Pasting a copy isn't remembered among the commands run lately.
    #expect(palette.handle(.submit) == [.hide])
    _ = palette.handle(.hidden)
    #expect(palette.handle(.launchDelayEnded) == [.run(copies[0])])
    #expect(palette.recents.isEmpty)
}

@Test func thePaletteDecodesItsClipboardHistory() throws {
    let configuration = try JSONDecoder().decode(Configuration.self, from: Data(#"""
    {"commandPalette":{"clipboard":{"enabled":true,"hotkey":"cmd+shift+v","doublePress":"right opt","limit":100,"hours":8,
     "ignoreApps":["com.tinyspeck.slackmacgap"]}},"widgets":[]}
    """#.utf8))
    let clipboard = configuration.commandPalette.clipboard
    #expect(clipboard.enabled && clipboard.hotkey?.display == "⇧⌘V" && clipboard.doublePress == DoublePressKey(.option, side: .right))
    #expect(clipboard.limit == 100 && clipboard.hours == 8 && clipboard.ignoreApps == ["com.tinyspeck.slackmacgap"])
    let defaults = try JSONDecoder().decode(Configuration.self, from: Data(#"{"widgets":[]}"#.utf8))
    #expect(!defaults.commandPalette.clipboard.enabled && defaults.commandPalette.clipboard.limit == 50)
    for document in [#"{"commandPalette":{"clipboard":{"limit":1}}}"#, #"{"commandPalette":{"clipboard":{"hours":0}}}"#,
                     #"{"commandPalette":{"clipboard":{"hotkey":"v"}}}"#, #"{"commandPalette":{"clipboard":{"images":true}}}"#] {
        #expect(throws: (any Error).self, "\(document)") { try JSONDecoder().decode(Configuration.self, from: Data(document.utf8)) }
    }
}

private extension ClipboardHistoryConfiguration {
    func ignoring(_ apps: [String]) -> Self {
        var configuration = self
        configuration.ignoreApps = apps
        return configuration
    }
}
