import Foundation
import XCTest
import VVD
@testable import VUI

final class FilePipelineCacheTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: root.path) {
            try FileManager.default.removeItem(at: root)
        }
        try super.tearDownWithError()
    }

    func testApplicationScopeAndPathComponents() throws {
        func directory(_ bundle: String?, _ app: String?) -> URL? {
            FilePipelineCache(root: root, bundleID: bundle, appID: app)?.directory
        }
        XCTAssertNil(directory(nil, nil))
        XCTAssertEqual(directory("org.sample", nil), root.appendingPathComponent("org.sample/PipelineCaches", isDirectory: true))
        XCTAssertEqual(directory(nil, "org.sample"), directory("org.sample", nil))
        XCTAssertEqual(directory("org.sample", "Game-1"), root.appendingPathComponent("org.sample/Game-1/PipelineCaches", isDirectory: true))
        for invalid in ["", ".", "..", "../Game", "A/B", "A\\B", "C:", "A\0B"] {
            XCTAssertNil(directory(invalid, "game"))
            XCTAssertNil(directory("org.sample", invalid))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }

    func testSnapshotReplacementAndIsolation() throws {
        let store = try XCTUnwrap(FilePipelineCache(root: root, bundleID: nil, appID: "test"))
        let other = try XCTUnwrap(FilePipelineCache(root: root, bundleID: nil, appID: "other"))
        let key = "000010de00002782"
        let original = Data(repeating: 0x41, count: 257)
        let replacement = Data([0, 1, 2, 3])
        XCTAssertNil(try store.load(api: .vulkan, deviceID: key))
        try store.save(original, api: .vulkan, deviceID: key)
        XCTAssertEqual(try store.load(api: .vulkan, deviceID: key), original)
        XCTAssertNil(try store.load(api: .metal, deviceID: key))
        XCTAssertNil(try store.load(api: .vulkan, deviceID: key + "0"))
        XCTAssertNil(try other.load(api: .vulkan, deviceID: key))
        try store.save(replacement, api: .vulkan, deviceID: key)
        XCTAssertEqual(try store.load(api: .vulkan, deviceID: key), replacement)
        try store.save(original, api: .vulkan, deviceID: "../escape")
        XCTAssertNil(try store.load(api: .vulkan, deviceID: "../escape"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.directory.appendingPathComponent("escape.bin").path))
    }

    func testInvalidEnvelopeIsAMiss() throws {
        let store = try XCTUnwrap(FilePipelineCache(root: root, bundleID: "main", appID: nil))
        let key = "gpu"
        let url = store.directory.appendingPathComponent("Vulkan/gpu.bin")
        let payload = Data("123456789".utf8)
        try store.save(payload, api: .vulkan, deviceID: key)
        let original = try Data(contentsOf: url)
        XCTAssertEqual(original.count, 32 + payload.count)
        XCTAssertEqual(Array(original[12..<16]), [0x26, 0x39, 0xf4, 0xcb])
        func reject(_ data: Data, line: UInt = #line) throws {
            try data.write(to: url)
            XCTAssertNil(try store.load(api: .vulkan, deviceID: key), line: line)
        }
        try reject(Data())
        try reject(original.prefix(31))
        try reject(original.dropLast())
        try reject(original + Data([0]))
        for offset in [0, 4, 8, 12, 16, 23, 32] {
            var bytes = original
            bytes[offset] ^= 0xff
            try reject(bytes)
        }
        try store.save(payload, api: .vulkan, deviceID: key)
        XCTAssertEqual(try store.load(api: .vulkan, deviceID: key), payload)
    }

    func testMappedPayloadAndFailedReplacementLeaveNoTemporaryFiles() throws {
        let store = try XCTUnwrap(FilePipelineCache(root: root, bundleID: "테스트", appID: nil))
        let directory = store.directory.appendingPathComponent("Metal")
        let source = root.appendingPathComponent("payload")
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let bytes = Data(repeating: 0x57, count: 256 * 1024 + 17)
        try bytes.write(to: source)
        let mapped = try Data(contentsOf: source, options: .alwaysMapped)
        try store.save(mapped, api: .metal, deviceID: "gpu")
        XCTAssertEqual(try store.load(api: .metal, deviceID: "gpu"), bytes)

        // An existing directory cannot be replaced by a file.
        let blocked = directory.appendingPathComponent("blocked.bin")
        try fm.createDirectory(at: blocked, withIntermediateDirectories: false)
        XCTAssertThrowsError(try store.save(mapped, api: .metal, deviceID: "blocked"))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: directory.path).sorted(),
                       ["blocked.bin", "gpu.bin"])
        XCTAssertEqual(try store.load(api: .metal, deviceID: "gpu"), bytes)
    }
}
