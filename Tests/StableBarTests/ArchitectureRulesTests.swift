import Foundation
import Testing
@testable import StableBar

// The architecture rules in AGENTS.md, checked on every run. The numbers below are today's code and may only go
// down: when a test here fails, follow the rule instead of raising them.

private let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appending(path: "Sources")

/// Every Swift file under `Sources`, nested ones too, by its path from there, such as `StableBar/Bar/BarStore.swift`.
private func swiftSources() throws -> [(path: String, text: String)] {
    let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
    return try files.filter { $0.pathExtension == "swift" }.map { file in
        (file.pathComponents.dropFirst(sources.pathComponents.count).joined(separator: "/"),
         try String(contentsOf: file, encoding: .utf8))
    }
}

/// New state goes into a type of its own, not into `BarStore`.
@Test @MainActor func barStoreGainsNoStoredState() {
    let store = BarStore(configurationURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    let stored = Mirror(reflecting: store).children.count
    #expect(stored <= 40, "BarStore has \(stored) stored properties: put new state in a type of its own (AGENTS.md)")
}

/// A view or a task can keep a helper alive after the `BarStore` it points back at is gone, so references back to it
/// are `weak`.
@Test func noUnownedReferences() throws {
    let files = try swiftSources()
    #expect(files.count > 100)
    for file in files {
        #expect(file.text.firstMatch(of: #/\bunowned\b/#) == nil,
                "\(file.path) has an unowned reference: hold a store or owner weakly (AGENTS.md)")
    }
}

/// Private macOS API is looked up at runtime in PrivateAPI.swift, so a macOS without one of its calls only turns that
/// feature off; a new call is a maintainer's decision. `@_silgen_name` binds at launch, so it's never used.
@Test func privateAPIStaysInItsFile() throws {
    let files = try swiftSources()
    #expect(files.count > 100)
    for file in files {
        #expect(file.text.firstMatch(of: #/@_silgen_name/#) == nil, """
            \(file.path) binds a private symbol at launch, so a macOS without it can't open StableBar: \
            look it up in PrivateAPI.swift (AGENTS.md)
            """)
        // The now-playing library runs only inside perl, where its whole job is MediaRemote's private calls.
        guard file.path != "StableBar/System/PrivateAPI.swift", !file.path.hasPrefix("NowPlayingAdapter/") else { continue }
        #expect(file.text.firstMatch(of: #/\b(dlsym|dlopen)\b|PrivateFrameworks/#) == nil,
                "\(file.path) calls private macOS API: add it to PrivateAPI.swift, with a maintainer's OK (AGENTS.md)")
    }
}

/// Whether `code` draws the icon macOS looks up for this copy of the app.
private func looksUpTheIcon(_ code: String) -> Bool {
    // Unicode word boundaries would make `NSApp.applicationIconImage` one word.
    code.contains(#/\b(applicationIconImage|applicationIconName)\b/#.wordBoundaryKind(.simple))
}

/// macOS looks StableBar's icon up for each copy of the app and can pick other artwork in each, so the two builds CI
/// draws screens from would differ. Every view draws the bundled artwork from `StableBarIcon`.
@Test func stableBarIconHasOneSource() throws {
    let files = try swiftSources()
    #expect(files.count > 100)
    for file in files where file.path != "StableBar/App/StableBarIcon.swift" {
        #expect(!looksUpTheIcon(code(file.text)), """
            \(file.path) draws the icon macOS looks up, which can change between two copies of the app: draw \
            StableBarIcon.image (#895)
            """)
    }
}

/// On a 1x screen, macOS leaves out the part of a pixel a border covers along its top and left edges, so a border whose
/// width isn't a whole number of pixels, from the code or from a theme, comes out uneven. `pixelBorder` rounds it.
@Test func bordersAreDrawnInWholePixels() throws {
    let files = try swiftSources()
    #expect(files.count > 100)
    for file in files where file.path != "StableBar/Bar/PixelBorder.swift" {
        #expect(code(file.text).firstMatch(of: #/\bstrokeBorder\s*\(/#) == nil, """
            \(file.path) calls strokeBorder, whose width can fall between pixels on a 1x screen: call pixelBorder
            """)
    }
}

@Test func theIconCheckFindsTheIconMacOSLooksUp() {
    #expect(looksUpTheIcon(code("Image(nsImage: NSApp.applicationIconImage)")))
    #expect(looksUpTheIcon(code("NSImage(named: NSImage.applicationIconName)")))
    #expect(!looksUpTheIcon(code("Image(nsImage: StableBarIcon.image) // not NSApp.applicationIconImage")))
    #expect(!looksUpTheIcon(code("let applicationIconImages = 0")))
}

/// What a `StateMachine`'s code may not use: a UI framework, work that runs later, or the clock, the disk and the
/// system, which belong to the owner that performs its effects.
private let stateMachineReaches: [(pattern: String, name: String)] = [
    (#"\bimport\s+(AppKit|SwiftUI|Cocoa|Combine)\b"#, "a UI framework"),
    (#"\b(Task|DispatchQueue|Timer|RunLoop|Thread)\b"#, "work that runs later"),
    (#"\bDate\s*(\(|\.init\b|\.now\b|=\s*\.now\b)|\b(ContinuousClock|SuspendingClock|DispatchTime|DispatchWallTime|CFAbsoluteTimeGetCurrent|mach_absolute_time)\b|\.sleep\b"#,
     "the clock"),
    (#"\b(FileManager|UserDefaults|NotificationCenter|Process|ProcessInfo|NSWorkspace|URLSession)\b"#, "the system"),
]

/// `text` without its comments and the literal parts of its strings, which name things without reaching them. What a
/// string interpolates runs, so it stays, a raw string's `\#(` included. Line breaks stay, so lines match the file's.
private func code(_ text: String) -> String {
    let characters = Array(text)
    var code = ""
    var index = 0
    // The strings open around `index`, innermost last: their quotes, the `#`s of a raw string, and how deep in
    // parentheses their interpolation is, 0 in their text.
    var strings: [(quotes: Int, hashes: Int, depth: Int)] = []
    func at(_ prefix: String) -> Bool { characters[index...].starts(with: prefix) }
    while index < characters.count {
        if let string = strings.last, string.depth == 0 {
            let close = String(repeating: "\"", count: string.quotes) + String(repeating: "#", count: string.hashes)
            let interpolation = "\\" + String(repeating: "#", count: string.hashes) + "("
            if at(interpolation) {
                strings[strings.count - 1].depth = 1
                index += interpolation.count
            } else if at(close) {
                strings.removeLast()
                index += close.count
            } else {
                let skipped = string.hashes == 0 && characters[index] == "\\" ? 2 : 1
                code.append(contentsOf: characters[index..<min(index + skipped, characters.count)].filter { $0 == "\n" })
                index += skipped
            }
            continue
        }
        if at("//") {
            while index < characters.count, characters[index] != "\n" { index += 1 }
            continue
        }
        // A space keeps `struct/* … */Hold` two words.
        if at("/*") {
            var depth = 0
            var lineBreaks = 0
            repeat {
                if characters[index] == "\n" { lineBreaks += 1 }
                if at("/*") {
                    depth += 1
                    index += 2
                } else if at("*/") {
                    depth -= 1
                    index += 2
                } else {
                    index += 1
                }
            } while depth > 0 && index < characters.count
            code.append(lineBreaks > 0 ? String(repeating: "\n", count: lineBreaks) : " ")
            continue
        }
        let hashes = characters[index...].prefix { $0 == "#" }.count
        if index + hashes < characters.count, characters[index + hashes] == "\"" {
            index += hashes
            let quotes = at("\"\"\"") ? 3 : 1
            strings.append((quotes, hashes, 0))
            index += quotes
            continue
        }
        if !strings.isEmpty, characters[index] == "(" { strings[strings.count - 1].depth += 1 }
        if !strings.isEmpty, characters[index] == ")" {
            strings[strings.count - 1].depth -= 1
            if strings[strings.count - 1].depth == 0 {
                index += 1
                continue
            }
        }
        code.append(characters[index])
        index += 1
    }
    return code
}

/// What `code`, without comments and string text, reaches that a state machine shouldn't.
private func stateMachineViolations(_ code: String) throws -> [String] {
    // Unicode word boundaries make `UserDefaults.standard` one word, which `\b` wouldn't split.
    try stateMachineReaches.filter { code.contains(try Regex($0.pattern).wordBoundaryKind(.simple)) }.map(\.name)
}

/// Matches code that makes a type conform to `StateMachine`, directly or through protocols of `files` that refine it.
/// Its captures are the indentation, the keyword and the type's name as written, such as `Outer.Hold` for
/// `extension Outer.Hold: StateMachine`.
private func stateMachineConformance(in files: [String]) throws -> Regex<AnyRegexOutput> {
    let refinements = files.flatMap { $0.matches(of: #/\bprotocol\s+(\w+)[^{]*?:([^{]*)/#).map { (String($0.1), String($0.2)) } }
    // A protocol can refine one that refines `StateMachine`, so collect them until no new one turns up.
    var protocols: Set<String> = []
    var found: Set<String> = ["StateMachine"]
    while found != protocols {
        protocols = found
        for (name, parents) in refinements
        where parents.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" }).contains(where: { protocols.contains(String($0)) }) {
            found.insert(name)
        }
    }
    return try Regex(#"(?m)^([ \t]*)(?:(?:public|package|internal|fileprivate|private|final|indirect)\s+)*(struct|enum|class|actor|extension)\s+([\w.]+)(?:<[^>]*>)?\s*:[^{]*\b(?:"#
                     + protocols.sorted().joined(separator: "|") + #")\b"#).wordBoundaryKind(.simple)
}

/// The names another file's extension of a state machine writes: `Outer.State` for an `enum State` nested in `Outer`,
/// so an unrelated `State` stays out.
private func stateMachineNames(in files: [String], conformance: Regex<AnyRegexOutput>) -> Set<String> {
    Set(files.flatMap { file in
        file.matches(of: conformance).compactMap { match -> String? in
            guard let name = match.output[3].substring.map(String.init) else { return nil }
            let indent = match.output[1].substring?.count ?? 0
            return (enclosingTypes(above: match.range.lowerBound, indent: indent, in: file) + [name]).joined(separator: ".")
        }
    })
}

/// The types a declaration `indent` deep at `position` is nested in, outermost first, read from the less indented
/// declarations above it.
private func enclosingTypes(above position: String.Index, indent: Int, in file: String) -> [String] {
    var types: [String] = []
    var indent = indent
    for line in file[..<position].split(separator: "\n").reversed() where indent > 0 {
        guard let declaration = line.firstMatch(of: #/^([ \t]*)(?:\w+\s+)*?(?:struct|enum|class|actor|extension)\s+([\w.]+)/#),
              declaration.1.count < indent else { continue }
        types.insert(String(declaration.2), at: 0)
        indent = declaration.1.count
    }
    return types
}

/// Matches code that declares or extends one of `names`, nested types included, so holds part of a state machine; nil
/// without names.
private func stateMachinePart(named names: Set<String>) throws -> Regex<AnyRegexOutput>? {
    guard !names.isEmpty else { return nil }
    let alternatives = names.sorted().map { $0.replacingOccurrences(of: ".", with: #"\."#) }.joined(separator: "|")
    return try Regex(#"\b(struct|enum|class|actor|extension)\s+(\w+\.)*(?:"# + alternatives + #")\b"#)
        .wordBoundaryKind(.simple)
}

/// Decisions about state live in a `StateMachine` whose owner performs its effects, so a unit test covers every
/// transition without a window, a clock or a script.
@Test func stateMachinesDecideAndTheirOwnersAct() throws {
    let files = try swiftSources().map { (path: $0.path, code: code($0.text)) }
    #expect(files.count > 100)
    let conformance = try stateMachineConformance(in: files.map(\.code))
    let part = try stateMachinePart(named: stateMachineNames(in: files.map(\.code), conformance: conformance))
    for file in files where file.code.contains(conformance) || part.map(file.code.contains) == true {
        for reach in try stateMachineViolations(file.code) {
            Issue.record("""
                \(file.path) holds part of a StateMachine and reaches \(reach): return an effect for its owner to \
                perform instead (AGENTS.md)
                """)
        }
    }
}

/// The checks above find what they look for and only that, whichever file holds which part of a state machine.
@Test func theStateMachineCheckFindsWhatAStateMachineMayNotReach() throws {
    let pure = code("""
        struct Hold: StateMachine {
            enum Event { case opened }
            enum Effect { case none }
            /* Its owner starts a /* nested */ Task and reads Date.now. */
            mutating func handle(_ event: Event) -> [Effect] { _ = "a Task, a \\(1) Timer"; _ = #"a "Thread""#; return [] }
        }
        """)
    func names(_ files: String...) throws -> Set<String> {
        let files = files.map(code)
        return stateMachineNames(in: files, conformance: try stateMachineConformance(in: files))
    }
    #expect(try names(pure) == ["Hold"])
    #expect(try names("import Foundation\n\n// A machine.\nstruct Hold: StateMachine {}") == ["Hold"])
    #expect(try stateMachineViolations(pure).isEmpty)
    #expect(try names("extension Outer.Hold: Equatable, StateMachine {}") == ["Outer.Hold"])
    #expect(try names("struct Hold: Equatable {} // : StateMachine").isEmpty)
    #expect(try names("protocol Machine: StateMachine {}", "struct Hold: Machine {}") == ["Hold"])
    #expect(try names("protocol Base: StateMachine {}", "protocol Derived: Equatable, Base {}", "struct Hold: Derived {}") == ["Hold"])
    #expect(try names("struct/* a */Hold: StateMachine {}") == ["Hold"])
    #expect(try names("indirect enum Hold: StateMachine {}") == ["Hold"])
    let nested = "final class Outer {\n    struct Inner {\n        enum State: StateMachine {}\n    }\n}"
    #expect(try names(nested, "enum State {}") == ["Outer.Inner.State"])
    let nestedPart = try #require(try stateMachinePart(named: names(nested)))
    #expect(code("extension Outer.Inner.State { func now() -> Date { Date() } }").contains(nestedPart))
    #expect(!code("enum State {}").contains(nestedPart))
    let part = try #require(try stateMachinePart(named: ["SetupPlacement", "Outer.State"]))
    #expect(code("extension SetupPlacement.Phase { }").contains(part))
    #expect(code("extension Outer.State { }").contains(part))
    #expect(!code("struct SetupPlacementView {}").contains(part))
    #expect(!code("enum State {}").contains(part))
    #expect(try stateMachineViolations(code("import AppKit")) == ["a UI framework"])
    #expect(try stateMachineViolations(code("func later() { Task { } }")) == ["work that runs later"])
    #expect(try stateMachineViolations(code("DispatchQueue.main.async {}")) == ["work that runs later"])
    for clock in ["Date()", "Date.init()", "Date.now", "let now: Date = .now", "DispatchTime.now()", "CFAbsoluteTimeGetCurrent()",
                  #"let message = "failed at \(Date.now), not by a Timer""#, ##"let message = #"at \#(Date.now)"#"##] {
        #expect(try stateMachineViolations(code(clock)) == ["the clock"], "\(clock)")
    }
    #expect(try stateMachineViolations(code(##"let s = #"a "quoted" Task"#; let now = Date()"##)) == ["the clock"])
    #expect(try stateMachineViolations(code("let defaults = UserDefaults.standard")) == ["the system"])
    #expect(try stateMachineViolations(code("let host = ProcessInfo.processInfo.hostName")) == ["the system"])
    #expect(try stateMachineViolations(code("let text = \"\"\"\n    a Task\n    \"\"\"")).isEmpty)
}


// Performance rules: patterns behind past regressions in what the bar costs at rest. The counts per file are today's
// code and may only go down, as above.

/// Every Swift file's code, read once for all the performance checks below.
private let sourceCode = Result { try swiftSources().map { (path: $0.path, code: code($0.text)) } }

/// The line of `code` that `index` falls on, counted from 1.
private func line(of index: String.Index, in code: String) -> Int {
    code[..<index].count { $0 == "\n" } + 1
}

/// How often `pattern` matches in `code` outside the blocks whose opening brace ends text that `opener` matches, and
/// outside the lines where the text before the match ends that way too.
private func matches(of pattern: Regex<AnyRegexOutput>, in code: String,
                     outside opener: Regex<AnyRegexOutput>) -> Int {
    let opens = opener.wordBoundaryKind(.simple)
    var count = 0
    for match in code.matches(of: pattern.wordBoundaryKind(.simple)) {
        // The blocks around the match, read from the braces before it, and what came before each.
        var blocks: [Substring] = []
        var start = code.startIndex
        var index = code.startIndex
        while index < match.range.lowerBound {
            if code[index] == "{" {
                blocks.append(code[start..<index])
                start = code.index(after: index)
            } else if code[index] == "}" {
                _ = blocks.popLast()
                start = code.index(after: index)
            }
            index = code.index(after: index)
        }
        let lineStart = code[..<match.range.lowerBound].lastIndex(of: "\n").map { code.index(after: $0) } ?? code.startIndex
        let exempt = blocks.contains { $0.contains(opens) } || code[lineStart..<match.range.lowerBound].contains(opens)
        if !exempt { count += 1 }
    }
    return count
}

/// SwiftUI's numeric text transition updates its view graph every frame until the digits settle, and blurs the glyphs
/// on the CPU (#1037). Text that rolls on the bar goes through `RollingText`, which animates in Core Animation.
private func numericTextTransitions(_ code: String) -> Int {
    code.matches(of: #/\.numericText\b/#.wordBoundaryKind(.simple)).count
}

@Test func digitsRollInCoreAnimation() throws {
    let files = try sourceCode.get()
    #expect(files.count > 100)
    let allowed = [
        "StableBar/Popups/PopupBlockView.swift": 1,
        "StableBar/Popups/SoundDetails.swift": 1,
        "StableBar/DropZone/DropZone.swift": 3,
        "StableBar/Palette/ContextualHUD.swift": 2,
        "StableBar/Palette/CommandPaletteView.swift": 2,
    ]
    for file in files {
        let count = numericTextTransitions(file.code), allowance = allowed[file.path] ?? 0
        if count > allowance {
            Issue.record("""
                \(file.path) uses .numericText() \(count) times, \(allowance) allowed: it redraws SwiftUI every frame \
                while digits roll, so show the value with RollingText (#1037)
                """)
        }
    }
}

/// The formatters `code` builds outside a `static` or `lazy` property's initial value, where each is built only once.
private func formattersBuiltOutsideStaticProperties(_ code: String) throws -> Int {
    let formatter = try Regex(#"\b(Date|Number|ByteCount|Measurement|DateComponents|DateInterval|ISO8601Date|RelativeDateTime|List|PersonNameComponents)Formatter\s*(\.init)?\s*\(\s*\)"#)
    return matches(of: formatter, in: code, outside: try Regex(#"\b(static|lazy)\b[^\n;{}]*=\s*\z"#))
}

/// A formatter is slow to build, and a view or a clock that builds one for each value it shows pays that on every
/// update (#995). Build it once and keep it, in a `static` property or a cache like `WidgetLabel`'s clock formatters.
@Test func formattersAreBuiltOnce() throws {
    let files = try sourceCode.get()
    #expect(files.count > 100)
    let allowed = [
        "StableBar/Bar/WidgetLabel.swift": 1,
        "StableBar/DataSources/NativeMetrics.swift": 1,
        "StableBar/Configuration/WidgetSettings.swift": 1,
        "StableBar/App/CrashReport.swift": 2,
        "StableBar/Popups/ClockCalendar.swift": 1,
    ]
    for file in files {
        let count = try formattersBuiltOutsideStaticProperties(file.code), allowance = allowed[file.path] ?? 0
        if count > allowance {
            Issue.record("""
                \(file.path) builds \(count) formatters outside a static or lazy property, \(allowance) allowed: build \
                each once and keep it (#995)
                """)
        }
    }
}

/// The text of the parenthesized arguments that open at `start`, just after their `(`; nil when they don't close.
private func arguments(in code: String, from start: String.Index) -> Substring? {
    var depth = 1
    var index = start
    while index < code.endIndex {
        if code[index] == "(" { depth += 1 }
        if code[index] == ")" { depth -= 1 }
        if depth == 0 { return code[start..<index] }
        index = code.index(after: index)
    }
    return nil
}

/// The lines of the repeating timers in `code` that set no tolerance or leeway, where they're made or on the variable or
/// property that holds them in the 30 lines after. Without one, macOS can't fold the timer's wakeups into others'.
private func repeatingTimersWithoutTolerance(_ code: String) throws -> [Int] {
    let made = #/(?:\b(\w+)\??\s*\.\s*schedule|\bTimer\s*\.\s*(scheduledTimer|publish)|\bTimer)\s*\(/#.wordBoundaryKind(.simple)
    return try code.matches(of: made).compactMap { match -> Int? in
        guard let arguments = arguments(in: code, from: match.range.upperBound) else { return nil }
        let repeating = match.output.2 == "publish" || arguments.contains(#/\brepeats:\s*true\b/#.wordBoundaryKind(.simple))
            || (arguments.contains(#/\brepeating:/#.wordBoundaryKind(.simple))
                && !arguments.contains(#/\brepeating:\s*\.(never|infinity)\b/#.wordBoundaryKind(.simple)))
        guard repeating, !arguments.contains(#/\b(tolerance|leeway):/#.wordBoundaryKind(.simple)) else { return nil }
        let lineStart = code[..<match.range.lowerBound].lastIndex(of: "\n").map { code.index(after: $0) } ?? code.startIndex
        let holder = match.output.1.map(String.init)
            ?? code[lineStart..<match.range.lowerBound].firstMatch(of: #/(\w+)\s*=\s*\z/#).map { String($0.1) }
        if let holder {
            let after = code[arguments.endIndex...].split(separator: "\n", maxSplits: 30, omittingEmptySubsequences: false)
                .prefix(30).joined(separator: "\n")
            if after.contains(try Regex(#"\b"# + holder + #"\??\s*\.\s*tolerance\s*="#).wordBoundaryKind(.simple)) { return nil }
        }
        return line(of: match.range.lowerBound, in: code)
    }
}

/// Repeating timers set a tolerance, so their wakeups can share an idle processor's waking with others' (#995).
@Test func repeatingTimersSetATolerance() throws {
    let files = try sourceCode.get()
    #expect(files.count > 100)
    // Its panel follows System Settings' window 30 times a second, which a tolerance would make lag behind.
    let allowed = ["StableBar/App/AccessibilityGuide.swift": 1]
    for file in files {
        let lines = try repeatingTimersWithoutTolerance(file.code)
        guard lines.count > allowed[file.path] ?? 0 else { continue }
        Issue.record("""
            \(file.path) repeats timers without a tolerance at lines \(lines.map(String.init).joined(separator: ", ")): \
            set one, such as a tenth of the interval, so their wakeups can be folded into others' (#995)
            """)
    }
}

/// The calls in `code` that wait for another process, or the audio or network daemons, to answer, outside the text of a
/// closure passed to `BlockingWork.run`, which runs them on a thread of their own.
private func blockingCallsOutsideBlockingWork(_ code: String) throws -> Int {
    let call = try Regex(#"\b(AXUIElementCopyAttributeValues?|AXUIElementCopyMultipleAttributeValues|AXUIElementCopyAttributeNames|AXUIElementCopyElementAtPosition|AXUIElementGetAttributeValueCount|AXUIElementPerformAction|AXUIElementSetAttributeValue|CGWindowListCopyWindowInfo|CGWindowListCreateImage|CGWindowListCreateDescriptionFromArray|AudioObjectGetPropertyData(Size)?|SCDynamicStoreCopyValue)\s*\("#)
    return matches(of: call, in: code, outside: try Regex(#"\bBlockingWork\.run\s*(\(\s*\)?)?\s*\z"#))
}

/// Accessibility, window-list, CoreAudio and SystemConfiguration calls wait for another process to answer, so on the
/// main actor they stall the bar and its animations (#995, #1036). New ones run inside `BlockingWork.run`.
@Test func blockingCallsRunOffTheMainThread() throws {
    let files = try sourceCode.get()
    #expect(files.count > 100)
    let allowed = [
        "StableBar/App/AccessibilityGuide.swift": 1,
        "StableBar/Bar/AppWatcher.swift": 1,
        "StableBar/DataSources/AppAudioTap.swift": 3,
        "StableBar/DataSources/AudioMixer.swift": 1,
        "StableBar/DataSources/AudioMonitor.swift": 14,
        "StableBar/DataSources/AudioRewindPlayer.swift": 1,
        "StableBar/DataSources/DockBadges.swift": 1,
        "StableBar/DataSources/NetworkDetails.swift": 2,
        "StableBar/Docking/DockStation.swift": 2,
        "StableBar/Docking/DockedApps.swift": 16,
        "StableBar/MenuBar/AppMenu.swift": 6,
        "StableBar/MenuBar/MenuBarDelay.swift": 1,
        "StableBar/MenuBar/MenuBarItemMirror.swift": 1,
        "StableBar/MenuBar/MenuBarStrip.swift": 1,
        "StableBar/MenuBar/WindowClearance.swift": 5,
        "StableBar/Palette/CommandPalette.swift": 1,
        "StableBar/Palette/HUDProject.swift": 2,
        "StableBar/Palette/MenuCommands.swift": 1,
        "StableBar/Workspaces/Spaces.swift": 1,
    ]
    for file in files {
        let count = try blockingCallsOutsideBlockingWork(file.code), allowance = allowed[file.path] ?? 0
        if count > allowance {
            // The check reads only the closure's own text, so a helper the closure calls counts as outside.
            Issue.record("""
                \(file.path) makes \(count) calls that wait on another process outside the text of a \
                BlockingWork.run closure, \(allowance) allowed: write new ones inside such a closure so they can't \
                stall the bar (#995)
                """)
        }
    }
}

/// The performance checks above find what they look for and only that.
@Test func thePerformanceChecksFindWhatTheyLookFor() throws {
    #expect(numericTextTransitions(code("Text(v).contentTransition(.numericText())")) == 1)
    #expect(numericTextTransitions(code("// .contentTransition(.numericText())\nRollingText(v)")) == 0)

    #expect(try formattersBuiltOutsideStaticProperties(code("func f() { let f = DateFormatter() }")) == 1)
    #expect(try formattersBuiltOutsideStaticProperties(code("let f = Foundation.NumberFormatter.init()")) == 1)
    #expect(try formattersBuiltOutsideStaticProperties(code("static let f = DateFormatter()")) == 0)
    #expect(try formattersBuiltOutsideStaticProperties(code("""
        private static let f: DateFormatter = {
            let formatter = DateFormatter()
            if true { formatter.dateStyle = .short }
            return formatter
        }()
        lazy var g = ByteCountFormatter()
        static func h() -> String { ISO8601DateFormatter().string(from: .now) }
        """)) == 1)

    func timers(_ text: String) throws -> [Int] { try repeatingTimersWithoutTolerance(code(text)) }
    #expect(try timers("let t = Timer(timeInterval: 1, repeats: true) { _ in }") == [1])
    #expect(try timers("Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { _ in }").isEmpty)
    #expect(try timers("let t = Timer(\n    timeInterval: 1,\n    repeats: true\n) { _ in }") == [1])
    #expect(try timers("let t = Timer(timeInterval: 1, repeats: true) { _ in\n" + String(repeating: "work()\n", count: 20)
                       + "}\nt.tolerance = 0.1").isEmpty)
    #expect(try timers("self.poll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in }\npoll?.tolerance = 0.1").isEmpty)
    #expect(try timers("let a = Timer(timeInterval: 1, repeats: true) { _ in }\nb.tolerance = 0.1") == [1])
    #expect(try timers("timer.schedule(\n    deadline: .now() + 1,\n    repeating: 1\n)") == [1])
    #expect(try timers("timer.schedule(deadline: .now(), repeating: 1, leeway: .milliseconds(100))").isEmpty)
    #expect(try timers("timer.schedule(deadline: .now() + 5, repeating: .never)").isEmpty)
    #expect(try timers("Timer.publish(every: 1, on: .main, in: .common)") == [1])
    #expect(try timers("/* a\n note */\nlet t = Timer(timeInterval: 1, repeats: true) { _ in }") == [3])

    func blocking(_ text: String) throws -> Int { try blockingCallsOutsideBlockingWork(code(text)) }
    #expect(try blocking("AXUIElementCopyAttributeValue(app, name, &value)") == 1)
    #expect(try blocking("""
        let value = try await BlockingWork.run { [app] in
            if true { AXUIElementCopyAttributeValue(app, name, &value) }
        }
        CGWindowListCopyWindowInfo(.optionAll, 0)
        """) == 1)
    #expect(try blocking("""
        let a = try await BlockingWork.run { 1 }
        let b = try await BlockingWork.run {
            AXUIElementCopyAttributeValue(app, name, &value)
        }
        """) == 0)
    #expect(try blocking("""
        let x = try? await BlockingWork.run(readInitial)
        if let x {
            AXUIElementCopyAttributeValue(app, name, &value)
        }
        """) == 1)
    #expect(try blocking("let v = try await BlockingWork.run({ AXUIElementCopyAttributeValue(app, name, &value) })") == 0)
    #expect(try blocking(#"let s = "AXUIElementCopyAttributeValue(""#) == 0)
}
