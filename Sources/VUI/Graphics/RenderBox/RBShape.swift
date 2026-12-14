//
//  File: RBShape.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

// Mutable preparation belongs to the shared source. A nil data value marks an
// unprepared executor domain; it is distinct from initialized empty geometry.
final class RBShape {
    private(set) var data: RBShapeData? = RBShapeData.none
    let heap = RBHeap.Storage.make(inlineCapacity: 256)
    private(set) var eoFill = false
    private(set) var renderingMode: UInt32 = 0
    private(set) var renderingModeArgument: CGFloat = 0

    var isAntialiased: Bool { renderingMode != 1 }

    func setRenderingMode(style: FillStyle, shapeDistance: CGFloat) {
        if shapeDistance.isNaN {
            renderingMode = style.isAntialiased ? 0 : 1
        } else {
            renderingMode = shapeDistance >= 0 ? 2 : 3
            renderingModeArgument = abs(shapeDistance)
        }
        data?.setRenderingMode(renderingMode)
    }

    @discardableResult
    func setPath(_ path: Path, style: FillStyle, shapeDistance: CGFloat) -> Bool {
        let prepared: RBShapeData?
        if shapeDistance.isNaN {
            if path.isEmpty {
                prepared = .primitive(Self.emptyPrimitive())
            } else if case let .roundedRect(rounded) = path.storage, case .uneven = rounded.radii {
                prepared = nil
            } else if Self.usesPathCoverage(path) {
                if case let .path(box) = path.storage,
                   case .pushStroke = RBPath(box).singleCommand {
                    prepared = nil
                } else {
                    var value = RBCoverage.Path(path: path, style: style)
                    value.mode = UInt8(truncatingIfNeeded: renderingMode)
                    prepared = .path(value)
                }
            } else if var primitive = RBCoverage.Primitive(path: path) {
                primitive.mode = UInt8(truncatingIfNeeded: renderingMode)
                primitive.blurDistance = Float(renderingModeArgument)
                prepared = .primitive(primitive)
            } else {
                prepared = nil
            }
        } else {
            prepared = nil
        }
        replace(with: prepared)
        if case .path = prepared { eoFill = style.isEOFilled }
        setRenderingMode(style: style, shapeDistance: shapeDistance)
        return data != nil
    }

    @discardableResult
    func setStrokedPath(_ path: Path, style: StrokeStyle) -> Bool {
        guard renderingMode <= 1 else {
            replace(with: nil)
            return false
        }
        if style.dash.isEmpty {
            switch path.storage {
            case let .roundedRect(rounded):
                if case let .uniform(radius) = rounded.radii,
                   Self.representable(rounded.rect), radius.isFinite,
                   style.lineWidth.isFinite, Float(style.lineWidth).isFinite,
                   style.lineWidth <= 0 || Float(style.lineWidth) > 0 {
                    if style.lineWidth <= 0 {
                        replace(with: .primitive(Self.emptyPrimitive()))
                    } else if var primitive = RBCoverage.Primitive(path: path) {
                        if radius <= 0 {
                            primitive.kind = 2
                            primitive.cornerRadii = SIMD4(repeating: Float(radius))
                        }
                        primitive.mode = UInt8(renderingMode)
                        primitive.strokeWidth = Float(style.lineWidth)
                        primitive.blurDistance = Float(renderingModeArgument)
                        replace(with: .primitive(primitive))
                    } else {
                        replace(with: nil)
                    }
                    return data != nil
                }
            case let .ellipse(rect):
                if Self.representable(rect), rect.width == rect.height,
                   style.lineWidth.isFinite, Float(style.lineWidth).isFinite,
                   style.lineWidth <= 0 || Float(style.lineWidth) > 0 {
                    if style.lineWidth <= 0 {
                        replace(with: .primitive(Self.emptyPrimitive()))
                        return true
                    }
                    let radius = rect.width * 0.5
                    let halfWidth = style.lineWidth * 0.5
                    let filled = halfWidth >= radius
                    let outerRadius = filled ? radius + halfWidth : radius
                    // The circle center uses the authored origin and the
                    // unsigned radius, including when the extent is negative.
                    let circle = CGRect(x: rect.origin.x + radius - outerRadius,
                                        y: rect.origin.y + radius - outerRadius,
                                        width: 2 * outerRadius, height: 2 * outerRadius)
                    if Self.representable(circle),
                       var primitive = RBCoverage.Primitive(path: Path(ellipseIn: circle)) {
                        primitive.mode = UInt8(renderingMode)
                        primitive.strokeWidth = filled ? 0 : Float(style.lineWidth)
                        primitive.blurDistance = Float(renderingModeArgument)
                        replace(with: .primitive(primitive))
                        return true
                    }
                }
            case let .rect(rect):
                if Self.representable(rect), rect.size.width > 0, rect.size.height > 0,
                   style.lineJoin == .miter,
                   Double(style.miterLimit) >= Double(bitPattern: 0x3ff6a0902de00d1b),
                   style.lineWidth.isFinite, Float(style.lineWidth).isFinite,
                   style.lineWidth <= 0 || Float(style.lineWidth) > 0 {
                    var primitive = Self.emptyPrimitive()
                    if style.lineWidth > 0 {
                        let coversInterior = style.lineWidth >= max(rect.size.width, rect.size.height)
                        let geometry = coversInterior
                            ? rect.insetBy(dx: style.lineWidth * -0.5, dy: style.lineWidth * -0.5) : rect
                        guard Self.representable(geometry),
                              let rectangle = RBCoverage.Primitive(path: Path(geometry)) else {
                            replace(with: nil)
                            return false
                        }
                        primitive = rectangle
                        primitive.mode = UInt8(renderingMode)
                        primitive.strokeWidth = coversInterior ? 0 : Float(style.lineWidth)
                        primitive.blurDistance = Float(renderingModeArgument)
                    }
                    replace(with: .primitive(primitive))
                    return true
                }
            default: break
            }
        }
        // Reset scratch bytes before releasing the old context. Destruction
        // reads only the context owner, never retired dash/affine allocations.
        resetHeap()
        replace(with: nil)
        if let stroke = RBCoverage.Stroke<RBCoverage.StrokeablePath>(
            path: path, style: style, mode: renderingMode == 1 ? 1 : 0, heap: heap) {
            data = .stroke(stroke)
            return true
        }
        return false
    }

    private func replace(with value: RBShapeData?) {
        data?.destroy()
        data = value
    }

    private func resetHeap() {
        heap.withUnsafeMutablePointers { header, bytes in
            header.pointee.reset(buffer: UnsafeMutableRawPointer(bytes), capacity: 256)
        }
    }

    // Large rectangle components need a retained path. Keep the original
    // coordinates until mapping the path into the receiving pixel space.
    static func usesPathCoverage(_ path: Path) -> Bool {
        switch path.storage {
        case .path:
            return true
        case let .rect(rect):
            return !representable(rect) && !rect.isEmpty && !rect.isInfinite &&
                rect.origin.x.isFinite && rect.origin.y.isFinite &&
                rect.size.width.isFinite && rect.size.height.isFinite
        default:
            return false
        }
    }

    private static func representable(_ rect: CGRect) -> Bool {
        abs(rect.origin.x) <= 32767 && abs(rect.origin.y) <= 32767 &&
            abs(rect.size.width) <= 32767 && abs(rect.size.height) <= 32767
    }

    private static func emptyPrimitive() -> RBCoverage.Primitive {
        var primitive = RBCoverage.Primitive()
        primitive.mode = 1
        return primitive
    }

    deinit {
        resetHeap()
        data?.destroy()
    }
}
