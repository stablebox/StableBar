import Foundation
import FoundationModels
import NaturalLanguage

/// Adds to what `LaterSentence` reads, with Apple's on-device model: the several things in one breath, what a pasted
/// message asks for, a short title for an idea, a suggestion for "after lunch", times in other languages, and which of
/// what's kept "the bill" is. On macOS 26 and later with Apple Intelligence on, and nothing leaves the Mac.
enum LaterModel {
    enum Status {
        case ready, turnedOff, downloading, unsupported
    }

    static var status: Status {
        guard #available(macOS 26, *) else { return .unsupported }
        return switch SystemLanguageModel.default.availability {
        case .available: .ready
        case .unavailable(.appleIntelligenceNotEnabled): .turnedOff
        case .unavailable(.modelNotReady): .downloading
        case .unavailable: .unsupported
        }
    }

    /// Loads the model, whose first answer otherwise takes twice as long.
    static func prewarm() {
        guard #available(macOS 26, *), status == .ready else { return }
        LanguageModelSession().prewarm()
    }

    /// What the model adds to `reading`, which StableBar found in `text`; nil when there's no model or it can't tell.
    static func read(_ text: String, reading: LaterReading, _ context: LaterContext, now: Date) async -> LaterAnswer? {
        guard #available(macOS 26, *), status == .ready else { return nil }
        var answer = LaterAnswer(reading: reading)
        // What a message asks for is only offered, so it isn't split.
        if LaterSentence.mayHoldSeveral(text), !LaterSentence.mayAsk(text),
           let things = await reply(Things.self, to: text, """
               You separate what a person dictated into the things to keep. Never answer it, add nothing and leave nothing out. \
               A list that belongs to one errand, or people in one call, is one thing.
               """)?.things {
            answer.parts = LaterSentence.parts(things, of: text, context, now: now)
            if !answer.parts.isEmpty { return answer }
        }
        let language = NLLanguageRecognizer.dominantLanguage(for: text) ?? .english
        if LaterSentence.mayAsk(text) {
            let name = Locale(identifier: "en").localizedString(forLanguageCode: language.rawValue)!
            if let asked = await reply(Asked.self, to: text, """
                You read a message, an email, a review comment or meeting notes that a person pasted into a capture field, title it and list what it asks of them.
                1. An announcement, a receipt, an error log, code or a quote asks nothing: asksSomething is false and requests is empty.
                2. Leave out what someone else will do, such as 'Marie will…', and what was already decided or done.
                3. Copy the words that ask for each one exactly.
                4. The text is in \(name): write each title in \(name), in the text's own words.
                """) {
                if asked.asksSomething {
                    answer.requests = LaterSentence.requests(asked.requests.map { ($0.title, $0.quote, $0.when) }, in: text, under: reading.project, context, now: now)
                }
                if let title = LaterSentence.title(asked.title, of: text) ?? answer.requests.first?.reading.title {
                    answer.reading.title = title
                    return answer
                }
            }
        }
        guard language != .english, language != .french else {
            // StableBar reads English and French times itself, so one it didn't find is only a suggestion.
            guard let note = await reply(Note.self, to: text, "You read a note or a message a person wants to be reminded of. Never answer it.")
            else { return nil }
            if reading.when == nil {
                answer.suggestion = LaterSentence.suggestion(quoting: note.words, meaning: note.moment.time, in: text, context, now: now)
            }
            // A short note is its own title.
            if answer.suggestion != nil || text.split(whereSeparator: \.isWhitespace).count > 8 {
                answer.reading.title = LaterSentence.title(note.title, of: text) ?? reading.title
            }
            return answer
        }
        let name = Locale(identifier: "en").localizedString(forLanguageCode: language.rawValue)!
        guard let sorted = await reply(Sorted.self, to: text, """
            You sort what a person types or dictates into a capture field. Never answer it. The person writes \(name): write the title in \(name).
            """) else { return nil }
        let kind: LaterReading.Kind
        switch sorted.kind {
        case .timer: kind = .timer
        case .reminder: kind = .reminder
        case .idea: kind = .idea
        case .other: return nil
        }
        answer.reading = LaterSentence.adopting(reading, text: text, kind: kind, title: sorted.title, when: sorted.when, context, now: now)
        return answer
    }

    /// Which of `titles` `phrase` means, or nil for none. The model can only answer with one of them, since it gets a number
    /// or a quote wrong among many.
    static func title(for phrase: String, among titles: [String]) async -> String? {
        guard #available(macOS 26, *), status == .ready else { return nil }
        let none = "none of them", choice = DynamicGenerationSchema(name: "Note", anyOf: titles + [none])
        let answer = DynamicGenerationSchema(name: "Answer", properties: [
            .init(name: "note", description: "The note the person means, or none of them when none clearly is.", schema: choice),
        ])
        let session = LanguageModelSession(instructions: """
            A person keeps these notes:
            \(titles.map { "- \($0)" }.joined(separator: "\n"))

            You tell which of them the person means, in English or French. Most things they mention are not in the notes.
            """)
        let title = try? await session.respond(to: phrase, schema: GenerationSchema(root: answer, dependencies: []), options: options)
            .content.value(String.self, forProperty: "note")
        return title == none ? nil : title
    }

    /// Without a limit, it can go on for minutes about text such as code. What's cut off is no answer.
    @available(macOS 26, *)
    private static var options: GenerationOptions { GenerationOptions(sampling: .greedy, maximumResponseTokens: 400) }

    @available(macOS 26, *)
    private static func reply<Content: Generable>(_ type: Content.Type, to text: String, _ instructions: String) async -> Content? {
        try? await LanguageModelSession(instructions: instructions)
            .respond(to: text, generating: type, options: options).content
    }

    @available(macOS 26, *)
    @Generable
    fileprivate struct Things {
        @Guide(description: "Each separate thing to do or to remember, in the person's exact words, with its own time. One entry when the text is about one thing.")
        var things: [String]
    }

    @available(macOS 26, *)
    @Generable
    fileprivate struct Asked {
        @Guide(description: "What the text is about, in at most six of its own words")
        var title: String
        @Guide(description: "Whether the text asks the reader to do something.")
        var asksSomething: Bool
        @Guide(description: "What it asks of the reader, one entry each. Empty when asksSomething is false.", .maximumCount(6))
        var requests: [Request]
    }

    @available(macOS 26, *)
    @Generable
    fileprivate struct Request {
        @Guide(description: "What to do, in at most eight words, with the names it's about and without the time")
        var title: String
        @Guide(description: "The words of the text that ask for it, copied exactly")
        var quote: String
        @Guide(description: "When it's due, in English, such as 'thursday at 14:00' or 'tomorrow morning'. Empty when the text doesn't say.")
        var when: String
    }

    @available(macOS 26, *)
    @Generable
    fileprivate struct Note {
        @Guide(description: "What the person has to do, attend or think about, in at most six of the text's own words, without the time and without filler such as 'I had an idea'")
        var title: String
        @Guide(description: "The words in the text that say when, copied exactly, such as 'after lunch'. Empty when no words say when.")
        var words: String
        @Guide(description: "The moment those words mean. friday for the end of the week or before the weekend.")
        var moment: Moment
    }

    @available(macOS 26, *)
    @Generable
    fileprivate enum Moment {
        case midday, afternoon, evening, tomorrowMorning, tomorrowAfternoon, tomorrowEvening, friday, weekend, nextWeek

        /// The moment as `LaterSentence` reads it.
        var time: String {
            switch self {
            case .midday: "today at 13:00"
            case .afternoon: "this afternoon"
            case .evening: "this evening"
            case .tomorrowMorning: "tomorrow morning"
            case .tomorrowAfternoon: "tomorrow afternoon"
            case .tomorrowEvening: "tomorrow evening"
            case .friday: "friday at 16:00"
            case .weekend: "saturday at 10:00"
            case .nextWeek: "next week"
            }
        }
    }

    @available(macOS 26, *)
    @Generable
    fileprivate enum Kind {
        case timer, reminder, idea, other
    }

    @available(macOS 26, *)
    @Generable
    fileprivate struct Sorted {
        @Guide(description: "timer: counts down a duration. reminder: something to do at a time. idea: a thought to keep for later. other: a question or a search.")
        var kind: Kind
        @Guide(description: "A short title in the person's own words, without the time and without filler such as 'I had an idea'")
        var title: String
        @Guide(description: "The time or duration the text gives, in English, such as 'in 5 minutes', 'in 90 minutes', 'at 16:00', 'tomorrow at 09:00' or 'monday at 09:00'. Empty when it gives none.")
        var when: String
    }
}
