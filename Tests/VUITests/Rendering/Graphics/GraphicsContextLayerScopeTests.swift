import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextLayerScopeTests: XCTestCase {
    private let size = CGSize(width: 32, height: 24)

    private func recording() -> GraphicsContext {
        GraphicsContext(recording: RBDisplayList(viewport: CGRect(origin: .zero, size: size)),
            environment: .init(), inputs: .init(sceneResources: SceneResources(),
                viewport: CGRect(origin: .zero, size: size), contentScaleFactor: 1,
                resourceCommandQueue: nil))
    }

    func testDrawScopeRetainsItsOriginalRecordingWhenTheCallbackThrowsOrReplacesItsValue() throws {
        for replace in [false, true] {
            let root = recording()
            let replacement: GraphicsContext? = replace ? root : nil
            var source: RBDisplayList?
            XCTAssertThrowsError(try root.drawLayer { child in
                source = child.recording
                fill(&child)
                if let replacement { child = replacement }
                throw LayerScopeError.stop
            }) { error in
                guard case LayerScopeError.stop = error else { return XCTFail("Unexpected error") }
            }
            let list = try XCTUnwrap(root.recording)
            XCTAssertEqual(list.items.count, 1)
            XCTAssertTrue(source === list)
            XCTAssertTrue(list.builder.layerState === list.builder.rootLayerState)
            XCTAssertEqual(list.boundingRect, CGRect(x: 4, y: 4, width: 9, height: 7))
            guard case let .layer(contents, frame: nil) = list.items.first?.contents else {
                return XCTFail("Submitted child commands must remain a layer")
            }
            XCTAssertEqual(contents.items.count, 1)
        }
    }

    func testClipScopeSharesPreparationAndAppliesItsMaskWhenTheCallbackThrows() throws {
        for replace in [false, true] {
            var root = recording()
            root.opacity = 0.75
            root.environment.colorScheme = .dark
            let shared = root.storage.shared
            let replacement: GraphicsContext? = replace ? root : nil
            var source: RBDisplayList?
            XCTAssertThrowsError(try root.clipToLayer(opacity: 0.6) { child in
                source = child.recording
                XCTAssertTrue(child.storage.shared === shared)
                XCTAssertEqual(child.opacity, 1)
                XCTAssertEqual(child.environment.colorScheme, .light)
                fill(&child)
                if let replacement { child = replacement }
                throw LayerScopeError.stop
            }) { error in
                guard case LayerScopeError.stop = error else { return XCTFail("Unexpected error") }
            }
            XCTAssertTrue(try XCTUnwrap(source).isEmpty)
            XCTAssertTrue(source === root.recording)
            XCTAssertTrue(source?.builder.layerState === source?.builder.rootLayerState)
            XCTAssertEqual(root.recordedClips.count, 1)
            XCTAssertEqual(root.clipBoundingRect, CGRect(x: 4, y: 4, width: 9, height: 7))
            XCTAssertEqual(root.opacity, 0.75)
        }
    }

    @MainActor
    func testPublicLayerScopesAcrossThrowingReplayAndMSAA() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkPublicLayerScopes(device)
        }
    }

    private func checkPublicLayerScopes(_ device: GraphicsDeviceContext) throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        for input in 0..<47 {
            let compressed = try XCTUnwrap(Data(base64Encoded: scopeReferences[input]))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd)
            else { return XCTFail("Invalid scope reference") }
            let reference = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            var variants: [[UInt8]] = []
            for msaa in [false, true] {
                for recorded in [false, true] {
                    let commands = try XCTUnwrap(queue.makeCommandBuffer())
                    var environment = EnvironmentValues()
                    environment[EnvironmentValues.PlatformColorSchemeKey.self] = .light
                    environment.disableMSAA = !msaa
                    environment = .tracking(environment._plist)
                    var root = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                        environment: environment, viewport: CGRect(origin: .zero, size: size),
                        contentOffset: .zero, contentScaleFactor: 1, resolution: size,
                        commandBuffer: commands))
                    root.clear(with: .clear)
                    if recorded {
                        var source = root.recordingContext(size: size)
                        drawInput(&source, input)
                        source.recording!.moveContents().draw(in: root)
                    } else { drawInput(&root, input) }
                    let target = root.backdrop
                    let done = expectation(description: "layer scope completes")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 10)
                    let pixels = try readGraphicsRGBA8(target, device: device)
                    XCTAssertEqual(pixels.count, reference.count)
                    let maximum = zip(pixels, reference).map { abs(Int($0)-Int($1)) }.max()!
                    XCTAssertLessThanOrEqual(maximum, 2, "input \(input), recorded \(recorded), msaa \(msaa)")
                    variants.append(pixels)
                    if let folder = ProcessInfo.processInfo.environment["VUI_LAYER_SCOPE_CAPTURE_DIRECTORY"] {
                        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                        try Data(pixels).write(to: URL(fileURLWithPath: folder).appendingPathComponent(
                            "input-\(input)-recorded-\(recorded)-msaa-\(msaa).rgba"))
                    }
                }
            }
            for pixels in variants.dropFirst() { XCTAssertEqual(pixels, variants[0], "input \(input)") }
        }
    }

    func testCanvasAndSurfacePreserveCompleteLayerScopeCallbacks() throws {
        try checkCompleteCallbacks(disableHalf: false)
    }

    func testCanvasAndSurfacePreserveCompleteLayerScopeCallbacksWithoutHalfFeatures() throws {
        try checkCompleteCallbacks(disableHalf: true)
    }

    private func checkCompleteCallbacks(disableHalf: Bool) throws {
        var device = try makeGraphicsTestDeviceContext()
        if disableHalf {
            device = GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(device.device,
                features: device.device.features.subtracting([.float16Arithmetic, .float16InputOutput])))
        }
        let output = ProcessInfo.processInfo.environment["VUI_LAYER_SCOPE_CAPTURE_DIRECTORY"]
            .map { URL(fileURLWithPath: $0) }
        var retainedDeviceResources: RenderDeviceResources?
        for input in 0..<47 {
            let compressed = try XCTUnwrap(Data(base64Encoded: scopeReferences[input]))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd)
            else { return XCTFail("Invalid scope reference") }
            let native = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            for msaa in [false, true] {
                var first: [UInt8]?
                for throughSurface in [false, true] {
                    let key = "callback-input-\(input)-surface-\(throughSurface)-float-\(disableHalf)-msaa-\(msaa)"
                    let commands = RenderPassCountingCommandBuffer(
                        try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
                    var environment = EnvironmentValues()
                    environment[EnvironmentValues.PlatformColorSchemeKey.self] = .light
                    environment.disableMSAA = !msaa
                    let receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: environment,
                        viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                        contentScaleFactor: 1, resolution: size, commandBuffer: commands))
                    retainedDeviceResources = receiver.deviceResources
                    receiver.clear(with: .clear)
                    let initialEncoders = commands.encoders.count
                    var callbacks = 0
                    var source: RBDisplayList.Layer?
                    let canvas = Canvas { context, proposedSize in
                        callbacks += 1
                        XCTAssertEqual(proposedSize, self.size, key)
                        XCTAssertNil(context.storage.backend, key)
                        XCTAssertEqual(context.recording?.builder.profile.rawValue, 1, key)
                        context.environment.disableMSAA = !msaa
                        self.drawInput(&context, input)
                        source = context.recording?.builder.contents?.rootLayer
                        if [0, 4, 12, 16].contains(input) {
                            self.checkPublishedScope(source, input: input, key: key)
                        }
                        XCTAssertEqual(commands.encoders.count, initialEncoders, key)
                    }
                    let rendererHost = TestViewRendererHost()
                    let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                        rendererHost: rendererHost, features: [LayerScopeCanvasProfile()])
                    host.setSize(size)
                    host.instantiateIfNeeded()
                    var surface: RenderBackend.Surface?
                    try host.data.withCurrent {
                        host.data.rootSubgraph.update()
                        let list = try XCTUnwrap(host.rootDisplayList).value
                        XCTAssertEqual(callbacks, 1, key)
                        XCTAssertEqual(commands.encoders.count, initialEncoders, key)
                        let identities = source?.items.map(ObjectIdentifier.init) ?? []
                        let alphas = source?.items.map(\.alpha) ?? []
                        let styles = source?.items.map { $0.style.map(ObjectIdentifier.init) } ?? []
                        if throughSurface {
                            surface = RenderBackend.Surface(inputs: receiver.storage.inputs,
                                environment: receiver.environment) { context in
                                XCTAssertNil(context.storage.backend, key)
                                XCTAssertEqual(context.recording?.builder.profile.rawValue, 2, key)
                                DisplayList.GraphicsRenderer().render(list: list, at: .zero, in: context)
                                XCTAssertEqual(commands.encoders.count, initialEncoders, key)
                            }
                            surface!.draw(in: receiver)
                        } else {
                            DisplayList.GraphicsRenderer().render(list: list, at: .zero, in: receiver)
                        }
                        XCTAssertEqual(source?.items.map(ObjectIdentifier.init) ?? [], identities, key)
                        XCTAssertEqual(source?.items.map(\.alpha) ?? [], alphas, key)
                        XCTAssertEqual(source?.items.map { $0.style.map(ObjectIdentifier.init) } ?? [], styles, key)
                        host.data.rootSubgraph.update()
                        _ = host.rootDisplayList?.value
                        XCTAssertEqual(callbacks, 1, key)
                    }
                    let target = receiver.backdrop
                    let done = expectation(description: key)
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit(), key)
                    wait(for: [done], timeout: 10)
                    let pixels = try readGraphicsRGBA8(target, device: device)
                    XCTAssertEqual(pixels.count, native.count, key)
                    let maximum = zip(pixels, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2, key)
                    if let first {
                        XCTAssertEqual(zip(pixels, first).map { abs(Int($0) - Int($1)) }.max() ?? 0, 0, key)
                    } else { first = pixels }
                    if let output {
                        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                        try Data(pixels).write(to: output.appendingPathComponent(key + ".rgba"))
                    }
                    withExtendedLifetime((host, surface)) {}
                }
            }
        }
        withExtendedLifetime(retainedDeviceResources) {}
    }

    private func checkPublishedScope(_ source: RBDisplayList.Layer?, input: Int, key: String) {
        guard let source else { return XCTFail("Missing published scope: " + key) }
        XCTAssertEqual(source.flags, 0x100, key)
        XCTAssertEqual(source.scale, 0, key)
        XCTAssertNil(source.firstFilter, key)
        let items = Array(source.items)
        XCTAssertEqual(items.count, 2, key)
        guard items.count == 2 else { return }
        XCTAssertTrue(items.allSatisfy { $0.alpha == 0.75 && $0.style == nil }, key)
        XCTAssertTrue(items[1] is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>, key)
        XCTAssertEqual(items[1].clip != nil, [4, 16].contains(input), key)
        if [4, 16].contains(input) {
            guard let wrapper = items[0] as? RBDisplayList.LayerItem,
                  let layer = wrapper.layer,
                  let threshold = layer.firstFilter as? RBDisplayList.GenericFilter<RBAlphaThresholdEffect>
            else { return XCTFail("Missing prepared Threshold scope: " + key) }
            XCTAssertNil(wrapper.clip, key)
            XCTAssertTrue(wrapper.effect.isEmpty, key)
            XCTAssertEqual(layer.flags, 0x80, key)
            XCTAssertEqual(layer.scale, 0, key)
            XCTAssertNil(threshold.next, key)
            XCTAssertEqual(threshold.filter.minimum, 0.25, key)
            XCTAssertEqual(threshold.filter.maximum, 0.75, key)
            XCTAssertTrue(layer.singleItem is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>, key)
            XCTAssertEqual(layer.singleItem?.alpha, 1, key)
            XCTAssertNil(layer.singleItem?.style, key)
            XCTAssertNil(layer.singleItem?.clip, key)
        } else {
            XCTAssertTrue(items[0] is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>, key)
            XCTAssertNil(items[0].clip, key)
        }
    }

    private func drawInput(_ context: inout GraphicsContext, _ input: Int) {
        if input >= 43 { replacementPaint(&context, input) }
        else if input < 25 || input == 41 { paint(&context, input) }
        else { clipPaint(&context, input) }
    }
}

private final class LayerScopeCanvasProfile: ViewGraphFeature {
    func modifyViewInputs(inputs: inout _ViewInputs, graph: ViewGraph) {
        inputs[UsingGraphicsRenderer.self] = true
    }
}

private func fill(_ context: inout GraphicsContext, _ x: CGFloat = 4) {
    context.fill(Path(CGRect(x: x, y: 4, width: 9, height: 7)),
                 with: .color(.red.opacity(0.5)), style: .init(antialiased: false))
}

private enum LayerScopeError: Error { case stop }

private func paint(_ context: inout GraphicsContext, _ input: Int) {
    let scene = input == 24 ? 6 : input == 41 ? 0 : input % 12
    let throwing = input >= 12 || scene == 9
    if [1, 5, 6, 8].contains(scene) {
        context.transform = CGAffineTransform(a: 1.5, b: 0, c: 0, d: 0.75, tx: 2, ty: 3)
    }
    if [2, 4, 7].contains(scene) {
        context.clip(to: Path(CGRect(x: 3, y: 2, width: 20, height: 16)),
                     style: .init(antialiased: false))
    }
    if scene == 3 { context.addFilter(.blur(radius: 1)) }
    context.opacity = 0.75
    if input >= 41 { context.environment.colorScheme = .dark }
    do {
        try context.drawLayer { child in
            if scene == 4 {
                child.clip(to: Path(CGRect(x: 4, y: 3, width: 10, height: 12)),
                           style: .init(antialiased: false))
                child.addFilter(.alphaThreshold(min: 0.25, max: 0.75, color: .green))
            }
            if scene == 5 { child.transform = .identity }
            if scene == 6 {
                try child.drawLayer { grandchild in
                    grandchild.translateBy(x: 2, y: 1)
                    fill(&grandchild)
                    if input == 24 { throw LayerScopeError.stop }
                }
            }
            if scene == 8 {
                var branch = child
                withExtendedLifetime(child) {
                    branch.opacity = 0.5
                    branch.translateBy(x: 1, y: 2)
                    fill(&branch)
                }
            }
            if scene == 11 {
                child.blendMode = .copy
                child.opacity = 0.5
            }
            if scene != 10 { fill(&child) }
            if throwing { throw LayerScopeError.stop }
        }
    } catch LayerScopeError.stop { precondition(throwing) }
      catch { fatalError("Unexpected error \(error)") }
    if scene == 7 {
        context.drawLayer { child in
            child.translateBy(x: 4, y: 0)
            fill(&child)
        }
    }
    context.fill(Path(CGRect(x: 22, y: 17, width: 3, height: 3)),
                 with: .color(.blue), style: .init(antialiased: false))
}

private func clipPaint(_ context: inout GraphicsContext, _ input: Int) {
    let scene = input == 42 ? 0 : (input - 25) % 8
    let throwing = input >= 33
    if scene == 3 { context.transform = CGAffineTransform(a: 1.5, b: 0, c: 0, d: 0.75, tx: 2, ty: 3) }
    context.opacity = 0.75
    if input >= 41 { context.environment.colorScheme = .dark }
    do {
        try context.clipToLayer(opacity: 0.6, options: scene == 2 ? .inverse : []) { child in
            if scene == 4 { child.addFilter(.blur(radius: 1)) }
            if scene == 6 {
                child.drawLayer { nested in
                    fill(&nested)
                }
            } else if scene == 7 {
                child.clipToLayer { nested in
                    fill(&nested)
                }
                fill(&child, 7)
            } else if scene != 5 {
                if scene == 1 { child.opacity = 0.5 }
                fill(&child)
            }
            if throwing { throw LayerScopeError.stop }
        }
    } catch LayerScopeError.stop { precondition(throwing) }
      catch { fatalError("Unexpected error \(error)") }
    context.fill(Path(CGRect(x: 0, y: 0, width: 30, height: 22)),
                 with: .color(.blue), style: .init(antialiased: false))
}

private func replacementPaint(_ context: inout GraphicsContext, _ input: Int) {
    context.opacity = 0.75
    let replacement = context
    withExtendedLifetime(replacement) {
        do {
            if input % 2 == 1 {
                try context.drawLayer { child in
                    fill(&child)
                    child = replacement
                    if input < 45 { throw LayerScopeError.stop }
                }
            } else {
                try context.clipToLayer(opacity: 0.6) { child in
                    fill(&child)
                    child = replacement
                    if input < 45 { throw LayerScopeError.stop }
                }
            }
        } catch LayerScopeError.stop {} catch { fatalError("Unexpected error \(error)") }
        context.fill(Path(CGRect(x: input % 2 == 1 ? 22 : 0, y: input % 2 == 1 ? 17 : 0,
                                width: input % 2 == 1 ? 3 : 30, height: input % 2 == 1 ? 3 : 22)),
                     with: .color(.blue), style: .init(antialiased: false))
    }
}


private let scopeReferences: [String] = [
    "KLUv/WAACx0BAEgAYBUXYABmv78IIKB07qQqyKHA3jHqCgwOVPDQS5wYVPcK",
    "KLUv/WAAC8UAADAAYBUXYAAFAF3CDyQGpoIueXMj4liBKw==",
    "KLUv/WAAC/0AAEgAYBUXYABmv78GACGfimqMQgUGB6aCd9Hr4sSgAlc=",
    "KLUv/WAAC3UIAMKGGB6AVwEMID0AJOLzGsaZYiAEAdjoz2q6WLJkU75Z7wPXlXBVMZbFWJIQjvHgZYGOcX0cgveYnUsXxSlkqQnZKVqNoFXoUcPjFAynMQiNMnhKEmgJbA1qpjrA3f/fZz/L//YdU6hBT0AlJFgDMAQZU2TcMmgGTXhOcARJeEfYEUjJHhjqGCBdPJCcAezXAR/YN2ZY7MNdxQcztDCEncx3zq7JrSE7fY2ZBY1tlnu59MR1KFtLTGAHlEQDyQAHEP0D937AWnKgGxcdyQvzoBzgmrHWU893a33W78FMuTS8OPTuddYYvn41oHvm1hy7Jvj4ZquUcz239pg1f21e/+3IPvqcZLj7IcxvQhxACg==",
    "KLUv/WAAC4UBAJgAJ5VDv5RDvwCUQ78WVCVrZr+/CAAhVYtqJIEKGtyUK/KYOTR4FXgXJe5NDCpwBQ==",
    "KLUv/WAAC8UAADAAYBUXYAAFAG3CDwYHpoJ30evixKACVw==",
    "KLUv/WAAC30BAGgAYBUXYACPICKPAAAACoDwMNQD/UCl43i5qh4Jaa+ruor7Iz14EbiPuVEcKwAD",
    "KLUv/WAAC0UBAGgAYBUXYJwiJZwAZr+/CAAhn4pqjEIFBgemgr/SHYUEgBCXIwYVuAI=",
    "KLUv/WAAC6UBAJAAYBUXYAB3Gh13MAoLMAAAAAAMgAAvPYFApeOXufrd9C4+2BoMdLDqmQ4eBO5DbjTHCsA=",
    "KLUv/WAACx0BAEgAYBUXYABmv78IIKB07qQqyKHA3jHqCgwOVPDQS5wYVPcK",
    "KLUv/WAAC7UAACAAZr+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAACx0BAEgAMAoLMABmv78IIKB07qQqyKHA3jHqCgwOVPDQS5wYVPcK",
    "KLUv/WAACx0BAEgAYBUXYABmv78IIKB07qQqyKHA3jHqCgwOVPDQS5wYVPcK",
    "KLUv/WAAC8UAADAAYBUXYAAFAF3CDyQGpoIueXMj4liBKw==",
    "KLUv/WAAC/0AAEgAYBUXYABmv78GACGfimqMQgUGB6aCd9Hr4sSgAlc=",
    "KLUv/WAAC3UIAMKGGB6AVwEMID0AJOLzGsaZYiAEAdjoz2q6WLJkU75Z7wPXlXBVMZbFWJIQjvHgZYGOcX0cgveYnUsXxSlkqQnZKVqNoFXoUcPjFAynMQiNMnhKEmgJbA1qpjrA3f/fZz/L//YdU6hBT0AlJFgDMAQZU2TcMmgGTXhOcARJeEfYEUjJHhjqGCBdPJCcAezXAR/YN2ZY7MNdxQcztDCEncx3zq7JrSE7fY2ZBY1tlnu59MR1KFtLTGAHlEQDyQAHEP0D937AWnKgGxcdyQvzoBzgmrHWU893a33W78FMuTS8OPTuddYYvn41oHvm1hy7Jvj4ZquUcz239pg1f21e/+3IPvqcZLj7IcxvQhxACg==",
    "KLUv/WAAC4UBAJgAJ5VDv5RDvwCUQ78WVCVrZr+/CAAhVYtqJIEKGtyUK/KYOTR4FXgXJe5NDCpwBQ==",
    "KLUv/WAAC8UAADAAYBUXYAAFAG3CDwYHpoJ30evixKACVw==",
    "KLUv/WAAC30BAGgAYBUXYACPICKPAAAACoDwMNQD/UCl43i5qh4Jaa+ruor7Iz14EbiPuVEcKwAD",
    "KLUv/WAAC0UBAGgAYBUXYJwiJZwAZr+/CAAhn4pqjEIFBgemgr/SHYUEgBCXIwYVuAI=",
    "KLUv/WAAC6UBAJAAYBUXYAB3Gh13MAoLMAAAAAAMgAAvPYFApeOXufrd9C4+2BoMdLDqmQ4eBO5DbjTHCsA=",
    "KLUv/WAACx0BAEgAYBUXYABmv78IIKB07qQqyKHA3jHqCgwOVPDQS5wYVPcK",
    "KLUv/WAAC7UAACAAZr+/BQCkoILBwKiAQAKuNtXwwRU=",
    "KLUv/WAACx0BAEgAMAoLMABmv78IIKB07qQqyKHA3jHqCgwOVPDQS5wYVPcK",
    "KLUv/WAAC8UAADAAYBUXYAAFANHBDwYGpoK70s2NCHUFrg==",
    "KLUv/WAAC7UAACAAHzk5BQBswg8GB6YCABNwx2lQgSs=",
    "KLUv/WAAC7UAACAADx0dBQBswg8GB6YCABNwx2lQgSs=",
    "KLUv/WAACz0BADgAZr+/R4aGCoCQUw98l4oPqrzBstqqW93Jg3GhIVUYGBW4ktJLAg==",
    "KLUv/WAAC/0AADgAHzk5AAAABwAIQQUer8sVCKIpMTAVABzIPadjBa4=",
    "KLUv/WAAC/0EAJQDAAEBAQABAgIAAgMDAwUFAAYMDAAJEBAACRERAQICDxwcABQmJgAVKCgCAwMbMzMAHTY2EREeOTkfKqCAhyW5BDCACUhRsQG4PPMr7JjqA2X0OEBSfSClH0Ci54BTjmBtYlBa79Der3Px5cF1rT8I52vZ0XtbxYPOnY5hJSGTrGJU2IJ7ML9dfgAtd2j3q77InwcRusjowXswE9TbAg==",
    "KLUv/WAAC0UAAAgAAQD884EQ",
    "KLUv/WAAC7UAACAAHzk5BQBswg8GB6YCABNwx2lQgSs=",
    "KLUv/WAAC7UAACAADx0dBQBgwg8GB6YCBhNwv8lQgSs=",
    "KLUv/WAAC7UAACAAHzk5BQBswg8GB6YCABNwx2lQgSs=",
    "KLUv/WAAC7UAACAADx0dBQBswg8GB6YCABNwx2lQgSs=",
    "KLUv/WAACz0BADgAZr+/R4aGCoCQUw98l4oPqrzBstqqW93Jg3GhIVUYGBW4ktJLAg==",
    "KLUv/WAAC/0AADgAHzk5AAAABwAIQQUer8sVCKIpMTAVABzIPadjBa4=",
    "KLUv/WAAC/0EAJQDAAEBAQABAgIAAgMDAwUFAAYMDAAJEBAACRERAQICDxwcABQmJgAVKCgCAwMbMzMAHTY2EREeOTkfKqCAhyW5BDCACUhRsQG4PPMr7JjqA2X0OEBSfSClH0Ci54BTjmBtYlBa79Der3Px5cF1rT8I52vZ0XtbxYPOnY5hJSGTrGJU2IJ7ML9dfgAtd2j3q77InwcRusjowXswE9TbAg==",
    "KLUv/WAAC0UAAAgAAQD884EQ",
    "KLUv/WAAC7UAACAAHzk5BQBswg8GB6YCABNwx2lQgSs=",
    "KLUv/WAAC7UAACAADx0dBQBgwg8GB6YCBhNwv8lQgSs=",
    "KLUv/WAACx0BAEgAYBUXYABmv78IIKB07qQqyKHA3jHqCgwOVPDQS5wYVPcK",
    "KLUv/WAAC7UAACAAHzk5BQBswg8GB6YCABNwx2lQgSs=",
    "KLUv/WAACx0BAEgAYBUXYABmv78IIKB07qQqyKHA3jHqCgwOVPDQS5wYVPcK",
    "KLUv/WAAC7UAACAAHzk5BQBswg8GB6YCABNwx2lQgSs=",
    "KLUv/WAACx0BAEgAYBUXYABmv78IIKB07qQqyKHA3jHqCgwOVPDQS5wYVPcK",
    "KLUv/WAAC7UAACAAHzk5BQBswg8GB6YCABNwx2lQgSs="
]
