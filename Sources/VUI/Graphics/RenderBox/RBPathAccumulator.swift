//
//  File: RBPathAccumulator.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

struct RBPathAccumulator: RBPathFlattenedConsumer {
    // The single-buffer adapter has a conservative shared-region budget.
    // Paths requiring another region retain the preceding mask route.
    private static let singleBufferCapacity = 64 * 1024

    struct Segment {
        var first: UInt32
        var step: Float
        var control1: SIMD2<Float>
        var control2: SIMD2<Float>
        var end: SIMD2<Float>
    }

    struct Buffer {
        let data: Data
        let edges: Int
        let containsLines: Bool
        let bounds: CGRect
        let clipBounds: CGRect
    }

    private var points: [SIMD2<Float>] = []
    private var segments: [Segment] = []
    private var virtualCount: UInt32 = 0
    private var subpathStart = -1
    private var subpathVirtualCount: UInt32 = 0
    private var maximumSubdivisionCount = 0
    private var curveMode = false
    private var fitsBuffer = true

    private var count: Int { curveMode ? segments.count : points.count }

    mutating func beginSubpath() {
        subpathStart = count
        subpathVirtualCount = virtualCount
    }

    mutating func cullSubpath() -> Bool {
        guard subpathStart >= 0 else { return false }
        if curveMode { segments.removeLast(segments.count - subpathStart) }
        else { points.removeLast(points.count - subpathStart) }
        virtualCount = subpathVirtualCount
        subpathStart = -1
        return true
    }

    mutating func popBack() -> Bool {
        guard fitsBuffer, count > 0 else { return false }
        if curveMode {
            let removed = segments.removeLast()
            if segments.last?.first == removed.first { segments.removeLast() }
            virtualCount = removed.first
        } else { points.removeLast() }
        return true
    }

    mutating func pushBack(_ start: SIMD2<Float>, _ end: SIMD2<Float>) {
        if curveMode {
            let third: Float = 1 / 3
            let delta = end - start
            let reverse = start - end
            pushBack(start, SIMD2(start.x.addingProduct(third, delta.x),
                                 start.y.addingProduct(third, delta.y)),
                     SIMD2(end.x.addingProduct(third, reverse.x),
                           end.y.addingProduct(third, reverse.y)), end, count: 1)
        } else {
            guard fitsBuffer, points.count * 8 + 32 <= Self.singleBufferCapacity else {
                fitsBuffer = false
                return
            }
            if points.isEmpty {
                points.append(start)
            } else if subpathStart == count {
                points.append(SIMD2(repeating: .infinity))
                points.append(start)
            }
            points.append(end)
        }
    }

    mutating func pushBack(_ p0: SIMD2<Float>, _ p1: SIMD2<Float>,
                           _ p2: SIMD2<Float>, _ p3: SIMD2<Float>, count: Int) {
        guard fitsBuffer, segments.count * 32 + 64 <= Self.singleBufferCapacity else {
            fitsBuffer = false
            return
        }
        if segments.last?.end != p0 {
            segments.append(Segment(first: virtualCount, step: 0,
                control1: SIMD2(repeating: .infinity),
                control2: SIMD2(repeating: .infinity), end: p0))
        }
        segments.append(Segment(first: virtualCount, step: 1 / Float(count),
                                control1: p1, control2: p2, end: p3))
        virtualCount += UInt32(count)
        maximumSubdivisionCount = max(maximumSubdivisionCount, count)
    }

    private mutating func commitBuffer(bounds: CGRect, clip: CGRect) -> Buffer? {
        guard fitsBuffer else { return nil }
        if curveMode && maximumSubdivisionCount == 1 {
            for (index, segment) in segments.enumerated() {
                if index > 0 && segment.step == 0 { points.append(SIMD2(repeating: .infinity)) }
                points.append(segment.end)
            }
            curveMode = false
        }
        let data: Data
        let edges: Int
        if curveMode {
            guard !segments.isEmpty else { return nil }
            segments[0].first = UInt32(segments.count - 1)
            segments[0].step = Float(bitPattern: virtualCount)
            data = segments.withUnsafeBytes { Data($0) }
            edges = Int(virtualCount)
        } else {
            guard points.count > 1 else { return nil }
            let header = [UInt32(points.count - 1), UInt32(0)]
            var bytes = header.withUnsafeBytes { Data($0) }
            bytes.append(points.withUnsafeBytes { Data($0) })
            data = bytes
            edges = points.count - 1
        }
        // Larger paths retain the existing mask route until spilling is supported.
        guard data.count <= Self.singleBufferCapacity else { return nil }
        return Buffer(data: data, edges: edges, containsLines: !curveMode,
                      bounds: bounds, clipBounds: clip)
    }

    static func buffer(for path: Path, transform: CGAffineTransform,
                       clip: CGRect = .infinite) -> Buffer? {
        path.withRBPath { buffer(for: $0, transform: transform, clip: clip) }
    }

    static func buffer(for path: RBPath, transform: CGAffineTransform,
                       clip: CGRect = .infinite) -> Buffer? {
        var accumulator = Self()
        return accumulator.accumulate(path, transform: transform, clip: clip)
    }

    mutating func accumulate(_ path: Path, transform: CGAffineTransform, clip: CGRect) -> Buffer? {
        path.withRBPath { accumulate($0, transform: transform, clip: clip) }
    }

    mutating func accumulate(_ path: RBPath, transform: CGAffineTransform, clip: CGRect) -> Buffer? {
        guard RBDisplayList.Style.isFiniteInvertible(transform) else { return nil }
        path.forEach { element in
            switch element {
            case .curve, .quadCurve: curveMode = true
            default: break
            }
        }
        var flattener = RBPathFlattener()
        guard flattener.map(path, transform: transform, clip: clip, consumer: &self)
        else { return nil }
        return commitBuffer(bounds: flattener.bounds, clip: clip)
    }
}
