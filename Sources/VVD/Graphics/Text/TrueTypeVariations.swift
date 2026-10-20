//
//  File: TrueTypeVariations.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

enum TrueTypeVariations {
    private struct Tuple {
        let size: Int
        let flags: UInt16
        let peak: [Int16]
        let start: [Int16]?
        let end: [Int16]?
    }

    private static func indices(_ data: OutlineData, _ p: inout Int, count: Int) throws -> [Int]? {
        var number = try Int(data.u8(p))
        p += 1
        if number & 128 != 0 {
            number = try (number & 127) << 8 | Int(data.u8(p))
            p += 1
        }
        if number == 0 { return nil }
        guard number <= count else { throw OutlineError.invalidData }
        var result: [Int] = []
        var previous = 0
        while result.count < number {
            let run = try data.u8(p)
            p += 1
            let length = Int(run & 127) + 1
            guard length <= number - result.count else { throw OutlineError.invalidData }
            for _ in 0..<length {
                let value = try run & 128 != 0 ? Int(data.u16(p)) : Int(data.u8(p))
                p += run & 128 != 0 ? 2 : 1
                previous += value
                guard previous < count, result.last.map({ $0 < previous }) ?? true else { throw OutlineError.invalidData }
                result.append(previous)
            }
        }
        return result
    }

    private static func deltas(_ data: OutlineData, _ p: inout Int, count: Int) throws -> [Float] {
        var result: [Float] = []
        while result.count < count {
            let control = try data.u8(p)
            p += 1
            let length = Int(control & 63) + 1
            guard length <= count - result.count, control & 0xc0 != 0xc0 else { throw OutlineError.invalidData }
            for _ in 0..<length {
                if control & 0x80 != 0 { result.append(0) }
                else if control & 0x40 != 0 {
                    result.append(try Float(data.i16(p)))
                    p += 2
                } else {
                    result.append(try Float(Int8(bitPattern: data.u8(p))))
                    p += 1
                }
            }
        }
        return result
    }

    private static func scalar(_ tuple: Tuple, _ coordinates: [Int16]) -> Float {
        if tuple.flags & 0x1000 != 0 { return 0 }
        var result: Float = tuple.start == nil ? 0 : 1
        for i in coordinates.indices {
            let peak = tuple.peak[i]
            let coordinate = coordinates[i]
            if let start = tuple.start, let end = tuple.end {
                if start[i] > peak || peak > end[i] || (start[i] < 0 && end[i] > 0 && peak != 0) || peak == 0 { continue }
                if coordinate < start[i] || coordinate > end[i] { return 0 }
                if coordinate == peak { continue }
                let boundary = Float(coordinate < peak ? start[i] : end[i]) / 16384
                result *= (Float(coordinate) / 16384 - boundary) / (Float(peak) / 16384 - boundary)
            } else {
                if peak == 0 { continue }
                if coordinate == 0 || Int(coordinate) * Int(peak) < 0 { return 0 }
                let factor = abs(Float(coordinate) / 16384)
                result = result == 0 ? factor : result * factor
            }
        }
        return result
    }

    private static func interpolate(_ values: inout [Float], original: [Float],
                                    indices: [Int], ends: [Int], count: Int) {
        var start = 0
        for end in ends {
            let anchors = indices.filter { start <= $0 && $0 <= end }
            if end - start + 1 >= 3 && !anchors.isEmpty {
                for j in anchors.indices {
                    let a = anchors[j]
                    let b = anchors[(j + 1) % anchors.count]
                    var i = a < end ? a + 1 : start
                    while i != b {
                        for offset in [0, count] {
                            // The wrapping interval is anchored at the first point.
                            let first = (a > b ? b : a) + offset
                            let last = (a > b ? a : b) + offset
                            let A = original[first], B = original[last]
                            let U = values[first], V = values[last], T = original[i + offset]
                            let old = B - A, new = V - U
                            if old == new { values[i + offset] = T + (U - A) }
                            else if old != 0 {
                                if T < min(A, B) { values[i + offset] += A < B ? U - A : V - B }
                                else if T > max(A, B) { values[i + offset] += A > B ? U - A : V - B }
                                else { values[i + offset] = U + (new * (T - A)) / old }
                            }
                        }
                        i = i < end ? i + 1 : start
                    }
                }
            }
            start = end + 1
        }
    }

    static func apply(data: OutlineData, coordinates: [Int16], shared: [[Int16]],
                      original: [Float], ends: [Int], count: Int) throws -> [Float] {
        let flags = try data.u16(0)
        let offset = try Int(data.u16(2))
        var p = 4
        var tuples: [Tuple] = []
        for _ in 0..<Int(flags & 0xfff) {
            let size = try Int(data.u16(p))
            let tupleFlags = try data.u16(p + 2)
            p += 4
            func vector() throws -> [Int16] {
                let result = try coordinates.indices.map { try data.i16(p + $0 * 2) }
                p += coordinates.count * 2
                return result
            }
            let peak: [Int16]
            if tupleFlags & 0x8000 != 0 { peak = try vector() }
            else {
                let index = Int(tupleFlags & 0xfff)
                guard shared.indices.contains(index) else { throw OutlineError.invalidData }
                peak = shared[index]
            }
            let start = try tupleFlags & 0x4000 != 0 ? vector() : nil
            let end = try tupleFlags & 0x4000 != 0 ? vector() : nil
            tuples.append(Tuple(size: size, flags: tupleFlags, peak: peak, start: start, end: end))
        }
        guard p <= offset else { throw OutlineError.invalidData }
        p = offset
        let sharedIndices = try flags & 0x8000 != 0 ? indices(data, &p, count: count) : nil
        var result = original
        var pending = false
        var hadPrivate = false
        for tuple in tuples {
            let bytes = try data.slice(p, p + tuple.size)
            p += tuple.size
            var cursor = 0
            let privatePoints = tuple.flags & 0x2000 != 0
            let points = try privatePoints ? indices(bytes, &cursor, count: count) : sharedIndices
            let number = points?.count ?? count
            let dx = try deltas(bytes, &cursor, count: number)
            let dy = try deltas(bytes, &cursor, count: number)
            let weight = scalar(tuple, coordinates)
            if weight == 0 { continue }
            if privatePoints && pending {
                interpolate(&result, original: original, indices: sharedIndices!, ends: ends, count: count)
                pending = false
            }
            let temporary = !ends.isEmpty && points != nil && (privatePoints || hadPrivate)
            var target = temporary ? original : result
            for i in 0..<number {
                let index = points?[i] ?? i
                target[index] = target[index].addingProduct(weight, dx[i])
                target[index + count] = target[index + count].addingProduct(weight, dy[i])
            }
            if temporary {
                interpolate(&target, original: original, indices: points!, ends: ends, count: count)
                for i in result.indices { result[i] += target[i] - original[i] }
            } else {
                result = target
                if points != nil && !ends.isEmpty { pending = true }
            }
            if privatePoints { hadPrivate = true }
        }
        if pending { interpolate(&result, original: original, indices: sharedIndices!, ends: ends, count: count) }
        guard result.allSatisfy({ $0.isFinite }) else { throw OutlineError.invalidData }
        return result
    }
}
