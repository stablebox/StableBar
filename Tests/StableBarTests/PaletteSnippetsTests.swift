import Foundation
@testable import StableBar
import Testing

// MARK: Placeholders

private let afternoon = Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 5, hour: 14, minute: 7))!

private func fill(_ text: String, clipboard: String? = nil, locale: String = "en_US") -> (text: String, cursorFromEnd: Int?) {
    PaletteSnippets.fill(text, date: afternoon, clipboard: clipboard, locale: Locale(identifier: locale))
}

@Test func snippetDatesFollowTheLocale() {
    #expect(fill("{date}").text == "Mar 5, 2026")
    #expect(fill("{date}", locale: "de_DE").text == "5. März 2026")
    #expect(fill("{time}", locale: "de_DE").text == "14:07")
    let time = fill("{time}").text
    #expect(time.hasPrefix("2:07") && time.hasSuffix("PM"))
    let both = fill("{datetime}", locale: "de_DE").text
    #expect(both.contains("5. März 2026") && both.contains("14:07"))
}

@Test func snippetFillsTheClipboardAndLeavesOtherWords() {
    #expect(fill("Hi {clipboard}!", clipboard: "Ada").text == "Hi Ada!")
    #expect(fill("Hi {clipboard}!").text == "Hi !")
    #expect(fill("{name} {uuid} {date").text == "{name} {uuid} {date")
    #expect(fill("{clipboard}", clipboard: "{date}").text == "{date}")
}

@Test func snippetCursorCountsFromTheEnd() {
    #expect(fill("No cursor").cursorFromEnd == nil)
    #expect(fill("Dear {cursor},\nBest") == ("Dear ,\nBest", 6))
    #expect(fill("At the end{cursor}") == ("At the end", 0))
    #expect(fill("{cursor}a{cursor}b") == ("ab", 2))
    #expect(fill("({cursor}) {clipboard}", clipboard: "é👍🏽") == ("() é👍🏽", 4))
    #expect(fill("{clipboard}{cursor}", clipboard: "x{cursor}y").cursorFromEnd == 0)
}

// MARK: Expansion

private func typing(_ keys: [SnippetExpansionStateMachine.Event], keywords: Set<String> = [";addr", "addr", ";sig"])
    -> [SnippetExpansionStateMachine.Effect] {
    var machine = SnippetExpansionStateMachine(keywords: keywords)
    return keys.flatMap { machine.handle($0) }
}

private func typed(_ text: String) -> [SnippetExpansionStateMachine.Event] { text.map { .typed(String($0)) } }

@Test func expansionFiresWhenTypingEndsWithAKeyword() {
    #expect(typing(typed("hello ;sig")) == [.expand(";sig")])
    #expect(typing(typed(";si")).isEmpty)
    #expect(typing(typed(";sig;sig")) == [.expand(";sig"), .expand(";sig")])
    #expect(typing(typed("a long sentence before ;si") + [.typed("g")]) == [.expand(";sig")])
}

@Test func expansionPrefersTheLongestKeyword() {
    #expect(typing(typed(";addr")) == [.expand(";addr")])
    #expect(typing(typed("my addr")) == [.expand("addr")])
}

@Test func expansionFollowsDeleteAndStartsOverOnInterruption() {
    #expect(typing(typed(";sx") + [.deleted] + typed("ig")) == [.expand(";sig")])
    #expect(typing(typed(";s") + [.deleted, .deleted, .deleted] + typed(";sig")) == [.expand(";sig")])
    #expect(typing(typed(";s") + [.interrupted] + typed("ig")).isEmpty)
    #expect(typing(typed(";s") + [.interrupted] + typed(";sig")) == [.expand(";sig")])
    #expect(typing(typed(";sig"), keywords: []).isEmpty)
}

@Test func expansionReadsKeyPresses() {
    let command: UInt = 1 << 20, control: UInt = 1 << 18, option: UInt = 1 << 19, shift: UInt = 1 << 17
    #expect(SnippetExpansionStateMachine.event(keyCode: 0, flags: 0, characters: "a") == .typed("a"))
    #expect(SnippetExpansionStateMachine.event(keyCode: 0, flags: shift, characters: "A") == .typed("A"))
    #expect(SnippetExpansionStateMachine.event(keyCode: 0, flags: option, characters: "å") == .typed("å"))
    #expect(SnippetExpansionStateMachine.event(keyCode: 0, flags: command, characters: "a") == .interrupted)
    #expect(SnippetExpansionStateMachine.event(keyCode: 0, flags: control, characters: "\u{1}") == .interrupted)
    #expect(SnippetExpansionStateMachine.event(keyCode: 51, flags: 0, characters: "\u{7F}") == .deleted)
    #expect(SnippetExpansionStateMachine.event(keyCode: 51, flags: option, characters: "\u{7F}") == .interrupted)
    #expect(SnippetExpansionStateMachine.event(keyCode: 51, flags: command, characters: "\u{7F}") == .interrupted)
    for key in [36, 53, 123, 126, 115, 121] {
        #expect(SnippetExpansionStateMachine.event(keyCode: key, flags: 0, characters: "") == .interrupted)
    }
}

// MARK: The clipboard around a paste

@Test func aPastedSnippetPutsTheClipboardBack() {
    var clipboard = SnippetClipboardStateMachine<String>()
    #expect(clipboard.handle(.pasted(replaced: "mine", before: 1, after: 2)).isEmpty)
    #expect(clipboard.handle(.done(put: 2, now: 2)) == [.putBack("mine")])
    #expect(clipboard.mode == .idle)
    // A copy made while the snippet was pasted stays.
    _ = clipboard.handle(.pasted(replaced: "mine", before: 3, after: 4))
    #expect(clipboard.handle(.done(put: 4, now: 5)).isEmpty && clipboard.mode == .idle)
}

@Test func overlappingSnippetsPutTheClipboardBackOnce() {
    var clipboard = SnippetClipboardStateMachine<String>()
    _ = clipboard.handle(.pasted(replaced: "mine", before: 1, after: 2))
    // The second replaces the first snippet, which isn't what to put back.
    _ = clipboard.handle(.pasted(replaced: "first snippet", before: 2, after: 3))
    #expect(clipboard.handle(.done(put: 2, now: 3)).isEmpty)
    #expect(clipboard.handle(.done(put: 3, now: 3)) == [.putBack("mine")])
    // Something copied between two pastes is what the second puts back.
    _ = clipboard.handle(.pasted(replaced: "mine", before: 4, after: 5))
    _ = clipboard.handle(.pasted(replaced: "copied", before: 6, after: 7))
    #expect(clipboard.handle(.done(put: 5, now: 7)).isEmpty)
    #expect(clipboard.handle(.done(put: 7, now: 7)) == [.putBack("copied")])
}

// MARK: Import

@Test func importReadsRaycastSnippets() throws {
    let export = """
        [
          {"name": "Email", "text": "ada@example.com", "keyword": "@@"},
          {"name": "Reply", "text": "Thanks {argument name=\\"who\\"}, {cursor}\\n{snippet name=\\"Email\\"} {uuid} {uuid}", "keyword": ""},
          {"name": "Stamp", "text": "{date} {time} {clipboard}"}
        ]
        """
    let imported = try PaletteImport.raycast(Data(export.utf8))
    #expect(imported.snippets == [
        PaletteSnippetConfiguration(name: "Email", text: "ada@example.com", keyword: "@@"),
        PaletteSnippetConfiguration(name: "Reply", text: "Thanks {argument name=\"who\"}, {cursor}\n{snippet name=\"Email\"} {uuid} {uuid}"),
        PaletteSnippetConfiguration(name: "Stamp", text: "{date} {time} {clipboard}"),
    ])
    #expect(imported.commands.isEmpty)
    #expect(imported.unsupported == ["“Reply” uses {argument name=\"who\"}, {snippet name=\"Email\"}, {uuid}"])
}

@Test func importReadsRaycastQuicklinks() throws {
    let export = """
        [
          {"name": "DuckDuckGo", "link": "https://duckduckgo.com/?q={argument name=\\"Query\\"}", "openWith": "com.apple.Safari"},
          {"name": "Issue", "link": "https://github.com/acme/app/issues/{argument}?ref={query}"},
          {"name": "Downloads", "link": "~/Downloads", "iconName": "folder-16"},
          {"name": "Logs", "link": "/var/log"},
          {"name": "Define", "link": "dict://{selection}"},
          {"name": "Paste", "link": "https://example.com/?t={clipboard}&d={date}"}
        ]
        """
    let imported = try PaletteImport.raycast(Data(export.utf8))
    #expect(imported.commands == [
        PaletteCommandConfiguration(title: "DuckDuckGo", url: "https://duckduckgo.com/?q={query}"),
        PaletteCommandConfiguration(title: "Issue", url: "https://github.com/acme/app/issues/{query}?ref={query}"),
        PaletteCommandConfiguration(title: "Downloads", open: "~/Downloads"),
        PaletteCommandConfiguration(title: "Logs", open: "/var/log"),
        PaletteCommandConfiguration(title: "Define", url: "dict://{selection}"),
        PaletteCommandConfiguration(title: "Paste", url: "https://example.com/?t={clipboard}&d={date}"),
    ])
    #expect(imported.unsupported == ["“Paste” uses {clipboard}, {date}"])
    #expect(throws: CommandFailure.self) { try PaletteImport.raycast(Data(#"[{"name": "Empty"}]"#.utf8)) }
}

@Test func importReadsAlfredSnippetsWithTheCollectionsAffixes() throws {
    let files = [
        #"{"alfredsnippet": {"snippet": "Kind regards,\n{cursor}", "uid": "1A2B", "name": "Regards", "keyword": "kr"}}"#,
        #"{"alfredsnippet": {"snippet": "{random:a,b}", "uid": "3C4D", "name": "Pick", "keyword": ""}}"#,
    ].map { Data($0.utf8) }
    let info = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
          <key>snippetkeywordprefix</key><string>!</string>
          <key>snippetkeywordsuffix</key><string>;</string>
        </dict></plist>
        """.utf8)
    let imported = try PaletteImport.alfred(files, info: info)
    #expect(imported.snippets == [
        PaletteSnippetConfiguration(name: "Regards", text: "Kind regards,\n{cursor}", keyword: "!kr;"),
        PaletteSnippetConfiguration(name: "Pick", text: "{random:a,b}"),
    ])
    #expect(imported.unsupported == ["“Pick” uses {random:a,b}"])
    #expect(try PaletteImport.alfred(Array(files.prefix(1)), info: nil).snippets[0].keyword == "kr")
}

@Test func importAddsOnlyNewNamesAndKeepsTheRest() throws {
    var imported = PaletteImport()
    imported.snippets = [PaletteSnippetConfiguration(name: "Email", text: "new"), PaletteSnippetConfiguration(name: "Sig", text: "—", keyword: ";s"),
                         PaletteSnippetConfiguration(name: "Sig", text: "again")]
    imported.commands = [PaletteCommandConfiguration(title: "Docs", url: "https://docs"), PaletteCommandConfiguration(title: "Home", open: "~"),
                         PaletteCommandConfiguration(title: "Deploy", url: "https://deploy")]
    let own: [String: ConfigurationValue] = [
        "enabled": .bool(true),
        "snippets": .array([.object(["name": .string("Email"), "text": .string("old")])]),
        "commands": .array([.object(["title": .string("Docs"), "command": .string("open -a Dash"), "keywords": .array([.string("help")])])]),
    ]
    // A package's command is in the merged palette but not in the main file.
    var palette = own
    palette["commands"] = .array([.object(["title": .string("Docs"), "command": .string("open -a Dash")]),
                                  .object(["title": .string("Deploy"), "command": .string("make deploy")])])
    let edit = try imported.adding(to: palette, own: own)
    #expect(edit.added == ["Snippet “Sig”", "Command “Home”"])
    #expect(edit.properties == [
        "snippets": .array([.object(["name": .string("Email"), "text": .string("old")]),
                            .object(["name": .string("Sig"), "text": .string("—"), "keyword": .string(";s")])]),
        "commands": .array([.object(["title": .string("Docs"), "command": .string("open -a Dash"), "keywords": .array([.string("help")])]),
                            .object(["title": .string("Home"), "open": .string("~")])]),
    ])
    #expect(try imported.adding(to: [:], own: [:]).added.count == 5)
    // A list with nothing new isn't written, so an included file's snippets still join the main file's.
    var links = PaletteImport()
    links.commands = [PaletteCommandConfiguration(title: "Home", open: "~")]
    #expect(try links.adding(to: palette, own: own).properties.keys.sorted() == ["commands"])
    // The command line sends the import to the bar as properties.
    let sent = try PaletteImport(properties: imported.properties)
    #expect(sent.snippets == imported.snippets && sent.commands == imported.commands)
}
