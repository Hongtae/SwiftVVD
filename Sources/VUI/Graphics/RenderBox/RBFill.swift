//
//  File: RBFill.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

// The shared builder retains mutable paint. Inherited paint is copied by
// value when a draw is recorded, independently of later setters.
final class RBFill {
    let heap = RBHeap.Storage.make(inlineCapacity: 64)
    private var paint: GraphicsContext.ResolvedShading?

    var contents: GraphicsContext.ResolvedShading? {
        get { paint }
        set {
            // Paint replacement and arena retirement have separate lifetimes.
            // Color and shader updates can preserve earlier resource entries.
            switch newValue {
            case .fillImage, .tiledImage:
                let source = newValue.flatMap(Self.imageResource)
                let previous = paint.flatMap(Self.imageResource)
                if source == nil || source !== previous {
                    resetHeap()
                    if let source { heap.ownResource(source) }
                }
            case .gradient, .fillGradient, .meshGradient:
                resetHeap()
            default:
                break
            }
            paint = newValue
        }
    }

    deinit {
        heap.withUnsafeMutablePointerToHeader {
            $0.pointee.reset(buffer: nil, capacity: 0)
        }
        paint = nil
    }

    private func resetHeap() {
        heap.withUnsafeMutablePointers { header, bytes in
            header.pointee.reset(buffer: UnsafeMutableRawPointer(bytes), capacity: 64)
        }
    }

    static func imageResource(_ shading: GraphicsContext.ResolvedShading) -> AnyObject? {
        switch shading {
        case let .fillImage(paint): paint.image.sourceResource
        case let .tiledImage(image, _, _, _): image.sourceResource
        default: nil
        }
    }

    func shading(in space: RBColorSpace) -> GraphicsContext.Shading {
        guard let contents else { return .init(palette: []) }
        // A resolved Color already carries linear components. Explicit
        // sRGB components keep their source space until paint preparation.
        if space == .linearSRGB, case let .color(color) = contents {
            let paint = Color(value: RecordedColor(color, colorSpace: space))
            return .init(storage: .resolved(.fillColor(paint)))
        }
        return .init(storage: .resolved(contents))
    }

    func setColor(_ color: VUI.Color.ResolvedHDR) {
        contents = .color(color)
    }

    func setGradient(_ gradient: ResolvedGradient,
                     geometry: GraphicsContext.GradientGeometry,
                     options: GraphicsContext.GradientOptions) {
        contents = .fillGradient(gradient, geometry, options)
    }

    struct Image {
        var image: GraphicsImage {
            didSet { reloadContents() }
        }
        private var component: UInt8?
        private var headroom: SIMD2<Float16> = .zero
        var transform: CGAffineTransform
        var tint: SIMD4<Float16>
        var flags: UInt8 = 0
        var usesImageAlpha: Bool {
            get { flags & 1 != 0 }
            set { flags = newValue ? flags | 1 : flags & ~1 }
        }
        var dithersColor: Bool { flags & 2 != 0 }
        var destinationRect: CGRect? = nil
        var window = RBRect(origin: .zero, size: SIMD2(repeating: 1))
        // Source setter mode and prepared shader mode belong to different
        // stages. Interpolation occupies neither of these coordinate fields.
        var sourceCoordinateMode: UInt8 = 0
        var coordinateMode: UInt32 = 1

        init(image: GraphicsImage, transform: CGAffineTransform, tint: SIMD4<Float>,
             usesImageAlpha: Bool, destinationRect: CGRect? = nil) {
            self.image = image
            self.transform = transform
            self.tint = SIMD4<Float16>(tint)
            self.usesImageAlpha = usesImageAlpha
            self.destinationRect = destinationRect
            if let resizing = image.resizingInfo {
                if resizing.capInsets != EdgeInsets() {
                    sourceCoordinateMode = resizing.mode == .tile ? 6 : 5
                } else if resizing.mode == .tile {
                    sourceCoordinateMode = 2
                }
            }
            reloadContents()
        }

        private mutating func reloadContents() {
            headroom = .zero
            guard case let .texture(source) = image.contents else {
                component = nil
                return
            }
            if case let .bitmap(requiredComponent, limits) = source.metadataSource {
                component = requiredComponent
                headroom = limits
                return
            }
            guard source.metadataSource == .gpuTexture, let texture = source.texture else {
                component = nil
                return
            }
            // Required source precision is independent of sample encoding,
            // tint and the receiving target's working color space.
            switch texture.pixelFormat {
            case .r8Unorm, .rg8Unorm, .rgba8Unorm, .rgba8Unorm_srgb,
                 .bgra8Unorm, .bgra8Unorm_srgb:
                component = 1
            case .r16Unorm, .rg16Unorm, .rgba16Unorm,
                 .rgb10a2Unorm, .bgr10a2Unorm:
                component = 2
            case .r16Float, .r32Float, .rg16Float, .rg32Float,
                 .rgba16Float, .rgba32Float, .rg11b10Float, .rgb9e5Float:
                component = 5
            default:
                component = nil
            }
        }

        var colorInfo: RBColorInfo? {
            guard let component else { return nil }
            var result = RBColorInfo()
            result.image(component: component, headroom: headroom)
            return result
        }

        func prepareTint(in space: RBColorSpace, alpha: Float16 = 1) -> SIMD4<Float> {
            var color = Color(value: RecordedColor(SIMD4<Float>(tint), colorSpace: .sRGB))
            color.value.components.w = Float(Float16(color.value.components.w) * alpha)
            return SIMD4<Float>(color.prepare(in: space))
        }

        mutating func appendAlphaColorFunction(_ matrix: ColorMatrix) {
            precondition(matrix.filterIsAlphaMultiply)
            let alpha = Float16(tint.w) * Float16(matrix.a4)
            let color = Color(value: RecordedColor(SIMD4(
                Float(alpha * Float16(matrix.r5)),
                Float(alpha * Float16(matrix.g5)),
                Float(alpha * Float16(matrix.b5)), Float(alpha)), colorSpace: .sRGB))
            // The color function stores its alpha-colored operand in Image
            // paint. Preparing that paint applies its resulting alpha again.
            tint = SIMD4<Float16>(color.value.components)
            usesImageAlpha = true
        }

        static func imageTransform(_ image: GraphicsImage, in rect: CGRect) -> CGAffineTransform {
            let base: CGAffineTransform
            if let resizing = image.resizingInfo,
               resizing.mode == .tile, resizing.capInsets == EdgeInsets() {
                base = tiledTransform(image, origin: rect.origin,
                                      sourceRect: CGRect(x: 0, y: 0, width: 1, height: 1), scale: 1)
            } else {
                let size = image.resizingInfo.map { $0.capInsets != EdgeInsets() } == true
                    ? image.size : rect.size
                base = CGAffineTransform(a: CGFloat(Float(size.width)), b: 0, c: 0,
                    d: CGFloat(Float(size.height)), tx: CGFloat(Float(rect.origin.x)),
                    ty: CGFloat(Float(rect.origin.y)))
            }
            return orientedTransform(base, orientation: image.orientation)
        }

        static func tiledTransform(_ image: GraphicsImage, origin: CGPoint,
                                   sourceRect: CGRect, scale: CGFloat) -> CGAffineTransform {
            let ratio = Float(image.scale / scale)
            let width = Float(sourceRect.size.width), height = Float(sourceRect.size.height)
            let factorX = width / ratio, factorY = height / ratio
            let pixels = image.orientation.rawValue < VUI.Image.Orientation.left.rawValue
                ? image.unrotatedPixelSize
                : CGSize(width: image.unrotatedPixelSize.height,
                         height: image.unrotatedPixelSize.width)
            // Preserve source-window arithmetic even when scale is zero.
            return CGAffineTransform(
                a: CGFloat(factorX * Float(pixels.width) / width), b: 0, c: 0,
                d: CGFloat(factorY * Float(pixels.height) / height),
                tx: CGFloat(Float(origin.x) - factorX * Float(sourceRect.origin.x) / width),
                ty: CGFloat(Float(origin.y) - factorY * Float(sourceRect.origin.y) / height))
        }

        static func orientedTransform(_ t: CGAffineTransform,
                                      orientation: VUI.Image.Orientation) -> CGAffineTransform {
            let values: (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)
            switch orientation {
            case .up: values = (t.a, t.b, t.c, t.d, t.tx, t.ty)
            case .upMirrored: values = (-t.a, -t.b, t.c, t.d, t.tx + t.a, t.ty + t.b)
            case .down: values = (-t.a, -t.b, -t.c, -t.d, t.tx + t.a + t.c, t.ty + t.b + t.d)
            case .downMirrored: values = (t.a, t.b, -t.c, -t.d, t.tx + t.c, t.ty + t.d)
            case .left: values = (-t.c, -t.d, t.a, t.b, t.tx + t.c, t.ty + t.d)
            case .leftMirrored: values = (t.c, t.d, t.a, t.b, t.tx, t.ty)
            case .right: values = (t.c, t.d, -t.a, -t.b, t.tx + t.a, t.ty + t.b)
            case .rightMirrored: values = (-t.c, -t.d, -t.a, -t.b, t.tx + t.a + t.c, t.ty + t.b + t.d)
            }
            return CGAffineTransform(a: CGFloat(Float(values.0)), b: CGFloat(Float(values.1)),
                c: CGFloat(Float(values.2)), d: CGFloat(Float(values.3)),
                tx: CGFloat(Float(values.4)), ty: CGFloat(Float(values.5)))
        }
    }

    func setImage(_ image: Image) {
        contents = .fillImage(image)
    }

    struct Color {
        var value: RecordedColor

        func isWhite(in space: RBColorSpace) -> Bool {
            guard value.components.w == 1 else { return false }
            var color = self
            color.convert(to: space)
            let threshold = Float(bitPattern: 0x3a83126f)
            return (0..<3).allSatisfy { abs(color.value.components[$0] - 1) < threshold }
        }

        func prepare(in space: RBColorSpace) -> SIMD4<Float16> {
            let input = value.components
            // The invalid-color sentinel is checked before conversion and
            // replaces the complete paint, including its original alpha.
            if input.x == -1 && input.y == -1 { return SIMD4(1, 0, 1, 1) }
            var color = self
            color.convert(to: space, usingHalfTransfer: true)
            var prepared = SIMD4<Float16>(color.value.components)
            for component in 0..<3 { prepared[component] *= prepared.w }
            return prepared
        }

        mutating func convert(to space: RBColorSpace, usingHalfTransfer: Bool = false) {
            guard value.colorSpace != space else { return }
            let linear = space == .linearSRGB
            // Unprepared color functions convert in Float before Half rounding.
            // Prepared paint and stops index a signed Half transfer bin;
            // their zero and unit bins are exact endpoints.
            func convert(_ value: Float) -> Float {
                if !usingHalfTransfer {
                    let magnitude = abs(value)
                    let converted = linear
                        ? (magnitude <= 0.04045 ? magnitude / 12.92
                            : pow((magnitude + 0.055) / 1.055, 2.4))
                        : (magnitude <= 0.0031308 ? magnitude * 12.92
                            : 1.055 * pow(magnitude, 1 / 2.4) - 0.055)
                    let rounded = Float(Float16(converted))
                    return value.sign == .minus ? -rounded : rounded
                }
                return Float(RBColorTransferTables.shared.transfer(Float16(value), linear: linear))
            }
            let input = value.components
            value = RecordedColor(
                SIMD4(convert(input.x), convert(input.y), convert(input.z), input.w),
                colorSpace: space, headroom: value.headroom)
        }

        mutating func appendColorFunction(_ function: RBColorMatrixFn,
                                          options: GraphicsContext.FilterOptions,
                                          isPremultiplied: Bool) {
            _ = appendColorFunction(function,
                flags: .init(options: options, isPremultiplied: isPremultiplied))
        }

        mutating func appendColorFunction(_ function: RBColorMatrixFn,
                                          flags: RBColorFilterFlags) -> Float {
            let space = flags.colorSpace(value.colorSpace)
            var matrix = function.colorMatrix(options: space == .linearSRGB ? .linearColor : [])
            let premultiplied = flags.contains(.premultiplied)
            let factor = flags.contains(.extractAlpha)
                ? matrix.removeAlphaFactor(premultiplied: premultiplied) : 1
            convert(to: space)
            applyColorMatrix(matrix, isPremultiplied: premultiplied)
            return factor
        }

        mutating func applyColorMatrix(_ matrix: ColorMatrix, isPremultiplied: Bool) {
            var input = SIMD4<Float16>(value.components)
            if isPremultiplied {
                for component in 0..<3 { input[component] *= input.w }
            }
            let columns = [SIMD4(matrix.r1, matrix.g1, matrix.b1, matrix.a1),
                           SIMD4(matrix.r2, matrix.g2, matrix.b2, matrix.a2),
                           SIMD4(matrix.r3, matrix.g3, matrix.b3, matrix.a3),
                           SIMD4(matrix.r4, matrix.g4, matrix.b4, matrix.a4)]
            var output = SIMD4<Float16>(SIMD4(matrix.r5, matrix.g5, matrix.b5, matrix.a5))
            for column in 0..<4 {
                let coefficients = SIMD4<Float16>(columns[column])
                for component in 0..<4 {
                    output[component] = output[component].addingProduct(
                        coefficients[component], input[column])
                }
            }
            if isPremultiplied {
                // Paint functions divide at exactly zero, independently of
                // the small-alpha threshold used by texture filters.
                let reciprocal = output.w == 0 ? Float16(0) : Float16(1 / Float(output.w))
                for component in 0..<3 { output[component] *= reciprocal }
            }
            value = RecordedColor(SIMD4<Float>(output), colorSpace: value.colorSpace)
        }
    }

    struct Gradient {
        struct Stop {
            var color: SIMD4<Float16>
            var location: Float
            var metadata: UInt32 = 0
        }

        private(set) var stopStorage: UnsafeMutableBufferPointer<Stop>
        private(set) var transform: UnsafeMutablePointer<RBAffineTransform>?
        let geometry: GraphicsContext.GradientGeometry
        private(set) var colorSpace: RBColorSpace
        let options: GraphicsContext.GradientOptions
        let isUniform: Bool
        private(set) var isOpaque: Bool
        // The command executor still consumes resolved interpolation metadata.
        // The arena span owns the mutable Half color operands independently.
        private var source: ResolvedGradient

        var colorInfo: RBColorInfo {
            var info = RBColorInfo()
            info.colors(stopStorage.baseAddress.map(UnsafeRawPointer.init),
                count: stopStorage.count, stride: MemoryLayout<Stop>.stride,
                colorSpace: colorSpace, headroom: SIMD2(1, 0))
            return info
        }

        init?(_ gradient: ResolvedGradient, geometry: GraphicsContext.GradientGeometry,
              options: GraphicsContext.GradientOptions = [], in heap: RBHeap.Storage) {
            guard gradient.headroom == nil || gradient.headroom == 1 else { return nil }
            source = gradient
            self.geometry = geometry
            self.options = options
            isOpaque = gradient.stops.allSatisfy { $0.color.opacity == 1 }
            let interval = 1 / Float(gradient.stops.count - 1)
            let uniform = gradient.stops.enumerated().allSatisfy {
                abs(Float($0.element.location) - Float($0.offset) * interval) <= 0.001
            }
            isUniform = uniform
            transform = nil
            let space: RBColorSpace = gradient.colorSpace == .linear ? .linearSRGB : .sRGB
            colorSpace = space
            let values = gradient.stops.enumerated().map { index, stop in
                let color = stop.color
                let rgb = space == .sRGB
                    ? SIMD3(color.red, color.green, color.blue)
                    : SIMD3(color.linearRed, color.linearGreen, color.linearBlue)
                return Stop(color: SIMD4<Float16>(SIMD4(rgb, color.opacity)),
                    location: uniform ? Float(index) * interval : Float(stop.location))
            }
            stopStorage = Self.allocate(values, in: heap)
        }

        private static func allocate<C: Collection>(_ stops: C, in heap: RBHeap.Storage)
            -> UnsafeMutableBufferPointer<Stop> where C.Element == Stop {
            guard !stops.isEmpty else { return .init(start: nil, count: 0) }
            let pointer = heap.withUnsafeMutablePointerToHeader {
                $0.pointee.allocate(byteCount: stops.count * MemoryLayout<Stop>.stride,
                                    alignmentMask: MemoryLayout<Stop>.alignment - 1)
            }.bindMemory(to: Stop.self, capacity: stops.count)
            for (index, stop) in stops.enumerated() { pointer.advanced(by: index).initialize(to: stop) }
            return .init(start: pointer, count: stops.count)
        }

        func copy(in heap: RBHeap.Storage) -> Self {
            var result = self
            result.stopStorage = Self.allocate(stopStorage, in: heap)
            result.transform = transform.map { heap.emplace($0.pointee) }
            return result
        }

        mutating func concat(_ transform: RBAffineTransform, in heap: RBHeap.Storage) {
            guard transform != .identity else { return }
            if let current = self.transform { current.pointee = current.pointee * transform }
            else { self.transform = heap.emplace(transform) }
        }

        var clipAlpha: Float? {
            guard let first = stopStorage.first else { return 0 }
            let alpha = Float(first.color.w)
            for stop in stopStorage.dropFirst() where Float(stop.color.w) != alpha { return nil }
            return alpha
        }

        var stops: [Color] {
            stopStorage.map { Color(value: RecordedColor(SIMD4<Float>($0.color), colorSpace: colorSpace)) }
        }

        mutating func appendColorFunction(_ function: RBColorMatrixFn,
                                          options: GraphicsContext.FilterOptions,
                                          isPremultiplied: Bool) {
            _ = appendColorFunction(function,
                flags: .init(options: options, isPremultiplied: isPremultiplied))
        }

        mutating func appendColorFunction(_ function: RBColorMatrixFn,
                                          flags: RBColorFilterFlags) -> Float {
            let space = flags.colorSpace(colorSpace)
            var matrix = function.colorMatrix(options: space == .linearSRGB ? .linearColor : [])
            let premultiplied = flags.contains(.premultiplied)
            let factor = flags.contains(.extractAlpha)
                ? matrix.removeAlphaFactor(premultiplied: premultiplied) : 1
            for index in stopStorage.indices {
                var color = Color(value: RecordedColor(SIMD4<Float>(stopStorage[index].color), colorSpace: colorSpace))
                color.convert(to: space, usingHalfTransfer: true)
                color.applyColorMatrix(matrix, isPremultiplied: premultiplied)
                stopStorage[index].color = SIMD4<Float16>(color.value.components)
            }
            colorSpace = space
            isOpaque = stopStorage.allSatisfy { $0.color.w == 1 }
            return factor
        }

        var resolved: ResolvedGradient {
            var gradient = source
            let space: RBColorSpace = source.colorSpace == .linear ? .linearSRGB : .sRGB
            for index in stopStorage.indices {
                var color = Color(value: RecordedColor(SIMD4<Float>(stopStorage[index].color), colorSpace: colorSpace))
                color.convert(to: space, usingHalfTransfer: true)
                gradient.stops[index].color = color.value.resolved
            }
            return gradient
        }

        var usesPerceptualInterpolation: Bool {
            source.colorSpace == .perceptual && !options.contains(.linearColor)
        }

        static func recording(_ shading: GraphicsContext.Shading, in heap: RBHeap.Storage) -> Self? {
            guard let (gradient, geometry, options) = recordingParameters(shading) else { return nil }
            return Self(gradient, geometry: geometry, options: options, in: heap)
        }

        static func canRecord(_ shading: GraphicsContext.Shading) -> Bool {
            recordingParameters(shading) != nil
        }

        private static func recordingParameters(_ shading: GraphicsContext.Shading)
            -> (ResolvedGradient, GraphicsContext.GradientGeometry, GraphicsContext.GradientOptions)? {
            let gradient: ResolvedGradient
            let geometry: GraphicsContext.GradientGeometry
            let options: GraphicsContext.GradientOptions
            switch shading.storage {
            case let .resolved(.gradient(value, _, _)) where value.constantColor != nil:
                // The builder selected Color. Keep the geometry for the
                // receiving command without constructing a gradient task.
                return nil
            case let .resolved(.fillGradient(value, shape, flags)),
                 let .resolved(.gradient(value, shape, flags)):
                gradient = value
                geometry = shape
                options = flags
            default: return nil
            }
            guard [0, 1, 2, 4].contains(options.rawValue) else { return nil }
            // Other counts and interpolation metadata retain the command bridge
            // until their construction and receiving paths are admitted.
            let supportedSpace: Bool
            if case .axial = geometry {
                supportedSpace = gradient.colorSpace == .device || gradient.colorSpace == .perceptual
            } else {
                supportedSpace = gradient.colorSpace == .device
            }
            guard supportedSpace, gradient.headroom == nil || gradient.headroom == 1,
                  [2, 3, 7].contains(gradient.stops.count),
                  gradient.stops.allSatisfy({ stop in
                      stop.location.isFinite && (0...1).contains(stop.location) && stop.interpolation == nil &&
                      [stop.color.red, stop.color.green, stop.color.blue, stop.color.opacity]
                          .allSatisfy { $0.isFinite && (0...1).contains($0) }
                  }) else { return nil }
            switch geometry {
            case .axial, .radial, .conic: break
            default: return nil
            }
            guard zip(gradient.stops, gradient.stops.dropFirst()).allSatisfy({
                Float($0.location) < Float($1.location)
            })
            else { return nil }
            return (gradient, geometry, options)
        }
    }
}
