import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextLayerCompositingTests: XCTestCase {
    @MainActor
    func testLayerAndPrimitiveClipDomains() async throws {
        try await check([0, 3, 14, 15, 47, 51, 76, 77, 78, 79, 80, 81, 82,
                         83, 86, 94, 103, 111, 143, 176, 222, 303],
                        captureRange: 0..<388)
    }

    @MainActor
    func testTranslatedLayerAndPrimitiveClips() async throws {
        try await check([407, 435, 462, 465, 487, 539, 611, 623, 655],
                        captureRange: 388..<772)
    }

    @MainActor
    func testClipsAfterColorFilters() async throws {
        try await check([775, 781, 783, 844, 845, 846, 847, 848, 849, 850,
                         851, 864, 918, 979, 1009, 1031, 1039],
                        captureRange: 772..<1156)
    }

    @MainActor
    func testClipsBeforeGaussianBlur() async throws {
        try await check([1228, 1292, 1356, 1477, 1484, 1485, 1486, 1487,
                         1488, 1489, 1490, 1491, 1496, 1503, 1515, 1516,
                         1518, 1527, 1537],
                        captureRange: 1156..<1540)
    }

    @MainActor
    func testDestructiveLayerBlendModes() async throws {
        try await check(.additionalBlends, references: additionalBlendReferences)
    }

    @MainActor
    func testGroupedBlurUsesOneInputExtent() async throws {
        try await check(.wideBlur, references: wideBlurReferences)
    }

    @MainActor
    func testIdentityFilterPreservesLayerClip() async throws {
        try await check(.identity, references: identityReferences)
    }

    @MainActor
    func testLayerClipSurvivesSeparateColorPasses() async throws {
        try await check(.linearBrightness, references: linearBrightnessReferences)
    }

    @MainActor
    private func check(_ variation: CompositingVariation, references: [Int: String]) async throws {
        try await check(references.keys.sorted(), variation: variation, inputs: references)
    }

    @MainActor
    private func check(_ scenes: [Int], captureRange: Range<Int>? = nil,
                       variation: CompositingVariation = .standard,
                       inputs: [Int: String] = compositingReferences) async throws {
        let folder = captureRange.flatMap { _ in
            ProcessInfo.processInfo.environment["VUI_LAYER_COMPOSITING_CAPTURE_DIRECTORY"]
                .map { URL(fileURLWithPath: $0, isDirectory: true) }
        }
        if let folder {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let selected: [Int]
        if let captureRange, folder != nil {
            XCTAssertTrue(scenes.allSatisfy(captureRange.contains))
            selected = Array(captureRange)
        } else {
            selected = scenes
        }
        XCTAssertFalse(scenes.isEmpty)
        var references: [Int: [UInt8]] = [:]
        for scene in scenes {
            let encoded = try XCTUnwrap(inputs[scene])
            let data = try XCTUnwrap(Data(base64Encoded: encoded))
            let output = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: data), output: output,
                                             algorithm: .zlib) else {
                return XCTFail("Invalid compositing reference for scene \(scene)")
            }
            let bytes = try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
            XCTAssertEqual(bytes.count, 4096)
            references[scene] = Array(bytes)
        }

        try await withGraphicsTestDeviceContext { device in
            // Generated images and the destination must share the same logical device.
            let previous = appContext
            appContext = StyleTestAppContext(graphicsDeviceContext: device)
            defer { appContext = previous }
            let receiver = CompositingReceiver(device, variation: variation)
            // Populate the shared device resources before recording a Canvas.
            _ = try receiver.render(.direct, scene: 4)
            for scene in selected {
                for route in CompositingReceiver.Route.allCases {
                    let pixels = try receiver.render(route, scene: scene)
                    if let folder {
                        let name = "\(route.rawValue)-\(scene).rgba"
                        try Data(pixels).write(to: folder.appendingPathComponent(name))
                    }
                    if let reference = references[scene] {
                        let maximum = zip(pixels, reference).map { abs(Int($0) - Int($1)) }.max()
                        XCTAssertEqual(pixels.count, reference.count)
                        XCTAssertLessThanOrEqual(try XCTUnwrap(maximum), 2,
                                                 "\(variation), scene \(scene), route \(route)")
                    }
                }
            }
        }
    }
}

@MainActor
private final class CompositingReceiver {
    let device: GraphicsDeviceContext
    private var retainedResources: RenderDeviceResources?

    private let variation: CompositingVariation

    init(_ device: GraphicsDeviceContext, variation: CompositingVariation) {
        self.device = device
        self.variation = variation
    }

    enum Route: String, CaseIterable {
        case direct, replay, profile1, canvas, surface
    }

    private func drawCanvas(into target: GraphicsContext, scene: Int) {
        var calls = 0
        let renderer = ImageRenderer(content: Canvas { [variation] context, size in
            XCTAssertEqual(size, layerViewport.size)
            calls += 1
            layerCompositingScene(&context, scene: scene, variation: variation)
        }.frame(width: 32, height: 32).environment(\.displayScale, 1))
        renderer.scale = 1
        let graph = renderer.viewGraph
        graph.setSize(layerViewport.size)
        graph.instantiateIfNeeded()
        graph.data.withCurrent {
            graph.data.rootSubgraph.update()
            guard let list = graph.rootDisplayList?.value else {
                return XCTFail("Canvas produced no display list for scene \(scene)")
            }
            XCTAssertEqual(calls, 1)
            DisplayList.GraphicsRenderer().render(list: list, at: .zero, in: target)
        }
        withExtendedLifetime(renderer) {}
    }

    // Isolate the recorded profile before DisplayList.GraphicsRenderer adds
    // the enclosing drawing layer. This is an internal control, not a View.
    private func drawProfile(into target: GraphicsContext, scene: Int) {
        let list = RBDisplayList(viewport: layerViewport, colorSpace: .sRGB)
        list.builder.setProfile(.init(rawValue: 1))
        let inputs = GraphicsContext.DrawingInputs(
            sceneResources: SceneResources(),
            viewport: layerViewport,
            contentScaleFactor: 1,
            resourceCommandQueue: device.renderQueue())
        var context = GraphicsContext(recording: list, environment: .init(), inputs: inputs)
        context.clipBoundingRect = layerViewport
        layerCompositingScene(&context, scene: scene, variation: variation)
        list.moveContents().draw(in: target)
    }

    func render(_ route: Route, scene: Int) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let backend: RenderBackend
        if route == .surface {
            let targets = try XCTUnwrap(RenderTargetSet(device: device.device, width: 32, height: 32))
            backend = try XCTUnwrap(RenderBackend.makeRoot(renderTargets: targets, commandBuffer: commands))
        } else {
            backend = try XCTUnwrap(RenderBackend.makeRoot(resolution: layerViewport.size, commandBuffer: commands))
        }
        var context = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(),
            environment: .init(),
            viewport: layerViewport,
            contentOffset: .zero,
            contentScaleFactor: 1,
            backend: backend))
        retainedResources = context.deviceResources
        XCTAssertTrue(context.clear(with: .clear))
        var surface: RenderBackend.Surface?
        defer { withExtendedLifetime(surface) {} }
        switch route {
        case .direct:
            layerCompositingScene(&context, scene: scene, variation: variation)
        case .replay:
            var recording = context.recordingContext(size: layerViewport.size)
            layerCompositingScene(&recording, scene: scene, variation: variation)
            try XCTUnwrap(recording.recording).moveContents().draw(in: context)
        case .profile1:
            drawProfile(into: context, scene: scene)
        case .canvas:
            drawCanvas(into: context, scene: scene)
        case .surface:
            surface = RenderBackend.Surface(inputs: context.storage.inputs,
                                            environment: context.environment) { receiving in
                drawCanvas(into: receiving, scene: scene)
            }
            try XCTUnwrap(surface).draw(in: context)
        }
        context.finish()
        let done = DispatchSemaphore(value: 0)
        commands.addCompletedHandler { _, error in
            XCTAssertNil(error)
            done.signal()
        }
        try commands.commit()
        XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
        return try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
    }
}

private let layerViewport = CGRect(x: 0, y: 0, width: 32, height: 32)

private enum CompositingVariation: Sendable {
    case standard, additionalBlends, wideBlur, identity, linearBrightness
}

// Four generated-image controls precede a matrix of four filter/transform
// setups, six paint groups, eight blends and eight clips (fastest axis).
private func layerCompositingScene(_ context: inout GraphicsContext, scene: Int,
                                   variation: CompositingVariation) {
    precondition((0..<1540).contains(scene))
    let ink = Color(.sRGB, red: 0.96, green: 0.17, blue: 0.25, opacity: 0.75)
    let accent = Color(.sRGB, red: 0.2, green: 0.8, blue: 0.12, opacity: 0.5)
    let island = CGRect(x: 9, y: 8, width: 5, height: 12)

    if scene < 4 {
        let inner = VUI.Image(size: layerViewport.size) { child in
            let color = Color(.sRGB, red: 1, green: 0, blue: 0, opacity: 0.5)
            child.fill(Path(layerViewport), with: .color(color))
        }
        let outer = VUI.Image(size: layerViewport.size, opaque: scene >= 2) { child in
            child.draw(inner, in: layerViewport, style: FillStyle(antialiased: false))
            if !scene.isMultiple(of: 2) {
                child.fill(Path(island), with: .color(ink))
            }
        }
        context.draw(outer, in: layerViewport)
        return
    }

    let index = scene - 4
    let variant = index / 384
    let subject = index / 64 % 6
    let blend = index / 8 % 8
    let clip = index % 8
    let modes: [GraphicsContext.BlendMode] = [
        .normal, .copy, .sourceIn, .destinationIn, .destinationOut,
        .clear, variation == .additionalBlends ? .sourceOut : .multiply,
        variation == .additionalBlends ? .destinationAtop : .plusLighter
    ]
    let background = Color(.sRGB, red: 0.2, green: 0.4, blue: 0.8, opacity: 0.75)
    context.fill(Path(layerViewport), with: .color(background))
    if variation == .identity {
        context.addFilter(.brightness(0))
    } else if variant == 1 {
        context.translateBy(x: 2, y: -1)
    } else if variant == 2 {
        context.addFilter(.brightness(0.1),
                          options: variation == .linearBrightness ? .linearColor : [])
        context.addFilter(.grayscale(0.6))
    }

    let region = CGRect(x: 9, y: 5, width: 17, height: 18)
    switch clip {
    case 0:
        break
    case 1:
        context.clip(to: Path(region))
    case 2:
        context.clip(to: Path(region), options: .inverse)
    case 3:
        context.clip(to: Path(ellipseIn: region))
    case 4, 5:
        context.clipToLayer(opacity: 0.6, options: clip == 5 ? .inverse : []) { mask in
            mask.fill(Path(region), with: .color(.white))
        }
    case 6:
        context.clipToLayer { mask in
            mask.fill(Path(region), with: .color(accent))
            mask.fill(Path(island), with: .color(.white))
        }
    default:
        context.clip(to: Path(region))
        context.clip(to: Path(ellipseIn: island), options: .inverse)
    }
    if variant == 1, variation != .identity {
        context.translateBy(x: -4, y: 4)
    } else if variant == 3 {
        context.addFilter(.blur(radius: variation == .wideBlur ? 3.5 : 1.75))
    }
    context.blendMode = modes[blend]
    context.opacity = 0.65

    let first = CGRect(x: 3, y: 6, width: 21, height: 14)
    func paint(_ child: inout GraphicsContext) {
        child.fill(Path(first), with: .color(ink))
    }
    func pair(_ child: inout GraphicsContext) {
        paint(&child)
        child.fill(Path(CGRect(x: 13, y: 12, width: 17, height: 16)), with: .color(accent))
    }
    switch subject {
    case 0:
        paint(&context)
    case 1:
        context.drawLayer(content: paint)
    case 2:
        context.drawLayer(content: pair)
    case 3:
        context.drawLayer { child in
            child.opacity = 0.7
            child.drawLayer(content: pair)
        }
    case 4:
        let shading = GraphicsContext.Shading.linearGradient(
            Gradient(colors: [ink, accent]),
            startPoint: .zero,
            endPoint: CGPoint(x: 24, y: 24))
        context.fill(Path(first), with: shading)
    default:
        let image = VUI.Image(size: layerViewport.size) { pair(&$0) }
        context.draw(image, in: layerViewport, style: FillStyle(antialiased: false))
    }
}

// Complete premultiplied RGBA8 buffers, 32 × 32, compressed with zlib.
private let compositingReferences: [Int: String] = [
    0: "eNrtwwEJAAAMBKGPftHXYyjYVqqqqurrB/AtAD0=",
    3: "eNrtzTENADAIADCszMEkIhM3mwCCAdKjdzPiJcCgzm38fr/fv/8HYJ8PbUoj9w==",
    14: "eNrtzSEBACAMALAUaNzT0AfzIqR5NQqQgE9ML9apAGqPmS9+v9/v9//8A9DHBXRa8t8=",
    15: "eNpT85m5X20Uj+JRTBS2ty5ZnSuj31ouKl+DC+dJ67Y4WBetorbd7qbpi8vEFGvx2Q3DpWJKde5m6UuoZbe1XeW6MqCZxNgNwyC3UsNuDe9pezPkTTtIsRuGqWE/KC7JsZta9sequ00cSPuLJNUbB9L+MjGF2pFs/0CH/0Cnv4HOfwNd/gx0+TuKR/EoHsWjePhhAKuhrW0=",
    47: "eNpT85m5X20Uj+JRTBSWMs1qYeUSkWTAA1g4BEWlTDKbqG23mG5UAQMjExMDEYCRiYVFTDe6kFp2y1gU9jIyMbMwkAAYgRqoYbeq19Rd7HwyygxkAKrEuUlmMwOZgBr280gY2g6k/cysXLwDaP8+YtP8MLV/oMN/wNPfQOe/gS5/Brr8HcWjeBSP4lE8/DAAkarOwA==",
    51: "eNpT85m5X20Uj+JRjBMzUACoaT8TKycPAyMj00DYL6zmm6Ds1rdRWM0nnt72s/PLqsLYKp6Tt7Nyi0nT034RzaA0NH46Pe2Xt62eicK3r59HT/tVPSfvQOF7Td1FT/vVfGbsQ+ePJPsHOvwHOv0NdP4b6PJnoMvfUTyKR/EoHsXDDwMAlrUGHQ==",
    76: "eNrtzbEJADAIAEGXSO2aFg4f3MEikDv4+iOAUSd7O39/f39//9f/APzjAhrKVAA=",
    77: "eNpT85m5X20Uj+JBjBmoACixv0JUvoZcPGr/qP2j9o/aP2r/qP1D1f6Brn9Huv2jeBSP4lFMCwwAaBf3qA==",
    78: "eNpjYBgFo2BwAwWHxoVqPjP3U4KJsadCVL4GG6bU7lH7R+0ftX/U/lH7R+0fzPbjAiPdfnq1P0bBKBgFo4CeAABisoQj",
    79: "eNpT85m5X20Uj+IhhFXcJ2wW040q4BRS0WFkYmFhYGAAUhycHAIKGmI6kfkqnpO208pue+uSVbmy+q0VovI1uHC+jG6Lg3XRKmrb7WGWvrhcTLEWn90wXCauVOdulr6EWnZb21WuA5lJjN1wNwDdKmNR0EOp3Rre0/Zmypt2kGI3DLPzyaqoek3bTYn9oLgkx24QBqZNBimTzGZK7I9Td5tIif08EgY2lNhfJKneSIn9TKxcPJTYXy6mUEuJ/cDSgWko2z/Q4T/Q6W+g899Alz/klr/lVCp/YRhU54LSMgMRAFQvA9UXUrsOlDLNamHlEpHEZzcLh6ColElGE33aH8x0bX+M4lE8ikcxtTAAjrNYMA==",
    80: "eNpT85m5X20Uj+JBjIXVfOL45Wx9KMGU2B+uHTCdXDxq/6j9o/aP2j9q/6j9Q9V+SuveoW7/QLc/RvEoHsWjmBYYAGPgcaM=",
    81: "eNpjYBgFo2BwA2E130RxvZhiSjAx9lSIytdgw+5mGUvIxaP2j9o/av+o/aP2j9o/2O3HBSite4e6/cLqfokDaf8oGAWjYBTQAgAAj30KyQ==",
    82: "eNpT85m5X20Uj+JBjIXVfBMoxZTY728YM49cPBzsrxCVr0HHo/aP2j9q/6j9o/YPf/sHuv4d6faP4lE8ikcxLTAAjzp+Aw==",
    83: "eNpT85m5X20Uj+JBjBmoACixv0JUvoZcTE37iyXVG8rFFGoHwn5/w5h5Oh4TdoFoetufoWDeCWNrek3ZkyNr0EZP+32MExag8hMX0NN+M8fGTch8E+eWLfS0X9Nr6l5kvob3tL30tF/dZwYGfyTZP9DhP9Dpb6Dz30CXPwNd/sLMYGLl5GFgZGSid/070PX/QNs/ikfxKB7FtMAAAG8WIg==",
    86: "eNpjYBgFo2BwAwWHxoVqPjP3U4KJsSdKQDwWG6bU7lH7R+0ftX/U/lH7R+0fzPbjAiPdfnq1P0bBKBgFo4CeAADShWvb",
    94: "eNpjYBgFo2BwAwWHxoVqPjP3U4KJsUdY1TsWG6bU7lH7R+0ftX/U/lH7R+0fzPbjAiPdfnq1P0bBKBgFo4CeAAABemyD",
    103: "eNpT85m5X20Uj+JRTBRWcGxaJKYTkSes7peEC4tph+coODQupLbdcrZVM0XU/ZPx2Q3DIhoBKXK21TOpZbeiU9tykJnE2I3khmSq2O89fa+4XkwxKXbDMFXiHBiX5NhNLfsljdMaBtJ+Uc3gjIG0n9g0P1ztH+jwH+j0N9D5b6DLH7LLX2C6Ha2zR/EoHsWjeBRjwwD9C39m",
    111: "eNpT85m5X20Uj+IhhFXcJ2wW040q4BRS0WFkYmFhYGAAUhycHAIKGmI6kfkqnpO208puKdOsFlYuEUkGPICFQ1BUyiSzidp2g/wM9CkTAxEAFC5iutGF1LJbxqKwl5GJmYWBBMAI1CBjUdBDqd2qXlN3sfPJKDOQAdj5ZFVUvabtpijOTTKbGSgAIP2U2M8jYWhLif08EgY2lNjPzMrFS4n9TKxcPBTYv4/YNI8nMzANYfsHOvwHPP0NdP4b6PJnoMtf8uufqMKBq38zmujT/mCma/tjFI/iUTyKqYUBaS54ww==",
    143: "eNpT85m5X20Uj+IhhFXcJ2wW040q4BRS0WFkYmFhYGAAUhycHAIKGmI6kfkqnpO208pue+uSVbmy+q0VovI1uHC+jG6Lg3XRKmrb7WGWvrhcTLEWn90wXCauVOdulr6EWnZb21WuA5lJjN1wNwDdKmNR0EOp3Rre0/Zmypt2kGI3DLPzyaqoek3bTYn9oLgkx24QBqZNBimTzGZK7I9Td5tIif08EgY2lNhfJKneiGymr6/kRGKxgBNXsJCzcBQl9peLKdRSYr+AE3fIULZ/oMMfPf2Rar+4q3kpNfMfqfbLe+bMpWb5Q4r9Ii6q6Wo+0/ZSs/wl1m4fX+lJCp7Fi6hVB4DqXGBNywRJ0/ixoDNvmKxH3GRq14FSplktwi6yifjsFnaWiqc0zvFhVe8JO0B+E3XVzgH5E+JfwQhRF40sWY/YSao+k3eNttNG8SgexYMdAwBqeXsF",
    176: "eNpT85m5X20Uj+JBjIXVfOL45Wx9KMGU2E+p3aP2j9o/av+o/aP2j9o/av/Qs3+g2x+jeBSP4lFMCwwAA5revg==",
    222: "eNpjYBgFo2BwAwWHxoVqPjP3U4KJsYdXysQRG6bU7lH7R+0f6fZzCirrIONR+0ftH7V/cNmPC4x0+6nR/qDEfnSAbhY5eNT+UftHwSgAAE9hixw=",
    303: "eNpT85m5X20Uj+JRTBSWMs1qYeUSkWTAA1g4BEWlTDKbqG23mG5UAQMjExMDEYCRiYVFTDe6kFp2y1gU9jIyMbMwkAAYgRqoYbeq19Rd7HwyygxkAKrEuUlmMwOZgBr280gY2g6k/cysXLwDaP8+YtP8MLV/oMN/wNPfQOe/gS5/Brr8HcWjeBSP4lE8/DAAkarOwA==",
    407: "eNpT85m5X20Uj+JRPIoHOTa3yJ8fKSAeSwymhf1eSvbVA2l/qKhy2kDaT6zdw9X+gQ7/gU5/A53/1L2n7wuU0s0dKPtB2MSmbEmEkHTCQNkPwtbGKdMjBSTiBsp+EDazLFwQJKGZPVD2g7Cm56SdoLDwlTMtiRCUigeGSWy4sFySv4xR4Wh9OYpH8SgexfgxAAMvtDg=",
    435: "eNpT85m5X20Uj+JRPIoHORbRCEpD4WsGpTPgALSwX96udg4yX8GhaRE97VfxmLgVhe85eTs97ceGR5L9Ax3+A53+Bjr/sfPJKMPYqp6Td7ByiUjS036QucJqPvHKbn0bQTQDHkDLtM7EysnDwMjINFD2EwOGo/2jeBSP4lE8nDAA+Ad0pA==",
    462: "eNpjYBgFIwmw8UjIkatXzWfmfkoxJW4ftX942l8hKl9DDB61f9T+UftH7R+1f9T+gbCfFEyL9tcoGAWjYBRQEwAAZ3/Suw==",
    465: "eNpjYBgFIwmwsPMJkatXXC+mmFJMidtH7R+e9leIytcQg93NMpYQi0ftH7V/1P5R+0ftH7WfWvaTgmnR/hoFo2AUjAJqAgAEcjpQ",
    487: "eNpT85m5X20Uj+JRPIoHOVZwaFwgrO6XRAymhf2SRql1A2m/qFZo9kDaT6zdw9X+gQ7/gU5/A53/1Hxm7BPXjS4cOPtn7ld0al0mohGYOlD2g7CcbfVMEXX/5IGyH5IWmhaJ6UTmD5T9IKzqNXWXnG3VTAmDhAoRjYAUYJgkiWgGpYnrx5WO1pejeBSP4lGMHwMAF166nQ==",
    539: "eNpT85m5X20Uj2IiMAMVwHCwn4mVk4eBkZFpIOwXVvOJV3br2wii6W0/O5+MMoyt6jl5ByuXiCQ97bcziJmIyo+dFCUgHosN08J+fcfGtch8PefWDfS0X9Nz0i5kvobXlN30tB8bHkn2D3T4a3k2bEB1T8smS0vhXGyYx4jdDhumKP07R81E5UfPpKf9ZrbaNTC2uveUPeY2KuX0tB9kroFz2DR17/6dIBqX3bS0H4QtrKWLLK1EcgfKfmLwcLR/FI/iUTyKhxMGABXSy+8=",
    611: "eNpT85m5X20Uj2IiMAMVwHCwn4mVk4eBkZFpIOwXVvOJV3br2wii6W0/O5+MMoyt6jl5ByuXiCQ97ZcyzWpB47fySpk4YsO0sF/RuX0FMl/JpWsNPe1X9ZyyA4XvNXUXPe3HhkeS/QMd/kouHatQ+K7da/nlbH2wYU5BZR1smBL7pc3zOlH5+V30tF9Y3S8REfbTdgupeEbT036QudKm2a0qnpO2gWhcdtPSfhAWVHQK5pe38x0o+4nBw9H+UTyKR/EoHk4YAMLtrz4=",
    623: "eNpT85m5X20Uj2IysIrHhC1iulGFnEIqOoxMLCwMDAxAip2TQ0BBQ0wnMl/Vc/J2WtktZZLVwsotKsWAB7BwColJmWQ0Udtucd3oQgZGRkYGIgAjIzMzUH0RteyWMS/oZmRiZWMgAYDiRto8v4tSu1W9p+9h45VUYCADsPNKKap5T99LUZwbpzcwUACA+hspsZ9HXM+KEvu5gfopsZ+FnU+IEvuZgfopsZ+BCmAo2z/Q4U+F9Gc5lPPfQJc/5Je/zMDyN6+LWnUAqM4lvv5hAtU/hdSvfzObWbkGpv5Fa38UcAop64DCmJ7tj1E8ikfxKB7qGABlqHit",
    655: "eNrt1ctOwkAUBuAnoPeyRStBKWVoKeVSWiUNJUF9ARGQKlTQgPHyAia+gBsvS2LiO7jRV7MzaaWNxt0YF7P411/+OSdncvvPHzkSEhKSfx69tXjZzafPurI46xTEaVsRpk5ROG0B3rcBP2mW+HFD5U5qGneMw9+p2HddOT3ryNAWp44CbcG3S/zEUle2obMeDt8tSpfJ3oK/DYRJM7LLgV3mPB2Tj+wgkQ17ozfXwt5lFtlahRnh8OO9ka1yP9jsqGQwR1jmr65foDcPe5uxeUNbDWwQ2EqVGeLw6zXr9mvPtWjeyd7Qlmv0AIcPnPkyuWur3tAuhvZWne7juQGP71UjfxWftxrsWrw3shtUH9cNKrg3r4aeHkd7/t2m+1mTOsR5BwuO9xTM2wMJm0K9oS01Uz3ctzjvLpZKY+M8/uaRnbFSB3/yJ+zdv222Rw85G1xnTXYgmVRvzRKGmZY8J/8lCQkJye/5BEC6stg=",
    775: "eNpT85m5X20Uj+JRTBS29p90IiGk5VZmaOM9XDgppOW2tf/Ek9S22ymg/0wGHnuRMUidI1A9tey28Jt8nFi7kd1ADbs1fGYeiA1pvZlJov2ZVLIfFJfk2E0t+0OCOq8MpP2poc13BtL+DDLtHi72D3T4D3T6G+j8N9Dlz0CXv6N4FI/iUTyKhx8GAFIAZxY=",
    781: "eNrtzTENADAIAEEcdcALahBfBwxsbe6Snz8CmNTJ3ubv7+/v7//qH4D/XC0v/Kk=",
    783: "eNpjYBgFo2AUEAuk+ATUvDR0csL0jWtwYR8t3TxpfgENatutLCxqHKJnVI3PbhgO0TWsAqmnlt1iPLwKIDOJsRvuBqBbqWE3EyMjs5uaViopdsMwNewHxSU5dlPLfmsFpZCBtD9AR79kAO1nDCUyzQ9T+wc6/Ac8/Q10/hvo8megy99RMApGwSgYBcMPAADCU+hR",
    844: "eNrtzbEJADAIAEE3SuEuTuPwwR0sArmDrz8CGHWyt/P39/f393/9D8A/LmgLYcg=",
    845: "eNpT85m5X20Uj+JBjBmoACixP0zfuIZcPGr/qP2j9o/aP2r/qP1D1f6Brn9Huv2jeBSP4lFMCwwAu2YBjw==",
    846: "eNpjYBgFo2BwAwWHxoVqPjP3U4KJsSdM37gGG6bU7lH7R+0ftX/U/lH7R+0fzPbjAiPdfnq1P0bBKBgFo4CeAABcpIgT",
    847: "eNpT85m5X20Uj+IhhFXcJ2wW040q4BRS0WFkYmFhYGAAUhycHAIKGmI6kfkqnpO208puU+eqVf7GDq1h+sY1uHCAkV2LqXPlKmrbbeWQvzhU36QWn90wHGpgWgdUv4Radhu51K0L1TetI8ZuuBuAbpWxKOih1G517+l7fU1cO0ixG4bZ+WRVVL2m7aYszitXkWM3CAPTJoOUSWYzJfa7WwRPpMR+HgkDG0rsDza0aqTEfiZWLh5K7Cc2zeOyH1g6MA1l+wc6/Ac6/Q10/hvo8megy18YBtW5oLTMQAQA1ctA9YXUrgOlTLNaWLlEJPHZzcIhKCplktFEn/YHM13bH6N4FI/iUUwtDAB5N2Eq",
    848: "eNpT85m5X20Uj+JBjIXVfOL45Wx9KMGU2O9sFTOdXDxq/6j9o/aP2j9q/6j9Q9V+SuveoW7/QLc/RvEoHsWjmBYYANQMd2E=",
    849: "eNpjYBgFo2BwA2E130RxvZhiSjAx9oTpG9dgw5YOBUvIxaP2j9o/av+o/aP2j9o/2O3HBSite4e6/cLqfokDaf8oGAWjYBTQAgAAoewSAQ==",
    850: "eNpT85m5X20Uj+JBjIXVfBMoxZTYb2ebNo9cPBzsD9M3rkHHo/aP2j9q/6j9o/YPf/sHuv4d6faP4lE8ikcxLTAAS/yDwQ==",
    851: "eNpT85m5X20Uj+JBjBmoACixP0zfuIZcTE37gw0tG0L1TWoHwn4727R5Wl4Td4Foetvva+LWCWNreE/d42/s2EZP+23sshag8O2zFtDTfn231k3IfD339i30tB8Y5nuR+ere0/bS0341nxkY/JFk/0CH/0CnPxu7zAHNfwNd/gx0+Qszg4mVk4eBkZGJ3vXvQNf/A23/KB7Fo3gU0wIDADRUHaY=",
    864: "eNpT85m5X20Uj+JBjIXVfOL45Wx9KMGU2C9lmtVCLh61f9T+UftH7R+1f9T+oWo/pXXvULd/oNsfo3gUj+JRTAsMAGetTYs=",
    918: "eNpjYBgFo2BwAwWHxoVqPjP3U4KJscdBWS0WG6bU7lH7R+0f6fYrGyraIeNR+0ftH7V/cNmPC4x0+6nR/qDEfnSAbhY5eNT+UftHwSgAAKwhyK4=",
    979: "eNpT85m5X20Uj+JBjBmoACix30ZROZxcTE37rZW1Y20UVSMGwn5Ds7huDc8J20E0ve230LTKhrHVvabstlQ3SaOn/QYWSf2o/OR+etqv5dK0CoXv2rqWnvare03djcL3mbbXzs4glRisoCdnBcKUlQEz9qHx9wPNThtA+/fR0/6BDn8tZ7T059W+gZ72o+c/Q7fMafS0H738sXawL6Kn/ejlL7F2U8t+WBnCxMrJw8DIyAQzkxRMzfp/pNk/ikfxKB7FtMAA4D8ZHw==",
    1009: "eNpjYBgFo2BwA2E130RxvZhiSjAl9lNq96j9o/aP2j9q/6j9o/aP2j/07BdW9xvQ9scoGAWjYBTQAgAA5PlJoA==",
    1031: "eNrt1MlOwlAUBuC3wb1xiIl7Ey1QOjAaNZR55i2gswZMeBrcKNGVxnTiabwD0FJq4uKszF386y//PfecFLdYplhYWP6UM3G2kh5Ut6xM1+XaNCihFOsoDTUoNLQg39R8vm44p/J8BW1fyk8flepkvbOxW1ep3aR2vqX5ckv3xbbuXRRn71D2iTB/K1enQWirB7aM7bbuSyhiR/eFjuFB2EfpxYtwrzkVZfJrb2KjYFvqYN/whC6Mf45mHu9daNDEexO7qxM714Pxr2/Nr2hvYjeR3cLz1pF92Bvbub4J4ucV1S9tu2/swu7NqUt779t833QhfLpj8TdP7i1gu4fsgelmBzB+8o7RmSM30pt0Jr2xnR1aIL5U0zwy762999dCe+Mj2yJ2ZgTjX91Zn6Gd9NcSbJT0yAbx8S2V43Zkx0LbdDOD0OZGtgN1fzjF/N7etfiOReedGdrItlxubDvc+NGBur/H0vOr2Da86I7xB3bYG/s3gD4LCwsLy//KDw6MaiA=",
    1039: "eNrt1c9PwjAUB3CmV+IUkUiiET2AJP0RM8bWtd2mLMarFwMGcKC44P//B9iOwRgO9dBjv8k7f/JeX9tKRUdH5785OzGvGe5OIgd/iVo+yHJxck9wEhL8GRK0cKzuqF4zr1Tbl406iPqpm9oDV9ikaPse+hD1zgiMm+ent6rs2lH1IrLxcp8dELyyqbApmjMKZ5TCWIV9YBiHBHaGBdvdtvO+eW7PKFPjN2rmTbmNcpuubSTd1CYMvqnwcbv1FK32rGCHHloEHt6yZd9o5mU24XCqwg96YD74sed478w9aTM4dTmcKOANcceSfNfWM8d/2g6HYzU++qXv4nlL28nsvq/ErzAbxOl5S5tk93vdNyvpW7iybB++qvBBp/UYZjPnm/uNNjMnO3Y/s20fKPHFW9ryC3u+x+ZFuxeAkQrfEO+PhdvPed8ot3luOzu2FYChqvf32Kw2qQfj0j1PZw7G0pW+ldl3AXjRP7aOjo6OTlm+AU6lxtU=",
    1228: "eNrtlklLw0AYhjPZu9csrUViTtVDrfWu9CRaqQheBXEFD+JCXer2452n9SK2mFBhKmTIe0nnfb43M1+T0bT5GkJef6X0NYXQ5WUIYcwqOPB+y8JvujauaQlhOUJ3XKG7UrkZ5MKBN8qikWVyBplRZ15OGLmyYZZ9wwpC067VTbv+pcUUGnnww4EHF76YkoF8ZPYMy48sJ2ra+ZWWW1hru8XO+lgbKdTBhx8OPLjwqTOpvsxmy5yVyHIjvFuFane76O32Sn5/r+TvpxU+/HDgwYVPHSHEj15whHBkxqDp5Fc385XuQTk8PKrWj08WGuenXuPyLIWYjw8/HHhw4VNn3JPf69MroWnVWm6xLXPv4L3yl65vguj+NogGd0H0kFTMx4cfDjy48KkzaQ/Ym5rsGdaqV/L65IcxCJaHj2H8+hTGb0nFfHz44cCDC39aD3Cf3qV/2D+5hhc8B6znMH4fhvFHUjEfH3448ODCT1qffWQteR6YLynEfHz44WT1/199Ff2n+P+n9P2j+v2r+vuj+vur+vyh+vyl+vw5D+fvbGQjG2rGJ4xtVCo=",
    1292: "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",
    1356: "eNrtV2lXE1kQTS+vl9f7FpWQgIaAGOksnbA7QFCJ7DtqdFAH//9fmLqd5BgZDI1+HeB+4JxXdavuq1dVncv9/zP4EYQBxFxO/FMMfeX6GE884JRzgswEgREU5Q/A+mDwN4xlHLdEf4ogKlyUuCVKtiPJjivJ7gDeA5DawB5+4A9+4f9XMSA+xGyKkhXKLJxgaqHEtKkppj2dVnTg2QPwFHawhx/4g1/4/5UO0Ahx4ixsX2hGta5bzUS3WoT2b6AFe/iBP/iFf/DcxY97glaId17l1SXurGwY7lbH9N5sm/7b1+OxMwqchx3s4Wde41X4hX/wCKnc/+FXcF/QrK6bDdh2rWBv3w6PDuzw+NAOT4Y4GMK5G/sA2e3Ywd5fptup6WazpGjTjix7TBRUugAqhZ/fhNLnd3F30A7xw8exHZ2dONHF6Qjo/8sTt49j724ceuHFrhcebzneTsO0lqZ0fcZVWKjIIhdl0kCiKxfTOKCFAH7ULuoH9wcNkTe4z5z85QiuTt3o6sSP3h+H0fujKPpwmP8ZB4T9fPi+G4XnG6G32/CstSlbn3cNNqFy0ZN1wRRVgVMU6iAO8TY/7hVanw74z4kXOHPzKTd49x9Hvb1C2HtXDD91Sz9jpxT2tovB1dqkdxQ/sTqlR7zphcqM7ssF5kl52REDyRBsikMX5BzLwp/m7kVXlPeHg8fRR/C8eRb+vV0JrzuzwZetuR/YnAuuX836vcWKe14t293SNF/zS2rNKLI5rSCXlUdSUfalvGSINnTIxO+m/Gnue4WoB+7N+eDLq5fBt/U4xT/AGmE1Dr4ux/51c8H98LxqHxXn+XYwp61YFaXJy2xBK7FZhhgc0YcGWfmhPd3xR2jeqfS5V+vBzXLTv1lO/O9DLCX+TSvxvtaaTm+2bp9OxkY3WNA37Kq6zJ8riV5mL5UJ+ansSqGoCzxT/fX5r1Bj0H6LNEfe4F5q+d8X2z/Qbvs3Scv7FifO50rTPp+sG7thTe/YC+qa8UJZ5DMsViflMmqB+I0s7w/vDm8LtY362pwNrtdi/xtybbcIfd4ULeJvtr2vCy3nUyWxzwsNYy+sE3+srhtVZYlXWE0tyjPM7/Nn6T9pb/HCU7wr1DbqC3fcJp2Ra9L+AXDX2+6XasvplRPrbKLBd4Px/Pf2323L3+k4Xpfe9B7eFdX2Beqr1nR7pPOnuOV8HgJ5g3susS+nm+bxkwbv+jV961f8meYPtxYT01qmfrIeP7E71bL1DrVN9XWGOyadL0ZwjrzBDe2jOn/j1rQNK6b7v4M/0/xV9fI09VH0slKeN4r0pvGuUNuor0niGQKc0Bx5E/drv6ZtOTXtlRmrq+DXb/Fn2j9k2UcP90w24YdKGf0EbxrvKqDaRn0NEQwAzZE3uK0aaR+rK7yqLN7mz7R/iYKm0vzQuOTxQC4YJTZvzSqJ/VJdsWNtHRyjsFOoKS/pvm5C+zH89+6fNDclWVCoUCzFlx5rRVbhFaUOPaEr/I/BqtHHffzjFmORLolJeC/UN9A/dOoj/IXSNhbUZfi+F3QO5/Vb/SfbZk4h0LxEv0TfRP+kPlqlftqET+R1L3COzsNutP8+gF/CvMDcwPxQaY6gl5OeMTTNgBjn1VvzJ+u3CXYWzEvMTcxP+EAe0BL3eS/oHM6zW/M3+9cRaUD7AmLG/oD4ZU+M0lgyAOfS82Q3un885PsM+xLqAHHDXtQEnvawrMB58I7sXw/9RuxHQfsj/aaxPBCp5cj++bvfqn/0O8L7L44gS4M=",
    1477: "eNrtlVtPE2sUhv+NFzuWKCerkR4pPQoIqNB2Op2e7EznWKaUowJFobijxm12sn/NjseIEGKhFlra6cz0j7gWorCTfUHyxcSLXjyZy+d71/eub66E/vn3SpcuvzF3Rsq7lyUEBLzbnz3eP3dsvhcfBwKv3luCf78h8adcjw4uQxJxPz6Iu9cqM56NfTwLnqE38PodiX/eMXd8GYrAnKN4nHcu1LKulcNpT2nf43u2M+B/9Z7Ev2FTmkjpJ/L/sm5Xmms25WTZoTYU13yNHl6tBLzlXWvg5QcSf3lI0pCtIVHbtAF2UXuKOIRTnlxgwym2HruU5qy7cMyMLB8GA5t71tDzjyT+Z+DdBso2Qdty8NoTF98uDefaJQ/XXh85Zw1YHclpy16hpfjzDTq0UA2Mre9b75Y/EfvP3BvgXfWx7ZVQVl8afagvjgHj31kAiuNZXR1nNW5COAlPqTXvg+XKjZnSHol/e0jQynbhNPeaj2svjmV09V7aUGaShhROGOIZUiRhCJGkwUXTOkNlW1O0VB9mCtXB5NIXIj9mt/NaaZiD3Cy4U4ZAJUyWiZuZJG1mUt9JA6lU3GTSjBHOpNqjWfbEyYlHA7x6SOyH2eN9L41mdWU6YaA7mYl1GJbqxLlzaC7WieZo8z7P6EEh07JLuXq/In8l80PnodvYscWxrI4zfwi50U3nop0Yfw4lUJ2wQJlTYlz3y+mWTWEb/bNijcS/BX7cLez2PPRLCCcNnDUNeSme6kSF6E8iItWZFmPmpIT+VGsoD35VOCLxl+BdWXVKTdyr025H0noC7pjKxUzMOiOeMy3FzPtSzBiXmbZXSbduz7L1PkJ/0TlXL7jVuuzLN7gJ8QS7HYF+4R3jnCcl+gJxHd1BOaG585nmrVmu3quSzT/lfnSQgLeMDi5UcaenaLGO3cZ+4Yz9yn/B3OjG2Q+q/PG1gkTkv+Pd2g35n+7hW+Z9sFJxw047OenILufqtjwLZBs/QCfOHHOD+6hXFWo9BYmo/7fg/3ET3nDrRPmTNVzaG0wufsGd7lekWh90G/v1g74zrsPMMTe6r87JVRK/Jfj6bc/oX+8sk88/9EQ2dyzplX0LX6xY8vlDi6p8RcdFLAUZAC98geofBTJ/ly5duvwKvgFfm2Ut",
    1484: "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",
    1485: "eNrtll9TGlcYxqcx/HFZVtw9y+7hcNhMmwBBpTWWkMZqzbKy4KLGBjW1SohTS5Vo8G/RSmmCSWm0xtt+mn61njctozNtZzJzbnLBxe+Gmx/Pe573hWjhjz+jXbp8wCS94mfvyadDjAGvb/CWW4hSl4fKPS7F+9G1Xh5/3q8U3pecX3EsUba/9AXG4btQl5dKPdf7ePxPZfzd/7B2lTL7rNSPV5cC2sqMpM6N+vrGb3mEGJsB4vE/R3QX2Oqg0r3/YlOlu89QePt7RKrfyFrJ8sv2QK+YVF1unce/rxpHwB6gGUe7mvHTjs7AkX9Rw/RwQ6c7yypey/bLM0N+cUTzuimP/0fVOD4IMjTjeA8bjZ2w8XMtEmnWjEjz+Y1LthibBm1UjHB9ieKNLFaKQ8g/qgU8UR5//W93A9zbEaO5+XHkRTVGW+u36UklwRi4ZC1BX5YTpFGM69vmTaU0eEOyMfWOcOUPGo0D/V3u5hZzg3N1mL4up8LtUpq0V9Lkt39oL6fJr4vpUGs6pdXH7qBKIikVQ4OCxeVn2fdZdph5NRZprQ6HXy/fJ28ef0XO5h8wTPI7UGQ8MsnprInb9oTW/GIM1W6P9pXJPXGO1w+zZ+/9y3qCtp6kSBvcjybJ+ZwdevswH7roMJsPnTs5/Mayg620hQ7iZqBCJsQlHn+nd9AxNvsWzHmB5Qb3zBS+mHYuKTj4bd7Rz8x88FXKRvX4ZGAjnPGXePx7QeMIdgu6Df36lr1x0QydzebwOficAr7oMFXA57ajn05MBU9SOVSPZQPVsMXnh9vyTKf7sFfQ7cW7odZD9sZszqeQNVe4xC7op5ajtcen1BcjOeUgmu1bJ5z+soLXSiquLIVxtRjHNdbtQ+iXZWstNueTB07wVYcJJ3gC7nt5dJy05Z1PslIlZIkrXL8/kjKdk5VZdk/mzZuoNHZH+QG6Df2CN07l0eEV6pAb3DB7Y1Ja1Sy+/iUFcXhIFD+HW8buSRZ2GvYKus36tR5nng7ghJlDbuZ+ii1xWc34HvP4NZcbww3X+z1RuGVwT2CnYa8I6zbr15MO5B1iiXlXIDe45Ywwz+Pv7bnmE9w9kk+6jiXijgUSnvvy3d4cGhe+RqZvARxXQRnfIsoIi0pGWJBNYb7fFIrd/3FdunT50PgL/eMgxg==",
    1486: "eNrNV1tvElEQ5uzZc/bsYXdZYLdAG0prUirFWtuK2ohYamPb9G71xcR4TXwwXlIv9fZi/BU+++Sv8K85H20ioSUsYSUC3xNz5vvOzOzMbCLxf30Y/eJC/5yMGfTjjPFBAT/w10sL/jMSx5yCMWExw1LMUAR7ACj4gb+WlgS0nK2BNBqwsxm3PW56WS6C0JQjOVPmTpDvA60zOA8/8Ae/8M+6aIA+aM5wkS0KqzgldbmqkhdmlTN38RiXppvff5W3fvweBOA5i5+0SdKZKgpVBGc96TdWnczaupvd3HCzW8Cg3AB4GGOnasFizKK7B1OWnr6uU40dL9y/7+cePEwXnjzKFJ49JsTBTzzKOCMGqJXQFCNV5czSvW+D+3l27MXLoPjmVVA8fB0U38bBr7ih6aEwKQAGiq71JS3I/QjVDGK/7mY2cW9wHwbjR+/C0qf3YelzHPy25B49YIoUCIqCSQ8dhwbwo3ZRZ8g1xfwp7g3uD2Hpy1FY+hoHv/Z4XjhGmmvmGYppUiFJB+/kR74Rc9wb3B9j4ndHRVnlzQkZ8jHTNwLS4UDDsPj9inUtWZbzakLMyII5Yfo8QByGxZ+p2WveglpOVuVVNSlmRMhHKQbusPiDG3ovtaQ23Hnrpl0WczJnFrljpIZVf8GyvuvX7W3vslrR5+UC5aDEXcMf1vMXrOh7fsPe9WpqVVfkImrghH8o/acb/7D6bzf+Yc2fzArlv2HvdPJHmb+x8Df1AfjdmrrVzh9l/4il/zT1nVTD3j7N33v/mmx++/mv+CPtnwYTJs0u4fGMKohzTkXWkEfUU5riitx2Iv0XBz7Q1Pvd+Hvu3yzBKUnSJHuco/6x6FIfSdXtLX9Z7+FuPbBPdruwdzv6T6T9nHYGzG30S/RN9E9n3mp4S2rNq9ubuFcvwA72ONfefyPysxY/zQvMDcwPXZVXnAWr4dTUCmLaC7CDPc61z5/I/LSzYF5ibiIHNEcrdlnOIZbIZ0+QHexxrn3+RnxBoqqkHFANYG/A/gD9Ms/HkUf4i4AS7HGuff+I/Ip2HAOOM9CN2CF/BL/Vx3rBaSGFc+37Vx8vpuwkDry1P2KPhI9+0bF/9v16fPprsAhItO/dbfv3HxU44dY=",
    1487: "eNrtlt1P21YYh6+3kRDi7xw7phTiJA0B2qUhRWHB+bAdGyirNxgfJkWwLISwEEIaOrKMOWUp0JCpFVqnXbS72KTtftOmVfvXdk7ViErrnam0Sbl4ZMk3j973/b3nHI/29G9Ply7/J+T2b77R1UaAHp4Lvuu4EXzHNhrswcIByj/tGzFMj/L4j7flHosUf0gSQ0uKDdPehGzD1Cnsij4cLpxftnvy/fXvM06wcdfJrL9i43Uy8J/Rx6wtOqiVaQetj4zdPb4sdyS6/2uB4Pe2cW53m+DKb6JAcLtbOLvzKQ7ynzgpI27HFOHW7ndW3V71/EWWDx2VCf5+meLv71L8FyUawrj/RZHh9jdprrRMMBupPudMgBFmPOr5X1b8sYnSLxWSP6hQ/EGZ4Wsllv+y6HbXi7y7/nn/BduQAs/VsjxbXeSYzRSD6cO4beJKJH9mxW8IqW+hu4bcO26+XhhwH+YFzsz5uEbWD7l2wYaf+zrjBzXdS++Ig5gR6LdLXOBmxoq/5BIOK/TLuuvb0I2ca2PcUSbENo0waK6EwcNXNJfD4Jv5sMucDlHV6HU86w/adRDENSv+CtVf24O1o57nBbe5NsYeLd8CxwsfgNOPpiAieITQIXdEcDIrMk0pRtUjUbzom+jNgHHbh1b9qPdw3l/l/Jy5GgJN5L6TBK05yXV2W3G1O8wqrpYqM8cJiTTDCbziFR1ZELMvWfHvwP4jP8oY7L2J+vwxrBu5Z9JMe1q9QFOZM0WlT0WFfBCS8Ko36djkEuS6Ff+SkGyj3ULZRvlagjPWRdfprMy0kE/VmHaHtMa0JJU+iaXJRkjGq0LKkeelSM2KPzpR+nmL5vbQXqFsz990mbfhjGGfT1CtsnaBpNEnCZVqTqaJwxsyVvGkenNX04XnVvwCPH90fvTeIsvkdS9ThNneR/lKSJQJ+9yYUskHHWIq2UDucQU/CErO0qDkvefRzl9YPQNHopUfky5yXhzEjeh17DOUbZQvNOOQgu+/RhXVjdxCqm9rMF3+6bLuAF9o9eG1/l4Z7TTaK5RtmK+cF864A5r3y56n+nJXlczTy74DByYLT9hRTgfjPXMg1rMI4jaDTdhWOwD0TbK5AWXr2dt6Awyl27+740aLFgN5QrQvEPH3Fsi4c4VO+gq8bDwZ0h7/2X2ndenS5b/OP3WBb4k=",
    1488: "eNrtlV1P01AYx7+EirwvG2y0ZbABgTJGt649bU97+sJwaoLhBhJRTJQLMxURFJAXIWHA2GA4xvggfjXPgxAqCQnJiYkXu/hd//r8z/N/GibHv8INGvzH8Hw2L4TQq/vAh9Q5LqS+7A4qM4GgPN0SSD9/0CllWfxjYfzpviTC+KMYNvKD3foCfEsgmJl+HEjnWPyYI5t3sHWLTYMjG6jHWpMi5tJgt7bQHVJmIQMWf5Z3C1neKUxcIzj7d1DweGeP8M4u4qx1yIHrUufagvIUiz8neMUrjnK93tETIAq4l0z6yEbdoht1CrpAtkY5Y5EPo/n2kDzN4n8meKWnvX/I9XnlyX5KzC1n4+6xnwmKF3fLdtw5RDGyMxrFyzyP3rX3yDNMfr875h1PDLon7rBbcUbcU1v8GyI6J3jEKWWGyd7IEF7nBlC+I5aZZ/ZHvdITOje4bdE5NZPOTyw5VT1FSTtnV1Q1ipKyK5JkFYeSeJtLaMudo8p7Vn8uepn5McwNbk12zlTVqWWQfZ7RbpA1u5bSSDWBrPKAgvd6ZO17Z1pdYvbT7OGNaeYVg84Nbtmw62ls11OmfXGNZNr1pEnORGxWYjo+iGj6dgChbyz+q7cvgZ++cQUyV+jc4JYsciGRG8YJqY9ZpDZimqf9GB9GDH0noKN1pv7RvkG36H6XYb+0lF2FnCWT1MctUk9Sr496gpDasEX9Ji5GMLt/QnD3vahzAL2C3Yb9gjemOddgVuo791ETiVUdssyTPhMfhLHG7Mc82TIEso36yQ70apzuNuyXiK0K5Ayz+gF33MQlARuFLkPb7tTRGtP/J4IXExz+DPcEOk179QN2G/aLvnERcvYDc4Mbsg8aaKNdV1dZ/EIXek3v6Bu4ZVwc5Xtop6FXsNuwX9Sz62MHMoe5wd2hq2ttuvqVxd8elF/ADe/g5Bm4ZXBPoNO0V6vwtrehea930MxhbnC36Moyi78pYs8+DKZyjyLpqaY+ebZZlN+2pJQPrarypVVTV8Dhp/USBVhp0ZTlZo3N36BBgwb/gt8gUoqI",
    1489: "eNrNl+lTU1cYxrn35t7cXLIREgFpSKBjICJkT8hCyIJmw63aL50Bst5kptNlbOtW9YNT64ydKS2KoqKiohHsH9n3CVpi1OYy9kOB35dwznne7bznTU/P/+uHob//iv1rMgxLfxzDcJ8KzsF53WzB/9ieXU2eYXg1w6pFhhUJzScg4hyc17KlB7Z82AaykcU6DcNp9JxK38/xZotKODCgEgbeMLgPWnuwH+fgPJyL85mP2AD7YLOJ4/utvNp6SJAck2LvkSlR65rexX148uxFp6f0qzKKNyY8xV8c7uL1MffytRHX0uWD04vnofMhfbJNIDsNVl60QjPWa4zPa02ZrK6/kNP1LwC/r/LnPvjD66usuLzl32ALbLC6Fi9Bh2GY92pBzTBq8t18SC2NRyVD/ITecvor48Dict9QuWgaqpaIeEB+qIRZIuaXH0T9tfWgr3p7mmxAHBAD0hHZD8QAtWJR8QcmRe0U+X0M2vX+4a+/MVu//9ZsPfed2fpDOth4mg7Wu5LaZTMRrD+OBGrriAPl4obNvXRF5FiJLoWKAsCi6Fq/ZAtyf4BqBrHP6kwF+A3tc+aRCz9abJd+stguHws2noOjINRiq535NtL0/2SovhkLyg99/sqq01e6afcsXdMInJ4umEgW8BQFFV06DjZAH7WLOkOuKeYV+A3t8xbbzxcstiukvdUCejONF/NhItJ4kY40XnaSos8TkfqzaFh+5AtV7jiDpVt2//J1Sc8N8lq2j5MYPSsyElkhkB1cpz7yjZjDb2hfJDLt2tCINl4mZxvNZLzRTMy9y9xcvTkbr2+FZ2ubnlhlfSJaWhkNL9/UHeQd4qDKLli4YZWRNZMdWtigRP8f38nvNGknSCOerL+aTde3Y2B+jygRScvNYLr23JWqbkwkyndG54q/G53qmV6H4BHt/GFhSGVXGTkz4qBIP9TSb/kOv6EdPVrfiWTqO+Gs/Lqdmay8E8rK275M7cX0seqT8aPl+6PzxdumgCaj94qJ3kkhJI7yh3kLd5BioFOqj9gjv4g5/Ib2TE7+K5QnCnsEiUBe3vHma82pXPXZeLa8MZYp3TXPSqcMYTGn86jnNA7eJQyorJyWNSiqv139Legjx4g5fIU29IILewQIf6G24ynUXh3Jk36u/GgsW1o3J6SzxpjmuN4vpqQJwUs5sHE61qjk/uHe4W6htlFf0bS8jTgHST9Q2NV8i5/wLbT0m6T/3JEn/Rzpp6QvjXHNSX1AnJecgg818EZfUf9JhepPca9Q26gv5Bhxhq/+hdrrt0Dbu1DbdheqLyfzlWfd9JX031ZfDcobuNPhWflJgGob9YUcw0/Euo0mtKcK1S1nvrJ5KFfeGP0XfYXvz6o/UFmlfrLmiVXXXanKBmob9YUYHym8C/yGNnz/PFd6YM8V75lSlP+45kSnvpL3t/WuUh9FL5uIlFbG6U7jXqG2UV/j+fLjt0ATwG9oj+aK67Zs8a4pKZ2Bvi4gptv1lcwfdvfSVfRw9FH0MvQT3Gm6V/dQ25Tf++0g3gB+Q3skW1wzJqUvDHHN8ff1u89fgxMn5GH34sVh3+LVz2aWrlvnlm+NpJdXbJnibTp/DRod4LO1kT3ufExf0fzJMryK3i5ez5nEIX5M6xQCyCPqqY/iitx20rfHGSNISqc/pt91/mZ6OEqSoKL12Ef9w6ejPmKIaRaMCekUfOvCaVp3Eut1Hf1H0XxOMwPebfRL9E30T61HHdeHxYw+pinAr25gHdZjX3v/VajPtPTpvcC7gfdDmhSCWq86rg2IKcS0G1iH9djX/v4o1qeZBe8l3k3kgN5Rp8YhuBBL5LMrtA7rsa/9/VX4BYmqknJANYC5AfMD7BcGuRHkEecpwIb12Nc+fyj+irYbAw57YDdih/wRxlYf64a2hQH72uevfXwxZd7EgWvNj5gjccZ+6Zg/9/31+P1fllFAT/vc3TZ//w2v53il",
    1490: "eNrtll1TElEYx79BF5Eiwu5Bp3jZBJEEFHwDkl0WRNnFld0ta5ocanxNfFcyoxeyRM2cwbQXQqRv0VfrPBqTTl04c2684OJ3y+/8/+c5z2KKHvwy1ahxhWEYcemSLFoZYdHCCAsmazzdZB2aMlgGn2rNscck/g6b9PoyeP7gapGybS2J53AWOEOjOZYi8Qdb5Y+XJWCXd/vsybzXNpKDM5iYeBo6IPFP36DSwFSVOmqOd6gH/yPsUAohh7Lf15rMu2zDWcttYZG2Dk6Q+Ofr0AowB2jRSlqLVqPOe1+iTvUfIk71iHOqB/42+aPbLr2x2sRlmhmaIvEv1qG1hXqMFq3N6VBm1oCeR1zqt4j7Ijwm7Fa/si7lsK9d/uR2SptWh5hB9qFZEv/SmTsD7mc0Wp9spjc4r1pkAd9fQph+n/o96FO+dnvlQnuHlLe6xSxqjy8T5a9HmYWG09zrU9idYqhXd3vUUtCvlAJ+5dgfuECp168UvX3JI2evtGfpTmwau4QNIj/OPo+zz9D0+riZzj5qM7zxB5Xj3pBS7gkpJz3sGd1nlH2sXHKHkt8c/VLBHEzsGANCjtQP3c8g+sVThso+cOlz4O7ilIqPv4gX08HLZVc4WbRz0mczm9hrCokfSPzVuZs20uu4++x9jz4HuU99Ebnijco/q3RG5YonIpfbI8kfdl46NHOJT02smCfxz9WjlVkdvTqJqMwYQ71UPfq30LOXlyud2A/OKh0Yd1Qu34kkizZeOjKHE/tNnLhN4od9M9FAzaeQYekho8+MuBuzcMeduGfI6onKJ1XA7Yomj52Rke8tOL8pjPMT+h9qdGOjdbqUYtCNJyy6mQGXdtmD5wvuGPdcxFl/nKMI7lZe+sLww4Vb4cSekSPrP3xNM8Bd1wyGdJrhwM0bo91OzROYbTxfh/iOj84DnUNucEP3zZy4izhhi+j7ext/W1vEFdhlsE/gTeN3tQ2zDfMFnvNA55Abu3eMnJCnWOE9iR/h7wfCOxz2qBHvMmNXfAPeNH5XWzDbcL/nMZ6Rh9zgNrDCJom/wRwba7DGUjpbbKLxzmBa7xtaM/jjr6h+IYd/fxMc/wO8gJ6Nv6v9j6tRo8ZV4zfF/5Ah",
    1491: "eNrtlt1v01YYhwUlH3UcJ/VH7JOTk3QCkjRp09KQplBaWseNndhtKaQp65osVCuhLR+lTCwIUFUSaKBd2gtAIO1iiL9g06ZpEhv/2s6ZiJJ9XCCZCy5y8ch+ffP4fc/vHDtovH4f7NDhMyZmp4c+ksEBTNTu6D9ppYLIYkNsl4WzHznabcafcXLGx6I5OV2hWfWcwz1B3gVZ7IjpOuYy47/Cgm8IBeGL9RILV5s1ZrWdEn5W7AErS26xMMsI82MO18RJGxXCM+DN+G/x6I4+9NXrqHb4exZfbwro2//jhoDuXOd9t6/ycONLViwqTlaNdtMxwWKVzPivBkZ2m/d92efvrgWGaltS4P4W8P+HTYDurUtoa1kAq+kednbAScdFuxWZ8Rvx0o//yMNI6c2m37+9GfBv3+ptcRNzI4AelgO+yhIC62nA5QZ455jotgXN+Eemdn5ur4ena79shFB1rQ/VyhFMtMVqBD0qReDDXFi6LZ/giv29jAqQPW7G35d98Ud7HdZf/rlyCj0pJXz1YhLWC0n49AP15STcXUx6qzMJsTI+zJcjMSbn7acUM/6Q8epfz169Xz4Ln10+D/cXpjAy/J6Qw1yS4d6cDOrqpLh9Zpzf7BtzleAoPf+p/cR9aRo25lXvwYWM97DJXMbb0DXwTFE91aTC3w3L7jKcpJc+5fxDeP553Ddxz2bB4YzewtDBQUaX9uWM53FC5Svhafe6L+UsmvEnpnZ+aq8HteqvOdm7P6eBBvHpBjhskjVAQ9Wlvcmsp5bQ+Eoo7d7wKeb8Wrz0Q3s9LhffXsBrjOe8R3rVjBaqIe0pulifyAo7cY27G0y71qBJ/4J/+LtW9p+/U0cjVZIvRRWreM61Kd3zuMmk7qkR92iGfxBT2a3jaabsVeiCqe8Pw80kB/O7Ye3gt9Oj+cb4MHeNZJvki6xxIsPfa6NC+iZuMvvANLMiKubyF6PoUwM0fbpfElLRXpdK9jTZVyTbOF9rYexpQpxk5qRv7L4CFHpZSDkum/GLFisgZ7jUYwuSs4ycJ2RPk30FcbZxvr5uAv+GLmJvgfRN3GyKWjDj7+466qCsXYyDOQYYaA25I7az7Ei3xk9QF3nZkSeOdviUY5FPUYtcisqzMrXQI1O5zn9chw4dPjf+Aou5QEU=",
    1496: "eNrtlttOGlEUhh+iVpSxkRnGgZHTgAoIcx4YZgYvTExja6Kp2rRNqrVoi+eoHESEPkCfpq/W/UONo2mTNrsXXnDx3XDBt9da/1ogLH3/IYwY8YThxeUaz1lbf0OYMzc5znwTYs2NKVZfC4S0l8+m1WUav8Tbe//ApyRf3pkNlz7gLVOssTYe0lZo/EXBPf4DJ34K5LOC4BznBaeemanU8IYQZ26gBzR+I+JdPiD6e3QQ8S6UiHueI28gfdgls9icZPVVGn8pWm0CC4gDWn5MH4boNTXRu1yMOicpobwX5q3tSU5/TeMvR6utEoBvtto2Y4R4tW3Eq9dG4iF63Gurca+RjzlnSdHeD0es90FBX6f237mJU09WrzXJ66hp72ZAZohCkNNep5B2WwuSc5FI2vVwwtoJxozt/+IndRvEDWdx3usWsl53Mefe+snn3G4253YyWacRW7BPubnSPpMxP1L5xYF/ULsmVTtw5/Puba7o9hZkt/+I3pzsdlPFSlss2BfcYumIyZs1Wj96j3mr6G926J5X3P6c5n57RD+tOb2kWulEFfuKlUunTNH6SpX/ob+FfMGPPmfloTujPyRNkHSnl9AqNxHNbrBK6WxKtuo0fuwddgvZVogfMx70GbXCadwjGW4/Rfxx/ZdfJX7FOqS6P7groneFvUK2kS/MGH1GrZLh9O9IGaT3euU2pleuBc2+ChE/Q+kvRMhtjTqn2GnsFcl2E/nCjNFn1OoH7qhmt3itfDmtkvkrdP2XZsjvimB/JvfkIJGy69grZBv5Qo8JTR8N1A03ev9CsY6DikmVPz5sbfO89Ra3DPcEO0326hDZRr6I59zHGXqOuon7iFHM+qRsfqHxB1n9VZDccNxRhtwy3BPsNPaKIdlGvu5g7qmjbrgDsnlA4x+PLG2NserK2Iy2+nxW3xhP6+8COWN3omDWJsh3w+Fn4p6DwJD90f+4ESNGPDV+AqXtX7k=",
    1503: "eNrtlslPU1EUxpdK6DzRucX2ldbWoQyd6IQU6ERbZHREWyiCGI26IGLABBMTY4IYgXShceHfQIyB+K95vttHAUPj4rWJJm/xW/Te9/qd891zzn2ufO2XS0TkP8KZ3jkw9FU3ZZZI+qLC7r4gtzg7lA6fzBRMGXoXN7jM5x/t0rZG1/bk1mius+tq+Fx0V0KIwxJ5udNqbUv4xbbcGstDvymWwazMHBqVGvqSxv6Vt63S7h7a+q5yjM0pL43MELNNoL3UtMKeLCGGTp0vaB1c2xWsn9s/0nlnn6icmbsMLtscZ+YO4oAXkq5rEakpMMzl9g6F6NuTb76pudw9nvtqVx7Mnwvtq5zp2+RBkc4g0aFy+MyhZx+E6Bv8ldentOfVPYWHRFnTU6z8CdujZ3EO7Ay03gGcjRB9jbu0wPRZjuMPmJZ7YpGoajw3wRJPFeuIDR7IbfFxeCDRX48K0T/2lc+9DA2tZ3JJe3lquc70SgPP5CPEhWeV3cNTmBESQ2+8Nfos9zLy5HUfa70zYLUB1igG5gH1CzzAPGiV/2f0eW3qjQZsjfboncpxHSpsiYIQfb2/so7eYh5QfTH//5I/aoTXL6F3hejbEptflY7ROfwf86FeA1XonNQAD7TJH8RJ/t+i3IvW2HpNiD6X2z+EJnJBTWHGNGqR9UJpoQHfg+QX60GcF71/JHQG2uIbX6TGgRvoaaqpAouD8oMniOcE+k3r9Tk8NIHZ1ao7wNi/vEUzPYCelpnDadQ2/IUvZ+DXzOHn2224Az+SByMSvT9Gsz0FPyiWsdPAG2vsVa193x+fDkyB1Xe4i3C/sHOhOYMeMQefvueyuz/F7zQREZF/nd8mzDqj",
    1515: "eNrtlutPkmEYxv+FQAEFIeTkIZXSkAZRFkKinUMTVBQPaNKEmqKIhrGZCdZKMaPTln2qlautrZOrf637ejnYq2y5PX7ww/vht/E8z7td93PdhwfDxcwfg4DAIebombmX+2P+FcfZ+Bv1ucSmxr70Xut8/EXvSn9n0VeYgg/2TfPtJYU5lFRaJp8iFsSga3vylUVf1tA3CcqO+6OyBt9Ufl0Uoy+C7+QnxxKIQd2S2NQ6H31m0ZfUum8prdNp8vGH0hpJS2rcY0Wh7yS1nePSOk8IMSjME8vkwWuNI/WJ6f50p/xvfcezX9J6b7i06spQUaqvDiMOeCE3jS+qbLMZjf3hBxZ93J2/jqyVGC4NFKXqsr+0+tqItM4bLm8KLCgtkTWqxXcs+hpHkuef1rGyVaLv6BPr23t3Q/s+imEQecjmIJSEByz65Pk2f72xLda1eQmPWHsBdOfwYB+xwQNZfc9deFBxKrxywDPht0jr7BZpHF1ZWjsLaJ03ERdyITnWFSwz9k+jF1j19uhndd2iSju4UQB7FAPnQc31Uc6DE0NzB+0/p5/TPlJ5vgC3R2dinas3X4eoA7b6S+2qv9TW/+6PWszqYxYMzLDoq05HN3j9Z5laRY6hs1MDOaBNdYg+IP8DmBWs+v/WD3JBOb3D9Xq+B3WungK5HqRZxPUg8s/qv9wUXFS33H+rb1//iTcF+qht3A8eY+btQGvaz89hzE6qvxjT+2uLvaAZ8lxlnVmvMIdS6GnydBp3g7/Q4UF7OJMZ++ktGpwtbxyeZ6q/1uRHzHDMUZUtlsE8QU5wL3iL/O7FH8U5tCneOIu+zrX6DW845jDeU7yBiuaJZS6GxkCc0+Axci8LnTWB0QXhf5yAgMBh4y92t3KF",
    1516: "eNrtwQENAAAAwqD3T20PBxQAAADwbhAAAAE=",
    1518: "eNpjYBgFo2BwAwWHxoVqPjP3U4IpsZ9Su0ftH7V/1P5R+0ftH7V/1P6hZ/9Atz9GwSgYBaOAFgAAIcgjAw==",
    1527: "eNrtlmtP2mAUxz+LQ4ogUBDKzQIFRAWqIOKmKCheQAQvkzidzCy+mVO3uC1LdJ9mZptGtsRrlZuFgl9kz8FFxcy9KUu2hBe/NOmbX8//nPM8xehPn7E6df4jRK6d3ebO999w++aB0rb2Q2lF2F5/x9s2D+A9Ru/8Nbe0492exvzyWEcmT3+L8cUpYV49uv6O2roVbespky6RuWX+HomMEUHqFy70ZPJM2rG1Vyu3rP3tPkVM5y1E/PIhqArTebN2LkcaFtIa08qJ2PnxSy36DbVZVVMFqxqIFizEA2iirFk7fUka5jMa0/KZ3L6e4uvH2zZSNlW0YENeKzFZtGgiRUobrmDW3SdSNOmjrIGczRHUMwa3rx6KXPwyMLQuMeAHN4XcJt1E0WgY58jWMY4kb2n9hcE0UdBSU/mWtqdpmWP5pIleP+Djh95a1ZMFqNusnyiS5CinN4dKOstwSWsJ3mIFhkuELcSp7BMs7ohnJXSCwTzJIz7+Su5qqD1cqVtvHilpbMGy2j5UVrUPVtMxVFZ2Bkq4Y6QopcP5Jk88LfQmznj7IXvUb8hZRwVL4G7p8F8pHQNVKJz+K9w5WJbTAU7SPcaKeqLZRt/MOe/8ickCzBf4IWuo9drXj3x3cA1cyV3+srRriJN4RlnMG8kJfLO8/PrW5wzsFsw2zJcG9Rj8CuTHnQhX/w1y8NPgD3BiT4jFesO5Ru8yr/7DOU9pYpeVvUKzDfPVAj2GnFGtcnrgDv6yrGuw1NwdLIpR/cLeSFbo3tzndf7QO7s64xJjIGdyWiqWV9nHWQWaLzkd5GSoTsj6hu4AB26Je6TQ1DN+KfQ+ZWpxH0nQfUJQi4wK7TTuiGVhtmG+xO4QCzlXM8qCG4Pau9/s1+oOkDi29mSO5DHsNOyVyBvNovnKQo/vUsm8N5oRel6lan730x++Yu6VQ6F3/kzgm74Q9MXTgr5YNb45hm/P/8z2rtC9sS/wLR81PJ5jGp7MnMPzkW/xuNGzdoB1be/W/9Pq1Knzr/MTGR8aXQ==",
    1537: "eNrNl9lTU1ccx/8bwpqELaS4VKG4QG72BSipgIaQzNTOODo+6eiD3Ub70namJHfJzb2ZacdOp+N02r4VtIrUCrW4tIogFTRYBNn1gd7+vjco1xSam7EPffg+QM45n992fud3C2w9PxT8j2Sw9fT+V8qfGestZGJ9RUzs/KsK5+C8XLbgt0JbhlnCxH4sY+KXjEy8n3T5FdSPc3CeaosNtmxsA9nYh3Umhr1c5eCuvubgh7c4hRvbnMLNNd3KQ+oe7Mc5OA/n4nzDJjbAPthsdfC/1rsSI01uadLllf/0eFMz3oxmcTZ+16saB3et2sENltvZKxSHfmJcAGcjPtl2kewcrHeJI2B2Br5YjTafVQ62fKm8syb67W4+2ulK3NnuFH6DLbChlIlfBMfAxP5RC2VM7BKtG27ySA86/J+vHm79SjnR9rVyKnhOefetc8p7JMYjPdQrG53T6E5ONLjFMdhAcRgqU+sh1l+4QQxQK1uc/A2XNzUNv8E+s+8b5eP2b5VPSJ+S3N7UY7dX1iXK3bTDKz9q9CQnKA4jNU7+mskeHzA64gNF9tgFA9PTV8CQDYxqRy9yv5VqBrE/2HJW9Rvsz9q/U2Id3ytxks+beuLzZeR9Lv+6PC9r1umXHzf5pId1nsSo1cVfNznYn0xu9mqRK9ZvcFItOsgOe8952AA+6gt1hlwj5vAbbJbEkfwZ9pwqf2rOEyA1p+Y9Lal5d5ZcLak5R7M82xiQpur84rjVy98i9qC5lb1V0hz/pcgfu1rojQ0YXFQPjkzta/nIN2IeX2PzGf46m7ju1tSCqy214GxLLTqCL8selBeYoDy3p02a3tEqTtS0CHfMAfZ6ZRc/aTzAjZV2sLeL2+LDZMcV2KCbT2xvIMN2BOVFpl1esnXIS02d8nKWlvZ2SgsNHcnZ7e1iumafMG4OcrctRxIr5YeEJ8a3+anSEDdW3MYOIw758OE7/Aa7ab+8vDckr+zpIoXXtZv+3tUlLdWFkvPbDojTlv3CZHknP2Y9mVSqjotK+VFhGTaUdLC/Uwx+zotP+XVSjMlvlb27W366KyJBz56rgf5+IyIt7+xOLmwNizOWLiFdHuLv134gKdWnRKXyWOIv0yF+pnQ/N1LUHB/UU3/IPdX5HOoLOUac4TfYDVFiavRGVHpaH5VWdkSSi1si4qylW5gqD/MTtaclxfI+xeCEqJgPC3NlIW60qCU+pOv++TJ3y43apvpqpBzv6ZJWVF+jqp5p9LQO/OgL/iPiT9Z+RPwPiX+S+EeEeeKPrfFz9x9f6rHLL8/gXqG2UV/IMcV5Bb5qBfbOaHL59WhyoTYizlRn/N+Ur6v/eqW0zSel6U4/wr1CbddTfSHHiDN81QrsrRHxiTWSmK7qFtJmxH8Tvq73xy2O1nvEMfSTHW+KE3SvplDbqC/EOFvwG2zEvqJbeGAK8/etm/D1vL9WJz+MPopehn6CO417ZQkLadQXOFoh5vAbbPhuDHN/WM9k+JVZfD3zB94P9HCzh/pogB1GP8Gdxr1CbSO/2QIXfoNdFubGLcSv3pCfe/4qpv8X22MXi93xgZJAfKg0yN4s6+RGjCHunrGLGwdjE42XZXRvM76u+dNOfHq7SlrZa8YQP15xRFhEHhHPGjoXuc1WjUYW6F/4Oedvpud8Ib0VxbgvtI/6x3wl9ZFq6ieW05mzc4rWYX1lVv/RNZ/TzIB3G/0SfRP9s+JYYrWK+mkVnQm/cgnrsB77tP1XJ79X5dN7gXcD74f5qLBUcTyxWkHxrNQhrMN67NO+P7r5NLPgvcS7ifeTzkibDgkziCXymVO0DuuxT/v+6vpGAt9OOaAawNyA+QH2lx5g79JZo6iJXMI6rMc+7fyh8xtNnRcxL2EP7EbskD/SkNrHcqlZ1SD2aecv3d+mazMr5kZ1fsQciTPyVdb8mef3ce+L2XldfQYdKtDO3Zr5+28erkkl",
]

private let additionalBlendReferences: [Int: String] = [
    117: "eNpT85m5X20Uj+JBjBmoACixX46VQ55cPGr/qP2j9o/aP2r/qP1D1f6Brn9Huv2jeBSP4lFMCwwAEIJBjA==",
    118: "eNpjYBgFo2BwAwWHxoVqPjP3U4KJsUeOlUMeG6bU7lH7R+0ftX/U/lH7R+0fzPbjAiPdfnq1P0bBKBgFo4CeAACx5jtL",
    120: "eNpT85m5X20Uj+JBjIXVfOL45Wx9KMGU2K+o5BRPLh61f9T+UftH7R+1f9T+oWo/pXXvULd/oNsfo3gUj+JRTAsMAFhWBIk=",
    125: "eNpT85m5X20Uj+JBjBmoACix31ArqIZcPGr/qP2j9o/aP2r/qP1D1f6Brn9Huv2jeBSP4lFMCwwAzpr4eg==",
    126: "eNpjYBgFo2BwAwWHxoVqPjP3U4KJscdQK6gGG6bU7lH7R+0ftX/U/lH7R+0fzPbjAiPdfnq1P0bBKBgFo4CeAABmS4R3",
    128: "eNpT85m5X20Uj+JBjIXVfOL45Wx9KMGU2K9jkT+dXDxq/6j9o/aP2j9q/6j9Q9V+SuveoW7/QLc/RvEoHsWjmBYYAPHDcnU=",
    182: "eNpjYBgFo2BwAwWHxoVqPjP3U4KJsUeOlUMeG6bU7lH7R+0f6fazCDKJIuNR+0ftH7V/cNmPC4x0+6nR/qDEfnSAbhY5eNT+UftHwSgAAFxeUXc=",
    247: "eNpT85m5X20Uj+IhhFXcJ2wW040q4BRS0WFkYmFhYGAAUhycHAIKGmI6kfkqnpO208puRbOcbnFeSR1RFlYxXFicR0xT0TSrk9p2y+vFVIqyskvgsxuOWTml5PVjq6hlt5Jl8WSgmZJE2Q13A7uEjEVBD8X2e03dLSGoYEqS3VDMzierouo1bTdFcQ6MS3LsBmFg2mSQMslspsR+KWkTH0rs55EwsKHEfjFOfkVkM3l5WSSJxcw8TPysAjxSlNiPnuZJtZ+Zh1lwKNs/0OGPnv5ItZ9PwdCNmvmPVPulLbI6qFn+kGI/p4Scgao3ZeUPevlLrN18fGwystYFE6hVB4DqXGBNywRJ0/gxCy+rsIRRdDm160Ap06wWDhExNXx2swsLK0lbZLbTrP3hMWEL0G9l3NKqFiB/gvMYP6c4l6SisbhhVKmK5+Tto+20UTyKR/FgxwD/6aWa",
    893: "eNpT85m5X20Uj+JBjBmoACixX8MwvIZcPGr/qP2j9o/aP2r/qP1D1f6Brn9Huv2jeBSP4lFMCwwAIxD68A==",
    960: "eNpT85m5X20Uj+JBjIXVfOL45Wx9KMGU2K9uUzSdXDxq/6j9w81+LbeaxcRiOfOkOhAetX/U/lH7h6b96HUpzExS8FC2H739QW/7R/EoHsWjmBYYAEBxm2o=",
    1525: "eNrtlkly4zAMRW0OgCxZAylrsCTLUyqnyQX7NH21xpfdLsdxdyXFLLLQ4i20esQnAOr17dfv15mZH8xa6fVnSS4kK6ViXio2y6VVi4UK8Xtty6/gtPW5NgXOcj2DCfG3hrZfoTHUbIzd4AzIwUoGIf7B8u4z9BeGznJfG2qdNh4ZiJ9C/Dsb7W/Q/xmIx55411jaeskg0TolpTjEP4p3pAuTh6PDED2nj3jfRTw2TL0jWyVW52TUKsh/554cKyHmYweS92yFNuZ9FdNQrGybRNoTq/Rb/Khb3JNnzac2FTI+NQ/UGR/LlMY8tV2yNhUn2oX6b7XH0eRucj7XBZ8r4O6Q701BJ1/QIcvtEOem5UxvvsuPzFF3ffG+bPxHSk9n5+mYOTvGhem40M23+SX7KWPUCV9JL+UDvqRzIf7Ui9+Znp1ug+bv6kdvb6/+KWf/0X3zl1e/D/dPu0VmGnOF3kZ/4Y6RM1yPuJJORWkP8K+85B/ob2WXCB1mGnOF3kZ/4Y6RM2p9jz1k3u7X3uxWbvIH3b/ssRK7DPvEyUxjrtDb6C/U+Ay4kX3k9JYC/dO7KnsUuwz7JJaZxlxJb3UT4rkHmaNucbdwW6frED/J+4Edjj2KXcaJcphpzBXu9hnw/nULVYhfLRdayRuuzZI0L2OTqNxmyttCV0J9dfyLyjhVzf9xMzMzP40/gbpMHg==",
    1534: "eNrNV0t30mAQhbwTEr7waE3TQgKtpMFSCrTVVbW0R44HtKXWpRvtzo1HFx4fKxf+B9eu/BX+Neem0UItj0jMMYe7YmbufHe+zExSqf/uSceICJzpdBpIpzn68YuD4lC8VICpufzm5Dhe5DlR5nlJIagLQEEcxPuVy6Qc8B/sBPKTRC2ryEZRVdiyqpi3QlgREPqwZcRBPMS9zOPmHJAfcpYlvaBrhRIzVmo5VtrKm06zYLrAzvrRl++1wdcfiyDQ4bIWYw/HCRLlyXStWAKnteQfrFnNXslu98t2ewAsyg2AB4W+rgHqJJNWzLA9cLtr+8MN9+B5rXL4wqt2L4A4+HleVKDBH/x0V1CvHCs36NwPwV2/3Xu1Veu/bniDN4S3sfALkkb0AgqeutIhjdrjzuSp1iW71ce5wb3tn7xr+qfvm/7wQxz8gqRmOYE0ICGQR6AF5RHyW7hnqDXp/RLnBvdO/ewj4VMc/FKGWYKSyfEy5SGSFiQIvXn8DfwX0BznBncrJn41b9Vks+iKRm5V0PQiJyk6ckiKX19dv6dZTktZsusS5RHkQDokxc+qjZ7h+g8yq9W7yEE0TJuuvpEUf85rn7KN7UeGs3lftcpNiRVKvKKypO5f3t87N2utx0al3tVW3LbEig6vaGZS71++vv/M9Fon2eqdY812O7gDIX8i/Wcif0L9dxJ/UvMnh/p7rSfX+eeZv/Hw7z4FP92/o3H+2ftHHPymv3vGvOD+j/HPs39VDj9/+4f8s/dPyguzS1D1vGwuVTN2ZQ91xH2Crrn63vlEQPcAneEU/qn7d5ADZgXZw4/6R8eo+F1W2xmYm+1TnG06OkOyO4E9/Eb7z3zbOWlCcxv9En0T/VN3vIPsRqNHMfs410yQHezhN9p/5+SHBCLmBeYG5gfNkX3Ewnmg6Wz4XdjDb3T+ROAXMC8xN1EDpWj7OAe0RD1nguxgD7/R+Tv391FQA0HC3gBf5E8alimWg3hzwIE9/Eb3jwj86BTBPQz2BsxumeYnevi8gD35je5fkb4RL19PPtgf8U2DGFHBje+ff/VtHLaKEFwEXPmFsX4CtI7q7Q==",
]

private let wideBlurReferences: [Int: String] = [
    1285: "eNrt00lTGmkYwPFvk+NsMUbjgmxNs2+CCIjQ+76ziRIkBmdMZSpVc5pPM5dJZdEYlK1peuObTJN4nkvXVM3Bw//8q/d5n+dJ7M+/njz22P+4DDD48m+lnVLA4CYBXN5EQ79dg+DV5wD45qMn/PuHzci792vRP/5241f8vbtvBR4Kfu/ooXKwNywB58NDoP81B7y6TYdef4mCl9fByNWn3cjbDxvRd+/d+LSvM6ZW+Ttj8lsnEzJwMiGC38ODJ2ME6Iwh4HRUAbr3h2BvmA2/uo1GLm980atPW7G3H9z4irc5k50kn5O/oYqBhioEV9VVHqirnBMTasyIUHOKgO1JJdwZFaLdu2SsfxuMD252klef3PidPVnreGWt7ZO1ll/SmkFJawDioh4SFwooLKSwqAkRUWMi0pyIKmot1pyWEiejdPLlHZjq33rSg2s3/vmeqL/0CnrXL+hnAV7vhDijFWaNVoQ1GlHGUGKsIcVZnUtwCzIpaHBKUkuZxjSbPRmF97tDT+78ixv/Yo83+j7O6AVYsxtizE6YNtsxymzGSaueIiw5TVpCljTZLGUQ+4wO5TitlJfUTKExCR+27z3Fs69u/MEea174GfMcoK0uSFmdGGG1UoRdz2C2nMNsMY/aXAGzqQJmYUXSrBZp/bDMaakjaRaq1Mee4/a9G/+1lzX7AcbshSjrNEpa7SRuK1nUlg7QJV+El0wZXpIV2MYqiA1VUatcJYx8jVokYG4OIOJ0B1XGbvy+jzV7AGueOnNvJUhLyeCWcIDabAleUhV4iVehJQJByyoM20cIYhVQzMxgpB7Fmbmf4GbbpDRx43cDnLHauaaza3KKMvkcYVFF1MKd9yI1yK4hteUxVrNLOGQXCNjKkqiZoHAdpGnNy7DqFstP3fitoHNrqzuLczqbpg2yQJjoEWZCNcQ6RmC77LiHZM3OUzUry0BWkkHNCIvpQY7Udnl6vslzMze+CChzLiLPaee2sH1uARUpvXJMGCUYMws4YuYp+JubYiErwSFmhEcNgMd1r0Bq2yI9fy6xrnwcbE2RWGMKpeRZJSfOi85uH1SpxT5K6GkSM5z3GnHHjfKIAQqIERQw3Sfii12J0jYlWl2X3fnl8Nl9MX4yOsi0xvsH9Wn6SJwlnd2O4bQWockFyOGL1XsDjuuX8MWeRCx2JEJ7IVPzdZlWnyru/FSs/zWR6g3j2dO7yGF7BFaUyequAgSn+mhm7uWo+Z5AaB6J1Hacthx3U3bmrjDqmmP/rHCu9i8QH1wH0hc3vtz5rbd0NvRUW/e7zk1vk+Jk29ntLZ6dvRAZdTXrDXk1b1p9JjOzpw/2j3Xe1f1tJ9983Mr8+vlF/uJ6s9y73aidDp9jzft1Shmts+JkXRSmzyR2uub88+q9jjv9xXF/qn+3f3DpP/bYY4/9F/0D9/ZhLQ==",
    1287: "eNrtlulOG1cYhu8mtE2D1CJIIECDl/HYHu/g3caefffMeMeOYwgCqRQppJWSXk1RSyA0EauX8ey+k47b3oGJ1Er+8fx+9J7zfuc7j6Bff3s0Y8b/iK+h96fPvCcfQM+PlxHg4POEIHD4GfAcXS753p7NQe+/mPup7+QsDuxf5d3d29y/ZN3dmwywe5MC9q63gNdXEHj46Xv/z388tNsBHn8kXa0e5dzpU66dPun+B8K900OBVg8G2vd5oHOXArs3Ue/rq0X/ydlDuVe8bz6IzvpQctZk0VWTBfeEqlwCqjJvw3pqQ9JTH6Bgs5/3tu6T/s5tENq7mod++X1a91f2fTN25qajrDScklJ3S0oNENWqR1QroKBKXlERfKLC+qQR6a/IRag+yAR37iOhV7eO0MGnuSn9TvCnj682BK3jFLSXrpLW8vB6w8vpDR+n1/ysXoE4XQpwGh/kVSokKEhYkjPR2iAW27n3bnZu5kNvp+oC7mr39hy83nVxRsfDGi0vYzQh2qgHKLMaJs1yhDKFGGVwMVonN1kN3uKVTFySo8la35tq3j2NH/w5jb9rZ993ssYuwJgdkDZbEGk2wqRVjeJWeQu3xDhm8UncopO4iacpo5BmtFSWV8I5aejJV3tr+dbtNP59B2fsuVij66HNtp8ymyHCqsQwS0pg41IaGbNZZEzlEQvPoxZcwMxsgdTjRVoNIvwIQMXBGlbtTePfnZw9wBlt+9wbQcqsRAlTSGAWl0HGdB4ZEwV4jMLwuIAgVg5FzSSGG1Gc0vwEO3KS/HCVkvrT+BsuUZ10rm53rRymjdIWadJpzCTsvGgRtopocbyNF60MAVtJEjFjFGYEaUIDGUbZYDl5mZnOn/d07qqTOQvwGhdhdCpJGlgON+Aiam6jiJW1vSmqaMXpohljYTPEYoaPwzU3TynrJWa0gLaup/Gv+44veF95xNizhW/yKpymtfw2qWcQ3EgSqBGnkb+9YQ42gzxq+EqYDpQIbUOglFWRGT1OHp1P+/6koPYdHC4P81viKG13O1Gg1U2M1CIUrtt59YDt9ZdQHRRQ3S3gmkMk1HWJVpaYSu9RYPp9tADZeyfa7G0mqoNIThyG7G5DBKP4GEoFeUKd5HXZXqdEqC8kUl2TSGVFYuRvEsfnD7UDlkLH5z77PQHzlf5krlwkLzsYdrTB06MXAqn8IFHKms3zMj1allj5Sfbw8qF34Hz4zdlq7uX1OlbprVJif5UrDZ6XuOGKyMrLdt5nZUZeLAn9x6mjiy/1B5gLvDt9kji6WEDa14us1FsShMGiWOp/x9Tuvs0dXs4F353O/mkzZsz4r/MXA39Y4A==",
    1293: "eNrt1klX4lgUwPFNl8UQQnjm8ZK8BDAgKJpGQEBkMEAkVaUWIjI6FIMThaKWtAOlUpbTZ+hP01+toU+f3vUqm1q4+K9/595z7jvPvfrnX+633vqFC+rJ0LyBjPxfQYMp7DeYQj49EZjVE74pnWHG9V7vFsZ0dvRujKV+ewe0+GnCspwhQDZjAtn0KPK/1FEyackukRYlbqJSUcKcCBLkgmQk/JN6w7Sg003AsTFWi79uhpt5ChZHrVtgMWeBpRz4t3FYWgN0cWWcLqhgfD1jASsJiloOm8mEZCKCotHgZfXvHVr8LYDq24BpbNFMo0YzzRpkmlUr06og9E8lhJqbDKqvI7i9YqXLCgT5OE2pAUAmPJQxIJh0Hi1+i+ba+xB3WlZ83ETcSYPlTuqY69Z5rrsrsN1tgT2p2dhOSUCHed7a/IjprRQH8mFkznohEbMDvU+L/xXy5x3EX7RZvneE+T8ObPhyz4EvWxP4qini67oTX+64uF7VxZ4VnKizKsK9jIOuRW1UTsJkeoIxRLT4XSRcdjnh5oQX+h278P1IFG4PJvm7PQ9/3/TiQd2L73dm8W11hr0ueJmL1WnrsTJFt6JuS1kSyRXRYVzS4p+xtv4Zb7vr2m33HVEYHLmFh32v8LMl8Y+NOf5p14+ftoL4ZznADjYCbH/Fjy4yPvprVAJfJK+54PQQqiafs30/tdnuTiaEQXtoH3iFx6aPf64H+ZedMH6tLeDXcpR7LkTZx1yUuVcX0LUcoc8i82Bf8lM18Xfisxb/BAvXx8O9t0Xhbn+KHzQk/mE3MJw5gl8qi/i1GOdeN5Lsy+ck+/gxiQZKwtpPxOlvoUXQno1Qu2KQKGjxDzHfO7TzVy0nvqlP49ttHx5UQtxDMco9bSTY55zMvqylmeePafS4nEY/5BTsR2W6F0iCjjdONRwLppIWv8EN783Gne04uYvqNHtVnGP7+TB7l4sxP1aXmJ8jV1XQo7JsfZCzcBBTYD+kjPd8KcuxJ2lu2WOmiha/wqK9ssAcbYqok59Gp2tzqPcpgq7VOPq+LFvvMop1MHITWXgfU+FtOEtf+bPg22yG6kymyJYtQdS0+GsIVld5uPtpAjbUKXig+GAnHYZnchz2EjK8iin0TTRL9yMqfTOvjl/5VdCTspbTKYVqi2mywSeJqhZfpsGKzIJ80g6KcTfYWpRAYyEEDsMx0AnJ4DSogPPRvL5hkgrOZ1RL15OlOk6F3LenTV/YJaKsxR++48kAItN+gfww5zLnfLPmkhSktqUo1ZxNUgczaartVajO9NAcua6s+UjMDm2FbOA0sY2SxqIWf5Iy+NzQGJrkiNikSKRdXuKTy2/acEXIijNO7jhlsj7cc1PMkC2HQrZGrqCY6iObkY1lmDDktfjYpHNhoPNiRu/HDkOU9xhk3mf8wM8TOSFKbAoJoiIsETVeJrZGJpciamyKqCLZWIJJQwHEDGtv/7i33nrrV+tvesEOPA==",
    1295: "eNrt1l1T4mYUwPH7zhpCSAjJk4AQQEAjAgpGQCKEZBFdVBQURQPxjYY3VyrCqqyyylV32to6Y2863Zm2H2Gn0+70qxU7/Qa4M+0MF//r35zn4pzHvvT4l33YsP9RYy+//TjhkXseYjIz/UI75/tixO8ZQYMs7lpxTu127Yn73z+X7ebqP0b01kwUQsR+0lM8pBUjkFYIjcAL3AtN2KujJUeg/N1z27M+5T6F6DMpLZZJIf+mwzLLCLqR1KFpCdGtxLRIMgzDcT+s5Z1e+e657Olw87ccBpQcaijmMENxS29QNnH8nzI4Xlw34PIKju0k9WhWwJDVEApLXh0csYdOHwe1HcmHT1smb1vRg3IRJysFgqzIgKzKFFndpYnqDk1UckZCzdD40SqlLyYAur1AIqt+XCM6TWNpe/Lhz0H8YPDkVxWnTksE1TgG1FeHRnC2PwrOFDNoFi3gXGbAWd5KNrasRD3N4OqSBduPjaI5zginWABFraHy94P4WUf86ypJtyoU3VZN9JtjC31xaKMu98eoq6ILdGQXuMpPgIutceI87TKcLjn1ZcGBKpxdm2UtUNI6OXs8iK/S9k6dMl5WTcYr1UJ3ju309YGLvlFYqluYot7tesC7bR+4yXqJzpqXaCc9+GnMjX7Jscge69KkGSeWGsSvAdNFzWi8rJjpTqlvH7robtFN3co+6i7vB73cLOhlOfI2zRHdFGe4kmbxcz6A1gPTyAHrgXOWSWggvwyMrXL/3UsW+vLAQXUKLHW96+3PHAB3m3OgtxEie2vzxN2reaKbmMc7QljfDofQ1zNzSGkiAO9apqH1QXzFaG0dmaimwoCW7AQXO27Q2Zwhrzc48t1amLhN8cTdctRwm4ji3XgUf8svYG2ORxveeUR1heCCmdPnB/FfuaI92UjW8wx5uuUkmhtTRHvVT1ymgoa3SxHDzZMrCXhXiOuveRHrBAWsPSPoGu4FbXlsXqOYea41iO8P1T9kacPxugVXV514bXkKbywG8HMphL+J8/rLmKDvPLlhEbsKStiFX0SbHhF5PRGDVdsCpDBS5aeB7k1/f8RtbG3RjBUkB3YouDE16sfqfAhrhHmsGRTQFiei7YCEtqYlXdMjIQ1W1NYcAlxiBMepfenh06A7kI2cfQiPYtmQHdmeY5HC7Axy5A8i6gyP1HwCcvI0r7sfKyEn45K2OibCKiPAR9ZE45fnugHjs/L7KZt2xT2hybA+eIfl4OLEPHw4HoVLLgFWnX3zybWKmmNG1B4xCfnx2W9wpPpomzTlrJ6RNWsA2mRCUJ7hIdkShYqWGKSMCpBiitNlJlH5+XP9AWyL33y08HvvjXNsiZ7TZOjwyCbN6/aMMVfd/HL3B9vS/R/Df9qwYcP+6/0NvAdbvw==",
    1296: "eNrt1stT20YcwPG/o508BJZtJMu2bNmW8VvSvrVakeTQQw/NTJtOSpNMaFIICeEZsAM4YGODbB7/Sv+1rslMZzqTmy45cPjOHj/a30o7SvHJP6m77vqOy+qP13MqfPnNkl/XrApfGCpc1lXwPJ3wfk8mvF/n5t1f7s87P/8w1/kpjm+n8KqdImv/lf5/lTReLafx31YKvymk0Ip8pld6EiwnVe+ZknCf3pPPEMdvp9lWZ+Frbe227VmtWfpspVsNnW7WNLpha+R9aQGvmmm0oqfgn2rSe/ZAdZ7G8ZHmHyCNd5HOu3BWRmbwHjD82zzD7zpZ/6BtsE8Ng+5UM+SjpeO1rAZX0gtgWUm5v8XxfT045pmg7xtBn83KBV/orHzwhZj8BJv8CzR53zP9w06edet5ulfJkY+mgda0DHw9r3nP4/hhRpyGhhiInBiKvDjjpjjzC7KiGDErGFErOMOlYAhL/NSx/H7TYj27SPcKJt7Q8/BtIuu9jOM/MsKzR7lwvJQPx2FBnAtLXPCyiPyKiJgtIloVEV4MLmCVj50qHzRt1q9WaK9Yxju6hdbVAvgrjv8kF54/yYcXjwphtGSFE1EWU14VU1YTl7QurkhDXKFmMPUaPOo0+LjR8Ad2nR4XFsm+XkWbagWsxfEfS/+xKe1iGIlyOLMvpX1Fm+Iat8UN7AQ3nhNcOQ6/bDk8qnX8UaVNT8wW+aw38K5agx/i+Es5MV4qhF/nXhETtiimeLbndnANnODG9YKbjsevW4Bf1oE/qXpsXPLoIO+QI62D9xNNuBnHD+R7FxTEyLfEmNriAtWCCLSCqSv3LN2rNuTXTcSv6si/XET+pAzZeRHSYdYjxwsuPkh04HYc//ZbM4NTbAUDaPORW+fnnTaPWi6fNAGfztwa9i+rhE3LhEUWZuM8psMMxP00QL15F+7E8UFW3jEmP3Llt9Wx/ZNW3R822v6o5vrni5BFNmZRhbBJibKoSNmFSekoS8hAw/g4CVFvzoO7cfyWwXabebbfKLJurcIOq3XWt9vstOyyYQmykYXpuEjpWLrjnLQNSoY6xSdpjI8SCHYVEM8v6+R9Wd5npQLZsspkr1gjB4UWOTQd0s9DcpLD5HS2X+kOdEpOtZlNcV/F6PM8gvsPAIg1/9k9njXQ26yJ3hkltJFZRNt6E3/SHdzVPHyoIXwsZ91fIPK8qZw5QUcqkTaGBwqCe/cB2IrjJxe8P1IZ8CKZA6+TFnybtOF6sgE3k224o7rwkwrRgSrnnMCol8CwJ93unLQfSvsBBDv3PO9jHF8xwhVFc58pWW9ZKXivlIr3RqmBd0oLbCgO2FI8uCPPeE+BMmk+hLfu7n0ItqW9+aPrfbj7j7vrrru+t/4Fr3F/Ug==",
    1349: "eNrtlsly2lgUht8mm55iGxvbOBjbCDSCADGJGTN5CwhNjDa245g4SaV60U/TVZ02ATNISLridfqKdFd1L3qlTRYsvvVX/z3/OXVfkb/9/mrLlu8YxD+a/i/oaOpFHycX6Ghyjr6feLCnr27saezCPo6d+Kc/9/DPX14Tv/5hxx/wvZ39A2Xh/y8khIDg6MOLH3334sUepx5sNDnBP4ydxKfnXeLzFzv+GDJcbvANl9F/wfgtbpYRSBgdLmn0dkGhd3Mcu58h+MOLhxhNjomnsYP8+GzHn/EO1LQFMlBTPoh/oLL+/oYk2lcTkDjWVxlsoISx6yWFDxcYcTe/IB9eTsjHyUHgaWzHX/T2tALS0/JIV8v5IP6OlkU7WgazaGspvKOxREeLE90VQ/TUIDlQCGq48AbuZu7gw9RJj77a8VcuOnrZ29ZLvrZ+6ZeNAiobeVwycpAsIRoZUjJSlKQnA7IeDbS1ULC7IuiBgoRuFu7Q3eww/HZqx1/zykYVkY2yTzJKqAiKuAjypABylACyQR6kIWxIAImQYDBhSafDskZEuirC9Jfu6M38MHY3s+O/8kqg5hNBBbpLuAAKJG/mAi0zS3NmOsyZbIQzEwxnxqItEInxRiAm6nhc1ryJrvom2V862eu5LT8igapfBGVMAEXozkN3JsSZKaa5TsYa63i8sY4mGmYk2TRplgMkyxv+lKCfp+XVSaajHGR6Czv+KiIZZVTavHuO4kGGbpkszJuIbbxrhq2vQ6nGOphumGSmCbAMZyBZXvfkJO04L6v7+e7Sjv/SBzuHyUYOdi0dFEAy3AKxGGcyMC/0mnSmvg5k6yaRq5tYvgF8ec44L7R0d1HUjorSynHZVuz4rX2De6anKFlP0KIRZXgjnGgBOtUEgQzMDL14vm6ihbqJFBvgotg0Ti853VUSNGdJXO2VZdWOn0V7qwTc7RjcrUhI1umYoFNJ3iDSHMByTYAWYGbo9V42wHmpCU5LnPGm3NKPyoJ2UBFXuxXJlp/BrpUQ2VfoYE+lwp0VAbuNsoLugzP25luGlfes1DQ8EHe5aZyUOf240tKdVUFzVMXVTtWen8Rv5zh1s0Dp66WP6SveREe1un2WE7XTAq+7Sy3dyuv623tUbWkHVR66hdVuTVR/qdl7f+uOnwfvZ2eh27kner1ww5229soFu30M+3UE53xY5jVnhd9496HXUfvmfl2T1J9rsq3+uajRxBV8NzmGd/QI3rJDeE+c2d7iIN9R9mG3HWVJdVREdQ++9a7Fxmvl/ub+6cpe//cDH5736fdjR+Rx4ojfT/fY4Ww3N5jvFHqLncvOcqfSVuCMlddwzlZe6FU2XsiPV7Lyw1V7uf3Hbdmy5XvjL32wUCg=",
    1357: "eNrt1stW4kgAgOFFt5BULlWpqkACEsBACIRciCKIREAIiEGRRhQE9bnmaebVJnj6zKxmlU0vXPznZPfV/cRY/PW38d13f3CVFKhW0sD4v/Q0e6xaTrF6McWUT1NpTT1J5ejJSQb9/ClxP34ISXyH5T2X5VvHnGPg3/xjdvzdBLzbYDnHZIFVYUCtyDB6LpUuxGPIwngMSfwugNddDva/4v+rI3wVXApi/0IQe74gdF1eaFsc5xkAWEWWrShMuoBTJ5kk/pBH46EgTYaiNBmIUjiAUnhzDKEwQGgaF15LaNxFcNSGYuBBodsQOV8XgJXnGJ2yqXwSfyri+xkk0RSSRYjwYoLxYkzww5jih9u4EcWLgSxFfYruuhSG50QcOli4MhBoaZCtZ4RUOYl/D+kyQnR1j+lqTuivmUx+TTNkPc2SdaiQ57FK1iMVr25UadlTUdRW4NTNigNT5jpFApyslDaS+A+Irh8w3Swo3UQZ+jJX6OssR7fTPN2GBbIba2Q70sjrjYafe5q0ahfgwj0VQzPHByUFXCgZppnEX2L5ZUnl14eMvI0Uupvn6dtMo/uwRA+TM3q41clhqJN9oOPdlS5tLs7Qyi2L92aRvy1poKfmGT+J/xj7j7K8XWTp7j732y7T97FOP0YG+RzUyGdg4veeifcdU9r6NfRsG+JjrcLPijo3UEpsJ4m/IPR5If9e91O6mxTp/mvOBvkI6uSz38CfVxb+6DSlw3kT7VwLbqyG+FSt83Otxt0qFbaXxL8jdHUn0/VUJZtxgbwOy2QXVPG+b+JD7L53benj0pHezx108Bz0ZjvwxbTFlW7xUaHBTbI1Nkjif903GS+/zngBr/tn0suVIW07demt3ZT2R9f30MH14N5uwV3dg5uqK6zKDr/IN0GYqbM3SfxAit8YKs2vFRR1C+jxMj5fFwZ69hvoxbPh1nXh7uhaLbit+/DFaIlrvSU8aS4X5RwQyhY7SOJfInjTpvD2Igsn/imceWUYOQZc2g24smy4rrvixmyJm5ovbiq+sD7zhVWxxT+eetxcccCENpPN3xb5to35rpUR+o28MKyXhEmtKtwZdSGq2sJjxRWWx/mWW/xTyeeXms8/5FtcpHpgJjvsLW4yifb/+I7rCDg6BednKuiUNdAvVbhR0eRCzeJmmsPdax4XFWLzy22BudICs4wLJsRhh6jJ9JP4OS5dzkGmmsNMPaewjlpgL1SdvVINEKgNMFJtMI7XOVRcEGa9eL9jl7rs+GhLNhNAK32VxCfsiUqEkwKRUmckkzZpPm3TMnNOK0yHmsw1tdgg3uMBtdnh0cQOO5Ac5gbZTD+2e0I9ffn9H/fdd9/9af0DQYK+sA==",
    1363: "eNrtlklvIkcUxw8zQFf1Ur0ZaDDN0tALvTfGLKYNGNrYxhvCeMCAnQ8SyZIvOSTRHLIo+QZRpDkmh2SUfLU0IyVCiXLqOcyBw096/9OvXr3SU8mXP/4p79jxCVOOw0o5AeX/Q0qADZViHEj5OFbcjydEIRbP8LFYkn79msFfvSKj+C1AODYg3A3WBvgP3gYzrA1I2FWAWyqAehmDSh7DpEw8kQvPkELhGaL4mxAdNXHUaaDUsEnQfpNAnQ0N8gP+IUl1Dkiq7ZFk0ybIuo7jjgyhngegnMYSOTYeS0bx9wh6UDNmL+ro7a81c/bSRUxwvIGmA5+mT0OCI4YeNGnUryPKdxDZrFK4J5FQz+KYxIN4NpI/Y3z2d61cfPNbL1NZDzj2asCzVychfZ697O4x4w5PnzV5FNQ4qmexZEumoSsioCXJeDGKv+Esv9zO9dry69MkNz1NcdMgzd0NBG7aF9jJscDctAV6XE+jUztFddU9vJHnoJViEnKk99d7/nk7G4OXd6MMPz/N8vMgxy0GIjfvi9ybY5G9a4vMpJ5Dl/Y+FagZwi+k4UE6iRlR/OrFt79vZ2X8/fuRyC+DAr8alvjVicStehK39CV20ZKY2UGJnthF6kLNEycFEbaFLOZF2wE//PHvHBT59UDiH/sy99RVuCdfZddtlV02VGbuKfSdKVPXSpkY5SW8my6Axsf2hz2vezL36GvcU6fKPrV09rFhMKuaQS9sHc30KnVb0YhzUcFP0mXQjuJX/nP/3733K+yyo7Kr0LtumszjocWsaxa9ciz6wbTQvWpSE0knxrkqPkwpwI/iN/rPP23navDyriUz84bGPNQNZrnxeg69sh20NF200Bw0q9jkpGgRl1kDBkkNHEfxu+7ii+1sNh++OpDpO69K3zsmmts2Wmy8uovmmofuZZeaSi55K9r4OGPBYE8H3Sj+WlZ7s71/LKW0tGR0Y1bRRDfRVLOpmepSM8WjZmWPnJY8cpJ3iet9Bz9PW3DIG9H6NymirtnTz+Wzt7+otemzViCHSoU8kzVyXDHJ67JN3mz6LbrEbcEjbkSPuMq6+Fhw4GjPAiesgUWa/2aPSzS0pBR3VMoQzaIIO4Uy3s+reCDq+Ei08AvRwce50PnB68LztAtHSRsOOQv0aAPrRPFn8EQxg7BKhsW0TBpYQg4cCBJoCTL0hSrsCyYchPccpG0YpJxw3qGXt8Fg42ZMzEd6ohXFz4GYwJGxHMfES1wyofLZhMkXsRpfxhq8ih3xOvDDGXd5E/Q2TtYCXcbCjmkT64TuNqklDnf/uB07dnxq/AXpVPDQ",
]

private let identityReferences: [Int: String] = [
    461: "eNpT85m5X20Uj+JBjBmoACixv0JUvoZcPGr/qP2j9o/aP2r/qP1D1f6Brn9Huv2jeBSP4lFMCwwAaBf3qA==",
    462: "eNpjYBgFo2BwAwWHxoVqPjP3U4KJsadCVL4GG6bU7lH7R+0ftX/U/lH7R+0fzPbjAiPdfnq1P0bBKBgFo4CeAABisoQj",
    464: "eNpT85m5X20Uj+JBjIXVfOL45Wx9KMGU2B+uHTCdXDxq/6j9o/aP2j9q/6j9Q9V+SuveoW7/QLc/RvEoHsWjmBYYAGPgcaM=",
    493: "eNrtzVEJADAIQEHTmMaCplm1lZgw4R6878vqk/bHx4P4fD6fz+fzN/m2PfEFnjcE2A==",
    527: "eNpT85m5X20Uj+IhhFXcJ2wW040q4BRS0WFkYmFhYGAAUhycHAIKGmI6kfkqnpO208pue+uSVbmy+q0VovI1uHC+jG6Lg3XRKmrb7WGWvrhcTLEWn90wXCauVOdulr6EWnZb21WuA5lJjN1wNwDdKmNR0EOp3Rre0/Zmypt2kGI3DLPzyaqoek3bTYn9oLgkx24QBqZNBimTzGZK7I9Td5tIif08EgY2lNhfJKneiGymr6/kRGKxgBNXsJCzcBQl9peLKdRSYr+AE3fIULZ/oMMfPf2Rar+4q3kpNfMfqfbLe+bMpWb5Q4r9Ii6q6Wo+0/ZSs/wl1m4fX+lJCp7Fi6hVB4DqXGBNywRJ0/ixoDNvmKxH3GRq14FSplktwi6yifjsFnaWiqc0zvFhVe8JO0B+E3XVzgH5E+JfwQhRF40sWY/YSao+k3eNttNG8SgexYMdAwBqeXsF",
    593: "eNpjYBgFo2BwA2E130RxvZhiSjAx9oTwi4VjwxYmqVPJxaP2j9o/3OzXcU6eTSyWdojvAmFuPXYrZDxq/6j9o/YPLvtxAfS6FGYmKXgo2y+s7pc4kPajA3SzyMGj9o/aPwpGAQALEBtl",
]

private let linearBrightnessReferences: [Int: String] = [
    845: "eNpT85m5X20Uj+JBjBmoACixP9DYtIZcPGr/qP2j9o/aP2r/qP1D1f6Brn9Huv2jeBSP4lFMCwwAgE4CYQ==",
    846: "eNpjYBgFo2BwAwWHxoVqPjP3U4KJsSfQ2LQGG6bU7lH7R+0ftX/U/lH7R+0fzPbjAiPdfnq1P0bBKBgFo4CeAACF+Yhn",
    848: "eNpT85m5X20Uj+JBjIXVfOL45Wx9KMGU2O9gGzudXDxq/6j9o/aP2j9q/6j9Q9V+SuveoW7/QLc/RvEoHsWjmBYYAJtqeDM=",
    879: "eNpT85m5X20Uj+IhhFXcJ2wW040q4BRS0WFkYmFhYGAAUhycHAIKGmI6kfkqnpO208puKdOsFlYuEUkGPICFQ1BUyiSzidp2g/wM9CkTAxEAFC5iutGF1LJbxqKwl5GJmYWBBMAI1CBjUdBDqd2qXlN3sfPJKDOQAdj5ZFVUvabtpijOTTKbGSgAIP2U2M8jYWhLif08EgY2lNjPzMrFS4n9TKxcPBTYv4/YNI8nMzANYfsHOvwHPP0NdP4b6PJnoMtf8uufqMKBq38zmujT/mCma/tjFI/iUTyKqYUBaS54ww==",
    908: "eNpjYBgFo2AUgECgsWkNtfGo/aP2Dzf7w8PdJhKLtWw0grHhUftH7R+1f3DZTyzAZSYpeNT+UftH7R+a9o+C4QMAzg8gNQ==",
    910: "eNpjYBgFo2BwAwWHxoVqPjP3U4KJsSfQ2LQGG6bU7lH7R+0f6fZr2WgEI+NR+0ftH7V/cNmPC4x0+6nR/qDEfnSAbhY5eNT+UftHwSgAAEIK+cg=",
    915: "eNpT85m5X20Uj+JBjBmoACixP9DYtIZcTE37/U2sGwKNzWoHwn4b+/R5ml6TdoFoetvvaeHRCWNreE/d423m3EZP+60csheg8+lpv7576yZkvq5HxxZ62g8M873IfHWf6fvCw90mEoO1bDSCQZiyMmAGBn9g7Z9JV/sHOvzR05+eX/d2etqPnv9sA4tX0dN+9PInICxoOj3tRy9/ibWbWvbDyhAmVk4eBkZGJpiZpGBq1v8jzf5RPIpH8SimBQYAyWloeA==",
    964: "eNpT85m5X20Uj+JRvD84oucqtfGo/aP2Dzf7Q3L7bxKL7dKnnsOGR+0ftX/U/sFlP7EYl5mk4FH7R+0ftX9o2j+Khw8GAOh/qr4=",
    972: "eNpjYBgFo2AUgIClsmo4tfGo/aP2Dzf7bW0NU4nFcloyVtjwqP2j9o/aP7jsJxbgMpMUPGr/qP2j9g9N+0fB8AEALDt88A==",
    973: "eNpT85m5X20Uj+JBjBmoACix31JZNZxcPGr/qP3DzX5bW8NUYrGclowVCI/aP2r/qP1D0370uhRmJil41P7RdtwoHsWjeHBhACgE6zo=",
    974: "eNpjYBgFo2BwAwWHxoVqPjP3U4KJscdSWTUcG6bU7lH7R+0f6fbLaclYIeNR+0ftH7V/cNmPC4x0+6nR/qDEfnSAbhY5eNT+UftHwSgAALQ2uYE=",
    975: "eNpT85m5X20Uj+IhhFXcJ2wW040q4BRS0WFkYmFhYGAAUhycHAIKGmI6kfkqnpO208puHYey+WaapqmWyqrhuLC5hlGSjn3JPGrbrWedOcVSRT0Cn90wbKGiEalnnTWVWnZrO1YvAZlJjN1wDHSrjEVBD8X2e0/bY6ptlUWS3VDMzierouo1bTdFcQ6MS3LsBmFg2mSQMslspsR+YwOvCkrs55EwsKHEfgs13ThkM21tDVOJxXJaMlZyuirOlNiPnuZJtl9bzmYo2z/Q4Y+e/ki1X8HUJYWa+Y9U+5Udi6ZSs/whxX55Q5NgkH5qlr/E22+cruJcMYdadQCozgXWtEzgNEUIa8vbKtuldVK7DpQyzWqR19f1wWe3vJ6Wp7Jj4VRatQFUvSZuB/qtQ8HIMhLkTzktWWs5HSVHeUOzMCW71HY17yk7R9tpo3gUj+LBjgEWhUXX",
    976: "eNpT85m5X20Uj+JBjIXVfOL45Wx9KMGU2G9oEtJALh61f9T+4Wa/iXN0J7FY0cIvH4RH7R+1f9T+oWk/el0KM5MUPJTtR29/0Nv+UTyKR/EopgUGAK2TapM=",
    977: "eNpjYBgFo2BwA2E130RxvZhiSjAx9lgqq4Zjw3o22VPJxaP2j9o/3OzXdyuYTSxWtk/vAmE5LRkrZDxq/6j9o/YPLvtxAfS6FGYmKXgo2y+s7pc4kPajA3SzyMGj9o/aPwpGAQBqpzvS",
    978: "eNpT85m5X20Uj+JBjIXVfBMoxZTYr28R300uHg72WyqrhqPjUftHrv22toaphi6pk4jBStbRtSA8av+o/aP2D0370etSmJmk4FH7R9txo3gUj+LBhQG7pm5m",
    979: "eNpT85m5X20Uj+JBjBmoACix31JZNZxcTE37LdR0Yi1V1CIGwn59i/hudc8J20E0ve031bbJhrHVvabsNtM0S6On/fqWyf2o/JR+etqv5dK0Cpmv6dq6lp72q3tP3Y3C95m219bWMJUYLKclYwXClJUBM/ah8fcDzU4bQPv30dP+gQ5/9PSn5dm+gZ72o+c/Q9fMafS031TbGqX8sbJ3KKKn/ejlL7F2U8t+WBnCxMrJw8DIyAQzkxRMzfp/pNk/ikfxKB7FtMAAoOAXZQ==",
    1004: "eNrtwQENAAAAwqD3T20PBxQAAADwbhAAAAE=",
    1133: "eNrtwQENAAAAwqD3T20PBxQAAADwbhAAAAE=",
    1136: "eNrtwQENAAAAwqD3T20PBxQAAADwbhAAAAE=",
]
