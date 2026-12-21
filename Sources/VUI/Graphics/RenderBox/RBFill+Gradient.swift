//
//  File: RBFill+Gradient.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension RBShader {
    struct GradientGlobals {
        // The geometry and color unions have unused lanes. Initialize those
        // lanes for portable transport without giving them semantic meaning.
        var geometry = [Float](repeating: 0, count: 9)
        var color = Data(count: 20)

        var data: Data {
            var bytes = geometry.withUnsafeBytes { Data($0) }
            bytes.append(color)
            return bytes
        }
    }
}

extension RBFill.Gradient.Stop {
    init(_ color: Color.Resolved, in space: RBColorSpace, location: Float) {
        // The device stop encoder precedes the Half transfer lookup. Its
        // exponent and fused bias affect which bin is selected.
        func component(_ value: Float) -> Float16 {
            guard space == .sRGB else { return Float16(value) }
            let magnitude = abs(value)
            let encoded: Float = magnitude <= 0.0031308
                ? magnitude * 12.92
                : Float(-0.055).addingProduct(1.055, pow(magnitude, 0.41667))
            return Float16(value.sign == .minus ? -encoded : encoded)
        }
        self.init(color: SIMD4(component(color.linearRed), component(color.linearGreen),
                               component(color.linearBlue), Float16(color.opacity)),
                  location: location)
    }

    func preparedColor(from colorSpace: RBColorSpace, to interpolation: RBColorSpace,
                       perceptual: Bool, alpha: Float) -> SIMD4<Float16> {
        let value = RecordedColor(SIMD4<Float>(color), colorSpace: colorSpace)
        var paint = RBFill.Color(value: value)
        paint.convert(to: interpolation, usingHalfTransfer: true)
        var result = SIMD4<Float16>(paint.value.components)
        if perceptual {
            let rgb = SIMD3<Float>(Float(result.x), Float(result.y), Float(result.z))
            let coefficients: [SIMD3<Float>] = [
                SIMD3(0.4122214615345001, 0.5363325476646423, 0.05144599452614784),
                SIMD3(0.21190349757671356, 0.6806995272636414, 0.10739696025848389),
                SIMD3(0.08830246329307556, 0.2817188501358032, 0.6299787163734436)]
            for i in 0..<3 {
                let c = coefficients[i]
                let value = (rgb.x * c.x).addingProduct(rgb.y, c.y).addingProduct(rgb.z, c.z)
                let root = pow(abs(value), Float(1) / 3)
                result[i] = Float16(value < 0 ? -root : root)
            }
        }
        result.w = Float16(Float(color.w) * alpha)
        for i in 0..<3 { result[i] *= result.w }
        return result
    }
}

extension RBFill.Gradient {
    func setGradient(_ globals: inout RBShader.GradientGlobals, transform: RBAffineTransform,
                     alpha: Float, in pass: RBRenderPass, params: RBRenderParams) -> Bool {
        guard setGradientColor(&globals.color, alpha: alpha, in: pass, params: params) else { return false }
        setGradientGeometry(&globals.geometry, transform: transform, in: pass)
        return true
    }

    private func setGradientColor(_ globals: inout Data, alpha: Float,
                                  in pass: RBRenderPass, params: RBRenderParams) -> Bool {
        precondition(stopStorage.count >= 2)
        let perceptual = usesPerceptualInterpolation
        let interpolation: RBColorSpace = options.contains(.linearColor) || perceptual ? .linearSRGB : colorSpace
        let colors = stopStorage.map {
            $0.preparedColor(from: colorSpace, to: interpolation, perceptual: perceptual, alpha: alpha)
        }
        func store<T>(_ value: T, at offset: Int) {
            withUnsafeBytes(of: value) { globals.replaceSubrange(offset..<(offset + $0.count), with: $0) }
        }
        let count = colors.count
        if isUniform && count == 2 {
            store(colors[0], at: 0)
            store(colors[1], at: 8)
            store(Float16(1), at: 16)
        } else {
            var bytes: Data
            if isUniform {
                bytes = (colors + [colors[count - 1]]).withUnsafeBytes { Data($0) }
                store(Float16(count - 1), at: 16)
            } else {
                bytes = Data(count: max(108, count * 16))
                for i in 0..<count {
                    let location = stopStorage[i].location
                    let next = i + 1 < count ? stopStorage[i + 1].location : 1
                    let scale = 1 / (next - location)
                    let coefficients: [Float16] = [Float16(scale), Float16(-location * scale), 1]
                    coefficients.withUnsafeBytes { bytes.replaceSubrange(i * 16..<(i * 16 + 6), with: $0) }
                    withUnsafeBytes(of: colors[i]) { bytes.replaceSubrange((i * 16 + 8)..<(i * 16 + 16), with: $0) }
                }
            }
            guard let region = bytes.withUnsafeBytes({ params.uploadBufferArena.copy($0, alignment: 2) }) else { return false }
            pass.bufferBindings[3] = .init(identifier: pass.frame.bufferID(region.resource),
                offset: region.offset, length: region.size)
        }
        store(UInt16(count - 1), at: 18)
        return true
    }

    private func setGradientGeometry(_ globals: inout [Float], transform receiving: RBAffineTransform,
                                     in pass: RBRenderPass) {
        var inverse = transform.map { $0.pointee * receiving } ?? receiving
        precondition(inverse.invert())
        switch geometry {
        case let .axial(start, end):
            let dx = Float(end.x) - Float(start.x), dy = Float(end.y) - Float(start.y)
            let length = RBFloatMath.gradientInverseLength(dx * dx + dy * dy)
            let x = (dx * length) * length, y = (dy * length) * length
            inverse.origin -= SIMD2(Double(Float(start.x)), Double(Float(start.y)))
            inverse = inverse * RBAffineTransform(x: SIMD2(Double(x), Double(-y)),
                y: SIMD2(Double(y), Double(x)), origin: .zero)
        case let .radial(center, start, end):
            inverse.origin -= SIMD2(Double(Float(center.x)), Double(Float(center.y)))
            let difference = Self.radiusDifference(Float(start) - Float(end))
            globals[6] = -1 / difference
            globals[7] = Float(start) / difference
        case let .conic(center, angle):
            inverse.origin -= SIMD2(Double(Float(center.x)), Double(Float(center.y)))
            let phase = Self.conicPhase(angle)
            globals[6] = phase.x
            globals[7] = phase.y
        default: preconditionFailure("Gradient geometry requires its specialized preparation.")
        }
        let width = Double(pass.viewport.width) * 0.5, height = Double(pass.viewport.height) * 0.5
        globals[0] = Float(inverse.x.x * width)
        globals[1] = Float(inverse.x.y * width)
        globals[2] = Float(inverse.y.x * -height)
        globals[3] = Float(inverse.y.y * -height)
        globals[4] = Float((inverse.x.x * width + inverse.origin.x).addingProduct(inverse.y.x, height))
        globals[5] = Float((inverse.x.y * width + inverse.origin.y).addingProduct(inverse.y.y, height))
    }

    func setFillState(_ state: inout UInt32, alpha: Float) {
        let wrap: UInt32 = options.contains(.mirror) ? 2 : options.contains(.repeat) ? 1 : 0
        let kind: UInt32
        switch geometry {
        case .axial: kind = wrap
        case .radial: kind = 3 + wrap
        case .conic: kind = 6
        default: preconditionFailure("Gradient geometry requires its specialized state.")
        }
        var fill = kind << 3
        if !isUniform { fill |= stopStorage.count <= 6 ? 128 : 256 }
        else if stopStorage.count > 2 { fill |= 384 }
        if options.contains(.linearColor) || usesPerceptualInterpolation {
            fill |= 1
            if alpha == 1 && isOpaque { fill |= 2 }
            if usesPerceptualInterpolation { fill |= 4 }
        }
        state = (state & 0xffff) | (fill << 16)
    }

    static func radiusDifference(_ value: Float) -> Float {
        guard abs(value) < 1 / 128 else { return value }
        return value.sign == .minus ? -1 / 128 : 1 / 128
    }

    static func conicPhase(_ angle: Angle) -> SIMD2<Float> {
        let reciprocal: Float = 0.15915493667125702
        let turn: Float = -6.2831854820251465
        var radians = Float(angle.radians)
        radians = radians.addingProduct(floor(radians * reciprocal), turn)
        if radians > 3.1415927410125732 { radians += turn }
        return SIMD2(radians * -reciprocal, radians)
    }
}

extension RBFill.Gradient {
    var canPrepareGeometry: Bool {
        switch geometry {
        case let .axial(start, end):
            let dx = Float(end.x) - Float(start.x), dy = Float(end.y) - Float(start.y)
            let squared = dx * dx + dy * dy
            guard squared.isFinite, squared > 0,
                  Float(start.x).isFinite, Float(start.y).isFinite else { return false }
        case let .radial(center, start, end):
            guard [Float(center.x), Float(center.y), Float(start), Float(end), Float(start) - Float(end)]
                .allSatisfy(\.isFinite) else { return false }
        case let .conic(center, angle):
            guard [Float(center.x), Float(center.y), Float(angle.radians)]
                .allSatisfy(\.isFinite) else { return false }
        default: return false
        }
        return true
    }
}
