//
//  File: RBCoverage+Stroke.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

protocol RBStrokePath {
    func bounds(cap: CGLineCap, join: CGLineJoin, miterLimit: Float) -> RBRect
    func copy(in heap: RBHeap.Storage) -> Self
    mutating func destroy()
}

protocol RBStrokeGenerator {
    func generate<Consumer: RBStrokeLineConsumer>(
        to consumer: Consumer, transform: CGAffineTransform, clip: RBRect
    ) -> Bool
}

extension RBCoverage {
    struct StrokeInfo {
        let kind: UInt8
        let cap: CGLineCap
        let join: CGLineJoin
        let flags: UInt8
        let mode: UInt8
        let miterLimit: Float
        let alpha: Float
    }

    struct StrokeablePath: RBStrokePath {
        var path: RBPath
        let transform: UnsafePointer<CGAffineTransform>?
        let width: Float
        let phase: Float
        let dash: UnsafeBufferPointer<Float>

        init(path: RBPath, transform: CGAffineTransform?, width: Float,
             phase: Float, dash: UnsafeBufferPointer<Float>, heap: RBHeap.Storage) {
            self.path = path
            self.transform = transform.map { UnsafePointer(heap.emplace($0)) }
            self.width = width
            self.phase = phase
            if dash.isEmpty {
                self.dash = .init(start: nil, count: 0)
            } else {
                let pointer = heap.withUnsafeMutablePointerToHeader {
                    $0.pointee.allocate(byteCount: dash.count * MemoryLayout<Float>.stride,
                                        alignmentMask: MemoryLayout<Float>.alignment - 1)
                }.bindMemory(to: Float.self, capacity: dash.count)
                pointer.initialize(from: dash.baseAddress!, count: dash.count)
                self.dash = .init(start: pointer, count: dash.count)
            }
        }

        func copy(in heap: RBHeap.Storage) -> Self {
            Self(path: path, transform: transform?.pointee, width: width,
                 phase: phase, dash: dash, heap: heap)
        }

        mutating func destroy() { path.release() }

        func bounds(cap: CGLineCap, join: CGLineJoin, miterLimit: Float) -> RBRect {
            let consumer = RBPathFixedWidthLineBounds(width: width, cap: cap,
                                                      join: join, miterLimit: miterLimit)
            path.map(to: consumer, transform: transform?.pointee)
            return consumer.coverageBounds
        }

        func map<Consumer: RBStrokeLineConsumer>(
            to consumer: Consumer, basis: RBAffineTransform, translation: SIMD2<Double>,
            clip: RBRect, cap: CGLineCap, join: CGLineJoin, miterLimit: Float
        ) -> Bool {
            var inverse = basis
            guard inverse.invert() else { return false }
            var clip = clip.applying(inverse.cgAffineTransform)
            var expansion = width * Float(0.7071067690849304)
            if join == .miter { expansion = max(expansion, width * 0.5 * max(miterLimit, 1)) }
            clip.outset(by: SIMD2(repeating: expansion))
            var transform = self.transform?.pointee ?? .identity
            transform.tx += CGFloat(translation.x)
            transform.ty += CGFloat(translation.y)
            return RBStroke.flattenPoints(path, transform: transform, width: width,
                lineCap: cap, lineJoin: join, miterLimit: miterLimit,
                flatness: Float(0.25) * RBFloatMath.reciprocal(basis.scale()),
                clip: clip, pattern: dash, phase: phase, consumer: consumer)
        }
    }

    struct Stroke<Path: RBStrokePath>: RBCoverageValue {
        var path: Path
        var cachedBounds: RBRect = .infinite
        var kind: UInt8 = 0
        var cap: CGLineCap
        var join: CGLineJoin
        var flags: UInt8 = 15
        var mode: UInt8
        var miterLimit: Float

        var info: StrokeInfo {
            .init(kind: kind, cap: cap, join: join, flags: flags, mode: mode,
                  miterLimit: miterLimit, alpha: 1)
        }

        mutating func bounds(transform: CGAffineTransform, flags: RBDisplayList.BoundsFlags) -> RBRect {
            if abs(cachedBounds.size.x) >= Float.greatestFiniteMagnitude ||
                abs(cachedBounds.size.y) >= Float.greatestFiniteMagnitude {
                cachedBounds = path.bounds(cap: cap, join: join, miterLimit: miterLimit)
            }
            return cachedBounds.applying(transform)
        }

        func minScale(transform: CGAffineTransform) -> Float { kind == 0 && mode == 1 ? 1 : 0 }

        func copy(in heap: RBHeap.Storage) -> Self {
            var copy = self
            copy.path = path.copy(in: heap)
            return copy
        }

        mutating func destroy() { path.destroy() }
    }
}

extension RBCoverage.Stroke: RBStrokeGenerator where Path == RBCoverage.StrokeablePath {
    init?(path: VUI.Path, style: StrokeStyle, mode: UInt8, heap: RBHeap.Storage) {
        guard style.lineWidth.isFinite, style.lineWidth > 0,
              style.miterLimit.isFinite, style.dashPhase.isFinite,
              style.dash.allSatisfy(\.isFinite) else { return nil }
        var pattern = style.dash.map { abs(Float($0)) }
        if !pattern.count.isMultiple(of: 2) { pattern += pattern }
        let total = pattern.reduce(Float(0), +)
        guard total.isFinite, Float(style.lineWidth).isFinite, Float(style.lineWidth) > 0,
              Float(style.dashPhase).isFinite, Float(style.miterLimit).isFinite else { return nil }
        if !(total > Float(bitPattern: 0x34000000)) { pattern.removeAll() }
        // Mixed zero intervals retain their existing executor until admitted.
        guard pattern.allSatisfy({ $0 > 0 }) else { return nil }
        let retained: RBPath
        switch path.storage {
        case let .path(box): retained = RBPath(box)
        case let .ellipse(rect) where rect.width != rect.height:
            retained = RBPath.ellipse(rect)
        case let .roundedRect(rounded) where !style.dash.isEmpty:
            guard case let .uniform(radius) = rounded.radii, radius.isFinite, radius != 0 else { return nil }
            retained = RBPath.roundedRectElement(rounded.rect,
                cornerSize: CGSize(width: radius, height: radius), continuous: rounded.style == .continuous)
        default: return nil
        }
        self = pattern.withUnsafeBufferPointer {
            Self(path: .init(path: retained, transform: nil, width: Float(style.lineWidth),
                            phase: Float(style.dashPhase), dash: $0, heap: heap),
                 cap: style.lineCap, join: style.lineJoin == .miter && style.miterLimit <= 0 ? .bevel : style.lineJoin,
                 mode: mode, miterLimit: Float(style.miterLimit))
        }
    }

    func generate<Consumer: RBStrokeLineConsumer>(
        to consumer: Consumer, transform: CGAffineTransform, clip: RBRect
    ) -> Bool {
        let basis = RBAffineTransform(x: SIMD2(Double(transform.a), Double(transform.b)),
                                     y: SIMD2(Double(transform.c), Double(transform.d)), origin: .zero)
        var inverse = basis
        guard inverse.invert(), path.width.isFinite, path.width > 0,
              path.phase.isFinite, path.dash.allSatisfy({ $0.isFinite && $0 > 0 }),
              miterLimit.isFinite, basis.scale().isFinite, basis.scale() > 0 else { return false }
        let translation = SIMD2(
            (inverse.x.x * Double(transform.tx)).addingProduct(inverse.y.x, Double(transform.ty)),
            (inverse.x.y * Double(transform.tx)).addingProduct(inverse.y.y, Double(transform.ty)))
        return path.map(to: consumer, basis: basis, translation: translation, clip: clip,
                        cap: cap, join: join, miterLimit: miterLimit)
    }

    // Dash and curve validation belong to the generator. Only the draw has
    // the final scissor and offset needed to retain its line points.
    func canGenerateLines(transform: CGAffineTransform, clip: RBRect) -> Bool {
        generate(to: DiscardingStrokeConsumer(), transform: transform, clip: clip)
    }
}

private final class DiscardingStrokeConsumer: RBStrokeLineConsumer {
    func closepath(_ join: Int16) {}
    func moveto(_ position: SIMD2<Float>, _ attribute: RBStroke.Point) {}
    func lineto(_ position: SIMD2<Float>, _ attribute: RBStroke.Point, _ join: Int16) {}
    func skipto(_ position: SIMD2<Float>, _ attribute: RBStroke.Point) {}
    func tangent(_ direction: SIMD2<Float>, _ kind: Int) {}
}
