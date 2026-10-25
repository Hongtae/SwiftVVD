//
//  File: FontBitmapRuns.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

// Admission for SFNT faces with a single run classification. Supplied metadata
// and merge-table partitions belong to their separate source owners.
enum FontBitmapRuns {
    static func classify(_ font: GlyphFont, postScriptName: String?,
                         construction: SelectedFont.Construction) -> Bool? {
        guard construction != .supplied else { return nil }
        if let name = postScriptName {
            // These faces have explicit name policy before range classification.
            // Leave them on the general receiver until that policy is supported.
            if [".SFNS", ".PingFang", "PingFang"].contains(where: name.hasPrefix) { return nil }
            let prefix = name.split(separator: "-", maxSplits: 1).first.map(String.init) ?? name
            if ["NotoSansAdlam", "NotoSansHanifiRohingya", "NotoSansMongolian"].contains(prefix) {
                return nil
            }
        }
        guard font.tableData(for: 0x4d45_5247) == nil,
              font.tableData(for: 0x676c_7966) != nil,
              let cmap = font.tableData(for: 0x636d_6170),
              let maxp = font.tableData(for: 0x6d61_7870),
              let glyphLimit = try? FontTableBytes(maxp).u16(4),
              let ranges = try? FontUnicodeRanges(cmap: cmap, glyphLimit: glyphLimit) else { return nil }
        if construction == .registered {
            guard let coverage = try? FontCharacterCoverage(operations: ranges.characterOperations) else { return nil }
            if FontDesignLanguages(coverage: coverage).supportsConnectedScript { return true }
        }
        if ranges.hasConnectedRange { return true }
        // A positive cursive-feature or morph-table input needs its feature
        // setting receiver. Absence is sufficient for this direct-face branch.
        guard font.tableData(for: 0x6d6f_7278) == nil,
              font.tableData(for: 0x6d6f_7274) == nil,
              font.tableData(for: 0x6665_6174) == nil else { return nil }
        for tag: UInt32 in [0x4753_5542, 0x4750_4f53] {
            if let data = font.tableData(for: tag) {
                guard let contains = try? containsCursiveFeature(data), !contains else { return nil }
            }
        }
        return false
    }

    private static func containsCursiveFeature(_ data: Data) throws -> Bool {
        let table = FontTableBytes(data)
        guard try table.u16(0) == 1, try table.u16(2) <= 1 else {
            throw FontUnicodeRanges.Failure.unsupported
        }
        let offset = Int(try table.u16(6))
        guard offset >= 10 else { throw FontUnicodeRanges.Failure.malformed }
        let count = Int(try table.u16(offset))
        try table.require(offset + 2, count * 6)
        for index in 0..<count {
            if try table.u32(offset + 2 + index * 6) == 0x6375_7273 { return true }
        }
        return false
    }
}
