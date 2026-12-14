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

    // Geometry admission precedes allocation. A caller can choose another
    // representation for unsupported geometry without retrying a failed upload.
    struct Geometry {
        let accumulator: RBPathAccumulator
        let buffer: RBPathAccumulator.Buffer
        let rule: UInt8
        let mode: UInt8

        init?(coverage: RBCoverage.Path, transform: CGAffineTransform, viewport: CGRect) {
            var accumulator = RBPathAccumulator()
            let basis = coverage.transform.map { $0.concatenating(transform) } ?? transform
            guard let buffer = accumulator.accumulate(coverage.path, transform: basis, clip: viewport)
            else { return nil }
            self.accumulator = accumulator
            self.buffer = buffer
            rule = coverage.rule
            mode = coverage.mode
        }
    }

    init?(coverage: RBCoverage.Path, transform: CGAffineTransform,
          pass: RBRenderPass, arena: RenderUploadBufferArena) {
        guard let geometry = Geometry(coverage: coverage, transform: transform, viewport: pass.viewport)
        else { return nil }
        self.init(geometry: geometry, pass: pass, arena: arena)
    }

    init?(geometry: Geometry, pass: RBRenderPass, arena: RenderUploadBufferArena) {
        let buffer = geometry.buffer
        guard let region = buffer.data.withUnsafeBytes({ arena.copy($0, alignment: 16) }) else { return nil }
        accumulator = geometry.accumulator
        self.pass = pass
        rule = geometry.rule
        mode = geometry.mode
        buffers = [.init(region: region, edges: buffer.edges, containsLines: buffer.containsLines)]
        bounds = RBRect(buffer.bounds)
    }

    private func withRenderer(_ draw: (RBPathRenderer) -> Bool) -> Bool {
        buffers.withUnsafeBufferPointer { buffers in
            let record = RBPathRenderer.Record(buffers: buffers, bounds: bounds, transform: .identity)
            return draw(RBPathRenderer(pass: pass, records: [record], rule: rule, mode: mode))
        }
    }

    func render(_ color: RBFill.Color, masked: Bool = false, blend: RBBlendFunction = .normal,
                params: RBRenderParams) -> Bool {
        withRenderer { renderer in
            renderer.render(color, masked: masked, blend: blend, params: params)
        }
    }

    func renderCoverage(alpha: Float, inverse: Bool, first: Bool, params: RBRenderParams) -> Bool {
        withRenderer { renderer in
            renderer.renderCoverage(alpha: alpha, inverse: inverse, first: first, params: params)
        }
    }

    func render(_ paint: RBFill.Custom, coordinates: [SIMD2<Float>],
                alpha: Float16, masked: Bool, blend: RBBlendFunction = .normal,
                images: [Result<RBTexture.Owner, any Error>], params: RBRenderParams) -> Bool {
        withRenderer { renderer in
            renderer.render(paint, coordinates: coordinates,
                            alpha: alpha, masked: masked, blend: blend, images: images, params: params)
        }
    }

    func render(_ gradient: RBFill.Gradient, transform: RBAffineTransform,
                masked: Bool = false, alpha: Float, blend: RBBlendFunction = .normal,
                params: RBRenderParams) -> Bool {
        withRenderer { renderer in
            renderer.render(gradient, transform: transform, masked: masked,
                            alpha: alpha, blend: blend, params: params)
        }
    }

    func render(_ image: RBFill.Image, transform: RBAffineTransform,
                masked: Bool = false, alpha: Float, blend: RBBlendFunction = .normal,
                texture: RBTexture, params: RBRenderParams) -> Bool {
        withRenderer { renderer in
            renderer.render(image, transform: transform, masked: masked, alpha: alpha, blend: blend,
                            texture: texture, params: params)
        }
    }
}
