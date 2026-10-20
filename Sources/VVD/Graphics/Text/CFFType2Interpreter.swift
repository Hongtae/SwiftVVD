//
//  File: CFFType2Interpreter.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

struct CFFType2Interpreter {
    enum Format { case cff1, cff2 }
    let format: Format
    let subroutines: [OutlineData]
    let globalSubroutines: [OutlineData]
    let regionIDs: [[Int]]
    let weights: [Double]
    private var variationIndex: Int
    private var stack: [Int32] = []
    private var position = SIMD2<Int32>.zero
    private var start: SIMD2<Int32>?
    private var drawn = false
    private var hints = 0
    private var operations = 0
    private(set) var elements: [GlyphOutlineSource.Element] = []

    init(format: Format, subroutines: [OutlineData], globalSubroutines: [OutlineData],
         variationIndex: Int = 0, regionIDs: [[Int]] = [], weights: [Double] = []) {
        self.format = format
        self.subroutines = subroutines
        self.globalSubroutines = globalSubroutines
        self.variationIndex = variationIndex
        self.regionIDs = regionIDs
        self.weights = weights
    }

    mutating func close() {
        if drawn { elements.append(.close) }
        start = nil
        drawn = false
    }

    private func point(_ value: SIMD2<Int32>) -> CGPoint {
        CGPoint(x: Double(value.x) / 65536, y: Double(value.y) / 65536)
    }

    private mutating func move(_ x: Int32, _ y: Int32) {
        close()
        position &+= SIMD2(x, y)
        start = position
    }

    private mutating func begin() throws {
        if !drawn {
            guard let start else { throw OutlineError.invalidData }
            elements.append(.move(point(start)))
            drawn = true
        }
    }

    private mutating func line(_ x: Int32, _ y: Int32) throws {
        try begin()
        position &+= SIMD2(x, y)
        elements.append(.line(point(position)))
    }

    private mutating func curve(_ a: Int32, _ b: Int32, _ c: Int32,
                                _ d: Int32, _ e: Int32, _ f: Int32) throws {
        try begin()
        position &+= SIMD2(a, b)
        let first = point(position)
        position &+= SIMD2(c, d)
        let second = point(position)
        position &+= SIMD2(e, f)
        elements.append(.cubic(point(position), first, second))
    }

    private mutating func blend() throws {
        guard let last = stack.popLast(), last & 0xffff == 0,
              regionIDs.indices.contains(variationIndex) else { throw OutlineError.invalidData }
        let n = Int(last >> 16)
        let ids = regionIDs[variationIndex]
        let k = ids.count
        guard n > 0, n <= stack.count / (k + 1) else { throw OutlineError.invalidData }
        let start = stack.count - n * (k + 1)
        for i in 0..<n {
            var weighted = 0.0
            for j in ids.indices {
                let delta = Double(stack[start + n + i * k + j]) / 65536
                weighted = weighted.addingProduct(weights[ids[j]], delta)
            }
            let truncated = (weighted * 65536).rounded(.towardZero)
            guard let value = Int64(exactly: truncated) else { throw OutlineError.invalidData }
            stack[start + i] &+= Int32(truncatingIfNeeded: value)
        }
        stack.removeSubrange((start + n)..<stack.count)
    }

    @discardableResult
    mutating func run(_ data: OutlineData, depth: Int = 0) throws -> Bool {
        guard depth < 20 else { throw OutlineError.invalidData }
        var p = 0
        while p < data.count {
            operations += 1
            guard operations <= 1_000_000, stack.count <= 513 else { throw OutlineError.invalidData }
            let byte = try Int(data.u8(p))
            p += 1
            let number: Int32?
            switch byte {
            case 32...246: number = Int32(byte - 139) << 16
            case 247...250:
                number = try Int32((byte - 247) * 256 + Int(data.u8(p)) + 108) << 16
                p += 1
            case 251...254:
                number = try Int32(-(byte - 251) * 256 - Int(data.u8(p)) - 108) << 16
                p += 1
            case 28:
                number = try Int32(data.i16(p)) << 16
                p += 2
            case 255:
                number = try data.i32(p)
                p += 4
            default: number = nil
            }
            if let number {
                stack.append(number)
                continue
            }
            var op = byte
            if op == 12 {
                op = try 0x0c00 | Int(data.u8(p))
                p += 1
            }
            if op == 15 {
                guard format == .cff2 else { throw OutlineError.unsupportedProgram }
                guard stack.count == 1, stack[0] & 0xffff == 0 else { throw OutlineError.invalidData }
                variationIndex = Int(stack.removeLast() >> 16)
                guard regionIDs.indices.contains(variationIndex) else { throw OutlineError.invalidData }
                continue
            }
            if op == 16 {
                guard format == .cff2 else { throw OutlineError.unsupportedProgram }
                try blend()
                continue
            }
            if op == 10 || op == 29 {
                guard let last = stack.popLast(), last & 0xffff == 0 else { throw OutlineError.invalidData }
                let subroutines = op == 10 ? self.subroutines : globalSubroutines
                let bias = subroutines.count < 1240 ? 107 : subroutines.count < 33900 ? 1131 : 32768
                let index = Int(last >> 16) + bias
                guard subroutines.indices.contains(index) else { throw OutlineError.invalidData }
                if try run(subroutines[index], depth: depth + 1) { return true }
                continue
            }
            if op == 11 || op == 14 {
                guard format == .cff1 else { throw OutlineError.unsupportedProgram }
                if op == 11 { return false }
                // The four/five-operand form needs a separate accented-glyph
                // source resolver. A subroutine endchar terminates all callers.
                guard stack.count <= 1 else { throw OutlineError.unsupportedProgram }
                stack.removeAll(keepingCapacity: true)
                return true
            }
            var args = stack
            stack = []
            if format == .cff1 {
                switch op {
                case 1, 3, 18, 23, 19, 20:
                    if !args.count.isMultiple(of: 2) { args.removeFirst() }
                case 21:
                    if args.count == 3 { args.removeFirst() }
                case 4, 22:
                    if args.count == 2 { args.removeFirst() }
                default: break
                }
            }
            func require(_ valid: Bool) throws { if !valid { throw OutlineError.invalidData } }
            switch op {
            case 1, 3, 18, 23, 19, 20:
                try require(args.count % 2 == 0)
                hints += args.count / 2
                if op == 19 || op == 20 {
                    let size = (hints + 7) / 8
                    try data.check(p, size)
                    p += size
                }
            case 4:
                try require(args.count == 1)
                move(0, args[0])
            case 21:
                try require(args.count == 2)
                move(args[0], args[1])
            case 22:
                try require(args.count == 1)
                move(args[0], 0)
            case 5:
                try require(args.count % 2 == 0)
                for i in stride(from: 0, to: args.count, by: 2) { try line(args[i], args[i + 1]) }
            case 6, 7:
                var horizontal = op == 6
                for value in args {
                    try line(horizontal ? value : 0, horizontal ? 0 : value)
                    horizontal.toggle()
                }
            case 8:
                try require(args.count % 6 == 0)
                for i in stride(from: 0, to: args.count, by: 6) {
                    try curve(args[i], args[i + 1], args[i + 2], args[i + 3], args[i + 4], args[i + 5])
                }
            case 24:
                try require(args.count >= 8 && (args.count - 2) % 6 == 0)
                for i in stride(from: 0, to: args.count - 2, by: 6) {
                    try curve(args[i], args[i + 1], args[i + 2], args[i + 3], args[i + 4], args[i + 5])
                }
                try line(args[args.count - 2], args[args.count - 1])
            case 25:
                try require(args.count >= 8 && (args.count - 6) % 2 == 0)
                for i in stride(from: 0, to: args.count - 6, by: 2) { try line(args[i], args[i + 1]) }
                let i = args.count - 6
                try curve(args[i], args[i + 1], args[i + 2], args[i + 3], args[i + 4], args[i + 5])
            case 26, 27:
                try require(args.count % 4 <= 1)
                var i = args.count % 4
                var extra: Int32 = i == 1 ? args[0] : 0
                while i < args.count {
                    if op == 26 { try curve(extra, args[i], args[i + 1], args[i + 2], 0, args[i + 3]) }
                    else { try curve(args[i], extra, args[i + 1], args[i + 2], args[i + 3], 0) }
                    extra = 0
                    i += 4
                }
            case 30, 31:
                try require(args.count % 4 <= 1)
                var horizontal = op == 31
                var i = 0
                while i < args.count {
                    try require(args.count - i >= 4)
                    let extra: Int32 = args.count - i == 5 ? args[i + 4] : 0
                    if horizontal { try curve(args[i], 0, args[i + 1], args[i + 2], extra, args[i + 3]) }
                    else { try curve(0, args[i], args[i + 1], args[i + 2], args[i + 3], extra) }
                    i += args.count - i == 5 ? 5 : 4
                    horizontal.toggle()
                }
            case 0x0c22:
                try require(args.count == 7)
                try curve(args[0], 0, args[1], args[2], args[3], 0)
                try curve(args[4], 0, args[5], 0 &- args[2], args[6], 0)
            case 0x0c23:
                try require(args.count == 13)
                try curve(args[0], args[1], args[2], args[3], args[4], args[5])
                try curve(args[6], args[7], args[8], args[9], args[10], args[11])
            case 0x0c24:
                try require(args.count == 9)
                try curve(args[0], args[1], args[2], args[3], args[4], 0)
                try curve(args[5], 0, args[6], args[7], args[8], 0 &- args[1] &- args[3] &- args[7])
            case 0x0c25:
                try require(args.count == 11)
                let sx = stride(from: 0, to: 10, by: 2).reduce(Int64(0)) { $0 + Int64(args[$1]) }
                let sy = stride(from: 1, to: 10, by: 2).reduce(Int64(0)) { $0 + Int64(args[$1]) }
                try curve(args[0], args[1], args[2], args[3], args[4], args[5])
                try curve(args[6], args[7], args[8], args[9],
                          abs(sx) > abs(sy) ? args[10] : Int32(truncatingIfNeeded: -sx),
                          abs(sx) > abs(sy) ? Int32(truncatingIfNeeded: -sy) : args[10])
            default: throw OutlineError.unsupportedProgram
            }
        }
        return false
    }
}
