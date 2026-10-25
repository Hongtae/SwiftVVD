import Foundation
import XCTest
import VVD

// Shared portable SFNT input reconstruction for source and bitmap guards.
struct GlyphFontFixture: Decodable {
    struct Table: Decodable {
        struct Patch: Decodable {
            let offset: Int
            let data: Data
        }
        let tag: UInt32
        let data: Data?
        let patches: [Patch]?
    }
    let name: String
    let path: String
    let baseSHA256: String
    let sha256: String
    let signature: UInt32?
    let tables: [Table]?

    private func uint(_ bytes: [UInt8], _ offset: Int, _ count: Int) -> UInt32 {
        bytes[offset..<(offset + count)].reduce(0) { $0 << 8 | UInt32($1) }
    }

    private func checksum(_ bytes: [UInt8]) -> UInt32 {
        var result: UInt32 = 0
        for offset in stride(from: 0, to: bytes.count, by: 4) {
            var word: UInt32 = 0
            for i in 0..<4 { word = word << 8 | (offset + i < bytes.count ? UInt32(bytes[offset + i]) : 0) }
            result &+= word
        }
        return result
    }

    func data() throws -> Data {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        root.appendPathComponent("Sources/VUI/Resources/Fonts")
        let sourcePath = path.hasPrefix("/") ? URL(fileURLWithPath: path) : root.appendingPathComponent(path)
        let original = try Data(contentsOf: sourcePath)
        XCTAssertEqual(SHA256.hash(data: original).string, baseSHA256)
        guard let tables = tables else { return original }
        let bytes = Array(original)
        var base: [UInt32: [UInt8]] = [:]
        for i in 0..<Int(uint(bytes, 4, 2)) {
            let entry = 12 + i * 16
            let offset = Int(uint(bytes, entry + 8, 4))
            let count = Int(uint(bytes, entry + 12, 4))
            base[uint(bytes, entry, 4)] = Array(bytes[offset..<(offset + count)])
        }
        var output = [UInt8](repeating: 0, count: 12 + tables.count * 16)
        func store(_ value: UInt32, _ offset: Int, _ count: Int = 4) {
            for i in 0..<count { output[offset + i] = UInt8(truncatingIfNeeded: value >> ((count - i - 1) * 8)) }
        }
        store(try XCTUnwrap(signature), 0)
        let selector = tables.count.bitWidth - tables.count.leadingZeroBitCount - 1
        let search = 16 << selector
        store(UInt32(tables.count), 4, 2)
        store(UInt32(search), 6, 2)
        store(UInt32(selector), 8, 2)
        store(UInt32(tables.count * 16 - search), 10, 2)
        var head = 0
        for (i, table) in tables.enumerated() {
            var value = try table.data.map(Array.init) ?? XCTUnwrap(base[table.tag])
            for patch in table.patches ?? [] {
                value.replaceSubrange(patch.offset..<(patch.offset + patch.data.count), with: patch.data)
            }
            while !output.count.isMultiple(of: 4) { output.append(0) }
            let offset = output.count
            if table.tag == 0x6865_6164 {
                value.replaceSubrange(8..<12, with: [0, 0, 0, 0])
                head = offset
            }
            output.append(contentsOf: value)
            let entry = 12 + i * 16
            store(table.tag, entry)
            store(checksum(value), entry + 4)
            store(UInt32(offset), entry + 8)
            store(UInt32(value.count), entry + 12)
        }
        XCTAssertGreaterThan(head, 0)
        store(0xb1b0_afba &- checksum(output), head + 8)
        return Data(output)
    }

}
