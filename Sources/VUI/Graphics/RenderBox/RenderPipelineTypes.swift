//
//  File: RenderPipelineTypes.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

enum _Shader {
    case stencil        // fill stencil, no fragment function
    case strokeLines
    case strokeJoins
    case strokeLinesSmooth
    case strokeJoinsSmooth
    case strokeLinesTask
    case strokeJoinsTask
    case strokeLinesTaskSmooth
    case strokeJoinsTaskSmooth
    case pathExterior
    case pathResolve
    case pathEdgesTask
    case pathInteriorTask
    case pathExteriorTask
    case pathColorTask
    case pathBlendColorTask
    case pathCoverageTask
    case pathCoverageDepthTask
    case glyphMaskTask
    case glyphColorMaskTask
    case glyphColorPlaneTask
    case glyphCoverageTask
    case glyphCoverageDepthTask
    case primitiveGradientTask
    case primitiveBlendGradientTask
    case pathImageTask
    case pathBlendImageTask
    case pathGradientTask
    case pathBlendGradientTask
    case pathEvenOddColorTask
    case vertexColor    // vertex color
    case vertexColorLinear
    case solidColor
    case customPosition
    case customLine
    case taskCustom
    case linearGradient
    case radialGradient
    case radial2Gradient
    case conicGradient
    case primitiveLinearGradient
    case primitiveRadialGradient
    case primitiveRadial2Gradient
    case primitiveRadial2GradientRaster
    case primitiveConicGradient
    case primitiveConicGradientRaster
    case planeColor
    case primitiveColor
    case primitiveEllipseLayer
    case primitiveColorHard
    case primitiveColorHardAxis
    case primitiveColorStroke
    case primitiveColorInverse
    case primitiveInverseRect
    case primitiveMaskedColor
    case primitiveBlendColor
    case primitiveMaskedBlendColor
    case planeScalarColor
    case primitiveScalarColor
    case primitiveScalarColorHard
    case primitiveMaskedScalarColor
    case primitiveCoverage
    case primitiveCoverageInverse
    case imageMaskCoverage
    case primitiveCoverageDepth
    case primitiveCoverageInverseDepth
    case imageMaskCoverageDepth
    case imageMaskFilteredCoverage
    case imageMaskFilteredCoverageDepth
    case primitiveGroup
    case image          // texture with tint color
    case imageQuadratic
    case imageAlpha     // alpha coverage with replacement color
    case imagePrimitive
    case imagePrimitiveBlend
    case imagePrimitiveQuadratic
    case imagePrimitiveBlendQuadratic
    case taskImage
    case taskBlendImage
    case layerImage
    case layerImageMasked
    case layerImageFiltered
    case layerImageFilteredMasked
    case taskImageCoverage
    case imageCoverageMask
    case taskImageCoverageDepth
    case imageClipInverse
    case tiledImage
    case tiledImagePrimitive
    case tiledImageCapsule
    case resizableImage
    case projectiveImage
    case rcImage        // for glyph, single(red) channel texture
    case resolveMask    // merge two masks (a8, r8) to render target (r8)

    case filterProjectionTransform
    case filterColorMatrix
    case filterColorMatrixLinear
    case filterColorMatrixNormalized
    case filterColorMatrixLinearNormalized
    case filterLayerColorMatrix
    case applyMaskUnorm8
    case applyMaskHalf
    case filterAlphaThreshold
    case filterBlur
    case taskBlur
    case taskBlurResample
    case imageLevel
    case textureCopy
    case taskColorMatrix
    case taskResolveAlpha
    case textureThreshold
    case textureThresholdMasked
    case taskThreshold
    case taskThresholdNeighbors
    case filterSrgbToLinear
    case filterLinearToSrgb
    case filterResolveLinear
    case passPlane
    case passPlaneSourceOver
    case layerPlane
    case layerThreshold
    case layerSpill
    case layerSpillMasked
    case layerSpillBlend
    case layerSpillBlendMasked

    case blendNormal
    case blendNormalExtended
    case blendNormalNormalized
    case blendNormalZeroAlpha
    case blendZeroSource
    case blendMultiply
    case blendScreen
    case blendOverlay
    case blendDarken
    case blendLighten
    case blendColorDodge
    case blendGradientCoverage
    case blendColorBurn
    case blendSoftLight
    case blendHardLight
    case blendDifference
    case blendExclusion
    case blendHue
    case blendSaturation
    case blendColor
    case blendLuminosity
    case blendClear
    case blendCopy
    case blendSourceIn
    case blendSourceOut
    case blendSourceAtop
    case blendDestinationOver
    case blendDestinationIn
    case blendDestinationOut
    case blendDestinationAtop
    case blendXor
    case blendPlusDarker
    case blendPlusLighter
}

extension _Shader {
    var isPrimitiveCoverage: Bool {
        self == .primitiveCoverage || self == .primitiveCoverageInverse || self == .imageMaskCoverage ||
            self == .primitiveCoverageDepth || self == .primitiveCoverageInverseDepth || self == .imageMaskCoverageDepth ||
            self == .taskImageCoverage || self == .taskImageCoverageDepth ||
            self == .imageMaskFilteredCoverage || self == .imageMaskFilteredCoverageDepth
    }
}

extension _Shader {
    // Task vertices are generated directly from command buffers. A depth
    // attachment alone does not select the projected vertex layout for them.
    var usesTaskVertices: Bool {
        isPathTask || isPathPaint || isStrokeTask || isGlyphTask || isPathCoverageTask ||
            self == .primitiveGradientTask || self == .primitiveBlendGradientTask
    }

    var primitiveTopology: PrimitiveType {
        if usesTaskVertices { return self == .pathInteriorTask ? .triangle : .triangleStrip }
        if isPrimitiveCoverage || isPrimitiveGradient { return .triangleStrip }
        switch self {
        case .primitiveColor, .primitiveEllipseLayer, .primitiveColorHard, .primitiveColorHardAxis,
             .primitiveColorStroke, .primitiveColorInverse, .primitiveInverseRect,
             .primitiveMaskedColor, .primitiveBlendColor, .primitiveMaskedBlendColor,
             .planeScalarColor, .primitiveScalarColor, .primitiveScalarColorHard, .primitiveMaskedScalarColor,
             .imageClipInverse, .imagePrimitive, .imagePrimitiveBlend,
             .imagePrimitiveQuadratic, .imagePrimitiveBlendQuadratic, .taskImage, .taskBlendImage,
             .layerImage, .layerImageMasked, .layerImageFiltered, .layerImageFilteredMasked,
             .taskBlur, .taskBlurResample, .imageLevel, .textureCopy, .taskColorMatrix, .taskResolveAlpha,
             .taskThreshold, .taskThresholdNeighbors, .textureThreshold, .textureThresholdMasked,
             .imageCoverageMask, .tiledImagePrimitive, .tiledImageCapsule, .passPlane, .passPlaneSourceOver,
             .layerPlane, .layerThreshold, .layerSpill, .layerSpillMasked, .layerSpillBlend, .layerSpillBlendMasked,
             .strokeLines, .strokeJoins, .strokeLinesSmooth, .strokeJoinsSmooth, .pathExterior:
            return .triangleStrip
        default:
            return .triangle
        }
    }

    func vertexDescriptor(positionedDepth: Bool) -> VertexDescriptor {
        if self == .stencil {
            return VertexDescriptor(
                attributes: [.init(format: .float2, offset: 0, bufferIndex: 0, location: 0)],
                layouts: [.init(stepRate: .vertex, stride: MemoryLayout<Float2>.stride)])
        }
        if usesTaskVertices || self == .pathExterior || self == .pathResolve {
            return VertexDescriptor()
        }
        if self == .strokeLines || self == .strokeJoins ||
            self == .strokeLinesSmooth || self == .strokeJoinsSmooth {
            let count = self == .strokeLines || self == .strokeLinesSmooth ? 4 : 3
            return VertexDescriptor(
                attributes: (0..<count).map {
                    .init(format: .float4, offset: $0 * MemoryLayout<SIMD4<Float>>.stride,
                          bufferIndex: 0, location: $0)
                },
                layouts: [.init(stepRate: .instance, stride: MemoryLayout<StrokeInstance>.stride)])
        }
        if isPrimitiveGradient || self == .tiledImagePrimitive || self == .tiledImageCapsule {
            return VertexDescriptor(
                attributes: (0..<3).map {
                    .init(format: .float2, offset: $0 * MemoryLayout<SIMD2<Float>>.stride,
                          bufferIndex: 0, location: $0)
                },
                layouts: [.init(stepRate: .vertex, stride: MemoryLayout<_PrimitiveGradientVertex>.stride)])
        }
        let projected = self == .projectiveImage || positionedDepth
        let texcoordOffset = projected ? MemoryLayout<_ProjectiveVertex>.offset(of: \.texcoord)!
                                       : MemoryLayout<_Vertex>.offset(of: \.texcoord)!
        let colorOffset = projected ? MemoryLayout<_ProjectiveVertex>.offset(of: \.color)!
                                    : MemoryLayout<_Vertex>.offset(of: \.color)!
        let stride = projected ? MemoryLayout<_ProjectiveVertex>.stride : MemoryLayout<_Vertex>.stride
        let position = VertexAttributeDescriptor(format: projected ? .float4 : .float2,
                                                 offset: 0, bufferIndex: 0, location: 0)
        let texcoord = VertexAttributeDescriptor(format: .float2, offset: texcoordOffset,
                                                 bufferIndex: 0, location: 1)
        let color = VertexAttributeDescriptor(format: .float4, offset: colorOffset,
                                              bufferIndex: 0, location: 2)
        // The flat color vertex shader skips texture coordinates. Projected
        // draws still use the shared vertex shader and its full input layout.
        let solid = self == .solidColor && !projected
        return VertexDescriptor(
            attributes: solid ? [position, color] : [position, texcoord, color],
            layouts: [.init(stepRate: .vertex, stride: stride)])
    }
}

enum _Stencil: Int, CaseIterable {
    case makeFill
    case makeStroke
    case testNonZero    // filled using the non-zero rule
    case testEven       // even-odd winding rule
    case testZero       // zero stencil (inverse of non-zero rule)
    case testOdd        // odd winding (inverse of even-odd rule)
    case ignore         // don't read stencil
}

struct _Vertex {
    var position: Float2
    var texcoord: Float2
    var color: Float4
}

/// Carries homogeneous clip coordinates so texture interpolation follows the
/// same projective divide as the rendered geometry.
struct _ProjectiveVertex {
    var position: Float4
    var texcoord: Float2
    var color: Float4
}

// Gradient coordinates follow the paint transform, independently of shape
// coordinates used by analytic coverage.
struct _PrimitiveGradientVertex {
    var position: SIMD2<Float>
    var coordinate: SIMD2<Float>
    var primitivePosition: SIMD2<Float>
}

extension _Shader {
    var isPrimitiveGradient: Bool {
        self == .primitiveLinearGradient || self == .primitiveRadialGradient ||
            self == .primitiveRadial2Gradient || self == .primitiveRadial2GradientRaster ||
            self == .primitiveConicGradient || self == .primitiveConicGradientRaster
    }
}

struct StrokeInstance {
    var previous: SIMD4<Float>
    var anchor: SIMD4<Float>
    var next: SIMD4<Float>
    var following: SIMD4<Float>
}

extension _Shader {
    var isStrokeTask: Bool {
        self == .strokeLinesTask || self == .strokeJoinsTask ||
            self == .strokeLinesTaskSmooth || self == .strokeJoinsTaskSmooth
    }

    var isPathTask: Bool {
        self == .pathEdgesTask || self == .pathInteriorTask || self == .pathExteriorTask
    }
}

extension _Shader {
    var isGlyphTask: Bool {
        isGlyphCoverageTask || self == .glyphColorMaskTask || self == .glyphColorPlaneTask
    }

    var isGlyphCoverageTask: Bool {
        self == .glyphMaskTask || self == .glyphCoverageTask || self == .glyphCoverageDepthTask
    }

    var isPathCoverageTask: Bool { self == .pathCoverageTask || self == .pathCoverageDepthTask }

    var isPathPaint: Bool { self == .pathColorTask || self == .pathBlendColorTask || self == .pathEvenOddColorTask || self == .pathGradientTask || self == .pathBlendGradientTask || self == .pathImageTask || self == .pathBlendImageTask }
}

extension _Shader {
    var supportsLayerOutput: Bool {
        switch self {
        case .primitiveColor, .primitiveEllipseLayer, .primitiveColorHard, .primitiveColorStroke, .primitiveColorInverse,
             .primitiveMaskedColor, .taskImage, .pathColorTask, .pathEvenOddColorTask, .pathBlendColorTask,
             .glyphColorMaskTask, .glyphColorPlaneTask,
             .primitiveGradientTask, .pathGradientTask, .pathImageTask, .taskColorMatrix, .taskThreshold, .taskThresholdNeighbors, .textureThreshold, .textureThresholdMasked, .layerImage, .layerImageMasked, .layerImageFiltered, .layerImageFilteredMasked: true
        default: false
        }
    }
}
