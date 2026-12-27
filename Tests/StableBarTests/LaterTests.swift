import AppKit
import Foundation
@testable import StableBar
import Testing

private let calendar = {
    // Tests that draw scenes set the whole process to UTC, which would move a time these have read already.
    // A TZ given to the run stays, so these can also run in other zones on their own.
    setenv("TZ", "UTC", 0)
    NSTimeZone.resetSystemTimeZone()
    return Calendar.autoupdatingCurrent
}()

/// A date in December 2026; the 23rd is a Wednesday.
private func december(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
}

private func january(_ day: Int, _ hour: Int) -> Date {
    calendar.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour))!
}

private let now = december(23, 14, 42)

private func analyze(_ text: String, projects: [String] = [], agents: [String] = [], dismissed: Set<String> = []) -> LaterAnalysis {
    LaterSentence.analyze(text, LaterContext(projects: projects, agentProjects: agents), dismissed: dismissed, now: now, calendar: calendar)
}

private func read(_ text: String, projects: [String] = [], agents: [String] = [], dismissed: Set<String> = []) -> LaterReading {
    analyze(text, projects: projects, agents: agents, dismissed: dismissed).reading
}

// MARK: Timers (EN, FR & shorthand)

@Test(arguments: [
    ("start a 2 hours timer", 7200.0, "Timer"),
    ("start a 2 hour timer", 7200, "Timer"),
    ("timer 25m", 1500, "Timer"),
    ("25 min timer for the pasta", 1500, "Pasta"),
    ("set a timer for 1h30", 5400, "Timer"),
    ("set a timer for an hour and a half", 5400, "Timer"),
    ("start a timer for half an hour", 1800, "Timer"),
    ("countdown 1 hour and 15 minutes", 4500, "Timer"),
    // Shorthand timers without the word "timer"
    ("2hr", 7200, "Timer"),
    ("2h", 7200, "Timer"),
    ("25m", 1500, "Timer"),
    ("1h30", 5400, "Timer"),
    ("90s", 90, "Timer"),
    ("1h30 pasta", 5400, "Pasta"),
    ("pasta 1h30", 5400, "Pasta"),
    ("25m stretch", 1500, "Stretch"),
    ("stretch 25m", 1500, "Stretch"),
    ("1.5h deep work", 5400, "Deep work"),
    // French timers
    ("minuteur 20m", 1200, "Timer"),
    ("lance un minuteur de 20 minutes", 1200, "Timer"),
    ("chrono 5m pâtes", 300, "Pâtes"),
    ("une demi-heure", 1800, "Timer"),
    ("une heure et demie", 5400, "Timer"),
    // As a timer, these aren't times of day.
    ("timer 8h", 28800, "Timer"),
    ("minuteur 7h30", 27000, "Timer"),
    ("recette pour 6 personnes 45m", 2700, "Recette pour 6 personnes"),
])
func timersCountDownWhatTheySay(text: String, seconds: Double, title: String) {
    #expect(read(text) == LaterReading(kind: .timer, title: title, when: .after(seconds)), "\(text)")
}

// MARK: Reminders (EN, FR & shorthand)

@Test(arguments: [
    // English full
    ("remind me in 20 minutes to call the garage", LaterReading.When.after(1200), "Call the garage"),
    ("remind me at 4pm to call Alex", .at(december(23, 16)), "Call Alex"),
    ("ping Alex 4pm about the contract", .at(december(23, 16)), "Ping Alex about the contract"),
    // Whichever comes next, but tomorrow afternoon rather than in the night.
    ("remind me at 3 to stretch", .at(december(23, 15)), "Stretch"),
    ("remind me at 9 to stop", .at(december(23, 21)), "Stop"),
    ("remind me at 2 to call back", .at(december(24, 14)), "Call back"),
    ("remind me at 13:00 to eat", .at(december(24, 13)), "Eat"),
    ("remind me tomorrow at 9 to send the invoice", .at(december(24, 9)), "Send the invoice"),
    ("send the invoice tomorrow", .at(december(24, 9)), "Send the invoice"),
    ("call mum tonight", .at(december(23, 19)), "Call mum"),
    ("remind me on friday at 14:00 to book the train", .at(december(25, 14)), "Book the train"),
    ("reminder: water the plants monday morning", .at(december(28, 9)), "Water the plants"),
    ("remind me in 3 days to renew the pass", .at(december(26, 14, 42)), "Renew the pass"),
    // English shorthand
    ("tom 9 invoice", .at(december(24, 9)), "Invoice"),
    ("tmr 14:00 call Alex", .at(december(24, 14)), "Call Alex"),
    ("tom send invoice", .at(december(24, 9)), "Send invoice"),
    ("send invoice tom", .at(december(24, 9)), "Send invoice"),
    ("tom morning invoice", .at(december(24, 9)), "Invoice"),
    ("fri 10", .at(december(25, 10)), "Reminder"),
    ("fri 10 standup", .at(december(25, 10)), "Standup"),
    ("mon 9 standup", .at(december(28, 9)), "Standup"),
    ("sat 10 market", .at(december(26, 10)), "Market"),
    ("sun morning run", .at(december(27, 9)), "Run"),
    ("in 20", .after(1200), "Reminder"),
    ("in 20 call Alex", .after(1200), "Call Alex"),
    ("16:30 sync", .at(december(23, 16, 30)), "Sync"),
    ("tonight", .at(december(23, 19)), "Reminder"),
    // French & French shorthand
    ("dem 14h deploy", .at(december(24, 14)), "Deploy"),
    ("demain envoyer la facture", .at(december(24, 9)), "Envoyer la facture"),
    ("envoyer la facture demain", .at(december(24, 9)), "Envoyer la facture"),
    ("dem matin facture", .at(december(24, 9)), "Facture"),
    ("ven 10h dentiste", .at(december(25, 10)), "Dentiste"),
    ("lun matin", .at(december(28, 9)), "Reminder"),
    ("lun matin appel", .at(december(28, 9)), "Appel"),
    ("sam 10h courses", .at(december(26, 10)), "Courses"),
    ("mar 10h dentiste", .at(december(29, 10)), "Dentiste"),
    ("jeu 14h point", .at(december(24, 14)), "Point"),
    ("mer 16h café", .at(december(23, 16)), "Café"),
    ("dim matin pain", .at(december(27, 9)), "Pain"),
    ("ce soir appeler maman", .at(december(23, 19)), "Appeler maman"),
    ("appeler maman ce soir", .at(december(23, 19)), "Appeler maman"),
    ("ce soir", .at(december(23, 19)), "Reminder"),
    ("16h", .at(december(23, 16)), "Reminder"),
    ("16h appel", .at(december(23, 16)), "Appel"),
    ("appel 16h", .at(december(23, 16)), "Appel"),
    ("10h dentiste", .at(december(24, 10)), "Dentiste"),
    ("midi", .at(december(24, 12)), "Reminder"),
    ("midi déjeuner", .at(december(24, 12)), "Déjeuner"),
    ("déjeuner à midi", .at(december(24, 12)), "Déjeuner"),
    ("dans 20 min", .after(1200), "Reminder"),
    ("dans 20 min appeler le garage", .after(1200), "Appeler le garage"),
    ("dans 20", .after(1200), "Reminder"),
    ("dans 20 appel", .after(1200), "Appel"),
    ("dans 1h30 pause", .after(5400), "Pause"),
    ("dans 3 jours renouveler le pass", .at(december(26, 14, 42)), "Renouveler le pass"),
    ("rappelle-moi demain à 9h d'envoyer la facture", .at(december(24, 9)), "Envoyer la facture"),
    ("rappelle moi dans 20 min d'appeler le garage", .after(1200), "Appeler le garage"),
    ("rappelle-moi à 16 heures d'appeler Alex", .at(december(23, 16)), "Appeler Alex"),
    ("demain soir 8h dîner", .at(december(24, 20)), "Dîner"),
    ("lundi prochain dentiste", .at(december(28, 9)), "Dentiste"),
    // The weekday mon is also a French word.
    ("mon rdv dentiste à 16h", .at(december(23, 16)), "Mon rdv dentiste"),
    ("today at 9 gym", .at(december(23, 21)), "Gym"),
    ("the tuesday build is broken, fix it tomorrow", .at(december(24, 9)), "Tuesday build is broken, fix it"),
    // Dates
    ("15 jan dentist", .at(january(15, 9)), "Dentist"),
    ("jan 15 at 10 dentist", .at(january(15, 10)), "Dentist"),
    ("payer le loyer le 3 janvier", .at(january(3, 9)), "Payer le loyer"),
    ("call the bank on dec 28", .at(december(28, 9)), "Call the bank"),
    ("22 déc 14h bilan", .at(calendar.date(byAdding: .year, value: 1, to: december(22, 14))!), "Bilan"),
    ("next week plan the sprint", .at(december(28, 9)), "Plan the sprint"),
    ("la semaine prochaine appeler Marc", .at(december(28, 9)), "Appeler Marc"),
    ("in 2 weeks renew the pass", .at(calendar.date(byAdding: .day, value: 14, to: now)!), "Renew the pass"),
])
func remindersFindTheirTimeAndKeepTheRest(text: String, when: LaterReading.When, title: String) {
    #expect(read(text) == LaterReading(kind: .reminder, title: title, when: when), "\(text)")
}

@Test func atNineSaidLateInTheEveningIsTomorrowMorning() {
    #expect(LaterSentence.time(in: "at 9", LaterContext(), now: december(23, 22), calendar: calendar) == .at(december(24, 9)))
}

@Test func peopleNamedTomOrSamKeepTheirNameAlongsideATime() {
    #expect(read("call Tom at 4pm") == LaterReading(kind: .reminder, title: "Call Tom", when: .at(december(23, 16))))
    #expect(read("call Sam at 9") == LaterReading(kind: .reminder, title: "Call Sam", when: .at(december(23, 21))))
}

// MARK: Repeats (EN, FR & shorthand)

@Test(arguments: [
    ("every friday 16h timesheet", december(25, 16), LaterRepeat(unit: .week), "Timesheet"),
    ("timesheet every fri 16:00", december(25, 16), LaterRepeat(unit: .week), "Timesheet"),
    ("every wed 10 sync", december(30, 10), LaterRepeat(unit: .week), "Sync"),
    ("every day at 9 vitamins", december(24, 9), LaterRepeat(unit: .day), "Vitamins"),
    ("water the plants every morning", december(24, 9), LaterRepeat(unit: .day), "Water the plants"),
    ("every evening journal", december(23, 19), LaterRepeat(unit: .day), "Journal"),
    ("daily 9:30 standup", december(24, 9, 30), LaterRepeat(unit: .day), "Standup"),
    ("weekdays 9:30 standup", december(24, 9, 30), .onWeekdays, "Standup"),
    ("every weekday 14:00 walk", december(24, 14), .onWeekdays, "Walk"),
    ("every monday and thursday 18h gym", december(24, 18), LaterRepeat(unit: .week, weekdays: [2, 5]), "Gym"),
    ("water the plants on mondays", december(28, 9), LaterRepeat(unit: .week), "Water the plants"),
    ("every 2 weeks on friday 10 retro", december(25, 10), LaterRepeat(every: 2, unit: .week), "Retro"),
    ("every other monday 9 planning", december(28, 9), LaterRepeat(every: 2, unit: .week), "Planning"),
    ("the 1st of every month pay the rent", january(1, 9), LaterRepeat(unit: .month), "Pay the rent"),
    ("every 15th backup", january(15, 9), LaterRepeat(unit: .month), "Backup"),
    ("every jan 15 renew the domain", january(15, 9), LaterRepeat(unit: .year), "Renew the domain"),
    ("remind me every friday at 4 to send the report", december(25, 16), LaterRepeat(unit: .week), "Send the report"),
    ("tous les vendredis 16h rapport", december(25, 16), LaterRepeat(unit: .week), "Rapport"),
    ("chaque lundi matin point", december(28, 9), LaterRepeat(unit: .week), "Point"),
    ("tous les jours à 18h promenade", december(23, 18), LaterRepeat(unit: .day), "Promenade"),
    ("prendre le médicament tous les soirs", december(23, 19), LaterRepeat(unit: .day), "Prendre le médicament"),
    ("le 1er de chaque mois payer le loyer", january(1, 9), LaterRepeat(unit: .month), "Payer le loyer"),
    ("toutes les 2 semaines lundi 10h rétro", december(28, 10), LaterRepeat(every: 2, unit: .week), "Rétro"),
])
func repeatsComeBackFromTheirFirstTime(text: String, first: Date, repeats: LaterRepeat, title: String) {
    #expect(read(text) == LaterReading(kind: .reminder, title: title, when: .at(first), repeats: repeats), "\(text)")
}

@Test(arguments: [("every 45m stretch", 2700.0, "Stretch"), ("stretch every 45 min", 2700, "Stretch"), ("every hour drink water", 3600, "Drink water"),
                  ("remind me every 2 hours to drink water", 7200, "Drink water"), ("toutes les 2 heures boire", 7200, "Boire")])
func aTimerCanStartOver(text: String, seconds: Double, title: String) {
    #expect(read(text) == LaterReading(kind: .timer, title: title, when: .after(seconds), repeats: LaterRepeat(every: Int(seconds), unit: .second)), "\(text)")
}

@Test(arguments: ["mondays are hard", "the job that runs every 2 hours is broken", "email every customer about it", "prepare the weekly report",
                  "it crashes every day at launch", "le stand-up de chaque lundi est trop long"])
func otherWordsDontRepeat(text: String) {
    #expect(read(text).repeats == nil, "\(text)")
}

@Test func dayTimesFollowTheSettings() {
    let context = LaterContext(hours: LaterHours(morning: 8 * 60 + 30, afternoon: 13 * 60, evening: 20 * 60))
    func when(_ text: String) -> LaterReading.When? { LaterSentence.time(in: text, context, now: now, calendar: calendar) }
    #expect(when("tomorrow") == .at(december(24, 8, 30)))
    #expect(when("friday afternoon") == .at(december(25, 13)))
    #expect(when("tonight") == .at(december(23, 20)))
    #expect(when("every morning") == .at(december(24, 8, 30)))
    #expect(LaterSentence.analyze("tom", context, now: now, calendar: calendar).completion == "orrow 8:30")
    #expect(LaterSentence.analyze("dem", context, now: now, calendar: calendar).completion == "ain 8h30")
}

@Test func repeatsKeepTheirDayAndTime() {
    func times(_ repeats: LaterRepeat, from first: Date, count: Int = 3) -> [Date] {
        (0..<count).reduce(into: [first]) { times, _ in times.append(repeats.next(after: times.last!, from: first, calendar: calendar)) }
    }
    // The 31st comes back after a shorter month.
    #expect(times(LaterRepeat(unit: .month), from: january(31, 9), count: 2).map { calendar.component(.day, from: $0) } == [31, 28, 31])
    #expect(times(.onWeekdays, from: december(24, 9)) == [december(24, 9), december(25, 9), december(28, 9), december(29, 9)])
    #expect(times(LaterRepeat(every: 2, unit: .week), from: december(18, 16), count: 1) == [december(18, 16), january(1, 16)])
    // Every other Monday and Thursday are in the same week, and so is a weekend. They start with the next one.
    func said(_ text: String, on date: Date) -> [Date] {
        let reading = LaterSentence.analyze(text, LaterContext(), now: date, calendar: calendar).reading
        return times(reading.repeats!, from: reading.when!.date(from: date))
    }
    #expect(said("every other monday and thursday 9", on: december(20, 10)) == [december(21, 9), december(24, 9), january(4, 9), january(7, 9)])
    #expect(said("every other monday and thursday 9", on: december(23, 10)) == [december(24, 9), january(4, 9), january(7, 9), january(18, 9)])
    #expect(said("every other weekend at 10", on: december(23, 10)) == [december(26, 10), december(27, 10), january(9, 10), january(10, 10)])
    // Said on the 31st once its time has passed, it starts on the next 31st, not on February 28.
    let late = LaterSentence.analyze("every 31st at 9", LaterContext(), now: january(31, 10), calendar: calendar).reading.when?.date(from: now)
    #expect(late == calendar.date(from: DateComponents(year: 2027, month: 3, day: 31, hour: 9)))
    // Summer time starts on 28 March 2027.
    var zurich = Calendar(identifier: .gregorian)
    zurich.timeZone = TimeZone(identifier: "Europe/Zurich")!
    let march = zurich.date(from: DateComponents(year: 2027, month: 3, day: 27, hour: 9))!
    #expect(zurich.component(.hour, from: LaterRepeat(unit: .day).next(after: march, from: march, calendar: zurich)) == 9)
}

@Test(arguments: ["tomorrow at ９", "à ١٤h", "timer ２５m", "pasta １h３０", "in ３ days", "１５ jan dentist", "jan １５", "every ２ weeks", "every ３１st"])
func digitsOfOtherScriptsAreWords(text: String) {
    #expect(read(text).when == (text == "tomorrow at ９" ? .at(december(24, 9)) : nil), "\(text)")
}

// MARK: Ideas & ambiguity protection (must NOT match a time)

@Test(arguments: [
    ("i had an idea, I want to migrate my app to rust", "I want to migrate my app to rust"),
    ("Idea: a bar for the bar", "A bar for the bar"),
    ("Idée : refaire le menu", "Refaire le menu"),
    ("the tuesday build is broken", "the tuesday build is broken"),
    ("le build de mardi est cassé", "le build de mardi est cassé"),
    ("Look at the 2 hour outage", "Look at the 2 hour outage"),
    ("First line\nand more", "First line"),
    // Ambiguous short words in English & French must stay plain ideas
    ("migrer mon app", "migrer mon app"),
    ("mon projet avance bien", "mon projet avance bien"),
    ("call Tom", "call Tom"),
    ("Tom needs the report", "Tom needs the report"),
    ("ask Sam about the PR", "ask Sam about the PR"),
    ("Sam wants a review", "Sam wants a review"),
    ("dim the screen", "dim the screen"),
    ("aller à la mer", "aller à la mer"),
    ("acheter un jeu", "acheter un jeu"),
    ("sat on the couch", "sat on the couch"),
    ("the sun is bright", "the sun is bright"),
    ("j'ai dormi 8h cette nuit", "j'ai dormi 8h cette nuit"),
    ("split in 2 parts", "split in 2 parts"),
    ("in 2026 we launch", "in 2026 we launch"),
    ("le train de midi est annulé", "le train de midi est annulé"),
    ("#1202 fix later", "#1202 fix later"),
    ("https://example.com", "https://example.com"),
    // A number that counts something.
    ("recette pour 6 personnes", "recette pour 6 personnes"),
    ("launch in 12 countries", "launch in 12 countries"),
    ("in 20 years cars will fly", "in 20 years cars will fly"),
    ("look at 3 options", "look at 3 options"),
    ("battery at 5%", "battery at 5%"),
    ("80s playlist", "80s playlist"),
    ("iPhone 5s", "iPhone 5s"),
    ("I am tired", "I am tired"),
    // Only a # makes a project.
    ("Bug: the bar flickers", "Bug: the bar flickers"),
])
func theRestIsAnIdea(text: String, title: String) {
    #expect(read(text) == LaterReading(kind: .idea, title: title), "\(text)")
}

// MARK: Projects

@Test func aProjectIsTaggedOnceAndThenNamed() {
    #expect(read("#ACME deploy") == LaterReading(kind: .idea, title: "Deploy", project: "ACME"))
    #expect(read("dem 14h #ACME deploy") == LaterReading(kind: .reminder, title: "Deploy", when: .at(december(24, 14)), project: "ACME"))
    #expect(read("2hr #ACME") == LaterReading(kind: .timer, title: "ACME", when: .after(7200), project: "ACME"))
    for text in ["ACME: deploy", "acme deploy", "deploy acme", "#acme deploy"] {
        #expect(read(text, projects: ["ACME"]) == LaterReading(kind: .idea, title: "Deploy", project: "ACME"), "\(text)")
    }
    #expect(read("dem 14h ACME deploy", projects: ["ACME"])
        == LaterReading(kind: .reminder, title: "Deploy", when: .at(december(24, 14)), project: "ACME"))
    #expect(read("#StableBar Write release notes\nOnly user-facing changes") == LaterReading(kind: .idea, title: "Write release notes", project: "StableBar"))
}

@Test func aProjectNamedLikeAWordLeavesSentencesAlone() {
    #expect(read("check ACME logs", projects: ["ACME"]) == LaterReading(kind: .idea, title: "check ACME logs", project: "ACME"))
    #expect(read("the docs are outdated", projects: ["docs"]).project == nil)
    // One only a coding agent works in has to be written like a name.
    #expect(read("ACME deploy", agents: ["acme-website"]) == LaterReading(kind: .idea, title: "Deploy", project: "ACME"))
    #expect(read("docs are outdated", agents: ["docs"]).project == nil)
}

@Test func whatItUnderstoodIsHighlightedAndCompleted() {
    let text = "dem 14h ACME deploy"
    #expect(analyze(text, projects: ["ACME"]).spans.map { text[$0.range] } == ["dem 14h", "ACME"])
    #expect(analyze("tom").completion == "orrow 9:00")
    #expect(analyze("tom 9").completion == nil)
    #expect(analyze("#a", projects: ["ACME"]).completion == "cme")
    #expect(analyze("#Ac", agents: ["AcmeApp-later"]).completion == "meApp")
}

@Test func dismissedWordsStayPlainText() {
    #expect(read("tom asked about the build", dismissed: ["tom"]) == LaterReading(kind: .idea, title: "tom asked about the build"))
    #expect(read("tom asked about the build fri 10", dismissed: ["tom"]).when == .at(december(25, 10)))
    #expect(read("pasta in 20 minutes", dismissed: ["in 20 minutes"]).when == nil)
    #expect(read("#ACME is an acronym", projects: ["ACME"], dismissed: ["acme"]).project == nil)
}

// MARK: Time stepping

@Test func aTimeMovesInStepsThatSuitIt() {
    func step(_ when: LaterReading.When?, _ steps: Int, _ size: LaterTimeStep.Size = .normal) -> LaterReading.When? {
        // Seconds of the current minute never leak into a time.
        LaterTimeStep.nudge(when, by: steps, size: size, now: now.addingTimeInterval(37), calendar: calendar)?.when
    }
    #expect(step(.after(120), 1) == .after(180))
    #expect(step(.after(600), 1) == .after(900))
    #expect(step(.after(3600), 1) == .after(4500))
    #expect(step(.after(3600), -1) == .after(3300))
    #expect(step(.after(600), 1, .shift) == .after(660))
    // Whatever a sentence can say goes back and forth.
    #expect(step(.after(48 * 3600), -1) == .after(47.5 * 3600) && step(.after(47.5 * 3600), 1) == .after(48 * 3600))
    #expect(step(.at(january(3, 9).addingTimeInterval(500 * 86400)), 1, .option) == .at(january(3, 9).addingTimeInterval(501 * 86400)))
    #expect(step(.at(december(23, 16)), 1) == .at(december(23, 16, 15)))
    #expect(step(.at(december(23, 16, 5)), 1) == .at(december(23, 16, 15)))
    #expect(step(.at(december(23, 16, 5)), -1) == .at(december(23, 16)))
    #expect(step(.at(december(23, 23, 45)), 1) == .at(december(24, 0)))
    #expect(step(.at(december(24, 9, 30)), 1, .shift) == .at(december(24, 10, 30)))
    #expect(step(.at(december(24, 9, 30)), 1, .option) == .at(december(25, 9, 30)))
    #expect(step(nil, 1) == .at(december(23, 15)))
    #expect(step(nil, 2) == .at(december(23, 15, 15)))
    #expect(step(nil, -1) == nil)
}

@Test func aTimeStopsBeforeItsPast() {
    let timer = LaterTimeStep.nudge(.after(60), by: -1, now: now, calendar: calendar)
    #expect(timer?.when == .after(60) && timer?.hitsEnd == true)
    let reminder = LaterTimeStep.nudge(.at(december(23, 15)), by: -3, now: now, calendar: calendar)
    #expect(reminder?.when == .at(december(23, 14, 50)) && reminder?.hitsEnd == true)
    let longest = LaterTimeStep.nudge(.after(LaterTimeStep.longestTimer), by: 1, now: now, calendar: calendar)
    #expect(longest?.when == .after(LaterTimeStep.longestTimer) && longest?.hitsEnd == true)
}

@Test @MainActor func thePickerMovesWhatsOverdueToATimeThatsLeft() {
    #expect(LaterTimePicker.time(80, on: december(23, 14), now: now) == december(23, 20))
    #expect(LaterTimePicker.time(40, on: december(23, 10), now: now) == december(23, 14, 45))
    #expect(LaterTimePicker.time(80, on: december(22, 20), now: now) == december(23, 20))
    // The last quarter hour of the day leaves none.
    #expect(LaterTimePicker.time(95, on: december(23, 20), now: december(23, 23, 50)) == december(24, 23, 45))
}

// MARK: Command palette shorthand & safety

@Test(arguments: [
    "timer", "set timer", "remind me to call", "safari", "15% of 240", "2 hours in minutes", "monday.com",
    "tomorrow", "tom", "tmr", "dem", "demain", "monday", "friday", "lundi", "sam", "tom hardy", "mar 15",
    "migrer mon app", "the tuesday build is broken", "Look at the 2 hour outage", "tonight", "ce soir", "16h",
    "80s playlist", "iphone 5s", "#1202", "launch in 12 countries",
])
func thePaletteLeavesSearchesAlone(text: String) {
    #expect(!analyze(text).isClear, "\(text)")
}

@Test(arguments: [
    ("2hr", LaterReading.Kind.timer, "Timer"),
    ("25m", .timer, "Timer"),
    ("1h30 pasta", .timer, "Pasta"),
    ("pasta 1h30", .timer, "Pasta"),
    ("tom 9 invoice", .reminder, "Invoice"),
    ("fri 10 standup", .reminder, "Standup"),
    ("ven 10h dentiste", .reminder, "Dentiste"),
    ("lun matin appel", .reminder, "Appel"),
    ("in 20 call Alex", .reminder, "Call Alex"),
    ("dans 20 min appeler le garage", .reminder, "Appeler le garage"),
    ("16h appel", .reminder, "Appel"),
    ("send invoice tomorrow", .reminder, "Send invoice"),
    ("call mum tonight", .reminder, "Call mum"),
    ("15 jan dentist", .reminder, "Dentist"),
    ("#ACME try the new cache", .idea, "Try the new cache"),
])
func thePalettePinsClearShorthand(text: String, kind: LaterReading.Kind, title: String) {
    let analysis = analyze(text)
    #expect(analysis.isClear && analysis.reading.kind == kind && analysis.reading.title == title, "\(text)")
}

@Test func theModelAddsATimeAndATitleInThePersonsWords() {
    func adopt(_ text: String, _ kind: LaterReading.Kind, _ title: String, _ when: String) -> LaterReading {
        LaterSentence.adopting(read(text), text: text, kind: kind, title: title, when: when, LaterContext(), now: now, calendar: calendar)
    }
    #expect(adopt("rappelle-moi dans une heure et demie d'appeler le garage", .reminder, "Appeler le garage", "in 90 minutes")
        == LaterReading(kind: .reminder, title: "Appeler le garage", when: .after(5400)))
    #expect(adopt("lance un minuteur de 20 minutes", .timer, "20 minutes", "20 minutes")
        == LaterReading(kind: .timer, title: "20 minutes", when: .after(1200)))
    #expect(adopt("I had an idea, I want to migrate my app to rust", .idea, "Migrate app to Rust", "")
        == LaterReading(kind: .idea, title: "Migrate app to Rust"))
    // A reminder without a time is an idea.
    #expect(adopt("buy oat milk", .reminder, "Buy oat milk", "now") == LaterReading(kind: .idea, title: "Buy oat milk"))
    // The model's own instructions, or a translation, aren't the person's words.
    #expect(adopt("buy oat milk", .idea, "Sort what a person types", "").title == "buy oat milk")
    #expect(adopt("envoyer la facture demain", .reminder, "Invoice", "tomorrow at 09:00").title == "Envoyer la facture")
    #expect(adopt("enviar la factura mañana", .reminder, "Invoice", "tomorrow at 09:00").title == "enviar la factura mañana")
}

private let errands = "call Alex tomorrow at 9, buy milk on friday and an idea: a dark theme for the site"

@Test func severalThingsAreThePersonsOwnWordsAndTwoSayWhen() {
    func parts(_ things: [String], of text: String) -> [LaterReading] {
        LaterSentence.parts(things, of: text, LaterContext(), now: now, calendar: calendar).map(\.reading)
    }
    #expect(parts(["call Alex tomorrow at 9", "buy milk on friday", "an idea: a dark theme for the site"], of: errands) == [
        LaterReading(kind: .reminder, title: "Call Alex", when: .at(december(24, 9))),
        LaterReading(kind: .reminder, title: "Buy milk", when: .at(december(25, 9))),
        LaterReading(kind: .idea, title: "A dark theme for the site"),
    ])
    // What the model answers for one call, one errand and one idea.
    #expect(parts(["call Alex and Sam tomorrow about the budget", "call Alex and Sam tomorrow about the launch"],
                  of: "call Alex and Sam tomorrow about the budget and the launch").isEmpty)
    #expect(parts(["buy milk", "buy eggs", "buy bread"], of: "buy milk, eggs and bread").isEmpty)
    #expect(parts(["show a demo first", "ask for the email later"], of: "show a demo first and ask for the email later").isEmpty)
    #expect(parts(["meet on Thursday at 3pm at the office", "I'll bring the printed version"],
                  of: "could we meet on Thursday at 3pm at the office? I'll bring the printed version. Best, Anna").isEmpty)
    // The third thing would be lost.
    #expect(parts(["call Alex tomorrow at 9", "buy milk on friday"], of: errands).isEmpty)
}

@Test func aSuggestedTimeQuotesTheWordsThatSayIt() {
    func suggestion(_ quote: String, _ text: String) -> LaterReading.When? {
        LaterSentence.suggestion(quoting: quote, meaning: "friday at 16:00", in: text, LaterContext(), now: now, calendar: calendar)
    }
    #expect(suggestion("before the weekend", "send the slides before the weekend") == .at(december(25, 16)))
    #expect(suggestion("", "think about the pricing page") == nil)
    #expect(suggestion("migrate my app to Rust", "migrate my app to Rust") == nil)
    #expect(suggestion("at the end of the week", "think about the pricing page") == nil)
}

@Test(arguments: [("remind me to call Alex", LaterReading.Kind.reminder, "Call Alex"), ("rappelle-moi d'appeler Alex", .reminder, "Appeler Alex"),
                  ("timer", .timer, "Timer"), ("set a timer for pasta", .timer, "Pasta")])
func aSentenceCanAskForATimeWithoutSayingIt(text: String, wants: LaterReading.Kind, title: String) {
    let analysis = analyze(text)
    #expect(analysis.wants == wants && analysis.reading == LaterReading(kind: .idea, title: title) && !analysis.isClear, "\(text)")
}

@Test(arguments: ["timer widget for the bar", "fix the timer bug", "Reminder: the lease lapses soon", "remind me at 4 to call Alex"])
func otherSentencesAskForNoTime(text: String) {
    #expect(analyze(text).wants == nil, "\(text)")
}

// MARK: State machine

private func on(_ items: [LaterItem] = [], history: [LaterDone] = [], projects: [String] = []) -> LaterStateMachine {
    var machine = LaterStateMachine()
    _ = machine.handle(.configure(active: true, LaterConfiguration(), at: now))
    _ = machine.handle(.loaded(LaterContents(items: items, history: history, projects: projects), at: now))
    return machine
}

private func item(_ id: String, _ kind: LaterReading.Kind = .idea, _ when: LaterReading.When? = nil, at date: Date = now) -> LaterItem {
    LaterItem(id: id, text: id, reading: LaterReading(kind: kind, title: id, when: when), at: date)
}

@Test func nothingIsKeptBeforeTheFileIsRead() {
    var machine = LaterStateMachine()
    #expect(machine.handle(.configure(active: true, LaterConfiguration(), at: now)) == [.load])
    #expect(machine.handle(.add("Milk", LaterReading(kind: .idea, title: "Milk"), at: now)).isEmpty)
    #expect(machine.handle(.typed("Milk", at: now)).isEmpty)
    #expect(machine.contents.items.isEmpty && machine.draft == nil)
}

@Test func aFileThatCouldntBeReadIsTriedAgain() {
    var machine = LaterStateMachine()
    _ = machine.handle(.configure(active: true, LaterConfiguration(), at: now))
    #expect(machine.handle(.loadFailed).isEmpty)
    #expect(machine.handle(.configure(active: true, LaterConfiguration(), at: now)) == [.load])
}

@Test func returnKeepsATimerWithoutTheModel() {
    var machine = on()
    #expect(machine.handle(.typed("2hr", at: now)).isEmpty)
    let id = machine.draft!.id, later = now.addingTimeInterval(5)
    // The two hours start on Return, not while typing.
    #expect(machine.handle(.submit(at: later)) == [.save(machine.contents), .setAlarm(later.addingTimeInterval(7200))])
    #expect(machine.contents.items.map(\.id) == [id] && machine.draft == nil)
    #expect(LaterStateMachine.nextTimer(machine.contents.items)?.remaining(at: later.addingTimeInterval(1800)) == 0.75)
}

@Test func anIdeaIsKeptAtOnceAndGetsItsTitleAfterwards() {
    var machine = on()
    let text = "I had an idea, I want to migrate my app to rust", reading = LaterReading(kind: .idea, title: "I want to migrate my app to rust")
    #expect(machine.handle(.typed(text, at: now)) == [.understandDraft(id: machine.draft!.id, text: text, reading)])
    let id = machine.draft!.id
    #expect(machine.handle(.submit(at: now)).last == .understand(id: id, text: text, reading))
    // Filed under a project while the model reads it, which its answer doesn't undo.
    _ = machine.handle(.file(id, under: "ACME", at: now))
    _ = machine.handle(.understood(id, text: text, LaterAnswer(reading: LaterReading(kind: .idea, title: "Migrate app to Rust")), at: now))
    let item = machine.contents.items[0]
    #expect(item.title == "Migrate app to Rust" && item.text == text && item.project == "ACME")
    // The answer the draft asked for comes too, and changes nothing.
    #expect(machine.handle(.understood(id, text: text, LaterAnswer(reading: LaterReading(kind: .idea, title: "Rust")), at: now)).isEmpty)
}

@Test func anAnswerForOlderTextIsDroppedAndNeverMovesAChosenTime() {
    var machine = on()
    _ = machine.handle(.typed("I want to check the build logs", at: now))
    _ = machine.handle(.typed("I want to check the build logs later", at: now))
    let id = machine.draft!.id, guess = LaterAnswer(reading: LaterReading(kind: .reminder, title: "Check logs", when: .at(december(24, 9))))
    _ = machine.handle(.understood(id, text: "I want to check the build logs", guess, at: now))
    #expect(machine.draft!.reading.kind == .idea)
    _ = machine.handle(.choose(id, .after(900), at: now))
    _ = machine.handle(.understood(id, text: "I want to check the build logs later", guess, at: now))
    #expect(machine.draft!.reading.when == .after(900))
    // Nor does typing more undo the choice.
    _ = machine.handle(.typed("I want to check the build logs tomorrow", at: now))
    #expect(machine.draft!.reading.when == .after(900))
}

@Test func aLateAnswerLeavesWhatWasDecidedBeforeReturn() {
    let parts = LaterSentence.parts(["call Alex tomorrow at 9", "buy milk on friday", "an idea: a dark theme for the site"],
                                    of: errands, LaterContext(), now: now)
    let split = LaterAnswer(reading: LaterReading(kind: .reminder, title: "Errands", when: .at(december(26, 9))), parts: parts)
    /// What's kept once the answer for `text` comes after Return.
    func kept(_ text: String = errands, typed: String = errands, _ decide: (inout LaterStateMachine) -> Void = { _ in }) -> [LaterItem] {
        var machine = on()
        _ = machine.handle(.typed(typed, at: now))
        decide(&machine)
        let id = machine.draft!.id
        _ = machine.handle(.submit(at: now))
        _ = machine.handle(.understood(id, text: text, split, at: now))
        return machine.contents.items
    }
    #expect(kept().count == 3)
    // The answer is for the text before.
    #expect(kept(typed: errands + ", and send the signed contract").map(\.text) == [errands + ", and send the signed contract"])
    #expect(kept { _ = $0.handle(.keepWhole(at: now)) }.map(\.title) == ["Errands"])
    let timed = kept { _ = $0.handle(.choose($0.draft!.id, .at(december(24, 12)), at: now)) }
    #expect(timed.map(\.due) == [december(24, 12)])
}

@Test func aLateAnswerLeavesWhatWasChangedSince() throws {
    let text = "tomorrow 9 call Alex, friday 10 buy milk"
    let split = LaterAnswer(reading: read(text), parts: LaterSentence.parts(["tomorrow 9 call Alex", "friday 10 buy milk"], of: text, LaterContext(), now: now))
    /// What's kept once the answer comes after a change to it.
    func kept(_ change: (LaterStateMachine, String) throws -> LaterStateMachine.Event) rethrows -> [LaterItem] {
        var machine = on()
        _ = machine.handle(.typed(text, at: now))
        let id = machine.draft!.id
        _ = machine.handle(.submit(at: now))
        _ = machine.handle(try change(machine, id))
        let changed = machine.contents.items
        _ = machine.handle(.understood(id, text: text, split, at: now))
        #expect(machine.contents.items == changed)
        return changed
    }
    #expect(try kept { machine, _ in .apply(try #require(request("push the call to dec 30", machine)), at: now) }.map(\.due) == [december(30, 9)])
    #expect(kept { .togglePause($1, at: now) }.map(\.pausedAt) == [now])
    #expect(kept { .snooze($1, at: now) }.map(\.due) == [now.addingTimeInterval(15 * 60)])
}

@Test func theCommandPaletteChangesOnlyWhatItShowed() throws {
    let text = "#ACME redesign site, tomorrow 9 call Alex"
    let split = LaterAnswer(reading: read(text), parts: LaterSentence.parts(["#ACME redesign site", "tomorrow 9 call Alex"], of: text, LaterContext(), now: now))
    var machine = on()
    _ = machine.handle(.typed(text, at: now))
    let id = machine.draft!.id
    _ = machine.handle(.submit(at: now))
    let stale = try ["add 5 min to redesign", "done with call Alex"].map { try #require(request($0, machine)) }
    #expect(stale.map(\.ids) == [[id], [id]])
    // The site keeps the sentence's id, but has no time, and it isn't the call.
    _ = machine.handle(.understood(id, text: text, split, at: now))
    let items = machine.contents.items
    #expect(items.count == 2 && items[0].id == id && items[0].due == nil)
    for request in stale { #expect(machine.handle(.apply(request, at: now)).isEmpty) }
    #expect(machine.contents.items == items && machine.contents.history.isEmpty)
}

@Test func quittingSavesWhatTheFileDoesntHold() {
    var machine = on([item("1")])
    #expect(machine.handle(.flush(at: now)).isEmpty)
    // Its save failed, so no `saved` came.
    _ = machine.handle(.file("1", under: "ACME", at: now))
    #expect(machine.handle(.flush(at: now)) == [.save(machine.contents)])
    _ = machine.handle(.saved(machine.contents))
    #expect(machine.handle(.flush(at: now)).isEmpty)
    _ = machine.handle(.beginEdit("1", at: now))
    _ = machine.handle(.edit(LaterStateMachine.Edit(id: "1", title: "Renamed", kind: .idea, project: "ACME")))
    #expect(machine.handle(.flush(at: now)).contains(.save(machine.contents)) && machine.contents.items[0].title == "Renamed")
}

@Test @MainActor func whatsKeptStaysWhenSyncMovesTheConfiguration() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let before = LaterFile(configuration: URL(filePath: "/tmp/config.json"), root: root)
    let after = LaterFile(configuration: URL(filePath: "/tmp/icloud/config.json"), root: root)
    try before.save(LaterContents(items: [item("1")]))
    let later = Later()
    later.configure(active: true, LaterConfiguration(), file: before)
    try await awaitCondition { later.isOn }
    later.configure(active: true, LaterConfiguration(), file: after)
    try await awaitCondition { (try? after.load())?.items.map(\.id) == ["1"] }
}

@Test func aTimerCanStartWithoutWords() {
    var machine = on()
    _ = machine.handle(.pick(.timer, at: now))
    #expect(machine.draft?.reading == LaterReading(kind: .timer, title: "Timer", when: .after(1500)) && machine.draft?.isPicking == true)
    _ = machine.handle(.choose(machine.draft!.id, .after(600), as: .timer, at: now))
    // Its name can come after its time, and go again.
    _ = machine.handle(.typed("pasta", at: now))
    #expect(machine.draft?.reading == LaterReading(kind: .timer, title: "pasta", when: .after(600)))
    _ = machine.handle(.typed("", at: now))
    #expect(machine.draft?.reading.title == "Timer")
    // The other button turns it into a reminder, and × ends it.
    _ = machine.handle(.pick(.reminder, at: now))
    #expect(machine.draft?.reading.kind == .reminder && machine.draft?.reading.title == "Reminder")
    _ = machine.handle(.choose(machine.draft!.id, nil, at: now))
    #expect(machine.draft == nil)
}

@Test func returnAsksForTheTimeASentenceWants() {
    var machine = on()
    _ = machine.handle(.typed("remind me to call Alex", at: now))
    #expect(machine.handle(.submit(at: now)).isEmpty && machine.draft?.isPicking == true && machine.contents.items.isEmpty)
    _ = machine.handle(.submit(at: now))
    #expect(machine.contents.items.map(\.title) == ["Call Alex"] && machine.contents.items[0].kind == .reminder)
}

@Test func aProjectAloneIsNothingToKeep() {
    var machine = on()
    _ = machine.handle(.file(nil, under: "ACME", at: now))
    #expect(machine.handle(.submit(at: now)).isEmpty)
    _ = machine.handle(.typed("Fix deploy", at: now))
    #expect(machine.draft?.reading == LaterReading(kind: .idea, title: "Fix deploy", project: "ACME"))
    _ = machine.handle(.typed("", at: now))
    _ = machine.handle(.file(nil, under: nil, at: now))
    #expect(machine.draft == nil)
}

@Test func severalThingsAreKeptOneByOne() {
    let answer = LaterAnswer(reading: LaterReading(kind: .idea, title: "Errands"),
                             parts: LaterSentence.parts(["call Alex tomorrow at 9", "buy milk on friday", "an idea: a dark theme for the site"],
                                                        of: errands, LaterContext(), now: now))
    var machine = on([item("1")])
    _ = machine.handle(.typed(errands, at: now))
    let id = machine.draft!.id
    _ = machine.handle(.understood(id, text: errands, answer, at: now))
    #expect(machine.draft?.parts.count == 3)
    var whole = machine
    _ = machine.handle(.submit(at: now))
    #expect(machine.contents.items.map(\.title) == ["1", "Call Alex", "Buy milk", "A dark theme for the site"])

    // Taken back to one, it stays one while more is typed.
    _ = whole.handle(.keepWhole(at: now))
    _ = whole.handle(.typed(errands + " too", at: now))
    _ = whole.handle(.understood(id, text: errands + " too", answer, at: now))
    _ = whole.handle(.submit(at: now))
    #expect(whole.contents.items.count == 2)

    // Kept before the model answered, it's split once it has.
    machine = on([item("1")])
    #expect(machine.handle(.add(errands, analyze(errands).reading, at: now)).contains { if case .understand = $0 { true } else { false } })
    _ = machine.handle(.understood(machine.contents.items[1].id, text: errands, answer, at: now))
    #expect(machine.contents.items.map(\.title) == ["1", "Call Alex", "Buy milk", "A dark theme for the site"])
}

@Test func severalThingsGoUnderTheProjectChosenForThem() {
    let parts = [LaterPart(text: "call Alex tomorrow at 9", reading: read("call Alex tomorrow at 9")),
                 LaterPart(text: "#Home buy milk on friday", reading: read("#Home buy milk on friday"))]
    let split = LaterAnswer(reading: read(errands), parts: parts), offer = LaterAnswer(reading: read(errands), requests: parts)
    var machine = on()
    _ = machine.handle(.typed(errands, at: now))
    let id = machine.draft!.id
    var offered = machine, saved = machine

    _ = machine.handle(.file(nil, under: "ACME", at: now))
    _ = machine.handle(.understood(id, text: errands, split, at: now))
    _ = machine.handle(.submit(at: now))
    #expect(machine.contents.items.map(\.project) == ["ACME", "Home"])

    _ = offered.handle(.understood(id, text: errands, offer, at: now))
    _ = offered.handle(.file(nil, under: "ACME", at: now))
    _ = offered.handle(.acceptRequests)
    _ = offered.handle(.submit(at: now))
    #expect(offered.contents.items.map(\.project) == ["ACME", "Home"])

    // Filed in the list before the answer came.
    _ = saved.handle(.submit(at: now))
    _ = saved.handle(.file(id, under: "ACME", at: now))
    _ = saved.handle(.understood(id, text: errands, split, at: now))
    #expect(saved.contents.items.map(\.project) == ["ACME", "Home"])
}

@Test func withoutAppleIntelligenceNothingIsAsked() {
    var machine = on()
    var configuration = LaterConfiguration()
    configuration.appleIntelligence = false
    _ = machine.handle(.configure(active: true, configuration, at: now))
    #expect(machine.handle(.typed(errands, at: now)).isEmpty && machine.draft?.isWaiting == false)
}

@Test func aProjectIsKnownOnceSomethingIsFiledUnderIt() {
    var machine = on()
    _ = machine.handle(.typed("#ACME fix deploy", at: now))
    #expect(machine.contents.projects.isEmpty)
    _ = machine.handle(.submit(at: now))
    #expect(machine.contents.projects == ["ACME"])
    _ = machine.handle(.typed("acme check logs", at: now))
    #expect(machine.draft?.reading == LaterReading(kind: .idea, title: "Check logs", project: "ACME"))
    // Forgetting a mistyped one leaves what's filed under it.
    _ = machine.handle(.forgetProject("ACME"))
    #expect(machine.contents.projects.isEmpty && machine.contents.items[0].project == "ACME")
}

@Test func takingAwayATimeKeepsItsWordsForTheRestOfTheSentence() {
    var machine = on()
    _ = machine.handle(.typed("tom", at: now))
    _ = machine.handle(.choose(machine.draft!.id, nil, at: now))
    #expect(machine.draft!.reading.kind == .idea && machine.draft!.spans.isEmpty)
    _ = machine.handle(.typed("tom asked about the build", at: now))
    #expect(machine.draft!.reading.title == "tom asked about the build")
    _ = machine.handle(.typed("", at: now))
    _ = machine.handle(.typed("tom 9 invoice", at: now))
    #expect(machine.draft!.reading.kind == .reminder)
}

@Test func editingATitleLeavesItsTimerCounting() {
    let started = now.addingTimeInterval(-600)
    var machine = on([item("1", .timer, .after(3600), at: started), item("2")])
    _ = machine.handle(.beginEdit("1", at: now))
    _ = machine.handle(.edit(LaterStateMachine.Edit(id: "1", title: "Pasta", kind: .timer, project: "Home")))
    _ = machine.handle(.cancelEdit)
    #expect(machine.contents.items[0].title == "1")

    // Opening another row, or closing the popup, keeps the change.
    _ = machine.handle(.beginEdit("1", at: now))
    _ = machine.handle(.edit(LaterStateMachine.Edit(id: "1", title: "Pasta", kind: .timer, project: "Home")))
    #expect(machine.handle(.beginEdit("2", at: now)).first == .save(machine.contents))
    let pasta = machine.contents.items[0]
    #expect(pasta.title == "Pasta" && pasta.project == "Home" && machine.contents.projects == ["Home"])
    #expect(pasta.started == started && pasta.due == started.addingTimeInterval(3600))

    _ = machine.handle(.edit(LaterStateMachine.Edit(id: "2", title: "2", when: .some(.after(900)), kind: .timer)))
    _ = machine.handle(.popupClosed(at: now))
    #expect(machine.edit == nil && machine.contents.items[1].due == now.addingTimeInterval(900) && machine.contents.items[1].kind == .timer)
}

@Test func aPausedTimerKeepsItsTimeLeft() {
    var machine = on([item("1", .timer, .after(1200))])
    let pause = now.addingTimeInterval(300), resume = now.addingTimeInterval(5000)
    #expect(machine.handle(.togglePause("1", at: pause)) == [.save(machine.contents), .setAlarm(nil)])
    #expect(LaterStateMachine.nextTimer(machine.contents.items) == nil)
    #expect(machine.contents.items[0].when(at: resume) == .after(900))
    #expect(machine.handle(.alarm(at: resume)) == [.setAlarm(nil)])
    #expect(machine.handle(.togglePause("1", at: resume)) == [.save(machine.contents), .setAlarm(resume.addingTimeInterval(900))])
    #expect(machine.contents.items[0].remaining(at: resume) == 0.75)
}

@Test func whatComesDueRingsOnceUntilItGetsAnotherTime() {
    var machine = on([item("1", .reminder, .after(600)), item("2", .timer, .after(1200))])
    let due = now.addingTimeInterval(600), next = LaterStateMachine.Effect.setAlarm(now.addingTimeInterval(1200))
    #expect(machine.handle(.alarm(at: due)) == [.save(machine.contents), next, .ring])
    #expect(machine.contents.items.map(\.rang) == [true, false])
    #expect(machine.handle(.alarm(at: due)) == [next])
    #expect(machine.handle(.snooze("1", at: due)) == [.save(machine.contents), next])
    #expect(!machine.contents.items[0].rang && machine.contents.items[0].due == now.addingTimeInterval(1500))
}

@Test func whatCameDueWhileStableBarWasClosedRingsOnceItsRead() {
    var machine = LaterStateMachine()
    _ = machine.handle(.configure(active: true, LaterConfiguration(), at: now))
    let contents = LaterContents(items: [item("1", .reminder, .after(60), at: now.addingTimeInterval(-3600))])
    #expect(machine.handle(.loaded(contents, at: now)).last == .ring)
}

@Test func doneComesBackInItsPlaceUntilThePopupCloses() {
    var machine = on([item("1"), item("2"), item("3")])
    _ = machine.handle(.done("2", at: now))
    #expect(machine.contents.items.map(\.id) == ["1", "3"])
    _ = machine.handle(.undo(at: now))
    #expect(machine.contents.items.map(\.id) == ["1", "2", "3"])
    _ = machine.handle(.done("2", at: now))
    _ = machine.handle(.popupClosed(at: now))
    #expect(machine.handle(.undo(at: now)).isEmpty && machine.contents.items.count == 2)
}

private func repeating(_ id: String, _ when: LaterReading.When, _ repeats: LaterRepeat, at date: Date = now) -> LaterItem {
    LaterItem(id: id, text: id, reading: LaterReading(kind: repeats.unit == .second ? .timer : .reminder, title: id, when: when, repeats: repeats), at: date)
}

private let day = 86400.0

@Test func whatRepeatsComesBackOnceItsDone() {
    let first = now.addingTimeInterval(600)
    var machine = on([repeating("1", .at(first), LaterRepeat(unit: .day)), repeating("2", .after(2700), LaterRepeat(every: 2700, unit: .second))])
    _ = machine.handle(.alarm(at: first))
    // Putting it off leaves its times alone.
    _ = machine.handle(.snooze("1", at: first))
    #expect(machine.contents.items[0].due == first.addingTimeInterval(900))
    _ = machine.handle(.done("1", at: first.addingTimeInterval(60)))
    #expect(machine.contents.items[0].due == first.addingTimeInterval(day) && !machine.contents.items[0].rang)
    // A timer starts over from when it's done.
    _ = machine.handle(.done("2", at: now.addingTimeInterval(5000)))
    #expect(machine.contents.items[1].due == now.addingTimeInterval(7700) && machine.contents.items[1].remaining(at: now.addingTimeInterval(5000)) == 1)
    #expect(machine.contents.history.map(\.item.id) == ["1", "2"])
    // Undo takes back the one time.
    _ = machine.handle(.undo(at: now.addingTimeInterval(5000)))
    #expect(machine.contents.items.map(\.id) == ["1", "2"] && machine.contents.history.count == 1)

    // Ending it counts as nothing more done, and Undo takes back both.
    let before = machine.contents
    _ = machine.handle(.done("2", at: now.addingTimeInterval(5000)))
    _ = machine.handle(.stopRepeating("2", at: now.addingTimeInterval(5010)))
    #expect(machine.contents.items.map(\.id) == ["1"] && machine.contents.history.map(\.item.id) == ["1", "2"])
    _ = machine.handle(.undo(at: now.addingTimeInterval(5020)))
    #expect(machine.contents == before)
}

@Test func aMissedRepeatRingsAgainAtItsNextTime() {
    let first = now.addingTimeInterval(600)
    var machine = on([repeating("1", .at(first), LaterRepeat(unit: .day))])
    #expect(machine.handle(.alarm(at: first)).suffix(2) == [.setAlarm(first.addingTimeInterval(day)), .ring])
    // The Mac slept for three days: it rings once, for the last time it missed.
    #expect(machine.handle(.alarm(at: first.addingTimeInterval(3 * day + 60))).last == .ring)
    #expect(machine.contents.items.count == 1 && machine.contents.items[0].due == first.addingTimeInterval(3 * day))
}

@Test func movingARepeatMovesItsNextTimes() {
    var machine = on([repeating("1", .at(december(25, 16)), LaterRepeat(unit: .week))])
    _ = machine.handle(.choose("1", .at(december(28, 10)), at: now))
    _ = machine.handle(.done("1", at: december(28, 10, 5)))
    #expect(machine.contents.items[0].due == january(4, 10))
}

@Test func aRepeatChosenInThePickerStartsOnADayThatFits() {
    var machine = on()
    _ = machine.handle(.typed("standup sat 9", at: now))
    _ = machine.handle(.repeat(.onWeekdays, at: now))
    #expect(machine.draft?.reading.when == .at(december(28, 9)))
    // Typing more keeps it, and a timer can't have it.
    _ = machine.handle(.typed("standup with the team sat 9", at: now))
    #expect(machine.draft?.reading.repeats == .onWeekdays)
    _ = machine.handle(.pick(.timer, at: now))
    #expect(machine.draft?.reading.repeats == nil && machine.draft?.reading.kind == .timer)
}

@Test func historyClearsItselfAfterItsDays() {
    let old = LaterDone(item: item("1"), date: now.addingTimeInterval(-29 * day)), recent = LaterDone(item: item("2"), date: now)
    var machine = on(history: [old, recent])
    #expect(machine.handle(.alarm(at: now)) == [.setAlarm(now.addingTimeInterval(day))])
    #expect(machine.handle(.alarm(at: now.addingTimeInterval(day))).first == .save(machine.contents))
    #expect(machine.contents.history == [recent])
    // Turned off, it forgets everything at once, and what's done next can still be undone.
    var configuration = LaterConfiguration()
    configuration.historyDays = 0
    #expect(machine.handle(.configure(active: true, configuration, at: now)).first == .save(machine.contents))
    _ = machine.handle(.add("Milk", LaterReading(kind: .idea, title: "Milk"), at: now))
    _ = machine.handle(.done(machine.contents.items[0].id, at: now))
    #expect(machine.contents.history.isEmpty && machine.contents.items.isEmpty)
    _ = machine.handle(.undo(at: now))
    #expect(machine.contents.items.map(\.title) == ["Milk"])
}

@Test func clearingHistoryCanBeUndoneUntilThePopupCloses() {
    let history = [LaterDone(item: item("1"), date: now), LaterDone(item: item("2"), date: now)]
    var machine = on(history: history)
    _ = machine.handle(.clearHistory(at: now))
    #expect(machine.contents.history.isEmpty)
    _ = machine.handle(.undo(at: now))
    #expect(machine.contents.history == history)
    _ = machine.handle(.clearHistory(at: now))
    _ = machine.handle(.popupClosed(at: now))
    #expect(machine.handle(.undo(at: now)).isEmpty && machine.contents.history.isEmpty)
}

@Test func whatsKeptAgainFromHistoryDoesntRingAtOnce() {
    let started = now.addingTimeInterval(-7200)
    let timer = LaterDone(item: item("1", .timer, .after(1500), at: started), date: now), missed = LaterDone(item: item("2", .reminder, .after(60), at: started), date: now)
    var machine = on(history: [timer, missed])
    _ = machine.handle(.restore(timer, at: now))
    #expect(machine.contents.items[0].due == now.addingTimeInterval(1500) && machine.contents.history == [missed])
    #expect(!machine.handle(.restore(missed, at: now.addingTimeInterval(1))).contains(.ring))
    #expect(machine.contents.items[1].due == nil && machine.contents.items[1].kind == .idea)

    // One time of something that still repeats comes back alone.
    machine = on([repeating("3", .at(december(24, 9)), LaterRepeat(unit: .day))])
    _ = machine.handle(.done("3", at: now))
    _ = machine.handle(.restore(machine.contents.history[0], at: now))
    #expect(machine.contents.items.map(\.repeats) == [LaterRepeat(unit: .day), nil])
}

@Test func takingTheWidgetOffTheBarStopsTheAlarmAndKeepsTheItems() {
    var machine = on([item("1", .reminder, .after(600))])
    #expect(machine.handle(.configure(active: false, LaterConfiguration(), at: now)) == [.setAlarm(nil)])
    #expect(machine.handle(.alarm(at: now.addingTimeInterval(600))).isEmpty)
    #expect(machine.handle(.configure(active: true, LaterConfiguration(), at: now.addingTimeInterval(700))).last == .ring)
}

@Test func whatsKeptIsReadBackAndPrivate() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = LaterFile(configuration: URL(filePath: "/tmp/config.json"), root: root)
    #expect(try file.load() == LaterContents())
    let date = Date(timeIntervalSince1970: 1000)
    var timer = item("1", .timer, .after(600), at: date)
    timer.pausedAt = date.addingTimeInterval(60)
    timer.project = "ACME"
    let contents = LaterContents(items: [timer, repeating("2", .after(60), .onWeekdays, at: date)], history: [LaterDone(item: item("3", at: date), date: date)],
                                 projects: ["ACME"])
    try file.save(contents)
    #expect(try file.load() == contents)
    #expect(try FileManager.default.attributesOfItem(atPath: file.url.path)[.posixPermissions] as? Int == 0o600)
}

@Test @MainActor func escapeGoesBackInsideThePopupBeforeClosingIt() throws {
    let panel = PopupPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    var closed = false, editing = true
    panel.onEscape = { closed = true }
    panel.navigation.cancel = {
        defer { editing = false }
        return editing
    }
    let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                                               context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
    panel.sendEvent(escape)
    #expect(!editing && !closed)
    panel.sendEvent(escape)
    #expect(closed)
}

// MARK: Requests

/// Something kept, as `text` reads.
private func kept(_ text: String, id: String, at date: Date = now) -> LaterItem {
    LaterItem(id: id, text: text, reading: LaterSentence.analyze(text, LaterContext(projects: ["ACME"]), now: date).reading, at: date)
}

private let keptItems = [
    kept("16:30 call Alex ACME", id: "call"), kept("tomorrow at 9 send the invoice", id: "invoice"), kept("pasta 12m", id: "pasta"),
    kept("idea: migrate the app to Rust", id: "rust"), kept("every friday 16h timesheet", id: "timesheet"),
]
private let keptDone = [
    LaterDone(item: kept("review the pricing page ACME", id: "pricing"), date: now.addingTimeInterval(-7 * day)),
    LaterDone(item: kept("order coffee", id: "coffee"), date: now.addingTimeInterval(-3600)),
]

/// What `text` asks of what `machine` keeps.
private func request(_ text: String, _ machine: LaterStateMachine) -> LaterRequest? {
    LaterSentence.request(in: text, LaterContext(), now: now)?.matching(machine.contents, now: now)
}

private func ask(_ text: String) -> LaterRequest? {
    LaterSentence.request(in: text, LaterContext(), now: now)?.matching(LaterContents(items: keptItems, history: keptDone), now: now)
}

@Test(arguments: [
    ("push the call to friday 15h", LaterRequest.Action.move(.at(december(25, 15)), saysTime: true), ["call"]),
    ("move the Alex call to 5", .move(.at(december(23, 17)), saysTime: true), ["call"]),
    ("décale l'appel à demain", .move(.at(december(24, 9)), saysTime: false), []),
    ("décale la timesheet à lundi matin", .move(.at(december(28, 9)), saysTime: true), ["timesheet"]),
    ("snooze the call in 2 hours", .move(.after(7200), saysTime: true), ["call"]),
    ("push the call back 30 minutes", .postpone(1800), ["call"]),
    ("push the call by 1h30", .postpone(5400), ["call"]),
    ("add 5 min to the pasta timer", .postpone(300), ["pasta"]),
    ("ajoute 5 min au minuteur", .postpone(300), ["pasta"]),
    // What's due before it, but nothing that repeats.
    ("push everything to tomorrow", .move(.at(december(24, 9)), saysTime: false), ["call"]),
    ("move all my reminders to monday", .move(.at(december(28, 9)), saysTime: false), ["call", "invoice"]),
    ("done with the invoice", .finish, ["invoice"]),
    ("the invoice is done", .finish, ["invoice"]),
    ("mark invoice as done", .finish, ["invoice"]),
    ("cancel the timer", .remove, ["pasta"]),
    ("forget about the rust idea", .remove, ["rust"]),
    ("pause the timer", .pause, ["pasta"]),
    ("mets le minuteur en pause", .pause, ["pasta"]),
    ("resume the pasta", .resume, []),
    ("find pricing", .find, ["pricing"]),
    ("what was that idea about rust?", .find, ["rust"]),
    ("when is the invoice", .find, ["invoice"]),
    ("what did I do for ACME", .recall(nil), ["pricing"]),
])
func aSentenceCanAskAboutWhatsKept(text: String, action: LaterRequest.Action, ids: [String]) {
    let request = ask(text)
    #expect(request?.action == action && request?.ids.map { $0.split(separator: "-")[0] } == ids.map { $0[...] }, "\(text): \(String(describing: request))")
}

@Test func theKindItNamesLeavesOutOthersWithItsName() {
    func ids(_ text: String, _ items: [LaterItem]) -> [String]? {
        LaterSentence.request(in: text, LaterContext(), now: now)?.matching(LaterContents(items: items), now: now).ids
    }
    let items = [kept("pasta 12m", id: "timer"), kept("idea: pasta", id: "idea"), kept("idea: timer widget", id: "widget")]
    #expect(ids("cancel the pasta timer", items) == ["timer"])
    #expect(ids("forget the pasta idea", items) == ["idea"])
    #expect(ids("cancel the pasta", items) == ["timer", "idea"])
    // Its name says timer, though it isn't one.
    #expect(ids("done with the timer widget", items) == ["widget"])
}

@Test func whatWasDoneIsFoundByItsDates() {
    let midnight = LaterContents(history: [LaterDone(item: kept("order coffee", id: "coffee"), date: calendar.startOfDay(for: now))])
    #expect(LaterSentence.request(in: "done yesterday", LaterContext(), now: now)?.matching(midnight, now: now).ids == [])
    #expect(LaterSentence.request(in: "done today", LaterContext(), now: now)?.matching(midnight, now: now).ids.count == 1)
    #expect(ask("what did I do last week")?.ids == [keptDone[0].id])
    #expect(ask("done today")?.ids == [keptDone[1].id])
    #expect(ask("qu'est-ce que j'ai fait aujourd'hui")?.ids == [keptDone[1].id])
    #expect(ask("what did I finish yesterday")?.ids == [])
}

@Test(arguments: [
    "cancel the subscription on friday", "move the server to Hetzner tomorrow at 10", "add 10 minutes of warmup to workout", "find a plumber",
    "finish the landing page", "call Alex about the invoice", "idea: cancel the invoice", "recap for the client", "move faster",
])
func somethingToDoAsksNothing(text: String) {
    #expect(ask(text)?.ids.isEmpty != false, "\(text)")
}

@Test func aChangeIsShownThenMadeAndUndone() {
    var machine = on(keptItems, history: keptDone)
    #expect(machine.handle(.typed("push the call to friday", at: now)).isEmpty && machine.draft?.found?.ids == ["call"])
    #expect(machine.contents.items == keptItems)
    _ = machine.handle(.submit(at: now))
    // It keeps the time it had.
    #expect(machine.contents.items[0].due == Calendar.autoupdatingCurrent.date(bySettingHour: 16, minute: 30, second: 0, of: december(25, 12)))
    #expect(machine.draft == nil)
    _ = machine.handle(.undo(at: now))
    #expect(machine.contents.items == keptItems)

    // × keeps the sentence instead.
    _ = machine.handle(.typed("cancel the pasta", at: now))
    _ = machine.handle(.keepWhole(at: now))
    _ = machine.handle(.submit(at: now))
    #expect(machine.contents.items.last?.title == "cancel the pasta" && machine.contents.items.count == 6)

    // Done with one that repeats is done with this time, and cancelling it ends it.
    _ = machine.handle(.typed("done with the timesheet", at: now))
    _ = machine.handle(.submit(at: now))
    #expect(machine.contents.items[4].due == january(1, 16))
    _ = machine.handle(.typed("cancel the timesheet", at: now))
    _ = machine.handle(.submit(at: now))
    #expect(!machine.contents.items.contains { $0.id == "timesheet" })

    // Once it's paused in the list, Return doesn't start it again.
    _ = machine.handle(.typed("pause the timer", at: now))
    _ = machine.handle(.togglePause("pasta", at: now))
    #expect(machine.draft == nil && machine.contents.items.contains { $0.pausedAt == now })
}

@Test func aRequestLeavesOutWhatLosesItsTime() {
    var machine = on(keptItems)
    _ = machine.handle(.typed("add 5 min to the pasta timer", at: now))
    #expect(machine.draft?.found?.ids == ["pasta"])
    _ = machine.handle(.beginEdit("pasta", at: now))
    _ = machine.handle(.edit(LaterStateMachine.Edit(id: "pasta", title: "Pasta", when: .some(nil), kind: .idea)))
    _ = machine.handle(.commitEdit(at: now))
    #expect(machine.draft == nil)
}

@Test func theCommandPaletteLeavesTheFieldAlone() {
    var machine = on(keptItems, history: keptDone)
    _ = machine.handle(.typed("a dark theme", at: now))
    _ = machine.handle(.apply(ask("done with the invoice")!, at: now))
    #expect(machine.draft?.text == "a dark theme" && machine.contents.history.last?.item.id == "invoice")
    // What a search finds takes the field only until the popup closes.
    _ = machine.handle(.search("what did I do", at: now))
    #expect(machine.draft?.found?.ids.count == 3)
    _ = machine.handle(.popupClosed(at: now))
    #expect(machine.draft?.text == "a dark theme")
}

@Test func theModelIsAskedOnlyWhenNoWordsMatch() {
    let text = "done with the bill", titles = ["Call Alex", "Send the invoice", "Pasta", "Migrate the app to Rust", "Timesheet"]
    var machine = on(keptItems)
    let asked = machine.handle(.typed(text, at: now)), id = machine.draft!.id
    #expect(asked == [.matchDraft(id: id, text: text, phrase: "the bill", titles: titles)])
    // Return waits to know, since keeping it would be wrong.
    #expect(machine.handle(.submit(at: now)).isEmpty && machine.contents.items == keptItems)
    var other = machine
    _ = machine.handle(.matched(id, text: text, title: "Send the invoice", at: now))
    #expect(machine.draft?.found?.ids == ["invoice"] && machine.contents.items == keptItems)
    _ = machine.handle(.submit(at: now))
    #expect(machine.contents.history.map(\.item.id) == ["invoice"])
    // It's none of them, so it's kept.
    _ = other.handle(.matched(id, text: text, title: nil, at: now))
    #expect(other.contents.items.count == 6 && other.draft == nil)
}

@Test func whatsFoundIsCopiedByProject() {
    var machine = on(keptItems, history: keptDone)
    _ = machine.handle(.typed("what did I do", at: now))
    #expect(machine.handle(.submit(at: now)) == [.copy("ACME\n- Review the pricing page\n\n- order coffee")])
    // It's no note, so it goes with the popup.
    _ = machine.handle(.popupClosed(at: now))
    #expect(machine.draft == nil && machine.contents.items == keptItems)
}

@Test func aMessageBecomesWhatItAsks() {
    let text = "Hey, could you send Marie the invoice by Thursday 2pm? And whenever you get a chance, please add Tom to the staging repo. Thanks!"
    #expect(LaterSentence.mayAsk(text) && !LaterSentence.mayAsk("could you send the invoice"))
    let requests = LaterSentence.requests([
        ("Send Marie the invoice", "could you send Marie the invoice by Thursday 2pm", "thursday at 14:00"),
        ("Add Tom to the staging repo", "please add Tom to the staging repo", ""),
        // Not the message's words, and the same again.
        ("Buy a new laptop", "order hardware next month", ""),
        ("Send Marie the invoice", "send Marie the invoice", ""),
    ], in: text, under: "ACME", LaterContext(), now: now, calendar: calendar)
    #expect(requests.map(\.reading) == [
        LaterReading(kind: .reminder, title: "Send Marie the invoice", when: .at(december(24, 14)), project: "ACME"),
        LaterReading(kind: .idea, title: "Add Tom to the staging repo", project: "ACME"),
    ])

    // The message is kept whole unless they're accepted.
    var machine = on()
    _ = machine.handle(.typed(text, at: now))
    _ = machine.handle(.understood(machine.draft!.id, text: text, LaterAnswer(reading: machine.draft!.reading, requests: requests), at: now))
    var whole = machine
    _ = whole.handle(.submit(at: now))
    #expect(whole.contents.items.map(\.text) == [text])
    _ = machine.handle(.acceptRequests)
    _ = machine.handle(.submit(at: now))
    #expect(machine.contents.items.map(\.title) == ["Send Marie the invoice", "Add Tom to the staging repo"])
}

// MARK: Command palette

private func palette(_ query: String, later: Bool = true, agents: [String] = [], kept: LaterContents = LaterContents()) -> CommandPaletteStateMachine {
    var command = PaletteCommand(id: CommandPaletteStateMachine.laterID, title: "Save for Later", kind: .stableBar)
    command.isFallback = true
    var machine = CommandPaletteStateMachine()
    _ = machine.handle(.open(.everything))
    _ = machine.handle(.laterContext(LaterContext(agentProjects: agents), kept))
    _ = machine.handle(.commandsLoaded([PaletteCommand(id: "app:timer", title: "Timer", kind: .app)] + (later ? [command] : []), finished: true))
    _ = machine.handle(.queryChanged(query))
    return machine
}

@Test func thePalettePinsShorthandAndReturnKeepsIt() {
    var machine = palette("2hr")
    let reading = LaterReading(kind: .timer, title: "Timer", when: .after(7200))
    #expect(machine.answer?.later == .keep(reading) && machine.selection == 0)
    #expect(machine.handle(.submitPasting) == [.hide, .saveForLater("2hr", reading)])
    // It isn't a value `=` could copy again.
    #expect(machine.history.isEmpty)

    guard case let .keep(deploy) = palette("dem 14h ACME deploy", agents: ["acme-website"]).answer?.later else {
        Issue.record("The deploy isn't pinned.")
        return
    }
    #expect(deploy.project == "ACME")
    #expect(palette("timer").answer == nil)
    #expect(palette("2hr", later: false).answer == nil)
}

@Test func thePaletteChangesWhatsKept() {
    let contents = LaterContents(items: keptItems, history: keptDone)
    var machine = palette("cancel the pasta timer", kept: contents)
    #expect(machine.answer?.value == "Pasta" && machine.answer?.detail == "Remove")
    let effects = machine.handle(.submit)
    guard case let .askLater(text, request) = effects.last else {
        Issue.record("Return does something else: \(effects)")
        return
    }
    #expect(text == "cancel the pasta timer" && request.ids == ["pasta"])
    // Nothing kept matches, so it's a search like any other.
    #expect(palette("cancel the gym", kept: contents).answer == nil)
}
