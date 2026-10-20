//
//  File: FontOutlineBitmap.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
private import FreeType

// Each call owns its FreeType rasterizer. It does not borrow a mutable Font
// face or the library shared by loaded faces, and needs no persistent cache.
enum GlyphOutlineBitmap {
    static func rasterize(_ commands: [Font.OutlineCommand]) -> (bytes: [UInt8], info: Font.BitmapInfo)? {
        rasterize(commands, sampleScales: [8, 4])
    }

    // Prepared polygons already contain flattened, fixed-point vertices.
    // Integrate their nonzero-fill area without another sampling grid.
    static func rasterizePolygon(_ commands: [Font.OutlineCommand]) -> (bytes: [UInt8], info: Font.BitmapInfo)? {
        GlyphPolygonCoverage.rasterize(commands)
    }

    private static func rasterize(_ commands: [Font.OutlineCommand], sampleScales: [Int])
        -> (bytes: [UInt8], info: Font.BitmapInfo)? {
        var points: [SIMD2<Double>] = []
        var tags: [UInt8] = []
        var contours: [UInt16] = []
        var hasContour = false
        var current = CGPoint.zero
        var lower = SIMD2<Double>(repeating: .infinity)
        var upper = SIMD2<Double>(repeating: -.infinity)

        func append(_ point: CGPoint, tag: UInt8) -> Bool {
            let x = Double(point.x), y = Double(point.y)
            // Keep input admission on a common 1/256-pixel grid, independently
            // of the density selected for the translated raster coordinates.
            guard x.isFinite, y.isFinite,
                  Int32(exactly: (x * 256).rounded()) != nil,
                  Int32(exactly: (y * 256).rounded()) != nil,
                  points.count < Int(UInt16.max) else { return false }
            points.append(SIMD2(x, y))
            tags.append(tag)
            lower = SIMD2(min(lower.x, x), min(lower.y, y))
            upper = SIMD2(max(upper.x, x), max(upper.y, y))
            return true
        }

        func close() -> Bool {
            guard hasContour else { return true }
            guard let end = UInt16(exactly: points.count - 1),
                  contours.count < Int(UInt16.max) else { return false }
            contours.append(end)
            return true
        }

        for command in commands {
            switch command {
            case let .move(point):
                guard close(), append(point, tag: 1) else { return nil }
                hasContour = true
                current = point
            case let .line(point):
                guard hasContour, append(point, tag: 1) else { return nil }
                current = point
            case let .quadCurve(point, control):
                // Canonicalize curves before fixed-point conversion, so an
                // equivalent quadratic and cubic use one rasterizer path.
                let a = CGPoint(x: current.x + (control.x - current.x) * (2.0 / 3),
                                y: current.y + (control.y - current.y) * (2.0 / 3))
                let b = CGPoint(x: point.x + (control.x - point.x) * (2.0 / 3),
                                y: point.y + (control.y - point.y) * (2.0 / 3))
                guard hasContour, append(a, tag: 2), append(b, tag: 2),
                      append(point, tag: 1) else { return nil }
                current = point
            case let .curve(point, control1, control2):
                guard hasContour, append(control1, tag: 2), append(control2, tag: 2),
                      append(point, tag: 1) else { return nil }
                current = point
            }
        }
        guard close() else { return nil }
        if points.isEmpty {
            return ([], .init(left: 0, top: 0, width: 0, rows: 0, pixelMode: .gray))
        }
        // Keep the control hull as a conservative allocation rectangle; no
        // curve or later sample can escape it. All offsets use the same grid.
        let left = Int(floor(lower.x)), bottom = Int(floor(lower.y))
        let right = Int(ceil(upper.x)), top = Int(ceil(upper.y))
        let width = right - left, height = top - bottom
        guard let bitmapWidth = UInt32(exactly: width), let bitmapHeight = UInt32(exactly: height)
        else { return nil }
        let info = Font.BitmapInfo(left: left, top: top, width: bitmapWidth,
                                   rows: bitmapHeight, pixelMode: .gray)
        if width == 0 || height == 0 { return ([], info) }

        func translatedPoints(sampleScale: Int) -> [FT_Vector]? {
            let unit = Int64(64 * sampleScale)
            let xOffset = Int64(left) * unit, yOffset = Int64(bottom) * unit
            var result: [FT_Vector] = []
            result.reserveCapacity(points.count)
            for point in points {
                guard let ix = Int64(exactly: (point.x * Double(unit)).rounded()),
                      let iy = Int64(exactly: (point.y * Double(unit)).rounded()) else { return nil }
                let x = ix - xOffset, y = iy - yOffset
                // The rasterizer accepts inclusive 24-bit outline coordinates.
                // This also fits FT_Pos on platforms with a 32-bit C long.
                guard (-0x1000000...0x1000000).contains(x),
                      (-0x1000000...0x1000000).contains(y) else { return nil }
                result.append(FT_Vector(x: FT_Pos(x), y: FT_Pos(y)))
            }
            return result
        }

        // Use finer sampling when its translated outline fits the renderer.
        // Wide outlines retain their existing coordinate capacity at scale four.
        var selected: (scale: Int, points: [FT_Vector])?
        for scale in sampleScales {
            if let points = translatedPoints(sampleScale: scale) {
                selected = (scale, points)
                break
            }
        }
        guard let selected else { return nil }
        let sampleScale = selected.scale
        var rasterPoints = selected.points
        let (sampleWidth, overflowX) = width.multipliedReportingOverflow(by: sampleScale)
        let (sampleHeight, overflowY) = height.multipliedReportingOverflow(by: sampleScale)
        guard !overflowX, !overflowY, let pitch = Int32(exactly: sampleWidth),
              let rows = UInt32(exactly: sampleHeight) else { return nil }
        let (sampleCount, overflow) = sampleWidth.multipliedReportingOverflow(by: sampleHeight)
        guard !overflow, sampleCount > 0, let buffer = calloc(sampleCount, 1) else { return nil }
        defer { free(buffer) }

        var library: FT_Library?
        guard FT_Init_FreeType(&library) == 0, let library else { return nil }
        defer { FT_Done_FreeType(library) }
        var bitmap = FT_Bitmap(rows: rows, width: UInt32(sampleWidth), pitch: pitch,
            buffer: buffer.assumingMemoryBound(to: UInt8.self), num_grays: 256,
            pixel_mode: UInt8(FT_PIXEL_MODE_GRAY.rawValue), palette_mode: 0, palette: nil)
        let pointCount = UInt16(points.count), contourCount = UInt16(contours.count)
        let error = rasterPoints.withUnsafeMutableBufferPointer { pointBuffer in
            tags.withUnsafeMutableBufferPointer { tagBuffer in
                contours.withUnsafeMutableBufferPointer { contourBuffer in
                    var outline = FT_Outline(n_contours: contourCount,
                        n_points: pointCount, points: pointBuffer.baseAddress,
                        tags: tagBuffer.baseAddress, contours: contourBuffer.baseAddress,
                        flags: FT_OUTLINE_HIGH_PRECISION)
                    return FT_Outline_Get_Bitmap(library, &outline, &bitmap)
                }
            }
        }
        guard error == 0 else { return nil }
        let samples = buffer.assumingMemoryBound(to: UInt8.self)
        let divisor = sampleScale * sampleScale
        var bytes = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                var value = 0
                for row in 0..<sampleScale {
                    let offset = (y * sampleScale + row) * sampleWidth + x * sampleScale
                    for column in 0..<sampleScale { value += Int(samples[offset + column]) }
                }
                bytes[y * width + x] = UInt8((value + divisor / 2) / divisor)
            }
        }
        return (bytes, info)
    }
}
