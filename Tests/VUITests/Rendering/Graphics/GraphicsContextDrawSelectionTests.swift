import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextDrawSelectionTests: XCTestCase {
    @MainActor
    func testIdentityColorFilterRootSelection() async throws {
        try await checkScenes(Array(0..<16) + [24])
    }

    @MainActor
    func testNonidentityColorFilterRootSelection() async throws {
        try await checkScenes(Array(16..<24) + Array(48..<54))
    }

    @MainActor
    func testMaskLayerRejectsDisjointChildren() async throws {
        try await checkScenes(Array(25..<31))
    }

    @MainActor
    func testRetainedPublicLayerSelection() async throws {
        try await checkScenes([31, 33, 34, 36, 37, 38])
    }

    @MainActor
    func testOverlappingColorFilterSourcesRemainSelected() async throws {
        try await checkScenes([39, 41, 42, 43, 44])
    }

    @MainActor
    func testReceivingTransformSelection() async throws {
        try await checkScenes([45, 47])
    }

    @MainActor
    func testRectangularStrokeRasterAndCopyDomain() async throws {
        // Keep the same complete references and bound as the other controls.
        // Stroke ink and the destructive primitive mesh domain are distinct.
        try await checkScenes([32, 35, 40, 46])
    }

    @MainActor
    func testAcuteMiterInkAndCompleteRasterOutput() async throws {
        // The centerline's half-width box misses the clip, but the miter
        // reaches it. Keep the complete raster references and ordinary bound.
        try await checkScenes([54, 55])
    }

    @MainActor
    private func checkScenes(_ scenes: [Int]) async throws {
        try await withGraphicsTestDeviceContext { device in
            let size = CGSize(width: 32, height: 32)
            var retainedDeviceResources: AnyObject?
            for scene in scenes {
                let compressed = try XCTUnwrap(Data(base64Encoded: selectionReferences[scene]!))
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
                        selectionScene(&recorder, scene: scene)
                        recorder.recording!.moveContents().draw(in: context)
                    } else {
                        selectionScene(&context, scene: scene)
                    }
                    context.finish()
                    let done = expectation(description: "draw selection readback")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 10)
                    let actual = try readGraphicsRGBA8(context.backdrop, device: device)
                    if scene >= 54 {
                        XCTAssertTrue(actual.enumerated().contains {
                            ($0.offset % 4 == 0 && $0.element > 0) ||
                                ($0.offset % 4 == 3 && $0.element < 255)
                        }, "scene \(scene), miter contribution was rejected")
                    }
                    if let directory = ProcessInfo.processInfo.environment["VUI_SELECTION_CAPTURE_DIRECTORY"] {
                        let folder = URL(fileURLWithPath: directory)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        try Data(actual).write(to: folder.appendingPathComponent("vui-\(scene)-\(recorded).rgba"))
                    }
                    let maximum = zip(actual, reference).map { abs(Int($0) - Int($1)) }.max()!
                    XCTAssertLessThanOrEqual(maximum, 2,
                        "scene \(scene), recorded \(recorded), maximum \(maximum)")
                    if recorded { XCTAssertTrue(actual == immediate, "scene \(scene), replay differs") }
                    else { immediate = actual }
                }
            }
            withExtendedLifetime(retainedDeviceResources) {}
        }
    }
}

private func selectionScene(_ context: inout GraphicsContext, scene: Int) {
    let full = CGRect(x: 0, y: 0, width: 32, height: 32)
    let small = CGRect(x: 1, y: 1, width: 4, height: 4)
    let large = CGRect(x: 4, y: 4, width: 24, height: 24)
    let clip = CGRect(x: 8, y: 8, width: 16, height: 16)
    let plain = FillStyle(antialiased: false)
    func draw(_ target: inout GraphicsContext, kind: Int, rect: CGRect = small) {
        switch kind {
        case 0:
            target.fill(Path(rect), with: .color(.white), style: plain)
        case 1:
            target.stroke(Path(rect), with: .color(.white), lineWidth: 1)
        case 2:
            let image = Image(size: CGSize(width: 4, height: 4)) { inner in
                inner.fill(Path(CGRect(x: 0, y: 0, width: 4, height: 4)),
                           with: .color(.white), style: plain)
            }
            target.draw(image, in: rect)
        default:
            target.draw(Text("M").font(.system(size: 4)).foregroundColor(.white),
                        at: rect.origin, anchor: .topLeading)
        }
    }
    context.fill(Path(full), with: .color(.blue), style: plain)
    if scene == 24 { return }
    if scene >= 54 {
        context.blendMode = .copy
        context.clip(to: Path(CGRect(x: 8, y: 0, width: 16, height: 16)), style: plain)
        context.addFilter(.brightness(scene == 54 ? 0 : 0.01))
        var path = Path()
        path.move(to: CGPoint(x: 1, y: 1))
        path.addLine(to: CGPoint(x: 5, y: 3))
        path.addLine(to: CGPoint(x: 1, y: 3.5))
        context.stroke(path, with: .color(.white),
                       style: StrokeStyle(lineWidth: 2, miterLimit: 10))
        return
    }
    if scene < 24 {
        let mode = scene / 4
        context.blendMode = mode % 2 == 0 ? .copy : .normal
        context.clip(to: Path(clip), style: plain)
        if mode < 2 { context.addFilter(.brightness(0)) }
        else if mode < 4 { context.addFilter(.colorMatrix(ColorMatrix())) }
        else { context.addFilter(.brightness(0.01)) }
        draw(&context, kind: scene % 4)
    } else if scene < 31 {
        context.blendMode = .copy
        context.clipToLayer { layer in
            layer.clip(to: Path(clip), style: plain)
            if scene == 29 { layer.addFilter(.colorMatrix(ColorMatrix())) }
            else if scene == 30 { layer.addFilter(.brightness(0.01)) }
            else if scene != 28 { layer.addFilter(.brightness(0)) }
            draw(&layer, kind: scene == 26 ? 1 : scene == 27 ? 2 : 0)
        }
        context.fill(Path(full), with: .color(.white), style: plain)
    } else if scene < 39 {
        context.blendMode = .copy
        let parentStyle = (34...36).contains(scene) || scene == 38
        let matrix = scene >= 37
        if parentStyle {
            context.clip(to: Path(clip), style: plain)
            context.addFilter(matrix ? .colorMatrix(ColorMatrix()) : .brightness(0))
        }
        context.drawLayer { layer in
            if !parentStyle {
                layer.clip(to: Path(clip), style: plain)
                layer.addFilter(matrix ? .colorMatrix(ColorMatrix()) : .brightness(0))
            }
            let kind = scene < 34 ? scene - 31 : scene < 37 ? scene - 34 : scene == 38 ? 2 : 0
            draw(&layer, kind: kind)
        }
    } else if scene < 45 {
        context.blendMode = .copy
        context.clip(to: Path(clip), style: plain)
        context.addFilter(.brightness(scene < 42 ? 0 : 0.01))
        draw(&context, kind: (scene - 39) % 3, rect: large)
    } else if scene < 48 {
        context.blendMode = .normal
        context.clip(to: Path(clip), style: plain)
        context.addFilter(.brightness(0))
        context.translateBy(x: 7, y: 7)
        draw(&context, kind: scene - 45)
    } else {
        context.blendMode = scene < 51 ? .copy : .normal
        context.clip(to: Path(clip), style: plain)
        var matrix = ColorMatrix()
        matrix.a5 = 1
        context.addFilter(.colorMatrix(matrix))
        draw(&context, kind: (scene - 48) % 3)
    }
}

private let selectionReferences: [Int: String] = [
    54: "KLUv/WAADw0BADgAiP8AiACICIBwgx3n3f13MGnn3MWn4sCkIIFzkzWQAg==",
    55: "KLUv/WAADw0BAEAAiP///////wcA3O9+8Ad+kDe4KnUMTIUx4EAgAfclAg==",
    0: "KLUv/WAAD10AACAAiP//AQD5518i",
    1: "KLUv/WAAD10AACAAiP//AQD5518i",
    2: "KLUv/WAAD10AACAAiP//AQD5518i",
    3: "KLUv/WAAD10AACAAiP//AQD5518i",
    4: "KLUv/WAAD10AACAAiP//AQD5518i",
    5: "KLUv/WAAD10AACAAiP//AQD5518i",
    6: "KLUv/WAAD10AACAAiP//AQD5518i",
    7: "KLUv/WAAD10AACAAiP//AQD5518i",
    8: "KLUv/WAAD10AACAAiP//AQD5518i",
    9: "KLUv/WAAD10AACAAiP//AQD5518i",
    10: "KLUv/WAAD10AACAAiP//AQD5518i",
    11: "KLUv/WAAD10AACAAiP//AQD5518i",
    12: "KLUv/WAAD10AACAAiP//AQD5518i",
    13: "KLUv/WAAD10AACAAiP//AQD5518i",
    14: "KLUv/WAAD10AACAAiP//AQD5518i",
    15: "KLUv/WAAD10AACAAiP//AQD5518i",
    16: "KLUv/WAAD10AACAAiP//AQD5518i",
    17: "KLUv/WAAD10AACAAiP//AQD5518i",
    18: "KLUv/WAAD10AACAAiP//AQD5518i",
    19: "KLUv/WAAD10AACAAiP//AQD5518i",
    20: "KLUv/WAAD10AACAAiP//AQD5518i",
    21: "KLUv/WAAD10AACAAiP//AQD5518i",
    22: "KLUv/WAAD10AACAAiP//AQD5518i",
    23: "KLUv/WAAD10AACAAiP//AQD5518i",
    24: "KLUv/WAAD10AACAAiP//AQD5518i",
    25: "KLUv/WAAD10AACAAiP//AQD5518i",
    26: "KLUv/WAAD10AACAAiP//AQD5518i",
    27: "KLUv/WAAD10AACAAiP//AQD5518i",
    28: "KLUv/WAAD10AACAAiP//AQD5518i",
    29: "KLUv/WAAD10AACAAiP//AQD5518i",
    30: "KLUv/WAAD10AACAAiP//AQD5518i",
    31: "KLUv/WAAD5UAABgAAP8EAHkFH9oHRgWgw58CNg==",
    32: "KLUv/WAADzUBAHD/AAAAAAAAAAAAAAAAAAcAZAU+EAwQFIEOuIHiwsBQQUB6NWAD",
    33: "KLUv/WAAD5UAABgAAP8EAHkFH9oHRgWgw58CNg==",
    34: "KLUv/WAAD5UAABgAAP8EAHkFH9oHRgWgw58CNg==",
    35: "KLUv/WAADzUBAHD/AAAAAAAAAAAAAAAAAAcAZAU+EAwQFIEOuIHiwsBQQUB6NWAD",
    36: "KLUv/WAAD5UAABgAAP8EAHkFH9oHRgWgw58CNg==",
    37: "KLUv/WAAD5UAABgAAP8EAHkFH9oHRgWgw58CNg==",
    38: "KLUv/WAAD5UAABgAAP8EAHkFH9oHRgWgw58CNg==",
    39: "KLUv/WAAD70AACAAiP//BQDtuwqJG5gPc6PAggkkUF0i",
    40: "KLUv/WAADw0CAHAAiP//AAAA/wAAAAAAABKggCsdYN5kbHWEg1IEc05VwLRocKHi8KQ0/VMnHG9mEDF87+KTQXsEpnP+oqkCVCUD",
    41: "KLUv/WAAD70AACAAiP//BQDtuwqJG5gPc6PAggkkUF0i",
    42: "KLUv/WAAD80AACAAiP//BQDdPwgVJD74HzYyJwxIIAP/JQI=",
    43: "KLUv/WAAD80AACAAiP//BQDcRwgVJD74H3QyJxBIQAP/JQI=",
    44: "KLUv/WAAD80AACAAiP//BQDdPwgVJD74HzYyJwxIIAP/JQI=",
    45: "KLUv/WAAD7UAACAAiP//BQDdAR/CB0aFnxwABGTgv0Q=",
    46: "KLUv/WAADx0BACAAiP//CoDQ8zGC//KMufoDJN2DXAcUEI+BUXszE1BSWXVl",
    47: "KLUv/WAAD7UAACAAiP//BQDdAR/CB0aFnxwABGTgv0Q=",
    48: "KLUv/WAAD10AACAAiP//AQD5518i",
    49: "KLUv/WAAD10AACAAiP//AQD5518i",
    50: "KLUv/WAAD10AACAAiP//AQD5518i",
    51: "KLUv/WAAD10AACAAiP//AQD5518i",
    52: "KLUv/WAAD10AACAAiP//AQD5518i",
    53: "KLUv/WAAD10AACAAiP//AQD5518i",
]
