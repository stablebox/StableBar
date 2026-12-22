import AppKit
import Foundation
import Testing
@testable import StableBar

@MainActor
struct PopupMorphTests {
    /// A frame `progress` of the way from `from` to `to`, each edge moving in a straight line.
    private func frame(_ progress: Double, from: CGRect, to: CGRect) -> CGRect {
        func edge(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * progress }
        let minX = edge(from.minX, to.minX), minY = edge(from.minY, to.minY)
        return CGRect(x: minX, y: minY, width: edge(from.maxX, to.maxX) - minX, height: edge(from.maxY, to.maxY) - minY)
    }

    @Test func incomingContentWaitsForTheFrameToCoverIt() {
        // The popup grows out of the tooltip's box; its top edge stays where the tooltip's was.
        let from = CGRect(x: 120, y: 176, width: 60, height: 24)
        let to = CGRect(x: 0, y: 0, width: 300, height: 200)
        let start = MorphFade.opacities(frame: from, from: from, to: to, reduced: false)
        #expect(start.incoming == 0)
        #expect(start.outgoing == 1)
        let end = MorphFade.opacities(frame: to, from: from, to: to, reduced: false)
        #expect(end.incoming == 1)
        #expect(end.outgoing == 0)
        var last = start
        for step in 0...100 {
            let progress = Double(step) / 100
            let frame = frame(progress, from: from, to: to)
            let coverage = MorphFade.coverage(frame: frame, from: from, to: to)
            #expect(abs(coverage - progress) < 1e-9)
            let fade = MorphFade.opacities(frame: frame, from: from, to: to, reduced: false)
            if coverage < 0.35 { #expect(fade.incoming == 0) }
            #expect(fade.incoming >= last.incoming)
            #expect(fade.outgoing <= last.outgoing)
            last = fade
        }
    }

    @Test func coverageCountsOnlyTheEdgesThatMove() {
        let box = CGRect(x: 10, y: 10, width: 100, height: 40)
        #expect(MorphFade.coverage(frame: box, from: box, to: box) == 1)
        let nudged = box.offsetBy(dx: 0.5, dy: 0)
        #expect(MorphFade.coverage(frame: box, from: box, to: nudged) == 1)
        let wider = CGRect(x: 10, y: 10, width: 200, height: 40)
        #expect(MorphFade.coverage(frame: CGRect(x: 10, y: 10, width: 150, height: 40), from: box, to: wider) == 0.5)
        #expect(MorphFade.coverage(frame: CGRect(x: 10, y: 10, width: 230, height: 40), from: box, to: wider) == 1)
    }

    @Test func aCardThatStaysPutFadesByTheProgressItIsGiven() {
        let box = CGRect(x: 10, y: 10, width: 100, height: 40)
        #expect(MorphFade.isStill(from: box, to: box.offsetBy(dx: 0.5, dy: -0.5)))
        #expect(!MorphFade.isStill(from: box, to: box.insetBy(dx: -2, dy: 0)))
        #expect(MorphFade.opacities(frame: box, from: box, to: box, reduced: false, still: 0) == (1, 0))
        #expect(MorphFade.opacities(frame: box, from: box, to: box, reduced: false, still: 1) == (0, 1))
        #expect(MorphFade.opacities(frame: box, from: box, to: box, reduced: false, still: 1.1) == (0, 1))
        var last = (outgoing: 1.0, incoming: 0.0)
        for step in 0...20 {
            let fade = MorphFade.opacities(frame: box, from: box, to: box, reduced: false, still: Double(step) / 20)
            #expect(fade.outgoing <= last.outgoing && fade.incoming >= last.incoming)
            last = fade
        }
        // A card that moves takes its progress from its edges, whatever it's given.
        let wider = CGRect(x: 10, y: 10, width: 200, height: 40)
        #expect(MorphFade.coverage(frame: box, from: box, to: wider, still: 1) == 0)
    }

    @Test func aReducedMorphCrossFadesEvenly() {
        let from = CGRect(x: 120, y: 176, width: 60, height: 24)
        let to = CGRect(x: 0, y: 0, width: 300, height: 200)
        for progress in [0.0, 0.25, 0.5, 1] {
            let fade = MorphFade.opacities(frame: frame(progress, from: from, to: to), from: from, to: to, reduced: true)
            #expect(abs(fade.incoming - progress) < 1e-9)
            #expect(abs(fade.outgoing - (1 - progress)) < 1e-9)
        }
    }

    @Test func theCornerFollowsTheWidthAndStaysWithinTheCard() {
        let from = CGRect(x: 120, y: 176, width: 60, height: 24)
        let to = CGRect(x: 0, y: 0, width: 300, height: 200)
        let radii = (from: CGFloat(12), to: CGFloat(10))
        #expect(morphCornerRadius(frame: from, from: from, to: to, radii: radii) == 12)
        #expect(morphCornerRadius(frame: to, from: from, to: to, radii: radii) == 10)
        // Halfway across in width, whatever the height.
        let half = CGRect(x: 60, y: 100, width: 180, height: 90)
        #expect(morphCornerRadius(frame: half, from: from, to: to, radii: radii) == 11)
        // Never more than half the shorter side.
        let flat = CGRect(x: 60, y: 100, width: 180, height: 16)
        #expect(morphCornerRadius(frame: flat, from: from, to: to, radii: radii) == 8)
        // With the width unchanged, the height leads.
        let taller = CGRect(x: 120, y: 0, width: 60, height: 200)
        let midway = CGRect(x: 120, y: 88, width: 60, height: 112)
        #expect(morphCornerRadius(frame: midway, from: from, to: taller, radii: radii) == 11)
    }

    @Test func aMorphRetargetedMidFlightStartsWhereItIs() {
        let clock = SpringClock(manual: true)
        let frame = EdgeFrame(clock: clock)
        let start = CGRect(x: 120, y: 176, width: 60, height: 24)
        let a = CGRect(x: 0, y: 0, width: 300, height: 200)
        let b = CGRect(x: 400, y: 40, width: 240, height: 160)
        frame.jump(start)
        frame.to(a, from: start)
        clock.advance(0.05)
        let midway = frame.rect
        #expect(midway != start)
        #expect(midway != a)
        frame.to(b)
        #expect(frame.rect == midway)
        #expect(frame.isMoving)
        clock.advance(3)
        #expect(frame.rect == b)
        #expect(!frame.isMoving)
    }

    @Test func aFrameTakenOverMidFlightStaysWithinItsReach() {
        let clock = SpringClock(manual: true)
        clock.motion = .bouncy
        let frame = EdgeFrame(clock: clock)
        let start = CGRect(x: 0, y: 900, width: 60, height: 24)
        frame.jump(start)
        #expect(frame.reach == start)
        frame.to(CGRect(x: 1000, y: 600, width: 300, height: 300), from: start)
        clock.advance(11.0 / 60)
        let card = frame.rect, end = CGRect(x: 1200, y: 400, width: 240, height: 500)
        frame.to(end, from: card)
        let reach = frame.reach
        #expect(reach.contains(card.union(end)))
        var passed = card
        while frame.isMoving {
            clock.advance(1.0 / 60)
            passed = passed.union(frame.rect)
        }
        #expect(reach.insetBy(dx: -0.5, dy: -0.5).contains(passed))
        // Carried on at its speed, the card swings well past where it's going.
        #expect(passed.maxX - end.maxX > 50)
    }

    /// A screen whose bar has motion `none` opens its popups with springs that jump and never morphs between them, even
    /// where the main bar is bouncy.
    @Test func aScreensOwnMotionDrivesItsPopupsSprings() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        let still = #"{"bar":{"motion":"none"}}"#
        let widgets = #"""
        [{"id":"agenda","type":"text","text":"Agenda","position":"left","popup":{"style":{},"layout":{"type":"text","text":"Today"}}},
         {"id":"clock","type":"text","text":"Clock","position":"right","popup":{"style":{"width":300},"layout":{"type":"text","text":"Noon"}}}]
        """#
        let json = #"{"bar":{"motion":"bouncy"},"screens":{"laptop":\#(still),"monitor":\#(still),"vertical":\#(still)},"widgets":\#(widgets)}"#
        var loader = ConfigurationLoader()
        let configuration = try loader.load(url, data: Data(json.utf8))
        #expect(configuration.bar.motion == .bouncy)
        let springs = SpringClock(manual: true)
        let popup = WidgetPopup(present: { _, _ in }, springClock: springs)
        let store = BarStore(configurationURL: url, popup: popup)
        store.configuration = configuration
        store.barPresentation.preparePresentations()
        defer { store.stop() }
        let bar = OffscreenBar(configuration: configuration,
                               display: BarDisplay(id: 1, isBuiltIn: false, isMain: true, notch: nil), width: 1000, sharedStore: store)
        defer { bar.close() }
        await bar.settle()
        defer { popup.close() }
        for widget in configuration.widgets {
            popup.open(try #require(widget.popup), widget: widget, defaults: configuration.defaults, store: store,
                       anchor: try #require(bar.anchors(widget.id).first), onHover: true)
            #expect(springs.motion == .none)
            #expect(popup.morphCard == nil)
        }
    }

    /// Where a popup's box sits in its window: inside the margin the window keeps for its shadow.
    private func box(of panel: PopupPanel, style: WidgetStyle) -> CGRect {
        let appearance = WidgetAppearance(style, defaults: WidgetStyle())
        let inset = CGFloat(appearance.shadowRadius * 2 + 1 + max(abs(appearance.shadowOffsetX), abs(appearance.shadowOffsetY)))
        return panel.frame.insetBy(dx: inset, dy: inset)
    }

    /// Switching popups while the card is on its way sends it on from where it is, and leaves no card behind.
    @Test(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "A Mac with Reduce Motion on never morphs"))
    func aPopupSwitchedMidMorphGoesOnFromItsCard() async throws {
        let configuration = try JSONDecoder().decode(Configuration.self, from: Data(#"""
        {"widgets":[
          {"id":"agenda","type":"text","text":"Agenda","position":"left","popup":{"style":{},"layout":{"type":"text","text":"Today"}}},
          {"id":"battery","type":"text","text":"Battery","position":"center","popup":{"style":{"width":240},"layout":{"type":"text","text":"Charged"}}},
          {"id":"clock","type":"text","text":"Clock","position":"right","popup":{"style":{"width":300},"layout":{"type":"text","text":"Noon"}}}]}
        """#.utf8))
        let springs = SpringClock(manual: true)
        var presented: [PopupPanel] = []
        let popup = WidgetPopup(present: { panel, _ in presented.append(panel) }, springClock: springs)
        let store = BarStore(configurationURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), popup: popup)
        store.configuration = configuration
        store.barPresentation.preparePresentations()
        defer { store.stop() }
        let bar = OffscreenBar(configuration: configuration,
                               display: BarDisplay(id: 1, isBuiltIn: false, isMain: true, notch: nil), width: 1000, sharedStore: store)
        defer { bar.close() }
        await bar.settle()
        defer { popup.close() }
        var closed: [ObjectIdentifier] = []
        let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            let window = ObjectIdentifier(note.object as AnyObject)
            MainActor.assumeIsolated { closed.append(window) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        func open(_ index: Int) throws {
            let widget = configuration.widgets[index]
            popup.open(try #require(widget.popup), widget: widget, defaults: configuration.defaults, store: store,
                       anchor: try #require(bar.anchors(widget.id).first), onHover: true)
        }
        try open(0)
        #expect(popup.morphCard == nil)
        try open(1)
        weak var firstCard: NSWindow?
        let firstCardID: ObjectIdentifier
        let midway: CGRect
        do {
            let first = try #require(popup.morphCard)
            firstCard = first.window
            firstCardID = ObjectIdentifier(first.window)
            springs.advance(0.05)
            midway = try #require(popup.morphCard).frame
            #expect(midway != first.frame)
        }
        try #require(presented.count == 2)
        let (agenda, battery) = (presented[0], presented[1])
        let agendaOpacity = try #require(agenda.contentView).alphaValue
        // Early in the first morph the old popup is still the more visible one, so it goes on fading out.
        #expect(agendaOpacity > battery.contentView!.alphaValue)

        try open(2)
        try #require(presented.count == 3)
        let target = presented[2]
        let clock = configuration.widgets[2]
        let to = box(of: target, style: try #require(clock.popup).baseStyle(widget: clock, defaults: configuration.defaults))
        weak var secondCard: NSWindow?
        let secondCardID: ObjectIdentifier
        do {
            let second = try #require(popup.morphCard)
            secondCard = second.window
            secondCardID = ObjectIdentifier(second.window)
            #expect(second.window !== firstCard)
        }
        /// Each window's card sits where the springs have it, and both contents fade by how far it has come from `midway`.
        func expectCardApplied(sourceLocation: SourceLocation = #_sourceLocation) throws {
            let card = try #require(popup.morphCard, sourceLocation: sourceLocation)
            for window in [card.window, agenda, target] {
                let mask = try #require(window.contentView?.layer?.mask, sourceLocation: sourceLocation)
                #expect(mask.frame == card.frame.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY), sourceLocation: sourceLocation)
            }
            let fade = MorphFade.opacities(frame: card.frame, from: midway, to: to, reduced: false)
            #expect(abs(target.contentView!.alphaValue - fade.incoming) < 1e-4, sourceLocation: sourceLocation)
            #expect(abs(agenda.contentView!.alphaValue - agendaOpacity * fade.outgoing) < 1e-4, sourceLocation: sourceLocation)
        }
        try expectCardApplied()
        // The old card and the less visible popup close; the popup the card goes on fading out stays.
        try await awaitCondition { closed.contains(firstCardID) && closed.contains(ObjectIdentifier(battery)) }
        #expect(!closed.contains(ObjectIdentifier(agenda)))

        springs.advance(1.0 / 60)
        #expect(try #require(popup.morphCard).frame != midway)
        #expect(agenda.contentView!.alphaValue < agendaOpacity)
        try expectCardApplied()
        springs.advance(0.25)
        #expect(target.contentView!.alphaValue > 0)
        try expectCardApplied()

        springs.advance(3)
        #expect(popup.morphCard == nil)
        #expect(!springs.isRunning)
        #expect(target.contentView?.layer?.mask == nil)
        #expect(target.contentView?.alphaValue == 1)
        #expect(!popup.backgrounds.hidden)
        try await awaitCondition { closed.contains(secondCardID) && closed.contains(ObjectIdentifier(agenda)) }
        // A display link keeps its target until it's invalidated, so a released card shows its link was.
        try await awaitCondition { firstCard == nil && secondCard == nil }
    }

    /// A popup on Melt's tongue stays in view as it grows, and content on springs of its own takes the tongue along.
    @Test(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "A Mac with Reduce Motion on has no tongue"))
    func aPopupThatGrowsOnMeltsTongueStaysInView() async throws {
        let configuration = try JSONDecoder().decode(Configuration.self, from: Data(#"""
        {"widgets":[{"id":"clock","type":"text","text":"Clock","position":"right","popup":{"style":{"width":300},"layout":{"type":"text","text":"Noon"}}}]}
        """#.utf8))
        let springs = SpringClock(manual: true)
        var presented: PopupPanel?
        let popup = WidgetPopup(present: { panel, _ in presented = panel }, springClock: springs)
        let store = BarStore(configurationURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), popup: popup)
        store.configuration = configuration
        store.barPresentation.preparePresentations()
        defer { store.stop() }
        let bar = OffscreenBar(configuration: configuration,
                               display: BarDisplay(id: 1, isBuiltIn: false, isMain: true, notch: nil), width: 1000, sharedStore: store)
        defer { bar.close() }
        await bar.settle()
        let flow = FlowTooltip(clock: springs)
        bar.panel.flow = flow
        flow.place(behind: bar.panel, store: store, settings: configuration.bar)
        let widget = configuration.widgets[0]
        popup.open(try #require(widget.popup), widget: widget, defaults: configuration.defaults, store: store,
                   anchor: try #require(bar.anchors(widget.id).first), onHover: true)
        defer { popup.close() }
        let panel = try #require(presented)
        let content = panel.contentView!, host = content.subviews[0]
        /// The part of the popup the tongue shows, from the top of its window.
        func shown() throws -> CGRect { try #require(host.layer?.mask).frame }
        #expect(content.alphaValue == 0)
        springs.advance(3)
        let opened = panel.frame.height
        #expect(content.alphaValue == 1)
        #expect(try shown() == host.bounds)

        store.widgetScripts.actionErrors[widget.id] = Array(repeating: "A longer answer", count: 20).joined(separator: "\n")
        try await awaitCondition {
            content.layoutSubtreeIfNeeded()
            return panel.frame.height > opened * 2
        }
        #expect(try shown() == CGRect(x: 0, y: 0, width: 300, height: opened))
        springs.advance(1.0 / 60)
        #expect(content.alphaValue == 1)
        #expect(try shown().minY == 0)
        springs.advance(3)
        #expect(try shown() == host.bounds)

        panel.size.liveMaxHeight = 700
        panel.size.height = 200
        #expect(try shown().height == 200)
    }

    /// A popup stays readable on the sheet when the bar turns light or dark while it's open, as with the wallpaper.
    @Test(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "A Mac with Reduce Motion on has no tongue"))
    func aPopupOnMeltsTongueTurnsLightOrDarkWithTheSheet() async throws {
        let configuration = try JSONDecoder().decode(Configuration.self, from: Data(#"""
        {"widgets":[{"id":"clock","type":"text","text":"Clock","position":"right","popup":{"style":{"width":300},"layout":{"type":"text","text":"Noon"}}}]}
        """#.utf8))
        var presented: PopupPanel?
        let popup = WidgetPopup(present: { panel, _ in presented = panel })
        let store = BarStore(configurationURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), popup: popup)
        store.configuration = configuration
        store.barPresentation.preparePresentations()
        defer { store.stop() }
        let bar = OffscreenBar(configuration: configuration,
                               display: BarDisplay(id: 1, isBuiltIn: false, isMain: true, notch: nil), width: 1000, sharedStore: store)
        defer { bar.close() }
        await bar.settle()
        let flow = FlowTooltip()
        bar.panel.flow = flow
        flow.place(behind: bar.panel, store: store, settings: configuration.bar)
        let widget = configuration.widgets[0]
        popup.open(try #require(widget.popup), widget: widget, defaults: configuration.defaults, store: store,
                   anchor: try #require(bar.anchors(widget.id).first), onHover: true)
        defer { popup.close() }
        let panel = try #require(presented)
        var settings = configuration.bar
        for (scheme, name) in [(BarAppearance.light, NSAppearance.Name.aqua), (.dark, .darkAqua)] {
            settings.appearance = scheme
            flow.place(behind: bar.panel, store: store, settings: settings)
            try await awaitCondition { panel.effectiveAppearance.name == name }
        }
    }

    /// Popups that open in the same box still cross-fade, though no edge of the card moves.
    @Test(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "A Mac with Reduce Motion on never morphs"))
    func popupsInTheSameBoxStillCrossFade() async throws {
        let configuration = try JSONDecoder().decode(Configuration.self, from: Data(#"""
        {"widgets":[
          {"id":"agenda","type":"text","text":"Agenda","position":"left","popup":{"style":{"width":300},"layout":{"type":"text","text":"Today"}}},
          {"id":"clock","type":"text","text":"Clock","position":"right","popup":{"style":{"width":300},"layout":{"type":"text","text":"Noon"}}}]}
        """#.utf8))
        let springs = SpringClock(manual: true)
        var presented: [PopupPanel] = []
        let popup = WidgetPopup(present: { panel, _ in presented.append(panel) }, springClock: springs)
        let store = BarStore(configurationURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), popup: popup)
        store.configuration = configuration
        store.barPresentation.preparePresentations()
        defer { store.stop() }
        let bar = OffscreenBar(configuration: configuration,
                               display: BarDisplay(id: 1, isBuiltIn: false, isMain: true, notch: nil), width: 1000, sharedStore: store)
        defer { bar.close() }
        await bar.settle()
        defer { popup.close() }
        // Both open under the agenda, so the clock's popup takes the agenda's box.
        let anchor = try #require(bar.anchors("agenda").first)
        for widget in configuration.widgets {
            popup.open(try #require(widget.popup), widget: widget, defaults: configuration.defaults, store: store, anchor: anchor, onHover: true)
        }
        try #require(presented.count == 2)
        let (agenda, clock) = (presented[0], presented[1])
        let widget = configuration.widgets[1]
        let to = box(of: clock, style: try #require(widget.popup).baseStyle(widget: widget, defaults: configuration.defaults))
        try #require(MorphFade.isStill(from: try #require(popup.morphCard).frame, to: to))

        springs.advance(1.0 / 60)
        #expect(popup.morphCard != nil)
        #expect(agenda.contentView!.alphaValue > 0.5)
        #expect(clock.contentView!.alphaValue < 0.5)
        springs.advance(0.1)
        #expect(agenda.contentView!.alphaValue < 0.5)
        springs.advance(3)
        #expect(popup.morphCard == nil)
        #expect(!springs.isRunning)
        #expect(clock.contentView?.alphaValue == 1)
    }

    /// A morph taken over while its card flies keeps the card inside its window, however far its speed carries it.
    @Test(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "A Mac with Reduce Motion on never morphs"))
    func aCardTakenOverMidFlightStaysInItsWindow() async throws {
        let configuration = try JSONDecoder().decode(Configuration.self, from: Data(#"""
        {"bar":{"motion":"bouncy"},"widgets":[
          {"id":"agenda","type":"text","text":"Agenda","position":"left","popup":{"height":40,"style":{"width":300},"layout":{"type":"text","text":"Today"}}},
          {"id":"battery","type":"text","text":"Battery","position":"center","popup":{"height":500,"style":{"width":300},"layout":{"type":"text","text":"Charged"}}},
          {"id":"clock","type":"text","text":"Clock","position":"right","popup":{"height":450,"style":{"width":300},"layout":{"type":"text","text":"Noon"}}}]}
        """#.utf8))
        let springs = SpringClock(manual: true)
        let popup = WidgetPopup(present: { _, _ in }, springClock: springs)
        let store = BarStore(configurationURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), popup: popup)
        store.configuration = configuration
        store.barPresentation.preparePresentations()
        defer { store.stop() }
        let bar = OffscreenBar(configuration: configuration,
                               display: BarDisplay(id: 1, isBuiltIn: false, isMain: true, notch: nil), width: 1000, sharedStore: store)
        defer { bar.close() }
        await bar.settle()
        defer { popup.close() }
        // All three open under the agenda, so only the card's bottom edge travels: it drops toward the tallest popup
        // and, taken over, carries on past the one a little shorter.
        let anchor = try #require(bar.anchors("agenda").first)
        func open(_ index: Int) throws {
            let widget = configuration.widgets[index]
            popup.open(try #require(widget.popup), widget: widget, defaults: configuration.defaults, store: store, anchor: anchor, onHover: true)
        }
        for frames in [10, 12, 14] {
            try open(0)
            try open(1)
            springs.advance(Double(frames) / 60)
            try open(2)
            while let card = popup.morphCard {
                #expect(card.window.frame.insetBy(dx: -0.5, dy: -0.5).contains(card.frame), "Taken over after \(frames) frames")
                springs.advance(1.0 / 60)
            }
            popup.close()
        }
    }
}
