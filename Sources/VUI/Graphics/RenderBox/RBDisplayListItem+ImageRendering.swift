//
//  File: RBDisplayListItem+ImageRendering.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBFill.Image: RBFillTransform {
    func minScale(transform: CGAffineTransform) -> Float {
        switch image.interpolation {
        case .none: return 1
        case .low: return 0.5
        case .medium, .high: return 0
        }
    }

    func copy(in heap: RBHeap.Storage) -> Self {
        let result = self
        if let source = image.texture { heap.ownResource(source) }
        return result
    }

    mutating func concat(_ transform: RBAffineTransform, in heap: RBHeap.Storage) {
        let matrix = RBAffineTransform(self.transform) * transform
        self.transform = CGAffineTransform(a: CGFloat(Float(matrix.x.x)), b: CGFloat(Float(matrix.x.y)),
            c: CGFloat(Float(matrix.y.x)), d: CGFloat(Float(matrix.y.y)),
            tx: CGFloat(Float(matrix.origin.x)), ty: CGFloat(Float(matrix.origin.y)))
    }
}

extension RBDisplayList.GenericItem1 where Coverage == RBCoverage.Primitive, Fill == RBFill.Image {
    func canRenderImage(options: RBDisplayList.RenderingOptions) -> Bool {
        guard style == nil, blendMode == .normal,
              (2...5).contains(coverage.kind), coverage.flags == 0, coverage.mode <= 1,
              coverage.strokeWidth == 0, coverage.blurDistance == 0,
              alpha.isFinite, (0...1).contains(alpha), fill.destinationRect == nil,
              coverage.rect.size.x > 0, coverage.rect.size.y > 0,
              fill.image.maskColor == nil, [.none, .low].contains(fill.image.interpolation),
              let texture = fill.image.texture, [.rgba8Unorm, .bgra8Unorm].contains(texture.pixelFormat),
              fill.tint.indices.allSatisfy({ fill.tint[$0].isFinite && (0...1).contains(fill.tint[$0]) }),
              RBDisplayList.Style.isFiniteInvertible(fill.transform),
              canRenderClips(options: options) else { return false }
        let pixels = transform.concatenating(options.transform).concatenating(options.pixels)
        guard RBDisplayList.Style.isFiniteInvertible(pixels) else { return false }
        return coverage.lowering(pixelTransform:
            CGAffineTransform(scaleX: CGFloat(coverage.aspect), y: 1).concatenating(pixels),
            clipBounds: options.viewport) != nil
    }

    func renderImage(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                     offset: SIMD2<Int32>, masked: Bool, blend: RBBlendFunction) -> Bool {
        guard let context = state.context else {
            preconditionFailure("A prepared item requires its active task context.")
        }
        guard let scissor = pass.scissor else { return true }
        let options = context.pointee.task.options
        var pixels = transform.concatenating(options.transform).concatenating(options.pixels)
        pixels.tx += CGFloat(offset.x)
        pixels.ty += CGFloat(offset.y)
        let coverageOnly = blend.clipMode != nil
        let tint = fill.prepareTint(in: pass.colorSpace, alpha: alpha * (coverageOnly ? 1 : Float16(options.opacity)))
        let flags: UInt32 = (masked ? 1 : 0) | (fill.usesImageAlpha ? 2 : 0) |
            (pass.colorSpace == .linearSRGB ? 4 : 0) | (pass.usesScalarColor ? 8 : 0) |
            (blend.clipMode == 1 ? 16 : 0)
        let texture = state.preparedImage(for: self)
        guard let bindings = pass.imageBindings(texture.texture, interpolation: fill.image.interpolation),
              let draw = RBImageDraw(coverage: coverage, image: fill, itemTransform: pixels,
                tint: tint, viewport: pass.viewport,
                scissor: CGRect(x: Int(scissor.x), y: Int(scissor.y), width: Int(scissor.z), height: Int(scissor.w)),
                flags: flags, depth: pass.depth, coverageOnly: coverageOnly) else { return false }
        let shader: _Shader = coverageOnly
            ? (pass.clipDepthState == .write ? .taskImageCoverageDepth : .taskImageCoverage) : .taskImage
        let composition = coverageOnly ? blend.clipFirst == true
            ? BlendState(sourceBlendFactor: .one, destinationBlendFactor: .zero, blendOperation: .add) : .multiply
            : pass.colorBlend
        let textureID = pass.device.withQueueContext { pass.frame.textureID(texture) }
        return pass.append(shader: shader, vertices: draw.vertices, blend: composition,
            constants: draw.constants,
            state: SIMD2(coverageOnly ? 4 : 7, coverageOnly
                ? UInt32(blend.clipMode == 1 ? (blend.clipFirst == true ? 21 : 22) : (blend.clipFirst == true ? 19 : 20)) << 16
                : pass.blendStateBits(opaque: false) | (masked ? 16384 : 0)),
            bounds: draw.bounds, scissor: scissor, read: coverageOnly ? (blend.clipFirst == true ? 0 : 1) : ((pass.outputAttachment == 2 ? 4 : 2) | (masked ? 1 : 0)),
            write: coverageOnly ? 1 : (pass.outputAttachment == 2 ? 4 : 2),
            indexDraws: pass.device.primitiveIndexDraws(hasInnerMesh: draw.hasInnerMesh),
            bindings: bindings, depthState: coverageOnly ? pass.clipDepthState : .read,
            textures: [.init(identifier: textureID,
                             state: fill.image.interpolation == .none ? 1 : 2)])
    }
}

extension RBDisplayList.GenericItem1 where Coverage == RBCoverage.Path, Fill == RBFill.Image {
    func canRenderImage(options: RBDisplayList.RenderingOptions) -> Bool {
        guard style == nil, clip == nil || clip!.isRectangular, canRenderClips(options: options),
              blendMode == .normal, coverage.rule <= 1, coverage.mode <= 1,
              alpha.isFinite, (0...1).contains(alpha), options.viewport.origin == .zero,
              fill.coordinateMode == 2, fill.destinationRect == nil, !fill.usesImageAlpha,
              fill.image.maskColor == nil, [.none, .low].contains(fill.image.interpolation),
              let texture = fill.image.texture, [.rgba8Unorm, .bgra8Unorm].contains(texture.pixelFormat),
              fill.tint == SIMD4(repeating: 1),
              [fill.window.origin.x, fill.window.origin.y, fill.window.size.x, fill.window.size.y].allSatisfy(\.isFinite),
              fill.window.size.x > 0, fill.window.size.y > 0,
              RBDisplayList.Style.isFiniteInvertible(fill.transform) else { return false }
        let pixels = transform.concatenating(options.transform).concatenating(options.pixels)
        let basis = coverage.transform.map { $0.concatenating(pixels) } ?? pixels
        guard RBDisplayList.Style.isFiniteInvertible(pixels) else { return false }
        return RBPathAccumulator.buffer(for: coverage.path, transform: basis, clip: options.viewport) != nil
    }

    func renderImage(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                     offset: SIMD2<Int32>, masked: Bool, blend: RBBlendFunction) -> Bool {
        precondition(!masked && blend == .normal)
        guard let context = state.context, let params = state.params else {
            preconditionFailure("A Path item requires its active task and rendering parameters.")
        }
        let options = context.pointee.task.options
        var pixels = transform.concatenating(options.transform).concatenating(options.pixels)
        pixels.tx += CGFloat(offset.x)
        pixels.ty += CGFloat(offset.y)
        guard let immediate = RBPathImmediateRenderer(coverage: coverage, transform: pixels,
            pass: pass, arena: params.uploadBufferArena) else { return false }
        return immediate.render(fill, transform: RBAffineTransform(pixels),
            alpha: Float(alpha * Float16(options.opacity)), texture: state.preparedImage(for: self), params: params)
    }
}
