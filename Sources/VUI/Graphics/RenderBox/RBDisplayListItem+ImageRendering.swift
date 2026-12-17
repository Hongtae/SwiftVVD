//
//  File: RBDisplayListItem+ImageRendering.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBFill.Image: RBFillTransform {
    var paintAlpha: Float16 { tint.w }

    func minScale(transform: CGAffineTransform) -> Float {
        switch image.interpolation {
        case .none: return 1
        case .low: return 0.5
        case .medium, .high: return 0
        }
    }

    func copy(in heap: RBHeap.Storage) -> Self {
        let result = self
        if let source = image.sourceResource { heap.ownResource(source) }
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
        guard style == nil,
              blendMode == .normal || RBBlendFunction(blendMode: blendMode) != nil &&
                (fill.coordinateMode == 2 || options.receiverClip == nil),
              (2...5).contains(coverage.kind), coverage.flags == 0, coverage.mode <= 1,
              coverage.strokeWidth == 0 || coverage.kind == 2 && fill.coordinateMode == 2 &&
                coverage.strokeWidth.isFinite && coverage.strokeWidth > 0,
              coverage.blurDistance == 0,
              alpha.isFinite, (0...1).contains(alpha), fill.destinationRect == nil,
              (1...2).contains(fill.coordinateMode),
              fill.coordinateMode != 2 || (!fill.usesImageAlpha &&
                [fill.window.origin.x, fill.window.origin.y, fill.window.size.x, fill.window.size.y].allSatisfy(\.isFinite) &&
                fill.window.size.x > 0 && fill.window.size.y > 0),
              coverage.rect.size.x > 0, coverage.rect.size.y > 0,
              fill.image.maskColor == nil, [.none, .low].contains(fill.image.interpolation),
              let format = fill.image.pixelFormat, [.rgba8Unorm, .bgra8Unorm].contains(format),
              fill.tint.indices.allSatisfy({ fill.tint[$0].isFinite && (0...1).contains(fill.tint[$0]) }),
              RBDisplayList.Style.isFiniteInvertible(fill.transform),
              canRenderClips(options: options) else { return false }
        let pixels = options.pixelTransform(for: transform)
        guard RBDisplayList.Style.isFiniteInvertible(pixels) else { return false }
        return coverage.lowering(pixelTransform:
            CGAffineTransform(scaleX: CGFloat(coverage.aspect), y: 1).concatenating(pixels),
            clipBounds: options.viewport) != nil
    }

    func renderImage(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                     offset: SIMD2<Int32>, masked: Bool, blend: RBBlendFunction) -> Bool {
        precondition(blend == .normal || blend.clipMode != nil || blend.isPublicColorBlend &&
                     pass.outputAttachment == 0 && [.rgba8Unorm, .bgra8Unorm].contains(pass.colorFormat))
        guard let context = state.context else {
            preconditionFailure("A prepared item requires its active task context.")
        }
        guard let scissor = pass.scissor else { return true }
        let options = context.pointee.task.options
        let pixels = options.pixelTransform(for: transform, offset: offset)
        let coverageOnly = blend.clipMode != nil
        let tint = fill.prepareTint(in: pass.colorSpace, alpha: alpha * (coverageOnly ? 1 : Float16(options.opacity)))
        guard let texture = state.preparedImage(for: self) else { return false }
        // The prepared texture describes the components delivered by its sampler.
        let decodeSRGB: UInt32 = 1 << 2
        let encodeSRGB: UInt32 = 1 << 8
        let transfer: UInt32 = (texture.colorSpace ?? .sRGB) == pass.colorSpace ? 0 :
            pass.colorSpace == .linearSRGB ? decodeSRGB : encodeSRGB
        let usesLinearFiltering = RenderBackend.usesRGBA8LinearFiltering(texture.gpuTexture,
            interpolation: fill.image.interpolation)
        let flags: UInt32 = (masked ? 1 : 0) | (fill.usesImageAlpha ? 2 : 0) |
            transfer | (pass.usesScalarColor ? 8 : 0) |
            (blend.clipMode == 1 ? 16 : 0) | (!coverageOnly && blend != .normal ? blend.function << 16 : 0)
            | (usesLinearFiltering ? 128 : 0)
        guard let bindings = pass.imageBindings(texture.gpuTexture, interpolation: fill.image.interpolation),
              let draw = RBImageDraw(coverage: coverage, image: fill, itemTransform: pixels,
                tint: tint, viewport: pass.viewport,
                scissor: CGRect(x: Int(scissor.x), y: Int(scissor.y), width: Int(scissor.z), height: Int(scissor.w)),
                flags: flags, depth: pass.depth, coverageOnly: coverageOnly) else { return false }
        // Keep sampled paint independent of shape and mask coverage until
        // destination composition. Blends with partial-coverage factors use
        // hardware composition; the others read the destination in the shader.
        let factors: BlendState? = coverageOnly ? nil : blend == .normal ? pass.colorBlend :
            blend.colorBlendState(partialCoverage: masked || draw.hasPartialCoverage)
        let shader: _Shader = coverageOnly
            ? (pass.clipDepthState == .write ? .taskImageCoverageDepth : .taskImageCoverage)
            : (factors == nil ? .taskBlendImage : .taskImage)
        let composition = coverageOnly ? blend.clipFirst == true
            ? BlendState(sourceBlendFactor: .one, destinationBlendFactor: .zero, blendOperation: .add) : .multiply
            : factors ?? .opaque
        let blendBits = blend == .normal ? pass.blendStateBits(opaque: false) :
            (blend == .plusLighter ? 11 : blend.function) << 16
        let textureID = pass.device.withQueueContext { pass.frame.textureID(texture) }
        var vertices = draw.vertices
        var rasterViewport: CGRect?
        var maskCoordinates: RBImageCoordinateMap?
        var indices = pass.device.primitiveIndexDraws(hasInnerMesh: draw.hasInnerMesh)
        if let clipped = draw.coverageViewport {
            if vertices.isEmpty { return true }
            rasterViewport = clipped
            indices = [(pass.device.indexRegions[0], vertices.count)]
        } else if let raster = draw.rasterViewport {
            for i in vertices.indices {
                vertices[i].position = RBPrimitiveRaster.position(vertices[i].position,
                    viewport: pass.viewport, rasterViewport: raster)
            }
            rasterViewport = raster
        } else if blend.clipMode == 1, usesLinearFiltering, draw.hasHardRectangle, !draw.hasInnerMesh,
           let clipped = RBPrimitiveRaster.guardClippedQuad(vertices, in: pass.viewport) {
            let mask = RBImageCoordinateMap.inverseMask(clipped, in: pass.viewport)
            vertices = mask.vertices
            maskCoordinates = mask.coordinates
            if vertices.isEmpty { return true }
            rasterViewport = clipped.viewport
            indices = [(pass.device.indexRegions[0], vertices.count)]
        }
        return pass.append(shader: shader, vertices: vertices, blend: composition,
            constants: draw.constants,
            state: SIMD2(coverageOnly ? 4 : 7, coverageOnly
                ? UInt32(blend.clipMode == 1 ? (blend.clipFirst == true ? 21 : 22) : (blend.clipFirst == true ? 19 : 20)) << 16
                : blendBits | (masked ? 16384 : 0)),
            bounds: draw.bounds, scissor: scissor, read: coverageOnly ? (blend.clipFirst == true ? 0 : 1) : ((pass.outputAttachment == 2 ? 4 : 2) | (masked ? 1 : 0)),
            write: coverageOnly ? 1 : (pass.outputAttachment == 2 ? 4 : 2),
            indexDraws: indices,
            bindings: bindings, depthState: coverageOnly ? pass.clipDepthState : .read,
            textures: [.init(identifier: textureID,
                             state: fill.image.interpolation == .none ? 1 : 2)],
            rasterViewport: rasterViewport, maskCoordinates: maskCoordinates)
    }
}

extension RBDisplayList.GenericItem1 where Coverage == RBCoverage.Path, Fill == RBFill.Image {
    func canRenderImage(options: RBDisplayList.RenderingOptions) -> Bool {
        guard style == nil, canRenderClips(options: options),
              blendMode == .normal || RBBlendFunction(blendMode: blendMode) != nil,
              coverage.rule <= 1, coverage.mode <= 1,
              alpha.isFinite, (0...1).contains(alpha), options.viewport.origin == .zero,
              fill.coordinateMode == 2, fill.destinationRect == nil, !fill.usesImageAlpha,
              fill.image.maskColor == nil, [.none, .low].contains(fill.image.interpolation),
              let format = fill.image.pixelFormat, [.rgba8Unorm, .bgra8Unorm].contains(format),
              fill.tint == SIMD4(repeating: 1),
              [fill.window.origin.x, fill.window.origin.y, fill.window.size.x, fill.window.size.y].allSatisfy(\.isFinite),
              fill.window.size.x > 0, fill.window.size.y > 0,
              RBDisplayList.Style.isFiniteInvertible(fill.transform) else { return false }
        let pixels = options.pixelTransform(for: transform)
        let basis = coverage.transform.map { $0.concatenating(pixels) } ?? pixels
        guard RBDisplayList.Style.isFiniteInvertible(pixels) else { return false }
        return RBPathAccumulator.canAccumulate(coverage.path, transform: basis, clip: options.viewport)
    }

    func renderImage(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                     offset: SIMD2<Int32>, masked: Bool, blend: RBBlendFunction) -> Bool {
        precondition(blend == .normal || blend.isPublicColorBlend && pass.outputAttachment == 0 &&
                     [.rgba8Unorm, .bgra8Unorm].contains(pass.colorFormat))
        guard let context = state.context, let params = state.params else {
            preconditionFailure("A Path item requires its active task and rendering parameters.")
        }
        let options = context.pointee.task.options
        let pixels = options.pixelTransform(for: transform, offset: offset)
        guard let immediate = RBPathImmediateRenderer(coverage: coverage, transform: pixels,
            pass: pass, arena: params.uploadBufferArena) else { return false }
        guard let texture = state.preparedImage(for: self) else { return false }
        return immediate.render(fill, transform: RBAffineTransform(pixels),
            masked: masked, alpha: Float(alpha * Float16(options.opacity)), blend: blend,
            texture: texture, params: params)
    }
}
