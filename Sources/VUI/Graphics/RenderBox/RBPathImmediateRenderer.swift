//
//  File: RBPathImmediateRenderer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

// The immediate owner commits CPU path storage before constructing the
// renderer's input records. The Frame owns the uploaded regions after return.
struct RBPathImmediateRenderer {
    private var accumulator: RBPathAccumulator
    private let buffers: [RBPathRenderer.Buffer]
    private let bounds: RBRect
    private let rule: UInt8
    private let mode: UInt8
    private unowned let pass: RBRenderPass

    init?(coverage: RBCoverage.Path, transform: CGAffineTransform,
          pass: RBRenderPass, arena: RenderUploadBufferArena) {
        var accumulator = RBPathAccumulator()
        let basis = coverage.transform.map { $0.concatenating(transform) } ?? transform
        guard let buffer = accumulator.accumulate(coverage.path, transform: basis, clip: pass.viewport),
              let region = buffer.data.withUnsafeBytes({ arena.copy($0, alignment: 16) }) else { return nil }
        self.accumulator = accumulator
        self.pass = pass
        rule = coverage.rule
        mode = coverage.mode
        buffers = [.init(region: region, edges: buffer.edges, containsLines: buffer.containsLines)]
        bounds = RBRect(buffer.bounds)
    }

    func render(_ color: RBFill.Color, masked: Bool = false, blend: RBBlendFunction = .normal,
                params: RBRenderParams) -> Bool {
        buffers.withUnsafeBufferPointer { buffers in
            let record = RBPathRenderer.Record(buffers: buffers, bounds: bounds, transform: .identity)
            return RBPathRenderer(pass: pass, records: [record], rule: rule, mode: mode)
                .render(color, masked: masked, blend: blend, params: params)
        }
    }

    func renderCoverage(alpha: Float, inverse: Bool, first: Bool, params: RBRenderParams) -> Bool {
        buffers.withUnsafeBufferPointer { buffers in
            let record = RBPathRenderer.Record(buffers: buffers, bounds: bounds, transform: .identity)
            return RBPathRenderer(pass: pass, records: [record], rule: rule, mode: mode)
                .renderCoverage(alpha: alpha, inverse: inverse, first: first, params: params)
        }
    }

    func render(_ paint: RBFill.Custom, coordinates: [SIMD2<Float>],
                alpha: Float16, masked: Bool, blend: RBBlendFunction = .normal,
                images: [Result<RBTexture.Owner, any Error>], params: RBRenderParams) -> Bool {
        buffers.withUnsafeBufferPointer { buffers in
            let record = RBPathRenderer.Record(buffers: buffers, bounds: bounds, transform: .identity)
            let renderer = RBPathRenderer(pass: pass, records: [record], rule: rule, mode: mode)
            return renderer.render(paint, coordinates: coordinates,
                alpha: alpha, masked: masked, blend: blend, images: images, params: params)
        }
    }

    func render(_ gradient: RBFill.Gradient, transform: RBAffineTransform,
                masked: Bool = false, alpha: Float, blend: RBBlendFunction = .normal,
                params: RBRenderParams) -> Bool {
        buffers.withUnsafeBufferPointer { buffers in
            let record = RBPathRenderer.Record(buffers: buffers, bounds: bounds, transform: .identity)
            return RBPathRenderer(pass: pass, records: [record], rule: rule, mode: mode)
                .render(gradient, transform: transform, masked: masked,
                        alpha: alpha, blend: blend, params: params)
        }
    }
    func render(_ image: RBFill.Image, transform: RBAffineTransform,
                masked: Bool = false, alpha: Float, blend: RBBlendFunction = .normal,
                texture: RBTexture, params: RBRenderParams) -> Bool {
        buffers.withUnsafeBufferPointer { buffers in
            let record = RBPathRenderer.Record(buffers: buffers, bounds: bounds, transform: .identity)
            return RBPathRenderer(pass: pass, records: [record], rule: rule, mode: mode)
                .render(image, transform: transform, masked: masked, alpha: alpha, blend: blend,
                        texture: texture, params: params)
        }
    }

}
