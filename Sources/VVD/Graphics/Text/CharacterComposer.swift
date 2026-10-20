//
//  File: CharacterComposer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
internal import HarfBuzz
private import ICUTextAnalysis

/// Character composition precedes the font's substitution and positioning tables.
/// Original scalar indices remain the authority for feature ranges and glyph sources.
package enum CharacterComposer {
    package struct Input {
        package let scalars: [UInt32]
        package let deletedSources: [Int]
        package let ranges: [Range<Int>]
        package let composedRanges: [Range<Int>]

        package func sliced(to range: Range<Int>) -> Self {
            func clipped(_ ranges: [Range<Int>]) -> [Range<Int>] {
                ranges.compactMap {
                    let a = max($0.lowerBound, range.lowerBound)
                    let b = min($0.upperBound, range.upperBound)
                    return a < b ? (a - range.lowerBound)..<(b - range.lowerBound) : nil
                }
            }
            return Self(scalars: Array(scalars[range]),
                deletedSources: deletedSources.filter(range.contains).map { $0 - range.lowerBound },
                ranges: clipped(ranges), composedRanges: clipped(composedRanges))
        }
    }

    package static func accepts(_ text: String) -> Bool {
        let scalars = text.unicodeScalars.map(\.value)
        guard scalars.contains(where: {
            let category = ICUTextGetIntProperty(Int32($0), 0x1005)
            return category == 6 || category == 7
        }) else { return false }
        return TextScriptRun.ranges(in: scalars).contains { accepts($0, scalars: scalars) }
    }

    /// Attributed preparation has a base font for cmap admission and original
    /// slot fonts for publication. It precedes independent glyph shaping groups.
    package static func prepare(_ text: String, isLastResort: (Int) -> Bool,
                                hasGlyph: (Int, UInt32) -> Bool,
                                fontsEqual: (Int, Int) -> Bool) -> Input? {
        let scalars = text.unicodeScalars.map(\.value)
        var graphemes: [Range<Int>] = []
        for character in text {
            let start = graphemes.count
            let count = character.unicodeScalars.count
            graphemes.append(contentsOf: repeatElement(start..<(start + count), count: count))
        }
        let ranges = TextScriptRun.ranges(in: scalars).filter { accepts($0, scalars: scalars) }.map(\.range)
        guard !ranges.isEmpty else { return nil }
        var result = scalars
        var deleted: [Int] = []
        var composed: [Range<Int>] = []
        for range in ranges {
            if let input = prepare(scalars, range: range, graphemes: graphemes,
                                   isLastResort: isLastResort, hasGlyph: hasGlyph, fontsEqual: fontsEqual) {
                result.replaceSubrange(range, with: input.scalars[range])
                deleted += input.deletedSources
                composed += input.composedRanges
            }
        }
        return Input(scalars: result, deletedSources: deleted, ranges: ranges, composedRanges: composed)
    }

    static func accepts(_ run: TextScriptRun, scalars: [UInt32]) -> Bool {
        // These alphabetic runs use the default OpenType shaper. Other script
        // shapers retain ownership of their character preparation.
        guard run.script == 8 || run.script == 14 || run.script == 25 else { return false }
        return scalars[run.range].contains {
            let category = ICUTextGetIntProperty(Int32($0), 0x1005)
            return category == 6 || category == 7
        }
    }

    /// The caller holds the font lock and supplies complete grapheme intervals.
    /// Context outside the selected run is retained without modification.
    static func prepare(_ scalars: [UInt32], range: Range<Int>,
                        graphemes: [Range<Int>], isLastResort: Bool,
                        hasGlyph: (UInt32) -> Bool) -> Input? {
        prepare(scalars, range: range, graphemes: graphemes,
                isLastResort: { _ in isLastResort }, hasGlyph: { _, scalar in hasGlyph(scalar) },
                fontsEqual: { _, _ in true })
    }

    private static func prepare(_ scalars: [UInt32], range: Range<Int>,
                                graphemes: [Range<Int>], isLastResort: (Int) -> Bool,
                                hasGlyph: (Int, UInt32) -> Bool,
                                fontsEqual: (Int, Int) -> Bool) -> Input? {
        var prepared = scalars
        var deletedSources: [Int] = []
        var composedRanges: [Range<Int>] = []
        var start = range.lowerBound
        while start < range.upperBound {
            let end = min(graphemes[start].upperBound, range.upperBound)
            if end - start < 2 || isLastResort(start) {
                start = end
                continue
            }
            let original = scalars[start..<end]
            let text = String(String.UnicodeScalarView(original.map { Unicode.Scalar($0)! }))
            let composed = text.precomposedStringWithCanonicalMapping
            let removed = text.utf16.count - composed.utf16.count
            let characters = composed.unicodeScalars.map(\.value)
            let supported = removed > 0 && characters.allSatisfy { hasGlyph(start, $0) }
            if supported {
                composedRanges.append(start..<end)
                // Keep every source slot. The first slot receives the composed
                // base, excess leading slots become deleted glyphs, and later
                // characters retain the original trailing UTF-16 positions.
                var originalOffsets: [Int: Int] = [:]
                var offset = 0
                for index in start..<end {
                    originalOffsets[offset] = index
                    offset += scalars[index] > 0xffff ? 2 : 1
                }
                offset = 0
                var retainedSources: Set<Int> = []
                for (index, scalar) in characters.enumerated() {
                    let sourceOffset = index == 0 ? 0 : removed + offset
                    guard let source = originalOffsets[sourceOffset] else {
                        preconditionFailure("Character composition split a source scalar")
                    }
                    if fontsEqual(start, source) {
                        prepared[source] = scalar
                        retainedSources.insert(source)
                    }
                    offset += scalar > 0xffff ? 2 : 1
                }
                deletedSources.append(contentsOf: (start..<end).filter { !retainedSources.contains($0) })
            }
            start = end
        }
        guard !deletedSources.isEmpty else { return nil }
        return Input(scalars: prepared, deletedSources: deletedSources,
                     ranges: [range], composedRanges: composedRanges)
    }
}

/// Classifies ignorable characters before font substitution. A mapped mark can
/// retain a visible glyph, while ordinary format controls remain transparent.
enum CharacterVisibilityResolver {
    static func encodings(_ scalars: [UInt32], run: TextScriptRun,
                          font: OpaquePointer, isLastResort: Bool) -> [HBGlyphEncoding]? {
        guard run.script == 8 || run.script == 14 || run.script == 25 else { return nil }
        let range = run.range
        guard scalars[range].contains(where: {
            ICUTextHasBinaryProperty(Int32($0), 5) != 0
        }) else { return nil }
        var result = [HBGlyphEncoding](repeating: HB_GLYPH_ENCODING_DEFAULT,
                                      count: scalars.count)
        for index in range {
            let scalar = scalars[index]
            guard ICUTextHasBinaryProperty(Int32(scalar), 5) != 0 else { continue }
            let category = ICUTextGetIntProperty(Int32(scalar), 0x1005)
            // Other categories and script shapers retain their encoding policy.
            guard category == 6 || category == 16 else { return nil }
            var glyph: UInt32 = 0
            let mapped = hb_font_get_nominal_glyph(font, scalar, &glyph) != 0 && glyph != 0
            let visible = isVisibleFormatter(scalar)
            // These inputs require font selection or a contextual presentation
            // decision before a concrete font can supply the encoding policy.
            guard mapped || isLastResort || (!visible && scalar != 0xfe0f) else { return nil }
            let ignored = !visible && (category == 16 || !mapped || isLastResort)
            result[index] = ignored ? HB_GLYPH_ENCODING_INVISIBLE : HB_GLYPH_ENCODING_VISIBLE
        }
        return result
    }

    private static func isVisibleFormatter(_ scalar: UInt32) -> Bool {
        (0x180b...0x180f).contains(scalar) || (0x200c...0x200d).contains(scalar) ||
        (0x13430..<0x13440).contains(scalar) || (0xe0030..<0xe003a).contains(scalar) ||
        (0xe0061..<0xe007b).contains(scalar) || scalar == 0xe007f ||
        ICUTextHasBinaryProperty(Int32(scalar), 63) != 0
    }
}

/// A script interval within one font and directional shaping input.
struct TextScriptRun {
    let range: Range<Int>
    let script: Int32

    var iso15924Tag: UInt32 {
        // The combined kana and music classes use the corresponding layout tags.
        if script == 54 { return 0x4b61_6e61 } // Kana
        if script == 214 { return 0x4279_7a6d } // Byzm
        if script == 215 { return 0x4d75_7363 } // Musc
        guard let name = ICUTextGetScriptName(script) else {
            preconditionFailure("Unknown text shaping script")
        }
        return String(cString: name).utf8.reduce(UInt32.zero) { ($0 << 8) | UInt32($1) }
    }

    static func ranges(in scalars: [UInt32]) -> [Self] {
        guard !scalars.isEmpty else { return [] }
        let scripts = scalars.map(scriptCode)
        var result: [Self] = []
        var start = 0
        var current: Int32 = -1
        for index in scalars.indices {
            var script = scripts[index]
            if script == 0, isRightAssociative(scalars[index]) {
                // Opening punctuation and prefix operators follow the next
                // concrete script, including intervening neutral characters.
                if let next = scripts[(index + 1)...].first(where: { $0 > 0 }) {
                    script = next
                }
            }
            guard script > 0, script != current else { continue }
            if current > 0, continues(current, with: scalars[index]) { continue }
            if current >= 0 {
                result.append(Self(range: start..<index, script: current))
                start = index
            }
            current = script
        }
        result.append(Self(range: start..<scalars.count, script: current >= 0 ? current : 25))
        return result
    }

    private static func scriptCode(_ scalar: UInt32) -> Int32 {
        let script = ICUTextGetScript(Int32(scalar))
        precondition(script >= 0, "Cannot classify the text shaping script")
        switch script {
        case 0, 1:
            if (0x1d000..<0x1d100).contains(scalar) { return 214 }
            if (0x1d100..<0x1d200).contains(scalar) { return 215 }
            return 0
        case 20, 22: return 54
        case 102, 103: return 0
        default: return script
        }
    }

    private static func isRightAssociative(_ scalar: UInt32) -> Bool {
        if scalar == 0x1cf5 || scalar == 0x1cf6 || scalar == 0x25cc { return true }
        let scalar = Int32(scalar)
        return ICUTextGetIntProperty(scalar, 0x1015) == 1 || // Opening paired bracket
            ICUTextHasBinaryProperty(scalar, 72) != 0 || // Unary ideographic operator
            ICUTextHasBinaryProperty(scalar, 18) != 0 || // Binary ideographic operator
            ICUTextHasBinaryProperty(scalar, 19) != 0    // Ternary ideographic operator
    }

    private static func continues(_ script: Int32, with scalar: UInt32) -> Bool {
        let scalar = Int32(scalar)
        if ICUTextHasScript(scalar, script) != 0 { return true }
        return isSimpleMarkScript(script) && ICUTextIsNonspacingMark(scalar) != 0 &&
            isSimpleMarkScript(ICUTextGetScript(scalar))
    }

    private static func isSimpleMarkScript(_ script: Int32) -> Bool {
        switch script {
        case 3, 6, 8, 12, 14, 19, 25, 29, 32: return true
        default: return false
        }
    }
}
