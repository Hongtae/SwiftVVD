import Foundation
import Synchronization
import XCTest
@testable import VVD
@testable import VUI

final class RBGlyphFontServiceTests: XCTestCase {
    private let identifiers: [UInt32] = [36, 36, 37, 3, 0x10024]
    private let dilation = SIMD2<Double>(repeating: 0.027666665613651276)
    private let linear = SIMD4<Double>(12, 0, 0, 12)

    private struct Fixture: Decodable {
        struct Quantization: Decodable {
            let affine: [Double]
            let dilation: [Double]
            let levels: [UInt32]
        }
        struct Sample: Decodable {
            struct Bitmap: Decodable {
                let alias: Int
                let header: [UInt32]
                let bytes: [UInt8]
            }
            struct Strike: Decodable {
                let linear: [Double]
                let dilation: [Double]
                let age: UInt32
                let size: UInt64
                let aliases: [Int]
            }
            let index: Int
            let emSize: Double
            let variant: Double
            let resetBefore: Bool
            let maximum: UInt64
            let age: UInt32
            let size: UInt64
            let strikes: [Strike]
            let bitmaps: [Bitmap]
        }
        let version: Int
        let fontPath: String
        let fontSHA256: String
        let cases: [Sample]
        let quantization: [Quantization]
    }

    override func setUp() {
        super.setUp()
        GlyphFontCache.shared.reset()
        GlyphFontCache.shared.maximum.store(16_000_000, ordering: .relaxed)
    }

    override func tearDown() {
        GlyphFontCache.shared.reset()
        GlyphFontCache.shared.maximum.store(16_000_000, ordering: .relaxed)
        super.tearDown()
    }

    private func fixture() throws -> Fixture {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "glyph_font_service", withExtension: "json"))
        let value = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        XCTAssertEqual(value.version, 1)
        return value
    }

    private func input() throws -> RBGlyphFont {
        let fixture = try fixture()
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let path = root.appendingPathComponent("Sources/VUI/Resources/Fonts/" + fixture.fontPath)
        let data = try Data(contentsOf: path)
        XCTAssertEqual(SHA256.hash(data: data).string, fixture.fontSHA256)
        let font = try XCTUnwrap(VVD.Font(data: data))
        font.setPointSize(12, dpi: (72, 72))
        return try XCTUnwrap(RBGlyphFont.snapshot(font: font, scale: 1)).font
    }

    private func bitmaps(_ font: RBGlyphFont, device: RBDevice.Device,
                         translation: SIMD2<Double> = .zero, style: UInt32 = 0x43d) throws -> [GlyphBitmap] {
        let result = try device.withGlyphAccess(font: font, linear: linear, translation: translation,
                                              style: style, dilation: dilation) { lock in
            XCTAssertEqual(lock.quantization, SIMD2(3, 1))
            return try XCTUnwrap(lock.lockBitmaps(identifiers))
        }
        return try XCTUnwrap(result)
    }

    private func pixels(_ bitmap: GlyphBitmap) -> [UInt8] {
        (0..<Int(bitmap.info.rows)).flatMap { row in
            bitmap.bytes[row * bitmap.pitch..<row * bitmap.pitch + Int(bitmap.info.width)]
        }
    }

    private func header(_ bitmap: GlyphBitmap) -> [UInt32] {
        let info = bitmap.info
        return [bitmap.identifier, bitmap.style,
                UInt32(bitPattern: Int32(info.left)), UInt32(bitPattern: Int32(info.top)),
                info.width, info.rows, 8, UInt32(bitmap.pitch)]
    }

    func testBuilderQuantizationFromCompleteCapturedInputs() throws {
        let cases = try fixture().quantization
        XCTAssertEqual(cases.count, 112)
        let font = try input()
        let device = RBDevice(device: nil).rbDevice
        for sample in cases {
            let a = sample.affine
            let result = device.withGlyphAccess(
                font: font, linear: SIMD4(a[0], a[1], a[2], a[3]), translation: SIMD2(a[4], a[5]),
                dilation: SIMD2(sample.dilation[0], sample.dilation[1])) { lock in
                    XCTAssertEqual(lock.builder?.style, 0x40d)
                    return lock.quantization
                }
            XCTAssertEqual(result, SIMD2(sample.levels[0], sample.levels[1]), "affine \(a)")
        }
    }

    func testCompleteSerialCacheReferencesThroughIndependentDevices() throws {
        let fixture = try fixture()
        XCTAssertEqual(fixture.cases.count, 23)
        let font = try input()
        let devices = [RBDevice(device: nil).rbDevice, RBDevice(device: nil).rbDevice]
        var aliases: [UInt32: Int] = [:]
        var exports: [[String: Any]] = []
        for sample in fixture.cases {
            let message = "case \(sample.index)"
            if sample.resetBefore { GlyphFontCache.shared.reset() }
            GlyphFontCache.shared.maximum.store(sample.maximum, ordering: .relaxed)
            let amount = dilation.x + sample.variant * 0.0001
            let output = try XCTUnwrap(devices[sample.index % 2].withGlyphAccess(
                font: font, linear: SIMD4(sample.emSize, 0, 0, sample.emSize),
                dilation: SIMD2(repeating: amount)) { lock in
                    try XCTUnwrap(lock.lockBitmaps(identifiers))
                })
            XCTAssertTrue(output[0] === output[1], message)
            for (bitmap, expected) in zip(output, sample.bitmaps) {
                if aliases[bitmap.generation] == nil { aliases[bitmap.generation] = aliases.count + 1 }
                XCTAssertEqual(aliases[bitmap.generation], expected.alias, message)
                XCTAssertEqual(header(bitmap), expected.header, message)
                let bytes = pixels(bitmap)
                XCTAssertEqual(bytes.count, expected.bytes.count, message)
                XCTAssertLessThanOrEqual(zip(bytes, expected.bytes).map { abs(Int($0) - Int($1)) }.max() ?? 0,
                                         1, message)
            }
            let cache = GlyphFontCache.shared
            XCTAssertEqual(cache.size.load(ordering: .relaxed), sample.size, message)
            cache.state.withLock { state in
                XCTAssertEqual(state.age, sample.age, message)
                XCTAssertEqual(state.strikes.count, sample.strikes.count, message)
                var node = state.first
                for expected in sample.strikes {
                    guard let current = node else {
                        XCTFail(message + " missing strike")
                        break
                    }
                    let strike = current.strike
                    XCTAssertEqual((0..<4).map { strike.key.linear[$0] }, expected.linear, message)
                    XCTAssertEqual([strike.key.dilation.x, strike.key.dilation.y], expected.dilation, message)
                    XCTAssertEqual(strike.age, expected.age, message)
                    XCTAssertEqual(strike.size.load(ordering: .relaxed), expected.size, message)
                    XCTAssertEqual(strike.growth.load(ordering: .relaxed), 0, message)
                    let entries = strike.pages.withLock { pages in
                        pages.compactMap { $0 }.flatMap { page in
                            page.glyphs.flatMap { head -> [Int] in
                                var ids: [Int] = []
                                var entry = head
                                while let current = entry {
                                    ids.append(aliases[current.bitmap.generation] ?? -1)
                                    entry = current.next
                                }
                                return ids
                            }
                        }
                    }
                    XCTAssertEqual(entries, expected.aliases, message)
                    node = current.next
                }
                XCTAssertNil(node, message)
            }
            exports.append(["case": sample.index, "size": cache.size.load(ordering: .relaxed),
                            "bitmaps": output.map { ["alias": aliases[$0.generation]!,
                                                     "header": header($0), "bytes": pixels($0)] }])
        }
        XCTAssertEqual(aliases.count, 64)
        if let path = ProcessInfo.processInfo.environment["VVD_GLYPH_SERVICE_EXPORT"] {
            try JSONSerialization.data(withJSONObject: exports, options: [.sortedKeys])
                .write(to: URL(fileURLWithPath: path))
        }
    }

    func testDeviceRetirementTranslationAndSeparateFontIdentity() throws {
        let font = try input()
        var first: RBDevice.Device? = RBDevice(device: nil).rbDevice
        let second = RBDevice(device: nil).rbDevice
        weak var firstLock: GlyphLock?
        weak var builder: GlyphBuilder?
        let initial = try XCTUnwrap(first!.withGlyphAccess(font: font, linear: linear, dilation: dilation) { lock in
            firstLock = lock
            builder = lock.builder
            return try XCTUnwrap(lock.lockBitmaps(identifiers))
        })
        XCTAssertNil(builder)
        XCTAssertNotNil(firstLock)
        let other = try bitmaps(font, device: second, translation: SIMD2(7, -9), style: 0x40d)
        XCTAssertTrue(zip(initial, other).allSatisfy { $0 === $1 })
        XCTAssertFalse(second.withQueueContext { second.glyphLock() } === firstLock)
        first = nil
        XCTAssertNil(firstLock)
        let recreated = RBDevice(device: nil).rbDevice
        XCTAssertTrue(zip(initial, try bitmaps(font, device: recreated)).allSatisfy { $0 === $1 })
        let separate = try input()
        let distinct = try bitmaps(separate, device: second)
        for (a, b) in zip(initial, distinct) {
            XCTAssertFalse(a === b)
            XCTAssertNotEqual(a.generation, b.generation)
            XCTAssertEqual(pixels(a), pixels(b))
        }
    }

    func testActiveBuildersAndExplicitBitmapSurviveReset() throws {
        var font: RBGlyphFont? = try input()
        weak var backend = font!.backend
        let first = GlyphLock(), second = GlyphLock()
        XCTAssertTrue(first.access(font: font!.backend, linear: linear, translation: .zero,
                                   style: 0x43d, dilation: dilation))
        XCTAssertTrue(second.access(font: font!.backend, linear: linear, translation: .zero,
                                    style: 0x43d, dilation: dilation))
        defer {
            first.unlock()
            second.unlock()
        }
        weak var strike: GlyphFontStrike?
        weak var borrowed: GlyphBitmap?
        var retained: GlyphBitmap?
        func populate() throws {
            let a = try XCTUnwrap(first.lockBitmaps(identifiers))
            let b = try XCTUnwrap(second.lockBitmaps(identifiers))
            XCTAssertTrue(a[0] === b[0])
            retained = a[0]
            borrowed = a[2]
            strike = first.builder?.strike
        }
        try populate()
        let pixels = self.pixels(retained!)
        font = nil
        XCTAssertNotNil(backend)
        GlyphFontCache.shared.reset()
        first.unlock()
        XCTAssertNotNil(strike)
        XCTAssertNotNil(borrowed)
        XCTAssertNotNil(backend)
        second.unlock()
        XCTAssertNil(strike)
        XCTAssertNil(borrowed)
        XCTAssertNil(backend)
        XCTAssertEqual(self.pixels(retained!), pixels)
        weak var last = retained
        retained = nil
        XCTAssertNil(last)
    }

    func testFinalFontRemovesItsStrikesWithoutRetainingTheFont() throws {
        let device = RBDevice(device: nil).rbDevice
        let survivor = try input()
        let survivingBitmaps = try bitmaps(survivor, device: device)
        weak var font: GlyphFont?
        weak var bitmap: GlyphBitmap?
        weak var strike: GlyphFontStrike?
        func populate() throws {
            let source = try input()
            font = source.backend
            try device.withGlyphAccess(font: source, linear: linear, dilation: dilation) { lock in
                bitmap = try XCTUnwrap(lock.lockBitmaps(identifiers))[0]
                strike = lock.builder?.strike
            }
            XCTAssertNotNil(bitmap)
            XCTAssertNotNil(strike)
        }
        try populate()
        XCTAssertNil(font)
        XCTAssertNil(bitmap)
        XCTAssertNil(strike)
        XCTAssertEqual(GlyphFontCache.shared.size.load(ordering: .relaxed), 1_312)
        GlyphFontCache.shared.state.withLock { state in
            XCTAssertEqual(state.strikes.count, 1)
            XCTAssertEqual(state.first?.strike.key.font, survivor.backend.cacheIdentifier)
        }
        let warm = try bitmaps(survivor, device: device)
        XCTAssertTrue(zip(survivingBitmaps, warm).allSatisfy { $0 === $1 })
    }

    func testThrowingDeviceAccessReleasesTheBuilder() throws {
        enum Failure: Error { case expected }
        let font = try input()
        let device = RBDevice(device: nil).rbDevice
        weak var builder: GlyphBuilder?
        XCTAssertThrowsError(try device.withGlyphAccess(font: font, linear: linear, dilation: dilation) { lock in
            builder = lock.builder
            _ = try XCTUnwrap(lock.lockBitmaps(identifiers))
            throw Failure.expected
        })
        XCTAssertNil(builder)
        XCTAssertNil(device.withQueueContext { device.glyphLock().builder })
        XCTAssertEqual(try bitmaps(font, device: device).count, 5)
    }

    func testDuplicatePublicationRetainsBothAllocationsAndSelectsTheNewHead() throws {
        let font = try input()
        let key = GlyphFontStrike.Key(font: font.backend.cacheIdentifier, style: 0x40d,
                                      linear: linear, dilation: dilation)
        var strike: GlyphFontStrike? = GlyphFontCache.shared.select(key)
        XCTAssertNil(strike!.lookup([36])[0])
        XCTAssertNil(strike!.lookup([36])[0])
        let raster = try XCTUnwrap(font.bitmap(for: 36, linear: linear, phase: .zero, dilation: dilation))
        weak var older: GlyphBitmap?
        weak var newer: GlyphBitmap?
        func publish() {
            let a = GlyphBitmap(identifier: 36, style: 0x40d, raster: raster)
            let b = GlyphBitmap(identifier: 36, style: 0x40d, raster: raster)
            older = a
            newer = b
            strike!.publish(a)
            strike!.publish(b)
            XCTAssertNotEqual(a.generation, b.generation)
            XCTAssertTrue(strike!.lookup([36])[0] === b)
            XCTAssertEqual(strike!.size.load(ordering: .relaxed), 2 * a.cacheSize)
        }
        publish()
        GlyphFontCache.shared.finish(&strike)
        XCTAssertNotNil(older)
        XCTAssertNotNil(newer)
        GlyphFontCache.shared.reset()
        XCTAssertNil(older)
        XCTAssertNil(newer)
    }

    func testLongPhaseChainRetiresWithoutRecursiveOwnership() throws {
        let font = try input()
        var strike: GlyphFontStrike? = GlyphFontCache.shared.select(.init(
            font: font.backend.cacheIdentifier, style: 0x40d, linear: linear, dilation: dilation))
        let raster = try XCTUnwrap(font.bitmap(for: 3, linear: linear, phase: .zero, dilation: dilation))
        XCTAssertTrue(raster.bytes.isEmpty)
        weak var first: GlyphBitmap?
        weak var last: GlyphBitmap?
        for phase in UInt32(0)..<65_536 {
            let bitmap = GlyphBitmap(identifier: phase << 16 | 3, style: 0x40d, raster: raster)
            if phase == 0 { first = bitmap }
            if phase == 65_535 { last = bitmap }
            strike!.publish(bitmap)
        }
        GlyphFontCache.shared.finish(&strike)
        XCTAssertNotNil(first)
        XCTAssertNotNil(last)
        GlyphFontCache.shared.reset()
        XCTAssertNil(first)
        XCTAssertNil(last)
    }

    func testIndependentDeviceAccessesCanOverlapAndReturnCompleteBitmaps() throws {
        let font = try input()
        let devices = [RBDevice(device: nil).rbDevice, RBDevice(device: nil).rbDevice]
        let entered = expectation(description: "independent accesses entered")
        entered.expectedFulfillmentCount = 2
        let release = DispatchSemaphore(value: 0)
        let finished = DispatchGroup()
        let outputs = Mutex<[[GlyphBitmap]]>([])
        let failures = Mutex(0)
        let ids = identifiers, matrix = linear, vector = dilation
        for device in devices {
            finished.enter()
            DispatchQueue.global().async {
                defer { finished.leave() }
                let result = device.withGlyphAccess(font: font, linear: matrix, dilation: vector) { lock in
                    entered.fulfill()
                    if release.wait(timeout: .now() + 10) != .success { failures.withLock { $0 += 1 } }
                    return lock.lockBitmaps(ids)
                }
                if let result, let result { outputs.withLock { $0.append(result) } }
                else { failures.withLock { $0 += 1 } }
            }
        }
        wait(for: [entered], timeout: 5)
        release.signal()
        release.signal()
        XCTAssertEqual(finished.wait(timeout: .now() + 10), .success)
        XCTAssertEqual(failures.withLock { $0 }, 0)
        let result = outputs.withLock { $0 }
        XCTAssertEqual(result.count, 2)
        guard result.count == 2 else { return }
        for output in result {
            XCTAssertEqual(output.count, 5)
            XCTAssertTrue(output[0] === output[1])
        }
        for (a, b) in zip(result[0], result[1]) { XCTAssertEqual(pixels(a), pixels(b)) }
        let warm = try bitmaps(font, device: devices[0])
        for index in warm.indices {
            XCTAssertTrue(warm[index] === result[0][index] || warm[index] === result[1][index])
        }
    }
}
