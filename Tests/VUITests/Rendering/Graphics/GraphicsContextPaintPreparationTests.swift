import Foundation
import XCTest
@testable import VUI

final class GraphicsContextPaintPreparationTests: XCTestCase {
    func testInitializedPaintPreparation() throws {
        let references: [(String, String)] = [
            ("00c000c000c0003c000000001101", "00c000c000c0003c"),
            ("003c0000003c003c000000000000", "003c0000003c003c"),
            ("00bc00bc00bc003c000000001101", "003c0000003c003c"),
            ("00bf00be00bd003c000000001101", "00bf00be00bd003c"),
            ("00be00be00be003c000000001101", "00be00be00be003c"),
            ("00bc00c000c0003c000000001101", "00bc00c000c0003c"),
            ("00c000bc00c0003c000000001101", "00c000bc00c0003c"),
            ("00c000c000bc003c000000001101", "00c000c000bc003c"),
            ("00bf00be00bd0038000000001101", "00bb00ba00b90038"),
            ("00bc00c000c00034000000001101", "00b400b800b80034"),
            ("00c000bc00c00034000000001101", "00b800b400b80034"),
            ("00c000c000bc0034000000001101", "00b800b800b40034"),
            ("dabd0fbd7abc003c000000001101", "dabd0fbd7abc003c"),
            ("0fbd0fbd0fbd003c000000001101", "0fbd0fbd0fbd003c"),
            ("dabd0fbd7abc0038000000001101", "dab90fb97ab80038"),
            ("003400340034003c000000000101", "4e384e384e38003c"),
            ("003d003d003d003c000000000101", "6b3c6b3c6b3c003c"),
            ("d0346c372e3a003c000000000101", "af38b039233b003c"),
            ("6c376c376c37003c000000000101", "b039b039b039003c"),
            ("003d00340034003c000000000101", "6b3c4e384e38003c"),
            ("0034003d0034003c000000000101", "4e386b3c4e38003c"),
            ("00340034003d003c000000000101", "4e384e386b3c003c"),
            ("d0346c372e3a0038000000000101", "af34b03523370038"),
            ("003d003400340034000000000101", "6b344e304e300034"),
            ("0034003d00340034000000000101", "4e306b344e300034"),
            ("00340034003d0034000000000101", "4e304e306b340034"),
            ("0038003a003c003c000000000101", "e5390e3b003c003c"),
            ("003a003a003a003c000000000101", "0e3b0e3b0e3b003c"),
            ("0038003a003c0038000000000101", "e5350e3700380038"),
            ("007e007e007e003c000000001101", "007e007e007e003c"),
            ("007e007e007e0038000000001101", "007e007e007e0038"),
            ("007e007e007e0034000000001101", "007e007e007e0034"),
            ("003800380038003c000000000101", "e539e539e539003c"),
            ("0038003800380038000000000101", "e535e535e5350038"),
            ("0038003800380034000000000101", "e531e531e5310034"),
            ("007e007e007e007e000000001101", "007e007e007e007e"),
            ("000000000000003c000000001101", "000000000000003c"),
            ("003c003c003c003c000000001101", "003c003c003c003c"),
            ("713771377137003c000000001101", "713771377137003c"),
            ("003800380038003c000000001101", "003800380038003c"),
            ("ce32ce32ce32003c000000001101", "ce32ce32ce32003c"),
            ("b939b939b939003c000000001101", "b939b939b939003c"),
            ("9f2c9f2c9f2c003c000000001101", "9f2c9f2c9f2c003c"),
            ("7137713771370038000000001101", "7133713371330038"),
            ("ce32ce32ce320034000000001101", "ce2ace2ace2a0034"),
            ("b939b939b9390034000000001101", "b931b931b9310034"),
            ("9f2c9f2c9f2c0034000000001101", "9f249f249f240034"),
            ("a139a139a139003c000000001101", "a139a139a139003c"),
            ("e339e339e339003c000000001101", "e339e339e339003c"),
            ("a139a139a1390038000000001101", "a135a135a1350038"),
        ]
        func bytes(_ hex: String) -> [UInt8] {
            stride(from: 0, to: hex.count, by: 2).map { offset in
                let start = hex.index(hex.startIndex, offsetBy: offset)
                let end = hex.index(start, offsetBy: 2)
                return UInt8(hex[start..<end], radix: 16)!
            }
        }
        for (index, reference) in references.enumerated() {
            let input = bytes(reference.0)
            let output = bytes(reference.1)
            let rgba = (0..<4).map { channel in
                Float(Float16(bitPattern: UInt16(input[channel * 2]) |
                    UInt16(input[channel * 2 + 1]) << 8))
            }
            XCTAssertEqual(Array(input[8..<12]), [0, 0, 0, 0])
            let source = RecordedColor(SIMD4(rgba),
                colorSpace: input[12] == 1 ? .linearSRGB : .sRGB)
            let actual = RBFill.Color(value: source).prepare(in: .sRGB)
            for channel in 0..<4 {
                let expected = UInt16(output[channel * 2]) | UInt16(output[channel * 2 + 1]) << 8
                XCTAssertEqual(actual[channel].bitPattern, expected,
                    "prepared paint input=\(index) channel=\(channel)")
            }
        }
    }
}
