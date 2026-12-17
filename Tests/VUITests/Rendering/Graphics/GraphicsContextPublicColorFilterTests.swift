import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextPublicColorFilterTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    func testPreparedGradientColorRangeReachesLayerAndFrame() throws {
        let sourceHeap = RBHeap.Storage.make(inlineCapacity: 64)
        let receivingHeap = RBHeap.Storage.make(inlineCapacity: 64)
        let gradient = ResolvedGradient(stops: [
            .init(color: .init(colorSpace: .sRGB, red: 0.9, green: 0.2, blue: 0.4, opacity: 0.3), location: 0),
            .init(color: .init(colorSpace: .sRGB, red: 0.1, green: 0.8, blue: 0.6, opacity: 0.9), location: 1)
        ], colorSpace: .device, headroom: nil)
        let source = try XCTUnwrap(RBFill.Gradient(gradient,
            geometry: .axial(.zero, CGPoint(x: 1, y: 0)), in: sourceHeap))
        var paint = source.copy(in: receivingHeap)
        XCTAssertEqual(paint.appendColorFunction(
            RBColorStyle.MatrixFn(RBColorStyle.Contrast(amount: 1.4)), flags: [.nonlinear]), 1)
        let coverage = try XCTUnwrap(RBCoverage.Primitive(path: Path(CGRect(x: 0, y: 0, width: 16, height: 16))))
        let item = RBDisplayList.GenericItem(coverage: coverage, fill: paint,
            transform: .identity, clip: nil)
        let layer = RBDisplayList.Layer(taking: [item], flags: 0x100)
        let info = try XCTUnwrap(layer.colorInfo)
        XCTAssertEqual(info.flags & 2, 2)
        XCTAssertEqual(info.headroom, 1)
        XCTAssertEqual(source.colorInfo.flags & 2, 0)
        XCTAssertEqual(source.stops.map { $0.value.components.w }, paint.stops.map { $0.value.components.w })
        let frame = RenderColorInfo()
        frame.include(source.colorInfo)
        XCTAssertFalse(frame.hasExtendedColor)
        frame.include(info)
        XCTAssertTrue(frame.hasExtendedColor)

        let sentinel = SIMD4<Float16>(-1, -1, 0, 0)
        var solid = RBColorInfo()
        solid.color(RecordedColor(SIMD4<Float>(sentinel), colorSpace: .sRGB))
        XCTAssertEqual(solid.flags & 2, 0)
        var colors = RBColorInfo()
        withUnsafePointer(to: sentinel) {
            colors.colors(UnsafeRawPointer($0), count: 1,
                stride: MemoryLayout<SIMD4<Float16>>.stride,
                colorSpace: .sRGB, headroom: SIMD2(1, 0))
        }
        XCTAssertEqual(colors.flags & 2, 2)
        XCTAssertEqual(colors.headroom, 1)
        withExtendedLifetime((sourceHeap, receivingHeap)) {}
    }

    func testGradientFunctionAlphaExtractionAndOpacityPreserveSourceStops() throws {
        let heap = RBHeap.Storage.make(inlineCapacity: 64)
        let gradient = ResolvedGradient(stops: [
            .init(color: .init(colorSpace: .sRGB, red: 0.8, green: 0.3, blue: 0.1, opacity: 1), location: 0),
            .init(color: .init(colorSpace: .sRGB, red: 0.1, green: 0.6, blue: 0.9, opacity: 1), location: 1)
        ], colorSpace: .device, headroom: nil)
        let source = try XCTUnwrap(RBFill.Gradient(gradient, geometry: .axial(.zero, CGPoint(x: 1, y: 0)), in: heap))
        let colors = source.stops.map { $0.value.components }
        var matrix = ColorMatrix.identity
        matrix.a4 = 0.5
        let half = RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix))
        var extracted = source.copy(in: heap)
        XCTAssertEqual(extracted.appendColorFunction(half, flags: [.nonlinear, .extractAlpha]), 0.5)
        XCTAssertEqual(extracted.stops.map { $0.value.components }, colors)
        XCTAssertTrue(extracted.isOpaque)
        var retained = source.copy(in: heap)
        XCTAssertEqual(retained.appendColorFunction(half, flags: [.nonlinear]), 1)
        XCTAssertEqual(retained.stops.map { $0.value.components.w }, [0.5, 0.5])
        XCTAssertFalse(retained.isOpaque)
        matrix.a4 = 2
        let twice = RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix))
        XCTAssertEqual(retained.appendColorFunction(twice, flags: [.nonlinear]), 1)
        XCTAssertTrue(retained.isOpaque)
        XCTAssertEqual(source.stops.map { $0.value.components }, colors)
        XCTAssertTrue(source.isOpaque)
        withExtendedLifetime(heap) {}
    }

    func testSingleColorPaintFunctionsRetainHalfOrderAndFloatConversion() {
        let color = RecordedColor(SIMD4(0.8, 0.3, 0.1, 0.5), colorSpace: .sRGB)
        var matrix = ColorMatrix()
        matrix.r1 = 0.5
        matrix.r2 = 0.2
        matrix.r4 = 0.25
        matrix.r5 = 0.1
        matrix.g2 = 0.75
        matrix.g5 = 0.05
        matrix.b1 = 0.1
        matrix.b3 = 0.4
        matrix.a4 = 0.5
        let function = RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix))
        let brightness = RBColorStyle.MatrixFn(RBColorStyle.Brightness(amount: 0.125))
        var converted = RBFill.Color(value: color)
        converted.convert(to: .linearSRGB)
        XCTAssertEqual(converted.value.components,
                       SIMD4(0.603515625, 0.0732421875, 0.01001739501953125, 0.5))
        for (order, expected) in [
            (0, SIMD4<Float>(1.533203125, 0.309814453125, 0.128662109375, 0.25)),
            (1, SIMD4<Float>(1.7080078125, 0.497314453125, 0.253662109375, 0.25)),
            (2, SIMD4<Float>(1.658203125, 0.434814453125, 0.253662109375, 0.25))
        ] {
            var paint = RBFill.Color(value: color)
            if order == 1 {
                paint.appendColorFunction(brightness, options: .linearColor, isPremultiplied: false)
            }
            paint.appendColorFunction(function, options: .linearColor, isPremultiplied: true)
            if order == 2 {
                paint.appendColorFunction(brightness, options: .linearColor, isPremultiplied: false)
            }
            XCTAssertEqual(paint.value.components, expected, "order \(order)")
            XCTAssertEqual(paint.value.colorSpace, .linearSRGB)
        }
    }

    func testGradientPaintFunctionsRetainHalfStopOrderAndBasis() throws {
        let color = Color.Resolved(colorSpace: .sRGB, red: 0.8, green: 0.3, blue: 0.1, opacity: 0.5)
        let white = Color.Resolved(colorSpace: .sRGB, red: 1, green: 1, blue: 1, opacity: 0.25)
        let gradient = ResolvedGradient(stops: [
            .init(color: color, location: 0, interpolation: nil),
            .init(color: white, location: 1, interpolation: nil)
        ], colorSpace: .device, headroom: nil)
        var matrix = ColorMatrix()
        matrix.r1 = 0.5
        matrix.r2 = 0.2
        matrix.r4 = 0.25
        matrix.r5 = 0.1
        matrix.g2 = 0.75
        matrix.g5 = 0.05
        matrix.b1 = 0.1
        matrix.b3 = 0.4
        matrix.a4 = 0.5
        let function = RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix))
        let brightness = RBColorStyle.MatrixFn(RBColorStyle.Brightness(amount: 0.125))
        for (order, expected) in [
            (0, [SIMD4<Float>(1.53125, 0.3095703125, 0.12841796875, 0.25),
                 SIMD4<Float>(2.69921875, 1.900390625, 1, 0.125)]),
            (1, [SIMD4<Float>(1.7060546875, 0.4970703125, 0.25341796875, 0.25),
                 SIMD4<Float>(2.875, 2.087890625, 1.125, 0.125)]),
            (2, [SIMD4<Float>(1.65625, 0.4345703125, 0.25341796875, 0.25),
                 SIMD4<Float>(2.82421875, 2.025390625, 1.125, 0.125)])
        ] {
            let heap = RBHeap.Storage.make(inlineCapacity: 64)
            defer { withExtendedLifetime(heap) {} }
            var paint = try XCTUnwrap(RBFill.Gradient(gradient, geometry: .axial(.zero, CGPoint(x: 1, y: 0)), in: heap))
            if order == 1 {
                paint.appendColorFunction(brightness, options: .linearColor, isPremultiplied: false)
            }
            paint.appendColorFunction(function, options: .linearColor, isPremultiplied: true)
            if order == 2 {
                paint.appendColorFunction(brightness, options: .linearColor, isPremultiplied: false)
            }
            XCTAssertEqual(paint.stops.map { $0.value.components }, expected, "order \(order)")
            XCTAssertEqual(paint.resolved.colorSpace, .device)
            XCTAssertEqual(paint.resolved.stops.map(\.location), [0, 1])
        }
    }

    func testPaintPremultipliedDivisionUsesExactZero() {
        var matrix = ColorMatrix()
        matrix.r5 = 0.1
        matrix.g5 = 0.05
        matrix.a4 = 0.5
        var paint = RBFill.Color(value: RecordedColor(SIMD4(0.8, 0.3, 0.1, 0.0005), colorSpace: .sRGB))
        paint.applyColorMatrix(matrix, isPremultiplied: true)
        XCTAssertEqual(paint.value.components.w, 0.00025010108947753906)
        XCTAssertGreaterThan(paint.value.components.x, 400)
        paint = RBFill.Color(value: RecordedColor(SIMD4(0.8, 0.3, 0.1, 0), colorSpace: .sRGB))
        paint.applyColorMatrix(matrix, isPremultiplied: true)
        XCTAssertEqual(paint.value.components, .zero)
    }

    // Both sides of a comparison must have the same information when
    // the background is drawn. Only a complete surface can select its
    // attachment from the color range of a later command.
    private enum Receiver {
        case supplied
        case adaptive
        case incremental
    }

    func testPublicColorFilterCompleteBuffers() throws {
        try checkCompleteBuffers(.supplied)
    }

    func testAdaptiveSurfaceAndRecordedFiltersSelectTheSameColorRange() throws {
        try checkCompleteBuffers(.adaptive)
    }

    func testIncrementalColorFilterCommandsPreserveEarlierPaint() throws {
        try checkCompleteBuffers(.incremental)
    }

    private func decode(_ encoded: String) throws -> [UInt8] {
        let data = try XCTUnwrap(Data(base64Encoded: encoded.filter { !$0.isWhitespace }))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: data), output: output, algorithm: .zstd) else {
            XCTFail("Invalid complete reference")
            return []
        }
        return Array(try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
    }

    private func checkCompleteBuffers(_ receiver: Receiver) throws {
        let device = try makeGraphicsTestDeviceContext()
        if receiver == .supplied { try checkMatrixEllipses(device: device) }
        let bank: [UInt8]
        if receiver == .adaptive {
            bank = try decode(adaptiveColorFilterReferences)
            guard bank.count == 192 * 1025 else { return XCTFail("Invalid adaptive references") }
        } else {
            bank = []
        }
        for scene in 0..<192 {
            let native: [UInt8]
            if receiver == .adaptive {
                let start = scene * 1025 + 1
                native = Array(bank[start..<(start + 1024)])
            } else {
                native = try decode(publicColorFilterReferences[scene])
            }
            XCTAssertEqual(native.count, 1024)
            let extended = receiver == .adaptive ? bank[scene * 1025] == 16 : nil
            let first = try render(scene, recorded: false, device: device, receiver: receiver, extended: extended)
            let second = try render(scene, recorded: true, device: device, receiver: receiver, extended: extended)
            XCTAssertEqual(second, first, "scene \(scene), replay differs")
            for (actual, isRecorded) in [(first, false), (second, true)] {
                let maximum = zip(actual, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
                // The two-paint Image uses normalized layer stores between
                // linear color operations. Only final rounding can vary.
                let linearImage = scene >= 96 && scene / 12 % 8 == 3
                XCTAssertLessThanOrEqual(maximum, linearImage ? 1 : 2,
                                         "scene \(scene), recorded \(isRecorded)")
            }
        }
    }

    func testTransparentRootSelectionPreservesRecordedOwnersAndSkipsFilterWork() throws {
        let device = try makeGraphicsTestDeviceContext()
        for scene in [62, 64, 158, 160] {
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
            let size = CGSize(width: 16, height: 16)
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: CGRect(origin: .zero, size: size), contentOffset: .zero, contentScaleFactor: 1,
                resolution: size, commandBuffer: commands))
            retainedDeviceResources = context.deviceResources
            context.clear(with: .clear)
            let clearDraws = commands.encoders.reduce(0) { $0 + $1.drawScissors.count }
            var recorder = context.recordingContext(size: size)
            publicColorFilterScene(&recorder, scene: scene)
            let contents = recorder.recording!.moveContents()
            let items = contents.items
            XCTAssertEqual(items.count, 2)
            XCTAssertEqual(contents.profile.rawValue, 0)
            let foreground = try XCTUnwrap(items.last as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>)
            let style = try XCTUnwrap(foreground.style)
            let color = foreground.fill.value.components
            XCTAssertEqual(color, SIMD4(Float(Float16(0.8)), Float(Float16(0.3)), Float(Float16(0.1)), 0))
            contents.draw(in: context)
            context.finish()
            XCTAssertEqual(contents.items.map(ObjectIdentifier.init), items.map(ObjectIdentifier.init))
            XCTAssertTrue(foreground.style === style)
            XCTAssertEqual(foreground.fill.value.components, color)
            XCTAssertEqual(contents.profile.rawValue, 0)
            // Only the background submits a draw; an alpha-generating filter
            // must not create a private target for the rejected root source.
            XCTAssertEqual(commands.encoders.reduce(0) { $0 + $1.drawScissors.count }, clearDraws + 1)
            let done = expectation(description: "transparent root readback")
            commands.addCompletedHandler { _ in done.fulfill() }
            XCTAssertNoThrow(try commands.commit())
            wait(for: [done], timeout: 10)
            let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
            XCTAssertEqual(pixels, Array(repeating: [UInt8](arrayLiteral: 25, 51, 77, 255), count: 256).flatMap { $0 })
            withExtendedLifetime((contents, context)) {}
        }
    }

    func testContentsSelectionPrecedesCopyAndDoesNotPruneChildCopies() throws {
        final class ObservedPrimitive: RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> {
            var copies = 0
            override func copy(using builder: RBDisplayList.Builder) -> RBDisplayList.Item {
                copies += 1
                let copy = RBDisplayList.GenericItem(coverage: coverage, fill: fill,
                    transform: transform, clip: clip)
                copy.recording = recording
                copy.style = style
                copy.alpha = alpha
                copy.blendMode = blendMode
                return copy
            }
        }
        let device = try makeGraphicsTestDeviceContext()
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = CGSize(width: 16, height: 16)
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero, contentScaleFactor: 1,
            resolution: size, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        var recorder = context.recordingContext(size: size)
        publicColorFilterScene(&recorder, scene: 62)
        let owner = recorder.recording!.moveContents()
        let original = try XCTUnwrap(owner.items.last as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>)
        for (sourceProfile, receiverProfile, nested, blend, expectedCopies) in [
            (0, 2, false, GraphicsContext.BlendMode.normal, 0),
            (2, 2, false, .normal, 1),
            (0, 0, false, .normal, 1),
            (0, 2, true, .normal, 1),
            (0, 2, false, .copy, 1)
        ] {
            let item = ObservedPrimitive(coverage: original.coverage, fill: original.fill,
                transform: original.transform, clip: original.clip)
            item.recording = original.recording
            item.style = original.style
            item.blendMode = blend
            let child = RBDisplayList.Layer()
            child.appendItem(item)
            let root: RBDisplayList.Layer
            if nested {
                root = RBDisplayList.Layer()
                root.appendItem(RBDisplayList.LayerItem(layer: child, profile: .init(rawValue: 0)))
            } else { root = child }
            let contents = RBDisplayList.Contents(rootLayer: root, profile: .init(rawValue: UInt8(sourceProfile)))
            _ = context.drawPreparedCommands(contents, receivingProfile: .init(rawValue: UInt8(receiverProfile)))
            XCTAssertEqual(item.copies, expectedCopies,
                           "source \(sourceProfile), receiver \(receiverProfile), child \(nested), blend \(blend)")
            XCTAssertTrue(item.style === original.style)
            XCTAssertEqual(item.fill.value.components, original.fill.value.components)
            withExtendedLifetime(contents) {}
        }
        withExtendedLifetime((owner, context)) {}
    }

    private func render(_ scene: Int, recorded: Bool, device: GraphicsDeviceContext,
                        receiver: Receiver, extended: Bool?) throws -> [UInt8] {
        let execution: Execution = recorded ? (receiver == .incremental ? .incremental : .recorded) :
            (receiver == .adaptive ? .surface : .direct)
        let result = try render(size: CGSize(width: 16, height: 16),
                                format: receiver == .supplied ? .bgra8Unorm : nil,
                                device: device, execution: execution) { context in
            publicColorFilterScene(&context, scene: scene)
        } inspect: { hasExtendedColor, format in
            if let extended {
                XCTAssertEqual(hasExtendedColor, extended, "scene \(scene)")
                if extended { XCTAssertEqual(format, .rgba16Float, "scene \(scene)") }
            }
            // A premultiplied matrix with no alpha offset folds into the solid
            // paint. Its components may exceed one before multiplying by alpha.
            if receiver == .supplied, (5...7).contains(scene % 12), [0, 1, 4].contains(scene / 12 % 8) {
                XCTAssertEqual(format, .bgra8Unorm, "scene \(scene)")
            }
        }
        let variable = switch receiver {
        case .supplied: "VUI_PUBLIC_COLOR_FILTER_CAPTURE_DIRECTORY"
        case .adaptive: "VUI_ADAPTIVE_COLOR_FILTER_CAPTURE_DIRECTORY"
        case .incremental: "VUI_INCREMENTAL_COLOR_FILTER_CAPTURE_DIRECTORY"
        }
        if let folder = ProcessInfo.processInfo.environment[variable] {
            let directory = URL(fileURLWithPath: folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(result).write(to: directory.appendingPathComponent("vui-\(scene)-\(recorded).rgba"))
        }
        return result
    }

    private enum Execution: Int, CaseIterable {
        case direct, recorded, incremental, surface
    }

    private func render(size: CGSize, format: PixelFormat?, device: GraphicsDeviceContext,
                        execution: Execution, draw: (inout GraphicsContext) -> Void,
                        inspect: (Bool, PixelFormat) -> Void) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let backend: RenderBackend
        if let format {
            let targets = try XCTUnwrap(RenderTargetSet(device: device.device,
                resolution: size, colorFormat: format))
            backend = try XCTUnwrap(RenderBackend.makeRoot(renderTargets: targets, commandBuffer: commands))
        } else {
            backend = try XCTUnwrap(RenderBackend.makeRoot(resolution: size, commandBuffer: commands))
        }
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero, contentScaleFactor: 1,
            backend: backend))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        switch execution {
        case .recorded, .incremental:
            var recorder = context.recordingContext(size: size)
            draw(&recorder)
            let contents = try XCTUnwrap(recorder.recording).moveContents()
            if execution == .incremental {
                let selected = context.storage.destinationList.builder.selectedItems(
                    contents.items, sourceProfile: contents.profile)
                for item in selected { context.replay(item) }
            } else {
                contents.draw(in: context)
            }
            withExtendedLifetime(contents) {}
        case .surface:
            let surface = RenderBackend.Surface(inputs: context.storage.inputs, environment: .init()) { target in
                var drawing = target
                draw(&drawing)
            }
            surface.draw(in: context)
        case .direct:
            draw(&context)
        }
        context.finish()
        inspect(backend.colorInfo.hasExtendedColor, context.backdrop.pixelFormat)
        let completed = expectation(description: "public color filter readback")
        commands.addCompletedHandler { _ in completed.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [completed], timeout: 10)
        // A premultiplied matrix may intentionally produce RGB above alpha.
        // RGBA8 render targets clamp each channel independently.
        let result = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
        withExtendedLifetime(context) {}
        return result
    }

    private func checkMatrixEllipses(device: GraphicsDeviceContext) throws {
        // The same geometry exercises folded paint, per-paint alpha filters
        // and filters retained over a group. Keep the entire covered edge.
        let bank = try decode(ellipseReferences)
        let bytes = 32 * 32 * 4
        guard bank.count == 2 * 28 * bytes else { return XCTFail("Invalid ellipse references") }
        let formats: [PixelFormat?] = [nil, .bgra8Unorm, .rgba8Unorm, .rgba16Float]
        let folder = ProcessInfo.processInfo.environment["VUI_ELLIPSE_MATRIX_CAPTURE_DIRECTORY"]
        let directory = folder.map { URL(fileURLWithPath: $0) }
        if let directory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        for (variant, format) in formats.enumerated() {
            var direct: [[UInt8]] = []
            for scene in 0..<28 {
                let options = scene / 7
                let index = scene % 7
                for execution in Execution.allCases {
                    let label = "\(variant)-\(options)-\(index)-\(execution.rawValue)"
                    let actual = try render(size: ellipseSurface.size, format: format,
                                            device: device, execution: execution) { context in
                        drawEllipse(&context, options: options, index: index)
                    } inspect: { _, selected in
                        if let format { XCTAssertEqual(selected, format, label) }
                    }
                    if let directory {
                        try Data(actual).write(to: directory.appendingPathComponent(label + ".rgba"))
                    }
                    // A prepared Surface drops a transparent mark before the
                    // filter. An unprepared recording retains that input.
                    let input = execution == .surface ? (options & 2) * 7 + index : scene
                    let start = ((format == .rgba16Float ? 28 : 0) + input) * bytes
                    let expected = bank[start..<(start + bytes)]
                    XCTAssertEqual(actual.count, bytes, label)
                    let peak = zip(actual, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(peak, 2, label)
                    if execution == .direct {
                        direct.append(actual)
                    } else {
                        XCTAssertTrue(actual == direct[input], "Ellipse replay differs \(label)")
                    }
                }
            }
        }
    }
}

private let ellipseSurface = CGRect(x: 0, y: 0, width: 32, height: 32)
private let ellipse = CGRect(x: 4.25, y: 5.75, width: 20.5, height: 19.5)

private func markEllipse(_ context: inout GraphicsContext, full: Bool) {
    if full {
        context.fill(Path(ellipseSurface), with: .color(.clear), style: .init(antialiased: false))
    }
    let path = Path(ellipseIn: ellipse)
    context.fill(path, with: .color(.sRGB, red: 0.8, green: 0.2, blue: 0.6, opacity: 0.625))
}

private func paintEllipse(_ context: inout GraphicsContext, index: Int, full: Bool) {
    var alpha = ColorMatrix()
    alpha.a5 = 0.125
    var green = ColorMatrix()
    green.g5 = 0.0625
    switch index {
    case 0:
        markEllipse(&context, full: full)
    case 1:
        context.addFilter(.colorMatrix(alpha))
        markEllipse(&context, full: full)
    case 2:
        context.addFilter(.colorMatrix(green))
        markEllipse(&context, full: full)
    case 3, 4:
        // Distinguish insertion order from evaluation order.
        context.addFilter(.colorMatrix(index == 3 ? alpha : green))
        context.addFilter(.colorMatrix(index == 3 ? green : alpha))
        markEllipse(&context, full: full)
    case 5, 6:
        context.addFilter(.colorMatrix(index == 5 ? alpha : green))
        context.drawLayer { inner in
            inner.addFilter(.colorMatrix(index == 5 ? green : alpha))
            markEllipse(&inner, full: full)
        }
    default:
        preconditionFailure()
    }
}

private func drawEllipse(_ context: inout GraphicsContext, options: Int, index: Int) {
    context.clip(to: Path(ellipseSurface), style: .init(antialiased: false))
    let full = options & 1 != 0
    if options & 2 != 0 {
        context.fill(Path(ellipseSurface), with: .color(.sRGB, red: 0.125, green: 0.25, blue: 0.5),
                     style: .init(antialiased: false))
        context.fill(Path(CGRect(x: 13, y: 0, width: 7, height: 32)),
                     with: .color(.sRGB, red: 0.5, green: 0.25, blue: 0.125),
                     style: .init(antialiased: false))
    }
    context.drawLayer { child in
        paintEllipse(&child, index: index, full: full)
    }
    if options & 2 != 0 {
        context.fill(Path(CGRect(x: 1, y: 28, width: 29, height: 2)),
                     with: .color(.sRGB, red: 0, green: 1, blue: 1),
                     style: .init(antialiased: false))
    }
}

private func publicColorFilterScene(_ context: inout GraphicsContext, scene: Int) {
    let kind = scene % 12
    let paint = (scene / 12) % 8
    let options: GraphicsContext.FilterOptions = scene >= 96 ? .linearColor : []
    let plain = FillStyle(antialiased: false)
    context.fill(Path(CGRect(x: 0, y: 0, width: 16, height: 16)),
                 with: .color(Color(.sRGB, red: 0.1, green: 0.2, blue: 0.3)), style: plain)
    if paint == 6 {
        context.blendMode = .copy
        context.clip(to: Path(CGRect(x: 3, y: 2, width: 10, height: 11)), style: plain)
        context.translateBy(x: 1, y: 2)
    }
    if paint == 7 { context.blendMode = .sourceIn }
    let operand = Color(.sRGB, red: 0.2, green: 0.7, blue: 0.9, opacity: 0.4)
    var matrix = ColorMatrix()
    matrix.r1 = 0.5
    matrix.r2 = 0.2
    matrix.r4 = 0.25
    matrix.r5 = 0.1
    matrix.g2 = 0.75
    matrix.g5 = 0.05
    matrix.b1 = 0.1
    matrix.b3 = 0.4
    matrix.a4 = 0.5
    matrix.a5 = 0.125
    var noOffset = matrix
    noOffset.a5 = 0
    var diagonal = ColorMatrix()
    diagonal.r1 = 0.5
    diagonal.g2 = 0.75
    diagonal.b3 = 0.4
    diagonal.a4 = 0.5
    switch kind {
    case 0: context.addFilter(.alphaMultiply(operand), options: options)
    case 1: context.addFilter(.colorMultiply(operand), options: options)
    case 2: context.addFilter(.colorMatrix(matrix, isPremultiplied: false), options: options)
    case 3: context.addFilter(.colorMatrix(matrix, isPremultiplied: true), options: options)
    case 4: context.addFilter(.colorMatrix(matrix), options: options)
    case 5: context.addFilter(.colorMatrix(noOffset, isPremultiplied: true), options: options)
    case 6:
        context.addFilter(.colorMatrix(noOffset, isPremultiplied: true), options: options)
        context.addFilter(.brightness(0.125), options: options)
    case 7:
        context.addFilter(.brightness(0.125), options: options)
        context.addFilter(.colorMatrix(noOffset, isPremultiplied: true), options: options)
    case 8:
        context.addFilter(.colorMatrix(matrix, isPremultiplied: false), options: options)
        context.addFilter(.colorMatrix(noOffset, isPremultiplied: true), options: options)
    case 9:
        context.addFilter(.colorMatrix(noOffset, isPremultiplied: true), options: options)
        context.addFilter(.colorMatrix(matrix, isPremultiplied: false), options: options)
    case 10: context.addFilter(.colorMatrix(diagonal, isPremultiplied: true), options: options)
    default: context.addFilter(.colorMatrix(diagonal, isPremultiplied: false), options: options)
    }
    let color = Color(.sRGB, red: 0.8, green: 0.3, blue: 0.1,
                      opacity: paint == 4 ? 0.0005 : paint == 5 ? 0 : 0.5)
    let rect = Path(CGRect(x: 4, y: 4, width: 8, height: 8))
    let draw = { (child: inout GraphicsContext) in
        child.fill(rect, with: .color(color), style: plain)
    }
    switch paint {
    case 1, 4, 6, 7: context.drawLayer(content: draw)
    case 2:
        context.fill(rect, with: .linearGradient(Gradient(colors: [color, .white.opacity(0.25)]),
            startPoint: CGPoint(x: 4, y: 4), endPoint: CGPoint(x: 12, y: 4)), style: plain)
    case 3:
        let image = Image(size: CGSize(width: 8, height: 8)) { drawing in
            drawing.fill(Path(CGRect(x: 0, y: 0, width: 8, height: 8)), with: .color(color), style: plain)
            drawing.fill(Path(CGRect(x: 4, y: 0, width: 4, height: 8)), with: .color(.white.opacity(0.25)), style: plain)
        }
        context.draw(image, in: CGRect(x: 4, y: 4, width: 8, height: 8))
    default: draw(&context)
    }
}


private let publicColorFilterReferences = [
    "KLUv/WAAA80AADgZM03/Hk1rBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/HDNCBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZL0P/Ujo8BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgvOkP/hEk/BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZL0P/Ujo8BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/h1BJBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/klxRBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/j1hRBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZL0P/X0hMBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADg6Pkj/a0lKBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/RkM/BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/LDU8BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/Hk1rBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/HDNCBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZL0P/UTo8BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgvOkP/hEk/BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZL0P/UTo8BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/h1BJBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/klxRBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/j1hRBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZL0P/X0hMBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADg6Pkj/a0lKBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/RkM/BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/LDU8BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA70CACQDGTNN/x5Mav8eSmn/HUln/x1HZf8dRWP/HERh/xxCX/8cQV0eTGtIakBrQEFIHRkzTf8NICAxs20K71IgPDBDp0KlczpmGL1IxpbKuQNi4xdGl0BlRA==",
    "KLUv/WAAAx0CAJQCGTNN/xw0RP8cNkf/HDdK/xw5Tv8cOlH/HDxU/xw9V/8cP1s7PhkzTf8HAArvhApCoKBDIw8y1gxB2V/W5xKolwg=",
    "KLUv/WAAA30CAAQDGS9D/1E7Pf9PPkD/TkJD/0xFRv9LSEr/S01P/0pRUv9KVldQSVFKTU5KTUYZL0P/CQAK74QKHFDE0ErMDk3qAEwymDcEwn5ZY06g3iw=",
    "KLUv/WAAAw0DAGQDLzpD/4JLQf9/TkT/fFJI/3hUSv90V07/cltS/25eVf9rYVhRWE1HSE7/cUV1ckdVS0svOkP/ECBQJ7NwAwrvqsBA63IACT9EYnoKuAVTdJmwdOlgOB6i2V9odAnUQQQ=",
    "KLUv/WAAA30CAAQDGS9D/1E7Pf9PPkD/TkJD/0xFRv9LSEr/S01P/0pRUv9KVldQSVFKTU5KTUYZL0P/CQAK74QKHFDE0ErMDk3qAEwymDcEwn5ZY06g3iw=",
    "KLUv/WAAA2UCAMQCGTNN/4VRS/+CVU7/flhR/3tbVf94Xlj/dGFb/3FkXv9uaGJUVHdhdxkzTf8KAArvhApAPkHE4JAPTQLewFBXgHgIwf6yRpdAvUQ=",
    "KLUv/WAAA80CADQDGTNN/5BdUv+MX1X/iGJY/4RkW/+AZl7/fGlg/3hrY/9zbmaQXVNndFJdXmxrXXMZM03/DiBwl9k2Cu9UYAA4IK9gdSqUd2CUZHceu00ML49fdnQJVE0E",
    "KLUv/WAAA8UCAGQDGTNN/41ZUv+JXFX/hV9Y/4FhW/99ZF7/emdg/3ZpY/9ybGaNWVNeeVJd/3pmXv95el0ZM03/CwAK70SFHBj0BCTGQeoCpAQdExgBeIfAxi9rdAnUSwQ=",
    "KLUv/WAAA50CAPQCGS9D/2BKTP9gTk7/YVFP/2FVUv9jWVT/ZV9X/2hlWv9ra1xQUE9TXl9JZhkvQ/8MAArvhAIAX+ehGr40BKQDIPjApAMuI8georC/rNElUC8R",
    "KLUv/WAAA20CAOQCOj5I/2tLSv9qTEv/aU9M/2dRTv9mU0//ZldR/2ZaUv9lXVRqZ1RrZWhSOj5I/wkACu+EChxQzNBKgYcmPQATG8w2RCd+WaNLoF4i",
    "KLUv/WAAA3UCANQCGTNN/0VFQf9DSET/QUtI/z9OTP89UVD/O1VT/zlYV/83W1tUVERFU0QZM03/CwAK74QKcB8aWGkQSAeaAUsC6AoS+xCT/WV9LoF6iQ==",
    "KLUv/WAAA/0DAIQEGTNN/yw2Pf8rOED/KjpC/yk8Rf8pPUf/KEBK/ydBTf8mRE8sNj7/KzdA/yo5Qz5CP0z/JkND/ypITDU+SD05Oz0oPjkZM03/GKCALNXW3gEgLyN6Cu+iGviFYgdL9PBROQIBDRGlTl7SaBKYhV1rg51L6tYQTP6iMQnUsQM=",
    "KLUv/WAAA/UAAFAZM03/Hk1sIFN0BgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZM03/HDRDHkBVBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZL0P/UTo8aVNJBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAvOkP/hEk/qG9XBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZL0P/UTo8aVNJBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZM03/h09Jq3VhBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZM03/kltRuYRrBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZM03/j1dRtX9rBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZL0P/X0hMc2BVBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFA6Pkj/a0lKgV1RBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZM03/RkM/V2hTBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZM03/LDQ9NEVEBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZL0P/AQD5VZcI",
    "KLUv/WAAA10AACAvOkP/AQD5VZcI",
    "KLUv/WAAA10AACAZL0P/AQD5VZcI",
    "KLUv/WAAA8UAADAZM03/M0AFAG1HQfKAKrxQBQAGJ1AvEQ==",
    "KLUv/WAAA8UAADAZM03/M0AFAG1HQfKAKrxQBQAGJ1AvEQ==",
    "KLUv/WAAA8UAADAZM03/M0AFAG1HQfKAKrxQBQAGJ1AvEQ==",
    "KLUv/WAAA10AACAZL0P/AQD5VZcI",
    "KLUv/WAAA10AACA6Pkj/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA+0AAEgZM03/AAokLjMGADFAQSVQwWOoO2AKuOUtoC4R",
    "KLUv/WAAA+0AAEgZM03/AAgLBTMGADFAQSVQwWOoO2AKuOUtoC4R",
    "KLUv/WAAAwUBAGAZM03/AwIAIEEaDGAGADFAQSVQgWOoO2AKBCQpoC4R",
    "KLUv/WAAA/0AAFgZM03/DQAgdCkPYAYAMECBJVCBY6g7YAoE5DCgLhE=",
    "KLUv/WAAAwUBAGAZM03/AwIAIEEaDGAGADFAQSVQgWOoO2AKBCQpoC4R",
    "KLUv/WAAA+0AAEgZM03/AHQpD0AGADFAQSVQwWOoO2AKuOUtoC4R",
    "KLUv/WAAA/0AAFgZM03/DQAAfzUXQAYAMECBJVCBY6g7YAoE5DCgLhE=",
    "KLUv/WAAA/0AAFgZM03/DQAAfDEXQAYAMECBJVCBY6g7YAoE5DCgLhE=",
    "KLUv/WAAAwUBAGAZM03/AwIAIEwiEkAGADFAQSVQgWOoO2AKBCQpoC4R",
    "KLUv/WAAAwUBAGAZM03/Iw4AEFcgCzAGADFAQSVQgWOoO2AKBCQpoC4R",
    "KLUv/WAAA+0AAEgZM03/ADMdBUAGADFAQSVQwWOoO2AKuOUtoC4R",
    "KLUv/WAAA+0AAEgZM03/ABkOA0AGADFAQSVQwWOoO2AKuOUtoC4R",
    "KLUv/WAAA70AADAACiQuMwAFAG2gwHgIKrjKdRliUMEV",
    "KLUv/WAAA70AADAACAsFMwAFAG2gwHgIKrjKdRliUMEV",
    "KLUv/WAAA9UAAEADAgAgQhoMYAUAbUdB8oAqvFAaAIYkUC8R",
    "KLUv/WAAA9UAAEAZDQAgdCkPYAUAbUdB8oAqvFAaAIYkUC8R",
    "KLUv/WAAA9UAAEADAgAgQhoMYAUAbUdB8oAqvFAaAIYkUC8R",
    "KLUv/WAAA70AADAAdCkPQAAFAG2gwHgIKrjKdRliUMEV",
    "KLUv/WAAA9UAAEAZDQAAfzUXQAUAbUdB8oAqvFAaAIYkUC8R",
    "KLUv/WAAA9UAAEAZDQAAfDEXQAUAbUdB8oAqvFAaAIYkUC8R",
    "KLUv/WAAA9UAAEADAgAgTCISQAUAbUdB8oAqvFAaAIYkUC8R",
    "KLUv/WAAA9UAAEAjDgAQVyALMAUAbUdB8oAqvFAaAIYkUC8R",
    "KLUv/WAAA70AADAAMx0FQAAFAG2gwHgIKrjKdRliUMEV",
    "KLUv/WAAA70AADAAGQ4DQAAFAG2gwHgIKrjKdRliUMEV",
    "KLUv/WAAA80AADgZM03/Hk1rBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/HDNCBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADghNUP/WUJLBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgzQkP/cU9PBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADghNUP/WUJLBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/YExTBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/Y1VcBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/YlJcBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADghNUP/U0pZBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADguP0r/T0pTBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/Rj4/BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/ODc9BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/Hk1rBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/HDNCBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADghNUP/WUJLBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgzQkP/cU9PBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADghNUP/WUJLBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/YExTBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/Y1VcBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/YlJcBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADghNUP/U0pZBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADguP0r/T0pTBQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/Rj4/BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA80AADgZM03/ODc9BQBtR0HygCq80A8AZiRQLxE=",
    "KLUv/WAAA70CACQDGTNN/x5Mav8eSmn/HUln/x1HZf8dRWP/HERh/xxCX/8cQV0eTGtIakBrQEFIHRkzTf8NICAxs20K71IgPDBDp0KlczpmGL1IxpbKuQNi4xdGl0BlRA==",
    "KLUv/WAAA4UCAPQCGTNN/xw0Q/8cNUf/HDdK/xw5Tv8cOlH/HDxU/xw9V/8cP1scNERDTThEORkzTf8KAArvRAUfGvQIpECAXuBkGxgpYFwOIY1f1ugSqJcI",
    "KLUv/WAAA2UCANQCITVD/1hDTP9VRU3/VEhP/1FLUv9QTlX/UFJa/05XX/9PXWVPTk5STEshNUP/CQAK74QKYL50JRRAGQeWJEJ0nSGo8Mv6XAL1EgE=",
    "KLUv/WAAA6UCAOQCM0JD/29QUP9sUVH/aVRT/2ZWVf9jV1j/YVtd/19eYP9dYmVYZlJTXGdmM0JD/w0gEC0z8wrvokqKIOEw9FK84QTfiRlJAvOc4+HZ/rLRJVAhEQ==",
    "KLUv/WAAA2UCANQCITVD/1hDTP9VRU3/VEhP/1FLUv9QTlX/UFJa/05XX/9PXWVPTk5STEshNUP/CQAK74QKYL50JRRAGQeWJEJ0nSGo8Mv6XAL1EgE=",
    "KLUv/WAAA30CANQCGTNN/15NVP9bTlb/WFBY/1VRWv9SUlz/T1Re/0xVYP9IVmJPSVNISUsZM03/CwAK74QKAAAMLPRwgGIEUsBwBScDL0MU4Jc1ugTqJQI=",
    "KLUv/WAAA8UCAAQDGTNN/2JVXf9eVl7/W1Zf/1hXYP9UV2H/UVhi/01YY/9KWGRhVU5XV1dhVlgZM03/D6CAdq3/GTArs24K76p4JR1JGo1Qw5/gEA9wyuwGteSXjZlA9SQ=",
    "KLUv/WAAA8UCABQDGTNN/2FTXf9dU17/WlRf/1dVYP9UVWH/UFZi/01XY/9JWGRgU0phVmBSVF5SGTNN/w0ACu+ECnBfGNo0hgYeBuZkQG4DUxqgBxAGsQzR3V/W6BKolwg=",
    "KLUv/WAAA90BAEQCITVD/1JLWf9STlv/UE9SXf9QVF7/UVdg/1FbY/9SX2RRTVJOBwBtlwJ3QMUDwSGs4GWNAQA9gXqJ",
    "KLUv/WAAA/UBAIQCLj9K/05LVP9NS1P/TEtU/0pMVf9ITVX/R09X/0dQWP9GUltNLj9K/wUACu9EBR9c9KyGUMMv63MJ1EsE",
    "KLUv/WAAA+0CAJQDGTNN/0U/Qf9DQkX/QURJ/z9HTv89SVL/O0xW/zlPWv83UV5FP0L/Q0FF/0FESkFJSkpGRkIZM03/DAAK74QKAQZAewOJcWgkCTgHMEYgBbLLIU7/yxpdAvUSAQ==",
    "KLUv/WAAA80CAOQCGTNN/zc4P/82OkL/NT1G/zM/Sf8yQU3/MUNQ/y9FU/8uSFc8RUw4ODA0GTNN/w+AwHat/xkK74QKHNqdA8TB4J0ABuZzaBKgEZjAVZANUdQva8wE6iUB",
    "KLUv/WAAA/UAAFAZM03/G0NgHUppBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZM03/HDNCHj9UBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAhNUP/WUJLbFtaBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAzQkP/cU9Ph2piBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAhNUP/WUJLbFtaBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZM03/YExTdWNjBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZM03/YlFYeGhoBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZM03/YU5WdmVmBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAhNUP/U0pZXlpgBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAuP0r/T0pTWlZaBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZM03/Rj1AV1pWBgBtR0HygCq80A8AboBjJFAvEQ==",
    "KLUv/WAAA/UAAFAZM03/ODY9REtNBgBtR0HygCq8UAWAMcAxEqiXCA==",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAhNUP/AQD5VZcI",
    "KLUv/WAAA10AACAzQkP/AQD5VZcI",
    "KLUv/WAAA10AACAhNUP/AQD5VZcI",
    "KLUv/WAAA8UAADAZM03/GjQFAG1HQfKAKrxQBQAGJ1AvEQ==",
    "KLUv/WAAA8UAADAZM03/GjQFAG1HQfKAKrxQBQAGJ1AvEQ==",
    "KLUv/WAAA8UAADAZM03/GjQFAG1HQfKAKrxQBQAGJ1AvEQ==",
    "KLUv/WAAA10AACAhNUP/AQD5VZcI",
    "KLUv/WAAA10AACAuP0r/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA10AACAZM03/AQD5VZcI",
    "KLUv/WAAA+0AAEgZM03/AAokLjMGADFAQSVQwWOoO2AKuOUtoC4R",
    "KLUv/WAAA+0AAEgZM03/AAgKBDMGADFAQSVQwWOoO2AKuOUtoC4R",
    "KLUv/WAAAwUBAGAZM03/CwgAIEkiG2AGADFAQSVQgWOoO2AKBCQpoC4R",
    "KLUv/WAAAwUBAGAZM03/HRUAIGEvH2AGADFAQSVQgWOoO2AKBCQpoC4R",
    "KLUv/WAAAwUBAGAZM03/CwgAIEkiG2AGADFAQSVQgWOoO2AKBCQpoC4R",
    "KLUv/WAAA+0AAEgZM03/AE0mGUAGADFAQSVQwWOoO2AKuOUtoC4R",
    "KLUv/WAAA+0AAEgZM03/AE8rHkAGADFAQSVQwWOoO2AKuOUtoC4R",
    "KLUv/WAAA+0AAEgZM03/AE4oHEAGADFAQSVQwWOoO2AKuOUtoC4R",
    "KLUv/WAAAwUBAGAZM03/CwgAIEAkH0AGADFAQSVQgWOoO2AKBCQpoC4R",
    "KLUv/WAAAwUBAGAZM03/Fw8CEDshFTAGADFAQSVQgWOoO2AKBCQpoC4R",
    "KLUv/WAAA+0AAEgZM03/ADMXBkAGADFAQSVQwWOoO2AKuOUtoC4R",
    "KLUv/WAAA+0AAEgZM03/ACURA0AGADFAQSVQwWOoO2AKuOUtoC4R",
    "KLUv/WAAA70AADAACiQuMwAFAG2gwHgIKrjKdRliUMEV",
    "KLUv/WAAA70AADAACAoEMwAFAG2gwHgIKrjKdRliUMEV",
    "KLUv/WAAA9UAAEALCAAgSSIbYAUAbUdB8oAqvFAaAIYkUC8R",
    "KLUv/WAAA9UAAEAdFQAgYS8fYAUAbUdB8oAqvFAaAIYkUC8R",
    "KLUv/WAAA9UAAEALCAAgSSIbYAUAbUdB8oAqvFAaAIYkUC8R",
    "KLUv/WAAA70AADAATSYZQAAFAG2gwHgIKrjKdRliUMEV",
    "KLUv/WAAA70AADAATyseQAAFAG2gwHgIKrjKdRliUMEV",
    "KLUv/WAAA70AADAATigcQAAFAG2gwHgIKrjKdRliUMEV",
    "KLUv/WAAA9UAAEALCAAgQCQfQAUAbUdB8oAqvFAaAIYkUC8R",
    "KLUv/WAAA9UAAEAXDwIQOyEVMAUAbUdB8oAqvFAaAIYkUC8R",
    "KLUv/WAAA70AADAAMxcGQAAFAG2gwHgIKrjKdRliUMEV",
    "KLUv/WAAA70AADAAJREDQAAFAG2gwHgIKrjKdRliUMEV",
]

// One component width followed by 16 x 16 independent RGBA8 channels per scene.
// The floating-point providers are rounded without clamping RGB to alpha.
private let adaptiveColorFilterReferences = """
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
7k8H
"""

private let ellipseReferences = """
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
1fCQpQk=
"""
