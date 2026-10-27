import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextExtendedBoundaryTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    private func draw(_ context: inout GraphicsContext, scene: Int) {
        var path = Path()
        if scene == 2 {
            path.move(to: CGPoint(x: 8, y: 16))
            path.addLine(to: CGPoint(x: 24, y: 8))
            path.addLine(to: CGPoint(x: 40, y: 16))
            path.move(to: CGPoint(x: 12, y: 44))
            path.addLine(to: CGPoint(x: 28, y: 36))
            path.addLine(to: CGPoint(x: 44, y: 44))
            path.move(to: CGPoint(x: 8, y: 56))
            path.addLine(to: CGPoint(x: 24, y: 52))
            path.addLine(to: CGPoint(x: 24, y: 52))
            path.addLine(to: CGPoint(x: 40, y: 56))
        } else {
            path.move(to: CGPoint(x: 8, y: 56))
            path.addLine(to: CGPoint(x: 8, y: 56))
            path.addQuadCurve(to: CGPoint(x: 24, y: 52),
                              control: CGPoint(x: 16, y: 48))
            path.move(to: CGPoint(x: 8, y: 16))
            path.addLine(to: CGPoint(x: 24, y: 8))
            path.addLine(to: CGPoint(x: 40, y: 16))
        }
        context.stroke(path, with: .color(.white),
            style: StrokeStyle(lineWidth: 6, lineCap: .butt,
                               lineJoin: .miter, dash: [7, 5], dashPhase: 1))
    }

    private func render(_ scene: Int, recorded: Bool,
                        device: GraphicsDeviceContext) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = CGSize(width: 64, height: 64)
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
            environment: .init(), viewport: CGRect(origin: .zero, size: size),
            contentOffset: .zero, contentScaleFactor: 1, resolution: size,
            commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            draw(&recorder, scene: scene)
            recorder.recording!.moveContents().draw(in: context)
        } else {
            draw(&context, scene: scene)
        }
        let done = expectation(description: "extended admission boundary readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
        if let directory = ProcessInfo.processInfo.environment["VUI_EXTENDED_ADMISSION_BOUNDARY_CAPTURE_DIRECTORY"] {
            try Data(pixels).write(to: URL(fileURLWithPath: directory).appendingPathComponent(
                "scene-\(scene)-recorded-\(recorded).rgba"))
        }
        return pixels
    }

    @MainActor
    func testOriginalExtendedAdmissionBoundaryOutputs() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            for scene in [2, 3] {
                let compressed = try XCTUnwrap(Data(base64Encoded: Self.references[scene - 2]))
                let stream = OutputStream.toMemory()
                guard case .success = decompress(input: InputStream(data: compressed),
                                                 output: stream, algorithm: .zstd) else {
                    XCTFail("Invalid admission boundary reference")
                    return
                }
                let native = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
                let direct = try render(scene, recorded: false, device: device)
                let replay = try render(scene, recorded: true, device: device)
                XCTAssertEqual(direct.count, native.count)
                let maximum = zip(direct, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
                XCTAssertLessThanOrEqual(maximum, 2, "boundary scene=\(scene)")
                XCTAssertEqual(direct, replay, "boundary replay scene=\(scene)")
            }
        }
    }

    private static let references = [
        "KLUv/WAAPyUMANLKHSWQiyRgZRbMG7x7mLoxDzB1TdeWmUg050DJMN96NDSOXFjyJ9QD16bEO/bKDGTJLqDBpFN6rDkxi8sKUqziJVRYRGYvZwIvxnGyXkWmvERT5Kzq/1caI2T4sdIyYjyC1cCDQSzduOGhXciHI1tYAXQYpEyfPWo1gLeocLY7MA0ZrAZSA4SAQggShKBnhExQgRAKQAgRQNyAvQJoQcQTGvWKyPmzMFbmHW/ggAcIRmvGuITgMWWA6gr/CzFg03eOAzoKQDNCUdOcHBYAt5N3M3jAviBoAk5ZBhgieqf14mPqjKCLsRuQKxE2yUIP50xNVVgJhqJwmOB2yLQc3fkI7D93GoTsrY3cgMVLBxijEshybpOCeQgIkf/+aOyiMQ40O/r/LdWWNnOWwhslPKB/66as7B0mVf0AmwPH4G1fdgBrNKYrkyc++7c8jrIO6LjxSzILlueVfxt+gOjJOWgBr2NDYhByowCe/vcF/YyvhGdkrQsGY+9c5ALZv17jQrHAlxU=",
        "KLUv/WAAP0ULAGJKHyqATZAApBIMmAxsc6Pk+JlA6FHnzLeIKnDaQ6rw4/yBLxgmuYsmxZTS7QE304L14cBHwyXJMIZmgsJwYR5Tg5hCcWcWq4QrpjFmJwCXrOOGwgccayAHCHA0n/9/ZIcSqV0TGfIMEoywjNfTEy/tVKCVRWT+/2KSpRotej4DgKCoYHQ7GkALGdEAogOAACNoGIJHCREQMkEWAAEAiCB2gupFAMzeRXd6pXzCaNODqZENtYzPnolxufEzZ/QVixhq9is0SldT3IzBwRcG3e2FSOVoF4G75lQAdPkCzw+g/9weNrKHNzIRLN44EGT8WxILpPxtDMpMlJn33xONHbqMA4c97b9UbVngbm54o4wn+k8+1c4e8IEGkvihEwIlbrzTdsGBAHsxHRTL5f8/h+NE6UCQavy6mAXi8cs/OwekfkIHWsAdcd12JDeqYPxvrECLEy4tjDzrs4mFe2TkglDK7FATizteAQ==",
    ]
}
