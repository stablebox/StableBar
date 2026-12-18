import Foundation
@testable import StableBar
import Testing

private func value(_ query: String, ans: Double? = nil) -> String? {
    PaletteAnswers.evaluate(query, ans: ans)?.value
}

// MARK: Math

@Test(arguments: [
    ("1 + 2 * 3", "7"), ("(1 + 2) * 3", "9"), ("10 - 4 - 3", "3"), ("100 / 10 / 5", "2"), ("2 ^ 3 ^ 2", "512"),
    ("-2^2", "-4"), ("2^-1", "0.5"), ("--3 + 1", "4"), ("+4 * 2", "8"), ("7 % 3", "1"), ("6 × 7", "42"), ("84 ÷ 2", "42"),
    ("3 x 4", "12"), ("2(3 + 4)", "14"), ("(1 + 1)(2 + 2)", "8"), ("2pi", "6.28318530718"), ("π * 2", "6.28318530718"),
    ("e * 1", "2.71828182846"), ("sqrt(16)", "4"), ("sqrt 16 + 1", "5"), ("abs(-3)", "3"), ("round(2.5)", "3"),
    ("floor(2.7)", "2"), ("ceil(2.1)", "3"), ("sin(0)", "0"), ("cos(0)", "1"), ("tan(0)", "0"), ("ln(e)", "1"),
    ("log(1000)", "3"), ("sqrt(16)^2", "16"), ("1.5e3 + 1", "1501"), ("1_000 * 2", "2000"), ("1 000 000 / 4", "250000"),
    ("0.1 + 0.2", "0.3"), ("1 / 3", "0.333333333333"), ("2.50 * 2", "5"), ("0xff + 1", "256"),
    ("2^50", "1125899906842624"), ("10^15 + 1", "1000000000000001"), ("2^53", "9007199254740992"),
    // A percent sign before a sign is a percentage, as in 240 + 15% - 10; parentheses make it a remainder.
    ("240 + 15% - 10", "266"), ("10 % (-3)", "1"),
] as [(String, String)])
func mathEvaluates(query: String, expected: String) {
    #expect(value(query) == expected, "\(query)")
}

@Test(arguments: ["15% of 240", "240 * 15%"])
func aPercentageOfANumber(query: String) {
    #expect(value(query) == "36")
}

@Test func addingOrSubtractingAPercentageAppliesItToTheLeftSide() {
    #expect(value("240 + 15%") == "276")
    #expect(value("240 - 15%") == "204")
    #expect(value("50% + 25%") == "0.75")
    #expect(value("50% - 25%") == "0.25")
}

@Test(arguments: [
    ("20% off 80", "64"), ("15 as % of 60", "25%"), ("15 is what % of 60", "25%"), ("64.50 + 18% tip", "76.11"),
] as [(String, String)])
func percentagesOffTipsAndShares(query: String, expected: String) {
    #expect(value(query) == expected, "\(query)")
}

@Test(arguments: [
    "42", "-5", "3.14", "(42)", "50%", "150%", "pi", "e", "ans", "", "  ", "1 +", "* 2", "(1 + 2", "1 + 2)", "sqrt(", "sqrt", "2 3",
    "1 / 0", "5 % 0", "sqrt(-1)", "ln(0)", "10 ^ 400", "192.168.1.1", "1.2.3", "export", "log out", "save as",
    "2024", "x", "cmd shift k", "e mail", "#1040", "1e300 * 1e10", "0x1_", "0xｆｆ + 1", "1e308 as % of 0.01",
    "50 as % of (1e308 * 10)",
])
func notAnExpression(query: String) {
    #expect(PaletteAnswers.evaluate(query) == nil, "\(query)")
}

@Test func deeplyNestedParenthesesAreLeftAlone() {
    #expect(value(String(repeating: "(", count: 20) + "1 + 1" + String(repeating: ")", count: 20)) == "2")
    #expect(value(String(repeating: "(", count: 100) + "1 + 1" + String(repeating: ")", count: 100)) == nil)
    #expect(value(String(repeating: "-", count: 150) + "1 + 1") == nil)
    #expect(value(String(repeating: "1+", count: 150) + "1") == nil, "longer than a query is worked out")
}

@Test func ansIsTheLastAnswer() {
    #expect(value("ans * 2", ans: 21) == "42")
    #expect(value("ans + 1") == nil)
    #expect(value("ans", ans: 21) == nil)
    #expect(PaletteAnswers.evaluate("6 * 7")?.number == 42)
}

@Test func theDetailRepeatsTheExpression() throws {
    let answer = try #require(PaletteAnswers.evaluate("6*7"))
    #expect(answer.kind == .math)
    #expect(answer.detail == "6×7 =")
}

@Test func numbersShowWithoutNoise() {
    #expect(PaletteNumberFormat.string(42) == "42")
    #expect(PaletteNumberFormat.string(-0.0) == "0")
    #expect(PaletteNumberFormat.string(0.1 + 0.2) == "0.3")
    #expect(PaletteNumberFormat.string(1e20) == "1e20")
    #expect(PaletteNumberFormat.string(9_007_199_254_740_992) == "9007199254740992")
    #expect(PaletteNumberFormat.string(1e17) == "1e17")
    #expect(PaletteNumberFormat.string(1.5e-9) == "1.5e-9")
    #expect(PaletteNumberFormat.string(-2.25) == "-2.25")
    #expect(PaletteNumberFormat.string(123_456_789) == "123456789")
    #expect(PaletteNumberFormat.string(98_765_432_109_876.5 + 1) == "9.87654321099e13")
    #expect(PaletteNumberFormat.string(1e14 / 3) == "3.33333333333e13")
    #expect(PaletteNumberFormat.string(1_234_567_890_123.4) == "1.23456789012e12")
}

// MARK: Units

@Test(arguments: [
    ("5 km in mi", "3.106856 mi"), ("5 km to mi", "3.106856 mi"), ("72f in c", "22.22222 °C"), ("72 °F to °C", "22.22222 °C"),
    ("0 C in F", "32 °F"), ("300 K in c", "26.85 °C"), ("300 k in c", "26.85 °C"), ("0 c in k", "273.15 K"), ("2 GB in MiB", "1907.349 MiB"), ("1 GiB in MB", "1073.742 MB"),
    ("8 bits in bytes", "1 B"), ("1 B in bit", "8 bit"), ("100 Mb in MB", "12.5 MB"), ("8 tbit in TB", "1 TB"), ("3 cups in ml", "709.7647 ml"),
    ("100 lb in kg", "45.35924 kg"), ("90 min in h", "1.5 h"), ("60 mph in km/h", "96.56064 km/h"), ("1 in in cm", "2.54 cm"),
    ("100 m in ft", "328.084 ft"), ("90 m in h", "1.5 h"), ("2 d in h", "48 h"), ("1 l in ml", "1000 ml"), ("1 c in ml", "236.5882 ml"),
    ("5 KM IN MI", "3.106856 mi"), ("1_000 g in kg", "1 kg"), ("1 kg -> lb", "2.204623 lb"), ("1 TB in GB", "1000 GB"),
    ("1 TiB in KB", "1.099512e9 KB"),
] as [(String, String)])
func unitsConvert(query: String, expected: String) {
    #expect(value(query) == expected, "\(query)")
    #expect(PaletteAnswers.evaluate(query)?.kind == .unit)
}

@Test(arguments: ["5 km in kg", "5 km in", "km in mi", "5 parsecs in km", "5 km in hex", "in in in", "5 kg in c"])
func incompatibleOrUnknownUnitsAreNoAnswer(query: String) {
    #expect(PaletteAnswers.evaluate(query) == nil, "\(query)")
}

@Test func aConversionKeepsItsNumberForAns() throws {
    let answer = try #require(PaletteAnswers.evaluate("90 min in h"))
    #expect(answer.number == 1.5)
    #expect(answer.detail == "90 min =")
}

// MARK: Bases

@Test func aBaseLiteralShowsItsDecimalAndOtherBases() throws {
    let answer = try #require(PaletteAnswers.evaluate("0xff"))
    #expect(answer.kind == .base)
    #expect(answer.value == "255")
    #expect(answer.detail == "0xFF · 0b11111111 · 0o377")
    #expect(value("0b1010") == "10")
    #expect(value("0o755") == "493")
    #expect(value("-0x10") == "-16")
    #expect(value("0xFFFF_FFFF") == "4294967295")
}

@Test(arguments: [
    ("255 in hex", "0xFF"), ("255 in bin", "0b11111111"), ("255 in oct", "0o377"), ("0xff in dec", "255"),
    ("0xff in bin", "0b11111111"), ("0b1010 to hex", "0xA"), ("-1 in hex", "-0x1"),
    ("18446744073709551615 in hex", "0xFFFFFFFFFFFFFFFF"), ("0xffffffffffffffff in dec", "18446744073709551615"),
] as [(String, String)])
func basesConvert(query: String, expected: String) {
    #expect(value(query) == expected, "\(query)")
}

@Test(arguments: ["0x", "0xg", "0x1_", "0x+ff", "0x-0", "0b+10", "0b102", "_255 in hex", "255_ in hex", "18446744073709551616 in hex", "0x1ffffffffffffffff", "2.5 in hex", "abc in hex"])
func basesPastSixtyFourBitsOrMalformedAreNoAnswer(query: String) {
    #expect(PaletteAnswers.evaluate(query) == nil, "\(query)")
}

// MARK: Colors

@Test func aHexColorShowsItsOtherNotationsAndASwatch() throws {
    let answer = try #require(PaletteAnswers.evaluate("#ff8800"))
    #expect(answer.kind == .color)
    #expect(answer.value == "#FF8800")
    #expect(answer.detail.hasPrefix("rgb(255, 136, 0) · hsl(32, 100%, 50%) · oklch("))
    let swatch = try #require(answer.swatch)
    #expect(swatch.red == 1 && swatch.blue == 0 && abs(swatch.green - 136.0 / 255) < 1e-9)
    #expect(value("#f80") == "#FF8800")
    #expect(value("#FF880080") == "#FF880080")
}

@Test(arguments: [
    ("#ff8800 in rgb", "rgb(255, 136, 0)"), ("#ff8800 in hsl", "hsl(32, 100%, 50%)"), ("rgb(255, 136, 0) in hex", "#FF8800"),
    ("rgb(255 136 0)", "#FF8800"), ("rgb(100%, 0%, 0%)", "#FF0000"), ("hsl(120, 100%, 50%)", "#00FF00"),
    ("hsl(32°, 100%, 50%)", "#FF8800"), ("hsl(120deg, 100%, 50%)", "#00FF00"),
    ("hsl(240 100% 50%) to rgb", "rgb(0, 0, 255)"), ("#ff0000 in oklch", "oklch(62.8% 0.258 29.2)"),
    ("#ffffff in oklch", "oklch(100% 0 0)"), ("#000 in oklch", "oklch(0% 0 0)"), ("#808080 in hsl", "hsl(0, 0%, 50%)"),
    ("rgba(255, 0, 0, 0.5)", "#FF000080"), ("rgba(255, 0, 0, 0.5) in rgb", "rgba(255, 0, 0, 0.5)"),
    ("#0000ff in oklch", "oklch(45.2% 0.313 264.1)"),
] as [(String, String)])
func colorsConvert(query: String, expected: String) {
    #expect(value(query) == expected, "\(query)")
}

@Test(arguments: ["#ff88", "#ggg", "#12345", "rgb(256, 0, 0)", "rgb(1, 2)", "hsl(30, 100, 50)", "hsl(1deg2, 100%, 50%)", "#ff8800 in cmyk", "#", "rgb(",
                  "#ｆｆｆ", "#ＦＦ８８００"])
func malformedColorsAreNoAnswer(query: String) {
    #expect(PaletteColors.parse(query) == nil, "\(query)")
    #expect(PaletteAnswers.evaluate(query) == nil, "\(query)")
}

@Test func okLCHMatchesTheReferenceValues() {
    // Reference values from Björn Ottosson's OKLab and CSS Color 4.
    let red = PaletteColors.oklch(.init(red: 1, green: 0, blue: 0))
    #expect(abs(red.lightness - 0.62796) < 1e-4)
    #expect(abs(red.chroma - 0.25768) < 1e-4)
    #expect(abs(red.hue - 29.234) < 1e-2)
    let white = PaletteColors.oklch(.init(red: 1, green: 1, blue: 1))
    #expect(abs(white.lightness - 1) < 1e-4 && white.chroma == 0)
}

// MARK: Shortcuts

@Test(arguments: [
    ("⌘⇧K", "⇧⌘K"), ("⇧⌘K", "⇧⌘K"), ("⌥⌘E", "⌥⌘E"), ("⌘⌥e", "⌥⌘E"), ("⌃N", "⌃N"), ("cmd shift k", "⇧⌘K"),
    ("cmd+shift+k", "⇧⌘K"), ("Shift+Cmd+K", "⇧⌘K"), ("opt+cmd+e", "⌥⌘E"), ("command+s", "⌘S"), ("ctrl+opt+p", "⌃⌥P"),
    ("alt cmd e", "⌥⌘E"), ("⌘ + k", "⌘K"), ("cmd++", "⌘+"), ("⌘+", "⌘+"), ("cmd ,", "⌘,"), ("cmd space", "⌘Space"),
    ("ctrl f5", "⌃F5"), ("fn ctrl f", "🌐⌃F"), ("cmd return", "⌘↩"), ("f5", "F5"), ("F12", "F12"),
] as [(String, String)])
func shortcutsNormalize(query: String, expected: String) {
    #expect(PaletteShortcutQuery(query)?.text == expected, "\(query)")
}

@Test(arguments: ["command", "option", "shift", "cmd", "⌘", "⌘⇧", "cmd shift", "k", "save", "cmd save", "cmd k j", "shift tabs", "f", "f21", "fn", "enter", "return", "space"])
func ordinaryWordsAreNoShortcut(query: String) {
    #expect(PaletteShortcutQuery(query) == nil, "\(query)")
}

private func command(_ id: String, _ title: String, shortcut: String? = nil, enabled: Bool = true) -> PaletteCommand {
    PaletteCommand(id: id, title: title, kind: .menu, shortcut: shortcut, isEnabled: enabled)
}

@Test func aShortcutListsTheCommandsItRunsFirst() {
    let commands = [
        command("commit", "Commit All", shortcut: "⌥⌘K"),
        command("palette", "Show Command Palette", shortcut: "⇧⌘K", enabled: false),
        command("kill", "Kill Line", shortcut: "⇧⌘K"),
        command("other", "Command Line", shortcut: "⌘L"),
        command("shift", "Shift Right", shortcut: "⌘]"),
    ]
    #expect(PaletteRanking.rank(commands, query: "⌘⇧K", recents: [], limit: 10).map(\.command.id) == ["kill", "palette"])
    #expect(PaletteRanking.rank(commands, query: "cmd shift k", recents: [], limit: 10).prefix(2).map(\.command.id) == ["kill", "palette"])
    let recent = commands + [command("delete", "Delete Line", shortcut: "⇧⌘K")]
    #expect(PaletteRanking.rank(recent, query: "shift cmd k", recents: ["delete"], limit: 10).prefix(3).map(\.command.id)
        == ["delete", "kill", "palette"])
    // A word that names a modifier is still a search.
    #expect(PaletteRanking.rank(commands, query: "command", recents: [], limit: 10).first?.command.id == "other")
    #expect(PaletteRanking.rank(commands, query: "shift", recents: [], limit: 10).first?.command.id == "shift")
}

// MARK: The palette's answers

private let paletteCommands = [
    command("export", "Export…", shortcut: "⇧⌘E"),
    command("sum", "Sum Column"),
    command("clipboard", "Copied 6 * 7"),
]

private func openPalette(_ scope: CommandPaletteStateMachine.Scope = .everything) -> CommandPaletteStateMachine {
    var palette = CommandPaletteStateMachine()
    _ = palette.handle(.open(scope))
    _ = palette.handle(.commandsLoaded(paletteCommands, finished: true))
    return palette
}

@Test func anAnswerIsListedFirstAndSelected() throws {
    var palette = openPalette()
    _ = palette.handle(.move(1))
    _ = palette.handle(.queryChanged("6 * 7"))
    #expect(palette.selection == 0)
    let answer = try #require(palette.selected?.answer)
    #expect(answer.value == "42")
    #expect(palette.selected?.kind == .answer)
    _ = palette.handle(.queryChanged("6 * 7 +"))
    #expect(palette.results.allSatisfy { $0.command.answer == nil })
    _ = palette.handle(.queryChanged("sum"))
    #expect(palette.selected?.id == "sum")
}

@Test func aLateSourceKeepsTheAnswerSelected() {
    var palette = openPalette()
    _ = palette.handle(.queryChanged("#ff8800"))
    _ = palette.handle(.commandsLoaded(paletteCommands + [command("more", "More")], finished: true))
    #expect(palette.selection == 0 && palette.selected?.answer?.value == "#FF8800")
}

@Test func theClipboardScopeWorksNothingOut() {
    var palette = openPalette(.clipboard)
    _ = palette.handle(.queryChanged("6 * 7"))
    #expect(palette.results.map(\.command.id) == ["clipboard"])
    _ = palette.handle(.queryChanged("⇧⌘E"))
    #expect(palette.results.isEmpty)
}

@Test func returnCopiesAnAnswerAndRemembersItForAns() throws {
    var palette = openPalette()
    _ = palette.handle(.queryChanged("6 * 7"))
    let answer = try #require(palette.selected?.answer)
    #expect(palette.handle(.submit) == [.hide, .copy(answer)])
    #expect(palette.mode == .closed && palette.recents.isEmpty && palette.lastAnswer == 42)
    #expect(palette.handle(.hidden).isEmpty)
    _ = palette.handle(.open(.everything))
    _ = palette.handle(.queryChanged("ans / 2"))
    #expect(palette.selected?.answer?.value == "21")
}

@Test func aClickCopiesAnAnswer() throws {
    var palette = openPalette()
    _ = palette.handle(.queryChanged("255 in hex"))
    let answer = try #require(palette.selected?.answer)
    #expect(palette.handle(.choose(PaletteAnswer.commandID)) == [.hide, .copy(answer)])
}

@Test func commandReturnPastesAnAnswerOnceThePanelIsGone() throws {
    var palette = openPalette()
    _ = palette.handle(.queryChanged("90 min in h"))
    let answer = try #require(palette.selected?.answer)
    #expect(palette.handle(.submitPasting) == [.hide])
    #expect(palette.handle(.hidden) == [.startLaunchDelay])
    #expect(palette.handle(.launchDelayEnded) == [.paste(answer)])
    #expect(palette.recents.isEmpty && palette.lastAnswer == 1.5)
}

@Test func commandReturnRunsACommand() throws {
    var palette = openPalette()
    _ = palette.handle(.queryChanged("export"))
    let export = try #require(palette.selected)
    #expect(palette.handle(.submitPasting) == [.hide])
    _ = palette.handle(.hidden)
    #expect(palette.handle(.launchDelayEnded) == [.used("export"), .run(export)])
    #expect(palette.recents == ["export"])
}

@Test func aColorCopiesWithoutChangingAns() {
    var palette = openPalette()
    _ = palette.handle(.queryChanged("2 + 2"))
    _ = palette.handle(.submit)
    _ = palette.handle(.open(.everything))
    _ = palette.handle(.queryChanged("#ff8800"))
    _ = palette.handle(.submit)
    #expect(palette.lastAnswer == 4)
}

@Test func reopeningBeforePasteCancelsLastAnswerUpdate() {
    var palette = openPalette()
    _ = palette.handle(.queryChanged("90 min in h"))
    _ = palette.handle(.submitPasting)
    _ = palette.handle(.hidden)
    _ = palette.handle(.open(.everything))
    #expect(palette.lastAnswer == nil)
}

@Test func enterFindsReturnAndKeypadEnterButReturnOnlyReturn() throws {
    let enter = try #require(PaletteShortcutQuery("cmd enter"))
    #expect(enter.matches("⌘↩") && enter.matches("⌘⌤") && !enter.matches("⇧⌘⌤"))
    let typedReturn = try #require(PaletteShortcutQuery("cmd return"))
    #expect(typedReturn.matches("⌘↩") && !typedReturn.matches("⌘⌤"))
    #expect(PaletteShortcutQuery("f5")?.matches("F5") == true && PaletteShortcutQuery("f5")?.matches("⌘F5") == false)
}

@Test func anAnswerKeepsTheListWithinTheLimit() {
    var palette = CommandPaletteStateMachine(limit: 2)
    _ = palette.handle(.open(.everything))
    _ = palette.handle(.commandsLoaded((1...3).map { command("n\($0)", "Note 2+2 #\($0)") }, finished: true))
    _ = palette.handle(.queryChanged("2+2"))
    #expect(palette.results.count == 2 && palette.results.first?.command.answer?.value == "4")
}

@Test func aTypedShortcutFindsItsCommand() {
    var palette = openPalette()
    _ = palette.handle(.queryChanged("cmd shift e"))
    #expect(palette.selected?.id == "export")
}

// MARK: Time zones

/// Thursday 17 December 2026, 11:00 in Zurich.
private let thursday = Date(timeIntervalSince1970: 1_797_501_600)
private let zurich = TimeZone(identifier: "Europe/Zurich")!

private func time(_ query: String) -> PaletteAnswer? {
    PaletteTimeZones.answer(query, conversion: PaletteConversion.split(query), now: thursday, here: zurich,
                            locale: Locale(identifier: "en_GB"))
}

@Test(arguments: [
    ("3pm tokyo in zurich", "7:00", "15:00 Tokyo = 7:00 Zurich"),
    ("15:30 new york to london", "20:30", "15:30 New York = 20:30 London"),
    ("9am pst in cet", "18:00", "9:00 PST = 18:00 CET"),
    ("11pm zurich in tokyo", "Fri 07:00", "23:00 Zurich = Fri 07:00 Tokyo"),
    ("5pm in tokyo", "Fri 01:00", "17:00 Zurich = Fri 01:00 Tokyo"),
    ("12:00 Zürich in NYC", "6:00", "12:00 Zurich = 6:00 New York"),
    ("12am sao paulo in utc", "3:00", "0:00 Sao Paulo = 3:00 UTC"),
    ("time in tokyo", "19:00", "11:00 Zurich = 19:00 Tokyo"),
    ("Tokyo time", "19:00", "11:00 Zurich = 19:00 Tokyo"),
    ("now in sf", "2:00", "11:00 Zurich = 2:00 San Francisco"),
] as [(String, String, String)])
func timesConvertBetweenPlaces(query: String, expected: String, detail: String) {
    #expect(time(query)?.value == expected, "\(query)")
    #expect(time(query)?.detail == detail, "\(query)")
    #expect(PaletteAnswers.evaluate(query, now: thursday, here: zurich)?.kind == .time, "\(query)")
}

@Test(arguments: ["3pm", "3pm tokyo", "25:00 tokyo in zurich", "13pm in tokyo", "10 in cet", "3:75 in tokyo",
                  "3pm atlantis in zurich", "time in atlantis", "3pm in hex", "atlantis time"])
func notATimeConversion(query: String) {
    #expect(time(query) == nil, "\(query)")
}

// MARK: Dates

private func date(_ query: String) -> PaletteAnswer? {
    PaletteDates.answer(query, now: thursday, here: zurich, locale: Locale(identifier: "en_GB"))
}

@Test(arguments: [
    ("in 10 days", "Sun, 27 Dec 2026"), ("In 1 day", "Fri, 18 Dec 2026"), ("3 weeks ago", "Thu, 26 Nov 2026"),
    ("in 2 months", "Wed, 17 Feb 2027"), ("today + 3 weeks", "Thu, 7 Jan 2027"), ("today - 1 year", "Wed, 17 Dec 2025"),
    ("dec 25 + 2 weeks", "Fri, 8 Jan 2027"), ("2027-03-01+1 day", "Tue, 2 Mar 2027"), ("jan 5 + 1 day", "Wed, 6 Jan 2027"),
    ("days until dec 25", "8 days"), ("days until dec 17", "0 days"), ("days until dec 1", "349 days"),
    ("weeks until 2027-03-01", "10.6 weeks"), ("weeks until dec 24", "1 week"), ("days until feb 29", "439 days"),
] as [(String, String)])
func datesWorkOut(query: String, expected: String) {
    #expect(date(query)?.value == expected, "\(query)")
    #expect(PaletteAnswers.evaluate(query, now: thursday, here: zurich)?.kind == .date, "\(query)")
}

@Test func aDateSaysWhatItAdded() {
    #expect(date("dec 25 + 2 weeks")?.detail == "Fri, 25 Dec 2026 + 2 weeks =")
    #expect(date("3 weeks ago")?.detail == "Thu, 17 Dec 2026 − 3 weeks =")
    #expect(date("days until dec 25")?.detail == "Until Fri, 25 Dec 2026")
    #expect(date("days until dec 25")?.number == 8)
}

@Test(arguments: ["dec 25", "today", "in 10 parsecs", "days until 2027-02-30", "feb 30 + 1 day", "in days", "months until dec 25",
                  "xyz 5 + 1 day"])
func notADate(query: String) {
    #expect(date(query) == nil, "\(query)")
}

// MARK: Currencies

private let rates = PaletteRates(base: "USD", rates: ["USD": 1, "EUR": 0.9, "CHF": 0.8, "GBP": 0.75, "JPY": 150, "BTC": 0.00002,
                                                      "ETH": 0.0005], fetched: thursday)

@Test(arguments: [
    ("100 usd in chf", "80.00 CHF"), ("100 USD to CHF", "80.00 CHF"), ("$100 to €", "90.00 EUR"),
    ("100 dollars in euros", "90.00 EUR"), ("€50 in usd", "55.56 USD"), ("1 btc in usd", "50000.00 USD"),
    ("0.5 eth to chf", "800.00 CHF"), ("100 usd in btc", "0.002 BTC"), ("1 ether in bitcoin", "0.04 BTC"),
    ("Fr. 40 in pounds", "37.50 GBP"), ("1000 yen in francs", "5.33 CHF"), ("2 Bitcoins in $", "100000.00 USD"),
] as [(String, String)])
func currenciesConvert(query: String, expected: String) {
    #expect(PaletteCurrency.isConversion(query), "\(query)")
    let answer = PaletteAnswers.evaluate(query, rates: rates)
    #expect(answer?.value == expected, "\(query)")
    #expect(answer?.kind == .currency, "\(query)")
}

@Test func aCurrencyConversionSaysWhatItConverted() throws {
    let answer = try #require(PaletteAnswers.evaluate("$100 to €", rates: rates))
    #expect(answer.detail == "100 USD = 90.00 EUR")
    #expect(answer.number == 90)
}

@Test(arguments: ["100 m in ft", "5 km in mi", "100 usd", "usd in chf", "100 usd in parsecs", "$100 usd in chf", "100 in chf",
                  "3pm in cet"])
func notACurrencyConversion(query: String) {
    #expect(!PaletteCurrency.isConversion(query), "\(query)")
}

@Test func currenciesNeedRatesThatKnowBoth() {
    #expect(PaletteAnswers.evaluate("100 usd in chf") == nil)
    #expect(PaletteAnswers.evaluate("100 usd in sol", rates: rates) == nil)
    #expect(PaletteAnswers.evaluate("100 m in ft", rates: rates)?.kind == .unit)
}

@Test func ratesDecodeFromCoinbase() throws {
    let json = Data("""
        {"data":{"currency":"USD","rates":{"EUR":"0.934633","CHF":"0.869263","BTC":"0.0000218782954182","USD":"1.0","00":"353.35"}}}
        """.utf8)
    let decoded = try PaletteRates(json: json, fetched: thursday)
    #expect(decoded.base == "USD")
    #expect(decoded.rates["EUR"] == 0.934633)
    #expect(decoded.rates["BTC"] == 0.0000218782954182)
    #expect(decoded.rates.count == 5)
    #expect(decoded.fetched == thursday)
}
