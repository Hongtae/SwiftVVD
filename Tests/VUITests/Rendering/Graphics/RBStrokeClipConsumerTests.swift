import Foundation
import VVD
import XCTest
@testable import VUI

final class RBStrokeClipConsumerTests: XCTestCase {
    private struct Action: Decodable {
        var method: String
        var position: [Float]?
        var attribute: [Float]?
        var direction: [Float]?
        var kind: Int?
        var join: Int16?
        var closed: Int?
        var points: [[Float]]?

        var event: [UInt32] {
            let code: UInt32
            let values: [Float]
            switch method {
            case "moveto":
                code = 1
                values = position! + attribute! + [0]
            case "lineto":
                code = 2
                values = position! + attribute! + [Float(join!)]
            case "skipto":
                code = 3
                values = position! + attribute! + [0]
            case "tangent":
                code = 4
                values = direction! + [Float(kind!), 0, 0]
            case "closepath":
                code = 5
                values = [Float(join!), 0, 0, 0, 0]
            default: preconditionFailure("Unexpected consumer event")
            }
            return [code] + values.map(\.bitPattern)
        }
    }

    private struct Step: Decodable {
        let input: Action
        let output: [Action]?
        let count: Int?
        let last: [Float]?
        let points: [[Float]]?
    }

    private struct Fixture: Decodable {
        let scene: Int
        let cap: Int
        let join: Int
        let clip: [Float]
        let flatness: Float
        let miter: Float
        let countScale: Float
        let initialTangents: [UInt32]
        let flat: [Step]
        let dash: [Step]
        let lines: [Step]
        let dashClip: [Float]?
        let pattern: [Float]?
        let phase: Float?

        var lineCap: CGLineCap { [CGLineCap.round, .square, .butt][cap] }
        var lineJoin: CGLineJoin { [CGLineJoin.miter, .round, .bevel][join] }
    }

    private struct Document: Decodable {
        let schema: Int
        let cases: [Fixture]
    }

    private final class Consumer: RBStrokeLineConsumer {
        var events: [[UInt32]] = []
        private func append(_ code: UInt32, _ values: [Float]) {
            events.append([code] + values.map(\.bitPattern))
        }
        func moveto(_ p: SIMD2<Float>, _ a: RBStroke.Point) {
            append(1, [p.x, p.y, a.radius, a.alpha, 0])
        }
        func lineto(_ p: SIMD2<Float>, _ a: RBStroke.Point, _ join: Int16) {
            append(2, [p.x, p.y, a.radius, a.alpha, Float(join)])
        }
        func skipto(_ p: SIMD2<Float>, _ a: RBStroke.Point) {
            append(3, [p.x, p.y, a.radius, a.alpha, 0])
        }
        func tangent(_ p: SIMD2<Float>, _ kind: Int) {
            append(4, [p.x, p.y, Float(kind), 0, 0])
        }
        func closepath(_ join: Int16) { append(5, [Float(join), 0, 0, 0, 0]) }
    }

    private func fixtures() throws -> [Fixture] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "stroke_clip_consumers", withExtension: "zst"))
        let output = OutputStream.toMemory()
        output.open()
        defer { output.close() }
        guard case .success = decompress(input: InputStream(data: try Data(contentsOf: url)),
                                         output: output, algorithm: .zstd) else {
            throw NSError(domain: "StrokeClipFixture", code: 1)
        }
        let data = try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        let document = try JSONDecoder().decode(Document.self, from: data)
        XCTAssertEqual(document.schema, 2)
        XCTAssertEqual(document.cases.map(\.scene), Array(0..<128))
        return document.cases
    }

    private func vector(_ values: [Float]) -> SIMD2<Float> { SIMD2(values[0], values[1]) }
    private func point(_ values: [Float]) -> RBStroke.Point { .init(radius: values[0], alpha: values[1]) }
    private func rect(_ values: [Float]) -> RBRect {
        .init(origin: vector(values), size: SIMD2(values[2], values[3]))
    }

    private func apply(_ action: Action, to consumer: any RBStrokeLineConsumer) {
        switch action.method {
        case "moveto": consumer.moveto(vector(action.position!), point(action.attribute!))
        case "lineto": consumer.lineto(vector(action.position!), point(action.attribute!), action.join!)
        case "skipto": consumer.skipto(vector(action.position!), point(action.attribute!))
        case "tangent": consumer.tangent(vector(action.direction!), action.kind!)
        case "closepath": consumer.closepath(action.join!)
        default: XCTFail("Unexpected line-consumer input \(action.method)")
        }
    }

    func testFlattenerPreservesEveryClippedConsumerCommand() throws {
        var operations = 0
        var outputs = 0
        for fixture in try fixtures() {
            let target = Consumer()
            var flattener = RBStrokeFlattener(consumer: target, lineCap: fixture.lineCap,
                                              lineJoin: fixture.lineJoin, miterLimit: fixture.miter,
                                              countScale: fixture.countScale, flatness: fixture.flatness,
                                              clip: rect(fixture.clip))
            for (index, step) in fixture.flat.enumerated() {
                target.events.removeAll(keepingCapacity: true)
                let action = step.input
                switch action.method {
                case "moveto": flattener.moveto(vector(action.position!), point(action.attribute!))
                case "lineto": flattener.lineto(vector(action.position!), point(action.attribute!))
                case "cubeto":
                    let p = action.points!
                    XCTAssertTrue(flattener.cubeto(vector(p[0]), vector(p[1]), vector(p[2]), point(action.attribute!)))
                case "quadto":
                    let p = action.points!
                    XCTAssertTrue(flattener.quadto(vector(p[0]), vector(p[1]), point(action.attribute!)))
                case "closepath": flattener.closepath()
                case "endpath": flattener.endpath()
                default: XCTFail("Unexpected flattening input")
                }
                let expected = try XCTUnwrap(step.output)
                XCTAssertEqual(target.events, expected.map(\.event), "scene \(fixture.scene), operation \(index) \(action.method)")
                operations += 1
                outputs += target.events.count
            }
        }
        XCTAssertEqual(operations, 664)
        XCTAssertEqual(outputs, 1636)
    }

    func testDasherPreservesClipCursorAndEveryConsumerCommand() throws {
        var operations = 0
        var outputs = 0
        for fixture in try fixtures() where !fixture.dash.isEmpty {
            let target = Consumer()
            try fixture.pattern!.withUnsafeBufferPointer { pattern in
                let dasher = try XCTUnwrap(RBStrokeDasher(consumer: target, pattern: pattern,
                                                        phase: fixture.phase!, clip: rect(fixture.dashClip!)))
                for (index, step) in fixture.dash.enumerated() {
                    target.events.removeAll(keepingCapacity: true)
                    apply(step.input, to: dasher)
                    XCTAssertEqual(target.events, try XCTUnwrap(step.output).map(\.event),
                                   "scene \(fixture.scene), operation \(index) \(step.input.method)")
                    operations += 1
                    outputs += target.events.count
                }
            }
        }
        XCTAssertEqual(operations, 1136)
        XCTAssertEqual(outputs, 8290)
    }

    func testRetainedPathMapConnectsPlainAndDashedConsumers() throws {
        // Check mapped operands and the resulting events.
        // The complete path goes through the production mapper and Adaptor;
        // endpath must flush pending geometry before the borrowed scope ends.
        var cases = 0
        var outputs = 0
        for fixture in try fixtures() {
            var path = Path()
            func point(_ values: [Float]) -> CGPoint {
                CGPoint(x: CGFloat(values[0]), y: CGFloat(values[1]))
            }
            let radius = try XCTUnwrap(fixture.flat.first?.input.attribute?.first)
            for step in fixture.flat {
                let action = step.input
                if let attribute = action.attribute {
                    XCTAssertEqual(attribute, [radius, 1])
                }
                switch action.method {
                case "moveto": path.move(to: point(action.position!))
                case "lineto": path.addLine(to: point(action.position!))
                case "quadto":
                    let p = action.points!
                    path.addQuadCurve(to: point(p[1]), control: point(p[0]))
                case "cubeto":
                    let p = action.points!
                    path.addCurve(to: point(p[2]), control1: point(p[0]), control2: point(p[1]))
                case "closepath": path.closeSubpath()
                case "endpath": break
                default: XCTFail("Unexpected mapped path input")
                }
            }
            let target = Consumer()
            let pattern = fixture.pattern ?? []
            let mapped = pattern.withUnsafeBufferPointer { pattern in
                path.withRBPath { path in
                    RBStroke.flattenPoints(path, transform: .identity, width: radius * 2,
                        lineCap: fixture.lineCap, lineJoin: fixture.lineJoin,
                        miterLimit: fixture.miter, flatness: fixture.flatness,
                        clip: rect(fixture.dashClip ?? fixture.clip), pattern: pattern,
                        phase: fixture.phase ?? 0, consumer: target)
                }
            }
            XCTAssertTrue(mapped, "scene \(fixture.scene)")
            let steps = fixture.dash.isEmpty ? fixture.flat : fixture.dash
            let expected = try steps.flatMap { try XCTUnwrap($0.output).map(\.event) }
            XCTAssertEqual(target.events, expected, "mapped scene \(fixture.scene)")
            cases += 1
            outputs += target.events.count
        }
        XCTAssertEqual(cases, 128)
        XCTAssertEqual(outputs, 8790)
    }

    private func words(_ point: RBStroke.LinePoint) -> [UInt32] {
        [point.position.x.bitPattern, point.position.y.bitPattern, point.radius.bitPattern,
         UInt32(point.alpha.bitPattern) | UInt32(UInt16(bitPattern: point.join)) << 16]
    }

    private func words(_ values: [Float]) -> [UInt32] {
        words(.init(position: vector(values), radius: values[2], alpha: Float16(values[3]), join: Int16(values[4])))
    }

    func testStrokeLinesPreservesSkipResumeAndFinishingPoints() throws {
        var operations = 0
        var fullBuffers = 0
        for fixture in try fixtures() {
            let lines = RBStrokeLines(lineCap: fixture.lineCap, pixelScale: fixture.scene < 64 ? 1 : 2)
            // Replay the sampled receiver inputs. A clipped leading segment
            // can leave tangent storage unwritten until after closepath.
            // Its captured bits are input state, not default tangent values.
            let initial = fixture.initialTangents.map { Float(bitPattern: $0) }
            XCTAssertEqual(initial.count, 4)
            lines.tangent(SIMD2(initial[0], initial[1]), 0)
            lines.tangent(SIMD2(initial[2], initial[3]), 1)
            for (index, step) in fixture.lines.enumerated() {
                if step.input.method == "finish_subpath" {
                    lines.finishSubpath(closed: step.input.closed != 0, join: step.input.join!)
                } else {
                    apply(step.input, to: lines)
                }
                let message = "scene \(fixture.scene), operation \(index) \(step.input.method)"
                if let count = step.count { XCTAssertEqual(lines.points.count, count, message) }
                if let last = step.last {
                    XCTAssertEqual(try XCTUnwrap(lines.points.last).position, vector(last), message)
                    XCTAssertEqual(words(try XCTUnwrap(lines.points.last)), words(last), message)
                }
                if let points = step.points {
                    XCTAssertEqual(lines.points.map(words), points.map(words), message)
                    fullBuffers += 1
                }
                operations += 1
            }
        }
        XCTAssertEqual(operations, 8918)
        XCTAssertEqual(fullBuffers, 1428)
    }
}
