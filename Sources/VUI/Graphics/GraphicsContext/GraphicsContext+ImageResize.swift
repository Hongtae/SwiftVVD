//
//  File: GraphicsContext+ImageResize.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

struct ImageTextureMapping {
    var firstCaps: SIMD2<Float>
    var lastCaps: SIMD2<Float>
    var trailingOffset: SIMD2<Float>
    var centerScale: SIMD2<Float>
    var centerOffset: SIMD2<Float>
    var orientationX: SIMD2<Float>
    var orientationY: SIMD2<Float>
    var orientationOffset: SIMD2<Float>
    var mode: UInt32
    var usesImageAlpha: UInt32

    init(image: ImageDrawing, frame: CGRect) {
        let size = SIMD2(Float(image.size.width), Float(image.size.height))
        self.init(image: image.image,
                  destinationSize: SIMD2(Float(frame.width), Float(frame.height)) / size,
                  usesImageAlpha: image.shading != nil)
    }

    init(image: GraphicsImage, destinationSize: SIMD2<Float>, usesImageAlpha: Bool) {
        // Orientation is part of the prepared paint matrix before inversion.
        self.orientationX = SIMD2(1, 0)
        self.orientationY = SIMD2(0, 1)
        self.orientationOffset = .zero
        self.usesImageAlpha = usesImageAlpha ? 1 : 0
        self.firstCaps = .zero
        self.lastCaps = .zero
        self.trailingOffset = .zero
        self.centerScale = .zero
        self.centerOffset = .zero
        self.mode = 3
        guard let resizing = image.resizingInfo,
              resizing.mode == .tile || resizing.capInsets != EdgeInsets() else { return }
        let size = SIMD2(Float(image.size.width), Float(image.size.height))
        let destination = destinationSize
        let first =
            SIMD2(Float(resizing.capInsets.leading),
                  Float(resizing.capInsets.top)) / size
        let last =
            SIMD2(Float(resizing.capInsets.trailing),
                  Float(resizing.capInsets.bottom)) / size
        let center = SIMD2<Float>(repeating: 1) - (first + last)
        let span = destination - (first + last)
        let repeats = resizing.mode == .tile && (center.x != 0 || center.y != 0)
        var divisor = repeats ? center : span
        for axis in 0..<2 where abs(divisor[axis]) < 0.00001 {
            divisor[axis] = 0.00001
        }
        let inverse = SIMD2<Float>(repeating: 1) / divisor
        self.firstCaps = first
        self.lastCaps = destination - last
        self.trailingOffset = SIMD2<Float>(repeating: 1) - destination
        self.centerScale = repeats ? -divisor : inverse * center
        self.centerOffset = repeats ? inverse : (destination * first - first) * inverse
        self.mode = resizing.capInsets == EdgeInsets() && resizing.mode == .tile
            ? 2 : repeats ? 1 : 0
    }
}

extension GraphicsContext {
    func imagePaintTransform(_ imageToUser: CGAffineTransform) -> CGAffineTransform {
        let clipToPixel = CGAffineTransform(
            a: viewport.width * 0.5, b: 0, c: 0, d: viewport.height * -0.5,
            tx: viewport.midX, ty: viewport.midY)
        let pixelTransform = transform.concatenating(viewTransform.concatenating(clipToPixel))
        let value = imageToUser.concatenating(pixelTransform)
        let determinant = value.a * value.d - value.b * value.c
        let inverse: CGAffineTransform
        if determinant != 0 {
            let reciprocal = 1 / determinant
            let a = value.d * reciprocal, b = value.b * reciprocal
            let c = value.c * reciprocal, d = value.a * reciprocal
            inverse = CGAffineTransform(a: a, b: -b, c: -c, d: d,
                tx: (-value.tx * a).addingProduct(c, value.ty),
                ty: (-value.ty * d).addingProduct(b, value.tx))
        } else {
            // A singular paint keeps its complete matrix, including translation.
            inverse = value
        }
        return clipToPixel.concatenating(inverse)
    }

}
