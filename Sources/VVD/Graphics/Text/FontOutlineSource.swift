//
//  File: FontOutlineSource.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
internal import FreeType

/// An immutable, size-independent snapshot of a selected outline program.
/// Unsupported formats are distinct from invalid programs in a supported format.
package final class GlyphOutlineSource: Sendable {
    package enum Format: Sendable {
        case variableTrueType, staticTrueType, cff1, cff2
    }

    package enum Element: Sendable, Equatable {
        case move(CGPoint)
        case line(CGPoint)
        case quad(CGPoint, CGPoint)
        case cubic(CGPoint, CGPoint, CGPoint)
        case close
    }

    package struct Point: Sendable, Equatable {
        package let position: CGPoint
        package let onCurve: Bool
    }

    package struct Outline: Sendable {
        package let elements: [Element]
        package let quadraticContours: [[Point]]?

        /// Bounds include control points, before any outward integer rounding.
        package var controlBounds: CGRect {
            var points: [CGPoint] = []
            for element in elements {
                switch element {
                case .move(let p), .line(let p): points.append(p)
                case .quad(let p, let c): points.append(contentsOf: [p, c])
                case .cubic(let p, let a, let b): points.append(contentsOf: [p, a, b])
                case .close: break
                }
            }
            guard let first = points.first else { return .zero }
            var low = first
            var high = first
            for p in points.dropFirst() {
                low.x = min(low.x, p.x)
                low.y = min(low.y, p.y)
                high.x = max(high.x, p.x)
                high.y = max(high.y, p.y)
            }
            return CGRect(x: low.x, y: low.y, width: high.x - low.x, height: high.y - low.y)
        }
    }

    private enum Program: Sendable {
        case trueType(TrueTypeOutlineSource)
        case staticTrueType(StaticTrueTypeOutlineSource)
        case cff1(CFF1OutlineSource)
        case cff2(CFF2OutlineSource)
    }
    private let program: Program

    package var format: Format {
        switch program {
        case .trueType: return .variableTrueType
        case .staticTrueType: return .staticTrueType
        case .cff1: return .cff1
        case .cff2: return .cff2
        }
    }

    init?(face: FT_Face, coordinates: [UInt32: CGFloat]) throws {
        do {
            let cff2 = try OutlineData(face: face, tag: 0x4346_4632)
            let fvar = try OutlineData(face: face, tag: 0x6676_6172)
            let normalized = try OutlineCoordinates.read(
                fvar: fvar, avar: OutlineData(face: face, tag: 0x6176_6172), selected: coordinates)
            if !cff2.isEmpty {
                program = .cff2(try CFF2OutlineSource(data: cff2, coordinates: normalized))
            } else {
                let cff1 = try OutlineData(face: face, tag: 0x4346_4620)
                if !cff1.isEmpty {
                    guard normalized.isEmpty else { throw OutlineError.unsupportedProgram }
                    program = .cff1(try CFF1OutlineSource(data: cff1))
                    return
                }
                let gvar = try OutlineData(face: face, tag: 0x6776_6172)
                if gvar.isEmpty {
                    let glyf = try OutlineData(face: face, tag: 0x676c_7966)
                    guard fvar.isEmpty, !glyf.isEmpty else { return nil }
                    program = .staticTrueType(try StaticTrueTypeOutlineSource(
                        head: OutlineData(face: face, tag: 0x6865_6164),
                        maxp: OutlineData(face: face, tag: 0x6d61_7870),
                        loca: OutlineData(face: face, tag: 0x6c6f_6361), glyf: glyf,
                        hhea: OutlineData(face: face, tag: 0x6868_6561),
                        hmtx: OutlineData(face: face, tag: 0x686d_7478)))
                    return
                }
                program = .trueType(try TrueTypeOutlineSource(
                    head: OutlineData(face: face, tag: 0x6865_6164),
                    maxp: OutlineData(face: face, tag: 0x6d61_7870),
                    loca: OutlineData(face: face, tag: 0x6c6f_6361),
                    glyf: OutlineData(face: face, tag: 0x676c_7966),
                    gvar: gvar, coordinates: normalized))
            }
        } catch OutlineError.unsupportedProgram {
            return nil
        }
    }

    package func outline(at glyph: UInt32) throws -> Outline {
        switch program {
        case .trueType(let source): return try source.outline(at: Int(glyph))
        case .staticTrueType(let source): return try source.outline(at: Int(glyph))
        case .cff1(let source): return try source.outline(at: Int(glyph))
        case .cff2(let source): return try source.outline(at: Int(glyph))
        }
    }

    /// Format-specific design bounds can differ from the raw outline's hull.
    package func idealBounds(at glyph: UInt32) throws -> CGRect {
        if case .staticTrueType(let source) = program { return try source.idealBounds(at: Int(glyph)) }
        let bounds = try outline(at: glyph).controlBounds
        if bounds.isEmpty { return .zero }
        let x = floor(bounds.minX), y = floor(bounds.minY)
        return CGRect(x: x, y: y, width: ceil(bounds.maxX) - x, height: ceil(bounds.maxY) - y)
    }
}

enum OutlineError: Error {
    case invalidData
    case unsupportedProgram
}

/// Slices share owned bytes; every read is checked against the slice boundary.
struct OutlineData: Sendable {
    private let bytes: [UInt8]
    private let range: Range<Int>
    var count: Int { range.count }
    var isEmpty: Bool { range.isEmpty }

    init(face: FT_Face, tag: FT_ULong) throws {
        var size: FT_ULong = 0
        if FT_Load_Sfnt_Table(face, tag, 0, nil, &size) != 0 {
            bytes = []
            range = 0..<0
            return
        }
        guard let count = Int(exactly: size) else { throw OutlineError.invalidData }
        var buffer = [UInt8](repeating: 0, count: count)
        var actual = size
        let result = buffer.withUnsafeMutableBufferPointer {
            FT_Load_Sfnt_Table(face, tag, 0, $0.baseAddress, &actual)
        }
        guard result == 0, actual == size else { throw OutlineError.invalidData }
        bytes = buffer
        range = 0..<count
    }

    private init(bytes: [UInt8], range: Range<Int>) {
        self.bytes = bytes
        self.range = range
    }

    func check(_ offset: Int, _ count: Int = 1) throws {
        guard offset >= 0, count >= 0, offset <= self.count,
              count <= self.count - offset else { throw OutlineError.invalidData }
    }

    func slice(_ start: Int, _ end: Int? = nil) throws -> Self {
        let end = end ?? count
        try check(start, end - start)
        return Self(bytes: bytes, range: (range.lowerBound + start)..<(range.lowerBound + end))
    }

    func u8(_ p: Int) throws -> UInt8 {
        try check(p)
        return bytes[range.lowerBound + p]
    }
    func u16(_ p: Int) throws -> UInt16 {
        try UInt16(u8(p)) << 8 | UInt16(u8(p + 1))
    }
    func i16(_ p: Int) throws -> Int16 { try Int16(bitPattern: u16(p)) }
    func u32(_ p: Int) throws -> UInt32 { try UInt32(u16(p)) << 16 | UInt32(u16(p + 2)) }
    func i32(_ p: Int) throws -> Int32 { try Int32(bitPattern: u32(p)) }
}

enum OutlineCoordinates {
    static func read(fvar: OutlineData, avar: OutlineData,
                     selected: [UInt32: CGFloat]) throws -> [Int16] {
        if fvar.isEmpty { return [] }
        guard try fvar.u16(0) == 1 else { throw OutlineError.unsupportedProgram }
        let offset = try Int(fvar.u16(4))
        let count = try Int(fvar.u16(8))
        let stride = try Int(fvar.u16(10))
        guard stride >= 20 else { throw OutlineError.invalidData }
        try fvar.check(offset, count * stride)
        if !avar.isEmpty {
            guard try avar.u16(0) == 1, try Int(avar.u16(6)) == count else {
                throw OutlineError.unsupportedProgram
            }
        }
        var cursor = 8
        var result: [Int16] = []
        for axis in 0..<count {
            let p = offset + axis * stride
            let tag = try fvar.u32(p)
            let minimum = try Double(fvar.i32(p + 4)) / 65536
            let base = try Double(fvar.i32(p + 8)) / 65536
            let maximum = try Double(fvar.i32(p + 12)) / 65536
            guard minimum <= base, base <= maximum else { throw OutlineError.invalidData }
            let chosen = Double(selected[tag] ?? CGFloat(base))
            guard chosen.isFinite else { throw OutlineError.invalidData }
            let value = min(max(chosen, minimum), maximum)
            let normalized = value < base ? (value - base) / (base - minimum) :
                value > base ? (value - base) / (maximum - base) : 0
            var mapped = (normalized * 16384).rounded(.toNearestOrAwayFromZero)
            if !avar.isEmpty {
                let pairs = try Int(avar.u16(cursor))
                cursor += 2
                try avar.check(cursor, pairs * 4)
                guard pairs >= 3 else { throw OutlineError.invalidData }
                var previous = try (Int(avar.i16(cursor)), Int(avar.i16(cursor + 2)))
                for i in 1..<pairs {
                    let next = try (Int(avar.i16(cursor + i * 4)), Int(avar.i16(cursor + i * 4 + 2)))
                    guard previous.0 < next.0 else { throw OutlineError.invalidData }
                    if Double(previous.0) <= mapped && mapped <= Double(next.0) {
                        mapped = (Double(previous.1) + Double(next.1 - previous.1) *
                            (mapped - Double(previous.0)) / Double(next.0 - previous.0))
                            .rounded(.toNearestOrAwayFromZero)
                        // Continue validating later segments without mapping a second time.
                        for j in (i + 1)..<pairs {
                            guard try avar.i16(cursor + j * 4) > avar.i16(cursor + (j - 1) * 4) else {
                                throw OutlineError.invalidData
                            }
                        }
                        break
                    }
                    previous = next
                }
                cursor += pairs * 4
            }
            guard let coordinate = Int16(exactly: mapped) else { throw OutlineError.invalidData }
            result.append(coordinate)
        }
        return result
    }
}
