#if os(macOS)
import AppKit
import XCTest
@testable import VVD

final class AppKitEventAccessTests: XCTestCase {
    // Some mismatched event accessors raise an Objective-C exception.
    // Record the reads so a regression fails the test without unwinding Swift.
    private final class EventSample: NSEvent {
        var kind: NSEvent.EventType = .magnify
        var step: NSEvent.Phase = .began
        var amount: CGFloat = 0
        var reads: Set<String> = []

        private func record<T>(_ value: T, field: String = #function) -> T {
            reads.insert(field)
            return value
        }

        override var type: NSEvent.EventType { kind }
        override var phase: NSEvent.Phase { step }
        override var locationInWindow: NSPoint { NSPoint(x: 24, y: 36) }
        override var modifierFlags: NSEvent.ModifierFlags { [.shift] }
        override var timestamp: TimeInterval { 12 }
        override var magnification: CGFloat { record(amount) }
        override var rotation: Float { record(Float(amount)) }
        override var scrollingDeltaX: CGFloat { record(0) }
        override var scrollingDeltaY: CGFloat { record(0) }
        override var pressure: Float { record(0.625) }
        override var tilt: NSPoint { record(NSPoint(x: 0.25, y: -0.5)) }
        override var buttonNumber: Int { record(3) }
        override var clickCount: Int { record(2) }
        override var deltaX: CGFloat { record(2) }
        override var deltaY: CGFloat { record(-4) }
        override var keyCode: UInt16 { record(6) }
    }

    private final class CommandWindow: NSWindow {
        var input: NSEvent?
        override var currentEvent: NSEvent? { input }
    }

    @MainActor
    private func makeTestWindow() throws -> AppKitWindow {
        _ = NSApplication.shared
        return try XCTUnwrap(
            makeWindow(name: "AppKitEventAccessTests",
                       style: [.title],
                       delegate: nil) as? AppKitWindow
        )
    }

    @MainActor
    private func mouseEvents(_ send: (AppKitView) -> Void) throws -> [MouseEvent] {
        let window = try makeTestWindow()
        defer { window.close() }
        let observer = NSObject()
        var events: [MouseEvent] = []
        window.addEventObserver(observer) { (event: MouseEvent) in
            events.append(event)
        }
        window.addEventObserver(observer) { (_: GestureEvent) in
            XCTFail("Mouse input was also posted as a gesture")
        }
        defer { window.removeEventObserver(observer) }
        send(try XCTUnwrap(window.view))
        return events
    }

    @MainActor
    func testMagnifyAndRotateReadOnlyTheirOwnValues() throws {
        let window = try makeTestWindow()
        defer { window.close() }
        let view = try XCTUnwrap(window.view)
        let observer = NSObject()
        var events: [GestureEvent] = []
        window.addEventObserver(observer) { (event: GestureEvent) in
            events.append(event)
        }
        defer { window.removeEventObserver(observer) }

        let sample = EventSample()
        sample.step = .mayBegin
        view.magnify(with: sample)
        XCTAssertTrue(sample.reads.isEmpty)
        XCTAssertTrue(events.isEmpty)

        sample.step = .began
        sample.amount = 0.125
        view.magnify(with: sample)
        sample.step = .changed
        sample.amount = -0.25
        view.magnify(with: sample)
        sample.step = .ended
        sample.amount = 0
        view.magnify(with: sample)
        XCTAssertEqual(sample.reads, ["magnification"])

        sample.reads = []
        sample.kind = .rotate
        sample.step = .began
        sample.amount = -12.5
        view.rotate(with: sample)
        sample.step = .cancelled
        sample.amount = 0
        view.rotate(with: sample)
        XCTAssertEqual(sample.reads, ["rotation"])

        XCTAssertEqual(events.map(\.type),
                       [.magnify, .magnify, .magnify, .rotate, .rotate])
        XCTAssertEqual(events.map(\.phase),
                       [.began, .changed, .ended, .began, .cancelled])
        XCTAssertEqual(events.map(\.magnification), [0.125, -0.25, 0, 0, 0])
        XCTAssertEqual(events.map(\.rotation), [0, 0, 0, -12.5, 0])
        let location = view.convert(sample.locationInWindow, from: nil)
        for event in events {
            XCTAssertTrue(event.window === window)
            XCTAssertEqual(event.location, location)
            XCTAssertEqual(event.delta, .zero)
        }
    }

    @MainActor
    func testTabletProximityDoesNotReadPointData() throws {
        let events = try mouseEvents { view in
            let sample = EventSample()
            sample.kind = .tabletProximity
            view.tabletProximity(with: sample)
            XCTAssertTrue(sample.reads.isEmpty)

            sample.reads = []
            sample.kind = .tabletPoint
            view.tabletPoint(with: sample)
            XCTAssertEqual(sample.reads, ["pressure", "tilt"])

            sample.reads = []
            sample.kind = .pressure
            view.pressureChange(with: sample)
            XCTAssertEqual(sample.reads, ["pressure"])
        }

        XCTAssertEqual(events.map(\.type), [.pointing, .pointing, .pointing])
        XCTAssertTrue(events.allSatisfy { $0.device == .stylus })
        XCTAssertEqual(events.map(\.pressure), [0, 0.625, 0.625])
        XCTAssertEqual(events.map(\.tilt), [.zero, CGPoint(x: 0.25, y: -0.5), .zero])
        XCTAssertEqual(events.map(\.buttonID), [0, 0, 0])
    }

    @MainActor
    func testOnlyButtonAndDragEventsReadButtonNumber() throws {
        let events = try mouseEvents { view in
            let sample = EventSample()
            sample.kind = .mouseEntered
            view.mouseEntered(with: sample)
            sample.kind = .mouseExited
            view.mouseExited(with: sample)
            XCTAssertTrue(sample.reads.isEmpty)
            sample.kind = .mouseMoved
            view.mouseMoved(with: sample)
            XCTAssertEqual(sample.reads, ["deltaX", "deltaY"])

            sample.reads = []
            sample.kind = .otherMouseDown
            view.otherMouseDown(with: sample)
            XCTAssertEqual(sample.reads, ["buttonNumber", "clickCount"])
            sample.reads = []
            sample.kind = .otherMouseDragged
            view.otherMouseDragged(with: sample)
            XCTAssertEqual(sample.reads, ["buttonNumber", "deltaX", "deltaY"])
            sample.reads = []
            sample.kind = .otherMouseUp
            view.otherMouseUp(with: sample)
            XCTAssertEqual(sample.reads, ["buttonNumber", "clickCount"])
        }
        XCTAssertEqual(events.map(\.buttonID), [0, 0, 0, 3, 3, 3])
        XCTAssertEqual(events.map(\.clickCount), [0, 0, 0, 2, 0, 2])
    }

    @MainActor
    func testUnhandledCommandReadsKeyCodeOnlyForKeyboardEvents() {
        _ = NSApplication.shared
        let window = CommandWindow(contentRect: NSRect(x: 0, y: 0, width: 64, height: 64),
                                   styleMask: .titled,
                                   backing: .buffered,
                                   defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = AppKitView(frame: .zero)
        window.contentView = view
        let sample = EventSample()
        window.input = sample
        for type in [NSEvent.EventType.leftMouseDown, .scrollWheel, .applicationDefined] {
            sample.kind = type
            view.doCommand(by: #selector(NSResponder.moveRight(_:)))
            XCTAssertTrue(sample.reads.isEmpty)
        }
        for type in [NSEvent.EventType.keyDown, .keyUp, .flagsChanged] {
            sample.reads = []
            sample.kind = type
            view.doCommand(by: #selector(NSResponder.moveRight(_:)))
            XCTAssertEqual(sample.reads, ["keyCode"])
        }
    }

    @MainActor
    func testScrollWheelKeepsItsDeltasWithoutPostingAGesture() throws {
        let scroll = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil,
                                           units: .pixel,
                                           wheelCount: 2,
                                           wheel1: 12,
                                           wheel2: -5,
                                           wheel3: 0))
        let sample = try XCTUnwrap(NSEvent(cgEvent: scroll))
        let delta = CGPoint(x: sample.scrollingDeltaX, y: sample.scrollingDeltaY)
        XCTAssertNotEqual(delta, .zero)
        let events = try mouseEvents { $0.scrollWheel(with: sample) }

        XCTAssertEqual(events.map(\.type), [.wheel])
        XCTAssertEqual(events.first?.delta, delta)
        XCTAssertEqual(events.first?.buttonID, 0)
        XCTAssertEqual(events.first?.scrollData?.isPrecise, sample.hasPreciseScrollingDeltas)
    }
}
#endif
