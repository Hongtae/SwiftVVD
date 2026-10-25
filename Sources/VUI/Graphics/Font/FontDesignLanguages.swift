//
//  File: FontDesignLanguages.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

// Font metadata uses a fixed exemplar catalogue, independent of host locale
// data. Each record retains the script classification for its language input.
struct FontDesignLanguages {
    let identifiers: [String]
    let supportsConnectedScript: Bool

    init(coverage: FontCharacterCoverage) {
        var identifiers: [String] = []
        var connected = false
        for language in Self.catalogue {
            if language.ranges.allSatisfy({ $0.allSatisfy(coverage.contains) }) {
                identifiers.append(language.identifier)
                connected = connected || language.connected
            }
        }
        self.identifiers = identifiers
        self.supportsConnectedScript = connected
    }

    private struct Language: Sendable {
        let identifier: String
        let connected: Bool
        let ranges: [ClosedRange<UInt32>]
    }

    private static let catalogue: [Language] = {
        guard let url = Bundle.module.url(forResource: "font_language_exemplars", withExtension: "bin",
                                          subdirectory: "Data"),
              let data = try? Data(contentsOf: url) else {
            preconditionFailure("Font language exemplar data is unavailable.")
        }
        let table = FontTableBytes(data)
        do {
            let count = Int(try table.u32(0))
            precondition(count == 345)
            var offset = 4
            var result: [Language] = []
            for _ in 0..<count {
                let length = Int(try table.u16(offset))
                let ranges = Int(try table.u16(offset + 2))
                let connected = try table.u16(offset + 4)
                offset += 6
                try table.require(offset, length)
                guard connected <= 1,
                      let identifier = String(data: data[offset..<(offset + length)], encoding: .utf8) else {
                    throw FontUnicodeRanges.Failure.malformed
                }
                if let previous = result.last { precondition(previous.identifier < identifier) }
                offset += length
                var pieces: [ClosedRange<UInt32>] = []
                for _ in 0..<ranges {
                    let first = try table.u32(offset)
                    let last = try table.u32(offset + 4)
                    precondition(first <= last && last <= 0x10ffff)
                    if let previous = pieces.last { precondition(previous.upperBound < first) }
                    pieces.append(first...last)
                    offset += 8
                }
                result.append(Language(identifier: identifier, connected: connected != 0, ranges: pieces))
            }
            precondition(offset == data.count)
            return result
        } catch {
            preconditionFailure("Font language exemplar data is invalid: \(error)")
        }
    }()
}
