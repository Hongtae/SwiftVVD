//
//  File: SymbolRendition.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

// Normalized design inputs are authored with the asset. Layout extents and
// font metrics are independent of the visible contours' bounding rectangles.
struct SymbolRendition: Decodable, Equatable {
    var imageScale: String
    var weight: Double
    var canvasSize: [Double]
    var baselineOffset: Double
    var capHeight: Double
    var alignmentInsets: [Double]
    var paths: [String]

    var glyphSize: Int? {
        switch imageScale {
        case "small": 1
        case "medium": 2
        case "large": 3
        default: nil
        }
    }

    var isValid: Bool {
        glyphSize != nil && weight.isFinite && canvasSize.count == 2 &&
            canvasSize.allSatisfy { $0.isFinite && $0 > 0 } &&
            baselineOffset.isFinite && capHeight.isFinite &&
            alignmentInsets.count == 4 && alignmentInsets.allSatisfy(\.isFinite) &&
            !paths.isEmpty
    }

    func decodedPaths() -> [Path]? {
        var result: [Path] = []
        for source in paths {
            var parser = SVGPathDataParser(source)
            guard let path = parser.parse() else { return nil }
            result.append(path)
        }
        return result
    }
}

struct SymbolRenditionSet: Decodable, Equatable {
    var referencePointSize: Double
    var variants: [SymbolRendition]

    struct Selection {
        var regular: SymbolRendition
        var ultralight: SymbolRendition?
        var black: SymbolRendition?
        var weight: Double
        var size: Double
    }

    func select(weight: Double, imageScale: Image.HashableScale) -> Selection? {
        guard referencePointSize.isFinite, referencePointSize > 0,
              !variants.isEmpty, variants.allSatisfy(\.isValid) else { return nil }
        let direct = variants.first { $0.glyphSize == imageScale.glyphSize && $0.weight == weight }
        if let direct {
            return Selection(regular: direct, weight: direct.weight, size: imageScale.glyphContinuousSize)
        }
        if let regular = variants.first(where: { $0.glyphSize == 1 && $0.weight == 0 }),
           let ultralight = variants.first(where: { $0.glyphSize == 1 && $0.weight == -0.8 }),
           let black = variants.first(where: { $0.glyphSize == 1 && $0.weight == 0.62 }) {
            return Selection(regular: regular, ultralight: ultralight, black: black,
                             weight: weight, size: imageScale.glyphContinuousSize)
        }
        let candidates = variants.filter { $0.glyphSize == imageScale.glyphSize }
        if candidates.count == 1, let regular = candidates.first, regular.weight == 0 {
            return Selection(regular: regular, weight: 0, size: imageScale.glyphContinuousSize)
        }
        return nil
    }
}

struct SymbolRenditionMetrics {
    var referencePointSize: Double
    var canvasSize: SIMD2<Double>
    var baselineOffset: Double
    var capHeight: Double
    var alignmentInsets: SIMD4<Double>

    init(referencePointSize: Double, selection: SymbolRenditionSet.Selection) {
        let regular = selection.regular
        self.referencePointSize = referencePointSize
        if let ultralight = selection.ultralight, let black = selection.black {
            let scalars = SymbolGlyphMutator.scalars(weight: selection.weight, size: selection.size)
            func interpolate(_ u: Double, _ r: Double, _ b: Double) -> Double {
                r.addingProduct(u-r, scalars.x).addingProduct(b-r, scalars.y)
            }
            let size = selection.size
            let translation = 0.352294921875.addingProduct(size, -0.352294921875)
            self.canvasSize = SIMD2(
                interpolate(ultralight.canvasSize[0], regular.canvasSize[0], black.canvasSize[0])*size,
                interpolate(ultralight.canvasSize[1], regular.canvasSize[1], black.canvasSize[1])*size)
            self.baselineOffset = interpolate(ultralight.baselineOffset, regular.baselineOffset,
                black.baselineOffset)*size - translation*referencePointSize
            self.capHeight = interpolate(ultralight.capHeight, regular.capHeight, black.capHeight)
            self.alignmentInsets = SIMD4((0..<4).map {
                interpolate(ultralight.alignmentInsets[$0], regular.alignmentInsets[$0],
                            black.alignmentInsets[$0])*size
            })
        } else {
            self.canvasSize = SIMD2(regular.canvasSize)
            self.baselineOffset = regular.baselineOffset
            self.capHeight = regular.capHeight
            self.alignmentInsets = SIMD4(regular.alignmentInsets)
        }
    }

    func pointSizeRatio(_ pointSize: CGFloat) -> Double {
        pointSize >= 1 && referencePointSize >= 1 ? Double(pointSize)/referencePointSize : 1
    }

    func alignmentRect(pointSize: CGFloat, scale: CGFloat, rounded: Bool) -> CGRect {
        let ratio = pointSizeRatio(pointSize)
        let values = SIMD4(alignmentInsets.y*ratio, alignmentInsets.z*ratio,
                           canvasSize.x*ratio, canvasSize.y*ratio)
        if !rounded {
            return CGRect(x: values.x, y: values.y, width: values.z, height: values.w)
        }
        let display = Double(scale)
        return CGRect(x: (values.x*display).rounded()/display,
                      y: (values.y*display).rounded()/display,
                      width: ceil(values.z*display)/display, height: ceil(values.w*display)/display)
    }

    func contentBounds(pointSize: CGFloat, scale: CGFloat, rounded: Bool) -> CGRect {
        let ratio = pointSizeRatio(pointSize)
        if !rounded {
            return CGRect(x: 0, y: 0,
                width: (canvasSize.x+alignmentInsets.y+alignmentInsets.w)*ratio,
                height: (canvasSize.y+alignmentInsets.x+alignmentInsets.z)*ratio)
        }
        let display = Double(scale)
        let edges = (0..<4).map { (alignmentInsets[$0]*ratio*display).rounded()/display }
        return CGRect(x: 0, y: 0,
            width: ceil(canvasSize.x*ratio*display)/display+edges[1]+edges[3],
            height: ceil(canvasSize.y*ratio*display)/display+edges[0]+edges[2])
    }

    func layoutMetrics(pointSize: CGFloat, scale: CGFloat, flipsRightToLeft: Bool) -> Image.LayoutMetrics {
        let ratio = pointSizeRatio(pointSize)
        let display = Double(scale)
        let content = contentBounds(pointSize: pointSize, scale: scale, rounded: true)
        let alignment = alignmentRect(pointSize: pointSize, scale: scale, rounded: true)
        let origin = CGPoint(x: flipsRightToLeft ? content.width-alignment.maxX : alignment.minX,
                             y: alignment.minY)
        return Image.LayoutMetrics(baselineOffset: (baselineOffset*ratio*display).rounded()/display,
            capHeight: (capHeight*ratio*display).rounded()/display,
            contentSize: content.size, alignmentOrigin: origin)
    }
}
