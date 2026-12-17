import Foundation
import VVD
import XCTest
@testable import VUI

final class RBStrokeTaskTests: XCTestCase {
    private struct Fixture: Decodable {
        let scene: Int
        let points: Data
        let bounds: [Int]
        let globals: Data
        let paintBounds: [Int]
        let states: [[UInt32]]
        let instances: [Int]
        let clip: [Int]
    }

    private func fixtures() throws -> [Fixture] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "stroke_task_receiving", withExtension: "json"))
        return try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: url))
    }

    func testProjectedAxisUsesTheRoundedSquaredLength() {
        // Adjacent binary32 results can produce different cap lengths
        // and can also move a normalized direction away from one.
        let inputs: [(UInt32, UInt32, UInt32)] = [
            (0x3f62e480, 0x3f906bb7, 0x3f62e480),
            (0x3df40000, 0x41064b8b, 0x3df40001),
            (0x404805f8, 0x3ea3d227, 0x404805f9),
            (0x3f800000, 0x3f800000, 0x3f800000)
        ]
        for (word, inverse, projected) in inputs {
            for scale: Float in [-64, -1, 0.25, 1, 16] {
                let length = Float(bitPattern: word) * scale
                let squared = length * length
                let actual = RBRasterAxis.inverseAxisLength(length, squared: squared)
                XCTAssertEqual(actual * abs(scale), Float(bitPattern: inverse))
                XCTAssertEqual(squared * actual, Float(bitPattern: projected) * abs(scale))
            }
        }
    }

    func testMixedJoinSamplesOnlyUseAGridWithinOneTile() {
        let bounds = CGRect(x: 0, y: 0, width: 64, height: 64)
        let info = RBCoverage.StrokeInfo(kind: 0, cap: .butt, join: .miter,
                                         flags: 0, mode: 1, miterLimit: 10, alpha: 1)
        let length = Float(bitPattern: 0x3f62e480)
        let inverse = RBRasterAxis.inverseAxisLength(length, squared: length * length)
        XCTAssertNotEqual(length * inverse, 1)

        func bytes(vertical: Bool, end: Float, bothCaps: Bool) -> Int {
            func point(_ x: Float, _ join: Int16) -> RBStroke.LinePoint {
                let position = vertical ? SIMD2(16, x) : SIMD2(x, 16)
                return .init(position: position, radius: 3, alpha: 1, join: join)
            }
            let points = [point(end - 2, bothCaps ? -3 : 1), point(end - length, 1),
                          point(end, 1), point(end + 2, -3)]
            return RBStroke.Raster(points, info: info, basis: .identity,
                                   viewport: bounds, clip: bounds).additionalByteCount
        }
        for vertical in [false, true] {
            // One record, two direction words, six longitudinal centers
            // and a 6 by 8 grid for the differing transverse endpoints.
            XCTAssertEqual(bytes(vertical: vertical, end: 24, bothCaps: false),
                           16 + (2 + 6 + 6 * 8) * 4)
            // A grid must never reuse the rounded origin of another tile.
            XCTAssertEqual(bytes(vertical: vertical, end: 32, bothCaps: false), 16)
            for end: Float in [24, 32] {
                // Equal cap widths only need nine plus eight samples.
                XCTAssertEqual(bytes(vertical: vertical, end: end, bothCaps: true),
                               16 + (2 + 9 + 8) * 4)
            }
        }
    }

    func testAxisSamplesStayBoundedByStrokeWidth() {
        func bytes(width: Int, smooth: Bool = false, diagonal: Bool = false) -> Int {
            let bounds = CGRect(x: 0, y: 0, width: width, height: 32)
            let info = RBCoverage.StrokeInfo(kind: 0, cap: .butt, join: .miter,
                                             flags: 0, mode: smooth ? 0 : 1, miterLimit: 10, alpha: 1)
            func point(_ x: Int, _ y: Int, _ join: Int16) -> RBStroke.LinePoint {
                .init(position: SIMD2(Float(x), Float(y)), radius: 3, alpha: 1, join: join)
            }
            let points = [point(0, 16, -3), point(8, 16, 1),
                          point(width - 8, diagonal ? 24 : 16, 1), point(width, 16, -3)]
            let raster = RBStroke.Raster(points, info: info, basis: .identity,
                                         viewport: bounds, clip: bounds)
            return raster.additionalByteCount
        }

        // One record, five samples per end and eight across the line.
        XCTAssertEqual(bytes(width: 64), 16 + (5 + 5 + 8) * 4)
        XCTAssertEqual(bytes(width: 8192), bytes(width: 64))
        XCTAssertEqual(bytes(width: 64, smooth: true), 0)
        XCTAssertEqual(bytes(width: 64, diagonal: true), 0)
    }

    func testTypedStrokeCopyRetainsNestedPathAndIndependentHeapPayloads() throws {
        let (path, style, _) = Self.scene(12)
        var source: RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Color>? = .init(
            coverage: .init(path: path.strokedPath(style), style: .init()),
            fill: .init(value: .init(SIMD4(0.3, 0.7, 0.5, 0.8), colorSpace: .sRGB)),
            transform: .init(translationX: 5, y: 7), clip: nil)
        weak let context = source!.coverage.path.context
        let builder = RBDisplayList.Builder()
        builder.setProfile(.init(rawValue: 2))
        let copy = try XCTUnwrap(source!.copy(using: builder)
            as? RBDisplayList.GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color>)
        XCTAssertEqual(copy.headerFlags & 0x80, 0x80)
        XCTAssertTrue(copy.coverage.path.path.context === context)
        XCTAssertEqual(copy.coverage.cachedBounds, .infinite)
        let cached = copy.bounds(flags: [])
        XCTAssertNotEqual(copy.coverage.cachedBounds, .infinite)
        let other = RBDisplayList.Builder()
        other.setProfile(.init(rawValue: 2))
        let second = try XCTUnwrap(copy.copy(using: other)
            as? RBDisplayList.GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color>)
        XCTAssertNotEqual(copy.coverage.path.transform, second.coverage.path.transform)
        XCTAssertNotEqual(copy.coverage.path.dash.baseAddress, second.coverage.path.dash.baseAddress)
        XCTAssertEqual(Array(copy.coverage.path.dash), Array(second.coverage.path.dash))
        XCTAssertEqual(copy.coverage.cachedBounds, second.coverage.cachedBounds)
        XCTAssertEqual(second.bounds(flags: []), cached)
        source = nil
        copy.destroy()
        XCTAssertNotNil(context)
        XCTAssertNotNil(second.coverage.lines(transform: .identity, clip: RBRect(CGRect(x: 0, y: 0, width: 64, height: 64))))
        second.destroy()
        XCTAssertNil(context)
        withExtendedLifetime((builder, other)) {}
    }

    func testTypedStrokeGeneratesCompleteFrozenPointBuffersAndDrawBounds() throws {
        for fixture in try fixtures() {
            let (path, style, transform) = Self.scene(fixture.scene)
            let builder = RBDisplayList.Builder()
            builder.setProfile(.init(rawValue: 2))
            let coverage: RBCoverage.Stroke<RBCoverage.StrokeablePath>
            if fixture.scene % 40 < 20 {
                coverage = try XCTUnwrap(.init(path: path, style: style, mode: 1, heap: builder.heap))
            } else {
                let item = RBDisplayList.GenericItem(coverage: RBCoverage.Path(path: path.strokedPath(style),
                    style: .init(eoFill: fixture.scene % 20 / 5 == 3, antialiased: fixture.scene % 20 / 5 % 2 == 0)),
                    fill: RBFill.Color(value: .init(SIMD4(0.3, 0.7, 0.5, 0.8), colorSpace: .sRGB)),
                    transform: .identity, clip: nil)
                coverage = try XCTUnwrap((item.copy(using: builder)
                    as? RBDisplayList.GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color>)?.coverage)
            }
            let clip = CGRect(x: fixture.clip[0], y: fixture.clip[1], width: fixture.clip[2], height: fixture.clip[3])
            let basis = RBAffineTransform(x: SIMD2(Double(transform.a), Double(transform.b)),
                y: SIMD2(Double(transform.c), Double(transform.d)), origin: .zero)
            let points = RBStrokeLines(lineCap: coverage.cap, pixelScale: basis.scale(),
                transform: basis, miterLimit: coverage.miterLimit)
            // The captured receiver's final tangent precedes any callback in
            // clipped tails. Supply that input explicitly; it is not a default.
            points.tangent(SIMD2(-1, 1), 1)
            XCTAssertTrue(coverage.generate(to: points, transform: transform, clip: RBRect(clip)))
            points.finishSubpath()
            XCTAssertEqual(points.points.withUnsafeBytes { Data($0) }, fixture.points, "scene \(fixture.scene)")
            if let folder = ProcessInfo.processInfo.environment["VUI_STROKE_TASK_CAPTURE_DIRECTORY"] {
                try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                try points.points.withUnsafeBytes { Data($0) }.write(to: URL(fileURLWithPath: folder).appendingPathComponent("points-\(fixture.scene).bin"))
            }
            let bounds = RBBounds(points.drawBounds)
            XCTAssertEqual([Int(bounds.origin.x), Int(bounds.origin.y), Int(bounds.size.x), Int(bounds.size.y)],
                           fixture.bounds, "scene \(fixture.scene)")
            XCTAssertEqual(points.hasJoins, fixture.instances.count == 3)
            withExtendedLifetime(builder) {}
        }
    }

    @MainActor
    func testStrokeColorCommandsAndCompleteImagesReachGPU() async throws {
        let device = try await makeScopedGraphicsDevice()
        var retainedResources: RenderDeviceResources?
        defer { withExtendedLifetime(retainedResources) {} }
        let url = try XCTUnwrap(Bundle.module.url(forResource: "stroke_task", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Unable to decompress complete Stroke images")
        }
        let references = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        for fixture in try fixtures() {
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
            commands.captureVertices = true
            let size = CGSize(width: 64, height: 64)
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                contentScaleFactor: 1, resolution: size, commandBuffer: commands))
            retainedResources = context.deviceResources
            context.clear(with: .clear)
            let frame = context.drawingBackend.renderFrame
            let pass = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
                backdrop: context.backdrop, viewport: context.viewport, deviceResources: context.deviceResources,
                uploadBufferArena: context.uploadBufferArena, initialState: .clear, extraAttachments: [.coverage, .depthStencil]))
            let params = RBRenderParams(frame: frame, commandBuffer: commands, deviceResources: context.deviceResources,
                uploadBufferArena: context.uploadBufferArena, format: context.backdrop.pixelFormat, size: SIMD2(64, 64))
            XCTAssertTrue(pass.renderPlane(rect: CGRect(origin: .zero, size: size), transform: pass.pixelToClip,
                color: SIMD4(0, Float(Float16(bitPattern: 0x3844)), 1, 1), bounds: CGRect(origin: .zero, size: size),
                scissor: SIMD4(0, 0, 64, 64)))
            pass.depth = 2
            pass.bounds = RBBounds(RBRect(CGRect(x: fixture.clip[0], y: fixture.clip[1], width: fixture.clip[2], height: fixture.clip[3])))
            let (path, style, transform) = Self.scene(fixture.scene)
            func record() throws {
                let heap = RBHeap.Storage.make(inlineCapacity: 1024)
                let coverage = try XCTUnwrap(RBCoverage.Stroke<RBCoverage.StrokeablePath>(path: path, style: style,
                    mode: fixture.scene % 40 < 20 ? 1 : UInt8(fixture.scene % 20 / 5 % 2), heap: heap))
                var color = RBFill.Color(value: .init(SIMD4(0.3, 0.7, 0.5, 0.8), colorSpace: .sRGB))
                color.value.components.w = Float(Float16(0.8) * Float16(0.73))
                XCTAssertTrue(RBStroke.render(coverage: coverage, transform: transform, color: color, in: pass, params: params))
                withExtendedLifetime(heap) {}
            }
            try record()
            let operations = Array(try XCTUnwrap(pass.queue).operations.dropFirst())
            XCTAssertEqual(operations.map { [$0.state.x, $0.state.y] }, fixture.states, "scene \(fixture.scene)")
            XCTAssertEqual(operations.last?.buffers.count, 1)
            XCTAssertEqual(pass.bufferBindings[1].identifier, 0)
            pass.finish()
            let done = expectation(description: "Stroke completion")
            commands.addCompletedHandler { _ in done.fulfill() }
            XCTAssertNoThrow(try commands.commit())
            await fulfillment(of: [done], timeout: 15)
            // Queued operations use logical buffer IDs. Compare the globals
            // submitted with the stroke draw, including the portable raster inputs.
            let constants = commands.encoders.flatMap(\.drawFragmentConstantUpdates).compactMap { $0 }
            var expectedGlobals = fixture.globals
            let cap: UInt32 = style.lineCap == .butt ? 2 : style.lineCap == .square ? 1 : 0
            withUnsafeBytes(of: cap) { expectedGlobals.append(contentsOf: $0) }
            withUnsafeBytes(of: SIMD4<Float>(64, 64, 0, 0)) { expectedGlobals.append(contentsOf: $0) }
            let submitted = try XCTUnwrap(constants.first {
                $0.count == expectedGlobals.count + 4 && $0.starts(with: expectedGlobals)
            }, "scene \(fixture.scene)")
            let offset = submitted.suffix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            XCTAssertTrue(offset == 0 || offset == fixture.points.count)
            let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
            let expected = references.subdata(in: fixture.scene * 16384..<(fixture.scene + 1) * 16384)
            let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
            XCTAssertLessThanOrEqual(maximum, 2, "scene \(fixture.scene)")
            if let folder = ProcessInfo.processInfo.environment["VUI_STROKE_TASK_CAPTURE_DIRECTORY"] {
                let directory = URL(fileURLWithPath: folder)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Data(pixels).write(to: directory.appendingPathComponent("\(fixture.scene).rgba"))
            }
        }
    }

    @MainActor
    func testRecordedPublicStrokeAndStrokedFillUseTypedTasks() async throws {
        let device = try await makeScopedGraphicsDevice()
        var retainedResources: RenderDeviceResources?
        defer { withExtendedLifetime(retainedResources) {} }
        let url = try XCTUnwrap(Bundle.module.url(forResource: "stroke_task", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Unable to decompress complete Stroke images")
        }
        let references = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        for test in 0..<120 {
            let replay = test < 80
            let index = replay ? test : (test - 80 < 20 ? test - 80 : test - 60)
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
            commands.captureVertices = true
            let size = CGSize(width: 64, height: 64)
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                contentScaleFactor: 1, resolution: size, commandBuffer: commands))
            retainedResources = context.deviceResources
            context.clear(with: .clear)
            var recorder = replay ? context.recordingContext(size: size) : context
            // Direct recording selects mode one for this fixture.
            recorder.environment.pathStrokeAntialiasing = false
            if index >= 40 { recorder.scaleBy(x: 2, y: 2) }
            recorder.fill(Path(CGRect(origin: .zero, size: size)), with:
                .color(.init(.sRGB, red: 0, green: Double(Float16(bitPattern: 0x3844)), blue: 1)),
                style: .init(antialiased: false))
            recorder.clip(to: Path(CGRect(x: 7, y: 9, width: 35, height: 31)), style: .init(antialiased: false))
            let (path, style, transform) = Self.scene(index % 40)
            recorder.concatenate(transform)
            recorder.opacity = 0.73
            let color = Color(.sRGB, red: 0.3, green: 0.7, blue: 0.5, opacity: 0.8)
            if index % 40 < 20 {
                recorder.stroke(path, with: .color(color), style: style)
            } else {
                recorder.fill(path.strokedPath(style), with: .color(color),
                    style: .init(eoFill: index % 20 / 5 == 3, antialiased: index % 20 / 5 % 2 == 0))
            }
            let contents = recorder.recording?.moveContents()
            contents?.draw(in: context)
            context.finish()
            let done = expectation(description: "Recorded Stroke completion")
            commands.addCompletedHandler { _ in done.fulfill() }
            XCTAssertNoThrow(try commands.commit())
            await fulfillment(of: [done], timeout: 15)
            let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
            let expected = references.subdata(in: index * 16384..<(index + 1) * 16384)
            let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
            XCTAssertLessThanOrEqual(maximum, 2, "recorded scene \(index)")
            if let folder = ProcessInfo.processInfo.environment["VUI_STROKE_TASK_CAPTURE_DIRECTORY"] {
                let directory = URL(fileURLWithPath: folder)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Data(pixels).write(to: directory.appendingPathComponent("public-\(test).rgba"))
            }
            XCTAssertTrue(commands.descriptors.contains {
                $0.colorAttachments.count > 1 && $0.colorAttachments[1].renderTarget?.pixelFormat == .rg16Float
            }, "coverage attachment scene \(index), replay \(replay)")
            XCTAssertTrue(commands.encoders.contains { encoder in
                zip(encoder.indexDraws, encoder.indexBindings).contains { $0.0.count == 4 && $0.1.2 > 1 }
            }, "typed task scene \(index)")
            withExtendedLifetime(contents) {}
        }
    }

    func testStrokeAdmissionAgreesWithFullPointGeneration() throws {
        let heap = RBHeap.Storage.make(inlineCapacity: 512)
        defer { withExtendedLifetime(heap) {} }
        let clips = [
            RBRect(CGRect(x: 0, y: 0, width: 64, height: 64)),
            RBRect(CGRect(x: 12, y: 9, width: 3, height: 7)),
            RBRect(CGRect(x: 200, y: 200, width: 10, height: 10))
        ]
        for index in 0..<80 {
            let (path, style, transform) = Self.scene(index)
            let coverage = try XCTUnwrap(RBCoverage.Stroke<RBCoverage.StrokeablePath>(
                path: path, style: style, mode: UInt8(index % 40 / 20), heap: heap))
            for clip in clips {
                let expected = coverage.lines(transform: transform, clip: clip) != nil
                XCTAssertTrue(expected, "scene \(index)")
                XCTAssertEqual(coverage.canGenerateLines(transform: transform, clip: clip), expected)
            }
            let singular = CGAffineTransform(scaleX: 0, y: 1)
            XCTAssertNil(coverage.lines(transform: singular, clip: clips[0]))
            XCTAssertFalse(coverage.canGenerateLines(transform: singular, clip: clips[0]))
        }
    }

    func testClosedContourFinishPreservesFrozenPointsAndEnablesJoinDraw() throws {
        var path = Path()
        for (index, vertices) in [[CGPoint(x: 8, y: 16), CGPoint(x: 24, y: 8), CGPoint(x: 40, y: 16), CGPoint(x: 52, y: 28)],
                                 [CGPoint(x: 12, y: 44), CGPoint(x: 28, y: 36), CGPoint(x: 44, y: 44), CGPoint(x: 56, y: 56)]].enumerated() {
            path.move(to: vertices[0])
            for p in vertices.dropFirst() { path.addLine(to: p) }
            if index == 0 { path.closeSubpath() }
        }
        let style = StrokeStyle(lineWidth: 6, lineCap: .butt, lineJoin: .round, dash: [7, 5], dashPhase: 1)
        let heap = RBHeap.Storage.make(inlineCapacity: 512)
        let coverage = try XCTUnwrap(RBCoverage.Stroke<RBCoverage.StrokeablePath>(path: path, style: style, mode: 0, heap: heap))
        let result = try XCTUnwrap(coverage.lines(transform: .identity, clip: RBRect(CGRect(x: 0, y: 0, width: 64, height: 64))))
        let index = GraphicsContextMultiContourLengthReferences.pointIndices[(39 - 2) * 2]
        let expected = try XCTUnwrap(Data(base64Encoded: GraphicsContextMultiContourLengthReferences.points[index]))
        XCTAssertEqual(result.points.withUnsafeBytes { Data($0) }, expected)
        XCTAssertTrue(result.hasJoins)
        withExtendedLifetime(heap) {}
    }

    private static func scene(_ scene: Int) -> (Path, StrokeStyle, CGAffineTransform) {
        let index = scene % 20 / 5
        let transforms: [CGAffineTransform] = [.identity,
            .init(a: 1.5, b: 0, c: 0, d: 1.5, tx: -2.25, ty: 1.5),
            .init(a: 0, b: 1, c: -1, d: 0, tx: 48.25, ty: -1.5),
            .init(a: 1.5, b: 0, c: 0, d: 0.75, tx: 2.25, ty: 5.5),
            .init(a: 0.875, b: 0.125, c: 0.25, d: 1, tx: 3.25, ty: -2.5)]
        let transform = transforms[scene % 5].concatenating(.init(scaleX: scene >= 40 ? 2 : 1, y: scene >= 40 ? 2 : 1))
        var path = Path()
        path.move(to: CGPoint(x: 3.25, y: 12.5))
        path.addQuadCurve(to: CGPoint(x: 21.5, y: 25.25), control: CGPoint(x: 22, y: 2.75))
        path.addCurve(to: CGPoint(x: 35.75, y: 13.5), control1: CGPoint(x: 17, y: 36), control2: CGPoint(x: 39.25, y: 34))
        if index == 3 { path.closeSubpath() }
        let style = StrokeStyle(lineWidth: index == 2 ? 7.25 : 3.5,
            lineCap: [.butt, .round, .square, .round][index], lineJoin: [.miter, .bevel, .round, .miter][index],
            miterLimit: index == 3 ? 2.5 : 10, dash: index >= 2 ? [3.25, 1.75, 2.5] : [], dashPhase: index >= 2 ? -1.25 : 0)
        return (path, style, transform)
    }
}

// Keep the complete point consumer as an independent admission control.
private extension RBCoverage.Stroke where Path == RBCoverage.StrokeablePath {
    func lines(transform: CGAffineTransform, clip: RBRect) -> RBStrokeLines? {
        let basis = RBAffineTransform(x: SIMD2(Double(transform.a), Double(transform.b)),
                                     y: SIMD2(Double(transform.c), Double(transform.d)), origin: .zero)
        let consumer = RBStrokeLines(lineCap: cap, pixelScale: basis.scale(), transform: basis, miterLimit: miterLimit)
        guard generate(to: consumer, transform: transform, clip: clip) else { return nil }
        consumer.finishSubpath()
        return consumer
    }
}
