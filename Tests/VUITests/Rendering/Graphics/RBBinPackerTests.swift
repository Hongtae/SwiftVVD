import Foundation
import XCTest
import VVD
@testable import VUI

final class RBBinPackerTests: XCTestCase {
    private final class Payload {
        let identifier: Int
        init(_ identifier: Int) { self.identifier = identifier }
    }
    private struct State: Decodable {
        let area: Int32
        let mixed: Int
        let head: [Int]
    }
    private struct Packed: Decodable, Equatable {
        let size: [Int32]
        let mask: UInt32
        let key: UInt64
        let payload: Int
        let origin: [Int32]
    }
    private struct Bin: Decodable, Equatable {
        let size: [Int32]
        let key: UInt64
        let items: [Packed]
    }
    private struct Reference: Decodable {
        let maximum: [Int32]
        let items: [[Int64]]
        let stored: [Int32]
        let additions: [State]
        let result: State
        let bins: [Bin]
    }
    private func references() throws -> [Reference] {
        let output = OutputStream.toMemory()
        let input = InputStream(data: try XCTUnwrap(Data(base64Encoded: records)))
        guard case .success = decompress(input: input, output: output, algorithm: .zstd) else {
            throw NSError(domain: "Fixture", code: 1)
        }
        return try JSONDecoder().decode([Reference].self,
            from: XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
    }

    private func head(_ packer: RBBinPacker) throws -> [Int] {
        var result: [Int] = []
        var current = packer.items
        while let item = current {
            XCTAssertLessThan(result.count, 10000)
            guard result.count < 10000 else { break }
            result.append(try XCTUnwrap(item.payload as? Payload).identifier)
            current = item.next
        }
        return result
    }

    func testInitializedAdditionsAlignmentAndPackedLists() throws {
        let references = try references()
        XCTAssertEqual(references.count, 271)
        for (scene, reference) in references.enumerated() {
            let packer = RBBinPacker(maximum: SIMD2(reference.maximum[0], reference.maximum[1]))
            XCTAssertEqual([packer.maximum.x, packer.maximum.y], reference.stored)
            XCTAssertEqual(packer.area, 0)
            XCTAssertFalse(packer.hasMixedKeys)
            XCTAssertNil(packer.items)
            XCTAssertNil(packer.bins)
            for (position, item) in reference.items.enumerated() {
                packer.add(size: SIMD2(Int32(item[0]), Int32(item[1])), alignmentMask: UInt32(item[2]),
                           payload: Payload(position + 1), key: UInt64(item[3]))
                let expected = reference.additions[position]
                XCTAssertEqual(packer.area, expected.area, "scene \(scene), addition \(position)")
                XCTAssertEqual(packer.hasMixedKeys, expected.mixed != 0)
                XCTAssertEqual(try head(packer), expected.head)
                var node = packer.items
                while let value = node {
                    let identifier = try XCTUnwrap(value.payload as? Payload).identifier
                    let source = reference.items[identifier - 1]
                    XCTAssertEqual([value.size.x, value.size.y], [Int32(source[0]), Int32(source[1])])
                    XCTAssertEqual(value.alignmentMask, UInt32(source[2]))
                    XCTAssertEqual(value.key, UInt64(source[3]))
                    node = value.next
                }
            }
            packer.pack()
            XCTAssertEqual(packer.area, reference.result.area)
            XCTAssertEqual(packer.hasMixedKeys, reference.result.mixed != 0)
            XCTAssertEqual(try head(packer), reference.result.head)
            var actual: [Bin] = []
            var node = packer.bins
            while let bin = node {
                var items: [Packed] = []
                var current = bin.items
                while let item = current {
                    items.append(Packed(size: [item.size.x, item.size.y], mask: item.alignmentMask,
                        key: item.key, payload: try XCTUnwrap(item.payload as? Payload).identifier,
                        origin: [item.origin.x, item.origin.y]))
                    current = item.next
                }
                actual.append(Bin(size: [bin.size.x, bin.size.y], key: bin.key, items: items))
                node = bin.next
            }
            XCTAssertEqual(actual, reference.bins, "scene \(scene)")
            withExtendedLifetime(packer) { }
        }
    }

    private let records = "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"
}
