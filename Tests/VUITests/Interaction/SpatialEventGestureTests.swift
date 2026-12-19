import XCTest
@testable import VUI
@testable import VVD

final class SpatialEventGestureTests: XCTestCase {
    @MainActor
    func testContactSnapshotsAndCoordinateSpaces() throws {
        for (gesture, origin) in [
            (SpatialEventGesture(), CGPoint(x: 110, y: 70)),
            (SpatialEventGesture(coordinateSpace: .global), CGPoint.zero),
            (SpatialEventGesture(coordinateSpace: .named("outer")), CGPoint(x: 60, y: 40))
        ] {
            let host = SpatialEventHost(gesture)
            host.send(.buttonDown, at: CGPoint(x: 130, y: 95), modifiers: [.shift])
            let initial = try XCTUnwrap(host.changes.first)
            let start = try XCTUnwrap(initial.first)
            XCTAssertEqual(start.location, CGPoint(x: 130 - origin.x, y: 95 - origin.y))
            XCTAssertEqual(start.kind, .pointer)
            XCTAssertEqual(start.phase, .active)
            XCTAssertEqual(start.timestamp, 1)
            XCTAssertEqual(start.modifierKeys, [.shift])
            XCTAssertNil(start.inputDevicePose)
            XCTAssertNil(start.chirality)
            #if canImport(Spatial) && os(macOS)
            XCTAssertNil(start.selectionRay)
            #endif

            host.send(.move, at: CGPoint(x: 350, y: 182), modifiers: [.option])
            host.send(.buttonUp, at: CGPoint(x: 351, y: 183))
            XCTAssertEqual(host.changes.count, 2)
            XCTAssertEqual(host.endings.count, 1)
            let move = try XCTUnwrap(host.changes.last?[start.id])
            let end = try XCTUnwrap(host.endings.last?[start.id])
            XCTAssertEqual(move.location, CGPoint(x: 350 - origin.x, y: 182 - origin.y))
            XCTAssertEqual(move.modifierKeys, [.option])
            XCTAssertEqual(end.location, CGPoint(x: 351 - origin.x, y: 183 - origin.y))
            XCTAssertEqual(end.phase, .ended)
            XCTAssertEqual(end.timestamp, 3)
            XCTAssertEqual(initial[start.id], start)
            XCTAssertEqual(Set([start, start, move, end]).count, 3)
            XCTAssertNotEqual(initial, host.endings.first)
        }
    }

    @MainActor
    func testButtonChordsKeepIndependentLifetimes() throws {
        let host = SpatialEventHost()
        for (first, second) in [(1, 2), (2, 1), (0, 3), (3, 4), (5, 6), (1, 12)] {
            for (up, remaining) in [(first, second), (second, first)] {
                host.clear()
                host.send(.buttonDown, button: first)
                let a = try XCTUnwrap(host.changes.first?.first)
                host.send(.buttonDown, button: second)
                let pair = try XCTUnwrap(host.changes.last)
                let b = try XCTUnwrap(pair.first { $0.id != a.id })
                XCTAssertEqual(pair.count, 2)
                XCTAssertEqual(pair[a.id], a)
                var iterator = pair.makeIterator()
                var index = pair.startIndex
                for _ in 0..<2 {
                    XCTAssertLessThan(index, pair.endIndex)
                    XCTAssertEqual(pair[index], iterator.next())
                    index = pair.index(after: index)
                }
                XCTAssertEqual(index, pair.endIndex)
                XCTAssertNil(iterator.next())

                let ended = up == first ? a.id : b.id
                let live = up == first ? b.id : a.id
                host.send(.move, at: CGPoint(x: 171, y: 106))
                host.send(.buttonUp, button: up)
                let partial = try XCTUnwrap(host.changes.last)
                XCTAssertEqual(partial[ended]?.phase, .ended)
                XCTAssertEqual(partial[live]?.phase, .active)
                XCTAssertTrue(host.endings.isEmpty)
                host.send(.move, at: CGPoint(x: 350, y: 182))
                XCTAssertEqual(host.changes.last?.count, 1)
                XCTAssertNil(host.changes.last?[ended])
                XCTAssertEqual(host.changes.last?[live]?.location, CGPoint(x: 240, y: 112))
                host.send(.buttonUp, button: remaining, at: CGPoint(x: 351, y: 183))
                XCTAssertEqual(host.endings.count, 1)
                XCTAssertEqual(host.endings.first?.count, 1)
                XCTAssertEqual(host.endings.first?[live]?.phase, .ended)
                XCTAssertEqual(pair[b.id], b)
            }
        }
    }

    @MainActor
    func testTouchPencilAndCancellation() throws {
        let host = SpatialEventHost()
        host.send(.buttonDown, device: .touch, id: 7)
        let touch = try XCTUnwrap(host.changes.last?.first)
        XCTAssertEqual(touch.kind, .touch)
        XCTAssertEqual(touch.inputDevicePose?.altitude, .radians(0.5))
        host.send(.buttonDown, device: .stylus, id: 7)
        let pen = try XCTUnwrap(host.changes.last?.first { $0.kind == .pencil })
        XCTAssertNotEqual(pen.id, touch.id)
        XCTAssertEqual(pen.inputDevicePose?.azimuth, .radians(0.75))
        host.send(.cancelled, device: .touch, id: 7)
        XCTAssertTrue(host.endings.isEmpty)
        XCTAssertEqual(host.changes.last?[touch.id]?.phase, .cancelled)
        XCTAssertEqual(host.changes.last?[pen.id], pen)
        host.send(.cancelled, device: .stylus, id: 7)
        XCTAssertEqual(host.endings.first?.count, 1)
        XCTAssertEqual(host.endings.first?[pen.id]?.phase, .cancelled)
        host.send(.buttonDown, device: .touch, id: 7)
        XCTAssertNotEqual(host.changes.last?.first?.id, touch.id)
        host.send(.buttonUp, device: .touch, id: 7)
        XCTAssertEqual(host.endings.count, 2)
    }

    @MainActor
    func testResetCancelsContactsAndIgnoresStrayReleases() throws {
        let host = SpatialEventHost()
        host.send(.buttonDown, button: 1)
        host.send(.buttonDown, button: 2)
        let contacts = try XCTUnwrap(host.changes.last)
        host.controller.resetGestureHandlers()
        host.send(.buttonUp, button: 1)
        host.send(.buttonUp, button: 2)
        let cancelled = (host.changes + host.endings).flatMap { $0 }.filter { $0.phase == .cancelled }
        XCTAssertEqual(cancelled.count, 2)
        XCTAssertEqual(Set(cancelled.map(\.id)), Set(contacts.map(\.id)))
        XCTAssertEqual(host.endings.count, 1)
        host.send(.buttonDown, button: 1)
        host.send(.buttonUp, button: 1)
        XCTAssertEqual(host.endings.count, 2)
        XCTAssertEqual(host.endings.last?.first?.phase, .ended)
    }

    @MainActor
    func testOnlyBegunContactsAreAdmitted() throws {
        let host = SpatialEventHost()
        host.send(.entered)
        host.send(.move)
        host.send(.wheel)
        host.send(.buttonDown, device: .touch, id: 1, at: CGPoint(x: 40, y: 10))
        host.send(.move, device: .touch, id: 1)
        host.send(.buttonUp, device: .touch, id: 1)
        XCTAssertTrue(host.changes.isEmpty)
        XCTAssertTrue(host.endings.isEmpty)
        host.send(.buttonDown, button: 2)
        host.send(.buttonUp, button: 2)
        XCTAssertEqual(host.changes.count, 1)
        XCTAssertEqual(host.endings.count, 1)
    }
}

final class SpatialPointerTests: XCTestCase {
    @MainActor
    func testPointerSnapshotsKeepInitiatingButtons() throws {
        let host = SpatialEventHost()
        for button in [0, 1, 2, 3, 4, 5, 6, 7, 12] {
            host.clear()
            host.send(.buttonDown, button: button, clicks: 2)
            let down = try XCTUnwrap(host.changes.last?.first)
            let info = try XCTUnwrap(down.pointer)
            XCTAssertEqual(info.buttonNumber, button)
            XCTAssertEqual(info.clickCount, 2)
            XCTAssertEqual(info.pressedButtonNumbers, [button])
            XCTAssertNil(down.scroll)
            XCTAssertNil(down.touch)
            host.send(.move, at: CGPoint(x: 170, y: 99), delta: CGPoint(x: 40, y: 4))
            let move = try XCTUnwrap(host.changes.last?[down.id]?.pointer)
            XCTAssertEqual(move.delta, CGPoint(x: 40, y: 4))
            XCTAssertEqual(move.button, info.button)
            host.send(.buttonUp, button: button)
            let up = try XCTUnwrap(host.endings.last?[down.id]?.pointer)
            XCTAssertEqual(up.buttonNumber, button)
            XCTAssertEqual(up.pressedButtons, [])
            XCTAssertEqual(down.pointer?.pressedButtonNumbers, [button])
            switch button {
            case 0: XCTAssertEqual(info.button, .primary)
            case 1: XCTAssertEqual(info.button, .secondary)
            case 2: XCTAssertEqual(info.button, .middle)
            #if os(Windows)
            case 3: XCTAssertEqual(info.button, .back)
            case 4: XCTAssertEqual(info.button, .forward)
            #elseif os(Linux)
            case 5: XCTAssertEqual(info.button, .forward)
            case 6: XCTAssertEqual(info.button, .back)
            #endif
            default: XCTAssertEqual(info.button, .other(button))
            }
        }
    }

    @MainActor
    func testPressedButtonsBelongToOneDevice() throws {
        let host = SpatialEventHost()
        host.send(.buttonDown, id: 8, button: 1)
        host.send(.buttonDown, id: 9, button: 1)
        host.send(.buttonDown, id: 8, button: 2)
        let pair = try XCTUnwrap(host.changes.last)
        let middle = try XCTUnwrap(pair.first { $0.pointer?.button == .middle })
        XCTAssertEqual(middle.pointer?.pressedButtons, [.secondary, .middle])
        let other = try XCTUnwrap(pair.first { $0.pointer?.deviceID == 9 })
        XCTAssertEqual(other.pointer?.pressedButtons, [.secondary])
        host.send(.cancelled, id: 8, button: 2)
        let cancel = try XCTUnwrap(host.changes.last?[middle.id])
        XCTAssertEqual(cancel.pointer?.pressedButtons, [.secondary])
        XCTAssertEqual(cancel.phase, .cancelled)
        host.send(.buttonUp, id: 9, button: 1)
        host.send(.move, id: 8)
        XCTAssertEqual(host.changes.last?.first?.pointer?.button, .secondary)
        host.send(.buttonUp, id: 8, button: 1)
        XCTAssertEqual(host.endings.last?.first?.pointer?.pressedButtons, [])
        XCTAssertEqual(middle.pointer?.pressedButtons, [.secondary, .middle])
    }

    @MainActor
    func testTouchMetadataIsNotAMouseButton() throws {
        let host = SpatialEventHost()
        host.send(.buttonDown, device: .touch, id: 8)
        let contact = try XCTUnwrap(host.changes.first?.first)
        XCTAssertNil(contact.pointer)
        XCTAssertNil(contact.scroll)
        XCTAssertEqual(contact.touch?.deviceID, 8)
        XCTAssertEqual(contact.touch?.pressure, 2)
        XCTAssertEqual(contact.touch?.maximumPossiblePressure, 4)
        XCTAssertEqual(contact.touch?.majorRadius, 3)
        XCTAssertEqual(contact.touch?.majorRadiusTolerance, 1)
        host.send(.buttonUp, device: .touch, id: 8)
    }

    @MainActor
    func testHoverLifetimeIsIndependentOfContact() throws {
        let host = SpatialEventHost(SpatialEventGesture(including: .all))
        let key = ViewResponder.hitTestKey
        host.send(.move, modifiers: [.shift])
        XCTAssertEqual(ViewResponder.hitTestKey, key &+ 1)
        let hover = try XCTUnwrap(host.changes.last?.first)
        XCTAssertEqual(hover.location, CGPoint(x: 20, y: 25))
        XCTAssertEqual(hover.modifierKeys, .shift)
        XCTAssertNotNil(hover.pointer)
        XCTAssertNil(hover.pointer?.button)
        XCTAssertNil(hover.scroll)
        host.send(.move, at: CGPoint(x: 141, y: 101))
        XCTAssertEqual(host.changes.last?[hover.id]?.location, CGPoint(x: 31, y: 31))
        host.send(.buttonDown, button: 1)
        XCTAssertEqual(host.endings.last?[hover.id]?.phase, .ended)
        let press = try XCTUnwrap(host.changes.last?.first)
        XCTAssertEqual(press.pointer?.button, .secondary)
        XCTAssertNotEqual(press.id, hover.id)
        let count = host.changes.count
        host.send(.move)
        XCTAssertEqual(host.changes.count, count + 1)
        host.send(.buttonUp, button: 1)
        XCTAssertEqual(host.endings.last?[press.id]?.phase, .ended)
        let resumed = try XCTUnwrap(host.changes.last?.first)
        XCTAssertNotEqual(resumed.id, hover.id)
        XCTAssertNil(resumed.pointer?.button)
        host.send(.move, at: CGPoint(x: 412, y: 137))
        XCTAssertEqual(host.endings.last?[resumed.id]?.phase, .ended)
        XCTAssertEqual(host.endings.count, 3)
    }

    @MainActor
    func testDiscreteWheelAppliesEachDeltaOnce() throws {
        let host = SpatialEventHost(SpatialEventGesture(including: .scroll))
        host.send(.move)
        host.send(.buttonDown, button: 2)
        host.send(.buttonUp, button: 2)
        host.send(.wheel, at: CGPoint(x: 419, y: 121))
        XCTAssertTrue(host.changes.isEmpty)
        XCTAssertTrue(host.endings.isEmpty)
        host.send(.wheel, button: 2, modifiers: [.option], delta: CGPoint(x: 2, y: 10))
        let start = try XCTUnwrap(host.changes.first?.first)
        let end = try XCTUnwrap(host.endings.first?[start.id])
        XCTAssertNil(start.pointer?.button)
        XCTAssertEqual(start.pointer?.delta, .zero)
        XCTAssertEqual(start.modifierKeys, .option)
        XCTAssertEqual(start.scroll?.delta, CGPoint(x: 2, y: 10))
        XCTAssertEqual(end.scroll?.delta, .zero)
        XCTAssertEqual(end.phase, .ended)
        XCTAssertEqual(host.changes.count, 1)
        XCTAssertEqual(host.endings.count, 1)
    }

    @MainActor
    func testContinuousWheelCapturesThroughMomentumAndCancellation() throws {
        let host = SpatialEventHost(SpatialEventGesture(coordinateSpace: .global, including: .scroll))
        host.send(.wheel, data: ScrollEventData(phase: .mayBegin))
        XCTAssertTrue(host.changes.isEmpty)
        host.send(.wheel, data: ScrollEventData(phase: .began, source: .finger, isPrecise: true))
        let start = try XCTUnwrap(host.changes.first?.first)
        XCTAssertEqual(start.scroll?.source, .finger)
        XCTAssertEqual(start.scroll?.isPrecise, true)
        let outside = CGPoint(x: 350, y: 185)
        host.send(.wheel, at: outside, data: ScrollEventData(phase: .ended,
                                                            nativeMomentumPhase: .began))
        let handoff = try XCTUnwrap(host.changes.last?[start.id])
        XCTAssertEqual(handoff.location, outside)
        XCTAssertEqual(handoff.scroll?.phase, .ended)
        XCTAssertEqual(handoff.scroll?.momentumPhase, .began)
        XCTAssertEqual(handoff.scroll?.delta.y, 10)
        XCTAssertEqual(host.changes.count, 2)
        host.send(.wheel, at: outside, delta: .zero, data: ScrollEventData(nativeMomentumPhase: .ended))
        XCTAssertEqual(host.endings.first?[start.id]?.phase, .ended)
        host.send(.wheel, data: ScrollEventData(phase: .began))
        host.send(.wheel, data: ScrollEventData(phase: .cancelled))
        XCTAssertEqual(host.endings.last?.first?.phase, .cancelled)
        XCTAssertEqual(host.endings.count, 2)
    }

    @MainActor
    func testDiscreteScrollDuringDragKeepsOnlyCurrentContacts() throws {
        let host = SpatialEventHost(SpatialEventGesture(including: [.contacts, .scroll]))
        host.send(.buttonDown, button: 1)
        let drag = try XCTUnwrap(host.changes.first?.first)
        for _ in 0..<12 {
            host.send(.wheel)
            let active = try XCTUnwrap(host.changes.dropLast().last)
            XCTAssertEqual(active.count, 2)
            XCTAssertEqual(active[drag.id]?.timestamp, drag.timestamp)
            let wheel = try XCTUnwrap(active.first { $0.scroll != nil })
            XCTAssertEqual(wheel.pointer?.pressedButtons, [.secondary])
            XCTAssertEqual(wheel.scroll?.delta.y, 10)
            XCTAssertEqual(host.changes.last?[wheel.id]?.phase, .ended)
            XCTAssertEqual(host.changes.last?[wheel.id]?.scroll?.delta, .zero)
        }
        host.send(.move)
        XCTAssertEqual(host.changes.last?.count, 1)
        XCTAssertEqual(host.changes.last?.first?.id, drag.id)
        host.controller.resetGestureHandlers()
        XCTAssertEqual(host.endings.first?[drag.id]?.phase, .cancelled)
        host.send(.buttonUp, button: 1)
        XCTAssertEqual(host.endings.count, 1)
    }

    @MainActor
    func testWheelSubscriptionOnlyCapturesTheHitBranch() throws {
        let point = CGPoint(x: 210, y: 120)
        for mask: SpatialEventMask in [.contacts, .hover, .scroll, .all] {
            let host = SpatialEventHost { log in
                ScrollView(.vertical) {
                    Color.blue
                        .frame(width: 160, height: 500)
                        .contentShape(Rectangle())
                        .gesture(SpatialEventGesture(including: mask)
                            .onChanged { log.changes.append($0) })
                }
                .frame(width: 200, height: 160)
            }
            let binding = try XCTUnwrap(host.controller.gestureEnvironment.eventBinding(
                at: point,
                accepting: SystemWheelEvent.self
            ))
            let parent = try XCTUnwrap(binding.responder as? HostingScrollViewResponder)
            host.send(.wheel, at: point, delta: CGPoint(x: 0, y: -40))
            host.update()
            let scroll = try XCTUnwrap(parent.hostContainer?.scrollView)
            let offset = try XCTUnwrap(scroll.pendingContext).contentOffset.y
            let captured = mask.contains(.scroll)
            XCTAssertEqual(offset, captured ? 0 : 40, accuracy: 0.001)
            XCTAssertEqual(host.changes.count, captured ? 1 : 0)
        }
        let covered = SpatialEventHost { log in
            ZStack {
                Color.blue.gesture(SpatialEventGesture(including: .all)
                    .onChanged { log.changes.append($0) })
                Color.red.gesture(TapGesture())
            }
        }
        covered.send(.move, at: point)
        covered.send(.wheel, at: point)
        XCTAssertTrue(covered.changes.isEmpty)
    }

    @MainActor
    func testHoverRemovalAndResetReleaseTheirBindings() throws {
        let host = SpatialEventHost { log in RemovingHoverSurface(log: log) }
        host.send(.move)
        XCTAssertEqual(host.changes.count, 1)
        host.update()
        host.send(.move)
        host.send(.exited)
        XCTAssertEqual(host.changes.count, 1)
        let other = SpatialEventHost(SpatialEventGesture(including: .all))
        other.send(.move)
        let hover = try XCTUnwrap(other.changes.last?.first)
        other.controller.resetGestureHandlers()
        XCTAssertEqual(other.endings.first?[hover.id]?.phase, .cancelled)
        other.send(.wheel, data: ScrollEventData(phase: .began))
        let wheel = try XCTUnwrap(other.changes.last?.first)
        other.controller.resetGestureHandlers()
        XCTAssertEqual(other.endings.last?[wheel.id]?.phase, .cancelled)
        XCTAssertEqual(other.endings.last?[wheel.id]?.scroll?.delta, .zero)
        other.send(.wheel, data: ScrollEventData(phase: .ended))
        XCTAssertEqual(other.endings.count, 2)
    }
}

private struct RemovingHoverSurface: View {
    @State private var visible = true
    let log: SpatialEventLog

    var body: some View {
        if visible {
            Color.blue
                .contentShape(Rectangle())
                .gesture(SpatialEventGesture(including: .hover).onChanged {
                    log.changes.append($0)
                    visible = false
                })
        } else {
            Color.red
        }
    }
}

private final class SpatialEventLog: @unchecked Sendable {
    var changes: [SpatialEventCollection] = []
    var endings: [SpatialEventCollection] = []
}

private struct SpatialEventRoot: View {
    let gesture: SpatialEventGesture
    let log: SpatialEventLog

    var body: some View {
        Color.blue
            .frame(width: 200, height: 100)
            .contentShape(Rectangle())
            .gesture(gesture.onChanged { log.changes.append($0) }
                .onEnded { log.endings.append($0) })
            .frame(width: 300, height: 160)
            .modifier(_CoordinateSpaceModifier(name: "outer"))
            .frame(width: 420, height: 240)
    }
}

@MainActor
private final class SpatialEventHost {
    private let log = SpatialEventLog()
    let controller: WindowController
    private var tick: Double = 0

    var changes: [SpatialEventCollection] { log.changes }
    var endings: [SpatialEventCollection] { log.endings }

    convenience init(_ gesture: SpatialEventGesture = SpatialEventGesture()) {
        self.init { SpatialEventRoot(gesture: gesture, log: $0) }
    }

    init<Content: View>(_ makeContent: (SpatialEventLog) -> Content) {
        controller = WindowController(content: makeContent(log),
                                      scene: WindowKey(namespace: .app,
                                                       sceneID: SceneID(Content.self)))
        update()
    }

    func update() {
        var redraw = false
        controller.updateView(tick: UInt64(tick),
                              delta: tick == 0 ? 0 : 1 / 60,
                              date: controller.date,
                              contentSize: CGSize(width: 420, height: 240),
                              redraw: &redraw) { _, _ in }
    }

    func clear() {
        log.changes.removeAll()
        log.endings.removeAll()
    }

    func send(
        _ type: MouseEventType,
        device: MouseEventDevice = .genericMouse,
        id: Int = 0,
        button: Int = 0,
        at point: CGPoint = CGPoint(x: 130, y: 95),
        modifiers: KeyboardModifierFlags = [],
        clicks: Int = 0,
        delta: CGPoint = CGPoint(x: 0, y: 10),
        data: ScrollEventData? = nil
    ) {
        tick += 1
        let event = VVD.MouseEvent(type: type,
                                   device: device,
                                   deviceID: id,
                                   buttonID: button,
                                   clickCount: clicks,
                                   modifiers: modifiers,
                                   location: point,
                                   delta: delta,
                                   tilt: CGPoint(x: 0.75, y: 0.5),
                                   pressure: 2,
                                   timestamp: tick,
                                   scrollData: data,
                                   touchData: TouchEventData(majorRadius: 3,
                                                             majorRadiusTolerance: 1,
                                                             maximumPossiblePressure: 4))
        controller.onMouseEvent(event: event, at: Time(seconds: tick))
    }
}
