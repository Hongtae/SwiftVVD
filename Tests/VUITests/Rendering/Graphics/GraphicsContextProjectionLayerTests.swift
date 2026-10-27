import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextProjectionLayerTests: XCTestCase {
    @MainActor
    func testProjectionGroupsAndMasksAcrossTransforms() async throws {
        let variants: [(kind: Int, affineControl: Bool, composed: Bool)] = [
            (0, false, false), (1, false, false), (2, false, false),
            (3, false, false), (3, false, true), (2, true, false),
        ]
        for variant in variants {
            do {
                try await check(kind: variant.kind, affineControl: variant.affineControl,
                                composed: variant.composed)
            } catch let skip as XCTSkip {
                throw skip
            } catch {
                XCTFail("Projection \(variant): \(error)")
            }
        }
    }

    @MainActor
    private func check(kind: Int, affineControl: Bool = false, composed: Bool = false) async throws {
        try await withGraphicsTestDeviceContext { device in
            let size = CGSize(width: 24, height: 24)
            var retainedDeviceResources: AnyObject?
            let references = composed ? composedProjectionLayerReferences : projectionLayerReferences
            for (scene, compressed) in references where scene % 10 == kind {
                let output = OutputStream.toMemory()
                let data = try XCTUnwrap(Data(base64Encoded: compressed))
                guard case .success = decompress(input: InputStream(data: data), output: output, algorithm: .zstd) else {
                    return XCTFail("Invalid projection layer reference")
                }
                let expected = Array(try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
                var immediate: [UInt8] = []
                for recorded in [false, true] {
                    let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                    var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                        viewport: CGRect(origin: .zero, size: size), contentOffset: .zero, contentScaleFactor: 1,
                        resolution: size, commandBuffer: commands))
                    retainedDeviceResources = context.deviceResources
                    context.clear(with: .clear)
                    if recorded {
                        var recorder = context.recordingContext(size: size)
                        recorder.clip(to: Path(CGRect(origin: .zero, size: size)), style: .init(antialiased: false))
                        projectionLayerScene(&recorder, scene, affineControl: affineControl)
                        recorder.recording!.moveContents().draw(in: context)
                    } else {
                        context.clip(to: Path(CGRect(origin: .zero, size: size)), style: .init(antialiased: false))
                        projectionLayerScene(&context, scene, affineControl: affineControl)
                    }
                    context.finish()
                    let done = expectation(description: "projection layer readback")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 10)
                    let actual = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
                    if let folder = ProcessInfo.processInfo.environment["VUI_PROJECTION_LAYER_CAPTURE_DIRECTORY"] {
                        let directory = URL(fileURLWithPath: folder)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        let prefix = affineControl ? "control-" : ""
                        try Data(actual).write(to: directory.appendingPathComponent("\(prefix)\(scene)-\(recorded).rgba"))
                    }
                    let variant = "kind \(kind), affineControl \(affineControl), composed \(composed)"
                    XCTAssertEqual(actual.count, expected.count, variant)
                    let maximum = zip(actual, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2, "scene \(scene), recorded \(recorded), maximum \(maximum) [\(variant)]")
                    if recorded { XCTAssertTrue(actual == immediate, "scene \(scene), replay differs [\(variant)]") }
                    else { immediate = actual }
                }
            }
            withExtendedLifetime(retainedDeviceResources) {}
        }
    }
}

private func projectionLayerScene(_ context: inout GraphicsContext, _ input: Int, affineControl: Bool) {
    let source = input % 1000
    let scene = source % 80
    let hard = FillStyle(antialiased: false)
    let red = Color(.sRGB, red: 1, green: 0, blue: 0)
    let blue = Color(.sRGB, red: 0, green: 0, blue: 1, opacity: 0.5)
    let green = Color(.sRGB, red: 0, green: 1, blue: 0)
    func effect(_ context: inout GraphicsContext) {
        switch scene % 10 {
        case 1: context.addFilter(.projectionTransform(ProjectionTransform(.identity)))
        case 2:
            let affine = CGAffineTransform(a: 1.25, b: 0.125, c: 0.25, d: 0.75, tx: 1, ty: 2)
            if affineControl { context.concatenate(affine) }
            else { context.addFilter(.projectionTransform(ProjectionTransform(affine))) }
        case 3:
            var projection = ProjectionTransform(.identity)
            projection.m13 = 0.025
            projection.m23 = -0.01
            context.addFilter(.projectionTransform(projection))
            if input >= 1000 {
                var second = ProjectionTransform(CGAffineTransform(
                    a: 0.875, b: 0, c: 0, d: 1.125, tx: 1.25, ty: -0.5))
                second.m13 = -0.0125
                second.m23 = 0.02
                context.addFilter(.projectionTransform(second))
            }
        default: break
        }
    }
    func group(_ context: inout GraphicsContext) {
        if scene / 10 % 2 == 1 {
            context.clip(to: Path(CGRect(x: 4, y: 3, width: 13, height: 15)), style: hard)
        }
        if scene >= 40 { context.opacity = 0.5 }
        if scene / 20 % 2 == 0 { effect(&context) }
        context.drawLayer { layer in
            if scene / 20 % 2 == 1 { effect(&layer) }
            layer.fill(Path(CGRect(x: 3, y: 3, width: 9, height: 7)), with: .color(red), style: hard)
            layer.fill(Path(CGRect(x: 9, y: 7, width: 9, height: 8)), with: .color(blue), style: hard)
        }
    }
    if source >= 240 {
        context.concatenate(CGAffineTransform(a: 0.75, b: 0.125, c: -0.25, d: 1.25, tx: 3, ty: -2))
    }
    if source / 80 % 3 == 0 {
        group(&context)
    } else {
        context.clipToLayer(options: source / 80 % 3 == 1 ? [] : .inverse) { group(&$0) }
        context.fill(Path(CGRect(x: 0, y: 0, width: 24, height: 24)), with: .color(green), style: hard)
    }
}


private let projectionLayerReferences: [(Int, String)] = [
    (0, "KLUv/WAACF0BAGgA/wAA/wCAAIAAAICAC6AgL/DwWuY3qaZBteDAZVOA8lqfseqMDB6K6nQ="),
    (1, "KLUv/WAACF0BAGgA/wAA/wCAAIAAAICAC6AgL/DwWuY3qaZBteDAZVOA8lqfseqMDB6K6nQ="),
    (2, "KLUv/WAACC0CAKgA/wAA/wD/AAD/gACAAACAgAAAAAAToCCrdsDWxM4BZaDWj1YljN5ExtSFjqC0PLGTnO5xSKPzzPkYpxhlaIkwpFffCQ=="),
    (3, "KLUv/WAACDUIAFaQMS5wB9MAc3ZRgU4jBuFaNShbAoCiF1wEx7MMD9DUSmXpOFFeYyZkfqiaZtqUmvc9HwAmACoAGJY06f1Ys44evd/rl2tX6lTLltAhz57Mme1t8uTxY0EvkQFqVCLRdS/4DPA4B7yDLNWqWTbHrWlDIBtASOApKnjZ1+rVHdvWdQvgPCgcJmhrokWlS6ZNkQioixXoLhzwBJAAEUHr1ulTo9Gg23mfEYgKxRLJFAqGzWBcqazRYDCXy50Ox+W4zeYs+w0bFi8cAxwgEJ05mFVDmLyDVAwftCBjCx3sjXg2kHOeBrzeHCcmJxyJerAXXiOOBH+6DUf4DGtahANI411B1JEUvwI="),
    (10, "KLUv/WAACF0BAGgA/wAA/wCAAIAAAICAC6AgL/DwWuY3qaZB9eBghFMA8UWdsep4GiYW1ek="),
    (11, "KLUv/WAACF0BAGgA/wAA/wCAAIAAAICAC6AgL/DwWuY3qaZB9eBghFMA8UWdsep4GiYW1ek="),
    (12, "KLUv/WAACO0BAIgA/wAA/wD/AAD/gACAAACAgBCgEHM7MOLEzgHhoKo/KeWsoY0ItjBMzkZmImrbmJ44H2NKKSMSCRO9Clg="),
    (13, "KLUv/WAACJUGAILMJSmASUg1S3qWgmdAUBdL+SQflom69rOmIhfy8c7EQGX7TKDJ+4VMzU7f95L0FLVE8mTC2A7HFMoYzOVSqWxZrW0tkzmK/sWLxg2LxbkPNBkDjALVVecOaFAkwnHZgkvQgLDgQeoQOvR4ULjW2+S86cQ0ObfEpsHTTHgAI6Lo1q6qIZAZAio8KsSLXoz9/Hm/nj3vd31VXDEYIOB6Yw5pQAVazqqSF00uUmD40KKM7ejgsXpiLI8+Dfi21Mg0QM1gQAA01wg1tCeSSaR5k0WdVw=="),
    (20, "KLUv/WAACF0BAGgA/wAA/wCAAIAAAICAC6AgL/DwWuY3qaZBteDAZVOA8lqfseqMDB6K6nQ="),
    (21, "KLUv/WAACF0BAGgA/wAA/wCAAIAAAICAC6AgL/DwWuY3qaZBteDAZVOA8lqfseqMDB6K6nQ="),
    (22, "KLUv/WAACC0CAKgA/wAA/wD/AAD/gACAAACAgAAAAAAToCCrdsDWxM4BZaDWj1YljN5ExtSFjqC0PLGTnO5xSKPzzPkYpxhlaIkwpFffCQ=="),
    (23, "KLUv/WAACOUGAJINKCqAV0jcehg42zSE3oAD03uW7KOOW24V6F5SGODgFe+ZwTdeCogW716m1AMt6+taIkEgXizGsDMZi2UymcPRNE3TaGaZcxdsAjRuVK549oQOiRZBIAruxbAVIE1SrRo9YjAcXIJn0JUuKRTOnTo48DYRTp8mEmMwUyg/Hi8ETHjWBtSooEHvlzr18+f9Hn5YvTJtio117mxvly/ZWeSIY8caIDBXefBV3kUKhg9ayviimB620QHZ5cTK5SVx4jKHkLAHTziNIiTgOb6RDEI1EA5AmncFUUdS9Ao="),
    (30, "KLUv/WAACF0BAGgA/wAA/wCAAIAAAICAC6AgL/DwWuY3qaZB9eBghFMA8UWdsep4GiYW1ek="),
    (31, "KLUv/WAACF0BAGgA/wAA/wCAAIAAAICAC6AgL/DwWuY3qaZB9eBghFMA8UWdsep4GiYW1ek="),
    (32, "KLUv/WAACO0BAIgA/wAA/wD/AAD/gACAAACAgBCgEHM7MOLEzgHhoKo/KeWsoY0ItjBMzkZmImrbmJ44H2NKKSMSCRO9Clg="),
    (33, "KLUv/WAACL0FANIJIChwsUIAoUx0cCQWARGMOQBgUAz4bqCW+O0cWJYLvVSWeHQamZuNOiUey/JR9JKEIM8wP02vaRhGUd91c865bV+X6hu4A8471lvee+GHEMTQI8fhgfji+GPTBOiFRayKovoAiQnLrUiSz7Kvqn+ebwhe7PIDfHB///7b3/JL8skDFiAwt1kOwaACLQ9VkUMKhg9ayPii2B620QF59NnIoKWGHAuoAVNKUFyjKRMhJKR9k0U1Vw=="),
    (40, "KLUv/WAACF0BAGgAgAAAgABAAEAAAEBAC6AgL/DwWuY3qaZBteDAZVOA8lqfseqMDB6K6nQ="),
    (41, "KLUv/WAACF0BAGgAgAAAgABAAEAAAEBAC6AgL/DwWuY3qaZBteDAZVOA8lqfseqMDB6K6nQ="),
    (42, "KLUv/WAACC0CAKgAgAAAgACAAACAQABAAABAQAAAAAAToCCrdsDWxM4BZaDWj1YljN5ExtSFjqC0PLGTnO5xSKPzzPkYpxhlaIkwpFffCQ=="),
    (43, "KLUv/WAACEUHAPLOKCEg60oChMeVAxMJGJYAUuhWFazc+iqgI7odqQ9Paai1TT4lqUIxBDJFZTCuqiuVySQSGYOxrJZlsURHixeOHRLJdY25RAwgCrgdNta549kzTQhXAoXMApB0YXv7/Gk0Hq6Xp2nwEh1AgxKJ61rTtLzLgwdQy84sa+eephMCcp5iw4uGGGYYRTlz3k9bu3nzfqFD21t2trrCxjJnKFPcjpp6/BgdICB16RqYqyFMXkE+hm+0YBkboQPy+MUt5YmRXZ4YubwkTkxOcyTuYBde43KEnjzHhsv8DGjaCAeR5ruCqCMpegU="),
    (50, "KLUv/WAACF0BAGgAgAAAgABAAEAAAEBAC6AgL/DwWuY3qaZB9eBghFMA8UWdsep4GiYW1ek="),
    (51, "KLUv/WAACF0BAGgAgAAAgABAAEAAAEBAC6AgL/DwWuY3qaZB9eBghFMA8UWdsep4GiYW1ek="),
    (52, "KLUv/WAACO0BAIgAgAAAgACAAACAQABAAABAQBCgEHM7MOLEzgHhoKo/KeWsoY0ItjBMzkZmImrbmJ44H2NKKSMSCRO9Clg="),
    (53, "KLUv/WAACB0GAEILISBAq0oCQSTqGXj1fm9jUJmHDhlM1fZNYMsgSR+SZMD+Pk3zeWYwbjQqFDscSySRyOMxRbW2NUlis8QJCMS5qSkjwAyIjihTLFsgCMEdUChIwNBcsLYWiwd3epMGz+ngOM59mZTe9OAhXhi7taNoCDoBYPWeDY+9GFtdvd/Klfe7vqytARkgIFlpOWlABVrOqmI5eQX5GL7RYsjYgA7W4xc23iemPOpsyKBSQ6Yh1AwDAqC5xlGD9kQyCWneZFHLFQ=="),
    (60, "KLUv/WAACF0BAGgAgAAAgABAAEAAAEBAC6AgL/DwWuY3qaZBteDAZVOA8lqfseqMDB6K6nQ="),
    (61, "KLUv/WAACF0BAGgAgAAAgABAAEAAAEBAC6AgL/DwWuY3qaZBteDAZVOA8lqfseqMDB6K6nQ="),
    (62, "KLUv/WAACC0CAKgAgAAAgACAAACAQABAAABAQAAAAAAToCCrdsDWxM4BZaDWj1YljN5ExtSFjqC0PLGTnO5xSKPzzPkYpxhlaIkwpFffCQ=="),
    (63, "KLUv/WAACFUGADJNIyBAyUoCBDI5GACvq+n4pECpPwEQfo1Hg8lbyA0+Eo0hHx1nCDqKIhBL0hTFYEzTj0drrVHUjDl35QigWMFmkSOUKc+D4EIKVQHLluurciWRWHAJXkF3+XI4OLfGHXiOBpkzDYZbe5p+nhMCHjynZW2dPHk/zZqSJe+3eXN9YcaUliBDqqvGDTaLjhYvBhsgINsc8FVeQR6GD1rI+KA4D1cokTBZEicml5fEickchMQ4+IXTKEKCOccXyUBUg3AQ0nxXgDqS4lc="),
    (70, "KLUv/WAACF0BAGgAgAAAgABAAEAAAEBAC6AgL/DwWuY3qaZB9eBghFMA8UWdsep4GiYW1ek="),
    (71, "KLUv/WAACF0BAGgAgAAAgABAAEAAAEBAC6AgL/DwWuY3qaZB9eBghFMA8UWdsep4GiYW1ek="),
    (72, "KLUv/WAACO0BAIgAgAAAgACAAACAQABAAABAQBCgEHM7MOLEzgHhoKo/KeWsoY0ItjBMzkZmImrbmJ44H2NKKSMSCRO9Clg="),
    (73, "KLUv/WAACDUFAKLJGx1QyyQABD/fgY1CPIiuTL68RjD+pabf8kotTxTaPknyTfOOs6L88zyEEOTcS1JmJoS/p/pTNIB55v2jnrr+ag2hN4ppAfZY/LgsDZ2whRVBVJ+hDzbacByf+c59a58IfNjkhfXW/l59tb/ZZ/HjARYgELtZDsGgAi0PVZGCfAxftJTxjWI9bKMD8qizIYOSGnIsUROmFKG4xqcMQohI+yaLWq4="),
    (80, "KLUv/WAACPUAACAA/4CACqAwH1CreTgraQqwE1vKKJRGavwspBQV/A=="),
    (81, "KLUv/WAACPUAACAA/4CACqAwH1CreTgraQqwE1vKKJRGavwspBQV/A=="),
    (82, "KLUv/WAACJ0BAEgA//+AAIAAAAAQoDA7BhBvsasBZKDajxbVuQE/6aBqLbbTGX1qwiOpHpkopCRJY72aSQ=="),
    (83, "KLUv/WAACD0HAKIPKiaQYRuR+iPWKMzSnlM5y3Sn/qUmHPO3seg2P7jSI4B7pKxgjqTkA4eHkJDbzWpFRIyMzMz09LS0TE5ubjAxu52m5vX6g4NYrKNjYYHLfXJyNjZyuV7v6CgpKRbTaqKipqaoqAIFTk8TE9ksYEBqqqLC0PD5/VZXs9n12u1SUmq1pSWAABcXVis0VPD7gYIKEiQ4cKCqKiOjpKTX29l5eVlZud0+PhISBhsgUNk0B5iNCtgmJ9/QZqBGx6hQsnnIyGWXjdynKrbReAw+I+LA0J+pKPi2nkFtiImWUaKx8UJLX6TKFQ=="),
    (90, "KLUv/WAACPUAACAA/4CACqAwH1CreTgraQpw81vKeIxGav6cRosKfg=="),
    (91, "KLUv/WAACPUAACAA/4CACqAwH1CreTgraQpw81vKeIxGav6cRosKfg=="),
    (92, "KLUv/WAACG0BADgA//8AAACADYBAOQ7gQLU/KdUTY7IRU7lh4ZNbA40HVMkYKLqQAmmuqV4FLA=="),
    (93, "KLUv/WAACG0FAILKHCCwKQn8CooVhPuUwR0Y3iDa6r75f0GvMp2TxGdZOv3vA04nFFqtAgLWVSoNDDQ0VFQkJAgKIiIKC993eMiy32xGI9ctJiZSqa7LyAgJadvjo6Tk5KSlZTpVVp7PIiWFZd93cLBtIyPr6ujIbGxkYmJeXgYXIODccjlooAIuZ1VHOKUG2ixqOEYNJc/BnK7dNaf7qCY5Dqcid/wqodbHkfNNE1YK5YyvRQVX"),
    (100, "KLUv/WAACPUAACAA/4CACqAwH1CreTgraQqwE1vKKJRGavwspBQV/A=="),
    (101, "KLUv/WAACPUAACAA/4CACqAwH1CreTgraQqwE1vKKJRGavwspBQV/A=="),
    (102, "KLUv/WAACJ0BAEgA//+AAIAAAAAQoDA7BhBvsasBZKDajxbVuQE/6aBqLbbTGX1qwiOpHpkopCRJY72aSQ=="),
    (103, "KLUv/WAACOUFANLJHSaQyUiRfqf29sSgrG2lDoT4wUaHRWNd6IFUQ1cUKOketG5sRURLPZXKZpNlJ5PLZdtKpdUqFNrpnE6f0Cn8dAsDBwwODxe4hoiJi09iAWfxKA5w16sAQDAggHgfHzc23us1I+ONjISEdHRsW6uVSo1Gn0+WZTIDNKghvJkslbYO4GEOQYZEzIkmxuL/K4UuY/D7R4MqIfmlH869vfPvt+EdCvd3qlF5wbOEmAgEDpRHMEP7T/hJldMB"),
    (110, "KLUv/WAACPUAACAA/4CACqAwH1CreTgraQpw81vKeIxGav6cRosKfg=="),
    (111, "KLUv/WAACPUAACAA/4CACqAwH1CreTgraQpw81vKeIxGav6cRosKfg=="),
    (112, "KLUv/WAACG0BADgA//8AAACADYBAOQ7gQLU/KdUTY7IRU7lh4ZNbA40HVMkYKLqQAmmuqV4FLA=="),
    (113, "KLUv/WAACPUEAAIJGh+gVxKO9Ow67ooOWUBIMeFNVtC6pV1qWDu8Vvc+erl9y2U0KpWQSCZzOtVqAQGxGJXK5d73vu32egV2u06n1SooaGiAQoWFiIiJiYyMZrO4UCqBiopkMputVp/PwwMh4XFw8Ojo2NgYFSAAebkcwKACLg9VfYM2i5rHsOj4PCooacfsHBzVJOdwSuSIX3XU6mhySkRhRBpfi+qu"),
    (120, "KLUv/WAACPUAACAAgEBACqAwH1CreTgraQqwE1vKKJRGavwspBQV/A=="),
    (121, "KLUv/WAACPUAACAAgEBACqAwH1CreTgraQqwE1vKKJRGavwspBQV/A=="),
    (122, "KLUv/WAACJ0BAEgAgIBAAEAAAAAQoDA7BhBvsasBZKDajxbVuQE/6aBqLbbTGX1qwiOpHpkopCRJY72aSQ=="),
    (123, "KLUv/WAACLUGAHJNIhpAdyQjKBY/be+0/AeFGlxVXU9XRQ4A9xBpPoSEkJBUqqFhZGS1qqxMTl5e3vd91Sow4OhwnSYmZmOj61qtnp6fn4WFtnV2hoaymajo4SExUVoaHUVEDA40sdj1qqh4X9dtW1AQKeniAhDAyTnFYpubU1PTbPZ6ZWSUlLRaMzMtLSkpqdTHR0HBHyDgdNFqA5hBBWyTJp+iRBgGavAxiqBkxDleSMeK7dBAz9Gdk2jgmdkdCiPReAw/I3HU0PoZOp31t9UZ0gYmWkZCY+OFIn2RKlc="),
    (130, "KLUv/WAACPUAACAAgEBACqAwH1CreTgraQpw81vKeIxGav6cRosKfg=="),
    (131, "KLUv/WAACPUAACAAgEBACqAwH1CreTgraQpw81vKeIxGav6cRosKfg=="),
    (132, "KLUv/WAACG0BADgAgIAAAABADYBAOQ7gQLU/KdUTY7IRU7lh4ZNbA40HVMkYKLqQAmmuqV4FLA=="),
    (133, "KLUv/WAACA0FAHKJGBlwi0sIQcnNPQ0ANtRCEH2t2433pVXdIvIHyeRyCYVGo82mVOo6QMB0Ghho27a5DolkMiwbFBR8PlmWkBARsa7DQ0XFxcX3OZ3GhlIZZGSoatuy7LomJlTV0PBYWHh0dHzfGSDAMtNyaEAFXM6qjjClJEqEYaCGjlFEiTjHC5qx58iO2TlwVJMch1OQO371otbHyPlNElaOcsXXooIr"),
    (140, "KLUv/WAACPUAACAAgEBACqAwH1CreTgraQqwE1vKKJRGavwspBQV/A=="),
    (141, "KLUv/WAACPUAACAAgEBACqAwH1CreTgraQqwE1vKKJRGavwspBQV/A=="),
    (142, "KLUv/WAACJ0BAEgAgIBAAEAAAAAQoDA7BhBvsasBZKDajxbVuQE/6aBqLbbTGX1qwiOpHpkopCRJY72aSQ=="),
    (143, "KLUv/WAACD0FAHJHFhpgyyTQthw8SSRwpYzgMZMEcBOFYIFwuGj0AYICc2D44CRCEZ+kILyJ0bhcLhyQ7TGZrNVGAlLWASBnabW6WOxq1c1mU6kul7vdXq/N5nQajT6f78tkKpUBOajByJO6x54BgI2EAXHGSGTCCSv+3wpdxvDHIM/uy0FOscyXR3acD57UsHQwwq6nkb3NiY/6QhqVHlnpyK5tC7Iq0O87lUgnVWwE"),
    (150, "KLUv/WAACPUAACAAgEBACqAwH1CreTgraQpw81vKeIxGav6cRosKfg=="),
    (151, "KLUv/WAACPUAACAAgEBACqAwH1CreTgraQpw81vKeIxGav6cRosKfg=="),
    (152, "KLUv/WAACG0BADgAgIAAAABADYBAOQ7gQLU/KdUTY7IRU7lh4ZNbA40HVMkYKLqQAmmuqV4FLA=="),
    (153, "KLUv/WAACJ0EAELIFReQVxMIFqqodBGPNOVweKDfgLbHkPDIH0ajUrlcHo9MpuucDss+n7a1zXVRKDSZbDalUkDAuqpVQcHBwfchkcJCsYgSEojEtmXZdQ0MUKnD6XRoaPi+ARcg8JLCQnPAoAIuD6X6FKXCsKhxDGN0jJynCAS/AFJmfg6PapL7cArkiF8d1OrI5JyIIkQaX4t6rw=="),
    (160, "KLUv/WAACA0BACAA//+ACoBg9zjdStqpFswBxxVQO+XSiNV0owEZlFRHAg=="),
    (161, "KLUv/WAACA0BACAA//+ACoBg9zjdStqpFswBxxVQO+XSiNV0owEZlFRHAg=="),
    (162, "KLUv/WAACIUBADAA//+A/4ARoHB7EKtiVwNkoNqPFtUZ71P4lw5fEJH4kXFNeCTVoyk2p9LiQJ86Ug=="),
    (163, "KLUv/WAACOUEANQEAP/3yLmqmINstf/ZGAUBag8ASv7dEyvHrJb94BYPgPLjGgd/4OYeBhskRcfpODlsq9eEgKv2zen8//2Olv+Vhq2dAI+25/65xO3/9/9fqIA8gJsEAg5TQqJEIpFU/D8omWEMl9VAYq6C+a1XWhjSXaoDbXJHUOkF5HSnKGQ6IieSU/hKpWycj6EBArFKmjGajnUjA86ZiGn/Dw=="),
    (170, "KLUv/WAACA0BACAA//+ACoBg9zjdStqpHswBXBdQO+/RiNXkngEellRHAg=="),
    (171, "KLUv/WAACA0BACAA//+ACoBg9zjdStqpHswBXBdQO+/RiNXkngEellRHAg=="),
    (172, "KLUv/WAACHUBAEAA////AP//gA2AMJMH4EC1PylVJ8Z1XCoYoHx6ayDxgCoZAxVgTlcCcNOnuhY="),
    (173, "KLUv/WAACB0EAIQDAP8FAWr/Sv/+Kseslv0PgPIHf+AGGyRExjlsq9eEgKrp/f/9jpX/lYatngCPtuf+ucXt/wD3APdDqIA6AXCZJAFCDY4RGic0RnDE/1cmxw5oQAMuZ7XHnQU+/JVymo7GEKKCOlhPtgKwMawiy55P58sSUQ30iCtMCZpB922WaP8H"),
    (180, "KLUv/WAACA0BACAA//+ACoBg9zjdStqpFswBxxVQO+XSiNV0owEZlFRHAg=="),
    (181, "KLUv/WAACA0BACAA//+ACoBg9zjdStqpFswBxxVQO+XSiNV0owEZlFRHAg=="),
    (182, "KLUv/WAACIUBADAA//+A/4ARoHB7EKtiVwNkoNqPFtUZ71P4lw5fEJH4kXFNeCTVoyk2p9LiQJ86Ug=="),
    (183, "KLUv/WAACE0EAMQEAP/JuaqYg222/xgFAWr/D0r/EyvHrJb9/wAWD4Dy/wAaB4Dg/wAfBhwkRYDG/wA4OWyr24SAqv+OgJX/lYCGrf+dgI+25/7/ucTt/02oQPrQDZINM0JnhEjMif/nIq7F73WyTXtDJkyq//8AA+H7gc1I4MPqdXURvRZQhguU3RzemQ8y2pcB"),
    (190, "KLUv/WAACA0BACAA//+ACoBg9zjdStqpHswBXBdQO+/RiNXkngEellRHAg=="),
    (191, "KLUv/WAACA0BACAA//+ACoBg9zjdStqpHswBXBdQO+/RiNXkngEellRHAg=="),
    (192, "KLUv/WAACHUBAEAA////AP//gA2AMJMH4EC1PylVJ8Z1XCoYoHx6ayDxgCoZAxVgTlcCcNOnuhY="),
    (193, "KLUv/WAACKUDAAQDAP8FAWr/SgBKK8eslv0PgPIH4AYcJEXGOWyr24SAqv+OlZWGrZ0Aj7bn/rnE7QDtOaiQugNgmSQBscYjFYmEEv+fyKo2wEAFLg9FUUUMDLwMBaIafIriNMa6MEsF2mLESFZo5AgT9uiIykj0wW2x9H8Z"),
    (200, "KLUv/WAACBUBADAA/4D/v78KoPDeAVCreTgr0lQwJ7YUolgaqYwyWZTULwM="),
    (201, "KLUv/WAACBUBADAA/4D/v78KoPDeAVCreTgr0lQwJ7YUolgaqYwyWZTULwM="),
    (202, "KLUv/WAACJUBAEAA/4D/gL//vxGgMHswa7GrAWSg2o8W1bnhJk4/pVkQIt3RUxMeSe3RNDRJqHH6VC0D"),
    (203, "KLUv/WAACAUFANQFAP/75NzUzMG22v/si4KAtf8Ah4ClAP4A/u6JAJXj1crvi4CHv/n/8Y2Ag7/w//KPgIKNkqK/4//0m5y21evCv9X/++b0/f/+x7/K/8q/w9b/zr/H2/P/3OL2//v/WqggvAHgSQKyDZLgCZbwxP93RDWMAZfvkGBUNBhpVR+0ZFIuMJK7gQZK4ienUUNTrCElP3MkiY+UOwbzQ4lpfwo="),
    (210, "KLUv/WAACBUBADAA/4D/v78KoPDeAVCreTgr0lSw5rcU4jkaqXR2U5bULwM="),
    (211, "KLUv/WAACBUBADAA/4D/v78KoPDeAVCreTgr0lSw5rcU4jkaqXR2U5bULwM="),
    (212, "KLUv/WAACIUBAFAA/4D/gP8A//+/DYDgHA/gQGV/UionjstcChjSm94+iHhAlYyBGkATSEED9KmOBA=="),
    (213, "KLUv/WAACA0EAIQDAP+CgLT/gKX//pXj1cr+h7/5g/CCjZKi45y21evCv9X0/v/+x8r/ysPWzgAA2/P/3OL2/wD7APtAqHC6AXCPhAIyDY7gOKEyQiP+3zI5dmhAAy5n8d+B25LLFr4kiaUX9Q2BbR7zrlCDkFUhb0aKVCxZ0HiPrt6H+GbxLNF+Cg=="),
    (220, "KLUv/WAACBUBADAA/4D/v78KoPDeAVCreTgr0lQwJ7YUolgaqYwyWZTULwM="),
    (221, "KLUv/WAACBUBADAA/4D/v78KoPDeAVCreTgr0lQwJ7YUolgaqYwyWZTULwM="),
    (222, "KLUv/WAACJUBAEAA/4D/gL//vxGgMHswa7GrAWSg2o8W1bnhJk4/pVkQIt3RUxMeSe3RNDRJqHH6VC0D"),
    (223, "KLUv/WAACBUFAIIFFSGgCQSH7s6w0OdRc7NNXHaqKD1yHgT7/3+j+g0zMzMTIA+tQNylPL5xm+LvOhf3MyFhijDoOwuBKI2ATk4GoVrOv5fVngCda8DmHjA9dSgEg7lID0qoAPQBsEUQAmINjaAZITKCKP5fRFuLAe9fO1PlZfo09sr1Sx+esIVcQ34tWaPlcbuAv2AEAPTb9hyTbMQmFz8q9fcxZNsQZIffAg=="),
    (230, "KLUv/WAACBUBADAA/4D/v78KoPDeAVCreTgr0lSw5rcU4jkaqXR2U5bULwM="),
    (231, "KLUv/WAACBUBADAA/4D/v78KoPDeAVCreTgr0lSw5rcU4jkaqXR2U5bULwM="),
    (232, "KLUv/WAACIUBAFAA/4D/gP8A//+/DYDgHA/gQGV/UionjstcChjSm94+iHhAlYyBGkATSEED9KmOBA=="),
    (233, "KLUv/WAACI0DAPQCAP+CgLX/gKWV49bK/oe/+YPwgo6SouOcttXtwr/V/8fKysPWzgDH2/P/3OL2APY4qIC6AHCZJAGxxiMUjUQS/6/IqjbAQAUuDxVijhSwYhABqsG7NJ4Uy4YkV4yC7fCck5m32Ow5AjBCf0CCJfWn"),
    (240, "KLUv/WAACCUCAJgA/wAA/4AAgAAAgICAAIAAAAAAE6BgJ9QBAG1ihQ4ImOpJGhkf1QermHJ7JkIaW0uOoANbWhj/pl2pAK4REwlhUkYH"),
    (241, "KLUv/WAACCUCAJgA/wAA/4AAgAAAgICAAIAAAAAAE6BgJ9QBAG1ihQ4ImOpJGhkf1QermHJ7JkIaW0uOoANbWhj/pl2pAK4REwlhUkYH"),
    (242, "KLUv/WAACF0CAMAA/wAA/wD/AAD/gACAAAAAAAAAgIAAgIAZoHBJ8iC5cQ4tW0f9NyqT2dH3HOVdkug3V4jCIe1w5CV6W1QEVcwcRS1N4AyE0KsKBQ=="),
    (243, "KLUv/WAACF0JAGZSODZgaZQEZzonMHpP3wbIEFWJ7SanJJ8CTG/4sI0gsOACJr/nXgHlQSWDVqjHFjI+Hou7k7bX5AMjACoAMAB/ujuMMTBjamvcnMQSFVdsvFG6hI2triBDpifPntChzRtqaiW8pG60AcUUlSuatki0g8NcgQq6ASNknNG5Mz09Hr8ASQClOdCgiy8+Adj15XD88MDgDeAgi2B7izhi4gnLevASqPAm6LIQNNaoqgmvge7ABZ0kBYstMmfeG6cphfJkEonM4dzQ8OVyXTMwvLAAAbHFQiJNUdum0RyN3jvLtrYeOx8gQFNxG4SohjVZBQRsh9UhBCt3KieKMRkr0EB4VAcSviGbGwhBbQTS/MaHnlUx+stFde6X6gnqlB0hNYISuBSgLoA6SukV"),
    (250, "KLUv/WAACAUCAIAA/wAA/4AAgAAAgIAAAAAAFqCAF3YAkaJjCFThgtMBQj6ohqSectsTIS1QcJKydNIk7dIpb6wyWB8jrIZSDgU="),
    (251, "KLUv/WAACAUCAIAA/wAA/4AAgAAAgIAAAAAAFqCAF3YAkaJjCFThgtMBQj6ohqSectsTIS1QcJKydNIk7dIpb6wyWB8jrIZSDgU="),
    (252, "KLUv/WAACO0BALAA/wAA/wD/AAD/gACAAAAAAACAgAAAEaDwrnbwejMPVJhDFXM7fSjpedSXdBtUBKpg5BgldMAMRPSqywE="),
    (253, "KLUv/WAACKUHAGIOKy1wqZAAsN9M4QamDgmK0y/EvsNiYZ04SOxrauTzQzD+VHS1o8IdcIh84Nwp2QMZjJXKFEokskazSPTlMpkcCv35lEpbLCDQDse2ZTI9HufOsrGxx4xpNCaRGNwAhyzC9mbahBqFYQ8ugYWb8LIQr18QCIVr8A4uPMmK1SvnnnBBz7NB0+50Ho1WFVR4AyNcux6PX0ASQGIVZw5r1s2b92vdqq2pVp0+pU5dfDEeIDBxcRuEqIY1WQkEbIfVIQQrZyonipWMlWgYZmFZ2FhKzLbCER6BKb/UoQj4rfzlgJYsQbS0CiYyghACquV4gjKUOlc="),
    (260, "KLUv/WAACCUCAJgA/wAA/4AAgAAAgICAAIAAAAAAE6BgJ9QBAG1ihQ4ImOpJGhkf1QermHJ7JkIaW0uOoANbWhj/pl2pAK4REwlhUkYH"),
    (261, "KLUv/WAACCUCAJgA/wAA/4AAgAAAgICAAIAAAAAAE6BgJ9QBAG1ihQ4ImOpJGhkf1QermHJ7JkIaW0uOoANbWhj/pl2pAK4REwlhUkYH"),
    (262, "KLUv/WAACF0CAMAA/wAA/wD/AAD/gACAAAAAAAAAgIAAgIAZoHBJ8iC5cQ4tW0f9NyqT2dH3HOVdkug3V4jCIe1w5CV6W1QEVcwcRS1N4AyE0KsKBQ=="),
    (263, "KLUv/WAACG0IALYQMjBgCZUE2/wxJ07SMRavbJd1hdaxuJiLjk9EPEZgyZdpSlaURtBKmjHXeU5IUlQoqQcfACQAKgCkSY4dszPRIs+e0KGFF7i56ys1VV1NT5MnlSvY2OHDlw1Agxo3smyLZY1mUYEKugEflC5JlkxPCMQvYBEAN+UoU7q7AzjAJtDWOnc+fxKJz0tgwqvpsCCFFSgqwnugQ3BBtyhh9Ojx470hvAa6GQyF4kjkTMayxmDeNg5n2zQNAnm5vDeGXV399WVtGQxvNgxeHCBAU3Eb4FaTHIHtMFqEYHhPeEUxJmMFGgiP6kDCN2RzAyGojUCa3/jQsypGf7mozv1ShRPURqgMlwLUBVBHKb0C"),
    (270, "KLUv/WAACAUCAIAA/wAA/4AAgAAAgIAAAAAAFqCAF3YAkaJjCFThgtMBQj6ohqSectsTIS1QcJKydNIk7dIpb6wyWB8jrIZSDgU="),
    (271, "KLUv/WAACAUCAIAA/wAA/4AAgAAAgIAAAAAAFqCAF3YAkaJjCFThgtMBQj6ohqSectsTIS1QcJKydNIk7dIpb6wyWB8jrIZSDgU="),
    (272, "KLUv/WAACO0BALAA/wAA/wD/AAD/gACAAAAAAACAgAAAEaDwrnbwejMPVJhDFXM7fSjpedSXdBtUBKpg5BgldMAMRPSqywE="),
    (273, "KLUv/WAACO0GAKLMJiuASUjXCAojRFgyl2q1PJm0Jl3bxc0DUkILzPgdp4fcEgzBN6AQumYnHdIDJxMIZItljUYiOZPZsjgcy6KoSmVVOXdrP348Zcpi8WbT4Ao8tArUVOcONuZwYG5BhXu9FoI0qdGYcBFeQoYXSRE65NwS7sGrOkzTGMzXdWZw4RGMGD1iMP6ByAAQQNDly/uJFp2esjPPns+f0qUBGyBAU3Eb4FaTHIHtMFqEYHhPeEUxJmMFGoRZJAs3FhK7rRCER2DKL3WogGrlLweUZAmiIK3aCEXgeEIZSvkr"),
    (280, "KLUv/WAACCUCAJgAgAAAgEAAQAAAQEBAAEAAAAAAE6BgJ9QBAG1ihQ4ImOpJGhkf1QermHJ7JkIaW0uOoANbWhj/pl2pAK4REwlhUkYH"),
    (281, "KLUv/WAACCUCAJgAgAAAgEAAQAAAQEBAAEAAAAAAE6BgJ9QBAG1ihQ4ImOpJGhkf1QermHJ7JkIaW0uOoANbWhj/pl2pAK4REwlhUkYH"),
    (282, "KLUv/WAACF0CAMAAgAAAgACAAACAQABAAAAAAAAAQEAAQEAZoHBJ8iC5cQ4tW0f9NyqT2dH3HOVdkug3V4jCIe1w5CV6W1QEVcwcRS1N4AyE0KsKBQ=="),
    (283, "KLUv/WAACA0IAKZQLSIgB1oSoSZiEEq6Blw9GEReDU47vSCfy3diU5yLyGmoXJ96HgAhACkAnz+KFbExbS1zhjOHm9veqqvSEmFCdHR9PX5YW+83bw4fMGwIZItl7eClK6iBBl1f0ZEk/QcqYXvz7HHs6O4CBawCIkcwYzRrpkmTNTiQtXDWTeiQJ0BMRw117ixeZNkGsgA6SQLc3CajyGD4XqNxpXIiQVFTKAjEZPJ7JRIG4+npq6vChfe+XAZkCQIgIBCR0QOEVFOY4BiwAjQ2MHSJagWDCHynWk0AiaYPMMbqUwCzlJhtW3hHlvn2yx92AjglkjrMm9S5klNSIyiBS0HUBVBHqboC"),
    (290, "KLUv/WAACAUCAIAAgAAAgEAAQAAAQEAAAAAAFqCAF3YAkaJjCFThgtMBQj6ohqSectsTIS1QcJKydNIk7dIpb6wyWB8jrIZSDgU="),
    (291, "KLUv/WAACAUCAIAAgAAAgEAAQAAAQEAAAAAAFqCAF3YAkaJjCFThgtMBQj6ohqSectsTIS1QcJKydNIk7dIpb6wyWB8jrIZSDgU="),
    (292, "KLUv/WAACO0BALAAgAAAgACAAACAQABAAAAAAABAQAAAEaDwrnbwejMPVJhDFXM7fSjpedSXdBtUBKpg5BgldMAMRPSqywE="),
    (293, "KLUv/WAACK0GABJMIiEwy0oCgF32ip22WIFOCgzSfCTZixZA+xlYqCzkFsl+4gMRCIVia4/HFMoMxvM8mSxJi4Uk3dooajQ6D7Q2RSm4AQyOCZIl1ZW15TiWW/DgThvHhuwMQ1i9Z4YZ49wO7sGLLkDQkcjT9GWQegQvzZpE4hd4Aly+YGMhQ94vcyY0dH1Vrli2bN4MICDg0mIdhFRjDvgtVoLGJoZOCA3GZ6p1AshoCKCMW+TCDWXBjaXEbNvAO26Zb7/UoQTM5iSA+I7Yl2illcZTQkK1OJ6iDKXMFQ=="),
    (300, "KLUv/WAACCUCAJgAgAAAgEAAQAAAQEBAAEAAAAAAE6BgJ9QBAG1ihQ4ImOpJGhkf1QermHJ7JkIaW0uOoANbWhj/pl2pAK4REwlhUkYH"),
    (301, "KLUv/WAACCUCAJgAgAAAgEAAQAAAQEBAAEAAAAAAE6BgJ9QBAG1ihQ4ImOpJGhkf1QermHJ7JkIaW0uOoANbWhj/pl2pAK4REwlhUkYH"),
    (302, "KLUv/WAACF0CAMAAgAAAgACAAACAQABAAAAAAAAAQEAAQEAZoHBJ8iC5cQ4tW0f9NyqT2dH3HOVdkug3V4jCIe1w5CV6W1QEVcwcRS1N4AyE0KsKBQ=="),
    (303, "KLUv/WAACDUHAEIPJyAga0cCTNgw3elqIhUQCcyb1E+5TMoVtW8FoB18TZv/fBOJjC1JNxpXKtM0hTKZtCznbm1qanpi7MvlwAVIaAusLcwYzZrDQeMGNLiW125AgzzuwCNo8KQMnTuMGc694E6eFWHzRrGiqpZItli+BF4eo8Lnj2NHFP0KKeL6ggx5P8+exYvVVeYMZ07o0PVFTY2OECP+8SNypN3YbBwg0NQEBVsM4KAanGjdRli7dgPbPOH3FBDRQCG/3cvrUwCzkFi31WMo3ZczVEK20k+Oq8O8XCCt2hhFziVwUJtWFkAdpeoK"),
    (310, "KLUv/WAACAUCAIAAgAAAgEAAQAAAQEAAAAAAFqCAF3YAkaJjCFThgtMBQj6ohqSectsTIS1QcJKydNIk7dIpb6wyWB8jrIZSDgU="),
    (311, "KLUv/WAACAUCAIAAgAAAgEAAQAAAQEAAAAAAFqCAF3YAkaJjCFThgtMBQj6ohqSectsTIS1QcJKydNIk7dIpb6wyWB8jrIZSDgU="),
    (312, "KLUv/WAACO0BALAAgAAAgACAAACAQABAAAAAAABAQAAAEaDwrnbwejMPVJhDFXM7fSjpedSXdBtUBKpg5BgldMAMRPSqywE="),
    (313, "KLUv/WAACB0GAHKMISBQqyMB3KXlAA+fGlP0Ig+XiUAk9ZaPCzvrR9xwE9lS+BmMTfPz7HAskSgURyIzxti1WhuCdna+caNpniaEdqEANVivyRNqKpGgWoGHVnrQBcyYqiV4BQ/e08GypbUbWvbWhCgaAlmSdgOnF5Dh8gWB+AGejts9frxfdTU6cjvKlMqVzJkBGCDwmCIP4FSDB60rauGQJ/w+BWQ0hFkgCzcWEtu2ehSlf6lDBZyVPxxQJEMQrbRqYxSB4wnKUGpdAQ=="),
    (320, "KLUv/WAACJ0BADAA/4AAAAARoJAvBvCqYoUOCJjqSfCMj2qHqTXJOaakpKZ5zqc1zH9SL+ovNGbS7U2Kow=="),
    (321, "KLUv/WAACJ0BADAA/4AAAAARoJAvBvCqYoUOCJjqSfCMj2qHqTXJOaakpKZ5zqc1zH9SL+ovNGbS7U2Kow=="),
    (322, "KLUv/WAACM0BAFAA//+AAICAgACAEqBgNw7AzOLWBplmV6wQplWQnKrC2PFJBD2Qr1M2PeO8VrnjCFSU8VkN6tUbAw=="),
    (323, "KLUv/WAACJ0HALKPKSWQYRvRpACKbXxwsSlK46/aRBiPM48fudnHgSJ3VeXKj5D9avIBr1dExMNDLNbQMDJSU5ORodVmZna7zs7FRbeLxbhcAM/Hx3ar1bBYTg4oaGgol/v5SUoiJIyOBgxobWWz1NTpqaPDExVVWpqYqKzExNzc9HqsrJKS12tw8BUVv5+qytIycHW1sZGS0usVFTU1FSjw+91us9nCwut1cvLyEhJSUDAgIFCJkTqEKlI0cQmUGfIEYyZjQYcZDr0DLGTe7RTb9JifFlQ6ta8h0ABtjGQ2DVeCY9AfZsNndcx+VvXU2VjUtZNENBNoTqkXAg=="),
    (330, "KLUv/WAACK0BADAA/4AAAAAToKAdA/DKosUBCFRxgTNWyAdVKGomHPdESm46+Xyihv5m0htXtdDn+QxEqfkD"),
    (331, "KLUv/WAACK0BADAA/4AAAAAToKAdA/DKosUBCFRxgTNWyAdVKGomHPdESm46+Xyihv5m0htXtdDn+QxEqfkD"),
    (332, "KLUv/WAACIUBAEgA//+AAIAAAAAOoFA1HMAMY9cQqJATpd13ZBrA1Kc4nTe8qL5xPFoo0UQY16sABQ=="),
    (333, "KLUv/WAACH0GAAKMISSAYZAAYB2vk4g7yAdbCTNui+oyme8gejWUgsEiiE9pjX9R5wHX1dCwsDA4yMg4OZmYICSUlHSdpSUiwnVZ1raRkcVFQcF1VVSwbGUFEzMzs20vLzk5gYHNzdISKalagYI+PwABJ0dHSEhKyveNjqjUPzz09ISGfnycioo2Nr6vpmZnp6lpICBgbTkHhKhINfGZFGx31aBZ2DYZg87NAIkoBciqEnL/FkGkq/0agka0Mc7jIQnDBWB2gqXqcL1SVWPq6NCX7inojVJACA=="),
    (340, "KLUv/WAACJ0BADAA/4AAAAARoJAvBvCqYoUOCJjqSfCMj2qHqTXJOaakpKZ5zqc1zH9SL+ovNGbS7U2Kow=="),
    (341, "KLUv/WAACJ0BADAA/4AAAAARoJAvBvCqYoUOCJjqSfCMj2qHqTXJOaakpKZ5zqc1zH9SL+ovNGbS7U2Kow=="),
    (342, "KLUv/WAACM0BAFAA//+AAICAgACAEqBgNw7AzOLWBplmV6wQplWQnKrC2PFJBD2Qr1M2PeO8VrnjCFSU8VkN6tUbAw=="),
    (343, "KLUv/WAACP0GAKJOJiOQTRJfCoVIfHCxKUrjr9rEBe5SBA1GxQJr47GYYN5Tw2e+DwsLhISLi5WV65WScrthYrabVlNUnJxkZrNW62Ox1wsQ8PKyucnJqdVqan5+BgeenqcnU1O1EhVNTGSOjkBBDQ2OjpKSlpZcrrSUkfF9goJ/eNjtICGppKSIiI+PXG5nZ2goKmq3i8VWq1br+zY2RkZms4GBARwgIKtiHeCuKAWB7ZrXyAtDT0OBjj5GIkSmmJmP+dWCSqe2a4jRMbbbNJwEfdB/ZsPP+pjts9pGUq6dJNBMQHNKsRA="),
    (350, "KLUv/WAACK0BADAA/4AAAAAToKAdA/DKosUBCFRxgTNWyAdVKGomHPdESm46+Xyihv5m0htXtdDn+QxEqfkD"),
    (351, "KLUv/WAACK0BADAA/4AAAAAToKAdA/DKosUBCFRxgTNWyAdVKGomHPdESm46+Xyihv5m0htXtdDn+QxEqfkD"),
    (352, "KLUv/WAACIUBAEgA//+AAIAAAAAOoFA1HMAMY9cQqJATpd13ZBrA1Kc4nTe8qL5xPFoo0UQY16sABQ=="),
    (353, "KLUv/WAACOUFAHIKHiSQwZEAN/zQsorCZsqXDWkdw5tbqgaanrGR1stoFH9SgQgRbg+plFSazR4eplNDQ9cpKlzXtuu1sIDFRqNvtZrNxAQjY2Nj2y4uQkKg0OPj5cXS8nwmJwABmcBAQkJExPdVVpzOr1YlJYODTEpKQcH3dXSMjMTEDB0gUG85B+BWlBiB7ZpX5AlDTUNDBz5GEpEKwKrycv8WQaWr7RoCdBz3eEjCcAYYnWCpOlyrVG0jUa7dU+iNUlcI"),
    (360, "KLUv/WAACJ0BADAAgEAAAAARoJAvBvCqYoUOCJjqSfCMj2qHqTXJOaakpKZ5zqc1zH9SL+ovNGbS7U2Kow=="),
    (361, "KLUv/WAACJ0BADAAgEAAAAARoJAvBvCqYoUOCJjqSfCMj2qHqTXJOaakpKZ5zqc1zH9SL+ovNGbS7U2Kow=="),
    (362, "KLUv/WAACM0BAFAAgIBAAEBAQABAEqBgNw7AzOLWBplmV6wQplWQnKrC2PFJBD2Qr1M2PeO8VrnjCFSU8VkN6tUbAw=="),
    (363, "KLUv/WAACD0HAILPJR0wQUsCwdw1GXxKh69VrwUpoDdV9wzEZVpPSjLve10H8H2MjNfr4YGQkJLSallaGhqsVrU6OblUVJRKn0otLLxvZSUzU1OzWsXE7OxIJU5OgQK324ABWg0UNDFxGRrabj09p5Ok5PWKxUZHGxtdJyj402k202qQkIGiooiIj49Y7Obm5+d2m81SqVLp4KDrOjpGRi4uvm8eIPDKYm0xhFRUTcjZTYrIRvAW8iEYG5Jp6CJBxzNAjMgaM8MxP1pQ0k1RfUTU/cm8GlaGHzQ5vBZJnsOzs6qmzkagrp0koJmI5pQ+IQ=="),
    (370, "KLUv/WAACK0BADAAgEAAAAAToKAdA/DKosUBCFRxgTNWyAdVKGomHPdESm46+Xyihv5m0htXtdDn+QxEqfkD"),
    (371, "KLUv/WAACK0BADAAgEAAAAAToKAdA/DKosUBCFRxgTNWyAdVKGomHPdESm46+Xyihv5m0htXtdDn+QxEqfkD"),
    (372, "KLUv/WAACIUBAEgAgIBAAEAAAAAOoFA1HMAMY9cQqJATpd13ZBrA1Kc4nTe8qL5xPFoo0UQY16sABQ=="),
    (373, "KLUv/WAACAUGAMILHRlgwbEEhMqhngG/K3PFJ+EIM9JmEaidkhR9AwOEKFJUZNnDw+Dg4+O6IiMNDeuKIlV1dCQmpukjIlAUEjI5SUmpqpKSl5c0WVp+fr6vp8d1mhqAm5v3NTaybNs6O4KCX1iYmXHdjIyAnJyLi21bWYmJ+b4BHiAQq2I3hFRUmNCymwyRjeAN8iUYG5qMQSczQCKKAm5Vudw/RRDptqg+Iur+cnYPKe0P2h1DFqPeMbhSVaPUkdHX7qnojVJACA=="),
    (380, "KLUv/WAACJ0BADAAgEAAAAARoJAvBvCqYoUOCJjqSfCMj2qHqTXJOaakpKZ5zqc1zH9SL+ovNGbS7U2Kow=="),
    (381, "KLUv/WAACJ0BADAAgEAAAAARoJAvBvCqYoUOCJjqSfCMj2qHqTXJOaakpKZ5zqc1zH9SL+ovNGbS7U2Kow=="),
    (382, "KLUv/WAACM0BAFAAgIBAAEBAQABAEqBgNw7AzOLWBplmV6wQplWQnKrC2PFJBD2Qr1M2PeO8VrnjCFSU8VkN6tUbAw=="),
    (383, "KLUv/WAACKUGAMIOIxpQtSQhnIfwj2dKUtFEJqj1uHgCD9o1TsZPPgkJXZeYeL0EBSEhrZakxGpVq4+PycPDaPSn08GB60ZGKistLatVSkosFo2wWE/P9+3sbDdNTUPD5ObmfTExpZKioqPj9ZrNODmpVCj0UqlWY2R8breFhYuL2ezlZWbm+2q10ykgYGAgFEqlNjYiIrpuGyDgzKJt4KhII0S2glGQL2Ho0DTU6HAGiBBZY2Yf81sLKl0X1UdE3XfOqyEybNAPz55VHlOLkqZtLOXaSQKaCdCcUiAE"),
    (390, "KLUv/WAACK0BADAAgEAAAAAToKAdA/DKosUBCFRxgTNWyAdVKGomHPdESm46+Xyihv5m0htXtdDn+QxEqfkD"),
    (391, "KLUv/WAACK0BADAAgEAAAAAToKAdA/DKosUBCFRxgTNWyAdVKGomHPdESm46+Xyihv5m0htXtdDn+QxEqfkD"),
    (392, "KLUv/WAACIUBAEgAgIBAAEAAAAAOoFA1HMAMY9cQqJATpd13ZBrA1Kc4nTe8qL5xPFoo0UQY16sABQ=="),
    (393, "KLUv/WAACI0FALLKGhpgcSwBSAfAYAa2TvYZR/F2JgRTrP7HIKTrAQUFz2NouK7AQEZGVTk6VJWmi4vCQhR9QsJ5NjYgISMj0/TxkWUoYtnMzPfFxLiusgLQ0nJ4qKi4rm27vDSbPzhISUlMBHRdRMS2lZScnHzfGyAAq6Jt4FCRZkQ2glHIszB0eBoaOpgBEpEUcKvKcv8ugki3ovpoqPuW2T2ctB0UjiC+o9XhelK1jaBcuqegN0o9IQ=="),
    (400, "KLUv/WAACF0CAFgA//8AAAD/AP+AgCWgsBsDIHVBDGgGq+DjwE3s+lF4JyX+pgPTLloaZ+MUNEGyoUxUhofkX0l0UemM1GeXYpTTT5ccRR0HI0eEHQ=="),
    (401, "KLUv/WAACF0CAFgA//8AAAD/AP+AgCWgsBsDIHVBDGgGq+DjwE3s+lF4JyX+pgPTLloaZ+MUNEGyoUxUhofkX0l0UemM1GeXYpTTT5ccRR0HI0eEHQ=="),
    (402, "KLUv/WAACGUCAEgA//8AAACAAIAhoMAbA/CuElwAaDSqziBPc9dO63rtauf5GB9Vl4ShaJaN2XW30bPzJ5355Byn3tbEWuhkjUcr1Y2i4kSLj5FLLBI="),
    (403, "KLUv/WAACP0IAFbQLCaQZRvgJoTQix4UFfAeTM7h8MJUWEQqIJND5Mx/ArHRmThs3GELPyAAJAAhAE1YrNUaGdnYSEhYrWaz7ytYcLvtdkFBOztHRw8efN8bS5WLi46OAAGwWE7Oy0urdXgYGtrtDBqkplYrT09i4vMTEdEU2y2b1WpcrqVlclJS8nqlpHx8ECSAhCwsfEPDFRUZGUsBf99u9wYMKFBg4EBRUUzM05NWm5lBRWlqcrnrtbmpJCUNLyDgkKJN3ABr1XkJEKgtJ8h4vhKwHVIt0K4QYUOMCwgHcGOiM4oAqMH+ckaKp4Kxj6kOIqx+nyGtch5f9WHH3rEQ1nBlaIMGwvmzOqYdV1hcQn9Lo3l8gz7N0QhfxqJuvyQ3Dkx5RGAD"),
    (410, "KLUv/WAACG0CAGAA//8AAAD/AP+AgIAgoJAvBiCPQWEaA2gUi9q7RpdpV8PVD4iPAy+OpePCA+r4RQ9JdobZ4uDfJuhOieNTPpf8orPYGO6BSnxGRpQf"),
    (411, "KLUv/WAACG0CAGAA//8AAAD/AP+AgIAgoJAvBiCPQWEaA2gUi9q7RpdpV8PVD4iPAy+OpePCA+r4RQ9JdobZ4uDfJuhOieNTPpf8orPYGO6BSnxGRpQf"),
    (412, "KLUv/WAACD0CAJgA//8AAAD/AP+AAAAA/wD/AAAAHKBgLRxgreXQYK36YHLUbpcCA3CckpQb6ElzdKizOL2aU9SiJgteMyndGMqDLn5GTigd"),
    (413, "KLUv/WAACLUFAEQEAP//AjFFIrsXALYYALQh5gD5ECOGqbsbgB8AGoD4DAAGPvc8caZVbIL84v/3zICl/82m+5vlm5Lw44fJ8vv/6un//v9mqMA8QJcU4gwJYUKihIoIXwkjhDCBBBLTPAecYc0Kn05wF5pE9cxVLQUuMaoJToxc0UrvwxoC4ojWigVikI9i2O0ou43J/6VrRDt5KHmbM0/H9XlfYgw3aEyDPzdMrCMl+ASz8hy5ju1xnJnl8BkD"),
    (420, "KLUv/WAACF0CAFgA//8AAAD/AP+AgCWgsBsDIHVBDGgGq+DjwE3s+lF4JyX+pgPTLloaZ+MUNEGyoUxUhofkX0l0UemM1GeXYpTTT5ccRR0HI0eEHQ=="),
    (421, "KLUv/WAACF0CAFgA//8AAAD/AP+AgCWgsBsDIHVBDGgGq+DjwE3s+lF4JyX+pgPTLloaZ+MUNEGyoUxUhofkX0l0UemM1GeXYpTTT5ccRR0HI0eEHQ=="),
    (422, "KLUv/WAACGUCAEgA//8AAACAAIAhoMAbA/CuElwAaDSqziBPc9dO63rtauf5GB9Vl4ShaJaN2XW30bPzJ5355Byn3tbEWuhkjUcr1Y2i4kSLj5FLLBI="),
    (423, "KLUv/WAACPUHAMJOJiGgbQMBr5IarvK00DJoZy0l+cRz87UrqOCGLsAhRHFuMj8vKUlVtbSUkzMyst1KSiYn2ezzQ0lx9PTkclrtdltdfXwwMi4uZrONjYgIU1NiIiDgBwZeWAgKciQkPDwcHWVmVlZCQmIxQcHNzW6HihIVvV7vu7wcHAwNYWJisYqKhoZW6/Wq1b7v9JTL7XY1NS0tOztTU9/3Bi0g0JKiDWzAWBWg4ZmAJBgc6KP3DFJXTbQrIrYJCAdxMDMUdIweE2qwvz+j46lgzGOiwwub3zOsVejjq4zbsW/TMBLkoIdwflbHNMcV9ss8TgAf0jjCl3Go22/JGQdWHuHY"),
    (430, "KLUv/WAACG0CAGAA//8AAAD/AP+AgIAgoJAvBiCPQWEaA2gUi9q7RpdpV8PVD4iPAy+OpePCA+r4RQ9JdobZ4uDfJuhOieNTPpf8orPYGO6BSnxGRpQf"),
    (431, "KLUv/WAACG0CAGAA//8AAAD/AP+AgIAgoJAvBiCPQWEaA2gUi9q7RpdpV8PVD4iPAy+OpePCA+r4RQ9JdobZ4uDfJuhOieNTPpf8orPYGO6BSnxGRpQf"),
    (432, "KLUv/WAACD0CAJgA//8AAAD/AP+AAAAA/wD/AAAAHKBgLRxgreXQYK36YHLUbpcCA3CckpQb6ElzdKizOL2aU9SiJgteMyndGMqDLn5GTigd"),
    (433, "KLUv/WAACBUFAIQDAP//AjFFIroYALQh5gD5ECKGqLsagB/4DAAGPvc9caZVbIL84v/2zICl/82mm5uS8IjJ8vv/6f9bqNA8QJcU8gyJgAmJEhIifCUkQkIQE09jjQEEMb5xwdWePX5KJmXpkKyfQQJFCmhUmGzohix+BOmLVD5KZayjlia+RnqORZCH3rOZ0nQ6+ccF57jvJrrx8C3SDtUUezZmJ2werLLMHA=="),
    (440, "KLUv/WAACBUCADAA//+Av78loMAPQJdcAmwGqTq7mrjb+al4Pw3ek+0wOqHd3zo6bvQKCvEHNcV5KO6000/JPmZ2O3p7oAUnK0tQEg=="),
    (441, "KLUv/WAACBUCADAA//+Av78loMAPQJdcAmwGqTq7mrjb+al4Pw3ek+0wOqHd3zo6bvQKCvEHNcV5KO6000/JPmZ2O3p7oAUnK0tQEg=="),
    (442, "KLUv/WAACG0CADgA//+AvwC/IqDAHQDQsOIFAGw0qEGUwHPXTtb1GtWa8zQ+qi4IYeiQMe/kbqPPuCTtXCl4IV17ND8aMx/a3MdT1roxigc0cLGShCMB"),
    (443, "KLUv/WAACE0IAKLOJiSAYZIAySd64CNJeLom1mhd3FJpeWeG1Bru1Evg53me53meAD0PgJNTUjI0REo6ObFaRUWnpHTd9aqsQHp63heLHR25rtVydGxsvF4fHxUVAQMWFwUFg4NPp8PDzw+koSExMZtZWkZGVitCws3N7abVslkqNZ0wMYGFhaCgzMxqlZERETEwkErFYt+n1ZaWbreampeXnZ2u+743MqCBmYALKFhBwTrlAfCKovFoGE8NzZ/u/o6FXTMA5+1c2SbEilgVBSsEh01tKKO5Ffe3p8bolQUbjhntiufnSLeFJ4Q+xpyGlFIN+zg33ovf6IAfCV8CDaXkti/ML3ayjKN/v0qBPytD8Dk="),
    (450, "KLUv/WAACD0CAEAA//+AgL+/vyKgoB8gkbFBAGgUg9q7QieTTiPqDxiPL8Top+2vYrJindJEuWlWG/z7tJsCTDr5VY4tTnA4bvxEgYeVEKoF"),
    (451, "KLUv/WAACD0CAEAA//+AgL+/vyKgoB8gkbFBAGgUg9q7QieTTiPqDxiPL8Top+2vYrJindJEuWlWG/z7tJsCTDr5VY4tTnA4bvxEgYeVEKoF"),
    (452, "KLUv/WAACPUBACgA//+AvyGgwA8QebkAaKylUmTLQV1iHrX+Ccg5Ca7Q1H7iXIl4maodCj4acx7Zuo9TXevGFA408bAyRCYB"),
    (453, "KLUv/WAACHUFACQEAP//gJiikd2LgNqM/wD/kPMA/IeRwtTdgI2/j4wAhgCDn/ueuNOqtsD98P/75r/S/9P9zfLAAM3J+PHD5Pj9//T/YKjAugBAlwTCDAlRQoKECAkfCSOEOIEEFbM8B2wyppW9yIPBnLQkM3+5l7bDHtgAXpVfKJ8kf0NfnA0/218+gOiYiqgOqciDEHnY7slErbdSQPl4Ai5zqwgYIdddaoUPXRwVx8GCLNGBIw=="),
    (460, "KLUv/WAACBUCADAA//+Av78loMAPQJdcAmwGqTq7mrjb+al4Pw3ek+0wOqHd3zo6bvQKCvEHNcV5KO6000/JPmZ2O3p7oAUnK0tQEg=="),
    (461, "KLUv/WAACBUCADAA//+Av78loMAPQJdcAmwGqTq7mrjb+al4Pw3ek+0wOqHd3zo6bvQKCvEHNcV5KO6000/JPmZ2O3p7oAUnK0tQEg=="),
    (462, "KLUv/WAACG0CADgA//+AvwC/IqDAHQDQsOIFAGw0qEGUwHPXTtb1GtWa8zQ+qi4IYeiQMe/kbqPPuCTtXCl4IV17ND8aMx/a3MdT1roxigc0cLGShCMB"),
    (463, "KLUv/WAACO0HACLLICWgN0j/dzftcj/GWpgjQUbC/XSWEalGgI4Y3548pVMIAAAAgNIefw4nZRYOMgg3nvA4BYeh3fMgNZwCgodB2wYAEBFfl0CDE6AuLkIhSkpISEfHZpOYaGk5naIRFMqye5ISdV0xMZOTzSYjo6KiqrLs83kvGm3b6bSyMjLy8lIqvXcDSKAhvZARYUHSDWBP6QFEW1f5qUnI2Y6AiQIMAABoQDlCC8wNeAU8AHCrScPMACRogc+66wQEMgABgQQCuJwBgRlg4AJW+HlnBPM7eA8Q9opHCAlZgAGsoWw4oO4oP/mjdnbBXH6Yim9Lp3ZpGRdV+5W8eFYiQhg="),
    (470, "KLUv/WAACD0CAEAA//+AgL+/vyKgoB8gkbFBAGgUg9q7QieTTiPqDxiPL8Top+2vYrJindJEuWlWG/z7tJsCTDr5VY4tTnA4bvxEgYeVEKoF"),
    (471, "KLUv/WAACD0CAEAA//+AgL+/vyKgoB8gkbFBAGgUg9q7QieTTiPqDxiPL8Top+2vYrJindJEuWlWG/z7tJsCTDr5VY4tTnA4bvxEgYeVEKoF"),
    (472, "KLUv/WAACPUBACgA//+AvyGgwA8QebkAaKylUmTLQV1iHrX+Ccg5Ca7Q1H7iXIl4maodCj4acx7Zuo9TXevGFA408bAyRCYB"),
    (473, "KLUv/WAACEUFAKQDAP//gJiikdyMgNqQ8wD8h5HC1N2Ajb+PjACFAIOe+56406q2wP3w//vmv9L/080AwMn4w+T4/f/0/1yo0DxAlxTyDAgRKCFRQoSET4QTQgREIAISuXUNINY0Nj7PBTnBLI9t5fhrkTVC0kFeQ8cnoaVWxkgYxYHBBjpC81FMVDLoKnyTRAVFD6kuwFszvuk64Kggizqk4SurRT3GtjVmB20eLLfMHA=="),
]

private let composedProjectionLayerReferences: [(Int, String)] = [
    (1003, "KLUv/WAACF0HAMKPLCpwZ5AAMH9/haUaXwmAgkSVGfQJIWGJpbFepUP2kYK1YvvaLgKjqBT93/S37UQCAplCGYN5s9njWaMBgTKZJNLlUtOcG8HVCggmHj8kSyxbKlcQCJYr4OByGgayXr9ix2TLVq8cDuduuQbPdU9yQbVqJDKJtEj05zND58HjTHgBX6lTF4sbjRmMFYpbABXe9gE1ateu9ytdqq3Bhr3f7Fno0O3t9Mm0afQINKhzhzNn8mQXILDy8vipjBttB8V72AwdXw9L0AHZ5RNTdmEHu/AacyRwOjgS4Bxf5B3pgUQiSXA0JBEkNYU="),
    (1013, "KLUv/WAACD0GAOJLJCpwV6AAkMBZuDp7HjkBAApwAIQWeLFyI2W73ZJvw0A0KMUpd1hPkr99f3mSNEU9HkciUyhfLmcyWyybTaXSsiaTjN2NcBnBQMqxo7qSLJmmzg1wuJgGgZ3rK3RItKjRuNtzC9q9Vl2AQLasOZw1mhkMHjTMhAbwUihmMF4sTiT2ICo06cN//rRbNgMNarfRowEUIPBcpjnJoAItB1WLg7YDxXnYEB3fHpbRAXn02Sjj8jTCgIBmYiiO8SmKZAA94phFBWw="),
    (1023, "KLUv/WAACL0FABKLICeAR6AAxsTpSsMMLmgYIAkAzFuTLEw3zbYeJxHaTlQcKMQwn6FzCR4PhxOJGYwfjyORHQ6lGo21FguFYmMFGmwBw8BNdPT5AxqkWWN2giU4e3ABFTJn1ppCWSJ5IU1nEOEARpgxnDmXLzt37rOtZ899oUOTJy1bKlfWS63SCTIEMWIWIEB1eZHgbxfFPXxQrIdvaNhwONAA4u0AvQtH6HNwOQ4lYzQBoFoIB6EaLgVQR1LmCg=="),
    (1033, "KLUv/WAACJUEAKLHFx+gVxI+HgHo48pk1frVtSom4lh1uhYyP9dQa1TUNYUPCHKSzDA/z1G040xT01TVsiiK5QoaboExaGVn25tjh3MnXMJzDy9QUVVT1JL0Ago9Q8QDzK4vbOz9amvv9/gxEyAwM9McGaECWm6ptkMxDx8U6+ELGjYcTjQQmSQtxKKiIzjlHJ0IEUJEtRyzqJcN"),
    (1043, "KLUv/WAACA0HAKLPKCAga0cCHIg9e8EBTEkqvOvHNC9o3wcXdocDkaeMGrqUfCnqqmIwvq4hkCeTK5UlktYikRjM43GanDvjTgUEq8ULa8ux4/o6HD6uwIKLhQZ+RItIkxhm8OxRKJwb5Bo81z1rQudOo3GWfbnc2gqUBw/beQFFnDmJxAjEVTUIIMKjNrxLmzeHDr2f252eRo/er3TJsiU1pVmTOZOdtRtlCjZmbQ0ZIABZqgP4rYyDtoPiedgAHV8PS9EB2eWJKbuIBxu8cITwdOMcjUXAO4wt907pAYlUSpQJeJj0SApcAQ=="),
    (1053, "KLUv/WAACP0FAOILIR8w6xYUuXFhLJyWlBqMol4YhTRV+92S4XzGzFoIK0kfUbQkNRo/HkskVypfLlMoFDWZ1GgikRBkdoKFCghKjBnTE2QIArGxAg7WUg3cWFuePZ8/i4XZHGtw1m7K4HCcyYzBTFE3HEQ4S4ULaCkUJxJL0hyACxd9uK+vru4LDXXu3Hd9DRYg4NaWmgPJoAItB1WLi7YLxfGwOTq+9rAAHZRHOxtlXJ4mGBCjGYCL24p7hEYiGUDnJ67EotIr"),
    (1063, "KLUv/WAACF0FABKLHR1AZ4ECHAtfClN8rTVUYqEDUhvJK1ZxpeDGAKviAQmEC4URiBeLHY4VCqUSibUOB4PhYgEKLIMg4CU62rzhzLFsMRuyAmftnpjKlbWGQFZqTJqOceAGI8oUaGjyZObMfbbVrLmvc+fxo2RJ5Mh6qVU6NW48PwMWIEB1eZHgbxfFPXxQrIdvaNhwONAA4u0AvQtH6HNwOQ4lYzQBoFoIB6EaLgVQR1LmCg=="),
    (1073, "KLUv/WAACEUEAKJHFRdwySTgywpY+d7zw/8SRU6pImdaXpy4+0WxYZwkM8zP87IwpiitIchxRK7g4DaGwai6ur4QI5xbcgnPdS9wam0ImrEnp/OahQdYSUvU1Pu1tt4vcWITIDAz0xwZoQJabqm2QzEPHxTr4QsaNhxONBCZJC3EoqIjOOUcnQgRQkS1HLOolw0="),
    (1083, "KLUv/WAACN0FAGIIHSqQqZEAtQ1VicRXVvBSUHGgVKJFboLkBctn7djvqGMtfrzbm5m9twl28gGM4wlAAULCwVFn8EJHMKPqGAYkFYGAGx0ExUSFxcXDTddhCqUQSbwGSBN5RLxY7NnsrVYvl1rt3W6nUybzerVaqVSpFAp9Pp3OQKgxsC5NtX4H4EkDMg17gmUETzjif87k1WL4TR6nZ37yGn7MewDVnLTh4B+KVJ+huyWOi0nW3gF6TeP5+l/60TdJK3k="),
    (1093, "KLUv/WAACFUFACIKHCCgORIevtd+ag1gCsBsndv4Ncd+Rj3KJ2wKOjaJADlJ+s3m86FSr9ftVlBwcDAw8D5AQEMDolbLZB4eEhOz2enUasViTkdR8fHR0RESUlJycuI6RLVaWEhI+L6MjGjUdaVSKHRx8Y2NyuUyMlJJSRkUIJCWRVsNyKACLgelmhbaLHSMzqMMJd3pQCj/dQR7uh3COi7Eog9HQz1qbWxaEhaKxupeizqF"),
    (1103, "KLUv/WAACK0EAEKHFiGguaAANB6o/bQVV4EEY+dMsnoQzaUXgfxi1IRy0b6K4AOAAOGAMKx4haM3uPEEPwhlUrFcHr9IW61mLBKS5thqtVTq69XeG4u12SwUOp1KpdHo8+l0NptMZi+oIaQusWV/A+AHUcaSsEho8f9S6LIGSBz0ofLG7Tcul+Hc4NmGxHLVJOACB9EA9vuNSqSTahgC"),
    (1113, "KLUv/WAACAUEADKFERvAGQkPr0m52HC+++lM8QDKe8lcVJdBFgiXiR6qGgIDgsB1LCsW6yoYgOOx2WQynU4oNBoZkwmR+L5tq1SQyHKZPp+pVBoaoFBekGqvOZDNNAcYQYXLLepAIMAAgAz6vEGfV6iALgCX3CSqrK05VD1TOmoSklAIau20qEYF"),
    (1123, "KLUv/WAACBUFAFKGFh1QVSMAxxem1+pCxOrYAzdjh8aOAsJQORmc6gWZfIs9wSUYjcWoilMRr/QdBs3gHp1gLpkNRyLQSCEdWFkICwAYZR+WXVel2c7S0uv19PT7nec4Hh0NDd1uB0Soceir9T8AwEsDcg2OoAmaoImZ+B9kW4sB+G1gAE+ZRpsIviHuYw6qcKR1KfDQoYv+2Cv9Y99hv8lWtVCgQkWTSZpiAg=="),
    (1133, "KLUv/WAACNUDAGQDAH+AdwGAcAAAAGkFBwkFbDk7PRFACn15dHFyWAAEHRQMI0FAAQAkQD0AKgAtODEnGw0FAgACO6hgOgNwjQQCwYYSUkihxP87YVUbyEAFLgeNYrXYs2jd6tDzA/YKuK6QHm2R1ZR9e7ibIf1KC7bRbmxcCeTmln+9"),
    (1143, "KLUv/WAACC0EANJEEhxgqSMAcLqC4HxWNWBYQNbdi0RfceueYUoPFPYBhZEwzdJUSUX0UIkwKBwQkQIWytcC+0zrCHZdDZv4/Y7H4fA8d7vZ7PVarQ40qMHs6f4dsA1xhhKWcMKL/3dClzVIxIssSODVYdiSBepYM4gG87FanlHRIjJ4qY+scbhSiTOpPjk="),
    (1153, "KLUv/WAACAUDADQCAH+Ad4BwaABobDk7PWlAfXl0cXJYHkAkPSo5LTgxJxsNAA0rqJB6DHCZJAExBkdYYiii+P8hZOoYQYHLLU/ErnGZXOkx9JYRVipkjajSeypaipE5ioOVQdy1LRT7AQ=="),
    (1163, "KLUv/WAACG0EALQEAP/WmpOMhX16+/+KARH+/4Ae/wB3Lfbx7PT/AG0mjYiF3f8AZIDsXAUMFx0bUID3yMTX6Ll+gP3/ALaAhP+rgI3/po+escnl9vz/TqhA+sBLA7INDwmaEZpw4l+is1oM9xt8XYwUCK2Jf+qgoaxg8RGNSu6H/PiKdDA2JT3IXdqRTC8tY5G1yGg/BQ=="),
    (1173, "KLUv/WAACL0DADQDAP8BEf3/Hv8t9vHs9CaOiYXcgOsFDBcdG0/3xNfnuX6A/f+3gIT/q42mj56xyeX2/AD8PKhwOgBwj4QCwcYjEs2EE//fBM4NyEAFLgcRqvTmL4pmKI1gGkZ4URp6iqigRXIPu0WQHMFhbRJTBiJTdhRL6v8B"),
    (1183, "KLUv/WAACG0DAJQDAP/WmZOMhH15/4oBEf+AHv93Lv9tJ46Ihf9kLYD/XAUMFx0bUID/woD/toCE/6uAjf+mj52xyeX/PahAPNANscYz4Ugklf9vQpc1R1RSjlQn8gdN7+GZFC0hvRWkLYO0ZZB2cqG2y0Km/h8="),
    (1193, "KLUv/WAACA0DAFQCAP8BEf8eAB4uAC4njoiFLYAFDBcdG1DCgLaEq42mj52xyeUA5SqokDgDcJkkAUGGJXEmpPh/CZk6GEGByy0jRKrBGqrEGcTl7IJ3k2CBRnqr2IqR6GiUiIoPLpb+/wM="),
    (1203, "KLUv/WAACFUEAGQFAP/rzMnGwr69/f/FgIj+/7+Ajv8Au4CW+vj2+v+2gJPGxMLu/7KAlr8A9f+ugoaLjo2nvwD7/+Ti6/Pcvr8A/v/bvwDC/9W/AMb/0sfO2OTy/wD6/f9OqBDwDuAHwg1LgiZMiv/37Gox943nNxHC1OZCc6wYnARKsg5egpWZc5qKYeMuIDt8GQ=="),
    (1213, "KLUv/WAACKUDAIQDAP+AiP7/gI7/gJb6+Pb6k8bEwu2/9YKGi46Np7/74uvz3L6//v/bv8H/1b/G/9PHztjk8vr9AP07qEA6AKBJQgHBxjMhhRT/7wTODchABS4HMdTinsZHqmDKwX+jDSJRpVLYw0YkOEeUmyQDDIWBJfX/"),
    (1223, "KLUv/WAACI0DACQEAP/qzMnFwr68/8SAiP+/gI//u4CX/7aAk8bEwv+xgJa/AP+ugoaLjo2nvwD/4b//278Awv8A1b8Axv/Sx87Y5PL/PKgQ8A7gB7HGTjgxl/93Qpc1R5TUeXmgM7lPvkMiLzcmBntAAtAgdkxk6t8B"),
    (1233, "KLUv/WAACAUDAEQCAP+AiP+Aj5cAl5PGxMKWv4KGi46Np+G/28LVxtLHztjk8gDyKqiQOAOAjyQBQYYdcSQ68f9DyNQBGEGByy0zY6rBFFSM442i2ob1H2DBaDRU33q9OcqG+MItS+n/AQ=="),
    (1243, "KLUv/WAACI0IAFbQMS9gBwYJ+y76dfX8DrAaIYnLGMsH+4Y59dR05pRMSp5I3ppm+bukQJQeJqellIznAR8AJQAmAFGqVbe399PWtm69frl2Kazwfp49GTMOH0qXQIMiRwYYzJ/PJtMMXAGPwNXpk0KxwXCl8oIAVc/RQeyYZAllysIL2xtqLY0bkCGPRgjcyAMX9QZMABuWcAJrVpataTu3AnfyTA08ABukTgWzbIfjxWIE4scjk9lsOJxQSKOZRDqRuFycWyS60yngZisX4UDnxDIfIPCaVDppogobaoDb7aGto+2n3I5A/dhOlCsQXrikiABsLJkxDFLiRBYvsV+OCMkQPEB5jlRByQghJFTD8Qg6SPi4ApYaIQ=="),
    (1253, "KLUv/WAACH0HALKOKitwZ5AA7DEc1pJAWEVFpRQGIp/wacH4a/8j5s9grIqCJ/EMDTiJk1NoNPV7r2sMu9FYofjxeLns3JmMRjOHg8F8Pi8WlYpzdzpn2YF7kVyAhGyEMsWxAzJkj0fBFYhwQ6/gQurU6lXp0nWtaTs3gxt5oAgv4INokcXyZjMItINL8AySGIwTiSeTGwaOHhZCtUqypHVrewsdGj26vb2ftta0CTXq9Ik16/0GHCDwdko6aaqCKpo3sZaO5h/JmCAUh0FEuYHwwyWFCGJjlRmHQUockSUS/3BASZYgBeVwpAJKxhBColocT1CGUuUK"),
    (1263, "KLUv/WAACHUIAHZQMS1gKRgk/T9k16XveY/sH57QE+/2i9HwJ1/2lR7syAdHwZ5pI+blhmWaatgJ/B4fACUAJQA30qSoUe8nWtS0SbUqdcq16/02by5eGDZkZ507kCEDFssczpo2BLfAO3CBtpZIXCg8mfxAQAWvUQJrVuSIZMnr1+nTNimMGY8fg0AnFzLB3Z6BqNWr1q3SJQx723ZuB+6Ap03wAowwehQx7EZjheLDYYfjcsmyMxmPB4M5FBqBqFSc+/NZo0HgYgxcAA00CVAGHyAAWSsHaaIKCzWjXVZZg+JfGR9H+DhIlDsQXrgkiEBsLJk5DELiiSxQYr8cEZIleER5jtRCyThCCKiW4xF0kPBhBSxVQg=="),
    (1273, "KLUv/WAACIUHALLOKixwqZAA7GP6ndcCoIuL68IocogIUQPz52t/Bn+EyiEMfBSCPRQfVFUW8mT8Pa9rDPvxmME4EonB7BwItEYzh5PJfD43GhaLc3c6Z1mCezW4AA7ZgsoVyBDJkj0ekytQ4W7v4Em1ijWLNOm63rad+8EleFqFF1BCtOhyebNZ045wDR5CBofjxWIKZYiBCw87sXo1eUIxhWnT9jZ69PTp/UKHli6lTqFGtW693xwgAHcrB2mqgiq0F1bSoeSXMiaG4jGQKPcQXrgkEEFsrDLjMEiJEVlO4h8OKMkSpKAcjhRAyThCCKiG4wnKUGpdAQ=="),
    (1283, "KLUv/WAACMUHAGYQLSIQCTsSrxdyKAaItNJcaUAg7AiUWX+6DQtY1oY/TDFFdewBHgAjACUAM5s3s7P3w8Z69oAGff6QJr1f5crDh+mp3a6vxo0BEskWyxh2ATfyLDnvBBR1oXBVTcDg5ikeEC1y7KiuSpeys8xDECMYM2IwAtwGAjfzDmahQ6NHnTsEwhi2cw9wH68F8Aoa0KwJE4kp6ml6sbCsnWvtyeS6LGtrrW0wRCLOfbmkUJyb4yoCUD4gARwg0LRUOjhZ1RURHAxuhLYfuSmRC8ODGjBUkUMMs9LBgAmJIzIx0lB/0f2NEY24XBglY4SQUQ3HI+gg8NEKWFqE"),
    (1293, "KLUv/WAACAUHALINJSAga0cCk7gJ20H5YDnaAvdc8vOkll2LQNKdQDDgIhW2+RuNROLHwznLulLZYqFQLGuFYpoulxS1cxrXUUCNSJYwZkCGjMEYuAEM7vUGZp8/oUObN4fDre3cB27kWQkeQIXMmcnkqrq1E9zpVTXvhsViBGJJGkEg9hwXQIOkpdGj7Oz6wsZmZ+/XbjlzPHs6d0SL3m8fIPBWSzUGOIk6pjZUEgJzYzyHkhhKflJGBVGcABHlItQLwLCKjGFsScJhkCSWyOTkfAirJEuQgnI4UkHJGEJIVIvjCcpQqlwB"),
    (1303, "KLUv/WAACF0HAPLPKSEQS0sChQOsDQQCY4IkuIqe4WWhcXqsFWqZPDk4JRLZaj4p6mlakq6qyWTnrutKxbIolK/ruk4kIhHntqwtFufuuBSC5QBkyOJFdaXRaC7jwc1eQU20aHvz7MmynTvBFXhYgweQYfNGIhmDGcNecAkeZmeaRiB+PFYIePCoDdtb44Zjh8MO2lp2xplTW3s/bOznT+gQaNDo0ftdvlSskJaur8wZxowBHCAQWSodOKmqayA4GNwWbT/llqIcLgdhwSVDBNho2WDAWt5Elisx+RcxL48ox5EKKBlHCAHVcjyKDhI+roClRQg="),
    (1313, "KLUv/WAACL0GANLNJCAg6xoUCQYYHbBgpTiy6tYPfm6s3al8gYbzIBiht8WB+KNoCDqRWJJGIt9V1ZPJFCWRVNUKxeNxN0U9TZgbJUwJHDsWL6SlSgW7AQ/3agaxzp3sLHPmur5b4Q4060ED2GDZAoFMoWxZM9yCRomBoBGIG40XBCK0qEN2xpjx+YONXV+XL7GxdrO2atZw5mzeePa02x0gIDesHDhVVRnaCyvpUPJLxjQoDgOiXAgLLhkiEdBiJTEMQ8ubyLIS/3JAS0aQinIcKYqScYSQUA3HU5ShVLgC"),
    (1323, "KLUv/WAACEUHAJIOJyKQjwbPhtCWo60MfnAz6RH+1N2abij/OiFBYeeKRyu79e8Ds1lExMJCQcHERElJLpeSUlmp1bqTk83NwQEkJJfLzLS0dEVFSUkfHw8PFRU1NaamsTFWVlfX0VE2u912u6goUFBkJCZmZ+fqarsREgICOjqmplpbGRmNjbAwr/f5CQ31el9Pz9JSVdXT09fX7/fy0tAQyMmp1S4uBh8g8LKU6mhSsSRQuimMBERSrMlHcRNgRBgTMt/aSEFku6wVspmCJ6Xq7GpJ9ePsilQdW0DNY1jRMTaPAkroNDU6ClCW7rcUsAE="),
    (1333, "KLUv/WAACHUFAFJHGiWQKwgMMwIUJ0RHM8eGsCCzBLRPSRuE6m/OSp3gbLJ56VGCdH4PrjAAGG5Ujwf5CTp+fIFfVCPlI2NmoyAcvoKcUUEhjbtgpxiGxPKpQEp4uraGEPU8n5rq1tbn2aenr6+zs7Gxt7d7D0ioUcyX3C/AC2INmTAmiOL/P7RrMTQPIsi8gnGI9ydQTxwBJyywuvgOTvgFp9F5e8o8QqsQlKSqE2GgDqWc0YOKAg=="),
    (1343, "KLUv/WAACFUHALIOKCWAcTQAO6Whx/MBmNsZJYT2DqtsI9xoQyghK17KAr5TD5JBsO8BsVhExMJCQcHEhKQkl0tJqdVWVrJZd3JSq21uDg4gIblcZqalpRsaOjr6+Hh4qKioqfF6Awasrra2ioqw2O222z09fX4iIzExqqrODiFhYKCjIyqKlZWR0dj4+vJ6nh5Q0NLSd7slJU1NNTV1df1+Ly8NDQA5ObPZxcUeIACzgsIxaF6xKhr0kIv4ZaI81ow1Mh/aSEdkcFkpZDMET0t1sxMte1s7Ps6DSPWxJWoew4aO8XkUUUKnqdBRjLJ2v6WADQ=="),
    (1353, "KLUv/WAACF0FAFJHGiWQKwgMMwIUJ7zNBJiBX6kHJAck9BujqRyfjXfLziabt9n4G/g9zUAIHHZIEBeZko9350XwDOmsvOTUcBYFxFsyjgoKbdrLTjONCebTAUDh6dhYQtTj8eGwT09fXfX3m5r6+traOju790ioUcyX3C/gDWINmTAmiOL/P7RrMTQPUQwuCK8LUkNHwIVFVpeOwYm/4TQNXk85jNAqgiap6kQGqEMpZ/RQog=="),
    (1363, "KLUv/WAACJUGABKNIRpAWRJ/k2ZuepCKcc+2uCRzbXcLPYzYJ43kAwkJ27ZaLSw0Nlz38XG9XkfHycnAwOLijYyEhLyYmJqaioqDg4aGkhJOztOTqCgpaWaGSr2vp8fSwshotbpuaKhtAQGfn9FRRERioqkJi1VWLi+xWJaScnMTFLSzs7Q0m7VaBQVV171eDw8DISDwlqsFcKJaCg0J2IHR0DhWzIhPWAljoaFYJ0BkcFlRSM0seDkZ/9aYB1Gp+t9oF8bDCNQ8hhE6RudRooSdpqKjFMrifksdGw=="),
    (1373, "KLUv/WAACBUFADKHFx1QdRAAphPHZfuWQRw1Juw+nyDJ3ZgyFr5gcxFJPQQWKLwCHeTegYsfI4JH4OMZ46RyGBgegpZONRvK8/BSSaIBZcoADdOtrcbpeX501KWlz7O/39PT1dXU1NfXvQdGqFHMl9wvwAtCDZUwKIji/z+0azE4O3dE9TCFAd7cUDkN6r4CZC5eWRysUWvCtDB1HoEqkpykVSIMVFGqH6WpKA=="),
    (1383, "KLUv/WAACH0GAGKNIRpQWRJ/YfnUfoJ5YP/LlZkUedvbsPC3UiHiAwsLp1Op1NBApVjW0WG1XCpVUlJQwMhwISEfH25l5eXl4iIh4eFhZOR9R0eenqCglhZAwLZ1XU3N5KSxsVpl2c7OdBoY2Nx8fiYmFBVFRe9rGyXl+65ti4nJyZmZGRp6vVargwMpy1qtiIgBICAQdytjcLJaGo0KmMBoaBQrDsQvbISxoIFYp0FkuawLsZmCJ1I1u+JS9b9oE8bDCNQ8hgF0jM6jgBI7TUVHKZTF/ZZeNg=="),
    (1393, "KLUv/WAACP0EADLHFhxQdRAAphPHZfuWM5gvRPBoFNizuoSz8AWbC9J6hSUwfEPncb6B7UfI4BPo+MUooSAIh39gborJTACHlUYUjOfSFWCWTk0xTc/z7+vQ0OfZ7zs6enpaWrq6uvdGqFHMl9wvwAtCDZUwKIji/z+0azE4O3dE9TCFAd7cUDkN6r4CZC5eWRysUWvCtDB1HoEqkpykVSIMVFGqH6WpKA=="),
    (1403, "KLUv/WAACL0FAAQFAP//35GF+fT/lgAPVkBhggBeAAAAb4H/XgzD0iBFwvz2gwA7hJS2ckyAg/5oHyoAAl8Ai+PxvGRrfwCYj4C594aG/6eAkZmGmgCo5Pj17P5rqKC6AGCZJABCDY4RKiU0SvyaQCRGJNwrB/QytuFiqJYeULrEtfhztPBC+DKwLXaZKctFAIlXXIWTQLpds/O90nrcqZCvyyQuxzme4EFgKieoKH9McmrgaM+oXGU3HA8dLOfhTg=="),
    (1413, "KLUv/WAACIUFAKQEAP//AAAAAA8ADwBWAFYAQGGCXm+BXgzDIEXC/PY6hJS2ckyAg/5oHyoAAl8Ai+PxvGRrfwCYj4C594aG/6eAkZmGmgCo5Pn17P5eqNC6/QAgmyQGEg1DQoQEUfhPCBRSjOpyBDGu+YNJ85FIWu7h0l6x4k+zAN6CrIyB8qEY24J1XZyLvOBYvnsFu34UYcHtBxRMVGumSKs+VoTxjyyhPKEukJB6VByHZbBXSz4B"),
    (1423, "KLUv/WAACMUFAAQFAP//35GF+fT/lQAPVj9hgwBeAAAAcIL/XwzD0iBGAPz2hAA7hJS2c0yAg/5pHyoAAl8Ai+PxvGRrfwCXj4C5+IaG/6eAkZmGmgCo5Pj17P5rqKD4AGCZJABCDY4RKiU0SvyaQCRGJNwrB/QytuFiqJYeQrUJsPxnhLjFMEVgWZgiQ5qPHMnXOAqQoOxes/LdYm0dqZFPnyA99+QcTlhAcSoXqCl/RnHrICHvqLzKaBjeOljuw70="),
    (1433, "KLUv/WAACJ0FAJQEAP//AAAAAA8ADwBWAFYAP2GDXnCCXwzDIEYA/PY7hJS2c0yAg/5pHyoAAl8Ai+PxvGRrfwCXj4C5+IaGp4CRmYaaAKjk+PXs/l6o0Pj6ARAdSQAiDUNChART+BUBIUoogUiguhzMMKYRR62GjGrKTFE3xbExhGnHTEn5jKLFxByDPWpRq7Fe2ugxaIAFhBKr77ZpENPCgEWYmsTqI06+hiP9sJ0UVzJoPorOisJZiIWv"),
    (1443, "KLUv/WAACI0FAJQEAP//78jC/Pn/yoCHqp+wwYCut8D/roXh6JCiAP36ncHK2rmmv8G0j5UAga8AxfH43rG1v8vHv9z7w8P/07/IzMLMANTy/Pr1/2aosPxQmSQAEg0WEiokJEz8ikBMjEi4uhz8Mb7tYlRDgrYiKZxIbTtIMC3hDVgrYQdmaA7XWr6aSCSIq991P9AJZUjYfxUxKCSrAFV4rCEJGBFHLmxDVGtvIe5H7M1DWhhAdhA/FA=="),
    (1453, "KLUv/WAACCUFAAQEAP//gIeqn7DAgK63wK6F4ZCiAP36ncHK2rmlv8G0j5UAga8AxfH43rG1v8vHv9z7w8P/07/IzMLMANTy/Pr2/16owPwwmSQGIg0KEiIkJFD4TwgTSszqcswwvsnCU0sAr+DSiSuGPgQJUNbUay5YIIFJerTKyqAA5Ib4+n1UkVEIGODovI4IouVqhUbrY1Lg8CPLAxa4UjR7jKKzgmE2St8W"),
    (1463, "KLUv/WAACJUFAIQEAP//78jC/Pn/yoCHqp+wwYCvuMH/r4Xh6JCiAP76ncHK2rmmv8G0j5UAga8AxfH43rG1v8vHv9z7w8P/07/IzMLMAPL8+vX/ZqiwPGCZJAAiDRYSKiQkTPxKIBQjErIuBxLW70wcUjBRz/W9jv5MLDgMiqGXM+VsSkMMEfvaWVWe9hM/2K3fWcXQRWpQ038RdclmIXhTgoQJFDjRjVxIGCsUGCK3Rj9l2jWbRiypORo="),
    (1473, "KLUv/WAACCUFAAQEAP//gIeqn7DBgK+4wa+F4ZCiAP76ncHK2rmmv8G0j5UAga8AxfH43rG1v8vHv9z7w8P/07/IzMLMANPy/Pr1/16owPwwmSQGIg0KEiIkJFD4TwgTSszqcswwvsnCU0sAr+DSiSuGPgQJUNbUay5YIIFJerTKyqAA5Ib4+n1UkVEIGODovI4IouVqhUbrY1Lg8CPLAxa4UjR7jKKzgmE2St8W"),
]
