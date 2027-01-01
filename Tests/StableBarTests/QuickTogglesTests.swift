import AppKit
import CoreWLAN
import Foundation
import SwiftUI
@testable import StableBar
import Testing

@Test func hdrStatesIncludeOnlyDisplaysWithHDRSupport() {
    let output = Data("""
    ID\tUUID\tSupports HDR\tHDR Enabled\tName
    1\tinternal\tfalse\tfalse\tBuilt-in Display
    5\texternal\ttrue \tfalse \tAW3426DW
    9\tother\ttrue\ttrue\tHDR Monitor
    10\tinvalid\ttrue\tunknown\tUnknown
    11\t\ttrue\tfalse\tHDR Monitor
    """.utf8)
    #expect(DisplayControls.hdrStates(output) == [5: false, 9: true, 11: false])
}

@MainActor @Test func hdrInASceneNeverChangesTheDisplay() async throws {
    let display = DisplayControls.Display(id: 4, name: "Monitor", builtIn: false, level: 1,
                                          ownBrightness: true, modes: [], mode: nil, hdr: true)
    let controls = DisplayControls(sample: [display], mirrored: false, expanded: nil)
    controls.read(includeHDR: true)
    try await controls.setHDR(false, of: display.id)
    #expect(controls.displays == [display])
    #expect(controls.changingHDR == nil)
}

private let now = Date(timeIntervalSince1970: 1_000_000)

@Test func keepAwakeHoldsItsAssertionUntilItsTimeRunsOut() {
    var state = KeepAwakeState()
    #expect(state.handle(.turnOn(.minutes(15), now: now)) == [.endAt(now + 900), .hold(.display)])
    #expect(state.minutesLeft(at: now + 61) == 14)
    #expect(state.handle(.turnOn(.minutes(240), now: now)) == [.endAt(now + 14_400)])
    #expect(state.handle(.ended) == [.endAt(nil), .release])
    #expect(state.mode == .off)
    #expect(state.handle(.ended).isEmpty)
}

@Test func keepAwakeLetsTheDisplaySleepAndWaitsForPowerWhenAsked() {
    var state = KeepAwakeState()
    _ = state.handle(.turnOn(.turnedOff, now: now))
    let options = KeepAwakeState.Options(displaySleeps: true, onPowerOnly: true)
    #expect(state.handle(.setOptions(options)) == [.save(options), .hold(.system)])
    #expect(state.handle(.powerChanged(onPower: false)) == [.release])
    #expect(state.mode == .on(.turnedOff, end: nil))
    #expect(state.handle(.powerChanged(onPower: true)) == [.hold(.system)])
    #expect(state.handle(.turnOff) == [.endAt(nil), .release])
}

@Test func keepAwakeStopsWhenTheAppItWaitsForQuits() {
    var state = KeepAwakeState()
    #expect(state.handle(.turnOn(.appQuits(.init(pid: 42, name: "Xcode")), now: now)) == [.endAt(nil), .hold(.display)])
    #expect(state.handle(.appQuit(7)).isEmpty)
    #expect(state.handle(.appQuit(42)) == [.release])
    #expect(state.mode == .off)
}

/// When macOS refuses the assertion, Keep awake turns off, and turning it on again asks again.
@Test func keepAwakeTurnsOffWhenMacOSRefusesItsAssertion() {
    var state = KeepAwakeState()
    _ = state.handle(.turnOn(.turnedOff, now: now))
    #expect(state.handle(.holdFailed) == [.endAt(nil), .release])
    #expect(state.mode == .off && state.holding == nil)
    #expect(state.handle(.turnOn(.turnedOff, now: now)) == [.endAt(nil), .hold(.display)])
}

@Test func theNetworkListShowsEachNameOnceSavedFirstThenTheStrongest() {
    let found = [WiFiNetwork(ssid: "Café", rssi: -70, secure: false, known: false),
                 WiFiNetwork(ssid: "Office", rssi: -80, secure: true, known: true),
                 WiFiNetwork(ssid: "Office", rssi: -60, secure: true, known: true),
                 WiFiNetwork(ssid: "Home", rssi: -50, secure: true, known: true),
                 WiFiNetwork(ssid: "Neighbours", rssi: -70, secure: true, known: false)]
    let list = WiFiNetwork.list(found, joined: "Home")
    #expect(list.map(\.ssid) == ["Office", "Café", "Neighbours"])
    #expect(list.first?.rssi == -60)
}

@Test func aNewScanUpdatesTheListInPlaceAndAddsNewNetworksAfter() {
    let shown = [WiFiNetwork(ssid: "Office", rssi: -60, secure: true, known: true),
                 WiFiNetwork(ssid: "Café", rssi: -70, secure: false, known: false),
                 WiFiNetwork(ssid: "Gone", rssi: -80, secure: true, known: false)]
    let found = [WiFiNetwork(ssid: "Café", rssi: -55, secure: false, known: false),
                 WiFiNetwork(ssid: "Office", rssi: -65, secure: true, known: true),
                 WiFiNetwork(ssid: "Home", rssi: -40, secure: true, known: true),
                 WiFiNetwork(ssid: "New", rssi: -50, secure: true, known: false)]
    let merged = WiFiNetwork.merged(shown, with: found, joined: "Home")
    #expect(merged.map(\.ssid) == ["Office", "Café", "New"])
    #expect(merged.map(\.rssi) == [-65, -55, -50])
}

@Test func aSecuredNetworkAsksForItsPasswordAndAgainWhenItDoesNotWork() {
    var join = WiFiJoin()
    let office = WiFiNetwork(ssid: "Office", rssi: -60, secure: true, known: true)
    #expect(join.handle(.choose(office)).isEmpty)
    #expect(join.mode == .asking("Office", wrong: false))
    #expect(join.handle(.submit(password: "wrong")) == [.join("Office", password: "wrong")])
    #expect(join.handle(.choose(office)).isEmpty)
    #expect(join.handle(.failure(NSError(domain: CWErrorDomain, code: CWErr.cwInvalidPMKErr.rawValue))).isEmpty)
    #expect(join.mode == .asking("Office", wrong: true))
    _ = join.handle(.submit(password: "right"))
    _ = join.handle(.joined)
    #expect(join.mode == .idle)
}

@Test func aSecuredNetworkSaysWhyItCouldNotJoinForAnythingButItsPassword() {
    var join = WiFiJoin()
    let timeout = NSError(domain: CWErrorDomain, code: CWErr.cwTimeoutErr.rawValue)
    _ = join.handle(.choose(WiFiNetwork(ssid: "Office", rssi: -60, secure: true, known: true)))
    _ = join.handle(.submit(password: "right"))
    _ = join.handle(.failure(timeout))
    #expect(join.mode == .failed("Office", message: errorMessage(timeout)))
    #expect(WiFiJoin.Event.failure(NSError(domain: CWErrorDomain, code: CWErr.cwSupplicantTimeoutErr.rawValue)) == .wrongPassword)
    #expect(WiFiJoin.Event.failure(CommandFailure(message: "Office is out of range.")) == .failed(message: "Office is out of range."))
}

@Test func anOpenNetworkJoinsAtOnceAndSaysWhyItCouldNot() {
    var join = WiFiJoin()
    #expect(join.handle(.choose(WiFiNetwork(ssid: "Café", rssi: -70, secure: false, known: false))) == [.join("Café", password: nil)])
    _ = join.handle(.failed(message: "Café is out of range."))
    #expect(join.mode == .failed("Café", message: "Café is out of range."))
}

@Test func ejectDisksTriesEveryDriveOnceAndSaysWhichItCouldNot() async {
    let volumes = [("Backup", "disk4"), ("Backup Photos", "disk4"), ("Camera", "disk5")].map { name, drive in
        DiskVolume(name: name, path: NSTemporaryDirectory(), format: "", total: 1, available: 1, isLocal: true, ejectable: true, drive: drive)
    }
    let refusal = CocoaError(.fileWriteUnknown)
    let error = await #expect(throws: CommandFailure.self) {
        try await QuickToggles.ejectDrives(of: volumes, with: VolumeEjector { _, _ in throw refusal })
    }
    #expect(error?.message == "Backup: \(errorMessage(refusal))\nCamera: \(errorMessage(refusal))")
}

@Test func aSliderSendsTheDisplayOnlyItsLatestBrightness() {
    var writes = LatestWrite<UInt16>()
    #expect(writes.handle(.set(10)) == [.write(10)])
    #expect(writes.handle(.set(20)).isEmpty)
    #expect(writes.handle(.set(30)).isEmpty)
    #expect(writes.handle(.finished) == [.write(30)])
    #expect(writes.handle(.finished).isEmpty)
    #expect(writes.mode == .idle)
    #expect(writes.handle(.set(40)) == [.write(40)])
}

@Test func theBrightnessSliderDimsInSoftwareBelowTheDisplaysOwnMinimum() {
    func split(_ level: Double, _ own: Bool) -> [Double?] {
        let (brightness, dim) = BrightnessScale.split(level, ownBrightness: own)
        return [brightness, dim]
    }
    #expect(split(1, true) == [1, 0])
    #expect(split(BrightnessScale.dimmedShare, true) == [0, 0])
    #expect(split(0, true) == [0, BrightnessScale.deepest])
    #expect(split(1, false) == [nil, 0])
    #expect(split(0, false) == [nil, BrightnessScale.deepest])
    for level in [0, 0.1, 0.2, 0.5, 1.0] {
        for own in [true, false] {
            let (brightness, dim) = BrightnessScale.split(level, ownBrightness: own)
            #expect(abs(BrightnessScale.level(brightness: brightness, dim: dim) - level) < 1e-9, "\(level) \(own)")
        }
    }
}

@Test func theResolutionsAreOnePerSizeInTheDisplaysShapeSharpWhereTheyCanBe() {
    func mode(_ id: Int32, _ width: Int, _ height: Int, scale: Int = 1, hz: Double = 60, isDefault: Bool = false) -> DisplayModeOption {
        DisplayModeOption(id: id, width: width, height: height, pixelWidth: width * scale, pixelHeight: height * scale, refreshRate: hz,
                          usable: true, isDefault: isDefault)
    }
    // Trimmed from a 3440 × 1440 ultrawide display.
    let native = mode(1, 3440, 1440, isDefault: true)
    let modes = [native, mode(2, 1720, 720, scale: 2), mode(3, 1720, 720), mode(4, 1920, 804), mode(5, 1920, 804, hz: 50),
                 mode(6, 1920, 1080), mode(7, 1280, 536), mode(8, 1024, 768, hz: 75)]
    #expect(DisplayModeOption.choices(modes, current: native).map(\.id) == [7, 2, 4, 1])
    let wide = mode(6, 1920, 1080)
    #expect(DisplayModeOption.choices(modes, current: wide).map(\.id) == [7, 2, 4, 6, 1])
}

@Test func ddcPacketsCarryTheirChecksumAndRepliesAreChecked() {
    #expect(DDC.getPacket(DDC.brightness) == [0x82, 0x01, 0x10, 0xAC])
    let checksum: UInt8 = [0x6E, 0x51, 0x84, 0x03, 0x10, 0x00, 0x46].reduce(0, ^)
    #expect(DDC.setPacket(DDC.brightness, 70) == [0x84, 0x03, 0x10, 0x00, 0x46, checksum])
    // A Dell U3423WE's answer at full brightness.
    let reply: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x64, 0xA4, 0x6B]
    #expect(DDC.reply(reply, for: DDC.brightness).map { [$0.value, $0.maximum] } == [100, 100])
    var garbled = reply
    garbled[9] = 0x32
    #expect(DDC.reply(garbled, for: DDC.brightness) == nil)
    var unsupported = reply
    unsupported[3] = 0x01
    unsupported[10] ^= 0x01
    #expect(DDC.reply(unsupported, for: DDC.brightness) == nil)
    #expect(DDC.reply(reply, for: 0x12) == nil)
    // A display that counts to 255, and one that says 0 for its maximum, which means 100.
    func answer(value: UInt8, maximum: UInt8) -> [UInt8] {
        let bytes: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, maximum, 0x00, value]
        return bytes + [bytes.reduce(0x50, ^)]
    }
    #expect(DDC.reply(answer(value: 128, maximum: 255), for: DDC.brightness).map { [$0.value, $0.maximum] } == [128, 255])
    #expect(DDC.reply(answer(value: 40, maximum: 0), for: DDC.brightness).map { [$0.value, $0.maximum] } == [40, 100])
}

@Test func aSpeedTestReadsWhatNetworkQualityPrints() throws {
    let json = Data(#"{"dl_throughput": 412000000, "ul_throughput": 38500000, "responsiveness": 2401.5, "interface_name": "en0"}"#.utf8)
    #expect(try NetworkDetails.speedTest(json: json) == .init(download: 412_000_000, upload: 38_500_000, responsiveness: 2401.5))
    #expect(try NetworkDetails.speedTest(json: Data("{}".utf8)) == .init())
}

@Test func tilesTiltTowardThePointerUpToSixDegrees() {
    let size = CGSize(width: 100, height: 40)
    let centre = TileTilt.angles(pointer: CGPoint(x: 50, y: 20), in: size, travel: 1)
    #expect(centre.x == 0 && centre.y == 0)
    let corner = TileTilt.angles(pointer: CGPoint(x: 100, y: 40), in: size, travel: 1)
    #expect(abs(corner.x) == 6 && abs(corner.y) == 6)
    let outside = TileTilt.angles(pointer: CGPoint(x: 400, y: -90), in: size, travel: 1)
    #expect(abs(outside.x) == 6 && abs(outside.y) == 6)
    let reduced = TileTilt.angles(pointer: CGPoint(x: 100, y: 40), in: size, travel: 0)
    #expect(reduced.x == 0 && reduced.y == 0)
}

@Test func detailsNeverShowAnEmptyCard() {
    for step in 0...20 {
        let grow = Double(step) * 0.05
        let shown = DetailsReveal.opacities(grow: grow, fade: grow, opening: true, reduced: false)
        #expect(shown.content >= shown.backing - 0.35)
    }
    let full = DetailsReveal.opacities(grow: 1, fade: 1, opening: true, reduced: false)
    #expect(full.backing == 1 && full.content == 1)
    #expect(abs(full.tiles - 0.1) < 1e-9)
}

@Test func closingFadesContentAheadOfTheCard() {
    for step in 0...20 {
        let fade = Double(step) * 0.05
        for grow in [1, fade] {
            let shown = DetailsReveal.opacities(grow: grow, fade: fade, opening: false, reduced: false)
            #expect(shown.content <= shown.backing)
        }
    }
}

@Test func reducedMotionCoversTheTilesBeforeTheContentFadesIn() {
    for step in 0...20 {
        let fade = Double(step) * 0.05
        let shown = DetailsReveal.opacities(grow: 1, fade: fade, opening: true, reduced: true)
        #expect(shown.content <= shown.backing)
    }
    let done = DetailsReveal.opacities(grow: 1, fade: 1, opening: true, reduced: true)
    #expect(done.backing == 1 && done.content == 1)
}

@Test func growProgressIsTheMeanOfTheEdgesThatMove() {
    let from = CGRect(x: 0, y: -30, width: 50, height: 28), to = CGRect(x: 0, y: 0, width: 100, height: 200)
    #expect(DetailsReveal.grow(of: from, from: from, to: to) == 0)
    #expect(DetailsReveal.grow(of: to, from: from, to: to) == 1)
    #expect(DetailsReveal.grow(of: to, from: to, to: to) == 1)
}

@MainActor
@Test func detailsGrowOutOfTheirTileAndLeaveLayoutOnlyOnceTheShrinkSettles() {
    let clock = SpringClock(manual: true)
    let growth = DetailsGrowth(open: false, clock: clock)
    let slot = CGRect(x: 0, y: 40, width: 200, height: 120), tile = CGRect(x: 100, y: 0, width: 100, height: 28)
    #expect(!growth.mounted)
    growth.open()
    #expect(growth.phase == .awaiting)
    growth.begin(slot: slot, tile: tile)
    #expect(growth.phase == .opening && growth.grow == 0)
    clock.advance(0.05)
    #expect(growth.grow > 0 && growth.grow < 1)
    clock.advance(3)
    #expect(growth.phase == .open && growth.grow == 1)
    growth.close(slot: slot, tile: tile)
    clock.advance(0.05)
    #expect(growth.mounted && growth.phase == .closing)
    clock.advance(3)
    #expect(!growth.mounted)
}

@MainActor
@Test func detailsThatOpenWithThePopupShowInPlaceWithoutGrowing() {
    let growth = DetailsGrowth(open: true, clock: SpringClock(manual: true))
    #expect(growth.phase == .open && growth.mounted)
}

@MainActor
@Test func reducedMotionJumpsTheCardAndFadesTheContent() {
    let clock = SpringClock(manual: true)
    clock.reduceMotion = true
    let growth = DetailsGrowth(open: false, clock: clock)
    let slot = CGRect(x: 0, y: 40, width: 200, height: 120)
    growth.open()
    growth.begin(slot: slot, tile: CGRect(x: 100, y: 0, width: 100, height: 28))
    #expect(growth.grow == 1)
    #expect(growth.fade.value == 0)
    clock.advance(0.05)
    #expect(growth.fade.value > 0 && growth.fade.value < 1)
    clock.advance(1)
    #expect(growth.phase == .open)
}

private let detailsSlot = CGRect(x: 0, y: 40, width: 200, height: 120)
private let detailsTile = CGRect(x: 100, y: 0, width: 100, height: 28)
/// The tile and the slot in the slot's own space.
private let tileInSlot = CGRect(x: 100, y: -40, width: 100, height: 28)
private let slotInSlot = CGRect(x: 0, y: 0, width: 200, height: 120)

/// A state that has measured `detailsSlot` and `detailsTile` and is growing.
private func growingDetails() -> DetailsGrowthState {
    var state = DetailsGrowthState(open: false)
    _ = state.handle(.open(reduced: false))
    _ = state.handle(.measured(slot: detailsSlot, tile: detailsTile, reduced: false))
    return state
}

@Test func closedDetailsWaitForTheirSlotWhenTheyOpen() {
    var state = DetailsGrowthState(open: false)
    #expect(state.mode == .closed)
    #expect(state.handle(.open(reduced: false)) == [])
    #expect(state.mode == .awaiting)
}

@Test func detailsOpenWithThePopupStartOpen() {
    #expect(DetailsGrowthState(open: true).mode == .open)
}

@Test func measuredDetailsGrowFromTheirTileIntoTheirSlot() {
    var state = DetailsGrowthState(open: false)
    _ = state.handle(.open(reduced: false))
    let effects = state.handle(.measured(slot: detailsSlot, tile: detailsTile, reduced: false))
    #expect(effects == [.jumpFrame(tileInSlot), .jumpFade(0), .grow(from: tileInSlot, to: slotInSlot), .fadeIn])
    #expect(state.mode == .opening && state.from == tileInSlot && state.to == slotInSlot)
}

@Test func underReducedMotionMeasuredDetailsStandInTheirSlotAndOnlyFadeIn() {
    var state = DetailsGrowthState(open: false)
    _ = state.handle(.open(reduced: true))
    let effects = state.handle(.measured(slot: detailsSlot, tile: detailsTile, reduced: true))
    #expect(effects == [.jumpFrame(slotInSlot), .jumpFade(0), .fadeIn])
    #expect(state.mode == .opening)
}

@Test func detailsWhoseTileIsNotFoundShowAtOnce() {
    var state = DetailsGrowthState(open: false)
    _ = state.handle(.open(reduced: false))
    #expect(state.handle(.measured(slot: detailsSlot, tile: nil, reduced: false)) == [.jumpFade(1)])
    #expect(state.mode == .open)
}

@Test func detailsClosedBeforeTheirSlotIsKnownCloseAtOnce() {
    var state = DetailsGrowthState(open: false)
    _ = state.handle(.open(reduced: false))
    #expect(state.handle(.close(slot: nil, tile: nil, reduced: false)) == [])
    #expect(state.mode == .closed)
}

@Test func growingDetailsOpenOnceTheySettle() {
    var state = growingDetails()
    #expect(state.handle(.settled) == [])
    #expect(state.mode == .open)
}

@Test func detailsClosedMidGrowShrinkFromWhereTheyAreIntoTheirTileAsItIsNow() {
    var state = growingDetails()
    let moved = CGRect(x: 0, y: 60, width: 200, height: 120)
    let effects = state.handle(.close(slot: moved, tile: detailsTile, reduced: false))
    let tile = CGRect(x: 100, y: -60, width: 100, height: 28)
    #expect(effects == [.shrink(to: tile), .fadeOut])
    #expect(state.mode == .closing && state.from == tile && state.to == slotInSlot)
}

@Test func openDetailsShrinkIntoTheirTileFromTheSlotAsItIsNow() {
    var state = growingDetails()
    _ = state.handle(.settled)
    let slot = CGRect(x: 0, y: 50, width: 220, height: 100), tile = CGRect(x: 20, y: 10, width: 90, height: 28)
    let effects = state.handle(.close(slot: slot, tile: tile, reduced: false))
    let from = CGRect(x: 20, y: -40, width: 90, height: 28), to = CGRect(x: 0, y: 0, width: 220, height: 100)
    #expect(effects == [.jumpFrame(to), .shrink(to: from), .fadeOut])
    #expect(state.mode == .closing)
}

@Test func underReducedMotionClosingDetailsOnlyFadeOut() {
    var state = growingDetails()
    _ = state.handle(.settled)
    #expect(state.handle(.close(slot: detailsSlot, tile: detailsTile, reduced: true)) == [.jumpFrame(slotInSlot), .fadeOut])
}

@Test func detailsClosedWithoutATileLeaveAtOnce() {
    var growing = growingDetails()
    #expect(growing.handle(.close(slot: detailsSlot, tile: nil, reduced: false)) == [])
    #expect(growing.mode == .closed)
    var open = DetailsGrowthState(open: true)
    #expect(open.handle(.close(slot: nil, tile: detailsTile, reduced: false)) == [])
    #expect(open.mode == .closed)
}

@Test func shrinkingDetailsLeaveLayoutOnceTheySettle() {
    var state = growingDetails()
    _ = state.handle(.close(slot: detailsSlot, tile: detailsTile, reduced: false))
    #expect(state.handle(.settled) == [.leaveLayout])
    #expect(state.mode == .closed)
}

@Test func detailsReopenedMidShrinkGrowBackIntoTheirSlot() {
    var state = growingDetails()
    _ = state.handle(.close(slot: detailsSlot, tile: detailsTile, reduced: false))
    #expect(state.handle(.open(reduced: false)) == [.grow(from: tileInSlot, to: slotInSlot), .fadeIn])
    #expect(state.mode == .opening)
    var reduced = growingDetails()
    _ = reduced.handle(.close(slot: detailsSlot, tile: detailsTile, reduced: true))
    #expect(reduced.handle(.open(reduced: true)) == [.jumpFrame(slotInSlot), .fadeIn])
    #expect(reduced.mode == .opening)
}

@Test func detailsReopenedUnderReducedMotionMidShrinkStandInTheirSlotAtOnce() {
    var state = growingDetails()
    _ = state.handle(.close(slot: detailsSlot, tile: detailsTile, reduced: false))
    #expect(state.handle(.open(reduced: true)) == [.jumpFrame(slotInSlot), .fadeIn])
    #expect(state.mode == .opening)
}

@MainActor
@Test func aShrinkThatMotionStopsMidwayDoesNotCarryTheReopenedCard() {
    let clock = SpringClock(manual: true)
    let growth = DetailsGrowth(open: false, clock: clock)
    growth.open()
    growth.begin(slot: detailsSlot, tile: detailsTile)
    clock.advance(3)
    growth.close(slot: detailsSlot, tile: detailsTile)
    clock.advance(0.05)
    #expect(growth.grow < 1)
    clock.motion = .none
    growth.open()
    #expect(growth.rect == slotInSlot && growth.grow == 1)
    clock.advance(0.05)
    #expect(growth.rect == slotInSlot)
    clock.advance(2)
    #expect(growth.phase == .open && growth.fade.value == 1)
}

@Test func eventsThatDoNotApplyToAModeChangeNothing() {
    var closed = DetailsGrowthState(open: false)
    for event in [DetailsGrowthState.Event.settled, .close(slot: detailsSlot, tile: detailsTile, reduced: false),
                  .measured(slot: detailsSlot, tile: detailsTile, reduced: false)] {
        #expect(closed.handle(event) == [] && closed.mode == .closed)
    }
    var awaiting = DetailsGrowthState(open: false)
    _ = awaiting.handle(.open(reduced: false))
    for event in [DetailsGrowthState.Event.open(reduced: false), .settled] {
        #expect(awaiting.handle(event) == [] && awaiting.mode == .awaiting)
    }
    var opening = growingDetails()
    for event in [DetailsGrowthState.Event.open(reduced: false), .measured(slot: slotInSlot, tile: tileInSlot, reduced: false)] {
        #expect(opening.handle(event) == [] && opening.mode == .opening && opening.from == tileInSlot)
    }
    var open = DetailsGrowthState(open: true)
    for event in [DetailsGrowthState.Event.open(reduced: false), .settled,
                  .measured(slot: detailsSlot, tile: detailsTile, reduced: false)] {
        #expect(open.handle(event) == [] && open.mode == .open)
    }
    var closing = growingDetails()
    _ = closing.handle(.close(slot: detailsSlot, tile: detailsTile, reduced: false))
    for event in [DetailsGrowthState.Event.close(slot: detailsSlot, tile: detailsTile, reduced: false),
                  .measured(slot: detailsSlot, tile: detailsTile, reduced: false)] {
        #expect(closing.handle(event) == [] && closing.mode == .closing)
    }
}

@MainActor
@Test func switchingTilesShrinksOneCardWhileTheOtherGrows() {
    let clock = SpringClock(manual: true)
    let wifi = DetailsGrowth(open: true, clock: clock), bluetooth = DetailsGrowth(open: false, clock: clock)
    let wifiTile = CGRect(x: 0, y: 0, width: 100, height: 28)
    wifi.close(slot: detailsSlot, tile: wifiTile)
    bluetooth.open()
    bluetooth.begin(slot: CGRect(x: 0, y: 80, width: 200, height: 90), tile: detailsTile)
    clock.advance(0.05)
    #expect(wifi.phase == .closing && bluetooth.phase == .opening)
    clock.advance(3)
    #expect(!wifi.mounted && bluetooth.phase == .open && bluetooth.grow == 1)
}

@MainActor
@Test func detailsReopenedMidShrinkSettleOpen() {
    let clock = SpringClock(manual: true)
    let growth = DetailsGrowth(open: false, clock: clock)
    growth.open()
    growth.begin(slot: detailsSlot, tile: detailsTile)
    clock.advance(3)
    growth.close(slot: detailsSlot, tile: detailsTile)
    clock.advance(0.05)
    #expect(growth.grow < 1)
    growth.open()
    #expect(growth.phase == .opening)
    clock.advance(3)
    #expect(growth.phase == .open && growth.mounted && growth.grow == 1 && growth.fade.value == 1)
}

@MainActor
@Test func theDetailsSlotHeightFollowsTheSpringOnlyWhileMotionIsOn() {
    let clock = SpringClock(manual: true)
    let growth = DetailsGrowth(open: false, clock: clock)
    growth.open()
    growth.begin(slot: detailsSlot, tile: detailsTile)
    #expect(growth.drivesHeight)
    #expect(growth.slotHeight == 0)
    #expect(growth.reachSlotHeight >= detailsSlot.height)
    clock.advance(0.05)
    #expect(growth.slotHeight > 0 && growth.slotHeight < detailsSlot.height)
    clock.motion = .none
    #expect(!growth.drivesHeight)
    clock.motion = .bouncy
    clock.reduceMotion = true
    #expect(!growth.drivesHeight)
}

@MainActor
@Test func closingDetailsShrinkMonotonicallyToZeroWithoutWaitingEmpty() {
    for motion in [BarMotion.subtle, .smooth, .snappy, .bouncy] {
        let clock = SpringClock(manual: true)
        clock.motion = motion
        let growth = DetailsGrowth(open: true, clock: clock)
        growth.close(slot: detailsSlot, tile: detailsTile)
        #expect(growth.phase == .closing && growth.drivesHeight)
        #expect(abs(growth.slotHeight - detailsSlot.height) < 0.01)
        var previous = growth.slotHeight
        // Height starts shrinking on the very first frame and decreases monotonically to 0 without bouncing back.
        for step in 1...60 {
            clock.advance(1.0 / 60)
            guard growth.mounted else { break }
            let current = growth.slotHeight
            if step == 1 { #expect(current < previous, "Collapse must begin moving on frame 1 (\(motion))") }
            #expect(current <= previous + 1e-6, "Closing slot must not bounce back open (\(motion))")
            previous = current
        }
        #expect(!growth.mounted, "Closing slot must settle within 1 s (\(motion))")
    }
}

@MainActor
@Test func theCardSettlesOnlyOnceItsFadeHasSettledToo() {
    let clock = SpringClock(manual: true)
    clock.reduceMotion = true
    let growth = DetailsGrowth(open: true, clock: clock)
    growth.close(slot: detailsSlot, tile: detailsTile)
    #expect(growth.phase == .closing)
    clock.advance(0.02)
    #expect(growth.mounted && growth.fade.isMoving)
    clock.advance(2)
    #expect(!growth.mounted)
}

@MainActor
@Test func reopeningWithAKnownSlotDuringLeaveLayoutBeginsGrowingAtOnce() {
    let clock = SpringClock(manual: true)
    let growth = DetailsGrowth(open: false, clock: clock)
    growth.open()
    growth.begin(slot: detailsSlot, tile: detailsTile)
    clock.advance(3)
    #expect(growth.phase == .open)
    growth.close(slot: detailsSlot, tile: detailsTile)
    clock.advance(3)
    #expect(growth.phase == .closed)
    // When SwiftUI keeps the card alive during its removal animation, its slot is still known and onGeometryChange
    // won't fire again; opening with that slot must enter `.opening` rather than stall in `.awaiting`.
    growth.open(slot: detailsSlot, tile: detailsTile)
    #expect(growth.phase == .opening && !growth.isAwaitingSlot)
    clock.advance(0.05)
    #expect(growth.grow > 0)
    clock.advance(3)
    #expect(growth.phase == .open && growth.grow == 1 && !clock.isRunning)
    // Closing again with the preserved slot still runs the shrink animation instead of vanishing.
    growth.close(slot: detailsSlot, tile: detailsTile)
    #expect(growth.phase == .closing && growth.mounted)
    clock.advance(3)
    #expect(!growth.mounted && !clock.isRunning)
}

@MainActor
@Test func inlineTopEdgeDisclosuresGrowAndCollapseBetweenZeroAndFullHeight() {
    let clock = SpringClock(manual: true)
    let growth = DetailsGrowth(open: false, clock: clock)
    let slot = CGRect(x: 0, y: 0, width: 300, height: 180)
    let topEdge = CGRect(x: 0, y: 0, width: 300, height: 0)
    growth.open()
    growth.begin(slot: slot, tile: topEdge)
    #expect(growth.phase == .opening && growth.slotHeight == 0 && growth.reachSlotHeight >= 180)
    clock.advance(0.05)
    #expect(growth.slotHeight > 0 && growth.slotHeight < 180)
    clock.advance(2)
    #expect(growth.phase == .open && abs(growth.slotHeight - 180) < 0.01)
    growth.close(slot: slot, tile: topEdge)
    clock.advance(0.05)
    #expect(growth.phase == .closing && growth.slotHeight < 180 && growth.slotHeight > 0)
    clock.advance(2)
    #expect(!growth.mounted && !clock.isRunning)
}

@Test func popupHeightPreferenceCombinesActiveSpringsAndExtraReach() {
    var metric = PopupHeightPreference.defaultValue
    PopupHeightPreference.reduce(value: &metric) {
        PopupHeightMetric(height: 420, spring: PopupSpringResize(active: true, extraReach: 80))
    }
    PopupHeightPreference.reduce(value: &metric) {
        PopupHeightMetric(height: 500, spring: PopupSpringResize(active: false, extraReach: 40))
    }
    #expect(metric.height == 500)
    #expect(metric.spring.active)
    #expect(metric.spring.extraReach == 120)
}

@MainActor
@Test func settledOuterExpandingDetailsPreservesNestedSpringResizePreference() async throws {
    var received = PopupSpringResize()
    let appearance = WidgetAppearance(WidgetStyle(), defaults: WidgetStyle())
    let root = ExpandingDetails(open: true, tile: nil, space: "card", appearance: appearance, radius: 10) {
        Color.clear
            .frame(width: 200, height: 60)
            .preference(key: PopupSpringResizePreference.self, value: PopupSpringResize(active: true, extraReach: 75))
    }
    .onPreferenceChange(PopupSpringResizePreference.self) { received = $0 }
    let host = NSHostingView(rootView: root)
    host.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
    let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    try await awaitCondition {
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
        }
        return received == PopupSpringResize(active: true, extraReach: 75)
    }
    #expect(received == PopupSpringResize(active: true, extraReach: 75))
}

@MainActor
@Test func closingMidOpenPreservesSlotHeightWhenSlotOriginShifts() {
    let clock = SpringClock(manual: true)
    let growth = DetailsGrowth(open: false, clock: clock)
    let initialSlot = CGRect(x: 0, y: 230, width: 200, height: 120)
    let shiftedSlot = CGRect(x: 0, y: 170, width: 200, height: 120)
    growth.open()
    growth.begin(slot: initialSlot, tile: detailsTile)
    clock.advance(0.08)
    let heightBeforeClose = growth.slotHeight
    #expect(heightBeforeClose > 10 && heightBeforeClose < initialSlot.height)
    // Remeasuring from a shifted slot origin (e.g. a sibling above collapsing) must not jump the slot height.
    growth.close(slot: shiftedSlot, tile: detailsTile)
    #expect(abs(growth.slotHeight - heightBeforeClose) < 1e-6)
    clock.advance(2)
    #expect(!growth.mounted && !clock.isRunning)
}

@MainActor
@Test func genuineContentHeightChangeMidOpenRetargetsWithoutRestarting() {
    let clock = SpringClock(manual: true)
    let growth = DetailsGrowth(open: false, clock: clock)
    growth.open()
    growth.begin(slot: detailsSlot, tile: detailsTile)
    clock.advance(0.08)
    let heightBeforeResize = growth.slotHeight
    let velocityBeforeResize = growth.height.velocity
    #expect(heightBeforeResize > 10 && velocityBeforeResize > 0)
    growth.resize(height: 240)
    #expect(abs(growth.slotHeight - heightBeforeResize) < 1e-6)
    #expect(abs(growth.height.velocity - velocityBeforeResize) < 1e-6)
    #expect(growth.reachSlotHeight >= 240)
    clock.advance(2)
    #expect(growth.phase == .open && abs(growth.slotHeight - 240) < 0.01 && !clock.isRunning)
}

@Test func bluetoothConnectionHandlesEveryTransitionAndGuardsPendingWork() {
    let mouse = BluetoothDevice(id: "ED:1A:8E:22:B1:72", address: "ED:1A:8E:22:B1:72", name: "MX Vertical",
                                icon: "computermouse", connected: true, battery: "100%", batteryDetail: "100%", level: 100, lastUsed: 20)
    let headset = BluetoothDevice(id: "BC:87:FA:48:4A:AE", address: "BC:87:FA:48:4A:AE", name: "Dark Star",
                                  icon: "headphones", connected: false, battery: "", batteryDetail: "", level: nil, lastUsed: 10)
    let noAddress = BluetoothDevice(id: "Legacy", address: nil, name: "Legacy", icon: BluetoothDevice.genericIcon,
                                    connected: true, battery: "", batteryDetail: "", level: nil, lastUsed: nil)

    var machine = BluetoothConnection()
    #expect(machine.mode == .idle && !machine.isBusy)
    #expect(machine.handle(.toggle(noAddress)).isEmpty)
    #expect(machine.mode == .failed(id: "Legacy", action: .disconnect, message: "This device has no Bluetooth address."))
    #expect(machine.handle(.closed).isEmpty)
    #expect(machine.mode == .idle)

    #expect(machine.handle(.toggle(headset)) == [.connect(operation: 1, id: headset.id, address: "BC:87:FA:48:4A:AE", name: "Dark Star")])
    #expect(machine.mode == .pending(id: headset.id, name: "Dark Star", action: .connect) && machine.isBusy)
    #expect(machine.handle(.toggle(mouse)).isEmpty)
    #expect(machine.handle(.closed).isEmpty)
    #expect(machine.mode == .pending(id: headset.id, name: "Dark Star", action: .connect))
    #expect(machine.handle(.succeeded(operation: 99, id: headset.id, connected: true)).isEmpty)
    #expect(machine.handle(.succeeded(operation: 1, id: mouse.id, connected: false)).isEmpty)
    #expect(machine.mode == .pending(id: headset.id, name: "Dark Star", action: .connect) && machine.isBusy)
    #expect(machine.handle(.succeeded(operation: 1, id: headset.id, connected: true))
        == [.applySuccess(id: headset.id, connected: true), .expireHold(operation: 1, id: headset.id)])
    #expect(machine.mode == .idle && !machine.isBusy)
    #expect(machine.handle(.closed).isEmpty)
    #expect(machine.settled == [headset.id: true])

    // A failed connect clears once a refreshed list shows the device connected, not while still disconnected.
    #expect(machine.handle(.toggle(headset)) == [.connect(operation: 2, id: headset.id, address: "BC:87:FA:48:4A:AE", name: "Dark Star")])
    #expect(machine.handle(.failed(operation: 2, id: headset.id, message: "Turn it on.")) == [.refreshPaired])
    #expect(machine.mode == .failed(id: headset.id, action: .connect, message: "Turn it on.") && !machine.isBusy)
    #expect(machine.handle(.reconcile([headset, mouse])).isEmpty)
    #expect(machine.mode == .failed(id: headset.id, action: .connect, message: "Turn it on."))
    let headsetConnected = BluetoothDevice(id: headset.id, address: headset.address, name: headset.name, icon: headset.icon,
                                           connected: true, battery: "40%", batteryDetail: "40%", level: 40, lastUsed: 30)
    #expect(machine.handle(.reconcile([headsetConnected, mouse])).isEmpty)
    #expect(machine.mode == .idle)

    // A failed disconnect clears once a refreshed list shows the device disconnected.
    #expect(machine.handle(.toggle(mouse)) == [.disconnect(operation: 3, id: mouse.id, address: "ED:1A:8E:22:B1:72", name: "MX Vertical")])
    #expect(machine.mode == .pending(id: mouse.id, name: "MX Vertical", action: .disconnect))
    #expect(machine.handle(.failed(operation: 2, id: mouse.id, message: "Stale failure")).isEmpty)
    #expect(machine.handle(.failed(operation: 3, id: headset.id, message: "Wrong device")).isEmpty)
    #expect(machine.handle(.failed(operation: 3, id: mouse.id, message: "Failed to disconnect.")) == [.refreshPaired])
    #expect(machine.mode == .failed(id: mouse.id, action: .disconnect, message: "Failed to disconnect."))
    let mouseDisconnected = BluetoothDevice(id: mouse.id, address: mouse.address, name: mouse.name, icon: mouse.icon,
                                            connected: false, battery: "", batteryDetail: "", level: nil, lastUsed: 25)
    #expect(machine.handle(.reconcile([headsetConnected, mouseDisconnected])).isEmpty)
    #expect(machine.mode == .idle)

    // Power-off clears pending UI state, blocks overlapping toggles until the old worker finishes, and drops its effects.
    #expect(machine.handle(.toggle(headset)) == [.connect(operation: 4, id: headset.id, address: "BC:87:FA:48:4A:AE", name: "Dark Star")])
    #expect(machine.handle(.cleared).isEmpty)
    #expect(machine.mode == .idle && machine.isBusy)
    #expect(machine.handle(.toggle(headset)).isEmpty)
    #expect(machine.handle(.succeeded(operation: 4, id: headset.id, connected: true)).isEmpty)
    #expect(machine.mode == .idle && !machine.isBusy)

    // A new operation cannot be cleared or failed by a stale token; `.denied` clears both mode and busy state.
    #expect(machine.handle(.toggle(headset)) == [.connect(operation: 5, id: headset.id, address: "BC:87:FA:48:4A:AE", name: "Dark Star")])
    #expect(machine.handle(.failed(operation: 4, id: headset.id, message: "Stale")).isEmpty)
    #expect(machine.mode == .pending(id: headset.id, name: "Dark Star", action: .connect) && machine.isBusy)
    #expect(machine.handle(.denied(operation: 4)).isEmpty)
    #expect(machine.mode == .pending(id: headset.id, name: "Dark Star", action: .connect) && machine.isBusy)
    #expect(machine.handle(.denied(operation: 5)).isEmpty)
    #expect(machine.mode == .idle && !machine.isBusy)
}

@Test func bluetoothConnectionHoldsWhatItSetUntilAProviderReadingAgrees() {
    let mouse = BluetoothDevice(id: "ED:1A:8E:22:B1:72", address: "ED:1A:8E:22:B1:72", name: "MX Vertical",
                                icon: "computermouse", connected: true, battery: "100%", batteryDetail: "100%", level: 100, lastUsed: 20)
    let headset = BluetoothDevice(id: "BC:87:FA:48:4A:AE", address: "BC:87:FA:48:4A:AE", name: "Dark Star",
                                  icon: "headphones", connected: true, battery: "40%", batteryDetail: "40%", level: 40, lastUsed: 10)
    var machine = BluetoothConnection()

    #expect(machine.handle(.toggle(mouse)) == [.disconnect(operation: 1, id: mouse.id, address: "ED:1A:8E:22:B1:72", name: "MX Vertical")])
    #expect(machine.handle(.succeeded(operation: 1, id: mouse.id, connected: false))
        == [.applySuccess(id: mouse.id, connected: false), .expireHold(operation: 1, id: mouse.id)])
    #expect(machine.settled == [mouse.id: false])
    // A reading that started before the disconnect still lists the mouse: the hold stays.
    #expect(machine.handle(.providerRead([mouse, headset])).isEmpty)
    #expect(machine.settled == [mouse.id: false])
    #expect(machine.handle(.providerRead([mouse.withConnected(false), headset])).isEmpty)
    #expect(machine.settled.isEmpty)
    #expect(machine.handle(.holdExpired(operation: 1, id: mouse.id)).isEmpty)
    #expect(machine.mode == .idle && machine.settled.isEmpty)

    // A reading without the device has nothing to contradict.
    _ = machine.handle(.toggle(headset))
    _ = machine.handle(.succeeded(operation: 2, id: headset.id, connected: false))
    #expect(machine.handle(.providerRead([mouse])).isEmpty)
    #expect(machine.settled.isEmpty)

    // A hold that no reading agrees with ends when it expires, and only its own operation can expire it. Closing the
    // popup keeps it, so reopening before a fresh reading still shows what was set.
    _ = machine.handle(.toggle(mouse.withConnected(false)))
    _ = machine.handle(.succeeded(operation: 3, id: mouse.id, connected: true))
    #expect(machine.handle(.providerRead([mouse.withConnected(false)])).isEmpty)
    #expect(machine.handle(.closed).isEmpty)
    #expect(machine.settled == [mouse.id: true])
    #expect(machine.handle(.holdExpired(operation: 2, id: mouse.id)).isEmpty)
    #expect(machine.settled == [mouse.id: true])
    #expect(machine.handle(.holdExpired(operation: 3, id: mouse.id)).isEmpty)
    #expect(machine.settled.isEmpty && machine.mode == .idle)

    // Turning Bluetooth off drops every hold.
    _ = machine.handle(.toggle(headset))
    _ = machine.handle(.succeeded(operation: 4, id: headset.id, connected: false))
    #expect(machine.settled == [headset.id: false])
    #expect(machine.handle(.cleared).isEmpty)
    #expect(machine.settled.isEmpty)
}

@Test func bluetoothReadingConfirmsAChangeOnlyWhenItListsTheDeviceThatWay() {
    let headset = BluetoothDevice(id: "BC:87:FA:48:4A:AE", address: "BC:87:FA:48:4A:AE", name: "Dark Star",
                                  icon: "headphones", connected: true, battery: "40%", batteryDetail: "40%", level: 40, lastUsed: nil)
    let mouse = BluetoothDevice(id: "ED:1A:8E:22:B1:72", address: "ED:1A:8E:22:B1:72", name: "MX Vertical",
                                icon: "computermouse", connected: true, battery: "", batteryDetail: "", level: nil, lastUsed: nil)
    #expect(BluetoothConnection.reading([headset, mouse], confirms: true, for: headset.id))
    #expect(!BluetoothConnection.reading([headset, mouse], confirms: false, for: headset.id))
    #expect(BluetoothConnection.reading([headset.withConnected(false), mouse], confirms: false, for: headset.id))
    #expect(BluetoothConnection.reading([mouse], confirms: false, for: headset.id))
    #expect(BluetoothConnection.failureMessage(.connect, name: "Dark Star")
        == "Couldn’t connect to Dark Star. Make sure it’s turned on and in range.")
    #expect(BluetoothConnection.failureMessage(.disconnect, name: "Dark Star") == "Couldn’t disconnect Dark Star.")
}

@MainActor
@Test func aChangeIOBluetoothCannotConfirmIsReadAgainUntilAReadingShowsIt() async {
    let headset = BluetoothDevice(id: "BC:87:FA:48:4A:AE", address: "BC:87:FA:48:4A:AE", name: "Dark Star",
                                  icon: "headphones", connected: true, battery: "40%", batteryDetail: "40%", level: 40, lastUsed: nil)
    // The headset's audio stops at once, but `system_profiler` lists it until its link closes a few readings later.
    var readings: [[BluetoothDevice]?] = [[headset], [headset], [headset.withConnected(false)]]
    var reads = 0
    let confirmed = await QuickToggles.confirmChange(to: false, of: headset.id, attempts: 5, interval: .zero) {
        reads += 1
        return readings.removeFirst()
    }
    #expect(confirmed && reads == 3)

    reads = 0
    let unchanged = await QuickToggles.confirmChange(to: false, of: headset.id, attempts: 3, interval: .zero) {
        reads += 1
        return [headset]
    }
    #expect(!unchanged && reads == 3)

    // A read that fails has nothing to contradict the change.
    #expect(await QuickToggles.confirmChange(to: false, of: headset.id, attempts: 3, interval: .zero) { nil })
}

@Test func bluetoothDevicesCountAsConnectedWhenEitherSourceSaysSo() {
    // Once `pairedDevices()` has run, IOBluetooth lists the headset twice and calls it disconnected.
    let headset = BluetoothDevice(id: "BC:87:FA:48:4A:AE", address: "BC:87:FA:48:4A:AE", name: "Dark Star",
                                  icon: "headphones", connected: false, battery: "", batteryDetail: "", level: nil, lastUsed: 100)
    let paired = [
        headset,
        BluetoothDevice(id: "C6:5F:D8:AC:B2:01", address: "C6:5F:D8:AC:B2:01", name: "QK80 MK2-BT1",
                        icon: "keyboard", connected: false, battery: "", batteryDetail: "", level: nil, lastUsed: 90),
        headset,
        BluetoothDevice(id: "ED:1A:8E:22:B1:72", address: "ED:1A:8E:22:B1:72", name: "MX Vertical",
                        icon: "computermouse", connected: true, battery: "", batteryDetail: "", level: nil, lastUsed: 80)
    ]
    let provider = [
        BluetoothDevice(id: "BC:87:FA:48:4A:AE", address: "BC:87:FA:48:4A:AE", name: "Dark Star",
                        icon: "headphones", connected: true, battery: "40%", batteryDetail: "40%", level: 40, lastUsed: nil),
        BluetoothDevice(id: "ED:1A:8E:22:B1:72", address: "ED:1A:8E:22:B1:72", name: "MX Vertical",
                        icon: "computermouse", connected: true, battery: "100%", batteryDetail: "100%", level: 100, lastUsed: nil)
    ]

    let merged = BluetoothDevice.merged(paired: paired, provider: provider, recentOrder: [:])
    #expect(merged.map(\.name) == ["Dark Star", "MX Vertical", "QK80 MK2-BT1"])
    #expect(merged[0].connected && merged[0].batteryDetail == "40%" && merged[0].level == 40)
    #expect(merged[1].connected && merged[1].level == 100)

    // What StableBar just set wins over both sources while it holds.
    let held = BluetoothDevice.merged(paired: paired, provider: provider, recentOrder: [:],
                                      settled: ["ED:1A:8E:22:B1:72": false, "C6:5F:D8:AC:B2:01": true])
    #expect(held.map(\.name) == ["Dark Star", "QK80 MK2-BT1", "MX Vertical"])
    #expect(held[1].connected)
    #expect(!held[2].connected && held[2].battery.isEmpty && held[2].level == nil)
}

@Test func bluetoothDevicesMergeNormalizeSortByLastUsedAndFallbackWithoutAuthorization() {
    #expect(BluetoothDevice.normalize(address: " bc-87-fa-48-4a-ae ") == "BC:87:FA:48:4A:AE")

    let paired = [
        BluetoothDevice(id: "BC:87:FA:48:4A:AE", address: "BC:87:FA:48:4A:AE", name: "Dark Star",
                        icon: BluetoothDevice.genericIcon, connected: true, battery: "", batteryDetail: "", level: nil, lastUsed: 100),
        BluetoothDevice(id: "11:22:33:44:55:66", address: "11:22:33:44:55:66", name: "Old Keyboard",
                        icon: "keyboard", connected: false, battery: "", batteryDetail: "", level: nil, lastUsed: 50),
        BluetoothDevice(id: "22:33:44:55:66:77", address: "22:33:44:55:66:77", name: "New Headphones",
                        icon: "headphones", connected: false, battery: "", batteryDetail: "", level: nil, lastUsed: 90),
        BluetoothDevice(id: "33:44:55:66:77:88", address: "33:44:55:66:77:88", name: "Never Used",
                        icon: BluetoothDevice.genericIcon, connected: false, battery: "", batteryDetail: "", level: nil, lastUsed: nil),
        BluetoothDevice(id: "ED:1A:8E:22:B1:72", address: "ED:1A:8E:22:B1:72", name: "MX Vertical",
                        icon: "computermouse", connected: false, battery: "", batteryDetail: "", level: nil, lastUsed: 80)
    ]
    let provider = [
        BluetoothDevice(id: "BC:87:FA:48:4A:AE", address: "BC:87:FA:48:4A:AE", name: "Dark Star",
                        icon: "headphones", connected: true, battery: "18%", batteryDetail: "18%", level: 18, lastUsed: nil),
        // Different address with the same name must stay separate so Disconnect never targets the paired entry.
        BluetoothDevice(id: "AA:AA:AA:AA:AA:AA", address: "AA:AA:AA:AA:AA:AA", name: "MX Vertical",
                        icon: "computermouse", connected: true, battery: "100%", batteryDetail: "100%", level: 100, lastUsed: nil)
    ]
    let merged = BluetoothDevice.merged(paired: paired, provider: provider, recentOrder: ["11:22:33:44:55:66": 200])
    #expect(merged.map(\.name) == ["Dark Star", "MX Vertical", "Old Keyboard", "New Headphones", "MX Vertical", "Never Used"])
    #expect(merged[0].icon == "headphones" && merged[0].batteryDetail == "18%" && merged[0].level == 18)
    #expect(merged[1].connected && merged[1].id == "AA:AA:AA:AA:AA:AA" && merged[1].battery == "100%")
    #expect(!merged[4].connected && merged[4].id == "ED:1A:8E:22:B1:72" && merged[4].battery.isEmpty)

    let disconnected = merged[0].withConnected(false)
    #expect(!disconnected.connected && disconnected.battery.isEmpty && disconnected.batteryDetail.isEmpty && disconnected.level == nil)
    #expect(merged[0].withConnected(true) == merged[0])

    let unauthorized = BluetoothDevice.merged(paired: nil, provider: [
        BluetoothDevice(id: "AA:BB:CC:DD:EE:FF", address: "AA:BB:CC:DD:EE:FF", name: "AirPods Pro",
                        icon: "airpodspro", connected: false, battery: "", batteryDetail: "", level: nil, lastUsed: nil),
        BluetoothDevice(id: "AA:BB:CC:DD:EE:FF", address: "AA:BB:CC:DD:EE:FF", name: "AirPods Pro",
                        icon: "airpodspro", connected: true, battery: "76% · 77% · 90%", batteryDetail: "L 76% · R 77% · Case 90%", level: 76, lastUsed: nil)
    ], recentOrder: [:])
    #expect(unauthorized.count == 1 && unauthorized[0].connected && unauthorized[0].level == 76)
}
