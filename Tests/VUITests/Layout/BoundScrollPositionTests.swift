import Foundation
import Observation
import XCTest
@testable import VUI

final class BoundScrollPositionTests: XCTestCase {
    @MainActor
    func testIdleRequestsWithContentChangesAndRepeatedEdges() {
        let model = PositionModel()
        let controller = WindowController(
            content: PositionSurface(model: model),
            scene: WindowKey(namespace: .app, sceneID: SceneID(PositionSurface.self))
        )
        func scrollHost(_ responder: ViewResponder) -> HostingScrollViewResponder? {
            if let host = responder as? HostingScrollViewResponder { return host }
            for child in responder.children {
                if let host = scrollHost(child) { return host }
            }
            return nil
        }
        var tick: UInt64 = 0
        func check(_ expected: CGFloat, line: UInt = #line) {
            for _ in 0..<5 {
                controller.updateFrame(tick: tick,
                                       delta: 1.0 / 60,
                                       date: controller.date.addingTimeInterval(Double(tick) / 60),
                                       contentSize: CGSize(width: 220, height: 120),
                                       shouldDrawFrame: false) { _, _ in }
                tick += 1
            }
            guard let root = controller.responderNode as? MultiViewResponder,
                  let context = scrollHost(root)?.hostContainer?.scrollView.pendingContext else {
                XCTFail("Missing mounted scroll view", line: line)
                return
            }
            XCTAssertEqual(context.contentOffset.y, expected, accuracy: 0.001, line: line)
            XCTAssertEqual(model.offset, expected, accuracy: 0.001, line: line)
            XCTAssertEqual(model.phase, .idle, line: line)
            XCTAssertFalse(model.position.isPositionedByUser, line: line)
            XCTAssertNil(_AGGraph.current, line: line)
        }

        check(0)
        model.position.scrollTo(edge: .bottom)
        check(200)
        model.count += 1
        model.position.scrollTo(edge: .top)
        check(0)
        model.position.scrollTo(y: 63)
        check(63)
        model.position.scrollTo(edge: .top)
        check(0)
        let previous = model.position
        model.position.scrollTo(edge: .top)
        XCTAssertNotEqual(previous, model.position)
        check(0)
        model.position.scrollTo(edge: .bottom)
        check(240)
        model.count += 1
        check(240)
        model.position.scrollTo(edge: .top)
        check(0)
        model.position.scrollTo(x: 0)
        check(0)
        model.position.scrollTo(point: CGPoint(x: 0, y: 31))
        check(31)
        model.position.scrollTo(edge: .top)
        check(0)
    }
}

@Observable private final class PositionModel {
    var position = ScrollPosition()
    var count = 8
    var offset: CGFloat = 0
    var phase = ScrollPhase.idle
}

private struct PositionSurface: View {
    @Bindable var model: PositionModel

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(0..<model.count, id: \.self) { id in
                    Color.blue.frame(height: 40).id(id)
                }
            }
        }
        .scrollPosition($model.position)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, value in
            model.offset = value
        }
        .onScrollPhaseChange { _, phase in
            model.phase = phase
        }
    }
}
