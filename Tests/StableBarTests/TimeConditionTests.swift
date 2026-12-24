import Foundation
import Testing
@testable import StableBar

@Suite struct TimeConditionTests {
    private func condition(_ from: String, _ to: String) throws -> TimeCondition {
        try JSONDecoder().decode(TimeCondition.self, from: Data(#"{"from":"\#(from)","to":"\#(to)"}"#.utf8))
    }

    private func clock(_ hour: Int, _ minute: Int = 0) -> DayClock {
        var sun = SunTimes()
        (sun.sunrise, sun.sunset) = (8 * 60, 17 * 60)
        return DayClock(minute: hour * 60 + minute, sun: sun)
    }

    private func date(_ text: String, _ zone: String) -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: zone)
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.date(from: text)!
    }

    @Test func aRangeStartsAtFromAndEndsBeforeTo() throws {
        let day = try condition("9:00", "17:30")
        #expect(![clock(8, 59), clock(17, 30), clock(0)].contains(where: day.contains))
        #expect([clock(9), clock(17, 29)].allSatisfy(day.contains))
        let night = try condition("22:00", "06:00")
        #expect([clock(22), clock(23, 59), clock(0), clock(5, 59)].allSatisfy(night.contains))
        #expect(![clock(6), clock(21, 59)].contains(where: night.contains))
    }

    @Test func aRangeFollowsTheSun() throws {
        let dark = try condition("sunset", "sunrise")
        #expect([clock(17), clock(3), clock(7, 59)].allSatisfy(dark.contains))
        #expect(!dark.contains(clock(8)))
        let golden = try condition("sunset-1:30", "sunset+0:15")
        #expect(!golden.contains(clock(15, 29)))
        #expect([clock(15, 30), clock(17, 14)].allSatisfy(golden.contains))
        #expect(!golden.contains(clock(17, 15)))
        #expect(try condition("sunrise-10:00", "sunrise").contains(clock(22)), "an offset can reach past midnight")
    }

    @Test(arguments: ["24:00", "9", "9:5", "12:60", "sunset-", "sunset1:00", "sunset-1", "noon", "", "-1:00", "@token.night"])
    func otherTimesAreRefused(_ text: String) {
        #expect(throws: DecodingError.self) { try condition(text, "10:00") }
        #expect(throws: DecodingError.self) { try condition("10:00", text) }
    }

    @Test func aRangeNeedsTwoTimesAndKeepsHowTheyAreWritten() throws {
        for (from, to) in [("9:00", "9:00"), ("9:00", "09:00"), ("sunset", "sunset+0:00"), ("sunset-1:00", "sunset+23:00"), ("sunrise+12:00", "sunrise-12:00")] {
            #expect(throws: DecodingError.self, "\(from) to \(to)") { try condition(from, to) }
        }
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(TimeCondition.self, from: Data(#"{"from":"9:00"}"#.utf8)) }
        let written = try JSONEncoder().encode(condition("9:05", "sunset-01:30"))
        #expect(try JSONDecoder().decode([String: String].self, from: written) == ["from": "9:05", "to": "sunset-01:30"])
    }

    @Test func theSunFollowsTheTimeZonesCity() {
        func near(_ zone: String, _ day: String, _ sunrise: Int, _ sunset: Int) -> Bool {
            let sun = DayClock(at: date("\(day) 12:00", zone), in: TimeZone(identifier: zone)!).sun
            return abs(sun.sunrise - sunrise) <= 5 && abs(sun.sunset - sunset) <= 5
        }
        #expect(near("Europe/Zurich", "2026-12-21", 8 * 60 + 11, 16 * 60 + 38))
        #expect(near("Europe/Zurich", "2026-06-21", 5 * 60 + 29, 21 * 60 + 26))
        #expect(near("Australia/Sydney", "2026-12-21", 5 * 60 + 41, 20 * 60 + 5))
        #expect(near("Asia/Calcutta", "2026-03-20", 5 * 60 + 41, 17 * 60 + 47), "macOS's older name for Asia/Kolkata")
        #expect(DayClock(at: Date(), in: TimeZone(identifier: "GMT")!).sun == SunTimes())
    }

    @Test func polarDaysAndNightsKeepBothSunriseAndSunset() {
        for day in ["2026-06-21", "2026-12-21"] {
            let sun = DayClock(at: date("\(day) 12:00", "Arctic/Longyearbyen"), in: TimeZone(identifier: "Arctic/Longyearbyen")!).sun
            #expect((0..<1440).contains(sun.sunrise) && (0..<1440).contains(sun.sunset) && sun.sunrise != sun.sunset)
        }
    }

    @Test func theClockReadsTheTimeOfItsZone() {
        let zone = TimeZone(identifier: "Asia/Kolkata")!
        #expect(DayClock(at: date("2026-12-21 00:00", "Asia/Kolkata"), in: zone).minute == 0)
        #expect(DayClock(at: date("2026-12-21 23:59", "Asia/Kolkata"), in: zone).minute == 23 * 60 + 59)
        #expect(DayClock(at: Date(timeIntervalSinceReferenceDate: -1), in: TimeZone(identifier: "GMT")!).minute == 23 * 60 + 59)
    }

    @Test func theNextChangeIsTheNearestMomentOfTodayOrTomorrow() throws {
        let zurich = TimeZone(identifier: "Europe/Zurich")!
        let conditions = [try condition("9:00", "17:00"), try condition("22:00", "23:00")]
        func next(_ text: String) -> Date? { TimeCondition.nextChange(of: conditions, after: date(text, "Europe/Zurich"), in: zurich) }
        #expect(next("2026-12-21 12:00") == date("2026-12-21 17:00", "Europe/Zurich"))
        #expect(next("2026-12-21 17:00") == date("2026-12-21 22:00", "Europe/Zurich"))
        #expect(next("2026-12-31 23:30") == date("2027-01-01 09:00", "Europe/Zurich"))
        #expect(TimeCondition.nextChange(of: [], after: Date()) == nil)
        let sun = [try condition("sunset+4:00", "sunset+5:00")]
        #expect(TimeCondition.nextChange(of: sun, after: date("2026-12-21 23:00", "Europe/Zurich"), in: zurich) == date("2026-12-22 00:00", "Europe/Zurich"),
                "the sun's times are another day's from midnight")
    }

    /// Follows the changes the watch would wait for, and checks that a condition never starts or stops matching between them.
    @Test(arguments: [("Europe/Zurich", "2026-10-24 12:00"), ("Europe/Zurich", "2026-03-28 12:00"), ("Australia/Sydney", "2026-10-03 12:00"),
                      ("Australia/Sydney", "2027-04-03 12:00"), ("Europe/Zurich", "2027-01-09 12:00"), ("Europe/Zurich", "2026-12-31 12:00")])
    func nothingChangesBetweenTheMomentsTheWatchWaitsFor(_ name: String, _ start: String) throws {
        let zone = TimeZone(identifier: name)!
        for condition in [try condition("2:15", "2:45"), try condition("2:30", "6:00"), try condition("sunset", "sunrise"),
                          try condition("sunrise-0:30", "sunrise+0:30"), try condition("sunset", "17:00"), try condition("0:00", "3:00")] {
            var moment = date(start, name)
            let end = moment.addingTimeInterval(3 * 86400)
            while moment < end {
                let next = try #require(TimeCondition.nextChange(of: [condition], after: moment, in: zone))
                try #require(next > moment)
                let matches = condition.contains(DayClock(at: moment, in: zone))
                for time in stride(from: moment.addingTimeInterval(60), to: next, by: 60)
                where condition.contains(DayClock(at: time, in: zone)) != matches {
                    Issue.record("\(condition.from.text) to \(condition.to.text) changes at \(time), before \(next)")
                    return
                }
                moment = next
            }
        }
    }

    @Test @MainActor func newConditionsAreCheckedAtOnce() async throws {
        var changes = 0
        let watch = DayClockWatch { changes += 1 }
        defer { watch.watch([]) }
        let conditions = [try condition("9:00", "17:00")]
        watch.watch(conditions)
        #expect(changes == 0, "after the reload that brought them")
        try await awaitCondition { changes == 1 }
        watch.watch(conditions)
        watch.watch([])
        await Task.yield()
        #expect(changes == 1)
    }

    @Test @MainActor func settingsWritesBothEndsOfATimeAnotherFileSets() throws {
        let fixture = try ThemeGalleryFixture(#"{"includes":["shared.json"],"widgets":[]}"#)
        defer { fixture.close() }
        try fixture.write(#"{"profiles":[{"name":"Work","when":{"time":{"from":"9:00","to":"18:00"}},"configuration":{}}]}"#,
                          to: fixture.directory.appending(path: "shared.json"))
        let store = BarStore(configurationURL: fixture.url, themesDirectory: fixture.themes, customizationSaveDelay: .zero)
        defer { store.stop() }
        store.configurationStore.reloadConfiguration()
        let editor = ConfigurationEditor(store: store)
        func savedConditions() throws -> ConfigurationValue? {
            store.configurationStore.flushCustomization()
            return try #require(fixture.document()["profiles"]?.decoded([[String: ConfigurationValue]].self).first)["when"]
        }
        editor.setProfileCondition("Work", \.time, value: try condition("9:00", "17:00"), control: "time")
        #expect(editor.error == nil)
        #expect(try savedConditions() == .object(["time": .object(["from": .string("9:00"), "to": .string("17:00")])]))
        editor.setProfileCondition("Work", \.time, value: nil, control: "time")
        #expect(try savedConditions() == .object(["time": .null]))
    }

    @Test @MainActor func aThemesTimesAreWatchedOnTrialAndOnOneScreen() throws {
        func night(_ to: String) -> String {
            #"{"profiles":[{"name":"night","when":{"time":{"from":"0:00","to":"\#(to)"}},"configuration":{"bar":{"height":36}}}]}"#
        }
        let fixture = try ThemeGalleryFixture()
        defer { fixture.close() }
        let choice = try fixture.theme(night("0:01"))
        func times(_ store: BarStore) -> [String] { store.configurationStore.enabledProfiles.compactMap { $0.when?.time?.to.text } }

        let store = BarStore(configurationURL: fixture.url, themesDirectory: fixture.themes)
        defer { store.stop() }
        store.configurationStore.reloadConfiguration()
        #expect(times(store).isEmpty)
        try store.configurationStore.tryTheme(choice)
        #expect(times(store) == ["0:01"])
        store.configurationStore.endThemeTrial()
        #expect(times(store).isEmpty)

        try fixture.write(#"{"widgets":[],"screens":{"laptop":{"theme":{"id":"test-theme","version":"1"}}}}"#, to: fixture.url)
        store.configurationStore.reloadConfiguration()
        #expect(times(store) == ["0:01"])
        var reports = 0
        store.onConfigurationChange = { reports += 1 }
        try fixture.write(night("0:02"), to: choice.directory.appending(path: "config.json"))
        store.configurationStore.reloadConfiguration()
        #expect(times(store) == ["0:02"])
        #expect(reports == 1, "the bar looks the same, but another time is watched")
    }

    @Test func aProfileMatchesByTimeAndOnlyThatTimeReadsTheFilesAgain() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appending(path: "config.json")
        try Data(#"""
            {"bar":{"height":30},"profiles":[{"name":"night","when":{"time":{"from":"sunset","to":"sunrise"}},"configuration":{"bar":{"height":36}}}]}
            """#.utf8).write(to: root)
        var loader = ConfigurationLoader()
        #expect(try loader.load(root).bar.height == 30, "without a clock it's noon")
        let day = ConfigurationContext(clock: clock(10)), night = ConfigurationContext(clock: clock(20))
        #expect(try loader.load(root, context: day).bar.height == 30)
        #expect(!loader.profilesMayChange(from: day, to: ConfigurationContext(clock: clock(16, 59))))
        #expect(loader.profilesMayChange(from: day, to: night))
        #expect(try loader.load(root, context: night).bar.height == 36)
        #expect(loader.enabledProfiles.map(\.name) == ["night"])
    }

    @Test func settingsSaysTheTimeInWords() throws {
        let time = try condition("sunset-1:30", "22:00")
        #expect(time.from.title == "1:30 before sunset")
        #expect(time.to.title == "22:00")
        #expect(TimeCondition.choices.first?.from.title == "Sunset")
    }
}
