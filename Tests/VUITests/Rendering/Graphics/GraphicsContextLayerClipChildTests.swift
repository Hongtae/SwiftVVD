import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextLayerClipChildTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?
    override func tearDownWithError() throws { retainedDeviceResources = nil }

    func testClippedLayerMasks() throws {
        try check(500..<516)
    }

    func testClippedLayerMaskAlphaAndTransforms() throws {
        try check(516..<564)
    }

    func testMultiItemClippedLayerMasks() throws {
        try check(564..<596)
    }

    private func check(_ scenes: Range<Int>) throws {
        let device = try makeGraphicsTestDeviceContext()
        for scene in scenes {
            let output = OutputStream.toMemory()
            let data = try XCTUnwrap(Data(base64Encoded: layerClipChildReferences[scene - 500]))
            guard case .success = decompress(input: InputStream(data: data), output: output, algorithm: .zstd) else {
                return XCTFail("Invalid complete alpha reference")
            }
            let native = Array(try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            let immediate = try render(scene, recorded: false, device: device)
            let recorded = try render(scene, recorded: true, device: device)
            XCTAssertEqual(recorded, immediate, "Layer child replay scene \(scene)")
            let alpha = stride(from: 3, to: immediate.count, by: 4).map { immediate[$0] }
            XCTAssertEqual(alpha.count, native.count)
            let maximum = zip(alpha, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
            XCTAssertLessThanOrEqual(maximum, 2, "Layer child scene \(scene), max \(maximum)")
        }
    }

    private func render(_ scene: Int, recorded: Bool, device: GraphicsDeviceContext) throws -> [UInt8] {
        let scale: CGFloat = scene % 2 == 0 ? 1 : 2
        let size = CGSize(width: 24, height: 24)
        let pixels = CGSize(width: 24 * scale, height: 24 * scale)
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: pixels), contentOffset: .zero, contentScaleFactor: scale,
            resolution: pixels, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            draw(&recorder, scene: scene)
            recorder.recording!.moveContents().draw(in: context)
        } else {
            draw(&context, scene: scene)
        }
        context.finish()
        let completed = expectation(description: "layer child readback")
        commands.addCompletedHandler { _ in completed.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [completed], timeout: 10)
        let result = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
        if let folder = ProcessInfo.processInfo.environment["VUI_LAYER_CLIP_CHILD_CAPTURE_DIRECTORY"] {
            let directory = URL(fileURLWithPath: folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(result).write(to: directory.appendingPathComponent("\(scene)-\(recorded).rgba"))
        }
        return result
    }

    private func draw(_ context: inout GraphicsContext, scene: Int) {
        context.clip(to: Path(CGRect(x: 0, y: 0, width: 24, height: 24)), style: FillStyle(antialiased: false))
        let ordinal = (scene - 500) % 16
        let variant = (scene - 500) / 16
        if variant % 4 >= 2 { context.translateBy(x: 1.25, y: -0.75) }
        let inverse = ordinal / 2 % 2 != 0
        let hard = FillStyle(antialiased: false)
        context.clipToLayer(opacity: variant % 2 == 0 ? 0.5 : 0.3, options: inverse ? .inverse : []) { mask in
            let ellipse = Path(ellipseIn: CGRect(x: 8, y: 2, width: 14, height: 14))
            var triangle = Path()
            triangle.move(to: CGPoint(x: 4, y: 3))
            triangle.addLine(to: CGPoint(x: 21, y: 9))
            triangle.addLine(to: CGPoint(x: 10, y: 20))
            triangle.closeSubpath()
            let clips: [Path]
            switch ordinal / 4 {
            case 0: clips = [ellipse]
            case 1: clips = [triangle]
            case 2: clips = [ellipse, triangle]
            default: clips = [triangle, ellipse]
            }
            for path in clips { mask.clip(to: path, style: hard) }
            if variant % 2 != 0 { mask.opacity = 0.7 }
            mask.fill(Path(CGRect(x: 6.25, y: 7.25, width: 10.25, height: 8.5)),
                      with: .color(variant % 2 == 0 ? .white : Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 0.6)),
                      style: hard)
            if variant >= 4 {
                mask.fill(Path(CGRect(x: 11, y: 6, width: 7, height: 9)),
                          with: .color(.white.opacity(0.4)), style: hard)
            }
            if variant >= 5 {
                mask.fill(Path(ellipseIn: CGRect(x: 5, y: 11, width: 10, height: 8)),
                          with: .color(.white.opacity(0.8)), style: hard)
            }
        }
        context.fill(Path(CGRect(x: 0, y: 0, width: 24, height: 24)),
                     with: .color(.white), style: hard)
    }
}

private let layerClipChildReferences: [String] = [
    "KLUv/WBAAcUAACgAgAAAAAegYD7A4wFDmoEHQVhKYFE6BA==",
    "KLUv/WAACEUBAEgAgAAAAAAAAAANoJA+kDPWHIyJVvSpojqXokWNFDUnbKf6h2BVORE=",
    "KLUv/WBAAcUAACj/gP///wegYD7A4wFEOoAHUViaYVE6BA==",
    "KLUv/WAACDUBAEj/gP////////8MoHA+sDNsDgxQtCKuMhYVJVrUm7Kd1B/Cqoo0",
    "KLUv/WBAAd0AADAAgAAAAAAIoKA+UCs9xpSMta6X6Fp5q6KcCA==",
    "KLUv/WAACH0BAGAAgACAAAAAAAAAAAAPoID6oDNuBgRSVL1XxdGFCI2Q0UaqJw1SoyZFF3pTVe8E",
    "KLUv/WBAAc0AADD/gP////8HoGA+cC0dRlSlKaDZlgUV5UI=",
    "KLUv/WAACGUBAFD/gP+A////////DqCAPoAz3QwUoEgFXFW0E8IIKWpQ2tSYCjWp6HACVTVM",
    "KLUv/WBAAc0AABgAgAAHgHAfRpwyWq1lKs83YScNiFkUiAE=",
    "KLUv/WAACIUBAGgAgACAAAAAAAAAAAAADqCA8AOAM90MAVJavVdV3ViLaBBBRom0E5xTBdnUYVWpEQ==",
    "KLUv/WBAAc0AACD/gP//B4AgP0acajSVJwYAF3ZSIMOiAAo=",
    "KLUv/WAACG0BAFj/gP+A/////////w2gkPQBYDPcHBBQtALOChphKYgiRYl2U5xTHdHUsaqcDg==",
    "KLUv/WBAAc0AABgAgAAHgHAfRpwyWq1lKs83YScNiFkUiAE=",
    "KLUv/WAACIUBAGgAgACAAAAAAAAAAAAADqCA8AOAM90MAVJavVdV3ViLaBBBRom0E5xTBdnUYVWpEQ==",
    "KLUv/WBAAc0AACD/gP//B4AgP0acajSVJwYAF3ZSIMOiAAo=",
    "KLUv/WAACG0BAFj/gP+A/////////w2gkPQBYDPcHBBQtALOChphKYgiRYl2U5xTHdHUsaqcDg==",
    "KLUv/WBAAcUAACgAIAAAAAegYD7A4wFDmoEHQVhKYFE6BA==",
    "KLUv/WAACEUBAEgAIAAAAAAAAAANoJA+kDPWHIyJVvSpojqXokWNFDUnbKf6h2BVORE=",
    "KLUv/WBAAcUAACj/3////wegYD7A4wFEOoAHUViaYVE6BA==",
    "KLUv/WAACDUBAEj/3/////////8MoHA+sDNsDgxQtCKuMhYVJVrUm7Kd1B/Cqoo0",
    "KLUv/WBAAd0AADAAIAAAAAAIoKA+UCs9xpSMta6X6Fp5q6KcCA==",
    "KLUv/WAACH0BAGAAIAAgAAAAAAAAAAAPoID6oDNuBgRSVL1XxdGFCI2Q0UaqJw1SoyZFF3pTVe8E",
    "KLUv/WBAAc0AADD/3/////8HoGA+cC0dRlSlKaDZlgUV5UI=",
    "KLUv/WAACGUBAFD/3//f////////DqCAPoAz3QwUoEgFXFW0E8IIKWpQ2tSYCjWp6HACVTVM",
    "KLUv/WBAAc0AABgAIAAHgHAfRpwyWq1lKs83YScNiFkUiAE=",
    "KLUv/WAACIUBAGgAIAAgAAAAAAAAAAAADqCA8AOAM90MAVJavVdV3ViLaBBBRom0E5xTBdnUYVWpEQ==",
    "KLUv/WBAAc0AACD/3///B4AgP0acajSVJwYAF3ZSIMOiAAo=",
    "KLUv/WAACG0BAFj/3//f/////////w2gkPQBYDPcHBBQtALOChphKYgiRYl2U5xTHdHUsaqcDg==",
    "KLUv/WBAAc0AABgAIAAHgHAfRpwyWq1lKs83YScNiFkUiAE=",
    "KLUv/WAACIUBAGgAIAAgAAAAAAAAAAAADqCA8AOAM90MAVJavVdV3ViLaBBBRom0E5xTBdnUYVWpEQ==",
    "KLUv/WBAAc0AACD/3///B4AgP0acajSVJwYAF3ZSIMOiAAo=",
    "KLUv/WAACG0BAFj/3//f/////////w2gkPQBYDPcHBBQtALOChphKYgiRYl2U5xTHdHUsaqcDg==",
    "KLUv/WBAAcUAACgAgAAAAAegYD7A4wFamoEHQVhKqFA6BA==",
    "KLUv/WAACE0BAEgAgAAAAAAAAAANoJA+kDPWHGdQ/LlMFdVpFy1qpKfmhNVUp2d+KicC",
    "KLUv/WBAAfUAADAA/4D///8KoPDeAZBbBzUWfQAOBiKMUqLfdMqVAQ==",
    "KLUv/WAACH0BAFAAAP+A////////DqDQegwwbcnNDCYsQ+EyVyqqJpNIoon0SU/YoFLEJ3MVmiYF",
    "KLUv/WBAAeUAADAAgIAAAAAIgKA+3EcxvlrBGYgCzzsB0E4oIAI=",
    "KLUv/WAACHUBAFgAgAAAAAAAAAAAAA2gYPgBYClac29Q8JFMdZuLCVLzJpN60iCVfVLPaHsqEQI=",
    "KLUv/WBAAQ0BADAA/4CA//8MoDD5gJmYB2oXClCYnXmfFvExsNDwTaVMGQ==",
    "KLUv/WAACH0BAFgAAP+A/////////w6goHoMsJdrBmzyQoouc1VnbpZrWronjdQEUOlkJrMqTZYC",
    "KLUv/WBAAd0AACgAgIAAAAiA4D5cnGI0FU8XADGQ3gkCV4UCIw==",
    "KLUv/WAACH0BAGAAgAAAAAAAAAAAAAANoJDuA2Az3BxsUPyRzIra4QMRHEVG+6SdtppVtHM/lYEB",
    "KLUv/WBAARUBADAA/4CA//8LgCD7uNq1Q5miAI/L6ikAGANpALguvzOVAnY=",
    "KLUv/WAACKUBAGgAAP+A////////////EaCwegxQa6nNDCYsTA1mrlRrhPj13UjiFunTNmWL2hCezCo0cwo=",
    "KLUv/WBAAd0AACgAgIAAAAiA4D5cnGI0FU8XADGQ3gkCV4UCIw==",
    "KLUv/WAACH0BAGAAgAAAAAAAAAAAAAANoJDuA2Az3BxsUPyRzIra4QMRHEVG+6SdtppVtHM/lYEB",
    "KLUv/WBAARUBADAA/4CA//8LgCD7uNq1Q5miAI/L6ikAGANpALguvzOVAnY=",
    "KLUv/WAACKUBAGgAAP+A////////////EaCwegxQa6nNDCYsTA1mrlRrhPj13UjiFunTNmWL2hCezCo0cwo=",
    "KLUv/WBAAcUAACgAIAAAAAegYD7A4wFamoEHQVhKqFA6BA==",
    "KLUv/WAACE0BAEgAIAAAAAAAAAANoJA+kDPWHGdQ/LlMFdVpFy1qpKfmhNVUp2d+KicC",
    "KLUv/WBAAfUAADAA/9////8KoPDeAZBbBzUWfQAOBiKMUqLfdMqVAQ==",
    "KLUv/WAACH0BAFAAAP/f////////DqDQegwwbcnNDCYsQ+EyVyqqJpNIoon0SU/YoFLEJ3MVmiYF",
    "KLUv/WBAAeUAADAAICAAAAAIgKA+3EcxvlrBGYgCzzsB0E4oIAI=",
    "KLUv/WAACHUBAFgAIAAAAAAAAAAAAA2gYPgBYClac29Q8JFMdZuLCVLzJpN60iCVfVLPaHsqEQI=",
    "KLUv/WBAAQ0BADAA/9/f//8MoDD5gJmYB2oXClCYnXmfFvExsNDwTaVMGQ==",
    "KLUv/WAACH0BAFgAAP/f/////////w6goHoMsJdrBmzyQoouc1VnbpZrWronjdQEUOlkJrMqTZYC",
    "KLUv/WBAAd0AACgAICAAAAiA4D5cnGI0FU8XADGQ3gkCV4UCIw==",
    "KLUv/WAACH0BAGAAIAAAAAAAAAAAAAANoJDuA2Az3BxsUPyRzIra4QMRHEVG+6SdtppVtHM/lYEB",
    "KLUv/WBAARUBADAA/9/f//8LgCD7uNq1Q5miAI/L6ikAGANpALguvzOVAnY=",
    "KLUv/WAACKUBAGgAAP/f////////////EaCwegxQa6nNDCYsTA1mrlRrhPj13UjiFunTNmWL2hCezCo0cwo=",
    "KLUv/WBAAd0AACgAICAAAAiA4D5cnGI0FU8XADGQ3gkCV4UCIw==",
    "KLUv/WAACH0BAGAAIAAAAAAAAAAAAAANoJDuA2Az3BxsUPyRzIra4QMRHEVG+6SdtppVtHM/lYEB",
    "KLUv/WBAARUBADAA/9/f//8LgCD7uNq1Q5miAI/L6ikAGANpALguvzOVAnY=",
    "KLUv/WAACKUBAGgAAP/f////////////EaCwegxQa6nNDCYsTA1mrlRrhPj13UjiFunTNmWL2hCezCo0cwo=",
    "KLUv/WBAAe0AADAAM4AAAAAJoNA+ECs9xCk2CA5e2FEzkYy5UFMG",
    "KLUv/WAACFUBAFAAMwCAAAAAAAAADqCAPrCXawZmoJhCXDUaKSqSqCeYV62RTmh8kFIFFA==",
    "KLUv/WBAAe0AADD/zID///8JoNA+ECs9xCk2CA5e2FEzkYy5UFMG",
    "KLUv/WAACFUBAFD/zP+A////////DqCAPrCXawZmoJhCXDUaKSqSqCeYV62RTmh8kFIFFA==",
    "KLUv/WBAAS0BAFAAMzMzgDMzAAAACoCAdhxGHPUUWl+zYuqDc0DuBFytNpELBX4=",
    "KLUv/WAACO0BAJgAMwAzAICAMzMzAAAAAAAAAAAAFaBgegygM24GaqCYAlyq00ZEEaTotnmT3lMjVdNukZpRQsAwAaRUhgU=",
    "KLUv/WBAAS0BAFD/zMzMgMzM////CoCAdhxGHPUUWl+zYuqDc0DuBFytNpELBX4=",
    "KLUv/WAACO0BAJj/zP/M/4CAzMzM////////////FaBgegygM24GaqCYAlyq00ZEEaTotnmT3lMjVdNukZpRQsAwAaRUhgU=",
    "KLUv/WBAAR0BADgAMzMzgDMzCoDwXhxGHNGxbp/WsjrF1BhM7gRdFzi9FwrA",
    "KLUv/WAACPUBALAAMwAzAICAMzMzAAAAAAAAAAAAAAAAFKBAsAfAM20GaqAwBbjqDERHEWQE34k2e9PUzVGaUZ07YApIqUAP",
    "KLUv/WBAAR0BADj/zMzMgMzMCoDwXhxGHNGxbp/WsjrF1BhM7gRdFzi9FwrA",
    "KLUv/WAACPUBALD/zP/M/4CAzMzM////////////////FKBAsAfAM20GaqAwBbjqDERHEWQE34k2e9PUzVGaUZ07YApIqUAP",
    "KLUv/WBAAR0BADgAMzMzgDMzCoDwXhxGHNGxbp/WsjrF1BhM7gRdFzi9FwrA",
    "KLUv/WAACPUBALAAMwAzAICAMzMzAAAAAAAAAAAAAAAAFKBAsAfAM20GaqAwBbjqDERHEWQE34k2e9PUzVGaUZ07YApIqUAP",
    "KLUv/WBAAR0BADj/zMzMgMzMCoDwXhxGHNGxbp/WsjrF1BhM7gRdFzi9FwrA",
    "KLUv/WAACPUBALD/zP/M/4CAzMzM////////////////FKBAsAfAM20GaqAwBbjqDERHEWQE34k2e9PUzVGaUZ07YApIqUAP",
    "KLUv/WBAAXUBAJAAFSAgIC05OTk+Pj4+AAA5IAALIFApXRzEo3FYAB6QncVg1cYAW4QlYHehLhs=",
    "KLUv/WAACC0CAMAAFQAgLTk+Pj4APj4APgAAAAA5ICAgACsYoIC4DqCdNgM5QDElvtLavWS2qGiiSWyyaNPXwO0GAmxqECJ0go5HKdU0AQ==",
    "KLUv/WBAAXUBAJD/6t/f39LGxsbAwMDA///G3/8LIFApXRzEo3FYAB6QncVg1cYAW4QlYHehLhs=",
    "KLUv/WAACC0CAMD/6v/f0sbAwMD/wMD/wP/////G39/f/9QYoIC4DqCdNgM5QDElvtLavWS2qGiiSWyyaNPXwO0GAmxqECJ0go5HKdU0AQ==",
    "KLUv/WBAAdUBALAAFRUVIC0VFQA5Pj4+Pi0AAAArAAAAE6BQ8g4wM7UGAVRKlYC9C0hUAwIsIQUoEGjJBVlbaRAXCpg=",
    "KLUv/WAACC0DALQCABUAFQAgLS0VFRUAACA5Pj4+OQAAPgA+AD4AAAAAAAAAACsAAAAAAAAAACigQPYG0Jc0APcIU7cVaHPjS56ZhzsrAOPmTeQNCK3Fpdw6AFow+cSgQdV001Ga41IIGGaglEqg",
    "KLUv/WBAAdUBALD/6urq39Lq6v/GwMDAwNL////U////E6BQ8g4wM7UGAVRKlYC9C0hUAwIsIQUoEGjJBVlbaRAXCpg=",
    "KLUv/WAACC0DALQC/+r/6v/f0tLq6ur//9/GwMDAxv//wP/A/8D//////////9T//////////yigQPYG0Jc0APcIU7cVaHPjS56ZhzsrAOPmTeQNCK3Fpdw6AFow+cSgQdV001Ga41IIGGaglEqg",
    "KLUv/WBAAa0BAJgAFRUVICAgLRUVOTk5Pj4+PgAADYCwXCDjRpw4of11odUyvsvc8WwAGpDcCXbX4vS+UMAE",
    "KLUv/WAACL0CADQCABUAFQAgLS0VFRU5Pj4+AD4APgAAPgAAAAAAAAAAOQAAKwAhoFD2BsCbNAA6QGHKeyoACIbDr5DEOAccGAvh4sLzwQCAhFaCetkozbFe7hATIKVaKA==",
    "KLUv/WBAAa0BAJj/6urq39/f0urqxsbGwMDAwP//DYCwXCDjRpw4of11odUyvsvc8WwAGpDcCXbX4vS+UMAE",
    "KLUv/WAACL0CADQC/+r/6v/f0tLq6urGwMDA/8D/wP//wP//////////xv//1P8hoFD2BsCbNAA6QGHKeyoACIbDr5DEOAccGAvh4sLzwQCAhFaCetkozbFe7hATIKVaKA==",
    "KLUv/WBAAa0BAJgAFRUVICAgLRUVOTk5Pj4+PgAADYCwXCDjRpw4of11odUyvsvc8WwAGpDcCXbX4vS+UMAE",
    "KLUv/WAACL0CADQCABUAFQAgLS0VFRU5Pj4+AD4APgAAPgAAAAAAAAAAOQAAKwAhoFD2BsCbNAA6QGHKeyoACIbDr5DEOAccGAvh4sLzwQCAhFaCetkozbFe7hATIKVaKA==",
    "KLUv/WBAAa0BAJj/6urq39/f0urqxsbGwMDAwP//DYCwXCDjRpw4of11odUyvsvc8WwAGpDcCXbX4vS+UMAE",
    "KLUv/WAACL0CADQC/+r/6v/f0tLq6urGwMDA/8D/wP//wP//////////xv//1P8hoFD2BsCbNAA6QGHKeyoACIbDr5DEOAccGAvh4sLzwQCAhFaCetkozbFe7hATIKVaKA==",
]
