//
//  File: RBDisplayListLayerEffect.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

protocol RBLayerEffectValue {
    static var ownsResources: Bool { get }
    func copy(using builder: RBDisplayList.Builder) -> Self
    mutating func destroy()
    var permitsAlphaOnlyInput: Bool { get }
    var canRenderPrepared: Bool { get }
    var needsZeroAlpha: Bool { get }
    func prepare(_ state: RBDisplayList.RenderState) -> Bool
    func roi(_ bounds: inout RBRect)
    func dod(_ bounds: inout RBRect)
    mutating func applyTransform(_ transform: RBDisplayList.CachedTransform)
    func render(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                source: RBTexture, transform: CGAffineTransform, window: RBRect,
                bounds: RBRect, filtered: Bool, masked: Bool, alpha: Float,
                offset: SIMD2<Int32>, blend: RBBlendFunction) -> Bool
}

extension RBLayerEffectValue {
    static var ownsResources: Bool { false }
    func copy(using builder: RBDisplayList.Builder) -> Self { self }
    mutating func destroy() {}
    var permitsAlphaOnlyInput: Bool { true }
}

extension RBDisplayList {
    class LayerEffect {
        var canRenderPrepared: Bool { false }
        var permitsAlphaOnlyInput: Bool { true }
        var needsZeroAlpha: Bool { preconditionFailure("Abstract layer effect") }
        func copy(using builder: Builder) -> LayerEffect { preconditionFailure("Abstract layer effect") }
        func prepare(_ state: RenderState) -> Bool { preconditionFailure("Abstract layer effect") }
        func roi(_ bounds: inout RBRect) { preconditionFailure("Abstract layer effect") }
        func dod(_ bounds: inout RBRect) { preconditionFailure("Abstract layer effect") }
        func applyTransform(_ transform: CachedTransform) -> LayerEffect { preconditionFailure("Abstract layer effect") }
        func render(_ state: RenderState, in pass: RBRenderPass,
                    source: RBTexture, transform: CGAffineTransform, window: RBRect,
                    bounds: RBRect, filtered: Bool, masked: Bool, alpha: Float,
                    offset: SIMD2<Int32>, blend: RBBlendFunction) -> Bool {
            preconditionFailure("Abstract layer effect")
        }
    }

    final class GenericEffect<Value: RBLayerEffectValue>: LayerEffect, RBHeapObject {
        private struct Payload {
            var value: Value
            var copyBeforeMutation: Bool
        }
        private weak var owner: RBHeap.Storage?
        private var payload: UnsafeMutablePointer<Payload>?
        private var registered = false

        init(_ value: Value, using builder: Builder, copyBeforeMutation: Bool = true) {
            // Scalar effects retire with their arena page. An ARC wrapper must
            // neither extend that lifetime nor register a second destruction.
            precondition(Value.ownsResources || _isPOD(Value.self))
            owner = builder.heap
            payload = builder.heap.emplace(Payload(value: value, copyBeforeMutation: copyBeforeMutation))
            super.init()
            if Value.ownsResources { builder.heap.ownObject(self) }
        }

        private func withPayload<Result>(_ body: (UnsafeMutablePointer<Payload>) -> Result) -> Result {
            guard let owner, let payload else { preconditionFailure("The layer effect arena has retired.") }
            return withExtendedLifetime(owner) { body(payload) }
        }
        func registerHeapObject(in heap: RBHeap.Storage) {
            precondition(Value.ownsResources && owner === heap && !registered)
            registered = true
        }
        func destroyHeapObject() {
            precondition(registered)
            guard let payload else { preconditionFailure("Layer effect has already retired.") }
            payload.pointee.value.destroy()
            self.payload = nil
            payload.deinitialize(count: 1)
        }
        deinit { precondition(!Value.ownsResources || payload == nil) }

        var value: Value { withPayload { $0.pointee.value } }
        var copyBeforeMutation: Bool { withPayload { $0.pointee.copyBeforeMutation } }
        override var canRenderPrepared: Bool { value.canRenderPrepared }
        override var permitsAlphaOnlyInput: Bool { value.permitsAlphaOnlyInput }
        override var needsZeroAlpha: Bool { value.needsZeroAlpha }
        override func copy(using builder: Builder) -> LayerEffect {
            GenericEffect(value.copy(using: builder), using: builder, copyBeforeMutation: false)
        }
        override func prepare(_ state: RenderState) -> Bool { value.prepare(state) }
        override func roi(_ bounds: inout RBRect) { value.roi(&bounds) }
        override func dod(_ bounds: inout RBRect) { value.dod(&bounds) }
        override func applyTransform(_ transform: CachedTransform) -> LayerEffect {
            if Value.ownsResources && copyBeforeMutation {
                let result = copy(using: transform.builder)
                return result.applyTransform(transform)
            }
            withPayload { $0.pointee.value.applyTransform(transform) }
            return self
        }
        override func render(_ state: RenderState, in pass: RBRenderPass,
                             source: RBTexture, transform: CGAffineTransform, window: RBRect,
                             bounds: RBRect, filtered: Bool, masked: Bool, alpha: Float,
                             offset: SIMD2<Int32>, blend: RBBlendFunction) -> Bool {
            value.render(state, in: pass, source: source, transform: transform, window: window,
                         bounds: bounds, filtered: filtered, masked: masked, alpha: alpha, offset: offset, blend: blend)
        }
    }
}

extension RBDisplayList.Layer {
    struct Effect {
        // The value carries an independently owned projection payload. Copies
        // allocate before mutation; a cached transform may reuse its result.
        private(set) var projection: MutableBox<RBProjectionMatrix>?
        private(set) var layerEffect: RBDisplayList.LayerEffect?

        var isEmpty: Bool { projection == nil && layerEffect == nil }

        init() {}

        init(projection: RBProjectionMatrix) {
            self.projection = MutableBox(projection)
        }

        init(_ effect: RBDisplayList.LayerEffect) {
            layerEffect = effect
        }

        func copy(using builder: RBDisplayList.Builder) -> Self {
            if let projection { return Self(projection: projection.value) }
            if let layerEffect { return Self(layerEffect.copy(using: builder)) }
            return Self()
        }

        func apply(to bounds: inout RBRect) {
            if let projection { bounds = bounds.applying(projection.value) }
            else { layerEffect?.dod(&bounds) }
        }

        mutating func applyTransform(_ transform: RBDisplayList.CachedTransform) {
            if let projection { self.projection = transform.transformProjection(projection) }
            else { layerEffect = layerEffect?.applyTransform(transform) }
        }
    }
}
