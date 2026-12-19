import XCTest
@testable import VEditor
@testable import VUI
@testable import VVD

final class ViewportNavigationTests: XCTestCase {
    @MainActor
    func testDragCaptureReleaseAndFocusLoss() throws {
        let host = NavigationHost()
        let start = CGPoint(x: 80, y: 110)
        let end = CGPoint(x: 440, y: 85)
        var camera = ViewportCamera()
        for button in [0, 3, 4, 7] {
            host.send(.buttonDown, button, start)
            host.send(.move, button, end)
            host.send(.buttonUp, button, end)
        }
        XCTAssertEqual(host.camera, camera)

        host.send(.buttonDown, 1, start)
        host.send(.move, 1, end)
        camera.orbit(by: CGSize(width: 360, height: -25), in: host.size)
        XCTAssertEqual(host.camera, camera)
        host.send(.buttonUp, 1, end)
        host.send(.move, 1, start)
        XCTAssertEqual(host.camera, camera)

        host.send(.buttonDown, 2, start)
        host.send(.buttonUp, 2, end)
        camera.pan(from: start, to: end, in: host.size)
        XCTAssertEqual(host.camera, camera)
        host.send(.buttonDown, 1, start)
        host.controller.resetGestureHandlers()
        host.send(.move, 1, end)
        host.send(.buttonUp, 1, end)
        XCTAssertEqual(host.camera, camera)
    }

    @MainActor
    func testWheelDeltaIsNotReplayedByOtherContacts() {
        let host = NavigationHost()
        let a = CGPoint(x: 80, y: 110)
        let b = CGPoint(x: 112, y: 120)
        let wheel = ScrollEventData(phase: .began, source: .finger, isPrecise: true)
        host.send(.buttonDown, 1, a)
        host.send(.wheel, 2, a, dy: 24, scroll: wheel)
        var camera = ViewportCamera()
        camera.zoom(by: 1.12)
        XCTAssertEqual(host.camera, camera)
        host.send(.move, 1, b)
        camera.orbit(by: CGSize(width: 32, height: 10), in: host.size)
        XCTAssertEqual(host.camera, camera)
        host.send(.buttonUp, 1, b)
        host.send(.wheel, 2, b, scroll: ScrollEventData(phase: .ended))
        XCTAssertEqual(host.camera, camera)

        #if os(Windows)
        let delta = -60.0
        #elseif os(macOS)
        let delta = -1.0
        #else
        let delta = -24.0
        #endif
        host.send(.wheel, 2, b, dy: delta, scroll: ScrollEventData(source: .wheel))
        XCTAssertEqual(host.camera.distance, 16, accuracy: 1e-10)
    }

    @MainActor
    func testPinchKeepsTheOriginalPairAndWaitsForRelease() {
        let host = NavigationHost()
        let a = CGPoint(x: 100, y: 130)
        let b = CGPoint(x: 200, y: 130)
        let c = CGPoint(x: 125, y: 150)
        host.touch(.buttonDown, 1, CGPoint(x: 90, y: 130))
        host.touch(.move, 1, a)
        var start = ViewportCamera()
        start.orbit(by: CGSize(width: 10, height: 0), in: host.size)
        XCTAssertEqual(host.camera, start)
        host.touch(.buttonDown, 2, b)
        host.touch(.buttonDown, 3, c)
        host.touch(.move, 2, CGPoint(x: 260, y: 130))
        host.touch(.move, 1, CGPoint(x: 60, y: 130))
        var expected = start
        expected.pan(from: CGPoint(x: 150, y: 130),
                     to: CGPoint(x: 160, y: 130),
                     in: host.size,
                     magnification: 2)
        XCTAssertEqual(host.camera, expected)
        host.touch(.cancelled, 2, b)
        host.touch(.move, 1, a)
        host.touch(.move, 3, b)
        host.touch(.buttonUp, 1, a)
        host.touch(.buttonUp, 3, b)
        XCTAssertEqual(host.camera, expected)
        host.touch(.buttonDown, 4, b)
        host.touch(.buttonUp, 4, c)
        expected.orbit(by: CGSize(width: -75, height: 20), in: host.size)
        XCTAssertEqual(host.camera, expected)
    }
}

@MainActor
private final class NavigationHost {
    private final class Input {
        let size = ViewportSize(points: CGSize(width: 400, height: 300), displayScale: 2)!
        var navigation = ViewportNavigation()

        func handle(_ events: SpatialEventCollection) {
            navigation.handle(events, in: size, displayScale: 2)
        }
    }

    private let input = Input()
    private var tick = 0.0
    let controller: WindowController
    var size: ViewportSize { input.size }
    var camera: ViewportCamera { input.navigation.camera }

    init() {
        let content = VUI.Color.blue
            .contentShape(VUI.Rectangle())
            .gesture(SpatialEventGesture(including: [.contacts, .scroll])
                .onChanged(input.handle)
                .onEnded(input.handle))
        controller = WindowController(content: content,
                                      scene: WindowKey(namespace: .app, sceneID: SceneID(Self.self)))
        controller.updateFrame(tick: 0,
                               delta: 0,
                               date: controller.date,
                               contentSize: size.points,
                               shouldDrawFrame: false) { _, _ in }
    }

    func touch(_ type: MouseEventType, _ id: Int, _ point: CGPoint) {
        send(type, 0, point, device: .touch, id: id)
    }

    func send(_ type: MouseEventType,
              _ button: Int,
              _ point: CGPoint,
              device: MouseEventDevice = .genericMouse,
              id: Int = 0,
              dy: CGFloat = 0,
              scroll: ScrollEventData? = nil) {
        tick += 1
        let event = VVD.MouseEvent(type: type,
                                   device: device,
                                   deviceID: id,
                                   buttonID: button,
                                   location: point,
                                   delta: CGPoint(x: 0, y: dy),
                                   timestamp: tick,
                                   scrollData: scroll)
        controller.onMouseEvent(event: event, at: Time(seconds: tick))
    }
}
