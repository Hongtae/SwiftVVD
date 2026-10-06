import Foundation
import VVD
import XCTest
@testable import VUI

final class RBProjectionROITests: XCTestCase {
    func testAlreadyUnboundedProjectionInputRemainsUnbounded() {
        let projection = RBProjectionMatrix([2, 0, 0, 0, 2, 0, 0, 0, 1])
        // Use infinite Float extents rather than CGRect.infinite, whose
        // finite Double sentinel overflows when entering the Float domain.
        let infinity: CGFloat = .infinity
        let inputs: [CGRect] = [
            RBRect.infinite.cgRect,
            CGRect(x: -infinity, y: -infinity, width: infinity, height: infinity),
            CGRect(x: 2, y: 3, width: infinity, height: 4),
            CGRect(x: 2, y: 3, width: 4, height: infinity)]
        let filter = GraphicsContext.Filter.projectionTransform(projection.projectionTransform)
        for rect in inputs {
            let actual = GraphicsContext.filterInputBounds(rect, filter: filter)
            XCTAssertEqual(actual, rect)
        }
    }

    func testPublicProjectionFilterUsesFloatInputRegionAndRejectsNegativeDepth() {
        let matrices: [[Float]] = [
            [1, 0, 0.025, 0, 1, -0.01, 0, 0, 1],
            [1.25, 0.125, 0.025, 0.25, 0.75, -0.01, 1, 2, 1],
            [1, 0, 0, 0, 1, 0, 0, 0, 2],
            [1, 0, 0, 0, 1, 0, 0, 0, 0],
            [1, 0, 0, 0, 1, 0, 0, 0, -1],
            [1, 0, -0.25, 0, 1, 0.125, 0, 0, 1],
            [0, 0, 0.025, 0, 0, -0.01, 0, 0, 1],
            [1.25, 0.125, 0, 0.25, 0.75, 0, 1, 2, 1],
            [2, 0, 0, 0, 2, 0, 0, 0, 1]]
        let outputs: [[UInt32]] = [
            [0, 2147483648, 1114636289, 1107645781],
            [3230146040, 3239884591, 1111234180, 1108124982],
            [0, 2147483648, 1111490560, 1109393408],
            [4278190079, 4278190079, 2139095039, 2139095039],
            [4278190079, 4278190079, 2139095039, 2139095039],
            [4278190079, 4278190079, 2139095039, 2139095039],
            [4278190079, 4278190079, 2139095039, 2139095039],
            [3233374490, 3233663753, 1103825108, 1106717731],
            [4278190079, 4278190079, 2139095039, 2139095039]]
        let viewport = CGRect(x: 0, y: 0, width: 24, height: 20)
        for (index, matrix) in matrices.enumerated() {
            let list = RBDisplayList(viewport: viewport)
            var context = GraphicsContext(recording: list, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
            if index == 8 {
                let failed = RBProjectionMatrix([1, 0, 0, 0, 1, 0, 0, 0, -1])
                context.addFilter(.projectionTransform(failed.projectionTransform))
            }
            context.addFilter(.projectionTransform(RBProjectionMatrix(matrix).projectionTransform))
            let rect = context.clipBoundingRect
            let actual = [rect.origin.x, rect.origin.y, rect.width, rect.height].map(Float.init)
            XCTAssertEqual(actual, outputs[index].map(Float.init(bitPattern:)), "input \(index)")
        }
    }

    private struct PointSample: Decodable {
        let input, output: [UInt32]
        let success: Bool
    }

    private struct Sample: Decodable {
        let id: String
        let rect, matrix, output: [UInt32]
        let success: Bool
        let points: [PointSample]
    }

    func testProjectionInputSolverPreservesFloatDepthAndFailureContracts() throws {
        let output = OutputStream.toMemory()
        let data = try XCTUnwrap(Data(base64Encoded: Self.reference, options: .ignoreUnknownCharacters))
        guard case .success = decompress(input: InputStream(data: data), output: output, algorithm: .zstd) else {
            throw NSError(domain: "Projection ROI fixture", code: 1)
        }
        let samples = try JSONDecoder().decode([Sample].self,
            from: XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
        XCTAssertEqual(samples.count, 494)
        func check(_ actual: [Float], _ expected: [UInt32], _ message: String) {
            for (index, bits) in expected.enumerated() {
                if Float(bitPattern: bits).isNaN {
                    XCTAssertTrue(actual[index].isNaN, message)
                } else {
                    XCTAssertEqual(actual[index].bitPattern, bits, "\(message), lane \(index)")
                }
            }
        }
        for sample in samples {
            let input = sample.rect.map(Float.init(bitPattern:))
            var rect = RBRect(origin: SIMD2(input[0], input[1]), size: SIMD2(input[2], input[3]))
            let matrix = RBProjectionMatrix(sample.matrix.map(Float.init(bitPattern:)))
            XCTAssertEqual(rect.unapply(matrix), sample.success, sample.id)
            check([rect.origin.x, rect.origin.y, rect.size.x, rect.size.y], sample.output, sample.id)
            if !sample.success {
                XCTAssertEqual([rect.origin.x, rect.origin.y, rect.size.x, rect.size.y].map(\.bitPattern),
                               sample.rect, sample.id)
            }
            for (index, expected) in sample.points.enumerated() {
                let coordinates = expected.input.map(Float.init(bitPattern:))
                var point = SIMD2(coordinates[0], coordinates[1])
                XCTAssertEqual(matrix.unapply(to: &point), expected.success, "\(sample.id), point \(index)")
                check([point.x, point.y], expected.output, "\(sample.id), point \(index)")
            }
            XCTAssertEqual(matrix.values.map(\.bitPattern), sample.matrix, sample.id)
        }
    }

    private static let reference = """
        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
        """

}
