//
//  File: RBDisplayListLayerFilter.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

protocol RBLayerFilterValue {
    var canRenderPrepared: Bool { get }
    var canRenderInline: Bool { get }
    var commutesWithClip: Bool { get }
    var commutesWithScale: Bool { get }
    func copy() -> Self
    func prepare(_ state: RBDisplayList.RenderState) -> Bool
    func render(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                group: RBFilter.RenderGroup, offset: SIMD2<Int32>) -> Bool
    mutating func append(_ other: Self) -> Bool
    mutating func applyTransform(_ transform: RBDisplayList.CachedTransform)
    func dod(_ bounds: inout RBRect)
    func adjustROI(_ bounds: inout RBRect)
    func roi(_ bounds: inout RBRect)
    func executionStyle(bounds: CGRect, using builder: RBDisplayList.Builder) -> RBDisplayList.Style
}

extension RBLayerFilterValue {
    var canRenderPrepared: Bool { false }
    var canRenderInline: Bool { false }
}

extension RBFilter.GaussianBlur: RBLayerFilterValue {
    var canRenderPrepared: Bool {
        options.isEmpty && radii.x.isFinite && radii.y.isFinite &&
            radii.x >= 0 && radii.y >= 0 && radii.x <= 5.25 && radii.y <= 5.25
    }

    func render(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                group: RBFilter.RenderGroup, offset: SIMD2<Int32>) -> Bool {
        precondition(canRenderPrepared)
        if radii.x < 0.25 && radii.y < 0.25 { return true }
        let size = pass.bounds.size
        let renderer = RBFilter.BlurRenderer(radii: radii, size: SIMD2(Int(size.x), Int(size.y)))
        group.addMultipassRenderer(state, in: pass, renderer: renderer,
            origin: pass.bounds.origin, size: size, colorSpace: pass.colorSpace)
        return true
    }
    var commutesWithClip: Bool {
        precondition(options.isEmpty)
        return false
    }
    var commutesWithScale: Bool { true }
    func copy() -> Self { self }
    func prepare(_ state: RBDisplayList.RenderState) -> Bool { true }

    mutating func applyTransform(_ transform: RBDisplayList.CachedTransform) {
        radii *= RBAffineTransform(transform.clipTransform).scale2()
    }

    func dod(_ bounds: inout RBRect) { roi(&bounds) }

    func adjustROI(_ bounds: inout RBRect) {
        if radii.x != 0 || radii.y != 0 {
            bounds.outset(by: SIMD2(repeating: 1.5))
        }
    }

    func roi(_ bounds: inout RBRect) {
        guard !bounds.isEmpty,
              abs(bounds.size.x) < .greatestFiniteMagnitude,
              abs(bounds.size.y) < .greatestFiniteMagnitude else { return }
        let margin = SIMD2(fmaxf(0, (radii.x * 2.8).rounded(.up)),
                           fmaxf(0, (radii.y * 2.8).rounded(.up)))
        bounds.outset(by: margin)
    }

    func executionStyle(bounds: CGRect, using builder: RBDisplayList.Builder) -> RBDisplayList.Style {
        let style = RBDisplayList.FilterStyle(builder: builder, filter: self,
            transform: .identity, hasClip: false, filterOptions: [])
        style.clipBoundingRect = bounds
        return style
    }
}

extension RBFilter.ColorMatrix: RBLayerFilterValue {
    var canRenderInline: Bool { true }
    func prepare(_ state: RBDisplayList.RenderState) -> Bool { true }
    var commutesWithClip: Bool { true }
    var commutesWithScale: Bool { true }
    func copy() -> Self {
        Self(options: options, function: function.copy(), isPremultiplied: isPremultiplied)
    }

    func dod(_ bounds: inout RBRect) {
        if function.hasAlphaOffset { bounds = .infinite }
    }

    func applyTransform(_ transform: RBDisplayList.CachedTransform) {}

    func adjustROI(_ bounds: inout RBRect) {}
    func roi(_ bounds: inout RBRect) {}

    func executionStyle(bounds: CGRect, using builder: RBDisplayList.Builder) -> RBDisplayList.Style {
        let style = RBDisplayList.ColorMatrixStyle(builder: builder, matrix: function.colorMatrix(options: options),
            transform: .identity, hasClip: false, filterOptions: options, isPremultiplied: isPremultiplied)
        style.clipBoundingRect = bounds
        return style
    }
}

extension RBDisplayList {
    class LayerFilter {
        var next: LayerFilter?
        var inputBounds = RBRect(.zero)

        var commutesWithClip: Bool { preconditionFailure("Abstract layer filter") }
        var canRenderPrepared: Bool { false }
        var canRenderInline: Bool { false }
        var commutesWithScale: Bool { preconditionFailure("Abstract layer filter") }

        func copy(using builder: Builder) -> LayerFilter {
            preconditionFailure("Abstract layer filter")
        }
        func prepare(_ state: RenderState) -> Bool { preconditionFailure("Abstract layer filter") }
        func render(_ state: RenderState, in pass: RBRenderPass,
                    group: RBFilter.RenderGroup, offset: SIMD2<Int32>) -> Bool {
            preconditionFailure("Abstract layer filter")
        }
        func append(_ other: LayerFilter) -> Bool { false }
        // Retiring a filter does not retire its function value. Function
        // storage is independent of the Layer's child-destruction walk.
        func destroy() {}
        func applyTransform(_ transform: CachedTransform) { preconditionFailure("Abstract layer filter") }
        func dod(_ bounds: inout RBRect) { preconditionFailure("Abstract layer filter") }
        func adjustROI(_ bounds: inout RBRect) { preconditionFailure("Abstract layer filter") }
        func roi(_ bounds: inout RBRect) { preconditionFailure("Abstract layer filter") }
        func executionStyle(bounds: CGRect, using builder: RBDisplayList.Builder) -> Style { preconditionFailure("Abstract layer filter") }
    }

    final class GenericFilter<Filter: RBLayerFilterValue>: LayerFilter {
        var filter: Filter
        init(_ filter: Filter) { self.filter = filter }
        override func prepare(_ state: RenderState) -> Bool { filter.prepare(state) }
        override var canRenderPrepared: Bool { filter.canRenderPrepared }
        override var canRenderInline: Bool { filter.canRenderInline }
        override func render(_ state: RenderState, in pass: RBRenderPass,
                             group: RBFilter.RenderGroup, offset: SIMD2<Int32>) -> Bool {
            filter.render(state, in: pass, group: group, offset: offset)
        }
        override var commutesWithClip: Bool { filter.commutesWithClip }
        override var commutesWithScale: Bool { filter.commutesWithScale }
        override func copy(using builder: Builder) -> LayerFilter { GenericFilter(filter.copy()) }
        override func append(_ other: LayerFilter) -> Bool {
            guard let other = other as? GenericFilter<Filter> else { return false }
            return filter.append(other.filter)
        }
        override func dod(_ bounds: inout RBRect) { filter.dod(&bounds) }
        override func adjustROI(_ bounds: inout RBRect) { filter.adjustROI(&bounds) }
        override func roi(_ bounds: inout RBRect) { filter.roi(&bounds) }
        override func applyTransform(_ transform: CachedTransform) { filter.applyTransform(transform) }
        override func executionStyle(bounds: CGRect, using builder: RBDisplayList.Builder) -> Style { filter.executionStyle(bounds: bounds, using: builder) }
    }
}

// The retained command executor can consume this operation without a second
// raster group. The filter remains owned by the Layer throughout replay.
extension RBDisplayList.Layer {
    var singleOperationColorMatrixFilter: RBDisplayList.GenericFilter<RBFilter.ColorMatrix>? {
        guard let filter = firstFilter as? RBDisplayList.GenericFilter<RBFilter.ColorMatrix>,
              filter.next == nil, let input = singleItem,
              input.hasSampledColorFilterInput || input.hasPrimitiveColorFilterInput else { return nil }
        return filter
    }
}
