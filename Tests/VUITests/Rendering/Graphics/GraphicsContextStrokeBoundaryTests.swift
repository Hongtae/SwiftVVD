import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextStrokeBoundaryTests: XCTestCase {
    private var retainedResources: RenderDeviceResources?
    private let blue: [UInt8] = [0, 136, 255, 255]
    private let white: [UInt8] = [255, 255, 255, 255]

    @MainActor
    func testLineAndCollinearCurveJoinsHaveIdenticalCoverage() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedResources = nil }
            for base in stride(from: 0, to: 9, by: 3) {
                let native = try reference(base)
                XCTAssertEqual(try reference(base + 1), native)
                XCTAssertEqual(try reference(base + 2), native)
                for recorded in [false, true] {
                    let line = try render(base, recorded: recorded, device: device)
                    XCTAssertEqual(pixel(native, x: 16, y: 10), white)
                    XCTAssertEqual(pixel(line, x: 16, y: 10), white)
                    if base == 0 {
                        XCTAssertLessThanOrEqual(zip(line, native).map { abs(Int($0) - Int($1)) }.max()!, 2)
                    }
                    for scene in [base + 1, base + 2] {
                        XCTAssertEqual(try render(scene, recorded: recorded, device: device), line,
                                       "join scene \(scene), recorded \(recorded)")
                    }
                }
            }
        }
    }

    @MainActor
    func testBevelAndRoundJoinCompleteRasterOutput() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedResources = nil }
            for scene in 3..<9 {
                let native = try reference(scene)
                var immediate: [UInt8]?
                for recorded in [false, true] {
                    let actual = try render(scene, recorded: recorded, device: device)
                    let maximum = zip(actual, native).map { abs(Int($0) - Int($1)) }.max()!
                    XCTAssertLessThanOrEqual(maximum, 2,
                        "join scene \(scene), recorded \(recorded), maximum \(maximum)")
                    if recorded { XCTAssertEqual(actual, immediate, "join scene \(scene), replay differs") }
                    else { immediate = actual }
                }
            }
        }
    }

    @MainActor
    func testStraightAndCoincidentControlCapsCompleteRasterOutput() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedResources = nil }
            for scene in 9..<21 {
                let native = try reference(scene)
                var immediate: [UInt8]?
                for recorded in [false, true] {
                    let actual = try render(scene, recorded: recorded, device: device)
                    let maximum = zip(actual, native).map { abs(Int($0) - Int($1)) }.max()!
                    XCTAssertLessThanOrEqual(maximum, 2,
                        "cap scene \(scene), recorded \(recorded), maximum \(maximum)")
                    if recorded { XCTAssertEqual(actual, immediate, "cap scene \(scene), replay differs") }
                    else { immediate = actual }
                }
            }
        }
    }

    @MainActor
    func testFirstCurveCapsUseTheStartTangent() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedResources = nil }
            for scene in 32..<36 {
                let native = try reference(scene)
                let nativeButt = try reference(30 + scene % 2)
                XCTAssertEqual(pixel(native, x: 8, y: 21), white)
                XCTAssertEqual(pixel(nativeButt, x: 8, y: 21), blue)
                for recorded in [false, true] {
                    XCTAssertEqual(pixel(try render(scene, recorded: recorded, device: device),
                                         x: 8, y: 21), white, "scene \(scene), recorded \(recorded)")
                }
            }
        }
    }

    @MainActor
    func testZeroLengthRoundContoursAndDashAdmission() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedResources = nil }
            // A move alone, nonround cap, and initial dash gap must stay empty.
            for scene in [21, 22, 36, 45] {
                let native = try reference(scene)
                XCTAssertEqual(native, Array(repeating: blue, count: 1024).flatMap { $0 })
                for recorded in [false, true] {
                    XCTAssertEqual(try render(scene, recorded: recorded, device: device), native)
                }
            }
            // Keep complete images. Cap edges are checked separately.
            // Test the fixed center interior rather than widening an image tolerance.
            for scene in [23, 37, 38, 39, 40, 43, 44, 46] {
                let native = try reference(scene)
                for recorded in [false, true] {
                    let actual = try render(scene, recorded: recorded, device: device)
                    for y in 15...16 {
                        for x in 15...16 {
                            XCTAssertEqual(pixel(native, x: x, y: y), white)
                            XCTAssertEqual(pixel(actual, x: x, y: y), white,
                                           "scene \(scene), recorded \(recorded)")
                        }
                    }
                    XCTAssertEqual(pixel(actual, x: 10, y: 16), blue)
                }
            }
            XCTAssertEqual(try reference(41), try reference(42))
            for recorded in [false, true] {
                XCTAssertEqual(try render(41, recorded: recorded, device: device),
                               try render(42, recorded: recorded, device: device))
            }
        }
    }

    @MainActor
    func testAllBoundaryControlsReplayExactly() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedResources = nil }
            for scene in 0..<47 {
                XCTAssertEqual(try render(scene, recorded: true, device: device),
                               try render(scene, recorded: false, device: device), "scene \(scene)")
            }
        }
    }

    private func pixel(_ buffer: [UInt8], x: Int, y: Int) -> [UInt8] {
        let start = (y * 32 + x) * 4
        return Array(buffer[start..<start + 4])
    }

    private func reference(_ scene: Int) throws -> [UInt8] {
        let compressed = try XCTUnwrap(Data(base64Encoded: strokeBoundaryReferences[scene]))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: compressed),
                                         output: output, algorithm: .zstd) else {
            XCTFail("Invalid reference")
            return []
        }
        let bytes = Array(try XCTUnwrap(output.property(
            forKey: .dataWrittenToMemoryStreamKey) as? Data))
        XCTAssertEqual(bytes.count, 4096)
        return bytes
    }

    private func render(_ scene: Int, recorded: Bool,
                        device: GraphicsDeviceContext) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = CGSize(width: 32, height: 32)
        var context = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        retainedResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            strokeBoundaryScene(&recorder, scene: scene)
            recorder.recording!.moveContents().draw(in: context)
        } else {
            strokeBoundaryScene(&context, scene: scene)
        }
        context.finish()
        let done = expectation(description: "stroke boundary readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let bytes = try readGraphicsRGBA8(context.backdrop, device: device)
        if let directory = ProcessInfo.processInfo.environment["VUI_STROKE_BOUNDARY_CAPTURE_DIRECTORY"] {
            let folder = URL(fileURLWithPath: directory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(bytes).write(to: folder.appendingPathComponent("vui-\(scene)-\(recorded).rgba"))
        }
        return bytes
    }
}

private func strokeBoundaryScene(_ context: inout GraphicsContext, scene: Int) {
    let plain = FillStyle(antialiased: false)
    context.fill(Path(CGRect(x: 0, y: 0, width: 32, height: 32)), with: .color(.blue), style: plain)
    var path = Path()
    var stroke = StrokeStyle(lineWidth: 6)
    if scene < 9 {
        stroke.lineJoin = [CGLineJoin.miter, .bevel, .round][scene / 3]
        path.move(to: CGPoint(x: 4, y: 12))
        path.addLine(to: CGPoint(x: 16, y: 12))
        switch scene % 3 {
        case 0: path.addLine(to: CGPoint(x: 16, y: 27))
        case 1: path.addQuadCurve(to: CGPoint(x: 16, y: 27), control: CGPoint(x: 16, y: 19.5))
        default: path.addCurve(to: CGPoint(x: 16, y: 27),
                              control1: CGPoint(x: 16, y: 17), control2: CGPoint(x: 16, y: 22))
        }
    } else if scene < 21 {
        let index = scene - 9
        stroke.lineCap = [CGLineCap.butt, .square, .round][index / 4]
        path.move(to: CGPoint(x: 8, y: 16))
        switch index % 4 {
        case 0: path.addLine(to: CGPoint(x: 24, y: 16))
        case 1: path.addQuadCurve(to: CGPoint(x: 24, y: 16), control: CGPoint(x: 8, y: 16))
        case 2: path.addCurve(to: CGPoint(x: 24, y: 16),
                              control1: CGPoint(x: 8, y: 16), control2: CGPoint(x: 24, y: 16))
        default: path.addCurve(to: CGPoint(x: 24, y: 16),
                              control1: CGPoint(x: 16, y: 16), control2: CGPoint(x: 24, y: 16))
        }
    } else if scene < 24 {
        stroke.lineCap = [CGLineCap.butt, .square, .round][scene - 21]
        path.move(to: CGPoint(x: 16, y: 16))
        path.addLine(to: CGPoint(x: 16, y: 16))
    } else if scene < 30 {
        let minimum = [0.0, -0.1, 0.1][(scene - 24) / 2]
        context.addFilter(.alphaThreshold(min: minimum, max: 1, color: .white))
        context.fill(Path(CGRect(x: 8, y: 8, width: 16, height: 16)), with: .color(.clear),
                     style: FillStyle(antialiased: scene % 2 == 1))
        return
    } else if scene < 36 {
        stroke.lineCap = [CGLineCap.butt, .square, .round][(scene - 30) / 2]
        path.move(to: CGPoint(x: 8, y: 20))
        if scene % 2 == 0 {
            path.addQuadCurve(to: CGPoint(x: 24, y: 20), control: CGPoint(x: 16, y: 4))
        } else {
            path.addCurve(to: CGPoint(x: 24, y: 20), control1: CGPoint(x: 8, y: 4), control2: CGPoint(x: 24, y: 4))
        }
    } else {
        stroke.lineCap = .round
        path.move(to: CGPoint(x: 16, y: 16))
        switch scene {
        case 36: break
        case 37:
            path.addLine(to: CGPoint(x: 16, y: 16))
            path.closeSubpath()
        case 38:
            path.addQuadCurve(to: CGPoint(x: 16, y: 16), control: CGPoint(x: 16, y: 16))
        case 39, 40:
            path.addCurve(to: CGPoint(x: 16, y: 16),
                          control1: CGPoint(x: 16, y: 16), control2: CGPoint(x: 16, y: 16))
            if scene == 40 { path.closeSubpath() }
        case 41:
            path.addLine(to: CGPoint(x: 16, y: 16))
            path.addLine(to: CGPoint(x: 24, y: 16))
        case 42:
            path.addLine(to: CGPoint(x: 24, y: 16))
            path.addLine(to: CGPoint(x: 24, y: 16))
        case 43:
            path.addLine(to: CGPoint(x: 16, y: 16))
            path.move(to: CGPoint(x: 4, y: 8))
            path.addLine(to: CGPoint(x: 12, y: 8))
        case 44, 45:
            path.addLine(to: CGPoint(x: 16, y: 16))
            stroke.dash = [4, 4]
            stroke.dashPhase = scene == 44 ? 0 : 5
        case 46:
            path.addLine(to: CGPoint(x: 16, y: 16))
            path.addLine(to: CGPoint(x: 16, y: 16))
        default: preconditionFailure()
        }
    }
    context.stroke(path, with: .color(.white), style: stroke)
}

private let strokeBoundaryReferences = [
    "KLUv/WAAD/UAADAAiP//AIgHICA3d8kq/OkHOBBpUAXWxJBCIn5NBA==",
    "KLUv/WAAD/UAADAAiP//AIgHICA3d8kq/OkHOBBpUAXWxJBCIn5NBA==",
    "KLUv/WAAD/UAADAAiP//AIgHICA3d8kq/OkHOBBpUAXWxJBCIn5NBA==",
    "KLUv/WAADyUBAEAAiP//AIj//wkgELs7yVT40w86YHgq/sE06AQmiuEMifgPEQ==",
    "KLUv/WAADyUBAEAAiP//AIj//wkgELs7yVT40w86YHgq/sE06AQmiuEMifgPEQ==",
    "KLUv/WAADyUBAEAAiP//AIj//wkgELs7yVT40w86YHgq/sE06AQmiuEMifgPEQ==",
    "KLUv/WAADw0BADAAiP//AIgIoHCDhQPwXO7J1D//wBkyWAUpIapOJeJHJA==",
    "KLUv/WAADw0BADAAiP//AIgIoHCDhQPwXO7J1D//wBkyWAUpIapOJeJHJA==",
    "KLUv/WAADw0BADAAiP//AIgIoHCDhQPwXO7J1D//wBkyWAUpIapOJeJHJA==",
    "KLUv/WAAD80AADAAiP//AIgFAF3CD4kGpgK7ERZIIVP/JQI=",
    "KLUv/WAAD80AADAAiP//AIgFAGHCD4kGpgJdCAugoVL/JQI=",
    "KLUv/WAAD80AACAAiP//BgBh7j/8GpgKCBL4DAcABqr0XyI=",
    "KLUv/WAAD70AACAAiP//BQBh7j8kGlgF1waCAyio1H+J",
    "KLUv/WAAD70AACAAiP//BQBp7j8kGlgFbyPCgAk06r9E",
    "KLUv/WAAD70AACAAiP//BQBp7j8kGlgFbyPCgAk06r9E",
    "KLUv/WAAD80AACAAiP//BgBt7j/MGpgKEFDwhgeADKr0XyI=",
    "KLUv/WAAD70AACAAiP//BQBt7j8kGlgFb2PDgQkk6r9E",
    "KLUv/WAAD30BAGAAiP///////wCI//8KgKDjAxeOB/4/WKAfA4S6g5RhEg0MlfAJjjBxFG6F/rsD",
    "KLUv/WAADx0BAFAAiP//AIgAiP//BwCTngV++MOjcDowKhCYABfCBmiI1H+J",
    "KLUv/WAADy0BADAAiP////8JgJBD4wXSlWeB/w+PPh0YFZz/h4kdOo/4bJX+mwI=",
    "KLUv/WAADx0BAFAAiP//AIgAiP//BwCTngV++MOjcDowKhCYABfCBmiI1H+J",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD1UBAFAAiP//AIgAiP//CoCQQ+M3Dgf+Bep9DRDqDlJoigeGAvWUm8DLGv13Bw==",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAADzUCADAAiP//AIgYgPCFMRmkq1wL/oZpVIvkCeB9SKYe4ZxP8jSYfzD0/jDtKROc2cBQ5KLvTuxOdKc8fJp/mIAymzsB3Kbivyk=",
    "KLUv/WAAD/UBACAAiP//FoDw5eHcatWbYBXD5uluP6A6wvkNDHXrs39MzUzUAM2AygaGIof+4U0MJnD+DxMQ2cRMQMxUqisD",
    "KLUv/WAADz0CAEAAiP//AIgAiBmg0MMxwFAiqloDG4wvf/2KFt6bjksflrQfpE566UZ/IHo/pl5mHbMBFBl9TCwT6SQPTPM3QUljOh5S8dMU",
    "KLUv/WAADwUCACAAiP//F6Dw5cAopNpYDHFWXfW9VVEaIvcNo/5YdeT8Bk/devZ/ala0oSwqGxhFRv/QxCc7/zNBZBMTip1KtWQ=",
    "KLUv/WAADyUCAEAAiP//AIgAiBegwENjYF4o5nKXnO2PKKEjDkiDA6gcWvpPhD7zD0fvZ1Ov5pzZYIpA3yk7EU55aJr/U0sYT3BLxU9l",
    "KLUv/WAADwUCACAAiP//F6Dw5aAqnNva6UxddbaseiiidIpD1Barw85vMNTtsz9TM6M9yqKyQSgC+ocnftL534kjmzxd7FQqKgM=",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAADw0BAEAAiP//AIj//weAwOMBsx4F/sN75wOjQl0tTQpkY/XfHQ==",
    "KLUv/WAADw0BAEAAiP//AIj//weAwOMBsx4F/sN75wOjQl0tTQpkY/XfHQ==",
    "KLUv/WAADw0BAEAAiP//AIj//weAwOMBsx4F/sN75wOjQl0tTQpkY/XfHQ==",
    "KLUv/WAADw0BAEAAiP//AIj//weAwOMBsx4F/sN75wOjQl0tTQpkY/XfHQ==",
    "KLUv/WAAD/UAACAAiP//B4DA4wGXngX+Dx8dD4xKOOvaoAPTWP13Bw==",
    "KLUv/WAAD/UAACAAiP//B4DA4wGXngX+Dx8dD4xKOOvaoAPTWP13Bw==",
    "KLUv/WAAD20BADAAiP//AIgMgLAD4zWBH48TpHo+eCq8xpMr/bspVR8+Oh4YFZz+wyQQNZDqyg==",
    "KLUv/WAADw0BAEAAiP//AIj//weAwOMBsx4F/sN75wOjQl0tTQpkY/XfHQ==",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAADw0BAEAAiP//AIj//weAwOMBsx4F/sN75wOjQl0tTQpkY/XfHQ==",
]
