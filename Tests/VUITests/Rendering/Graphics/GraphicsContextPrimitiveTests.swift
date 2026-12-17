import Foundation
import XCTest
import VVD
@testable import VUI

final class GraphicsContextPrimitiveTests: XCTestCase {
    private let size = CGSize(width: 256, height: 192)
    private let bases: [(String, CGAffineTransform)] = [
        ("identity", .identity),
        ("scale", .init(a: 1.5, b: 0, c: 0, d: 0.75, tx: 8, ty: 6)),
        ("quarter", .init(a: 0, b: 1, c: -1, d: 0, tx: 128, ty: 0)),
        ("shear", .init(a: 1.25, b: 0.25, c: 0.5, d: 0.75, tx: 8, ty: 4))
    ]

    private func device() throws -> GraphicsDeviceContext {
        let context = try makeGraphicsTestDeviceContext()
        if ProcessInfo.processInfo.environment["VUI_PRIMITIVE_FORCE_FLOAT_OUTPUT"] == "1" {
            return GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(context.device,
                features: context.device.features.subtracting([.float16Arithmetic, .float16InputOutput])))
        }
        return context
    }

    func testPrimitiveVerticesKeepClockwiseCornerInsetsAndAxisOrder() {
        let frame = CGRect(x: -5, y: 11, width: 30, height: 16)
        let viewport = CGRect(x: 5, y: -7, width: 61, height: 47)
        let matrix = CGAffineTransform(a: 1.25, b: -0.375, c: 0.625, d: 1.5, tx: 17, ty: -3)
        // Each corner inset advances a different number of source pixels.
        let corners: [(Float, Float, Float, Float)] = [
            (0, 0, -15 / 16, -8 / 16), (1, 0, 15 / 16, -8 / 16),
            (1, 1, 15 / 16, 8 / 16), (0, 1, -15 / 16, 8 / 16),
            (1 / 30, 1 / 16, -14 / 16, -7 / 16),
            (1 - 2 / 30, 2 / 16, 13 / 16, -6 / 16),
            (1 - 3 / 30, 1 - 3 / 16, 12 / 16, 5 / 16),
            (4 / 30, 1 - 4 / 16, -11 / 16, 4 / 16),
        ]
        for inner in [false, true] {
            var lowering = RBCoverage.Primitive.Lowering(
                frame: frame, drawBounds: RBBounds(RBRect(frame)),
                expandedWidth: 30, expandedHeight: 16, reciprocalHeight: 1 / 16,
                edges: .zero, cornerRadii: .zero, distanceScale: 0, strokeRadius: 0,
                kind: 7, mode: 0,
                innerInsets: inner ? SIMD4(1, 2, 3, 4) / 16 : .zero,
                mainIndices: inner ? [4, 0, 5, 1, 6, 2, 7, 3, 4, 0] : [1, 0, 2, 3],
                extraIndices: inner ? [5, 4, 6, 7] : [])
            for pixels in [false, true] {
                lowering.pixelTransform = pixels ? matrix : nil
                let draw = RBPrimitiveColorDraw(lowering: lowering, color: SIMD4(repeating: 1),
                                                transform: matrix, viewport: viewport)
                let sx: Float = pixels ? 2 / 61 : 1
                let sy: Float = pixels ? -2 / 47 : 1
                let x = pixels ? Float(-1).addingProduct(12.625, sx) : 17.625
                let y = pixels ? Float(1).addingProduct(22.375, sy) : 15.375
                XCTAssertEqual(draw.vertices.count, inner ? 8 : 4)
                XCTAssertEqual(draw.hasInnerMesh, inner)
                for (vertex, corner) in zip(draw.vertices, corners) {
                    let (u, v, localX, localY) = corner
                    let px = x.addingProduct(v, 10 * sx).addingProduct(u, 37.5 * sx)
                    let py = y.addingProduct(v, 24 * sy).addingProduct(u, -11.25 * sy)
                    XCTAssertEqual(vertex.position.0.bitPattern, px.bitPattern)
                    XCTAssertEqual(vertex.position.1.bitPattern, py.bitPattern)
                    XCTAssertEqual(vertex.texcoord.0.bitPattern, localX.bitPattern)
                    XCTAssertEqual(vertex.texcoord.1.bitPattern, localY.bitPattern)
                }
            }
        }
    }

    func testHardCapsuleCoordinatesUseTheSubmittedAxes() throws {
        let viewport = CGRect(x: 3, y: 5, width: 24, height: 32)
        // A reflected quarter turn. The unit-height axis spans twelve pixels.
        var points: [(Float, Float)] = [(0.5, 0.5), (0.5, -0.5), (-0.5, -0.5), (-0.5, 0.5)]
        func prepare() -> RBPrimitiveRaster.AxisCoverage? {
            RBPrimitiveRaster.axisCoverage(in: viewport, unitWidth: 2, position: { points[$0] })
        }
        let axis = try XCTUnwrap(prepare())
        XCTAssertEqual(MemoryLayout.size(ofValue: axis), 20)
        XCTAssertEqual(axis.centerX, 15)
        XCTAssertEqual(axis.centerY, 21)
        XCTAssertEqual(axis.scaleU, 0.125)
        XCTAssertEqual(axis.scaleV, -1.0 / 12)
        XCTAssertEqual(axis.swapped, 1)
        points[2].0 += 0.25
        XCTAssertNil(prepare())
        points = Array(repeating: (0, 0), count: 4)
        XCTAssertNil(prepare())
    }

    func testHorizontalCapsuleRowsIncludeThePerpendicularSpan() throws {
        let viewport = CGRect(x: 0, y: 0, width: 128, height: 128)
        func rows(_ width: Float, _ skew: Float = 0) -> RBCapsuleCoveragePlane? {
            let start = SIMD2<Float>(3.5, 3.5)
            let u = SIMD2(width, skew), v = SIMD2<Float>(0, 3)
            let clip = [start, start + u, start + u + v, start + v].map {
                ($0 - SIMD2(repeating: 64)) / SIMD2(64, -64)
            }
            return RBCapsuleCoveragePlane.prepare(clip, viewport: viewport)
        }
        // The two contact rows have the same geometric distance. Their
        // coordinates land on different sides of the strict threshold.
        let narrow = try XCTUnwrap(rows(11))
        let wide = try XCTUnwrap(rows(15))
        XCTAssertEqual(narrow.first, 0)
        XCTAssertEqual(wide.last, 31)
        XCTAssertEqual(Array(narrow.samples[4...5]), [0xbe2aaaa5, 0x3e2aaab1])
        XCTAssertEqual(Array(wide.samples[4...5]), [0xbe2aaaad, 0x3e2aaaa9])
        XCTAssertNil(rows(15, 1))
        XCTAssertNil(rows(0))
    }

    func testPrimitiveShaderVariantsRequireBothDeviceFeatures() throws {
        defer { RBDevice.purgeSharedDevices() }
        let base = try makeGraphicsTestDeviceContext()
        let required: GraphicsDeviceFeatures = [.float16Arithmetic, .float16InputOutput]
        let supported = base.device.features.intersection(required)
        var retained: [RenderDeviceResources] = []
        for features: GraphicsDeviceFeatures in [[], [.float16Arithmetic], [.float16InputOutput], required] {
            let device = GraphicsDeviceFeatureMask(base.device,
                features: base.device.features.subtracting(required).union(features))
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: .render))
            let deviceResources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
            // A mask can disable features, but cannot add missing stage I/O.
            let effective = supported.intersection(features)
            XCTAssertEqual(device.features.intersection(required), effective)
            let half = effective == required
            XCTAssertEqual(deviceResources.primitiveOutputUsesFloat16, half)
            XCTAssertTrue((deviceResources.device as AnyObject) === device)
            XCTAssertFalse(retained.contains { $0 === deviceResources })
            retained.append(deviceResources)
            let otherQueue = try XCTUnwrap(device.makeCommandQueue(flags: .render))
            XCTAssertTrue(deviceResources === RenderDeviceResources.sharedInstance(commandQueue: otherQueue))
            let deviceContext = GraphicsDeviceContext(device: device)
            XCTAssertTrue(RenderDeviceResources.cache(in: deviceContext))
            let cached = try XCTUnwrap(deviceContext.cachedDeviceResources["VUI.RenderDeviceResources"]
                as? RenderDeviceResources)
            XCTAssertTrue(cached.renderDevice === RBDevice.sharedDevice(device).rbDevice)
            XCTAssertFalse(cached === deviceResources)
            XCTAssertEqual(cached.primitiveOutputUsesFloat16, half)
            let outputs = device.loadedShaderOutputs
            func shaderName(_ base: String, halfArithmetic: Bool = false) -> String {
                let name = base + (halfArithmetic && half ? "_half" : "")
                let halfOutput = half && !halfArithmetic
                let matches = outputs.keys.filter { resource in
                    let components = resource.split(separator: ".")
                    return components.first == Substring(name) && components.last == "frag" &&
                        components.contains("16") == halfOutput
                }
                XCTAssertEqual(matches.count, 1, "Unique output variant for \(name)")
                return matches.first ?? ""
            }
            XCTAssertEqual(device.loadedShaderOutputs[shaderName("path_blend_color_task", halfArithmetic: true)], [.float4, .float4])
            XCTAssertNotNil(deviceResources.renderState(shader: .pathBlendColorTask,
                colorFormat: .rgba8Unorm, depthFormat: .invalid, blendState: .opaque,
                sampleCount: 1, hasPassAttachments: true))
            XCTAssertEqual(device.loadedShaderOutputs[shaderName("path_blend_gradient_task", halfArithmetic: true)], [.float4, .float4])
            XCTAssertNotNil(deviceResources.renderState(shader: .pathBlendGradientTask,
                colorFormat: .rgba8Unorm, depthFormat: .invalid, blendState: .opaque,
                sampleCount: 1, hasPassAttachments: true))
            XCTAssertEqual(device.loadedShaderOutputs[shaderName("path_blend_image_task", halfArithmetic: true)], [.float4, .float4])
            XCTAssertNotNil(deviceResources.renderState(shader: .pathBlendImageTask,
                colorFormat: .rgba8Unorm, depthFormat: .invalid, blendState: .opaque,
                sampleCount: 1, hasPassAttachments: true))
            XCTAssertEqual(device.loadedShaderOutputs[shaderName("task_blend_image", halfArithmetic: true)], [.float4])
            XCTAssertNotNil(deviceResources.renderState(shader: .taskBlendImage,
                colorFormat: .rgba8Unorm, depthFormat: .invalid, blendState: .opaque,
                sampleCount: 1, hasPassAttachments: true))
            XCTAssertEqual(device.loadedShaderOutputs[shaderName("primitive_blend_gradient_task", halfArithmetic: true)], [.float4])
            XCTAssertNotNil(deviceResources.renderState(shader: .primitiveBlendGradientTask,
                colorFormat: .rgba8Unorm, depthFormat: .invalid, blendState: .opaque,
                sampleCount: 1, hasPassAttachments: true))
            let colorShaders = ["pass_plane", "plane_color", "primitive_color", "primitive_color_hard",
                "primitive_color_hard_axis", "primitive_color_stroke", "primitive_color_inverse",
                "primitive_inverse_rect", "primitive_group",
                "primitive_linear_gradient", "primitive_radial_gradient",
                "primitive_radial2_gradient", "primitive_conic_gradient",
                "primitive_masked_color", "primitive_scalar_color",
                "primitive_scalar_color_hard", "primitive_masked_scalar_color",
                "primitive_color_layer", "primitive_color_hard_layer", "primitive_color_stroke_layer",
                "primitive_color_inverse_layer", "primitive_masked_color_layer"]
            let coverageShaders = ["primitive_coverage", "primitive_coverage_inverse",
                "primitive_coverage_depth", "primitive_coverage_inverse_depth"]
            let attachmentShaders = ["primitive_blend_color", "primitive_masked_blend_color",
                "primitive_blend_gradient_task"]
            var fixedFloatShaders = ["primitive_gradient_task.rte16.p16c.frag",
                                     "primitive_gradient_task_layer.rte16.p16c.frag"]
            let hasAttachmentInput = device.features.contains(.colorAttachmentInput)
            if hasAttachmentInput {
                fixedFloatShaders.append("primitive_masked_color_layer_clear_store.rte16.p16c.frag")
                fixedFloatShaders.append("primitive_color_source_over.rte16.p16c.frag")
                fixedFloatShaders.append("primitive_group_source_over.frag")
                fixedFloatShaders.append("primitive_gradient_task_source_over.rte16.p16c.frag")
                fixedFloatShaders.append("primitive_masked_color_source_over.rte16.p16c.frag")
            } else {
                XCTAssertNil(outputs["primitive_color_source_over.rte16.p16c.frag"])
                XCTAssertNil(outputs["primitive_masked_color_source_over.rte16.p16c.frag"])
            }
            if !half && hasAttachmentInput {
                fixedFloatShaders.append("pass_plane_source_over.frag")
                // Spill writes the composited color and resets the layer.
                XCTAssertEqual(outputs["layer_spill_source_over.frag"], [.float4, .float4])
                fixedFloatShaders.append("plane_color_clear_store.frag")
                fixedFloatShaders.append("primitive_image_source_over.rte16.frag")
                fixedFloatShaders.append("primitive_ellipse_layer.frag")
            } else {
                XCTAssertNil(outputs["pass_plane_source_over.frag"])
                XCTAssertNil(outputs["layer_spill_source_over.frag"])
            }
            // Framebuffer fetch requires matching Float input/output types,
            // independently of the blend's intermediate arithmetic precision.
            for name in attachmentShaders {
                XCTAssertEqual(outputs[shaderName(name, halfArithmetic: true)], [.float4], name)
            }
            for name in fixedFloatShaders {
                XCTAssertEqual(outputs[name], [.float4], name)
            }
            for name in colorShaders {
                XCTAssertEqual(outputs[shaderName(name)], [half ? .half4 : .float4], name)
            }
            // Coverage writes the two-channel mask attachment, including its
            // depth-output variants; color shaders keep four-channel outputs.
            for name in coverageShaders {
                XCTAssertEqual(outputs[shaderName(name)], [half ? .half2 : .float2], name)
            }
            XCTAssertEqual(device.loadedShaderOutputs["primitive_gradient.vert"], [.float2, .float2])
            // Image modules retain their own output precision contract.
            // Fragment interfaces are widened independently of Half arithmetic.
            XCTAssertEqual(device.loadedShaderOutputs["primitive_image.rte16.wout.frag"], [.float4])
            XCTAssertEqual(device.loadedShaderOutputs["primitive_image_blend.rte16.wout.frag"], [.float4])
            XCTAssertEqual(device.loadedShaderOutputs["primitive_image_line.frag"], [.float4])
            XCTAssertEqual(device.loadedShaderOutputs["primitive_image_line.vert"], [.float2, .float2])
            for shader: _Shader in [.planeColor, .primitiveColor, .primitiveColorHard,
                                   .primitiveColorHardAxis, .primitiveColorStroke,
                                   .primitiveColorInverse, .primitiveGroup, .primitiveLinearGradient,
                                   .primitiveRadialGradient, .primitiveRadial2Gradient,
                                   .primitiveConicGradient, .tiledImagePrimitive, .tiledImageCapsule] {
                XCTAssertNotNil(deviceResources.renderState(shader: shader, colorFormat: .rgba8Unorm,
                    depthFormat: .invalid, blendState: .premultipliedAlphaBlend, sampleCount: 1))
            }
        }
        // Keeping every instance alive makes cross-device cache reuse observable.
        XCTAssertEqual(retained.count, 4)
    }

    func testInverseShadowLoweringPreservesClipAndCoverageInputs() throws {
        let rect = CGRect(x: 4, y: 4, width: 8, height: 8)
        var source = try XCTUnwrap(FilledPrimitive(path: Path(rect), color: .init(red: 1, green: 1, blue: 1)))
        source.isAntialiased = false
        for offset: CGFloat in [-5, -3, 3, 5] {
            for radius: Float in [0, 1] {
                let shadow = try XCTUnwrap(source.shadow(radius: radius,
                    color: .init(red: 0, green: 0, blue: 1), itemTransform: .identity,
                    styleTransform: .identity, offset: CGPoint(x: offset, y: 0), inverted: true))
                XCTAssertTrue(shadow.primitive.inverted)
                XCTAssertEqual(shadow.transform.tx, offset)
                let lowered = try XCTUnwrap(shadow.primitive.lowering(pixelTransform: shadow.transform,
                    clipBounds: rect, mayDiscardAlpha: false))
                let large = abs(offset) == 5
                XCTAssertEqual(lowered.frame, large
                    ? CGRect(x: -9, y: -9, width: 34, height: 34)
                    : CGRect(x: -7, y: -7, width: 30, height: 30))
                XCTAssertEqual(lowered.kind, radius == 0 ? 2 : 3)
                XCTAssertEqual(lowered.mode, radius == 0 ? 1 : 2)
                let edge: Float = radius == 0
                    ? (large ? 0.11764705926179886 : 0.13333332538604736)
                    : (large ? 0.06470588594675064 : 0.07333333045244217)
                XCTAssertEqual(lowered.edges, SIMD2(repeating: edge))
                XCTAssertEqual(lowered.distanceScale, radius == 0 ? 0 : large ? 5.765625 : 5.0859375)
            }
        }
    }

    private func recording() -> GraphicsContext {
        GraphicsContext(recording: RBDisplayList(viewport: CGRect(origin: .zero, size: size)),
            environment: EnvironmentValues(), inputs: .init(sceneResources: SceneResources(),
                viewport: CGRect(origin: .zero, size: size), contentScaleFactor: 1, resourceCommandQueue: nil))
    }

    private func render(_ device: GraphicsDeviceContext, scale: CGFloat,
                        draw: (inout GraphicsContext) throws -> Void) throws -> [UInt8] {
        let resolution = size * scale
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: resolution), contentOffset: .zero,
            contentScaleFactor: scale, resolution: resolution, commandBuffer: commands))
        context.clear(with: .clear)
        try draw(&context)
        let done = expectation(description: "primitive readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let data = try XCTUnwrap(device.makeCPUAccessible(texture: context.backdrop))
        return Array(UnsafeRawBufferPointer(start: try XCTUnwrap(data.contents()),
            count: Int(resolution.width * resolution.height) * 4))
    }

    private func path(_ name: String) -> Path {
        let rect = CGRect(x: 32, y: 24, width: 48, height: 24)
        switch name {
        case "small": return Path(CGRect(x: 32, y: 24, width: 8, height: 6))
        case "circular": return Path(roundedRect: rect, cornerRadius: 4, style: .circular)
        case "circle": return Path(ellipseIn: CGRect(x: 32, y: 24, width: 24, height: 24))
        default: return Path(rect)
        }
    }

    private func draw(_ context: inout GraphicsContext, basis: CGAffineTransform, order: String,
                      shape: String, radius: CGFloat) {
        context.opacity = 0.75
        if order != "item" { context.concatenate(basis) }
        context.addFilter(.shadow(color: .black.opacity(0.5), radius: radius, x: 3, y: 2))
        if order == "item" { context.concatenate(basis) }
        if order == "style" { context.concatenate(basis.inverted()) }
        context.fill(path(shape), with: .color(.sRGB, red: 1,
            green: 0.2196044921875, blue: 0.2353515625, opacity: 0.6))
    }

    func testPrimitiveRadiusSmallShapeAlphaAndRejectedGeometry() throws {
        let rectangle = try XCTUnwrap(FilledPrimitive(path: path("rect"), color: .init(
            colorSpace: .sRGB, red: 1, green: 0, blue: 0, opacity: 0.6)))
        let black = Color.black.opacity(0.5).resolve(in: .init())
        let large = try XCTUnwrap(rectangle.shadow(radius: 12, color: black,
            itemTransform: .identity, styleTransform: .identity, offset: .zero))
        XCTAssertEqual(large.primitive.cornerRadii.x, 12)
        XCTAssertEqual(large.primitive.color.w, 0.25732421875)
        let shear = bases[3].1
        for (item, style, radius) in [(shear, CGAffineTransform.identity, Float(2.6299822330474854)),
                                     (.identity, shear, Float(2.176142692565918))] {
            let shadow = try XCTUnwrap(rectangle.shadow(radius: 2, color: black,
                itemTransform: item, styleTransform: style, offset: CGPoint(x: 3, y: 2)))
            XCTAssertEqual(shadow.primitive.blurRadius, radius, accuracy: 0.000001)
            XCTAssertEqual(shadow.transform.tx - item.tx, style.a * 3 + style.c * 2)
            XCTAssertEqual(shadow.transform.ty - item.ty, style.b * 3 + style.d * 2)
        }
        let ellipse = try XCTUnwrap(FilledPrimitive(path: Path(ellipseIn: CGRect(x: 0, y: 0, width: 48, height: 24)), color: black))
        XCTAssertEqual(ellipse.aspect, 2)
        XCTAssertEqual(ellipse.kind, 5)
        XCTAssertNil(ellipse.shadow(radius: 2, color: black,
            itemTransform: .identity, styleTransform: .identity, offset: .zero))
        var context = recording()
        context.addFilter(.shadow(radius: 0))
        XCTAssertNil(context.analyticShadowPrimitive(path("rect"), shading: .color(.red), style: FillStyle()))
    }

    func testContinuousCornerAdmissionPreservesShadowRadiusModel() throws {
        let black = Color.black.opacity(0.5).resolve(in: .init())
        let primitive = try XCTUnwrap(FilledPrimitive(path: Path(roundedRect:
            CGRect(x: 56, y: 52, width: 144, height: 80), cornerRadius: 30,
            style: .continuous), color: black))
        XCTAssertEqual(primitive.kind, 4)
        XCTAssertEqual(primitive.cornerRadii.x.bitPattern, 0x42190000)
        let shadow = try XCTUnwrap(primitive.shadow(radius: 8, color: black,
            itemTransform: .identity, styleTransform: .identity, offset: CGPoint(x: 3, y: 2)))
        XCTAssertEqual(shadow.primitive.kind, 4)
        XCTAssertEqual(shadow.primitive.cornerRadii.x.bitPattern, 0x4229b67a)
        let lowering = try XCTUnwrap(shadow.primitive.lowering(pixelTransform: .identity))
        XCTAssertEqual(lowering.kind, 10)
        XCTAssertEqual([lowering.cornerRadii.x.bitPattern, lowering.cornerRadii.y.bitPattern,
                        lowering.cornerRadii.z.bitPattern, lowering.cornerRadii.w.bitPattern],
                       [0x3eab51a4, 0x3e865e26, 0x3f1e2b3e, 0])
        XCTAssertEqual(lowering.innerInsets.x.bitPattern, 0x3eef2655)
        XCTAssertEqual(lowering.mainIndices, [4, 0, 5, 1, 6, 2, 7, 3, 4, 0])
        XCTAssertEqual(lowering.extraIndices, [5, 4, 6, 7])

        let small = try XCTUnwrap(FilledPrimitive(path: Path(roundedRect:
            CGRect(x: 32, y: 24, width: 48, height: 24), cornerRadius: 4,
            style: .continuous), color: black).flatMap {
                $0.shadow(radius: 12, color: black, itemTransform: .identity,
                          styleTransform: .identity, offset: CGPoint(x: 3, y: 2))?.primitive
            }?.lowering(pixelTransform: .identity))
        XCTAssertEqual(small.kind, 10)
        XCTAssertEqual([small.cornerRadii.x.bitPattern, small.cornerRadii.y.bitPattern,
                        small.cornerRadii.z.bitPattern, small.cornerRadii.w.bitPattern],
                       [0x3e281a5e, 0x3e03d872, 0x3f800000, 0])
        XCTAssertEqual(small.innerInsets.x, 0)
        XCTAssertEqual(small.mainIndices, [1, 0, 2, 3])
        XCTAssertTrue(small.extraIndices.isEmpty)

        let square = try XCTUnwrap(FilledPrimitive(path: Path(roundedRect:
            CGRect(x: 80, y: 48, width: 96, height: 96), cornerRadius: 36,
            style: .continuous), color: black).flatMap {
                $0.shadow(radius: 9, color: black, itemTransform: .identity,
                          styleTransform: .identity, offset: CGPoint(x: 3, y: 2))?.primitive
            }?.lowering(pixelTransform: .identity))
        XCTAssertEqual(square.kind, 10)
        XCTAssertEqual([square.cornerRadii.x.bitPattern, square.cornerRadii.y.bitPattern,
                        square.cornerRadii.z.bitPattern, square.cornerRadii.w.bitPattern],
                       [0x3eada817, 0x3e883385, 0x3f177483, 0x3f177483])
        XCTAssertEqual(square.innerInsets.x.bitPattern, 0x3ee7a660)
        XCTAssertEqual(square.mainIndices, [4, 0, 5, 1, 6, 2, 7, 3, 4, 0])
        XCTAssertEqual(square.extraIndices, [5, 4, 6, 7])

        let capped = try XCTUnwrap(FilledPrimitive(path: Path(roundedRect:
            CGRect(x: 64, y: 56, width: 128, height: 72), cornerRadius: 16,
            style: .continuous), color: black).flatMap {
                $0.shadow(radius: 30, color: black, itemTransform: .identity,
                          styleTransform: .identity, offset: CGPoint(x: 3, y: 2))?.primitive
            }?.lowering(pixelTransform: .identity))
        XCTAssertEqual(capped.kind, 10)
        XCTAssertEqual([capped.cornerRadii.x.bitPattern, capped.cornerRadii.y.bitPattern,
                        capped.cornerRadii.z.bitPattern, capped.cornerRadii.w.bitPattern],
                       [0x3e4238b2, 0x3e1854a0, 0x3f800000, 0])
        XCTAssertEqual(capped.innerInsets.x, 0)
        XCTAssertEqual(capped.mainIndices, [1, 0, 2, 3])
        XCTAssertTrue(capped.extraIndices.isEmpty)
    }

    func testUnevenCornerAdmissionPreservesPerCornerRadiusLanes() throws {
        let black = Color.black.opacity(0.5).resolve(in: .init())
        let controls: [(CGRect, RectangleCornerRadii, RoundedCornerStyle, Float, UInt32,
                        [UInt32], [UInt32], [UInt32], Bool)] = [
            (CGRect(x: 32, y: 24, width: 48, height: 24),
             .init(topLeading: 1, bottomLeading: 3, bottomTrailing: 5, topTrailing: 7),
             .circular, 2, 6,
             [0x406f1fac, 0x40fbe310, 0x40c5284b, 0x4095f4f0],
             [0x3dcdb2a4, 0x3e58ad4c, 0x3e299906, 0x3e00febd],
             [0, 0, 0, 0], false),
            (CGRect(x: 32, y: 56, width: 48, height: 24),
             .init(topLeading: 1, bottomLeading: 3, bottomTrailing: 5, topTrailing: 7),
             .continuous, 2, 7,
             [0x409870fd, 0x412093f5, 0x40fb602d, 0x40bf31e6],
             [0x3e0321e1, 0x3e8a21ae, 0x3e583cb5, 0x3e2477ff],
             [0, 0, 0, 0], false),
            (CGRect(x: 56, y: 36, width: 144, height: 80),
             .init(topLeading: 2, bottomLeading: 4, bottomTrailing: 6, topTrailing: 8),
             .circular, 8, 6,
             [0x41689c92, 0x4183c8b8, 0x41799999, 0x416f1fac],
             [0x3dead01e, 0x3e0507fe, 0x3dfbf64e, 0x3df162ff],
             [0x3ece2a56, 0x3ed0741d, 0x3ecf6bcd, 0x3ecea590], true),
            (CGRect(x: 56, y: 52, width: 144, height: 80),
             .init(topLeading: 2, bottomLeading: 4, bottomTrailing: 6, topTrailing: 8),
             .continuous, 8, 7,
             [0x41944a36, 0x41a80652, 0x419f1eb8, 0x419870fd],
             [0x3e15b179, 0x3e299d65, 0x3e20a038, 0x3e19e24f],
             [0x3ed2e4c7, 0x3ed5cfa5, 0x3ed47ea6, 0x3ed381e4], true),
        ]
        for (rect, radii, style, shadowRadius, kind, expectedRaw, expectedRadii,
             expectedInsets, inner) in controls {
            let path = UnevenRoundedRectangle(cornerRadii: radii, style: style).path(in: rect)
            let primitive = try XCTUnwrap(FilledPrimitive(path: path, color: black))
            let shadow = try XCTUnwrap(primitive.shadow(radius: shadowRadius, color: black,
                itemTransform: .identity, styleTransform: .identity, offset: CGPoint(x: 3, y: 2)))
            XCTAssertEqual([
                shadow.primitive.cornerRadii.x.bitPattern, shadow.primitive.cornerRadii.y.bitPattern,
                shadow.primitive.cornerRadii.z.bitPattern, shadow.primitive.cornerRadii.w.bitPattern,
            ], expectedRaw)
            let lowering = try XCTUnwrap(shadow.primitive.lowering(pixelTransform: .identity))
            XCTAssertEqual(lowering.kind, kind)
            XCTAssertEqual([lowering.cornerRadii.x.bitPattern, lowering.cornerRadii.y.bitPattern,
                            lowering.cornerRadii.z.bitPattern, lowering.cornerRadii.w.bitPattern],
                           expectedRadii)
            XCTAssertEqual([
                lowering.innerInsets.x.bitPattern, lowering.innerInsets.y.bitPattern,
                lowering.innerInsets.z.bitPattern, lowering.innerInsets.w.bitPattern,
            ], expectedInsets)
            XCTAssertEqual(lowering.mainIndices,
                           inner ? [4, 0, 5, 1, 6, 2, 7, 3, 4, 0] : [1, 0, 2, 3])
            XCTAssertEqual(lowering.extraIndices, inner ? [5, 4, 6, 7] : [])
        }
    }

    func testUnevenCornerMetalReadbacksPreservePublicControls() throws {
        let device = try device()
        let output = ProcessInfo.processInfo.environment["VUI_PRIMITIVE_UNEVEN"].map {
            URL(fileURLWithPath: $0)
        }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
        let small = RectangleCornerRadii(
            topLeading: 1, bottomLeading: 3,
            bottomTrailing: 5, topTrailing: 7)
        let large = RectangleCornerRadii(
            topLeading: 2, bottomLeading: 4,
            bottomTrailing: 6, topTrailing: 8)
        let controls: [(String, CGRect, RectangleCornerRadii, RoundedCornerStyle, CGFloat)] = [
            ("small-circular", CGRect(x: 32, y: 24, width: 48, height: 24),
             small, .circular, 2),
            ("small-continuous", CGRect(x: 32, y: 56, width: 48, height: 24),
             small, .continuous, 2),
            ("large-circular", CGRect(x: 56, y: 36, width: 144, height: 80),
             large, .circular, 8),
            ("large-continuous", CGRect(x: 56, y: 52, width: 144, height: 80),
             large, .continuous, 8),
        ]
        for (name, rect, radii, style, shadowRadius) in controls {
            let draw = { (context: inout GraphicsContext) in
                context.addFilter(.shadow(color: .black.opacity(0.5), radius: shadowRadius,
                                          x: 3, y: 2, options: .shadowOnly))
                context.fill(UnevenRoundedRectangle(cornerRadii: radii, style: style).path(in: rect),
                             with: .color(.red.opacity(0.6)))
            }
            var recording = recording()
            draw(&recording)
            let contents = try XCTUnwrap(recording.recording).moveContents()
            for density: CGFloat in [1, 2] {
                let live = try render(device, scale: density, draw: draw)
                let replay = try render(device, scale: density) { contents.draw(in: $0) }
                XCTAssertEqual(live, replay, "\(name)-\(density)")
                XCTAssertTrue(stride(from: 3, to: live.count, by: 4).contains { live[$0] > 0 })
                XCTAssertTrue(stride(from: 0, to: live.count, by: 4).allSatisfy {
                    live[$0] == 0 && live[$0 + 1] == 0 && live[$0 + 2] == 0
                })
                if let output {
                    try Data(live).write(to: output.appendingPathComponent("\(name)-\(Int(density)).rgba"))
                }
            }
        }
    }

    func testContinuousCornerMetalReadbacksPreservePublicControls() throws {
        let device = try device()
        let output = ProcessInfo.processInfo.environment["VUI_PRIMITIVE_CONTINUOUS"].map {
            URL(fileURLWithPath: $0)
        }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
        let controls: [(String, CGRect, CGFloat, CGFloat)] = [
            ("small-capped", CGRect(x: 32, y: 24, width: 48, height: 24), 4, 12),
            ("wide-mixed", CGRect(x: 56, y: 52, width: 144, height: 80), 30, 8),
            ("square-mixed", CGRect(x: 80, y: 48, width: 96, height: 96), 36, 9),
            ("wide-capped", CGRect(x: 64, y: 56, width: 128, height: 72), 16, 30),
        ]
        for (name, rect, cornerRadius, shadowRadius) in controls {
            let draw = { (context: inout GraphicsContext) in
                context.addFilter(.shadow(color: .black.opacity(0.5), radius: shadowRadius,
                                          x: 3, y: 2, options: .shadowOnly))
                context.fill(Path(roundedRect: rect, cornerRadius: cornerRadius, style: .continuous),
                             with: .color(.red.opacity(0.6)))
            }
            var recording = recording()
            draw(&recording)
            let contents = try XCTUnwrap(recording.recording).moveContents()
            for density: CGFloat in [1, 2] {
                let live = try render(device, scale: density, draw: draw)
                let replay = try render(device, scale: density) { contents.draw(in: $0) }
                XCTAssertEqual(live, replay, "\(name)-\(density)")
                XCTAssertTrue(stride(from: 3, to: live.count, by: 4).contains { live[$0] > 0 })
                XCTAssertTrue(stride(from: 0, to: live.count, by: 4).allSatisfy {
                    live[$0] == 0 && live[$0 + 1] == 0 && live[$0 + 2] == 0
                })
                if let output {
                    try Data(live).write(to: output.appendingPathComponent("\(name)-\(Int(density)).rgba"))
                }
            }
        }
    }

    func testPrimitiveMetalReplayPreservesCapturedCoordinatesAndDensity() throws {
        let device = try device()
        let output = ProcessInfo.processInfo.environment["VUI_PRIMITIVE_CAPTURE"].map { URL(fileURLWithPath: $0) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
        for (name, basis) in bases {
            for order in ["both", "item", "style"] {
                for shape in ["rect", "small", "circular", "circle"] {
                    for radius: CGFloat in [0, 2, 12] {
                        var source = recording()
                        draw(&source, basis: basis, order: order, shape: shape, radius: radius)
                        let contents = try XCTUnwrap(source.recording).moveContents()
                        let originalStyle = try XCTUnwrap(contents.items.first?.state.style)
                        let originalTransform = originalStyle.transform
                        for density: CGFloat in [1, 2] {
                            let label = "\(name)-\(order)-\(shape)-\(Int(radius))-\(Int(density))"
                            let pixels = try render(device, scale: density) { contents.draw(in: $0) }
                            let direct = try render(device, scale: density) {
                                draw(&$0, basis: basis, order: order, shape: shape, radius: radius)
                            }
                            XCTAssertTrue(pixels == direct, label)
                            XCTAssertTrue(stride(from: 3, to: pixels.count, by: 4).contains { pixels[$0] > 0 }, label)
                            if name == "shear" && order == "both" && shape == "rect" && radius > 0 {
                                let (x, y) = density == 1 ? (120, 41) : (240, 83)
                                XCTAssertEqual(pixels[(y * Int(size.width * density) + x) * 4], 0,
                                               "The source fringe must not extend beyond its mesh: \(label)")
                            }
                            XCTAssertEqual(originalStyle.transform, originalTransform)
                            if let output { try Data(pixels).write(to: output.appendingPathComponent(label + ".rgba")) }
                        }
                    }
                }
            }
        }
    }

    @MainActor
    func testPrimitiveCircleNormalizationPreservesShadowAlpha() async throws {
        try await withGraphicsTestDeviceContext { device in
            if ProcessInfo.processInfo.environment["VUI_PRIMITIVE_FORCE_FLOAT_OUTPUT"] == "1" {
                throw XCTSkip("Exact shadow alpha requires typed half output")
            }
            guard device.device.features.isSuperset(of: [.float16Arithmetic, .float16InputOutput]) else {
                throw XCTSkip("Exact shadow alpha requires typed half output")
            }
            var recorded = recording()
            draw(&recorded, basis: bases[3].1, order: "style", shape: "circle", radius: 12)
            let contents = try XCTUnwrap(recorded.recording).moveContents()
            let live = try render(device, scale: 2) {
                draw(&$0, basis: bases[3].1, order: "style", shape: "circle", radius: 12)
            }
            let replayed = try render(device, scale: 2) { contents.draw(in: $0) }
            XCTAssertEqual(live, replayed)
            for (x, y) in [(163, 61), (163, 91)] {
                let offset = (y * 512 + x) * 4
                XCTAssertEqual(Array(live[offset..<offset + 4]), [0, 0, 0, 2], "Shadow at (\(x), \(y))")
            }
        }
    }

    func testPrimitiveReciprocalPreservesRoundingAndRange() throws {
        let cases: [(UInt32, UInt32)] = [
            (0, 0x7f800000), (0x00000001, 0xff800000), (0x001fffff, 0xff800000),
            (0x00200000, 0x7f800000), (0x00200001, 0x7f7ffff8), (0x003fffff, 0x7f000002),
            (0x00400000, 0x7f000000), (0x007fffff, 0x7e800001), (0x00800000, 0x7e800000),
            (0x3f800000, 0x3f800000), (0x42c63c9e, 0x3c254c19), (0x7e7fffff, 0x00800000),
            (0x7e800000, 0x00800000), (0x7e800001, 0x007fffff), (0x7f000000, 0x00400000),
            (0x7f7fffff, 0x00200000), (0x7f800000, 0)
        ]
        for (input, expected) in cases {
            XCTAssertEqual(FilledPrimitive.reciprocalHeight(Float(bitPattern: input)).bitPattern,
                           expected, "Input \(String(input, radix: 16))")
        }
        let height = Float(bitPattern: 0x42c63c9e)
        let reciprocal = FilledPrimitive.reciprocalHeight(height)
        XCTAssertEqual((height * reciprocal).bitPattern, 0x3f7ffffe)
        XCTAssertEqual((12 * reciprocal).bitPattern, 0x3df7f226)
        if let path = ProcessInfo.processInfo.environment["VUI_PRIMITIVE_RECIPROCALS"] {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            XCTAssertFalse(data.isEmpty)
            XCTAssertEqual(data.count % 28, 0)
            data.withUnsafeBytes { bytes in
                for offset in stride(from: 0, to: bytes.count, by: 28) {
                    let input = bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian
                    let expected = bytes.loadUnaligned(fromByteOffset: offset + 20, as: UInt32.self).littleEndian
                    XCTAssertEqual(FilledPrimitive.reciprocalHeight(Float(bitPattern: input)).bitPattern,
                                   expected, "Input \(String(input, radix: 16))")
                }
            }
        }
    }

    func testPrimitiveMetalIsolatesCoverageAndGroupOpacity() throws {
        let device = try device()
        let output = ProcessInfo.processInfo.environment["VUI_PRIMITIVE_ISOLATION"].map { URL(fileURLWithPath: $0) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
        let color = Color(.sRGB, red: 1, green: 0.2196044921875, blue: 0.2353515625, opacity: 0.6)
        for (name, basis) in bases where name == "identity" || name == "shear" {
            for shape in ["rect", "small", "circular", "circle"] {
                for radius: CGFloat in [0, 2, 12] {
                    for opacity in [1.0, 0.75] {
                        for density: CGFloat in [1, 2] {
                            var stages: [String: [UInt8]] = [:]
                            for role in ["source", "shadow", "composite"] {
                                let label = "\(name)-\(shape)-\(Int(radius))-\(Int(opacity * 100))-\(role)-\(Int(density))"
                                let pixels = try render(device, scale: density) { context in
                                    context.opacity = opacity
                                    context.concatenate(basis)
                                    if role != "source" {
                                        context.addFilter(.shadow(color: .black.opacity(0.5), radius: radius,
                                            x: 3, y: 2, options: role == "shadow" ? .shadowOnly : []))
                                    }
                                    // Exercise the encoder directly to isolate the source and the
                                    // still-gated zero-radius branch without widening public dispatch.
                                    let primitive = try XCTUnwrap(FilledPrimitive(path: path(shape), color: color.resolve(in: .init())))
                                    if let group = GraphicsContext.PrimitiveShadowGroup(source: primitive, context: context) {
                                        group.draw(in: context)
                                    } else {
                                        let pass = try XCTUnwrap(context.beginRenderPass(enableStencil: false, enableMSAA: false))
                                        XCTAssertTrue(context.encodePrimitive(renderPass: pass, primitive: primitive,
                                                                              transform: context.transform).succeeded)
                                        pass.end()
                                        context.drawSource(primitive: primitive)
                                    }
                                }
                                stages[role] = pixels
                                XCTAssertTrue(stride(from: 3, to: pixels.count, by: 4).contains { pixels[$0] > 0 }, label)
                                if role == "shadow" {
                                    XCTAssertTrue(stride(from: 0, to: pixels.count, by: 4).allSatisfy {
                                        pixels[$0] == 0 && pixels[$0 + 1] == 0 && pixels[$0 + 2] == 0
                                    }, label)
                                }
                                if name == "shear" && shape == "rect" && role == "source" {
                                    let points = density == 1 ? [(120, 41), (71, 48)] : [(240, 83), (143, 96)]
                                    for (x, y) in points {
                                        XCTAssertEqual(pixels[(y * Int(size.width * density) + x) * 4 + 3], 0,
                                                       "The primitive mesh must not extend its diagonal fringe: \(label)")
                                    }
                                }
                                if radius == 0 && opacity == 0.75 && shape == "rect" && role == "composite" {
                                    let point: (Int, Int)? = name == "shear" && density == 1 ? (59, 29)
                                        : name == "identity" && density == 2 ? (166, 51) : nil
                                    if let (x, y) = point {
                                        let offset = (y * Int(size.width * density) + x) * 4
                                        XCTAssertEqual(Array(pixels[offset..<offset + 4]), [0, 0, 0, 0],
                                            "Group bounds must exclude the outer mesh fringe: \(label)")
                                    }
                                }
                                if let output { try Data(pixels).write(to: output.appendingPathComponent(label + ".rgba")) }
                            }
                            if opacity == 1 {
                                let source = stages["source"]!, shadow = stages["shadow"]!, composite = stages["composite"]!
                                XCTAssertTrue(stride(from: 3, to: source.count, by: 4).allSatisfy {
                                    composite[$0] >= max(source[$0], shadow[$0])
                                }, "Composition must retain both isolated layers at full opacity")
                            }
                        }
                    }
                }
            }
        }
    }

    func testPrimitivePreservesFractionalRectangleCornerCoverage() throws {
        let device = try device()
        let output = ProcessInfo.processInfo.environment["VUI_PRIMITIVE_PLANE_EDGES"].map { URL(fileURLWithPath: $0) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
        let color = Color(.sRGB, red: 0, green: 1, blue: 0, opacity: 0.625).resolve(in: .init())
        for (name, offset) in [("below-integral-source", CGFloat(-0.004)),
                               ("near-integral-source", CGFloat(0.004))] {
            for density: CGFloat in [1, 2] {
                let primitive = try XCTUnwrap(FilledPrimitive(path:
                    Path(CGRect(x: 80 + offset, y: 40, width: 144, height: 120)), color: color))
                let pixels = try render(device, scale: density) { context in
                    let pass = try XCTUnwrap(context.beginRenderPass(enableStencil: false, enableMSAA: false))
                    XCTAssertTrue(context.encodePrimitive(renderPass: pass, primitive: primitive,
                                                          transform: .identity).succeeded)
                    pass.end()
                    context.drawSource(primitive: primitive)
                }
                let width = Int(size.width * density)
                let corners: [UInt8] = name.hasPrefix("below") ? [25, 24]
                    : density == 1 ? [0, 0] : [24, 25]
                for y in [Int(40 * density) - 1, Int(160 * density)] {
                    for (x, alpha) in zip([Int(80 * density) - 1, Int(224 * density)], corners) {
                        let index = (y * width + x) * 4
                        XCTAssertEqual(Array(pixels[index..<index + 4]), [0, alpha, 0, alpha],
                            "Fractional rectangle corner: \(name), density \(density), (\(x), \(y))")
                    }
                }
                if let output {
                    try Data(pixels).write(to: output.appendingPathComponent("\(name)-\(Int(density)).rgba"))
                }
            }
        }
    }

    func testPrimitiveGroupsPreserveBackdropAndSiblingLifetime() throws {
        let device = try device()
        let output = ProcessInfo.processInfo.environment["VUI_PRIMITIVE_GROUPS"].map { URL(fileURLWithPath: $0) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
        let color = Color(.sRGB, red: 1, green: 0.2196044921875, blue: 0.2353515625, opacity: 0.6)
        for (name, basis) in bases where name == "identity" || name == "shear" {
            let controls: [(String, Double)] = [0.25, 0.5, 0.75, 0.999, 0.9999, 1].flatMap {
                [("single", $0), ("backdrop", $0)]
            } + [("siblings", 0.75)]
            for (kind, opacity) in controls {
                let draw = { (root: inout GraphicsContext) in
                    if kind != "single" {
                        root.fill(Path(CGRect(origin: .zero, size: self.size)),
                            with: .color(.sRGB, red: 0.25, green: 0.5, blue: 1, opacity: 0.5))
                    }
                    var first = root
                    first.opacity = opacity
                    first.concatenate(basis)
                    first.addFilter(.shadow(color: .black.opacity(0.5), radius: 2, x: 3, y: 2))
                    first.fill(self.path("rect"), with: .color(color))
                    if kind == "siblings" {
                        var second = root
                        second.translateBy(x: 20, y: 12)
                        second.opacity = 0.5
                        second.concatenate(basis)
                        second.addFilter(.shadow(color: .black.opacity(0.5), radius: 12, x: 3, y: 2))
                        second.fill(self.path("circle"), with: .color(color))
                        root.fill(Path(CGRect(x: 80, y: 40, width: 144, height: 120)),
                            with: .color(.sRGB, red: 0, green: 1, blue: 0, opacity: 0.625))
                    }
                }
                var source = recording()
                draw(&source)
                let contents = try XCTUnwrap(source.recording).moveContents()
                for density: CGFloat in [1, 2] {
                    let label = "\(name)-\(kind)-\(Int((opacity * 10000).rounded()))-\(Int(density))"
                    var scratch: Texture?
                    let pixels = try render(device, scale: density) {
                        // An expanded filter input can leave the parent source
                        // unused. Initialize it instead of reading undefined
                        // texture contents as if the local group had run there.
                        let initial = try XCTUnwrap($0.beginRenderPass(enableStencil: false))
                        initial.end()
                        draw(&$0)
                        scratch = $0.sourceTexture
                    }
                    let replay = try render(device, scale: density) { contents.draw(in: $0) }
                    XCTAssertTrue(pixels == replay, label)
                    if kind == "single" && Float16(opacity) < 1 {
                        let buffer = try XCTUnwrap(device.makeCPUAccessible(texture: try XCTUnwrap(scratch)))
                        let bytes = UnsafeRawBufferPointer(start: try XCTUnwrap(buffer.contents()),
                            count: Int(size.width * size.height * density * density) * 4)
                        XCTAssertTrue(bytes.allSatisfy { $0 == 0 }, "Completed group must release cleared scratch: \(label)")
                    }
                    let width = Int(size.width * density)
                    let untouched = (Int(180 * density) * width + Int(240 * density)) * 4
                    XCTAssertEqual(Array(pixels[untouched..<untouched + 4]),
                        kind == "single" ? [0, 0, 0, 0] : [32, 64, 128, 128], label)
                    if kind == "siblings" {
                        let after = (Int(150 * density) * width + Int(210 * density)) * 4
                        XCTAssertEqual(Array(pixels[after..<after + 4]), [12, 183, 48, 207], label)
                    }
                    if name == "identity" && kind == "single" && opacity == 0.75 && density == 1 {
                        XCTAssertEqual(pixels[(22 * width + 36) * 4 + 3], 1,
                            "Group opacity must be applied after child accumulation")
                    }
                    if let output { try Data(pixels).write(to: output.appendingPathComponent(label + ".rgba")) }
                }
            }
        }
    }

    func testPrimitiveShadowGroupClearsItsOwnSourceTarget() throws {
        let device = try device()
        let color = Color(.sRGB, red: 1, green: 0.2196044921875,
                          blue: 0.2353515625, opacity: 0.6)
        for (name, basis) in bases where name == "identity" || name == "shear" {
            for opacity in [0.25, 0.5, 0.75, 0.999] {
                for density: CGFloat in [1, 2] {
                    var scratch: Texture?
                    let pixels = try render(device, scale: density) { context in
                        context.opacity = opacity
                        context.concatenate(basis)
                        context.addFilter(.shadow(color: .black.opacity(0.5), radius: 2, x: 3, y: 2))
                        let primitive = try XCTUnwrap(context.analyticShadowPrimitive(
                            self.path("rect"), shading: .color(color), style: FillStyle()))
                        let group = try XCTUnwrap(GraphicsContext.PrimitiveShadowGroup(
                            source: primitive, context: context))
                        XCTAssertNotNil(group.scissor)
                        group.draw(in: context)
                        scratch = context.sourceTexture
                    }
                    XCTAssertTrue(pixels.contains { $0 != 0 }, "The isolated group must render its source")
                    let buffer = try XCTUnwrap(device.makeCPUAccessible(texture: try XCTUnwrap(scratch)))
                    let bytes = UnsafeRawBufferPointer(start: try XCTUnwrap(buffer.contents()),
                        count: Int(size.width * size.height * density * density) * 4)
                    XCTAssertTrue(bytes.allSatisfy { $0 == 0 }, "The actual group must clear its source target")
                }
            }
        }
    }

    func testPrimitiveSiblingStagesPreserveUnaffectedPixels() throws {
        let output = ProcessInfo.processInfo.environment["VUI_PRIMITIVE_SIBLING_STAGES"].map { URL(fileURLWithPath: $0) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
        let device = try device()
        let color = Color(.sRGB, red: 1, green: 0.2196044921875, blue: 0.2353515625, opacity: 0.6)
        for (name, basis) in bases where name == "identity" || name == "shear" {
            for density: CGFloat in [1, 2] {
                var stages: [String: [UInt8]] = [:]
                for stage in ["prefix-first", "prefix-second", "shared", "overlay"] {
                    var sourceTexture: Texture?
                    let pixels = try render(device, scale: density) { root in
                        let scratch = try XCTUnwrap(root.beginRenderPass(enableStencil: false))
                        scratch.end()
                        if stage != "overlay" {
                            root.fill(Path(CGRect(origin: .zero, size: self.size)),
                                with: .color(.sRGB, red: 0.25, green: 0.5, blue: 1, opacity: 0.5))
                            var first = root
                            first.opacity = 0.75
                            first.concatenate(basis)
                            first.addFilter(.shadow(color: .black.opacity(0.5), radius: 2, x: 3, y: 2))
                            first.fill(self.path("rect"), with: .color(color))
                            if stage != "prefix-first" {
                                var second = root
                                second.translateBy(x: 20, y: 12)
                                second.opacity = 0.5
                                second.concatenate(basis)
                                second.addFilter(.shadow(color: .black.opacity(0.5), radius: 12, x: 3, y: 2))
                                second.fill(self.path("circle"), with: .color(color))
                            }
                        }
                        if stage == "shared" || stage == "overlay" {
                            root.fill(Path(CGRect(x: 80, y: 40, width: 144, height: 120)),
                                with: .color(.sRGB, red: 0, green: 1, blue: 0, opacity: 0.625))
                        }
                        sourceTexture = root.sourceTexture
                    }
                    stages[stage] = pixels
                    if let output {
                        let label = "\(name)-\(Int(density))-\(stage)"
                        try Data(pixels).write(to: output.appendingPathComponent(label + ".rgba"))
                        if stage == "shared" || stage == "overlay" {
                            let data = try XCTUnwrap(device.makeCPUAccessible(texture: try XCTUnwrap(sourceTexture)))
                            let bytes = Data(bytes: try XCTUnwrap(data.contents()), count: pixels.count)
                            XCTAssertTrue(bytes.allSatisfy { $0 == 0 }, "Direct plane must leave cleared scratch untouched")
                            try bytes.write(to: output.appendingPathComponent(label + "-source.rgba"))
                        }
                    }
                }
                let first = stages["prefix-first"]!, second = stages["prefix-second"]!
                let final = stages["shared"]!, overlay = stages["overlay"]!
                let width = Int(size.width * density)
                var preservesOutside = true
                for offset in stride(from: 0, to: final.count, by: 4) {
                    let x = offset / 4 % width, y = offset / 4 / width
                    if x < Int(80 * density) || x >= Int(224 * density) ||
                        y < Int(40 * density) || y >= Int(160 * density) {
                        preservesOutside = preservesOutside &&
                            final[offset..<offset + 4] == second[offset..<offset + 4] &&
                            overlay[offset..<offset + 4].allSatisfy { $0 == 0 }
                    }
                }
                XCTAssertTrue(preservesOutside, "Later drawing must preserve pixels outside its bounds: \(name)-\(density)")
                XCTAssertTrue(stride(from: 3, to: final.count, by: 4).allSatisfy {
                    second[$0] >= first[$0] && final[$0] >= second[$0]
                }, "Source-over drawing must retain accumulated coverage: \(name)-\(density)")
            }
        }
    }

    func testPrimitiveFragmentPrecisionReadbacks() throws {
        let output = ProcessInfo.processInfo.environment["VUI_PRIMITIVE_NUMERICS"].map { URL(fileURLWithPath: $0) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
        let device = try device()
        for (name, basis) in bases where name == "identity" || name == "shear" {
            for density: CGFloat in [1, 2] {
                for format: PixelFormat in [.rgba8Unorm, .rgba16Float] {
                    for role in ["shadow", "source", "layer"] {
                        var texture: Texture?
                        _ = try render(device, scale: density) { context in
                            context.opacity = 0.75
                            context.concatenate(basis)
                            context.addFilter(.shadow(color: .black.opacity(0.5), radius: 2, x: 3, y: 2))
                            let color = Color(.sRGB, red: 1, green: 0.2196044921875, blue: 0.2353515625, opacity: 0.6)
                            let source = try XCTUnwrap(FilledPrimitive(path: self.path("rect"), color: color.resolve(in: .init())))
                            let group = try XCTUnwrap(GraphicsContext.PrimitiveShadowGroup(source: source, context: context))
                            let target = try XCTUnwrap(device.device.makeTexture(descriptor: TextureDescriptor(
                                textureType: .type2D, pixelFormat: format, width: Int(self.size.width * density),
                                height: Int(self.size.height * density), usage: [.renderTarget, .copySource])))
                            texture = target
                            let pass = try XCTUnwrap(context.beginRenderPass(viewport: context.viewport, renderTarget: target,
                                loadAction: .clear, clearColor: .clear, useStencil: false, useMSAA: false))
                            pass.encoder.setScissorRect(try XCTUnwrap(group.scissor))
                            if role != "source" {
                                XCTAssertTrue(context.encodePrimitive(renderPass: pass, primitive: group.shadow,
                                    transform: group.shadowTransform, blendState: .premultipliedAlphaBlend).succeeded)
                            }
                            if role != "shadow" {
                                XCTAssertTrue(context.encodePrimitive(renderPass: pass, primitive: group.source,
                                    transform: group.sourceTransform, blendState: .premultipliedAlphaBlend).succeeded)
                            }
                            pass.end()
                        }
                        let data = try XCTUnwrap(device.makeCPUAccessible(texture: try XCTUnwrap(texture)))
                        let isFloat = format == .rgba16Float
                        let bytes = Data(bytes: try XCTUnwrap(data.contents()),
                            count: Int(size.width * size.height * density * density) * (isFloat ? 8 : 4))
                        let label = "\(name)-\(role)-\(Int(density))" + (isFloat ? ".rgba16f" : ".rgba")
                        if name == "shear" && density == 1 && isFloat && role != "layer" {
                            let expected: [(Int, Int, [Float])] = role == "shadow" ? [
                                (127, 52, [0, 0, 0, 0.269775390625]),
                                (129, 55, [0, 0, 0, 0.269775390625]),
                                (129, 59, [0, 0, 0, 0.25146484375])
                            ] : [
                                (127, 52, [0.062042236328125, 0.01363372802734375, 0.0146026611328125, 0.062042236328125]),
                                (129, 55, [0.0618896484375, 0.0135955810546875, 0.0145721435546875, 0.0618896484375]),
                                (129, 59, [0.301025390625, 0.06610107421875, 0.07080078125, 0.301025390625])
                            ]
                            for (x, y, color) in expected {
                                let offset = (y * Int(size.width) + x) * 8
                                let words = bytes.withUnsafeBytes { buffer in
                                    (0..<4).map { buffer.loadUnaligned(fromByteOffset: offset + $0 * 2, as: UInt16.self) }
                                }
                                XCTAssertEqual(words, color.map { Float16($0).bitPattern }, "\(label) at (\(x), \(y))")
                            }
                        }
                        if name == "shear" && density == 1 && !isFloat && role == "layer" {
                            // The attachment-reading shader reproduces Half blending
                            // even on a device with Float-only fragment output.
                            let features = device.device.features
                            let halfBlend = features.contains(.colorAttachmentInput) ||
                                features.isSuperset(of: [.float16Arithmetic, .float16InputOutput])
                            let expected: [(Int, Int, [UInt8])] = [
                                (127, 52, [16, 3, 4, halfBlend ? 80 : 81]),
                                (129, 55, [16, 3, 4, halfBlend ? 80 : 81]),
                                (129, 59, [77, 17, 18, halfBlend ? 122 : 121])
                            ]
                            for (x, y, color) in expected {
                                let offset = (y * Int(size.width) + x) * 4
                                XCTAssertEqual(Array(bytes[offset..<offset + 4]), color, "\(label) at (\(x), \(y))")
                            }
                        }
                        if let output { try bytes.write(to: output.appendingPathComponent(label)) }
                    }
                }
            }
        }
    }

    func testPrimitiveGroupSelectionAndBounds() throws {
        let device = try device()
        let primitive = try XCTUnwrap(FilledPrimitive(path: path("rect"), color: Color.red.resolve(in: .init())))
        for (name, basis) in bases where name == "identity" || name == "shear" {
            for density: CGFloat in [1, 2] {
                _ = try render(device, scale: density) { context in
                    context.concatenate(basis)
                    context.addFilter(.shadow(color: .black.opacity(0.5), radius: 2, x: 3, y: 2))
                    for opacity in [0.25, 0.75, 0.999, 0.9999, 1] {
                        context.opacity = opacity
                        let group = try XCTUnwrap(GraphicsContext.PrimitiveShadowGroup(source: primitive, context: context))
                        XCTAssertEqual(group.opacity, Float(Float16(opacity)))
                        if Float16(opacity) == 1 {
                            XCTAssertNil(group.scissor)
                        } else {
                            let scissor = try XCTUnwrap(group.scissor)
                            let expected = name == "identity"
                                ? (density == 1 ? [29, 20, 60, 36] : [58, 40, 120, 72])
                                : (density == 1 ? [54, 26, 93, 42] : [109, 53, 185, 83])
                            XCTAssertEqual([scissor.x, scissor.y, scissor.width, scissor.height], expected)
                        }
                    }
                    context.blendMode = .multiply
                    XCTAssertNil(GraphicsContext.PrimitiveShadowGroup(source: primitive, context: context))
                    context.blendMode = .normal
                    context.addFilter(.blur(radius: 2))
                    XCTAssertNil(GraphicsContext.PrimitiveShadowGroup(source: primitive, context: context))
                }
            }
        }
        var context = recording()
        context.addFilter(.shadow(radius: 2, options: .shadowOnly))
        XCTAssertNil(GraphicsContext.PrimitiveShadowGroup(source: primitive, context: context))
    }

    func testAffineBoundsAndColorCopiesKeepStyleCoordinates() throws {
        let expected: [String: CGRect] = [
            "both": CGRect(x: 52.1, y: 21.3, width: 88.8, height: 26.4),
            "item": CGRect(x: 53.4, y: 20.4, width: 83.2, height: 29.2),
            "style": CGRect(x: 28.1, y: 21.3, width: 64.8, height: 32.4)
        ]
        for order in ["both", "item", "style"] {
            var context = recording()
            draw(&context, basis: bases[1].1, order: order, shape: "rect", radius: 2)
            let source = try XCTUnwrap(context.recording).moveContents()
            let bounds = try XCTUnwrap(expected[order])
            for (value, wanted) in zip([source.boundingRect.minX, source.boundingRect.minY,
                                        source.boundingRect.width, source.boundingRect.height],
                                       [bounds.minX, bounds.minY, bounds.width, bounds.height]) {
                XCTAssertEqual(value, wanted, accuracy: 0.00002, order)
            }
            let predicate = RBDisplayListPredicate()
            predicate.addCondition(fillColor: SIMD4(repeating: -32768), colorSpace: .sRGB)
            let copy = try XCTUnwrap(predicate.copyFilteredDisplayList(source) as? RBMovedDisplayListContents)
            XCTAssertEqual(copy.boundingRect, source.boundingRect)
            XCTAssertFalse(copy.items[0].state.style === source.items[0].state.style)
            XCTAssertEqual(copy.items[0].state.style?.transform, source.items[0].state.style?.transform)
        }
    }

    private struct EffectRenderer: TextRenderer {
        let basis: CGAffineTransform
        let before: Bool
        let blur: Bool
        func draw(layout: Text.Layout, in context: inout GraphicsContext) {
            if before { context.concatenate(basis) }
            context.addFilter(blur ? .blur(radius: 2) : .shadow(color: .black.opacity(0.5), radius: 2, x: 3, y: 2))
            if !before { context.concatenate(basis) }
            context.fill(Path(CGRect(x: 32, y: 24, width: 48, height: 24)), with: .color(.red))
            for line in layout { context.draw(line) }
        }
    }

    private func renderer(_ renderer: EffectRenderer, environment: EnvironmentValues) throws -> TextRendererBoxBase {
        let graph = _AGGraph()
        return try _AGGraph.withCurrent(graph) {
            let modifier = _TextRendererViewModifier(renderer: renderer)
            let attribute = graph.makeInput(value: modifier)
            var inputs = _ViewInputs(base: _GraphInputs(time: graph.makeInput(value: Time(seconds: 0)),
                phase: graph.makeInput(value: _GraphInputs.Phase()),
                environment: graph.makeInput(value: environment), transaction: graph.makeInput(value: Transaction())),
                customInputs: PropertyList(), preferences: PreferencesInputs(keys: PreferenceKeys(),
                    hostKeys: graph.makeInput(value: PreferenceKeys())),
                transform: graph.makeInput(value: ViewTransform()), position: graph.makeInput(value: CGPoint.zero),
                containerPosition: graph.makeInput(value: CGPoint.zero),
                size: graph.makeInput(value: ViewSize(width: 0, height: 0)), safeAreaInsets: OptionalAttribute(),
                containerSize: OptionalAttribute(), stackOrientation: nil)
            type(of: modifier)._makeViewInputs(modifier: _GraphValue(_attribute: attribute), inputs: &inputs)
            return try XCTUnwrap(inputs[TextRendererInput.self].value)
        }
    }

    func testTextRendererGlyphAndPrimitiveOwnersSurviveAffineColorOperationsOnMetal() throws {
        let device = try device()
        let previous = appContext
        appContext = StyleTestAppContext(graphicsDeviceContext: device)
        defer { appContext = previous }
        let scales = RBDisplayList.Style.axisScales(bases[1].1)
        XCTAssertEqual(scales * 2, SIMD2<Float>(3, 1.5))
        XCTAssertEqual(RBDisplayList.Style.axisScales(bases[1].1.concatenating(bases[2].1)), scales)
        for mode: VUI.Font.DefaultRenderingMode in [.bitmap(), .vector()] {
            for (_, basis) in bases {
                for before in [false, true] {
                    for blur in [false, true] {
                        var context = recording()
                        context.environment.font = .system(size: 16)
                        context.environment.defaultFontRenderingMode = mode
                        let styled = context.resolve(Text(verbatim: "Abc")).resolved
                        let box = try renderer(EffectRenderer(basis: basis, before: before, blur: blur),
                                               environment: context.environment)
                        let contents = styled.makeRBDisplayList(for: size, renderer: box, deviceScale: 1,
                            environment: context.environment, inputs: context.storage.inputs)
                        let items = recordedItems(in: contents)
                        XCTAssertTrue(items.contains { if case .text = $0.contents { return true }; return false })
                        XCTAssertTrue(items.contains { if case .fill = $0.contents { return true }; return false })
                        let replacement = RBDisplayListTransform()
                        replacement.addColorReplacement(from: SIMD4(repeating: -32768),
                            to: SIMD4(1, 0, 0, 1), colorSpace: .sRGB)
                        let replaced = replacement.copyApplyingToDisplayList(contents)
                        let builder = RBDisplayList.Builder()
                        let glyphs = RBLayerExecutionView(taking: recordedItems(in: replaced).filter {
                            if case .text = $0.contents { return true }; return false
                        }.map { $0.copy(using: builder) }, profile: builder.profile)
                        for scale: CGFloat in [1, 2] {
                            let first = try render(device, scale: scale) { replaced.draw(in: $0) }
                            let replay = recording()
                            replaced.draw(in: replay)
                            let copy = try XCTUnwrap(replay.recording).moveContents()
                            let second = try render(device, scale: scale) { copy.draw(in: $0) }
                            XCTAssertTrue(first == second)
                            XCTAssertTrue(stride(from: 3, to: first.count, by: 4).contains { first[$0] != 0 })
                            let glyphPixels = try render(device, scale: scale) { glyphs.draw(in: $0) }
                            XCTAssertTrue(stride(from: 0, to: glyphPixels.count, by: 4).contains {
                                glyphPixels[$0] > 0 && glyphPixels[$0 + 3] > 0
                            }, "The actual glyph consumer must draw independently of the rectangle")
                        }
                    }
                }
            }
        }
    }
}
