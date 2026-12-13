//
//  File: FilePipelineCache.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD
#if os(Windows)
import WinSDK
#endif

/// Stores one replaceable pipeline snapshot per application, backend and GPU model.
struct FilePipelineCache: PipelineCacheStorage {
    let directory: URL

    private static var userDirectory: URL? {
#if os(Windows)
        // Foundation maps the Windows caches directory to temporary storage.
        let directory = FileManager.SearchPathDirectory.applicationSupportDirectory
#else
        let directory = FileManager.SearchPathDirectory.cachesDirectory
#endif
        return FileManager.default.urls(for: directory, in: .userDomainMask).first
    }

    init?(appID: String?) {
        guard let root = Self.userDirectory else { return nil }
        self.init(root: root, bundleID: Bundle.main.bundleIdentifier, appID: appID)
    }

    init?(root: URL, bundleID: String?, appID: String?) {
        let identifiers = [bundleID, appID].compactMap { $0 }
        guard root.isFileURL, !identifiers.isEmpty,
              identifiers.allSatisfy(Self.validComponent) else { return nil }
        let app = identifiers.reduce(root) { $0.appendingPathComponent($1, isDirectory: true) }
        directory = app.appendingPathComponent("PipelineCaches", isDirectory: true)
    }

    private static func validComponent(_ value: String) -> Bool {
        guard !value.isEmpty, !value.hasSuffix(".") else { return false }
        return value.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || $0 == "." || $0 == "-" || $0 == "_"
        }
    }

    private func fileURL(api: GraphicsAPI, deviceID: String) -> URL? {
        guard Self.validComponent(deviceID) else { return nil }
        let backend: String
        switch api {
        case .vulkan: backend = "Vulkan"
        case .metal: backend = "Metal"
        case .auto: return nil
        }
        return directory.appendingPathComponent(backend, isDirectory: true)
            .appendingPathComponent(deviceID + ".bin", isDirectory: false)
    }

    // Fixed little-endian envelope. Bytes 24..<32 are reserved.
    private static let magic: UInt32 = 0x43495056 // VPIC
    private static let version: UInt32 = 1
    private static let headerSize = 32
    private static let maximumPayload = 64 * 1024 * 1024

    func load(api: GraphicsAPI, deviceID: String) throws -> Data? {
        guard let url = fileURL(api: api, deviceID: deviceID),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }

        guard let header = try file.read(upToCount: Self.headerSize),
              header.count == Self.headerSize else { return nil }
        let size = header.withUnsafeBytes { bytes -> Int? in
            func word(_ offset: Int) -> UInt32 {
                UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
            guard word(0) == Self.magic, word(4) == Self.version,
                  word(8) == Self.headerSize else { return nil }
            let size = UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: 16, as: UInt64.self))
            guard size > 0, size <= Self.maximumPayload else { return nil }
            return Int(size)
        }
        guard let size, let payload = try file.read(upToCount: size + 1),
              payload.count == size else { return nil }
        let checksum = header.withUnsafeBytes {
            UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self))
        }
        guard CRC32.hash(data: payload).hash == checksum else { return nil }
        return payload
    }

    func save(_ data: Data, api: GraphicsAPI, deviceID: String) throws {
        guard let url = fileURL(api: api, deviceID: deviceID),
              !data.isEmpty, data.count <= Self.maximumPayload else { return }
        var header = Data(capacity: Self.headerSize)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { header.append(contentsOf: $0) }
        }
        append(Self.magic)
        append(Self.version)
        append(UInt32(Self.headerSize))
        append(CRC32.hash(data: data).hash)
        append(UInt64(data.count))
        append(UInt64(0))

        // Keep the payload in its original allocation. Readers see only complete files.
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let temporary = parent.appendingPathComponent(UUID().uuidString + ".tmp")
        try Data().write(to: temporary, options: .withoutOverwriting)
        do {
            let file = try FileHandle(forWritingTo: temporary)
            defer { try? file.close() }
            try file.write(contentsOf: header)
            try file.write(contentsOf: data)
            try file.close()
            try Self.replaceFile(at: url, with: temporary)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    // Same-directory replacement also handles the first writer to a new key.
    private static func replaceFile(at url: URL, with temporary: URL) throws {
#if os(Windows)
        let moved = temporary.path.withCString(encodedAs: UTF16.self) { source in
            url.path.withCString(encodedAs: UTF16.self) { destination in
                MoveFileExW(source, destination, DWORD(MOVEFILE_REPLACE_EXISTING))
            }
        }
        guard moved else { throw CocoaError(.fileWriteUnknown) }
#else
        guard rename(temporary.path, url.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
#endif
    }
}
