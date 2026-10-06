//
//  File: StencilPathGeometry.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

@inline(__always)
private func _pathElement(
    _ element: Path.Element,
    applying transform: CGAffineTransform
) -> Path.Element {
    switch element {
    case .move(let point):
        .move(to: point.applying(transform))
    case .line(let point):
        .line(to: point.applying(transform))
    case .quadCurve(let point, let control):
        .quadCurve(
            to: point.applying(transform),
            control: control.applying(transform)
        )
    case .curve(let point, let control1, let control2):
        .curve(
            to: point.applying(transform),
            control1: control1.applying(transform),
            control2: control2.applying(transform)
        )
    case .closeSubpath:
        .closeSubpath
    }
}

private struct StencilPathFillGeometryBuilder {
    let transform: CGAffineTransform
    let rasterTransform: CGAffineTransform
    let rasterToOutput: CGAffineTransform

    var vertices: [Float2] = []
    var triangleIndices: [StencilPathFillGeometry.TriangleIndices] = []

    private var initialPoint: CGPoint?
    private var currentPoint: CGPoint?
    private var contourStart = 0
    private var centerX: Scalar = 0
    private var centerY: Scalar = 0

    init(transform: CGAffineTransform, viewport: CGRect? = nil) {
        self.transform = transform
        if let viewport {
            let outputToRaster = CGAffineTransform(scaleX: viewport.width * 0.5,
                                                   y: -viewport.height * 0.5)
                .concatenating(CGAffineTransform(translationX: viewport.midX,
                                                y: viewport.midY))
            self.rasterTransform = transform.concatenating(outputToRaster)
            self.rasterToOutput = outputToRaster.inverted()
        } else {
            self.rasterTransform = transform
            self.rasterToOutput = .identity
        }
    }

    mutating func build(path: Path, pathTransform: CGAffineTransform?) {
        if let pathTransform, !pathTransform.isIdentity {
            path.forEach {
                append(_pathElement($0, applying: pathTransform))
            }
        } else {
            path.forEach { append($0) }
        }
        finish()
    }

    mutating func append(_ element: Path.Element) {
        switch element {
        case .move(let to):
            finishContour()
            initialPoint = to
            currentPoint = to

        case .line(let p1):
            if let p0 = currentPoint {
                if contourStart == vertices.count {
                    appendVertex(p0)
                }
                appendVertex(p1)
            }
            currentPoint = p1

        case .quadCurve(let p2, let p1):
            if let p0 = currentPoint {
                let start = rasterPoint(p0)
                let control = rasterPoint(p1)
                let end = rasterPoint(p2)
                var skipsStart = contourStart != vertices.count
                RBPathFlattener().quadratic(start, control, end) { point in
                    if skipsStart { skipsStart = false }
                    else { appendRasterVertex(point) }
                }
            }
            currentPoint = p2

        case .curve(let p3, let p1, let p2):
            if let p0 = currentPoint {
                let start = rasterPoint(p0)
                let control1 = rasterPoint(p1)
                let control2 = rasterPoint(p2)
                let end = rasterPoint(p3)
                var skipsStart = contourStart != vertices.count
                RBPathFlattener().cubic(start, control1, control2, end) { point in
                    if skipsStart { skipsStart = false }
                    else { appendRasterVertex(point) }
                }
            }
            currentPoint = p3

        case .closeSubpath:
            finishContour()
            currentPoint = initialPoint
        }
    }

    mutating func finish() {
        finishContour()
    }

    private func rasterPoint(_ point: CGPoint) -> SIMD2<Float> {
        let point = point.applying(rasterTransform)
        return SIMD2(Float(point.x), Float(point.y))
    }

    private mutating func appendRasterVertex(_ point: SIMD2<Float>) {
        appendOutputVertex(CGPoint(x: CGFloat(point.x), y: CGFloat(point.y))
            .applying(rasterToOutput))
    }

    private mutating func appendVertex(_ point: CGPoint) {
        appendOutputVertex(point.applying(transform))
    }

    private mutating func appendOutputVertex(_ point: CGPoint) {
        vertices.append((Float32(point.x), Float32(point.y)))
        centerX += point.x
        centerY += point.y
    }

    private mutating func finishContour() {
        let count = vertices.count - contourStart
        guard count >= 2 else {
            if count > 0 {
                vertices.removeLast(count)
            }
            contourStart = vertices.count
            centerX = 0
            centerY = 0
            return
        }

        let baseIndex = UInt32(contourStart)
        let pivotIndex = UInt32(vertices.count)
        let inverseCount = Scalar(1) / Scalar(count)
        vertices.append((
            Float32(centerX * inverseCount),
            Float32(centerY * inverseCount)
        ))

        var index = baseIndex + 1
        while index < pivotIndex {
            triangleIndices.append((index - 1, index, pivotIndex))
            index += 1
        }
        triangleIndices.append((pivotIndex - 1, baseIndex, pivotIndex))

        contourStart = vertices.count
        centerX = 0
        centerY = 0
    }
}

struct StencilPathFillGeometry {
    typealias TriangleIndices = (UInt32, UInt32, UInt32)

    let vertices: [Float2]
    let triangleIndices: [TriangleIndices]

    var indexCount: Int { triangleIndices.count * 3 }

    init(
        path: Path,
        transform: CGAffineTransform,
        pathTransform: CGAffineTransform? = nil,
        viewport: CGRect? = nil
    ) {
        var builder = StencilPathFillGeometryBuilder(transform: transform, viewport: viewport)
        builder.build(path: path, pathTransform: pathTransform)
        self.init(vertices: builder.vertices, triangleIndices: builder.triangleIndices)
    }

    fileprivate init(vertices: [Float2], triangleIndices: [TriangleIndices]) {
        // The triangle array is uploaded directly as tightly packed indices.
        precondition(
            MemoryLayout<TriangleIndices>.stride == MemoryLayout<UInt32>.stride * 3
        )
        self.vertices = vertices
        self.triangleIndices = triangleIndices
    }
}

final class StencilPathGeometryScratch {
    private var vertices: [Float2] = []
    private var triangleIndices: [StencilPathFillGeometry.TriangleIndices] = []

    func swapVertices(with vertices: inout [Float2]) {
        swap(&self.vertices, &vertices)
    }

    func makeGeometry(
        path: Path,
        transform: CGAffineTransform,
        pathTransform: CGAffineTransform? = nil,
        viewport: CGRect? = nil
    ) -> StencilPathFillGeometry {
        var builder = StencilPathFillGeometryBuilder(transform: transform, viewport: viewport)
        // Move storage into the builder before clearing it. A retained geometry
        // snapshot stays independent through ordinary Array copy-on-write.
        swap(&vertices, &builder.vertices)
        swap(&triangleIndices, &builder.triangleIndices)
        builder.vertices.removeAll(keepingCapacity: true)
        builder.triangleIndices.removeAll(keepingCapacity: true)
        builder.build(path: path, pathTransform: pathTransform)

        let geometry = StencilPathFillGeometry(
            vertices: builder.vertices,
            triangleIndices: builder.triangleIndices
        )
        swap(&vertices, &builder.vertices)
        swap(&triangleIndices, &builder.triangleIndices)
        return geometry
    }
}
