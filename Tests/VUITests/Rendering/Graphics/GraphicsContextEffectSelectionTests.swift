import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextEffectSelectionTests: XCTestCase {
    @MainActor
    func testRecordedStyledBoundsPreserveNativeSelectionInputs() async throws {
        try await withGraphicsTestDeviceContext { device in
            let size = CGSize(width: 32, height: 32)
            var retainedDeviceResources: AnyObject?
            for scene in 0..<92 {
                let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                let context = try XCTUnwrap(GraphicsContext(
                    sceneResources: SceneResources(), environment: .init(),
                    viewport: CGRect(origin: .zero, size: size),
                    contentOffset: .zero, contentScaleFactor: 1,
                    resolution: size, commandBuffer: commands))
                retainedDeviceResources = context.deviceResources
                context.clear(with: .clear)
                var recorder = context.recordingContext(size: size)
                recorder.clip(to: Path(CGRect(origin: .zero, size: size)),
                              style: .init(antialiased: false))
                effectSelectionScene(&recorder, scene: scene)
                let items = try XCTUnwrap(recorder.recording).items
                XCTAssertEqual(items.count, scene == 36 ? 1 : 2, "scene \(scene)")
                for (index, item) in items.enumerated() {
                    let bounds = item.styledBounds(item.style, flags: [])
                    let bits = [bounds.origin.x, bounds.origin.y, bounds.size.x, bounds.size.y].map(\.bitPattern)
                    let expected = index == 0 ? [0, 0, 1107296256, 1107296256] : effectSelectionBoundsReferences[scene]
                    XCTAssertEqual(bits, expected, "scene \(scene), item \(index)")
                }
                context.finish()
                let done = expectation(description: "bounds input resources")
                commands.addCompletedHandler { _ in done.fulfill() }
                XCTAssertNoThrow(try commands.commit())
                wait(for: [done], timeout: 10)
            }
            withExtendedLifetime(retainedDeviceResources) {}
        }
    }

    @MainActor
    func testFilteredSourceSelection() async throws {
        try await checkScenes(Array(0..<37))
    }

    @MainActor
    func testFilteredPublicLayerSelection() async throws {
        try await checkScenes(Array(37..<49))
    }

    @MainActor
    func testGradientImageSelection() async throws {
        try await checkScenes(Array(49..<64))
    }

    @MainActor
    func testPublicLayerBlendSelection() async throws {
        try await checkScenes(Array(64..<90))
    }

    @MainActor
    func testSelectedLayerRetainsDisjointChildren() async throws {
        try await checkScenes([90, 91])
    }

    @MainActor
    private func checkScenes(_ scenes: [Int]) async throws {
        try await withGraphicsTestDeviceContext { device in
            let size = CGSize(width: 32, height: 32)
            var retainedDeviceResources: AnyObject?
            for scene in scenes {
                let compressed = try XCTUnwrap(Data(base64Encoded: effectSelectionReferences[scene]))
                let output = OutputStream.toMemory()
                guard case .success = decompress(input: InputStream(data: compressed),
                                                 output: output, algorithm: .zstd) else {
                    XCTFail("Invalid reference")
                    return
                }
                let reference = Array(try XCTUnwrap(
                    output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
                XCTAssertEqual(reference.count, 4096)
                var immediate: [UInt8] = []
                for recorded in [false, true] {
                    let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                    var context = try XCTUnwrap(GraphicsContext(
                        sceneResources: SceneResources(), environment: .init(),
                        viewport: CGRect(origin: .zero, size: size),
                        contentOffset: .zero, contentScaleFactor: 1,
                        resolution: size, commandBuffer: commands))
                    retainedDeviceResources = context.deviceResources
                    context.clear(with: .clear)
                    if recorded {
                        var recorder = context.recordingContext(size: size)
                        effectSelectionScene(&recorder, scene: scene)
                        recorder.recording!.moveContents().draw(in: context)
                    } else {
                        effectSelectionScene(&context, scene: scene)
                    }
                    context.finish()
                    let done = expectation(description: "effect selection readback")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 10)
                    let actual = try readGraphicsRGBA8(context.backdrop, device: device)
                    if let directory = ProcessInfo.processInfo.environment["VUI_EFFECT_SELECTION_CAPTURE_DIRECTORY"] {
                        let folder = URL(fileURLWithPath: directory)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        try Data(actual).write(to: folder.appendingPathComponent("vui-\(scene)-\(recorded).rgba"))
                    }
                    let maximum = zip(actual, reference).map { abs(Int($0) - Int($1)) }.max()!
                    XCTAssertLessThanOrEqual(maximum, 2,
                        "scene \(scene), recorded \(recorded), maximum \(maximum)")
                    if recorded {
                        XCTAssertTrue(actual == immediate, "scene \(scene), replay differs")
                    } else {
                        immediate = actual
                    }
                }
            }
            withExtendedLifetime(retainedDeviceResources) {}
        }
    }
}

private func effectSelectionScene(_ context: inout GraphicsContext, scene: Int) {
    let full = CGRect(x: 0, y: 0, width: 32, height: 32)
    let small = CGRect(x: 1, y: 1, width: 4, height: 4)
    let clip = CGRect(x: 8, y: 8, width: 16, height: 16)
    let plain = FillStyle(antialiased: false)
    func makeImage() -> VUI.Image {
        VUI.Image(size: CGSize(width: 4, height: 4)) { inner in
            inner.fill(Path(CGRect(x: 0, y: 0, width: 4, height: 4)),
                       with: .color(.white), style: plain)
        }
    }
    func draw(_ target: inout GraphicsContext, kind: Int, rect: CGRect) {
        switch kind {
        case 0: target.fill(Path(rect), with: .color(.white), style: plain)
        case 1: target.stroke(Path(rect), with: .color(.white), lineWidth: 1)
        default: target.draw(makeImage(), in: rect)
        }
    }
    context.fill(Path(full), with: .color(.blue), style: plain)
    if scene == 36 { return }
    if scene >= 82 {
        let modes: [GraphicsContext.BlendMode] = [.copy, .sourceIn, .sourceAtop, .destinationOver,
                                                .destinationIn, .destinationAtop, .xor, .clear]
        context.blendMode = scene < 90 ? modes[scene - 82] : .normal
        context.drawLayer { layer in
            layer.clip(to: Path(clip), style: plain)
            layer.addFilter(.brightness(0))
            draw(&layer, kind: 0, rect: CGRect(x: 1, y: 10, width: 4, height: 4))
            if scene == 90 { draw(&layer, kind: 0, rect: CGRect(x: 10, y: 10, width: 4, height: 4)) }
            if scene == 91 { draw(&layer, kind: 0, rect: CGRect(x: 6, y: 10, width: 4, height: 4)) }
        }
        return
    }
    if scene >= 64 {
        let index = scene - 64
        switch index / 3 {
        case 0: break
        case 1: context.addFilter(.brightness(0))
        case 2: context.addFilter(.brightness(0.01))
        case 3: context.addFilter(.blur(radius: 0.1))
        case 4: context.addFilter(.projectionTransform(ProjectionTransform(.identity)))
        default:
            context.addFilter(.projectionTransform(ProjectionTransform(CGAffineTransform(translationX: 10, y: 0))))
        }
        context.drawLayer { layer in
            layer.clip(to: Path(clip), style: plain)
            if index % 3 < 2 { layer.addFilter(.brightness(index % 3 == 0 ? 0 : 0.01)) }
            draw(&layer, kind: 0, rect: CGRect(x: 1, y: 10, width: 4, height: 4))
        }
        return
    }
    if scene < 36 {
        context.blendMode = .copy
        context.clip(to: Path(clip), style: plain)
        switch scene / 3 {
        case 0: context.addFilter(.brightness(0))
        case 1: context.addFilter(.blur(radius: 0.1))
        case 2: context.addFilter(.blur(radius: 0.25))
        case 3: context.addFilter(.blur(radius: 1))
        case 4: context.addFilter(.projectionTransform(ProjectionTransform(.identity)))
        case 5: context.addFilter(.projectionTransform(ProjectionTransform(CGAffineTransform(translationX: 1, y: 1))))
        case 6:
            context.addFilter(.blur(radius: 0.1))
            context.addFilter(.brightness(0.01))
        case 7:
            context.addFilter(.brightness(0.01))
            context.addFilter(.blur(radius: 0.1))
        case 8: context.addFilter(.shadow(color: .black, radius: 0, x: 0, y: 0))
        case 9: context.addFilter(.contrast(1))
        case 10:
            context.addFilter(.blur(radius: 1))
            context.addFilter(.brightness(0.01))
        default:
            context.addFilter(.brightness(0.01))
            context.addFilter(.blur(radius: 1))
        }
        draw(&context, kind: scene % 3, rect: small)
        return
    }
    if scene < 49 {
        let index = scene - 37
        if index < 6 {
            context.addFilter(.projectionTransform(ProjectionTransform(CGAffineTransform(translationX: 10, y: 0))))
        } else {
            context.addFilter(.blur(radius: 3))
        }
        context.drawLayer { layer in
            let mode = index % 6
            if mode != 2 { layer.clip(to: Path(clip), style: plain) }
            if mode == 4 {
                var matrix = ColorMatrix()
                matrix.a5 = 1
                layer.addFilter(.colorMatrix(matrix))
            } else if mode != 2 {
                layer.addFilter(.brightness(mode == 3 ? 0.01 : 0))
            }
            let rect = CGRect(x: mode == 1 ? 1 : mode == 5 ? 10 : -5,
                              y: 10, width: 4, height: 4)
            draw(&layer, kind: 0, rect: rect)
        }
        return
    }
    let index = scene - 49
    context.blendMode = index / 3 == 3 ? .normal : .copy
    context.clip(to: Path(clip), style: plain)
    if index / 3 != 2 { context.addFilter(.brightness(index / 3 == 1 ? 0.01 : 0)) }
    var resolved = context.resolve(makeImage())
    switch index % 3 {
    case 0: resolved.shading = .color(.white)
    case 1:
        resolved.shading = .linearGradient(Gradient(colors: [.white, .red]),
                                          startPoint: .zero,
                                          endPoint: CGPoint(x: 32, y: 32))
    default:
        resolved.shading = .radialGradient(Gradient(colors: [.white, .red]),
                                          center: CGPoint(x: 16, y: 16),
                                          startRadius: 0, endRadius: 32)
    }
    context.draw(resolved, in: index / 3 == 4 ? CGRect(x: 4, y: 4, width: 24, height: 24) : small)
}

private let effectSelectionReferences = [
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD80AACAAiP//BQDcRwgVJD74H3QyJxBIQAP/JQI=",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD80AACAAiP//BQDcRwgVJD74H3QyJxBIQAP/JQI=",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD80AACAAiP//BQDcRwgVJD74H3QyJxBIQAP/JQI=",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD80AADAAiP//AIgFAOkAHxIHRgXvTgiQ0JD/EgE=",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD80AADAAiP//AIgFAK0AHyIHRgXnTgiQkJT/EgE=",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD40EAFIEEBqwC8zzPCuZhgwl+f/WPM8T1iWJSKLsOEvzO7m89nwnFV8lnznPRVCfQv5ifoPe8NHAGkuB+vFY4R+Rv0H+BAQYiCCJgtQyHRAQAUECif//Py3HfewCvgHBHT54Lg+a9cHyeZCsDxb8QcIPLh00Plw3fOWDeQfr9QUHrwuLD+weTBA4gOCFgQ8u83nIjQE=",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD90IANLHHCTAtwH//38BmbCyXdlesmln8v+vSXOODjRl7TYhmSM7peSWtAOZ3GgksdFMQixySBDEPw5YZOFyozY3+g7pEtimPuvRZsPwjMJr8xeD55wLyuRjhL+gypkcc6Mi8NbzN1amPgsrwFv4tvn6KGV5SkncT0lEoNCKA5AkAAYhNJbTACGMxo/zR15lEA6BHFyoH1ROv8GEwgaRaNjgTflBO/GDTXmDog578Gh4D685Q/vjOo7W7PDXIBoU+hr3Hq6ZMzQ/3oW2DqCBordxp4fzfAWYoXtjldAYg3+GPiDsEfY9XONmeHy67xL9RTpo9MZdA2bg3eB3Gx+APOKeATswO4Cf+cKMs2HDMLqwwEmi9g4h65/6RmRS7w8=",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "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",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD60AABgA/wAFgJA++QAfw4FRB0hBF6AfoA==",
    "KLUv/WAAD60AABgA/wAFgJA++QAfw4FRB0hBF6AfoA==",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD7UAACAAiP//BQD4AB8MB0YFAlLgHhPQD64=",
    "KLUv/WAAD7UAACAAiP//BQD4AB8MB0YFAlLgHhPQD64=",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD/0AACAAiP//CIDA4wH1QRXQwfknDp56IIXuYj4gux//JQE=",
    "KLUv/WAAD80AACAAiP//BgD5AB8SB0aFdVG4CQKQQT/+SwQ=",
]

private let effectSelectionBoundsReferences: [[UInt32]] = [
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [1090519040, 1090519040, 1056964608, 1056964608],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [1090519040, 1090519040, 1056964608, 1056964608],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [1090519040, 1090519040, 1056964608, 1056964608],
    [0, 0, 0, 0],
    [0, 0, 1107296256, 1107296256],
    [1092616192, 0, 0, 0],
    [1092616192, 0, 0, 0],
    [1084227584, 1092616192, 1082130432, 1082130432],
    [1092616192, 0, 0, 0],
    [1092616192, 0, 0, 0],
    [1101004800, 1092616192, 1082130432, 1082130432],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 1065353216, 1090519040, 1102053376],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [1065353216, 1065353216, 1102053376, 1102053376],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [1090519040, 1090519040, 1098907648, 1098907648],
    [1090519040, 1090519040, 1098907648, 1098907648],
    [1090519040, 1090519040, 1098907648, 1098907648],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [1092616192, 0, 0, 0],
    [1092616192, 0, 0, 0],
    [1092616192, 0, 0, 0],
    [0, 0, 1107296256, 1107296256],
    [0, 0, 1107296256, 1107296256],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 1107296256, 1107296256],
    [0, 0, 1107296256, 1107296256],
    [0, 0, 0, 0],
    [0, 0, 1107296256, 1107296256],
    [1092616192, 1092616192, 1082130432, 1082130432],
    [1090519040, 1092616192, 1073741824, 1082130432],
]
