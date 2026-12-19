import Foundation
import Observation
import XCTest
@testable import VUI

final class GeometryActionTests: XCTestCase {
    @MainActor
    func testInitialChangeEqualityAndReplacement() {
        let state = GeometryActionState()
        let log = GeometryLog()
        let controller = WindowController(
            content: GeometrySurface(state: state, log: log),
            scene: WindowKey(namespace: .app, sceneID: SceneID(GeometrySurface.self))
        )
        var tick: UInt64 = 0
        func check(_ width: CGFloat, _ height: CGFloat, _ expected: [String]) {
            log.rows.removeAll()
            controller.updateFrame(tick: tick,
                                   delta: 1.0 / 60,
                                   date: controller.date,
                                   contentSize: CGSize(width: width, height: height),
                                   shouldDrawFrame: false) { _, _ in }
            tick += 1
            XCTAssertEqual(log.rows.sorted(), expected.sorted(), "Update \(tick)")
        }

        check(132, 70, ["one 13", "pair 13->13", "optional nil->nil", "read 70", "appear"])
        state.addition = 4
        check(132, 70, ["read 74"])
        check(132, 86, ["read 90"])
        check(139, 70, ["read 74"])
        check(156, 70, ["one 15", "pair 13->15", "optional nil->Optional(1)"])
        check(130, 70, ["one 13", "pair 15->13", "optional Optional(1)->nil"])
        state.identity = 2
        check(130, 70, ["one 13", "pair 13->13", "optional nil->nil", "read 74", "appear"])
        for _ in 0..<8 {
            check(130, 70, [])
        }
    }

    func testGeometryCycleHistoryBelongsToTheCurrentUpdate() {
        let host = GraphHost()
        host.data.withCurrent {
            var detector = ValueCycleDetector<Int?>()
            func accept(_ n: Int?) -> Bool {
                detector.dispatch(value: n, label: "geometry", isDebug: true)
            }
            XCTAssertTrue(accept(nil))
            XCTAssertTrue(accept(1))
            XCTAssertTrue(accept(2))
            XCTAssertFalse(accept(nil))
            XCTAssertTrue(accept(3))
            XCTAssertTrue(accept(nil))
            XCTAssertFalse(accept(3))
            host.data.updateSeed += 1
            XCTAssertTrue(accept(3))
            XCTAssertFalse(accept(3))
            detector.reset()
            XCTAssertTrue(accept(3))
        }
    }

    @MainActor
    func testMountingWindowMenuUpdatesSceneMeasurements() {
        let log = GeometryLog()
        let scene = Color.blue
            .onGeometryChange(for: Int.self) { Int($0.size.height) } action: { height in
                log.rows.append("height \(height)")
            }
            .onAppear { log.rows.append("appear") }
            .onDisappear { log.rows.append("disappear") }
        let controller = WindowController(
            content: HSplitView {
                Color.gray.frame(width: 80)
                scene
            },
            scene: WindowKey(namespace: .app, sceneID: SceneID(Self.self))
        )
        var tick: UInt64 = 0
        func advance(_ height: CGFloat) {
            log.rows.removeAll()
            for _ in 0..<3 {
                controller.updateFrame(tick: tick,
                                       delta: 1 / 60,
                                       date: controller.date,
                                       contentSize: CGSize(width: 320, height: height),
                                       shouldDrawFrame: false) { _, _ in }
                tick += 1
            }
        }
        advance(240)
        XCTAssertEqual(log.rows.sorted(), ["appear", "height 240"])

        // Adding the menu replaces the root branch. The new pane must
        // receive both its initial size and subsequent layout changes.
        controller.setWindowCommandMenuPresenter(WindowCommandMenuPresenter())
        advance(240)
        XCTAssertEqual(log.rows.sorted(), ["appear", "disappear", "height 212"])
        advance(360)
        XCTAssertEqual(log.rows, ["height 332"])
        advance(360)
        XCTAssertTrue(log.rows.isEmpty)
        controller.setWindowCommandMenuPresenter(nil)
        advance(360)
        XCTAssertEqual(log.rows.sorted(), ["appear", "disappear", "height 360"])
    }

    @MainActor
    func testCallbackCanUpdateStateAfterLayout() {
        let log = GeometryLog()
        let controller = WindowController(
            content: GeometryFeedback(log: log),
            scene: WindowKey(namespace: .app, sceneID: SceneID(GeometryFeedback.self))
        )
        for tick in 0..<6 {
            controller.updateFrame(tick: UInt64(tick),
                                   delta: 1.0 / 60,
                                   date: controller.date,
                                   contentSize: CGSize(width: 310, height: 110),
                                   shouldDrawFrame: false) { _, _ in }
        }
        XCTAssertEqual(log.rows, ["110->110", "110->130", "130->150"])
    }
}

@Observable
private final class GeometryActionState: @unchecked Sendable {
    var identity = 1
    var addition = 0
}

private final class GeometryLog {
    var rows: [String] = []
}

private struct GeometrySurface: View {
    let state: GeometryActionState
    let log: GeometryLog

    var body: some View {
        Color.blue
            .onGeometryChange(for: Int.self) { Int($0.size.width / 10) }
                action: { v in log.rows.append("one \(v)") }
            .onGeometryChange(for: Int.self) { Int($0.size.width / 10) }
                action: { a, b in log.rows.append("pair \(a)->\(b)") }
            .onGeometryChange(for: Int?.self) { p in p.size.width >= 145 ? 1 : nil }
                action: { a, b in log.rows.append("optional \(String(describing: a))->\(String(describing: b))") }
            .onGeometryChange(for: Int.self) { [state] p in
                Int(p.size.height) + state.addition
            } action: { v in log.rows.append("read \(v)") }
            .onAppear { log.rows.append("appear") }
            .id(state.identity)
    }
}

private struct GeometryFeedback: View {
    let log: GeometryLog
    @State private var width = 110

    var body: some View {
        Color.blue
            .onGeometryChange(for: Int.self) { Int($0.size.width) } action: { old, new in
                log.rows.append("\(old)->\(new)")
                if new < 150 { width = new + 20 }
            }
            .frame(width: CGFloat(width), height: 50)
    }
}
