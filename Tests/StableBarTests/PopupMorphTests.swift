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

    /// Switching popups while the card is on its way sends it on from where it is, and leaves no card behind.
    @Test func aPopupSwitchedMidMorphGoesOnFromItsCard() async throws {
        // A Mac with Reduce Motion on never morphs.
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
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
        func open(_ index: Int) throws {
            let widget = configuration.widgets[index]
            popup.open(try #require(widget.popup), widget: widget, defaults: configuration.defaults, store: store,
                       anchor: try #require(bar.anchors(widget.id).first), onHover: true)
        }
        try open(0)
        #expect(popup.morphCard == nil)
        try open(1)
        weak var firstCard: NSWindow?
        let midway: CGRect
        do {
            let first = try #require(popup.morphCard)
            firstCard = first.window
            springs.advance(0.05)
            midway = try #require(popup.morphCard).frame
            #expect(midway != first.frame)
        }
        try open(2)
        weak var secondCard: NSWindow?
        do {
            let second = try #require(popup.morphCard)
            secondCard = second.window
            #expect(second.window !== firstCard)
            #expect(second.frame == midway)
        }
        let target = try #require(presented.last)
        let mask = try #require(target.contentView?.layer?.mask)
        #expect(mask.frame == midway.offsetBy(dx: -target.frame.minX, dy: -target.frame.minY))
        #expect(target.contentView?.alphaValue == 0)
        springs.advance(3)
        #expect(popup.morphCard == nil)
        #expect(!springs.isRunning)
        #expect(target.contentView?.layer?.mask == nil)
        #expect(target.contentView?.alphaValue == 1)
        #expect(!popup.backgrounds.hidden)
        try await awaitCondition { firstCard == nil && secondCard == nil }
    }
}
