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

    init(_ gesture: SpatialEventGesture = SpatialEventGesture()) {
        controller = WindowController(content: SpatialEventRoot(gesture: gesture, log: log),
                                      scene: WindowKey(namespace: .app,
                                                       sceneID: SceneID(SpatialEventRoot.self)))
        var redraw = false
        controller.updateView(tick: 0,
                              delta: 0,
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
        modifiers: KeyboardModifierFlags = []
    ) {
        tick += 1
        let event = VVD.MouseEvent(type: type,
                                   device: device,
                                   deviceID: id,
                                   buttonID: button,
                                   modifiers: modifiers,
                                   location: point,
                                   delta: CGPoint(x: 0, y: 10),
                                   tilt: CGPoint(x: 0.75, y: 0.5),
                                   timestamp: tick)
        controller.onMouseEvent(event: event, at: Time(seconds: tick))
    }
}
