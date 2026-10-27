import Foundation
import VVD
import XCTest
@testable import VUI

final class CGRectIntersectionTests: XCTestCase {
    private struct Fixture: Decodable {
        let inputs: [[String]]
        let outputs: [[String]]
    }

    func testCompleteIntersectionBounds() throws {
        let url = try XCTUnwrap(Bundle.module.url(
            forResource: "cg_rect_intersection", withExtension: "zst"))
        let input = try XCTUnwrap(InputStream(url: url))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: input,
                                         output: output, algorithm: .zstd) else {
            return XCTFail("Unable to decode rectangle bounds")
        }
        let data = try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        let fixture = try JSONDecoder().decode(Fixture.self, from: data)
        let rectangles = try fixture.inputs.map { words -> CGRect in
            let values = try words.map { word -> CGFloat in
                CGFloat(Double(bitPattern: try XCTUnwrap(UInt64(word, radix: 16))))
            }
            XCTAssertEqual(values.count, 4)
            return CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
        }
        XCTAssertEqual(rectangles.count, 40)
        XCTAssertEqual(fixture.outputs.count, rectangles.count * rectangles.count)
        for (left, a) in rectangles.enumerated() {
            for (right, b) in rectangles.enumerated() {
                let result = a.intersectionBounds(b)
                let actual = [result.origin.x, result.origin.y,
                              result.size.width, result.size.height]
                    .map { String(Double($0).bitPattern, radix: 16) }
                XCTAssertEqual(actual, fixture.outputs[left * rectangles.count + right],
                               "left \(left), right \(right)")
            }
        }
    }
}
