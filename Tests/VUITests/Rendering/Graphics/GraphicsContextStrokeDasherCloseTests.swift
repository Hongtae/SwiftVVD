import XCTest
@testable import VUI

final class GraphicsContextStrokeDasherCloseTests: XCTestCase {
    private final class Consumer: RBStrokeLineConsumer {
        enum Event: Equatable {
            case close(Int16)
            case move(SIMD2<Float>, Float, Float)
            case line(SIMD2<Float>, Float, Float, Int16)
            case tangent(SIMD2<Float>, Int)
        }
        var events: [Event] = []

        func closepath(_ join: Int16) { events.append(.close(join)) }
        func moveto(_ position: SIMD2<Float>, _ attribute: RBStroke.Point) {
            events.append(.move(position, attribute.radius, attribute.alpha))
        }
        func lineto(_ position: SIMD2<Float>, _ attribute: RBStroke.Point, _ join: Int16) {
            events.append(.line(position, attribute.radius, attribute.alpha, join))
        }
        func skipto(_ position: SIMD2<Float>, _ attribute: RBStroke.Point) {
            XCTFail("Unexpected skipped segment in interior dash guard")
        }
        func tangent(_ direction: SIMD2<Float>, _ kind: Int) {
            events.append(.tangent(direction, kind))
        }
    }

    func testClosingActiveDashUsesLatestTangentAndResetsSeed() throws {
        let consumer = Consumer()
        try [Float(6), 4].withUnsafeBufferPointer { pattern in
            let dasher = try XCTUnwrap(RBStrokeDasher(consumer: consumer, pattern: pattern, phase: 0))
            let attribute = RBStroke.Point(radius: 3, alpha: 1)
            dasher.moveto(.zero, attribute)
            dasher.tangent(SIMD2(1, 2), 0)
            dasher.tangent(SIMD2(3, 4), 1)
            dasher.lineto(SIMD2(4, 0), .init(radius: 5, alpha: 0.5), 0)
            consumer.events.removeAll()
            dasher.closepath(2)
            XCTAssertEqual(consumer.events, [.tangent(SIMD2(1, 2), 1)])

            consumer.events.removeAll()
            dasher.lineto(SIMD2(2, 0), attribute, 0)
            XCTAssertEqual(consumer.events, [
                .tangent(SIMD2(2, 0), 0), .move(.zero, 3, 1),
                .line(SIMD2(2, 0), 3, 1, 0), .tangent(SIMD2(2, 0), 1)
            ])
        }
    }

    func testClosingGapRetainsTangentsAndRestartsOriginalPhase() throws {
        let consumer = Consumer()
        try [Float(6), 4].withUnsafeBufferPointer { pattern in
            let dasher = try XCTUnwrap(RBStrokeDasher(consumer: consumer, pattern: pattern, phase: 8))
            let attribute = RBStroke.Point(radius: 3, alpha: 1)
            dasher.moveto(.zero, attribute)
            dasher.tangent(SIMD2(1, 2), 0)
            dasher.tangent(SIMD2(3, 4), 1)
            dasher.lineto(SIMD2(1, 0), attribute, 0)
            consumer.events.removeAll()
            dasher.closepath(0)
            XCTAssertTrue(consumer.events.isEmpty)

            dasher.lineto(SIMD2(5, 0), attribute, 2)
            XCTAssertEqual(consumer.events, [
                .tangent(SIMD2(5, 0), 0), .move(SIMD2(2, 0), 3, 1),
                .line(SIMD2(5, 0), 3, 1, 2), .tangent(SIMD2(3, 4), 1)
            ])
        }
    }
}
