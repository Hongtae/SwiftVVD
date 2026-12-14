//
//  File: Shader.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

@dynamicMemberLookup
public struct ShaderLibrary: Equatable, @unchecked Sendable {
    final class Storage: @unchecked Sendable {
        enum Source {
            case `default`
            case bundle(Bundle)
            case data(Data)
            case url(URL)
        }

        let source: Source

        init(source: Source) {
            self.source = source
        }

        func parsedShader(
            named functionName: String,
            usage: Shader.UsageType
        ) throws -> VVD.SPIRVModule {
            let data = try shaderData(named: functionName, usage: usage)
            guard let shader = VVD.SPIRVModule(data: data, name: functionName),
                  shader.validate() else {
                throw BackendError.invalidSPIRV(functionName)
            }
            guard shader.functions.contains(where: { $0.stage == .fragment }) else {
                throw BackendError.invalidStage(functionName, String(describing: shader.functions.map(\.stage)))
            }
            return shader
        }

        private func shaderData(
            named functionName: String,
            usage: Shader.UsageType
        ) throws -> Data {
            switch source {
            case .data(let data):
                return data
            case .url(let url):
                do {
                    return try Data(contentsOf: url)
                } catch {
                    throw BackendError.unreadableURL(url, error)
                }
            case .default:
                return try Self.shaderData(
                    in: .main,
                    functionName: functionName,
                    usage: usage
                )
            case .bundle(let bundle):
                return try Self.shaderData(
                    in: bundle,
                    functionName: functionName,
                    usage: usage
                )
            }
        }

        private static func shaderData(
            in bundle: Bundle,
            functionName: String,
            usage: Shader.UsageType
        ) throws -> Data {
            for subdirectory in resourceSubdirectories {
                for resourceName in resourceNames(named: functionName, usage: usage) {
                    if let url = bundle.url(
                        forResource: resourceName,
                        withExtension: "spv",
                        subdirectory: subdirectory
                    ), let data = try? Data(contentsOf: url) {
                        return data
                    }
                }
            }
            throw BackendError.resourceNotFound(functionName, bundle.bundleURL)
        }

        static let resourceSubdirectories: [String?] = [nil, "Shaders", "Shaders/SPIRV", "SPIRV"]

        static func resourceNames(named functionName: String, usage: Shader.UsageType) -> [String] {
            [
                "\(functionName).\(usage.resourceTag).frag",
                "\(functionName).frag",
                functionName,
                "default.\(usage.resourceTag).frag",
                "default.frag",
                "default",
            ]
        }

        static func entryPoint(named functionName: String, in shader: VVD.SPIRVModule) throws -> VVD.SPIRVModule.Function {
            if let entry = shader.functions.first(where: { $0.name == functionName && $0.stage == .fragment }) {
                return entry
            }
            throw BackendError.functionNotFound(functionName, shader.functions.map(\.name))
        }

    }

    enum BackendError: LocalizedError {
        case resourceNotFound(String, URL)
        case unreadableURL(URL, any Error)
        case invalidSPIRV(String)
        case invalidStage(String, String)
        case functionNotFound(String, [String])
        case moduleCreationFailed(String)
        case functionCreationFailed(String)
        case pipelineCreationFailed(String)
        case unsupportedDescriptorSet(Int)
        case bindingSetCreationFailed(Int)
        case unsupportedDescriptor(Int, Int, String)
        case missingSourceTexture
        case missingImageTexture(Int)
        case imageResolutionFailed(Int)
        case pushConstantBlockCount(Int)
        case argumentCountMismatch(expected: Int, actual: Int)
        case argumentTypeMismatch(index: Int, expected: String, actual: String)
        case argumentDataTooLarge(index: Int, size: Int, capacity: Int)
        case invalidDrawingContext
        case invalidArgumentBuffer(Int)

        var errorDescription: String? {
            switch self {
            case let .resourceNotFound(name, bundleURL):
                return "SPIR-V resource for shader function '\(name)' was not found in \(bundleURL.path)."
            case let .unreadableURL(url, error):
                return "Unable to read SPIR-V shader at \(url.path): \(error.localizedDescription)"
            case let .invalidSPIRV(name):
                return "Shader function '\(name)' does not contain valid SPIR-V."
            case let .invalidStage(name, stage):
                return "Shader function '\(name)' must be a fragment shader, not \(stage)."
            case let .functionNotFound(name, available):
                return "Shader entry point '\(name)' was not found. Available entry points: \(available)."
            case let .moduleCreationFailed(name):
                return "The graphics device could not create a shader module for '\(name)'."
            case let .functionCreationFailed(name):
                return "The graphics device could not create shader function '\(name)'."
            case let .pipelineCreationFailed(name):
                return "The graphics device could not create a render pipeline for shader function '\(name)'."
            case let .unsupportedDescriptorSet(set):
                return "Custom shaders support texture set 0 and argument-buffer set 2, not set \(set)."
            case let .bindingSetCreationFailed(set):
                return "The graphics device could not create shader binding set \(set)."
            case let .unsupportedDescriptor(set, binding, type):
                return "Custom shader descriptor set \(set), binding \(binding) uses unsupported type \(type)."
            case .missingSourceTexture:
                return "The custom shader requires a source texture that is unavailable."
            case let .missingImageTexture(binding):
                return "The custom shader has no image argument for texture binding \(binding)."
            case let .imageResolutionFailed(index):
                return "Custom shader image argument \(index) could not be resolved to a texture."
            case let .pushConstantBlockCount(count):
                return "Custom shaders support at most one push-constant block, not \(count)."
            case let .argumentCountMismatch(expected, actual):
                return "The custom shader declares \(expected) argument fields, but received \(actual) non-image arguments."
            case let .argumentTypeMismatch(index, expected, actual):
                return "Custom shader argument \(index) requires \(expected), not \(actual)."
            case let .argumentDataTooLarge(index, size, capacity):
                return "Custom shader argument \(index) contains \(size) bytes, exceeding its \(capacity)-byte field."
            case .invalidDrawingContext:
                return "The custom shader declares an invalid drawing-context field."
            case let .invalidArgumentBuffer(index):
                return "Custom shader argument \(index) has an invalid variable buffer or count field."
            }
        }
    }

    private static let defaultLibrary = RBShaderLibrary(source: .default)
    private static let bundleLock = NSLock()
    nonisolated(unsafe) private static var bundleLibraries: [ObjectIdentifier: RBShaderLibrary] = [:]

    let rbLibrary: RBShaderLibrary
    var storage: Storage { rbLibrary.library.backend }

    init(rbLibrary: RBShaderLibrary) {
        self.rbLibrary = rbLibrary
    }

    public static let `default` = ShaderLibrary(rbLibrary: defaultLibrary)

    public static func bundle(_ bundle: Bundle) -> ShaderLibrary {
        if bundle === Bundle.main {
            return .default
        }
        let key = ObjectIdentifier(bundle)
        bundleLock.lock()
        defer { bundleLock.unlock() }
        if let library = bundleLibraries[key] {
            return ShaderLibrary(rbLibrary: library)
        }
        let library = RBShaderLibrary(source: .bundle(bundle))
        bundleLibraries[key] = library
        return ShaderLibrary(rbLibrary: library)
    }

    /// Creates a shader library from a compiled SPIR-V binary module.
    /// - Parameter data: The complete SPIR-V module bytes.
    public init(data: Data) {
        rbLibrary = RBShaderLibrary(source: .data(data))
    }

    /// Creates a shader library from a compiled SPIR-V binary module file.
    /// - Parameter url: The URL of the SPIR-V module file.
    public init(url: URL) {
        rbLibrary = RBShaderLibrary(source: .url(url))
    }

    public static subscript(dynamicMember name: String) -> ShaderFunction {
        ShaderFunction(library: .default, name: name)
    }

    public subscript(dynamicMember name: String) -> ShaderFunction {
        ShaderFunction(library: self, name: name)
    }

    public static func == (lhs: ShaderLibrary, rhs: ShaderLibrary) -> Bool {
        lhs.rbLibrary === rhs.rbLibrary
    }
}

@dynamicCallable
public struct ShaderFunction: Equatable, Sendable {
    public var library: ShaderLibrary
    public var name: String

    public init(library: ShaderLibrary, name: String) {
        self.library = library
        self.name = name
    }

    public func dynamicallyCall(withArguments args: [Shader.Argument]) -> Shader {
        Shader(function: self, arguments: args)
    }
}

public struct Shader: Equatable, Sendable {
    public struct Argument: Equatable, Sendable {
        enum Storage: Equatable, Sendable {
            case float(Float)
            case float2(Float, Float)
            case float3(Float, Float, Float)
            case float4(Float, Float, Float, Float)
            case floatArray([Float])
            case color(Color)
            case colorArray([Color])
            case resolvedColor(Color.ResolvedHDR)
            case image(Image)
            case data(Data)
            case boundsRect

            static func == (lhs: Storage, rhs: Storage) -> Bool {
                switch (lhs, rhs) {
                case let (.float(a), .float(b)):
                    return a == b
                case let (.float2(a, b), .float2(c, d)):
                    return a == c && b == d
                case let (.float3(a, b, c), .float3(d, e, f)):
                    return a == d && b == e && c == f
                case let (.float4(a, b, c, d), .float4(e, f, g, h)):
                    return a == e && b == f && c == g && d == h
                case let (.floatArray(a), .floatArray(b)):
                    return a == b
                case let (.color(a), .color(b)):
                    return a == b
                case let (.colorArray(a), .colorArray(b)):
                    return a == b
                case let (.resolvedColor(a), .resolvedColor(b)):
                    return a == b
                case let (.image(a), .image(b)):
                    return a == b
                case let (.data(a), .data(b)):
                    return a == b
                case (.boundsRect, .boundsRect):
                    return true
                default:
                    return false
                }
            }
        }

        let storage: Storage

        init(storage: Storage) {
            self.storage = storage
        }

        static func _float(_ x: Float) -> Argument {
            Argument(storage: .float(x))
        }

        static func _float2(_ x: Float, _ y: Float) -> Argument {
            Argument(storage: .float2(x, y))
        }

        static func _float3(_ x: Float, _ y: Float, _ z: Float) -> Argument {
            Argument(storage: .float3(x, y, z))
        }

        static func _float4(_ x: Float, _ y: Float, _ z: Float, _ w: Float) -> Argument {
            Argument(storage: .float4(x, y, z, w))
        }

        public static func float<T>(_ x: T) -> Argument where T: BinaryFloatingPoint {
            _float(Float(x))
        }

        public static func float2<T>(_ x: T, _ y: T) -> Argument where T: BinaryFloatingPoint {
            _float2(Float(x), Float(y))
        }

        public static func float3<T>(_ x: T, _ y: T, _ z: T) -> Argument where T: BinaryFloatingPoint {
            _float3(Float(x), Float(y), Float(z))
        }

        public static func float4<T>(_ x: T, _ y: T, _ z: T, _ w: T) -> Argument where T: BinaryFloatingPoint {
            _float4(Float(x), Float(y), Float(z), Float(w))
        }

        public static func float2(_ point: CGPoint) -> Argument {
            _float2(Float(point.x), Float(point.y))
        }

        public static func float2(_ size: CGSize) -> Argument {
            _float2(Float(size.width), Float(size.height))
        }

        public static func float2(_ vector: CGVector) -> Argument {
            _float2(Float(vector.dx), Float(vector.dy))
        }

        public static func floatArray(_ array: [Float]) -> Argument {
            Argument(storage: .floatArray(array))
        }

        public static var boundingRect: Argument {
            Argument(storage: .boundsRect)
        }

        public static func color(_ color: Color) -> Argument {
            Argument(storage: .color(color))
        }

        public static func colorArray(_ array: [Color]) -> Argument {
            Argument(storage: .colorArray(array))
        }

        public static func image(_ image: Image) -> Argument {
            Argument(storage: .image(image))
        }

        public static func data(_ data: Data) -> Argument {
            Argument(storage: .data(data))
        }
    }

    struct Options: OptionSet, Sendable {
        let rawValue: UInt32

        static let dithersColor = Options(rawValue: 1 << 0)
        static let colorFilter = Options(rawValue: 1 << 1)
        static let distortionFilter = Options(rawValue: 1 << 2)
        static let alphaOnlyLayer = Options(rawValue: 1 << 3)
        static let ignoresSecondaryDOD = Options(rawValue: 1 << 4)
    }

    public var function: ShaderFunction
    public var arguments: [Argument]
    var options: Options

    public var dithersColor: Bool {
        get { options.contains(.dithersColor) }
        set {
            if newValue {
                options.insert(.dithersColor)
            } else {
                options.remove(.dithersColor)
            }
        }
    }

    public init(function: ShaderFunction, arguments: [Argument]) {
        self.function = function
        self.arguments = arguments
        options = []
    }

    public struct UsageType: Hashable, Sendable {
        let rawValue: UInt32

        private init(rawValue: UInt32) {
            self.rawValue = rawValue
        }

        public static let shapeStyle = UsageType(rawValue: 0)
        public static let colorEffect = UsageType(rawValue: 1)
        public static let layerEffect = UsageType(rawValue: 2)
        public static let distortionEffect = UsageType(rawValue: 3)

        var resourceTag: String {
            switch rawValue {
            case Self.shapeStyle.rawValue:
                return "shape"
            case Self.colorEffect.rawValue:
                return "color"
            case Self.layerEffect.rawValue:
                return "layer"
            case Self.distortionEffect.rawValue:
                return "distortion"
            default:
                return "shader"
            }
        }
    }

    public func compile(as type: UsageType) async throws {
        let device = RBDevice.sharedDevice(appContext?.graphicsDeviceContext?.device)
        let shader = makeRBShader(in: nil)
        shader.type = type
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            device.compileShader(shader) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    public typealias Resolved = Never
}

extension Shader: ShapeStyle {
    public static func _makeView<S>(
        view: _GraphValue<_ShapeView<S, Shader>>,
        inputs: _ViewInputs
    ) -> _ViewOutputs where S: Shape {
        _ShapeView<S, Shader>._makeView(view: view, inputs: inputs)
    }

    public func _apply(to shape: inout _ShapeStyle_Shape) {
        shape.resolvedShading = .shader(self, bounds: .null)
    }
}

extension GraphicsContext {
    func applyCustomShaderFilter(_ closure: RBCustomShader.Closure, options: Shader.Options, styleTransform: CGAffineTransform,
                                 inputBounds: CGRect?, outputBounds: CGRect?) -> Bool {
        let usage: Shader.UsageType = options.contains(.colorFilter) ? .colorEffect :
            (options.contains(.distortionFilter) ? .distortionEffect : .layerEffect)
        // Spatial effects sample a materialized layer, not the unquantized
        // paint kept for later color functions. Preserve extended frames but
        // establish normalized layer values before sampling/interpolation.
        if usage != .colorEffect, sourceTexture.pixelFormat == .rgba16Float {
            guard applyColorMatrixFilter(.identity, options: [], normalized: true,
                                         layerInput: true, isPremultiplied: true) else { return false }
        }
        let receiver = usage == .colorEffect ? nil : drawingBackend.customFilterReceiver
        let viewport = receiver?.viewport ?? self.viewport
        let viewTransform = receiver?.viewTransform ?? self.viewTransform
        let contentOffset = receiver?.contentOffset ?? self.contentOffset
        // A bounded invocation does not write the rest of the source target.
        // Publish transparent texels there instead of undefined attachment data.
        let receivingTexture: Texture?
        if receiver != nil {
            receivingTexture = commandBuffer.device.makeTexture(descriptor: TextureDescriptor(
                textureType: .type2D, pixelFormat: renderTargets.composited.pixelFormat,
                width: Int(viewport.width), height: Int(viewport.height), usage: [.renderTarget, .sampled]))
            guard receivingTexture != nil else { return false }
        } else {
            receivingTexture = nil
        }
        let preparedImages = drawingBackend.prepareCustomImages(closure)
        let pass: RenderCommandPass?
        if let receivingTexture {
            pass = beginRenderPass(viewport: viewport, renderTarget: receivingTexture,
                                   loadAction: .clear, clearColor: .clear, useStencil: false, useMSAA: false)
        } else {
            pass = beginRenderPassCompositionTarget(clear: true)
        }
        guard let pass else { return false }
        // A saved style basis is independent of later drawing transforms and
        // of expanded input targets. The target's inverse gives that same
        // world-space position for any viewport, offset and pixel density.
        let inverse = RBDisplayList.Style.isFiniteInvertible(styleTransform) ?
            styleTransform.inverted() : styleTransform
        let position = viewTransform.inverted().concatenating(inverse)
        let texture = sourceTexture
        let inputViewport = self.viewport
        let ndcToTexture = CGAffineTransform(
            a: inputViewport.width / CGFloat(texture.width) * 0.5, b: 0,
            c: 0, d: -inputViewport.height / CGFloat(texture.height) * 0.5,
            tx: inputViewport.midX / CGFloat(texture.width), ty: inputViewport.midY / CGFloat(texture.height))
        let layer = styleTransform.concatenating(self.viewTransform).concatenating(ndcToTexture)
        let pixels = viewTransform.concatenating(CGAffineTransform(
            a: viewport.width * 0.5, b: 0, c: 0, d: -viewport.height * 0.5,
            tx: viewport.midX, ty: viewport.midY))
        let inputPixels = self.viewTransform.concatenating(CGAffineTransform(
            a: inputViewport.width * 0.5, b: 0, c: 0, d: -inputViewport.height * 0.5,
            tx: inputViewport.midX, ty: inputViewport.midY))
        let input = inputBounds.map { $0.applying(inputPixels).integral.insetBy(dx: -1, dy: -1) }
            ?? CGRect(x: 0, y: 0, width: texture.width, height: texture.height)
        // The full scratch texture contains the cropped input in the same
        // pixel basis. Clamp to that input's padded texel centers, not to the
        // receiving viewport's unrelated edges.
        let drawingContext = RBShader.DrawingContext(vectors: [
            SIMD2(Float(position.a), Float(position.b)),
            SIMD2(Float(position.c), Float(position.d)),
            SIMD2(Float(position.tx), Float(position.ty)),
            SIMD2(Float(layer.a), Float(layer.b)),
            SIMD2(Float(layer.c), Float(layer.d)),
            SIMD2(Float(layer.tx), Float(layer.ty)),
            SIMD2(Float(input.minX + 0.5) / Float(texture.width),
                  Float(input.minY + 0.5) / Float(texture.height)),
            SIMD2(Float(input.maxX - 0.5) / Float(texture.width),
                  Float(input.maxY - 0.5) / Float(texture.height))
        ])
        let targetBounds = CGRect(x: -contentOffset.x, y: -contentOffset.y,
                                  width: viewport.width / contentScaleFactor,
                                  height: viewport.height / contentScaleFactor)
        let domain = (outputBounds ?? targetBounds).intersectionBounds(targetBounds)
        if domain.isNull || domain.isEmpty {
            pass.end()
            if receivingTexture != nil {
                guard let output = beginRenderPassCompositionTarget(clear: true) else { return false }
                output.end()
            }
            renderTargets.switchSourceToComposited()
            return true
        }
        // The output domain limits invocation, not the implicit position basis.
        // Texture coordinates still describe the receiving pass's whole plane.
        // Color functions invoke over integer render bounds; sampled effects
        // retain their floating-point output domain. Both form their plane in
        // single precision, including the fused origin and vertex operations.
        // Keep this separate from the implicit shader-position basis above.
        let pixelDomain = domain.applying(pixels)
        let plane = usage == .colorEffect ? pixelDomain.integral : pixelDomain
        let scale = SIMD2<Float>(2 / Float(viewport.width), -2 / Float(viewport.height))
        let origin = SIMD2<Float>(
            Float(-1).addingProduct(Float(plane.minX - viewport.minX), scale.x),
            Float(1).addingProduct(Float(plane.minY - viewport.minY), scale.y))
        let axis = SIMD2<Float>(Float(plane.width) * scale.x, Float(plane.height) * scale.y)
        func planeVertex(_ x: Float, _ y: Float) -> _Vertex {
            let position = SIMD2<Float>(origin.x.addingProduct(axis.x, x),
                                        origin.y.addingProduct(axis.y, y))
            return _Vertex(position: (position.x, position.y),
                texcoord: ((position.x + 1) * 0.5, (1 - position.y) * 0.5), color: (1, 1, 1, 1))
        }
        let lowerLeft = planeVertex(0, 1)
        let upperLeft = planeVertex(0, 0)
        let lowerRight = planeVertex(1, 1)
        let upperRight = planeVertex(1, 0)
        let result = drawingBackend.encodeCustomShaderCommand(renderPass: pass, closure: closure,
            preparedImages: preparedImages, options: options, usage: usage,
            boundingRect: .zero, sourceTexture: texture, stencil: .ignore,
            vertices: [lowerLeft, upperLeft, lowerRight, lowerRight, upperLeft, upperRight],
            blendState: .opaque, drawingContext: drawingContext,
            fragmentOutputOffset: receiver?.fragmentOutputOffset)
        pass.end()
        if result == .rejectedArguments && usage == .colorEffect { return true }
        let encoded = result.handled
        if encoded, let receivingTexture {
            guard let output = beginRenderPassCompositionTarget(clear: true) else { return false }
            var context = self
            context.transform = .identity
            let copied = context.encodeDrawTextureCommand(renderPass: output, texture: receivingTexture,
                frame: targetBounds, transform: .identity,
                textureFrame: viewport, blendState: .opaque, color: .white)
            output.end()
            guard copied else { return false }
        }
        if encoded { renderTargets.switchSourceToComposited() }
        return encoded
    }

    func drawCustomShaderLayer(
        _ resolvedShader: Shader.ResolvedShader,
        frame: CGRect,
        content: (GraphicsContext) -> Void
    ) {
        // A disabled effect is an identity. Once selected, its input belongs
        // to this layer and must never be replayed into the destination.
        guard let shader = resolvedShader.rbShader else {
            content(self)
            return
        }
        guard let layer = makeLayerContext() else { return }
        content(layer)
        guard let sourceTexture = layerOutput(layer) else { return }
        if sourceTexture.pixelFormat == .rgba16Float && !preserveExtendedColor() {
            contentBoundsState.hasFailedPaint = true
            return
        }
        let usage: Shader.UsageType
        if resolvedShader.options.contains(.colorFilter) {
            usage = .colorEffect
        } else if resolvedShader.options.contains(.distortionFilter) {
            usage = .distortionEffect
        } else {
            usage = .layerEffect
        }

        let sourceBounds = CGRect(
            origin: -contentOffset,
            size: viewport.size / contentScaleFactor
        )
        var outputBounds = frame.standardized
        if outputBounds.isNull || outputBounds.isEmpty || outputBounds.isInfinite {
            outputBounds = sourceBounds
        }
        outputBounds = outputBounds.insetBy(
            dx: -abs(resolvedShader.maxSampleOffset.width),
            dy: -abs(resolvedShader.maxSampleOffset.height)
        ).intersectionBounds(sourceBounds)
        guard !outputBounds.isNull, !outputBounds.isEmpty else { return }

        let transform = self.transform.concatenating(viewTransform)
        let makeVertex = { (point: CGPoint) -> _Vertex in
            let u = Float((point.x - sourceBounds.minX) / sourceBounds.width)
            let v = Float((point.y - sourceBounds.minY) / sourceBounds.height)
            return _Vertex(
                position: Vector2(point).applying(transform).float2,
                texcoord: (u, v),
                color: (1, 1, 1, 1)
            )
        }
        let lowerLeft = makeVertex(CGPoint(x: outputBounds.minX, y: outputBounds.maxY))
        let upperLeft = makeVertex(CGPoint(x: outputBounds.minX, y: outputBounds.minY))
        let lowerRight = makeVertex(CGPoint(x: outputBounds.maxX, y: outputBounds.maxY))
        let upperRight = makeVertex(CGPoint(x: outputBounds.maxX, y: outputBounds.minY))
        let vertices = [
            lowerLeft, upperLeft, lowerRight,
            lowerRight, upperLeft, upperRight,
        ]

        let preparedImages = drawingBackend.prepareCustomImages(shader.closure)
        guard let renderPass = beginRenderPass(enableStencil: false) else {
            contentBoundsState.hasFailedPaint = true
            return
        }
        let result = drawingBackend.encodeCustomShaderCommand(
            renderPass: renderPass,
            closure: shader.closure,
            preparedImages: preparedImages,
            options: shader.options,
            usage: usage,
            boundingRect: frame,
            sourceTexture: sourceTexture,
            stencil: .ignore,
            vertices: vertices,
            blendState: .opaque
        )
        renderPass.end()
        guard result.handled,
              drawSource(extendedColor: sourceTexture.pixelFormat == .rgba16Float) else {
            contentBoundsState.hasFailedPaint = true
            return
        }
        recordContentBounds(outputBounds)
    }

    func encodeCustomShaderShadingCommand(
        renderPass: RenderCommandPass,
        shader: RBShader,
        preparedImages: [Result<RBTexture.Owner, any Error>],
        boundingRect: CGRect,
        stencil: _Stencil,
        blendState: BlendState,
        geometryBounds: CGRect? = nil,
        primitive: FilledPrimitive? = nil,
        customFill: RBFill.Custom? = nil
    ) -> RenderBackend.PaintResult {
        // Paint resolution preserves its resources, not the receiving drawing
        // basis. Convert the current pass plane through the user-to-pixel
        // transform so later transforms, density and scratch offsets remain
        // visible to a shape-style shader's implicit position input.
        let pixels = CGAffineTransform(
            a: viewport.width * 0.5, b: 0, c: 0, d: -viewport.height * 0.5,
            tx: viewport.midX, ty: viewport.midY)
        let mapping = transform.concatenating(viewTransform).concatenating(pixels)
        let paint = customFill ?? RBFill.Custom(closure: shader.closure, bounds: RBRect(boundingRect),
            flags: shader.options.contains(.dithersColor) ? 1 : 0)
        guard let width = Int32(exactly: viewport.width),
              let height = Int32(exactly: viewport.height) else { return .unsupported }
        // The pass uses local pixel coordinates. Its viewport origin belongs
        // to the receiving transform, independently of the paint's basis.
        let receiver = RBAffineTransform(mapping) * RBAffineTransform(
            CGAffineTransform(translationX: -viewport.minX, y: -viewport.minY))
        let coordinates = paint.setCustom(passSize: SIMD2(width, height), transform: receiver)
        let position = CGAffineTransform(a: CGFloat(coordinates[0].x), b: CGFloat(coordinates[0].y),
                                         c: CGFloat(coordinates[1].x), d: CGFloat(coordinates[1].y),
                                         tx: CGFloat(coordinates[2].x), ty: CGFloat(coordinates[2].y))
        let drawingContext = RBShader.DrawingContext(vectors:
            coordinates + [.zero, .zero, .zero, .zero, SIMD2(repeating: 1)])
        let makeVertex = { (x: Float, y: Float, u: Float, v: Float) in
            _Vertex(
                position: (x, y),
                texcoord: (u, v),
                color: (1, 1, 1, 1)
            )
        }
        let vertices: [_Vertex]
        var primitiveCoverage: [SIMD4<Float>]?
        var primitiveIndexDraws: [(region: RBBufferRegion, count: Int)]?
        if let primitive {
            let geometryMapping = CGAffineTransform(scaleX: CGFloat(primitive.aspect), y: 1)
                .concatenating(mapping)
            guard !primitive.inverted, primitive.blurRadius == 0,
                  let lowering = primitive.lowering(pixelTransform: geometryMapping, clipBounds: viewport),
                  (1...11).contains(lowering.kind), lowering.mode <= 1 else { return .unsupported }
            if lowering.drawBounds.isEmpty { return .empty }
            let matrix = lowering.pixelTransform ?? geometryMapping
            let sx = 2 / Float(viewport.width), sy = -2 / Float(viewport.height)
            let x = Float(matrix.tx.addingProduct(matrix.a, lowering.frame.minX)
                .addingProduct(matrix.c, lowering.frame.minY)) - Float(viewport.minX)
            let y = Float(matrix.ty.addingProduct(matrix.b, lowering.frame.minX)
                .addingProduct(matrix.d, lowering.frame.minY)) - Float(viewport.minY)
            let origin = SIMD2(Float(-1).addingProduct(x, sx), Float(1).addingProduct(y, sy))
            let axisX = SIMD2(Float(lowering.frame.width * matrix.a) * sx,
                              Float(lowering.frame.width * matrix.b) * sy)
            let axisY = SIMD2(Float(lowering.frame.height * matrix.c) * sx,
                              Float(lowering.frame.height * matrix.d) * sy)
            let unitWidth = lowering.expandedWidth * lowering.reciprocalHeight
            let snapsButtLine = primitive.strokeLine?.cap == .butt && lowering.kind <= 2
            func corner(_ u: Float, _ v: Float, _ x: Float, _ y: Float) -> _Vertex {
                let point = SIMD2(origin.x.addingProduct(v, axisY.x).addingProduct(u, axisX.x),
                                  origin.y.addingProduct(v, axisY.y).addingProduct(u, axisX.y))
                let paint = SIMD2(Float(position.tx)
                    .addingProduct(point.y, Float(position.c)).addingProduct(point.x, Float(position.a)),
                    Float(position.ty)
                    .addingProduct(point.y, Float(position.d)).addingProduct(point.x, Float(position.b)))
                let position = (point.x, point.y)
                let rasterPosition = snapsButtLine
                    ? RBPrimitiveRaster.position(position, viewport: viewport) : position
                return _Vertex(position: rasterPosition,
                    texcoord: ((point.x + 1) * 0.5, (1 - point.y) * 0.5),
                    color: (x, y, paint.x, paint.y))
            }
            let halfWidth = unitWidth * 0.5
            var mesh = [corner(0, 0, -halfWidth, -0.5), corner(1, 0, halfWidth, -0.5),
                        corner(1, 1, halfWidth, 0.5), corner(0, 1, -halfWidth, 0.5)]
            if lowering.innerInsets != .zero {
                let inset = lowering.innerInsets
                mesh += [corner(inset.x / unitWidth, inset.x, -halfWidth + inset.x, -0.5 + inset.x),
                         corner(1 - inset.y / unitWidth, inset.y, halfWidth - inset.y, -0.5 + inset.y),
                         corner(1 - inset.z / unitWidth, 1 - inset.z, halfWidth - inset.z, 0.5 - inset.z),
                         corner(inset.w / unitWidth, 1 - inset.w, -halfWidth + inset.w, 0.5 - inset.w)]
            }
            vertices = mesh
            primitiveIndexDraws = drawingBackend.renderFrame.device.primitiveIndexDraws(
                hasInnerMesh: lowering.innerInsets != .zero)
            var payload = [SIMD4(lowering.edges.x, lowering.edges.y,
                                 lowering.cornerRadii.x, lowering.alpha),
                           SIMD4(Float(lowering.kind), Float(lowering.mode), 0, 0),
                           lowering.cornerRadii]
            if primitive.strokeLine?.cap == .round, lowering.kind == 3, lowering.mode == 1,
               lowering.innerInsets == .zero, renderPass.sampleCount == 1,
               let plane = RBCapsuleCoveragePlane.prepare(mesh.map { SIMD2($0.position.0, $0.position.1) },
                                                          viewport: viewport) {
                plane.append(to: &payload)
            }
            primitiveCoverage = payload
        } else if let bounds = geometryBounds {
            // Hard rectangular coverage retains its own plane. Evaluate the
            // pixel affine transform before narrowing to Float and applying
            // the pass scale; a full-pass quad changes interpolated positions
            // at integer selectors even with the same coordinate matrix.
            let x = CGFloat(Float(bounds.minX)), y = CGFloat(Float(bounds.minY))
            let width = CGFloat(Float(bounds.width)), height = CGFloat(Float(bounds.height))
            let scale = SIMD2<Float>(2 / Float(viewport.width), -2 / Float(viewport.height))
            let pixelOrigin = Vector2(x, y).applying(mapping).float2
            let origin = SIMD2(Float(-1).addingProduct(pixelOrigin.0 - Float(viewport.minX), scale.x),
                               Float(1).addingProduct(pixelOrigin.1 - Float(viewport.minY), scale.y))
            let axisX = SIMD2(Float(width * mapping.a) * scale.x, Float(width * mapping.b) * scale.y)
            let axisY = SIMD2(Float(height * mapping.c) * scale.x, Float(height * mapping.d) * scale.y)
            func vertex(_ x: Float, _ y: Float) -> _Vertex {
                let point = SIMD2(origin.x.addingProduct(y, axisY.x).addingProduct(x, axisX.x),
                                  origin.y.addingProduct(y, axisY.y).addingProduct(x, axisX.y))
                return makeVertex(point.x, point.y, (point.x + 1) * 0.5, (1 - point.y) * 0.5)
            }
            vertices = [vertex(0, 1), vertex(0, 0), vertex(1, 1),
                        vertex(1, 1), vertex(0, 0), vertex(1, 0)]
        } else {
            vertices = [makeVertex(-1, -1, 0, 1), makeVertex(-1, 1, 0, 0), makeVertex(1, -1, 1, 1),
                        makeVertex(1, -1, 1, 1), makeVertex(-1, 1, 0, 0), makeVertex(1, 1, 1, 0)]
        }
        let result = drawingBackend.encodeCustomShaderCommand(
            renderPass: renderPass,
            closure: shader.closure,
            preparedImages: preparedImages,
            options: shader.options,
            usage: .shapeStyle,
            boundingRect: boundingRect,
            sourceTexture: nil,
            stencil: stencil,
            vertices: vertices,
            blendState: blendState,
            drawingContext: drawingContext,
            primitiveCoverage: primitiveCoverage,
            primitiveIndexDraws: primitiveIndexDraws,
            customFill: paint
        )
        switch result {
        case .queued, .encoded: return .encoded
        case .rejectedArguments, .unavailable: return .empty
        case .failed:
            contentBoundsState.hasFailedPaint = true
            return .failed
        }
    }


}

struct ShaderVectorData: VectorArithmetic {
    enum Element: Equatable, Sendable {
        case float(Float)
        case float2(Float, Float)
        case float3(Float, Float, Float)
        case float4(Float, Float, Float, Float)
        case array([Float])
        case zero
    }

    var elements: [Element]

    static var zero: ShaderVectorData {
        ShaderVectorData(elements: [])
    }

    static func + (lhs: ShaderVectorData, rhs: ShaderVectorData) -> ShaderVectorData {
        ShaderVectorData(elements: combine(lhs.elements, rhs.elements, +))
    }

    static func - (lhs: ShaderVectorData, rhs: ShaderVectorData) -> ShaderVectorData {
        ShaderVectorData(elements: combine(lhs.elements, rhs.elements, -))
    }

    mutating func scale(by rhs: Double) {
        let scale = Float(rhs)
        elements = elements.map { element in
            switch element {
            case let .float(a):
                return .float(a * scale)
            case let .float2(a, b):
                return .float2(a * scale, b * scale)
            case let .float3(a, b, c):
                return .float3(a * scale, b * scale, c * scale)
            case let .float4(a, b, c, d):
                return .float4(a * scale, b * scale, c * scale, d * scale)
            case let .array(values):
                return .array(values.map { $0 * scale })
            case .zero:
                return .zero
            }
        }
    }

    var magnitudeSquared: Double {
        elements.reduce(0) { result, element in
            result + element.magnitudeSquared
        }
    }

    private static func combine(
        _ lhs: [Element],
        _ rhs: [Element],
        _ operation: (Float, Float) -> Float
    ) -> [Element] {
        let count = max(lhs.count, rhs.count)
        return (0..<count).map { index in
            combine(
                index < lhs.count ? lhs[index] : .zero,
                index < rhs.count ? rhs[index] : .zero,
                operation
            )
        }
    }

    private static func combine(
        _ lhs: Element,
        _ rhs: Element,
        _ operation: (Float, Float) -> Float
    ) -> Element {
        switch (lhs, rhs) {
        case let (.float(a), .float(b)):
            return .float(operation(a, b))
        case let (.float2(a, b), .float2(c, d)):
            return .float2(operation(a, c), operation(b, d))
        case let (.float3(a, b, c), .float3(d, e, f)):
            return .float3(operation(a, d), operation(b, e), operation(c, f))
        case let (.float4(a, b, c, d), .float4(e, f, g, h)):
            return .float4(operation(a, e), operation(b, f), operation(c, g), operation(d, h))
        case let (.array(a), .array(b)):
            let count = max(a.count, b.count)
            return .array((0..<count).map { index in
                operation(index < a.count ? a[index] : 0, index < b.count ? b[index] : 0)
            })
        case (.zero, let value):
            return value.applyingFromZero(operation)
        case (let value, .zero):
            return value.applyingToZero(operation)
        default:
            return .zero
        }
    }
}

private extension ShaderVectorData.Element {
    var magnitudeSquared: Double {
        switch self {
        case let .float(a):
            return Double(a * a)
        case let .float2(a, b):
            return Double(a * a + b * b)
        case let .float3(a, b, c):
            return Double(a * a + b * b + c * c)
        case let .float4(a, b, c, d):
            return Double(a * a + b * b + c * c + d * d)
        case let .array(values):
            return values.reduce(0) { $0 + Double($1 * $1) }
        case .zero:
            return 0
        }
    }

    func applyingFromZero(_ operation: (Float, Float) -> Float) -> Self {
        map { operation(0, $0) }
    }

    func applyingToZero(_ operation: (Float, Float) -> Float) -> Self {
        map { operation($0, 0) }
    }

    func map(_ transform: (Float) -> Float) -> Self {
        switch self {
        case let .float(a):
            return .float(transform(a))
        case let .float2(a, b):
            return .float2(transform(a), transform(b))
        case let .float3(a, b, c):
            return .float3(transform(a), transform(b), transform(c))
        case let .float4(a, b, c, d):
            return .float4(transform(a), transform(b), transform(c), transform(d))
        case let .array(values):
            return .array(values.map(transform))
        case .zero:
            return .zero
        }
    }
}

extension Shader {
    func resolvePaint(in environment: EnvironmentValues, context: GraphicsContext? = nil) -> ResolvedShader {
        resolvedShader(in: environment, maxSampleOffset: .zero, enabled: true, context: context)
    }

    fileprivate func resolvedShader(
        in environment: EnvironmentValues,
        maxSampleOffset: CGSize,
        enabled: Bool,
        context: GraphicsContext? = nil
    ) -> ResolvedShader {
        ResolvedShader(rbShader: enabled ? makeRBShader(in: environment, context: context) : nil,
            maxSampleOffset: maxSampleOffset, options: options)
    }

    struct ResolvedShader: Equatable, Animatable, _RendererEffect, MultiViewModifier {
        var rbShader: RBShader?
        var maxSampleOffset: CGSize
        var options: Options

        typealias Body = Never

        var animatableData: ShaderVectorData {
            get { ShaderVectorData(rbShader: rbShader) }
            set { rbShader = newValue.updating(rbShader: rbShader) }
        }

        func effectValue(size: CGSize) -> DisplayList.Effect {
            _ = size
            guard rbShader != nil else { return .identity }
            return .shader(self)
        }

        static func _makeView(
            modifier: _GraphValue<Self>,
            inputs: _ViewInputs,
            body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs
        ) -> _ViewOutputs {
            _RendererEffectSupport.makeView(effect: modifier, inputs: inputs, body: body)
        }

        static func _makeViewList(
            modifier: _GraphValue<Self>,
            inputs: _ViewListInputs,
            body: @escaping (_Graph, _ViewListInputs) -> _ViewListOutputs
        ) -> _ViewListOutputs {
            _RendererEffectSupport.makeViewList(modifier: modifier, inputs: inputs, body: body)
        }

    }
}

public struct _ShaderFilterEffect: Sendable, ViewModifier, VisualEffect, MultiViewModifier {
    var shader: Shader
    var maxSampleOffset: CGSize
    var enabled: Bool

    init(shader: Shader, maxSampleOffset: CGSize, enabled: Bool) {
        self.shader = shader
        self.maxSampleOffset = maxSampleOffset
        self.enabled = enabled
    }

    public typealias Body = Never
    public typealias AnimatableData = EmptyAnimatableData

    public static func _makeView(
        modifier: _GraphValue<Self>,
        inputs: _ViewInputs,
        body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs
    ) -> _ViewOutputs {
        makeResolvedView(modifier: modifier, inputs: inputs, body: body)
    }

    public static func _makeViewList(
        modifier: _GraphValue<Self>,
        inputs: _ViewListInputs,
        body: @escaping (_Graph, _ViewListInputs) -> _ViewListOutputs
    ) -> _ViewListOutputs {
        guard _AGGraph.current != nil else {
            fatalError("_ShaderFilterEffect._makeViewList called outside an active _AGGraph context.")
        }
        var outputs = body(_Graph(), inputs)
        outputs.multiModifier(modifier, inputs: inputs)
        return outputs
    }

    public static func _makeVisualEffect(
        effect: _GraphValue<Self>,
        inputs: _ViewInputs,
        body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs
    ) -> _ViewOutputs {
        makeResolvedView(modifier: effect, inputs: inputs, body: body)
    }

    private static func makeResolvedView(
        modifier: _GraphValue<Self>,
        inputs: _ViewInputs,
        body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs
    ) -> _ViewOutputs {
        guard let graph = _AGGraph.current else {
            fatalError("_ShaderFilterEffect called outside an active _AGGraph context.")
        }
        let environment = inputs.base.cachedEnvironment.value.environment
        var resolved = _GraphValue<Shader.ResolvedShader>(
            _attribute: graph.makeStatefulRule(ResolvedEffect(
                _modifier: modifier._attribute,
                _env: environment,
                tracker: _PropertyListTracker()
            ))
        )
        Shader.ResolvedShader._makeAnimatable(value: &resolved, inputs: inputs.base)
        return _RendererEffectSupport.makeView(
            effect: resolved,
            inputs: inputs,
            body: body
        )
    }

    private struct ResolvedEffect: StatefulRule {
        typealias Value = Shader.ResolvedShader

        var _modifier: Attribute<_ShaderFilterEffect>
        var _env: Attribute<EnvironmentValues>
        var tracker: _PropertyListTracker

        mutating func updateValue() {
            let environment = _env.value
            if _AGGraph.currentStatefulOutput(Value.self) != nil,
               !_AGGraph.currentStatefulInputChanged(_modifier.identifier),
               !tracker.hasDifferentUsedValues(environment._plist) {
                return
            }
            tracker.reset()
            let trackedEnvironment = EnvironmentValues(environment._plist, tracker: tracker)
            let modifier = _modifier.value
            _AGGraph.setStatefulOutput(modifier.shader.resolvedShader(
                in: trackedEnvironment,
                maxSampleOffset: modifier.maxSampleOffset,
                enabled: modifier.enabled
            ))
        }
    }
}

extension View {
    public func colorEffect(_ shader: Shader, isEnabled: Bool = true) -> some View {
        var shader = shader
        shader.options.insert(.colorFilter)
        return layerEffect(shader, maxSampleOffset: .zero, isEnabled: isEnabled)
    }

    public func distortionEffect(
        _ shader: Shader,
        maxSampleOffset: CGSize,
        isEnabled: Bool = true
    ) -> some View {
        var shader = shader
        shader.options.insert(.distortionFilter)
        return layerEffect(shader, maxSampleOffset: maxSampleOffset, isEnabled: isEnabled)
    }

    public func layerEffect(
        _ shader: Shader,
        maxSampleOffset: CGSize,
        isEnabled: Bool = true
    ) -> some View {
        modifier(_ShaderFilterEffect(
            shader: shader,
            maxSampleOffset: maxSampleOffset,
            enabled: isEnabled
        ))
    }
}

extension VisualEffect {
    public func colorEffect(_ shader: Shader, isEnabled: Bool = true) -> some VisualEffect {
        var shader = shader
        shader.options.insert(.colorFilter)
        return layerEffect(shader, maxSampleOffset: .zero, isEnabled: isEnabled)
    }

    public func distortionEffect(
        _ shader: Shader,
        maxSampleOffset: CGSize,
        isEnabled: Bool = true
    ) -> some VisualEffect {
        var shader = shader
        shader.options.insert(.distortionFilter)
        return layerEffect(shader, maxSampleOffset: maxSampleOffset, isEnabled: isEnabled)
    }

    public func layerEffect(
        _ shader: Shader,
        maxSampleOffset: CGSize,
        isEnabled: Bool = true
    ) -> some VisualEffect {
        combining(_ShaderFilterEffect(
            shader: shader,
            maxSampleOffset: maxSampleOffset,
            enabled: isEnabled
        ))
    }
}
