import AppKit
import Testing
@testable import StableBar

/// A mouse and a drag pasteboard the test moves by hand; the sensor's timer stays off, so each `poll` is one tick.
@MainActor private final class FakeDrag {
    var pressed = true
    var changeCount = 10
    var types: [NSPasteboard.PasteboardType] = [.fileURL]
    var typeReads = 0
    var location = CGPoint(x: 400, y: 600)
    var readings: [DragSensor.Reading?] = []

    lazy var sensor: DragSensor = {
        let sensor = DragSensor(system: DragSensor.System(
            pressed: { [weak self] in self?.pressed ?? false },
            changeCount: { [weak self] in self?.changeCount ?? 0 },
            types: { [weak self] in
                self?.typeReads += 1
                return self?.types ?? []
            },
            location: { [weak self] in self?.location ?? .zero },
            ticks: false))
        sensor.onReading = { [weak self] in self?.readings.append($0) }
        return sensor
    }()
}

@Test @MainActor func aPressThatIsntADragReportsNothing() {
    let drag = FakeDrag()
    drag.sensor.pressBegan()
    drag.sensor.poll()
    drag.location.y -= 40
    drag.sensor.poll()
    drag.pressed = false
    drag.sensor.poll()
    #expect(drag.readings.isEmpty)
    #expect(drag.typeReads == 0)
}

@Test @MainActor func aDragFromAnotherAppIsReportedEveryTick() {
    let drag = FakeDrag()
    drag.sensor.pressBegan()
    drag.changeCount += 1
    for y in [600.0, 650, 700] {
        drag.location.y = y
        drag.sensor.poll()
    }
    #expect(drag.readings == [600, 650, 700].map { DragSensor.Reading(location: CGPoint(x: 400, y: $0), takeable: true) })
    #expect(drag.typeReads == 1)
}

@Test @MainActor func onlyFilesLinksTextAndImagesAreTakeable() {
    let files = FakeDrag()
    files.sensor.pressBegan()
    files.changeCount += 1
    files.sensor.poll()
    #expect(files.readings.last??.takeable == true)

    let other = FakeDrag()
    other.types = [NSPasteboard.PasteboardType("com.example.private")]
    other.sensor.pressBegan()
    other.changeCount += 1
    other.sensor.poll()
    #expect(other.readings.last??.takeable == false)
}

@Test @MainActor func releasingReportsNilOnceAndStops() {
    let drag = FakeDrag()
    drag.sensor.pressBegan()
    drag.changeCount += 1
    drag.sensor.poll()
    drag.pressed = false
    drag.sensor.poll()
    drag.sensor.poll()
    #expect(drag.readings == [DragSensor.Reading(location: CGPoint(x: 400, y: 600), takeable: true), nil])
    #expect(!drag.sensor.isSensing)
}

@Test @MainActor func aPressAfterAMissedReleaseEndsTheDragFirst() {
    let drag = FakeDrag()
    drag.sensor.pressBegan()
    drag.changeCount += 1
    drag.sensor.poll()
    // The release and the next press both fall between two ticks.
    drag.sensor.pressBegan()
    drag.sensor.poll()
    drag.pressed = false
    drag.sensor.poll()
    #expect(drag.readings == [DragSensor.Reading(location: CGPoint(x: 400, y: 600), takeable: true), nil])
}

@Test @MainActor func aDragWhoseTypesArriveAfterItsFirstTickIsStillSensed() {
    let drag = FakeDrag()
    drag.types = []
    drag.sensor.pressBegan()
    drag.changeCount += 1
    drag.sensor.poll()
    #expect(drag.readings.isEmpty)
    drag.types = [.fileURL]
    drag.sensor.poll()
    #expect(drag.readings == [DragSensor.Reading(location: CGPoint(x: 400, y: 600), takeable: true)])
}

@Test @MainActor func aDragIsReadAgainWhenThePasteboardChanges() {
    let drag = FakeDrag()
    drag.sensor.pressBegan()
    drag.changeCount += 1
    drag.sensor.poll()
    drag.types = [NSPasteboard.PasteboardType("com.example.private")]
    drag.changeCount += 1
    drag.sensor.poll()
    #expect(drag.readings.map { $0?.takeable } == [true, false])
}
