import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextColorMatrixSourceTests: XCTestCase {
    @MainActor
    func testBoundedFilterInitializesUnsampledPixels() async throws {
        try await withGraphicsTestDeviceContext(checkBoundedFilter)
    }

    private func checkBoundedFilter(device: GraphicsDeviceContext) throws {
        // A later full-texture composition must see transparent pixels outside
        // the filter domain, including when the target was previously populated.
        let bounds: [CGRect?] = [
            CGRect(x: 4, y: 5, width: 10, height: 9),
            .zero, .null, CGRect(x: 30, y: 30, width: 3, height: 3), nil
        ]
        for extended in [false, true] {
            for scale: CGFloat in [1, 2] {
                for domain in bounds {
                    let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                    let size = CGSize(width: 24 * scale, height: 24 * scale)
                    let viewport = CGRect(origin: .zero, size: size)
                    let context = try XCTUnwrap(GraphicsContext(
                        sceneResources: SceneResources(), environment: .init(),
                        viewport: viewport, contentOffset: .zero,
                        contentScaleFactor: scale, resolution: size,
                        commandBuffer: commands))
                    context.clear(with: .clear)
                    let source = try XCTUnwrap(context.beginRenderPass(
                        viewport: viewport, renderTarget: context.sourceTexture,
                        loadAction: .clear, clearColor: .white,
                        useStencil: false, useMSAA: false))
                    source.end()
                    if extended { XCTAssertTrue(context.preserveExtendedColor()) }
                    let previous = try XCTUnwrap(context.beginRenderPass(
                        viewport: viewport, renderTarget: context.renderTargets.composited,
                        loadAction: .clear, clearColor: BackendColor(r: 1, g: 0, b: 1, a: 1),
                        useStencil: false, useMSAA: false))
                    previous.end()
                    XCTAssertTrue(context.applyColorMatrixFilter(
                        .identity, options: [], sourceBounds: domain))
                    context.finish()
                    let done = expectation(description: "bounded color-filter output")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 10)
                    let texture = context.sourceTexture
                    let buffer = try XCTUnwrap(device.makeCPUAccessible(texture: texture))
                    let data = try XCTUnwrap(buffer.contents())
                    let count = texture.width * texture.height * 4
                    let values: [Float]
                    if extended {
                        let halves = data.assumingMemoryBound(to: Float16.self)
                        values = (0..<count).map { Float(halves[$0]) }
                    } else {
                        let bytes = data.assumingMemoryBound(to: UInt8.self)
                        values = (0..<count).map { Float(bytes[$0]) / 255 }
                    }
                    let firstMismatch = values.indices.first { index in
                        let pixel = index / 4
                        let point = CGPoint(x: (CGFloat(pixel % texture.width) + 0.5) / scale,
                                            y: (CGFloat(pixel / texture.width) + 0.5) / scale)
                        let expected: Float = domain.map { $0.contains(point) ? 1 : 0 } ?? 1
                        return values[index] != expected
                    }
                    XCTAssertNil(firstMismatch,
                        "extended \(extended), scale \(scale), domain \(String(describing: domain)), first output \(firstMismatch.map { values[$0] } as Any)")
                    withExtendedLifetime(context.deviceResources) {}
                }
            }
        }
    }

    @MainActor
    func testAlphaOffsetFillWholePixelsAndReplay() async throws {
        try await withGraphicsTestDeviceContext(checkAlphaOffsetFill)
    }

    private func checkAlphaOffsetFill(device: GraphicsDeviceContext) throws {
        var retainedDeviceResources: AnyObject?
        let output = ProcessInfo.processInfo.environment["VUI_COLOR_MATRIX_SOURCE_CAPTURE_DIRECTORY"]
        for index in references.indices {
            let scale: CGFloat = index < 2 ? 1 : 2
            let reuse = index % 2 == 1
            let size = CGSize(width: 32, height: 32)
            let native = decode(references[index])
            var first: [UInt8]?
            for msaa in [false, true] {
                for recorded in [false, true] {
                    let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                    var environment = EnvironmentValues()
                    environment.disableMSAA = !msaa
                    var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                        environment: environment, viewport: CGRect(origin: .zero, size: size * scale),
                        contentOffset: .zero, contentScaleFactor: scale, resolution: size * scale,
                        commandBuffer: commands))
                    retainedDeviceResources = context.deviceResources
                    context.clear(with: BackendColor(r: 0.15, g: 0.4, b: 0.7, a: 0.65))
                    var matrix = ColorMatrix.identity
                    matrix.a5 = 0.25
                    context.addFilter(.colorMatrix(matrix))
                    XCTAssertTrue(context.prepareColorFilterInput())
                    var path = Path(roundedRect: CGRect(x: 3.25, y: 4.5, width: 21.5, height: 19.25), cornerRadius: 3.5)
                    path.addRoundedRect(in: CGRect(x: 4.25, y: 5.5, width: 19.5, height: 17.25),
                                        cornerSize: CGSize(width: 2.5, height: 2.5))
                    let shading = GraphicsContext.Shading.color(.red.opacity(0.37))
                    if recorded {
                        let recorder = context.recordingContext(size: CGSize(width: 32, height: 32))
                        recorder.fill(path, with: shading, style: FillStyle(eoFill: true))
                        context.translateBy(x: 0.375, y: -0.625)
                        recorder.recording!.moveContents().draw(in: context)
                    } else {
                        context.translateBy(x: 0.375, y: -0.625)
                        context.fill(path, with: shading, style: FillStyle(eoFill: true))
                    }
                    if reuse {
                        context.fill(Path(ellipseIn: CGRect(x: 23.25, y: 1.5, width: 6.5, height: 7.75)),
                                     with: .color(.green.opacity(0.51)))
                    }
                    let done = expectation(description: "color matrix source readback")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 10)
                    let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
                    if let output {
                        try Data(pixels).write(to: URL(fileURLWithPath: output)
                            .appendingPathComponent("vui-\(index)-\(msaa)-\(recorded).rgba"))
                    }
                    XCTAssertEqual(pixels.count, native.count)
                    let maximum = zip(pixels, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2,
                        "input \(index), MSAA \(msaa), recorded \(recorded), max \(maximum)")
                    if let first { XCTAssertTrue(pixels == first, "replay/backend row") }
                    else { first = pixels }
                    withExtendedLifetime(retainedDeviceResources) {}
                }
            }
        }
    }

    func testAlphaOffsetFillPathBuffers() throws {
        let references = [
            "IwAAADoAAAAAAIB/AACAfwAAgH8AAIB/AADJQQAAWEEAAAAAAACAPwAAyUFbzG5BAADJQVvMgkEAAMlBiDKOQQEAAAAAAAA/AADJQbSFmkEAAMlBQq+gQQnnxkFzUadBAwAAAAAAAD8uRMRBmY+uQZmPvkEuRLRBc1G3QQnntkEFAAAAAAAAP0KvsEEAALlBtIWqQQAAuUGIMp5BAAC5QQcAAAAAAIA/LWaBQQAAuUGmM0lBAAC5QfGaD0EAALlBCAAAAAAAAD8w6e1AAAC5QfdC1UAAALlBMrq6QAnntkEKAAAAAAAAP5zBnUAuRLRBSu+GQJmPrkG4x3hAc1GnQQwAAAAAAAA/AABoQEKvoEEAAGhAtIWaQQAAaECIMo5BDgAAAAAAgD8AAGhAW8xuQQAAaECmM0FBAABoQPGaE0EPAAAAAAAAPwAAaEAw6fVAAABoQPdC3UC4x3hAMrrCQBEAAAAAAAA/Su+GQJzBpUCcwZ1ASu+OQDK6ukDcY4RAEwAAAAAAAD/3QtVAAAB4QDDp7UAAAHhA8ZoPQQAAeEAVAAAAAACAP6YzSUEAAHhALWaBQQAAeECIMp5BAAB4QBYAAAAAAAA/tIWqQQAAeEBCr7BBAAB4QHNRt0HcY4RAGAAAAAAAAD+Zj75BSu+OQC5ExEGcwaVACefGQTK6wkAaAAAAAAAAPwAAyUH3Qt1AAADJQTDp9UAAAMlB8ZoTQRwAAAAAAIA/AADJQUtnKkEAAMlBpjNBQQAAyUEAAFhBHQAAAAAAAAAAAIB/AACAfwAAgH8AAIB/AADBQQAAWEEdAAAAAACAPwAAwUEonnFBAADBQSiehUEAAMFBPG2SQR4AAAAAAAA/AADBQe46m0EAAMFBwqGfQXSAv0HAXqRBIAAAAAAAAD9qnr1BJIupQSSLuUFqnq1BwF60QXSAr0EiAAAAAAAAP8Khr0EAALFB7jqrQQAAsUE8baJBAACxQSQAAAAAAIA/FM+CQQAAsUHXYUZBAACxQYclB0EAALFBJQAAAAAAAD9GFOtAAACxQfp42UAAALFB/4TGQHSAr0EnAAAAAAAAP3DTsUBqnq1BWYahQCSLqUEv/plAwF6kQSkAAAAAAAA/AACUQMKhn0EAAJRA7jqbQQAAlEA8bZJBKwAAAAAAgD8AAJRAKJ5xQQAAlEDXYT5BAACUQIclC0EsAAAAAAAAPwAAlEBGFPNAAACUQPp44UAv/plA/4TOQC4AAAAAAAA/WYahQHDTuUBw07FAWYapQP+ExkAv/qFAMAAAAAAAAD/6eNlAAACcQEYU60AAAJxAhyUHQQAAnEAyAAAAAACAP9dhRkEAAJxAFM+CQQAAnEA8baJBAACcQDMAAAAAAAA/7jqrQQAAnEDCoa9BAACcQMBetEEv/qFANQAAAAAAAD8ki7lBWYapQGqevUFw07lAdIC/Qf+EzkA3AAAAAAAAPwAAwUH6eOFAAADBQUYU80AAAMFBhyULQTkAAAAAAIA/AADBQa/DJEEAAMFB2GE+QQAAwUEAAFhB",
            "IwAAAEIAAAAAAIB/AACAfwAAgH8AAIB/AABJQgAA2EEAAAAAAACAPwAASUJbzO5BAABJQlvMAkIAAElCiDIOQgEAAACrqqo+AABJQrSFGkIAAElCQq8gQgnnRkJzUSdCBAAAAAAAAD8uRERCmY8uQpmPPkIuRDRCc1E3QgnnNkIGAAAAq6qqPkKvMEIAADlCtIUqQgAAOUKIMh5CAAA5QgkAAAAAAIA/LWYBQgAAOUKmM8lBAAA5QvGaj0EAADlCCgAAAKuqqj4w6W1BAAA5QvdCVUEAADlCMro6QQnnNkINAAAAAAAAP5zBHUEuRDRCSu8GQZmPLkK4x/hAc1EnQg8AAACrqqo+AADoQEKvIEIAAOhAtIUaQgAA6ECIMg5CEgAAAAAAgD8AAOhAW8zuQQAA6ECmM8FBAADoQPGak0ETAAAAq6qqPgAA6EAw6XVBAADoQPdCXUG4x/hAMrpCQRYAAAAAAAA/Su8GQZzBJUGcwR1BSu8OQTK6OkHcYwRBGAAAAKuqqj73QlVBAAD4QDDpbUEAAPhA8ZqPQQAA+EAbAAAAAACAP6YzyUEAAPhALWYBQgAA+ECIMh5CAAD4QBwAAACrqqo+tIUqQgAA+EBCrzBCAAD4QHNRN0LcYwRBHwAAAAAAAD+Zjz5CSu8OQS5EREKcwSVBCedGQjK6QkEhAAAAq6qqPgAASUL3Ql1BAABJQjDpdUEAAElC8ZqTQSQAAAAAAIA/AABJQktnqkEAAElCpjPBQQAASUIAANhBJQAAAAAAAAAAAIB/AACAfwAAgH8AAIB/AABBQgAA2EElAAAAAACAPwAAQUIonvFBAABBQiieBUIAAEFCPG0SQiYAAAAAAAA/AABBQu46G0IAAEFCwqEfQnSAP0LAXiRCKAAAAAAAAD9qnj1CJIspQiSLOUJqni1CwF40QnSAL0IqAAAAAAAAP8KhL0IAADFC7jorQgAAMUI8bSJCAAAxQiwAAAAAAIA/FM8CQgAAMULXYcZBAAAxQoclh0EAADFCLQAAAAAAAD9GFGtBAAAxQvp4WUEAADFC/4RGQXSAL0IvAAAAAAAAP3DTMUFqni1CWYYhQSSLKUIv/hlBwF4kQjEAAAAAAAA/AAAUQcKhH0IAABRB7jobQgAAFEE8bRJCMwAAAAAAgD8AABRBKJ7xQQAAFEHXYb5BAAAUQYcli0E0AAAAAAAAPwAAFEFGFHNBAAAUQfp4YUEv/hlB/4ROQTYAAAAAAAA/WYYhQXDTOUFw0zFBWYYpQf+ERkEv/iFBOAAAAAAAAD/6eFlBAAAcQUYUa0EAABxBhyWHQQAAHEE6AAAAAACAP9dhxkEAABxBFM8CQgAAHEE8bSJCAAAcQTsAAAAAAAA/7jorQgAAHEHCoS9CAAAcQcBeNEIv/iFBPQAAAAAAAD8kizlCWYYpQWqePUJw0zlBdIA/Qv+ETkE/AAAAAAAAPwAAQUL6eGFBAABBQkYUc0EAAEFChyWLQUEAAAAAAIA/AABBQq/DpEEAAEFC2GG+QQAAQUIAANhB"
        ]
        for density in 1...2 {
            var path = Path(roundedRect: CGRect(x: 3.25, y: 4.5, width: 21.5, height: 19.25),
                            cornerRadius: 3.5)
            path.addRoundedRect(in: CGRect(x: 4.25, y: 5.5, width: 19.5, height: 17.25),
                                cornerSize: CGSize(width: 2.5, height: 2.5))
            let transform = CGAffineTransform(translationX: 0.375, y: -0.625)
                .concatenating(CGAffineTransform(scaleX: CGFloat(density), y: CGFloat(density)))
            let buffer = try XCTUnwrap(RBPathAccumulator.buffer(for: path, transform: transform,
                clip: CGRect(x: 0, y: 0, width: 32 * density, height: 32 * density)))
            XCTAssertEqual(buffer.data, Data(base64Encoded: references[density - 1]))
            XCTAssertFalse(buffer.containsLines)
            XCTAssertEqual(buffer.bounds, CGRect(x: 3.25, y: 4.5, width: 21.5, height: 19.25)
                .applying(transform))
            if let output = ProcessInfo.processInfo.environment["VUI_COLOR_MATRIX_SOURCE_CAPTURE_DIRECTORY"] {
                try buffer.data.write(to: URL(fileURLWithPath: output)
                    .appendingPathComponent("path-\(density).bin"))
            }
        }
    }

    private func decode(_ value: String) -> [UInt8] {
        let bytes = Array(Data(base64Encoded: value)!)
        var output: [UInt8] = []
        for offset in stride(from: 0, to: bytes.count, by: 6) {
            let count = Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
            for _ in 0..<count { output.append(contentsOf: bytes[(offset + 2)..<(offset + 6)]) }
        }
        return output
    }

    private let references = [
        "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"
    ]
}
