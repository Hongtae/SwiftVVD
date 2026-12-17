import Foundation
import Dispatch
import Synchronization
import XCTest
import VVD
@testable import VUI

final class GraphicsContextRecordingTests: XCTestCase {
    private let size = CGSize(width: 64, height: 48)

    private func recording(scale: CGFloat = 1, environment: EnvironmentValues = .init(),
                           resources: SceneResources = SceneResources(),
                           queue: CommandQueue? = nil) -> GraphicsContext {
        GraphicsContext(recording: RBDisplayList(viewport: CGRect(origin: .zero, size: size)),
            environment: environment, inputs: .init(sceneResources: resources,
                viewport: CGRect(origin: .zero, size: size * scale),
                contentScaleFactor: scale, resourceCommandQueue: queue))
    }

    private func device() throws -> GraphicsDeviceContext {
        #if canImport(Metal)
        return try XCTUnwrap(makeGraphicsDeviceContext(api: .metal))
        #else
        throw XCTSkip("Metal is required for resource rasterization and readback")
        #endif
    }

    func testStateCopiesAppendToOneRootAndPublishTheirSharedClipTogether() throws {
        for scene in [0, 6, 14] {
            for mode in 0..<6 {
                var context = recording()
                context.clipToLayer(opacity: 0.61, options: scene & 2 != 0 ? .inverse : []) { child in
                    child.opacity = 0.73
                    child.translateBy(x: 1.25, y: -0.75)
                    if scene & 4 != 0 {
                        child.clip(to: Path(ellipseIn: CGRect(x: 4, y: 3, width: 10, height: 10)))
                    }
                    let shader = Shader(function: ShaderFunction(library: ShaderLibrary(data: Data([0])),
                        name: scene < 8 ? "distortion" : "layer"),
                        arguments: [.float2(0.75, -0.5), .float(0.625)])
                    let border = CGSize(width: 1.5, height: 2.25)
                    child.addFilter(scene < 8 ? .distortionShader(shader, maxSampleOffset: border) :
                        .layerShader(shader, maxSampleOffset: border))
                    child.fill(Path(CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25)),
                               with: .color(.red), style: .init(antialiased: false))
                }
                let list = try XCTUnwrap(context.recording)
                let contents = try XCTUnwrap(list.builder.contents)
                let root = contents.rootLayer
                XCTAssertTrue(root.isEmpty)
                context.fill(Path(CGRect(x: 1, y: 2, width: 20, height: 18)), with: .color(.red))
                let red = try XCTUnwrap(root.singleItem)
                var alias = context
                switch mode {
                case 2: alias.opacity = 0.375
                case 3: alias.translateBy(x: 2, y: -1)
                case 4:
                    alias.opacity = 0.375
                    alias.opacity = 1
                case 5:
                    alias.translateBy(x: 2, y: -1)
                    alias.transform = .identity
                default: break
                }
                XCTAssertTrue(alias.storage.shared === context.storage.shared)
                XCTAssertTrue(alias.recording === list)
                XCTAssertEqual(alias.storage === context.storage, mode < 2)
                XCTAssertEqual(alias.storage.state == context.storage.state, mode < 2)
                if mode == 0 {
                    context.fill(Path(CGRect(x: 4, y: 5, width: 15, height: 12)), with: .color(.blue))
                } else {
                    alias.fill(Path(CGRect(x: 4, y: 5, width: 15, height: 12)), with: .color(.blue))
                }
                let blue = try XCTUnwrap(root.lastItem)
                XCTAssertEqual(root.items.count, 2)
                XCTAssertTrue(root.firstItem === red)
                XCTAssertTrue(red.next === blue)
                XCTAssertNotNil(red.clip)
                XCTAssertTrue(red.clip === blue.clip)
                XCTAssertEqual(blue.state.opacity, mode == 2 ? 0.375 : 1)
                XCTAssertEqual(blue.state.transform, mode == 3 ?
                    .init(translationX: 2, y: -1) : .identity)
                XCTAssertEqual(context.opacity, 1)
                XCTAssertEqual(context.transform, .identity)
                let moved = list.moveContents()
                XCTAssertNil(list.builder.contents)
                XCTAssertTrue(moved.contents === contents)
                XCTAssertTrue(moved.rootLayer === root)
                XCTAssertEqual(moved.items.count, 2)
                XCTAssertTrue(moved.items[0] === red)
                XCTAssertTrue(moved.items[1] === blue)
                withExtendedLifetime((context, alias, list, moved)) {}
            }
        }
    }

    func testRetainedRootMovesWithoutRetainingItsBuilderOrCopiedState() throws {
        final class Branch {
            var context: GraphicsContext?
        }
        let branch = Branch()
        var moved: RBMovedDisplayListContents?
        weak var builder: RBDisplayList.Builder?
        weak var source: RBDisplayList?
        weak var contents: RBDisplayList.Contents?
        weak var layer: RBDisplayList.Layer?
        func produce() throws {
            let original = recording()
            let list = try XCTUnwrap(original.recording)
            XCTAssertNil(list.builder.contents)
            original.fill(Path(CGRect(x: 2, y: 3, width: 7, height: 5)), with: .color(.red))
            builder = list.builder
            source = list
            contents = list.builder.contents
            layer = list.builder.contents?.rootLayer
            var copy = original
            copy.translateBy(x: 4, y: 6)
            XCTAssertEqual(list.ownedStateCount, 1)
            moved = list.moveContents()
            XCTAssertTrue(moved?.contents === contents)
            XCTAssertTrue(moved?.contents?.rootLayer === layer)
            XCTAssertNil(list.builder.contents)
            branch.context = copy
        }
        try produce()
        XCTAssertNotNil(source)
        XCTAssertNotNil(builder)
        func releaseBranch() { branch.context = nil }
        releaseBranch()
        XCTAssertNil(source)
        XCTAssertNil(builder)
        XCTAssertNotNil(contents)
        XCTAssertNotNil(layer)

        func replay() throws {
            var destination = recording()
            destination.translateBy(x: 8, y: 9)
            try XCTUnwrap(moved).draw(in: destination)
            let result = try XCTUnwrap(destination.recording).moveContents()
            XCTAssertEqual(result.items.count, 1)
            XCTAssertEqual(result.boundingRect, CGRect(x: 10, y: 12, width: 7, height: 5))
            XCTAssertEqual(moved?.boundingRect, CGRect(x: 2, y: 3, width: 7, height: 5))
            XCTAssertFalse(result.contents === moved?.contents)
        }
        try replay()
        func releaseContents() { moved = nil }
        releaseContents()
        XCTAssertNil(contents)
        XCTAssertNil(layer)
    }

    func testMovingAndReusingTheSourceKeepsEarlierRootSnapshotsIndependent() throws {
        let context = recording()
        let list = try XCTUnwrap(context.recording)
        let empty = list.moveContents()
        XCTAssertTrue(empty.isEmpty)
        XCTAssertNil(empty.contents)
        context.fill(Path(CGRect(x: 1, y: 2, width: 3, height: 4)), with: .color(.red))
        let firstRoot = try XCTUnwrap(list.builder.contents)
        let snapshot = list.items
        let moved = list.moveContents()
        context.fill(Path(CGRect(x: 12, y: 13, width: 5, height: 6)), with: .color(.blue))
        XCTAssertFalse(list.builder.contents === firstRoot)
        XCTAssertTrue(moved.contents === firstRoot)
        XCTAssertEqual(snapshot.count, 1)
        XCTAssertEqual(moved.boundingRect, CGRect(x: 1, y: 2, width: 3, height: 4))
        XCTAssertEqual(list.boundingRect, CGRect(x: 12, y: 13, width: 5, height: 6))
        // Replaying a mutable list into itself consumes its original value
        // snapshot even though the destination appends to that same root.
        list.draw(in: context)
        XCTAssertEqual(list.items.count, 2)
        XCTAssertEqual(snapshot.count, 1)
        XCTAssertEqual(moved.items.count, 1)
    }

    func testReplayKeepsCapturedEnvironmentWithoutMutatingReceiverOrCopies() throws {
        for opacity in [1.0, 0.5] {
            var dark = EnvironmentValues()
            dark.colorScheme = .dark
            var source = recording(environment: dark)
            source.opacity = opacity
            source.fill(Path(CGRect(x: 4, y: 4, width: 12, height: 12)), with: .color(.red))
            let contents = try XCTUnwrap(source.recording).moveContents()
            var light = EnvironmentValues()
            light.colorScheme = .light
            let receiver = recording(environment: light)
            let sibling = receiver

            contents.draw(in: receiver)

            XCTAssertEqual(receiver.environment.colorScheme, .light)
            XCTAssertEqual(sibling.environment.colorScheme, .light)
            let item = try XCTUnwrap(receiver.recording?.items.first)
            XCTAssertEqual(item.state.environment.colorScheme, .dark)
            XCTAssertEqual(item.state.opacity, opacity)
            XCTAssertEqual(source.environment.colorScheme, .dark)
        }
    }

    func testRerecordingComposesEachStyleTransformAndKeepsCopyOwnership() throws {
        var source = recording()
        let sourceMatrix = CGAffineTransform(a: 1.5, b: 0, c: 0, d: 0.75, tx: 8, ty: 6)
        source.transform = sourceMatrix
        source.addFilter(.shadow(color: .black, radius: 2, x: 3, y: 2))
        source.fill(Path(CGRect(x: 8, y: 8, width: 8, height: 8)), with: .color(.red))
        var branch = source
        branch.translateBy(x: 5, y: 3)
        branch.addFilter(.blur(radius: 0.75))
        branch.fill(Path(CGRect(x: 24, y: 8, width: 8, height: 8)), with: .color(.green))
        source.fill(Path(CGRect(x: 40, y: 8, width: 8, height: 8)), with: .color(.blue))

        let list = try XCTUnwrap(source.recording)
        let original = list.items
        let sourceShadow = try XCTUnwrap(original[0].state.style)
        let sourceBlur = try XCTUnwrap(original[1].state.style)
        XCTAssertTrue(sourceShadow === original[2].state.style)
        XCTAssertTrue(sourceBlur.next === sourceShadow)
        XCTAssertEqual(sourceShadow.transform, sourceMatrix)
        XCTAssertEqual(sourceBlur.transform, CGAffineTransform(a: 1.5, b: 0, c: 0, d: 0.75, tx: 15.5, ty: 8.25))

        let receiverMatrix = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 96, ty: 0)
        let shadowMatrix = CGAffineTransform(a: 0, b: 1.5, c: -0.75, d: 0, tx: 90, ty: 8)
        let blurMatrix = CGAffineTransform(a: 0, b: 1.5, c: -0.75, d: 0, tx: 87.75, ty: 15.5)
        for moved in [false, true] {
            let contents: any RBDisplayListContents = moved ? list.moveContents() : list
            for receiverEffect in [false, true] {
                var receiver = recording()
                receiver.transform = receiverMatrix
                if receiverEffect { receiver.addFilter(.blur(radius: 2)) }
                let outer = receiver.storage.state.pointee.style
                contents.draw(in: receiver)
                XCTAssertTrue(receiver.storage.state.pointee.style === outer)
                let copy = try XCTUnwrap(receiver.recording).moveContents()
                XCTAssertEqual(copy.items.count, 3)
                let firstHead = try XCTUnwrap(copy.items[0].state.style)
                let middleHead = try XCTUnwrap(copy.items[1].state.style)
                XCTAssertTrue(firstHead === copy.items[2].state.style)
                let shadow = firstHead
                let blur = middleHead
                XCTAssertFalse(shadow === sourceShadow)
                XCTAssertFalse(blur === sourceBlur)
                XCTAssertEqual(shadow.transform, shadowMatrix)
                XCTAssertEqual(blur.transform, blurMatrix)
                XCTAssertEqual(blur.next?.transform, shadowMatrix)
                XCTAssertEqual(copy.items[0].state.transform, shadowMatrix)
                XCTAssertEqual(copy.items[1].state.transform, blurMatrix)
                XCTAssertEqual(copy.items[2].state.transform, shadowMatrix)
                if receiverEffect {
                    XCTAssertFalse(firstHead === outer)
                    XCTAssertEqual(shadow.next?.transform, receiverMatrix)
                    XCTAssertEqual(blur.next?.next?.transform, receiverMatrix)
                    XCTAssertEqual(outer?.transform, receiverMatrix)
                    XCTAssertNil(outer?.next)
                }
                XCTAssertNil(receiver.storage.state.pointee.style)

                contents.draw(in: receiver)
                let repeated = try XCTUnwrap(receiver.recording).moveContents()
                XCTAssertFalse(repeated.items[0].state.style === firstHead)
                XCTAssertTrue(repeated.items[0].state.style === repeated.items[2].state.style)
                XCTAssertEqual(sourceShadow.transform, sourceMatrix)
                XCTAssertEqual(sourceBlur.transform, branch.transform)
            }
        }
    }

    private func live(_ queue: CommandQueue, environment: EnvironmentValues = .init(),
                      scale: CGFloat = 1, offset: CGPoint = .zero) throws -> GraphicsContext {
        try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: environment,
            viewport: CGRect(origin: CGPoint(x: 2, y: 3), size: size * scale),
            contentOffset: offset, contentScaleFactor: scale,
            resolution: CGSize(width: size.width * scale + 2, height: size.height * scale + 3),
            commandBuffer: XCTUnwrap(queue.makeCommandBuffer())))
    }

    private func pixels(_ texture: Texture, device: GraphicsDeviceContext) throws -> [UInt8] {
        let data = try XCTUnwrap(device.makeCPUAccessible(texture: texture))
        return Array(UnsafeRawBufferPointer(start: try XCTUnwrap(data.contents()),
            count: texture.width * texture.height * 4))
    }

    private func render(_ contents: RBDisplayListContents, device: GraphicsDeviceContext,
                        queue: CommandQueue) throws -> [UInt8] {
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
            environment: .init(), viewport: CGRect(origin: .zero, size: size),
            contentOffset: .zero, contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        context.clear(with: .clear)
        contents.draw(in: context)
        let done = expectation(description: "independent recording replay")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        return try pixels(context.backdrop, device: device)
    }

    func testGeometryStylesLayersAndClipsRecordWithoutGraphicsResources() throws {
        let root = recording(scale: 2)
        XCTAssertNil(root.storage.backend)
        XCTAssertNil(root.storage.inputs.resourceCommandQueue)
        var branch = root
        branch.addFilter(.shadow(color: .black, radius: 2, x: 3, y: 2))
        branch.fill(Path(CGRect(x: 10, y: 10, width: 8, height: 6)),
            with: .color(.sRGBLinear, red: 1, green: 0, blue: 0))
        XCTAssertTrue(branch.storage.shared === root.storage.shared)
        XCTAssertNotEqual(branch.storage.state, root.storage.state)
        XCTAssertNil(root.storage.state.pointee.style)
        let styled = try XCTUnwrap(root.recording).moveContents()
        let predicate = RBDisplayListPredicate()
        predicate.addCondition(fillColor: SIMD4(1, 0, 0, -32768), colorSpace: .linearSRGB)
        XCTAssertFalse(predicate.copyFilteredDisplayList(styled).isEmpty)

        root.drawLayer { layer in
            XCTAssertNil(layer.storage.backend)
            layer.clip(to: Path(CGRect(x: 2, y: 3, width: 5, height: 4)))
            layer.fill(Path(CGRect(x: 0, y: 0, width: 10, height: 10)), with: .color(.blue))
        }
        let layers = try XCTUnwrap(root.recording).moveContents()
        XCTAssertEqual(layers.boundingRect, CGRect(x: 2, y: 3, width: 5, height: 4))
        guard case let .layer(children, _) = layers.items.first?.contents else {
            return XCTFail("The ordinary layer must retain its own contents")
        }
        XCTAssertEqual(children.items.count, 1)
        XCTAssertEqual(children.items[0].state.clips.count, 1)
        let destination = recording(scale: 3)
        layers.draw(in: destination)
        XCTAssertEqual(destination.recording?.boundingRect, layers.boundingRect)
    }

    func testRecordingCopiesKeepInputsAfterTheLiveFrameIsReleased() throws {
        let device = try device()
        let queue = try XCTUnwrap(device.renderQueue())
        weak var backend: RenderBackend?
        weak var liveStorage: GraphicsContext.Storage?
        weak var targets: RenderTargetSet?
        var result: GraphicsContext!
        func produce() throws {
            let source = try live(queue, scale: 2, offset: CGPoint(x: 7, y: -5))
            backend = source.drawingBackend
            liveStorage = source.storage
            targets = source.renderTargets
            result = source.recordingContext(size: CGSize(width: 20, height: 12))
            XCTAssertEqual(result.viewport, source.viewport)
            XCTAssertEqual(result.contentScaleFactor, 2)
            XCTAssertEqual(result.contentOffset, source.contentOffset)
            XCTAssertEqual(result.viewTransform, source.viewTransform)
            XCTAssertTrue(result.sceneResources === source.sceneResources)
        }
        try produce()
        XCTAssertNil(backend)
        XCTAssertNil(liveStorage)
        XCTAssertNil(targets)
        var copy = result!
        copy.opacity = 0.25
        XCTAssertNil(copy.storage.backend)
        XCTAssertEqual(copy.contentOffset, CGPoint(x: 7, y: -5))
        copy.fill(Path(CGRect(x: 1, y: 2, width: 3, height: 4)), with: .color(.red))
        XCTAssertEqual(result.recording?.items.count, 1)
        XCTAssertEqual(result.recording?.items.first?.state.opacity, 0.25)
    }

    func testPublicLayerSharesShapePreparationButRetainsItsOwnCommands() throws {
        let root = recording()
        root.fill(Path(CGRect(x: 0, y: 0, width: 8, height: 8)),
                  with: .color(.clear), style: FillStyle(antialiased: false))
        XCTAssertFalse(root.storage.shared.shape.isAntialiased)
        let shared = root.storage.shared
        root.drawLayer { layer in
            XCTAssertTrue(layer.storage.shared === shared)
            XCTAssertFalse(layer.storage.shared.shape.isAntialiased)
            XCTAssertTrue(layer.recording === root.recording)
            layer.drawLayer { nested in
                XCTAssertTrue(nested.storage.shared === shared)
                XCTAssertFalse(nested.storage.shared.shape.isAntialiased)
                nested.fill(Path(CGRect(x: 1, y: 1, width: 2, height: 2)),
                            with: .color(.white), style: FillStyle(antialiased: true))
            }
            XCTAssertTrue(layer.storage.shared.shape.isAntialiased)
        }
        XCTAssertTrue(root.storage.shared.shape.isAntialiased)
        let result = try XCTUnwrap(root.recording).moveContents()
        XCTAssertEqual(result.items.count, 2)
        guard case let .layer(outer, _) = result.items[1].contents,
              case let .layer(inner, _) = outer.items.first?.contents else {
            return XCTFail("Nested public layers must keep their independent command groups")
        }
        XCTAssertEqual(outer.items.count, 1)
        XCTAssertEqual(inner.items.count, 1)
    }

    func testMovedPrimitiveContentsReleaseRecordingInputsAndOwners() throws {
        weak var storage: GraphicsContext.Storage?
        weak var shared: GraphicsContext.Storage.Shared?
        weak var list: RBDisplayList?
        weak var resources: SceneResources?
        func produce() -> RBMovedDisplayListContents {
            let source = recording()
            storage = source.storage
            shared = source.storage.shared
            list = source.recording
            resources = source.sceneResources
            source.fill(Path(CGRect(x: 1, y: 2, width: 3, height: 4)), with: .color(.red))
            return source.recording!.moveContents()
        }
        let contents = produce()
        XCTAssertNil(storage)
        XCTAssertNil(shared)
        XCTAssertNil(list)
        XCTAssertNil(resources)
        XCTAssertEqual(contents.boundingRect, CGRect(x: 1, y: 2, width: 3, height: 4))
        contents.draw(in: recording())
    }

    func testVectorTextResolvesAndRecordsWithoutADeviceOrFrame() throws {
        let previous = appContext
        appContext = StyleTestAppContext()
        defer { appContext = previous }
        for scale: CGFloat in [1, 2, 3] {
            var environment = EnvironmentValues()
            environment.defaultFontRenderingMode = .vector()
            environment.font = .system(size: 16)
            environment.displayScale = scale
            let context = recording(scale: scale, environment: environment)
            let text = context.resolve(Text(verbatim: "Abc").foregroundColor(.red))
            XCTAssertGreaterThan(text.measure(in: size).width, 20)
            XCTAssertEqual(text.resolved.resolvedText?.scaleFactor, scale)
            context.draw(text, in: CGRect(x: 4, y: 4, width: 56, height: 40))
            let contents = try XCTUnwrap(context.recording).moveContents()
            XCTAssertFalse(contents.isEmpty)
            XCTAssertGreaterThan(contents.boundingRect.width, 0)
            XCTAssertTrue(contents.items.contains { item in
                if case .text(let drawing, _) = item.contents,
                   case .vectorGlyphs = drawing.contents { return true }
                return false
            })
        }
    }

    func testGeneratedImagesResolveAtDisplayScaleAndReplayAfterTheirCallbackIsReleased() throws {
        let device = try device()
        let queue = try XCTUnwrap(device.renderQueue())
        let renderDevice = RBDevice.sharedDevice(queue.device)
        for (scale, releasePaintFirst): (CGFloat, Bool) in
            [(1, false), (2, false), (3, false), (1, true), (2, true), (3, true)] {
            var environment = EnvironmentValues()
            environment.displayScale = scale
            environment.colorScheme = .dark
            var context: GraphicsContext? = recording(scale: 0.5, environment: environment, queue: queue)
            var calls = 0
            final class Token {}
            weak var token: Token?
            weak var callbackStorage: GraphicsContext.Storage?
            weak var texture: AnyObject?
            func produce() throws -> RBMovedDisplayListContents {
                let retained = Token()
                token = retained
                let image = VUI.Image(size: CGSize(width: 12, height: 8)) { child in
                    withExtendedLifetime(retained) {}
                    calls += 1
                    callbackStorage = child.storage
                    XCTAssertNil(child.storage.backend)
                    XCTAssertNotNil(child.recording)
                    XCTAssertEqual(child.contentScaleFactor, scale)
                    XCTAssertEqual(child.clipBoundingRect, CGRect(x: 0, y: 0, width: 12, height: 8))
                    let nested = VUI.Image(size: CGSize(width: 4, height: 3)) { nested in
                        calls += 1
                        nested.fill(Path(CGRect(x: 0, y: 0, width: 4, height: 3)),
                            with: .color(.sRGBLinear, red: 0, green: 1, blue: 0))
                    }
                    child.fill(Path(CGRect(x: 0, y: 0, width: 12, height: 8)),
                        with: .color(.sRGBLinear,
                            red: child.environment.colorScheme == .dark ? 0 : 1, green: 0,
                            blue: child.environment.colorScheme == .dark ? 1 : 0))
                    child.draw(nested, in: CGRect(x: 2, y: 2, width: 4, height: 3))
                }
                let resolved = context!.resolve(image)
                XCTAssertEqual(calls, 2)
                XCTAssertEqual(resolved.size, CGSize(width: 12, height: 8))
                // Direct CPU readback follows submission on the resource queue.
                renderDevice.rbDevice.withQueueContext {}
                let resource = try XCTUnwrap(resolved.texture)
                texture = resource as AnyObject
                XCTAssertEqual(resource.width, Int(12 * scale))
                XCTAssertEqual(resource.height, Int(8 * scale))
                let bytes = try pixels(resource, device: device)
                XCTAssertEqual(Array(bytes.prefix(4)), [0, 0, 255, 255])
                let green = (Int(3 * scale) * resource.width + Int(3 * scale)) * 4
                XCTAssertEqual(Array(bytes[green..<(green + 4)]), [0, 255, 0, 255])
                context!.draw(resolved, in: CGRect(x: 4, y: 4, width: 24, height: 16))
                return context!.recording!.moveContents()
            }
            var contents: RBMovedDisplayListContents? = try produce()
            XCTAssertNil(token)
            XCTAssertNil(callbackStorage)
            XCTAssertNotNil(texture)
            // New command buffers follow production on the host's resource queue.
            let first = try render(contents!, device: device, queue: queue)
            XCTAssertTrue(try render(contents!, device: device, queue: queue) == first)
            XCTAssertEqual(calls, 2)
            if releasePaintFirst {
                context = nil
                XCTAssertNotNil(texture)
                XCTAssertTrue(try render(contents!, device: device, queue: queue) == first)
                contents = nil
            } else {
                contents = nil
                // Shared paint remains usable after the recorded list is released.
                XCTAssertNotNil(texture)
                context = nil
            }
            XCTAssertNil(texture)
        }
    }

    func testNamedBitmapSurvivesRecordingCacheRemovalUntilReplay() throws {
        let device = try makeGraphicsTestDeviceContext()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("recording-\(UUID().uuidString).bundle")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bytes = Data([255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255])
        let source = VVD.Image(width: 2, height: 2, pixelFormat: .rgba8, data: bytes)
        try XCTUnwrap(source.encode(format: .png)).write(to: directory.appendingPathComponent("sample.png"))
        let bundle = try XCTUnwrap(Bundle(url: directory))
        let queue = try XCTUnwrap(device.renderQueue())
        let context = recording(queue: queue)
        let image = VUI.Image("sample.png", bundle: bundle)
        let resolved = context.resolve(image)
        // Resolution preserves the PNG source. The receiving frame owns
        // device preparation, including a replay after the cache is cleared.
        let header = try XCTUnwrap(resolved.resolved.sourceResource as? ImageTexture)
        let bitmap = try XCTUnwrap(header.bitmapSource)
        XCTAssertNil(resolved.texture)
        XCTAssertEqual(bitmap.withUnsafeBytes { Data($0) }, bytes)
        XCTAssertTrue(context.resolve(image).resolved.sourceResource === header)
        XCTAssertEqual(context.sceneResources.cachedTextures.count, 1)
        context.draw(resolved, in: CGRect(x: 4, y: 4, width: 24, height: 16))
        let contents = context.recording!.moveContents()
        context.sceneResources.cachedTextures.removeAll()
        let result = try render(contents, device: device, queue: queue)
        func pixel(_ x: Int, _ y: Int) -> [UInt8] {
            let index = (y * Int(size.width) + x) * 4
            return Array(result[index..<(index + 4)])
        }
        XCTAssertEqual(pixel(3, 4), [0, 0, 0, 0])
        XCTAssertEqual(pixel(6, 6), [255, 0, 0, 255])
        XCTAssertEqual(pixel(25, 6), [0, 255, 0, 255])
        XCTAssertEqual(pixel(6, 17), [0, 0, 255, 255])
        XCTAssertEqual(pixel(25, 17), [255, 255, 255, 255])
        XCTAssertEqual(pixel(28, 19), [0, 0, 0, 0])
    }

    func testLiveAndIndependentContextsProduceTheSameGeneratedImage() throws {
        let device = try device()
        let queue = try XCTUnwrap(device.renderQueue())
        var environment = EnvironmentValues()
        environment.displayScale = 2
        let direct = try live(queue, environment: environment, scale: 0.5,
            offset: CGPoint(x: 20, y: 20))
        let independent = recording(scale: 3, environment: environment, queue: queue)
        var calls = 0
        let image = VUI.Image(size: CGSize(width: 12, height: 8)) { child in
            calls += 1
            XCTAssertEqual(child.contentOffset, .zero)
            XCTAssertNil(child.storage.backend)
            child.fill(Path(CGRect(x: 2, y: 2, width: 6, height: 4)),
                with: .color(.sRGBLinear, red: 1, green: 0, blue: 0))
        }
        let first = direct.resolve(image)
        let second = independent.resolve(image)
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(first.texture as AnyObject? === second.texture as AnyObject?)
        XCTAssertEqual(first.size, second.size)
        XCTAssertEqual(first.size, CGSize(width: 12, height: 8))
        XCTAssertEqual(try pixels(XCTUnwrap(first.texture), device: device),
                       try pixels(XCTUnwrap(second.texture), device: device))
        XCTAssertEqual(direct.commandBuffer.status, .ready)
    }

    func testExistingTextureCanBeRecordedWithoutAResourceQueue() throws {
        let device = try device()
        let bytes = Data(repeating: 255, count: 2 * 2 * 4)
        let source = VVD.Image(width: 2, height: 2, pixelFormat: .rgba8, data: bytes)
        let queue = try XCTUnwrap(device.renderQueue())
        let texture = try XCTUnwrap(source.makeTexture(commandQueue: queue))
        let context = recording()
        let resolved = context.resolve(VUI.Image(decorative: texture, scale: 2))
        XCTAssertEqual(resolved.size, CGSize(width: 1, height: 1))
        context.draw(resolved, in: CGRect(x: 1, y: 2, width: 3, height: 4))
        let contents = context.recording!.moveContents()
        XCTAssertEqual(contents.boundingRect, CGRect(x: 1, y: 2, width: 3, height: 4))
        guard case let .image(saved, _, _) = contents.items.first?.contents else {
            return XCTFail("The existing texture must survive in an image payload")
        }
        XCTAssertTrue(try XCTUnwrap(saved.texture) as AnyObject === texture as AnyObject)
        XCTAssertNil(context.storage.inputs.resourceCommandQueue)
    }

    func testGeneratedImageReturnsWhileTheGPUQueueIsStillBlocked() throws {
        let device = try device()
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        let gate = try XCTUnwrap(device.device.makeSemaphore())
        let unblockQueue = try XCTUnwrap(device.device.makeCommandQueue(flags: .render))
        let unblock = try XCTUnwrap(unblockQueue.makeCommandBuffer())
        unblock.encodeSignalSemaphore(gate, value: 1)
        let blocker = try XCTUnwrap(queue.makeCommandBuffer())
        blocker.encodeWaitSemaphore(gate, value: 1)
        let encoder = try XCTUnwrap(blocker.makeCopyCommandEncoder())
        encoder.endEncoding()
        XCTAssertNoThrow(try blocker.commit())

        let returned = expectation(description: "image resolution returns before GPU completion")
        let header = Mutex<ImageTexture?>(nil)
        DispatchQueue.global().async {
            let size = CGSize(width: 12, height: 8)
            let bounds = CGRect(origin: .zero, size: size)
            let context = GraphicsContext(recording: RBDisplayList(viewport: bounds),
                environment: .init(), inputs: .init(sceneResources: SceneResources(),
                    viewport: bounds, contentScaleFactor: 1, resourceCommandQueue: queue))
            let image = VUI.Image(size: size) { child in
                child.fill(Path(bounds), with: .color(.sRGBLinear, red: 1, green: 0, blue: 0))
            }
            let resolved = context.resolve(image)
            if case let .texture(resource) = resolved.resolved.contents {
                header.withLock { $0 = resource }
            }
            returned.fulfill()
        }
        wait(for: [returned], timeout: 2)
        XCTAssertEqual(blocker.status, .committed)
        // Release the GPU even when the nonblocking assertion fails.
        XCTAssertNoThrow(try unblock.commit())
        // Resolution publishes the header. Accessing its backing is a
        // separate operation that waits for the producer's submission.
        let resource = try XCTUnwrap(header.withLock { $0 })
        RBDevice.sharedDevice(device.device).rbDevice.withQueueContext {}
        let texture = try XCTUnwrap(resource.texture)
        XCTAssertEqual(Array(try pixels(texture, device: device).prefix(4)), [255, 0, 0, 255])
    }
}
