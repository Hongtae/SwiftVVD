import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextPathClipLineTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    @MainActor
    func testCompletePathClipLineOutput() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            let compressed = try XCTUnwrap(Data(base64Encoded: pathClipLineReferences,
                                                options: .ignoreUnknownCharacters))
            let output = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed),
                                             output: output, algorithm: .zstd) else {
                XCTFail("Invalid path clip line references")
                return
            }
            let references = Array(try XCTUnwrap(output.property(
                forKey: .dataWrittenToMemoryStreamKey) as? Data))
            XCTAssertEqual(references.count, 2_949_120)
            let resources = SceneResources()
            let bundleURL = Bundle.module.bundleURL.deletingLastPathComponent()
                .appendingPathComponent(Bundle.module.bundleURL.lastPathComponent
                    .replacingOccurrences(of: "VUITests", with: "VUI"))
            let bundle = try XCTUnwrap(Bundle(url: bundleURL))
            let functions = try ["custom_shading_output_range", "custom_line_position"].map {
                name -> VUI.ShaderFunction in
                let url = try XCTUnwrap(bundle.url(forResource: name + ".frag",
                                                  withExtension: "spv", subdirectory: "SPIRV"))
                return ShaderFunction(library: ShaderLibrary(url: url), name: name)
            }
            var offset = 0
            for scene in 0..<512 {
                let program = scene / 256
                let density = CGFloat((scene / 128) % 2 + 1)
                let cap: CGLineCap = (scene / 64) % 2 == 0 ? .butt : .round
                let width: CGFloat = (scene / 32) % 2 == 0 ? 0.25 : 6
                let copy = (scene / 16) % 2 == 1
                let kind = (scene / 4) % 4
                let inverse = scene / 2 % 2 == 1
                let antialiased = scene % 2 == 1
                var shader = VUI.Shader(function: functions[program],
                                        arguments: [.float4(0.75, 0.125, 0.375, 1)])
                shader.dithersColor = false
                let count = Int(24 * density) * Int(24 * density) * 4
                let reference = Array(references[offset..<offset + count])
                var immediate: [UInt8]?
                for recorded in [false, true] {
                    let actual = try render(density: density, recorded: recorded,
                        device: device, resources: resources) { context in
                        context.fill(Path(CGRect(x: 0, y: 0, width: 24, height: 24)),
                                     with: .color(.blue), style: .init(antialiased: false))
                        context.clip(to: lineClipPath(kind),
                            style: .init(eoFill: kind == 3, antialiased: antialiased),
                            options: inverse ? .inverse : [])
                        if copy { context.blendMode = .copy }
                        var line = Path()
                        line.move(to: CGPoint(x: 6, y: 12))
                        line.addLine(to: CGPoint(x: 18, y: 12))
                        context.stroke(line, with: .shader(shader),
                                       style: StrokeStyle(lineWidth: width, lineCap: cap))
                    }
                    if let directory = ProcessInfo.processInfo.environment["VUI_PATH_CLIP_LINE_CAPTURE_DIRECTORY"] {
                        let folder = URL(fileURLWithPath: directory)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        try Data(actual).write(to: folder.appendingPathComponent("\(scene)-\(recorded).rgba"))
                    }
                    XCTAssertEqual(actual.count, count)
                    let maximum = zip(actual, reference).map { abs(Int($0) - Int($1)) }.max()!
                    XCTAssertLessThanOrEqual(maximum, 2,
                        "path clip line \(scene), kind \(kind), inverse \(inverse), AA \(antialiased), recorded \(recorded), max \(maximum)")
                    if recorded {
                        XCTAssertEqual(actual, immediate, "path clip line \(scene), replay differs")
                    } else { immediate = actual }
                }
                offset += count
            }
            XCTAssertEqual(offset, references.count)
        }
    }

    private func render(density: CGFloat, recorded: Bool,
                        device: GraphicsDeviceContext, resources: SceneResources,
                        draw: (inout GraphicsContext) -> Void) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = CGSize(width: 24, height: 24)
        let resolution = CGSize(width: 24 * density, height: 24 * density)
        var context = try XCTUnwrap(GraphicsContext(
            sceneResources: resources, environment: .init(),
            viewport: CGRect(origin: .zero, size: resolution), contentOffset: .zero,
            contentScaleFactor: density, resolution: resolution, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            draw(&recorder)
            recorder.recording!.moveContents().draw(in: context)
        } else { draw(&context) }
        context.finish()
        let done = expectation(description: "path clip line readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        return try readGraphicsRGBA8(context.backdrop, device: device)
    }

}

private func lineClipPath(_ kind: Int) -> Path {
    var path = Path()
    switch kind {
    case 0:
        path.move(to: CGPoint(x: 7.25, y: 3.5))
        path.addLine(to: CGPoint(x: 19.5, y: 17.75))
        path.addLine(to: CGPoint(x: 4.5, y: 19.25))
        path.closeSubpath()
    case 1:
        path.move(to: CGPoint(x: 8.25, y: 2.5))
        path.addLine(to: CGPoint(x: 18.5, y: 5.25))
        path.addLine(to: CGPoint(x: 15.25, y: 21.5))
        path.addLine(to: CGPoint(x: 5.75, y: 18.25))
        path.closeSubpath()
    case 2:
        path.move(to: CGPoint(x: 7.25, y: 3.5))
        path.addCurve(to: CGPoint(x: 18.5, y: 17.75),
                      control1: CGPoint(x: 20, y: 3), control2: CGPoint(x: 4, y: 21))
        path.addCurve(to: CGPoint(x: 7.25, y: 3.5),
                      control1: CGPoint(x: 1, y: 20), control2: CGPoint(x: 15, y: 0))
        path.closeSubpath()
    default:
        path.addRect(CGRect(x: 4.25, y: 2.75, width: 15.5, height: 18.5))
        path.addRect(CGRect(x: 9.25, y: 7.5, width: 5.5, height: 9.25))
    }
    return path
}

private let pathClipLineReferences = """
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
QqL/NEKh/zZCoP84QaD/OkGf/z1An/8/QJ7/QT+d/0M/nf9FPpz/SD6c/0o9mzJDoTueRptNPZqgOUGfnUQ/nEs+mk89mTeeQj+b
mf9QPZn/UjyYoP81n53/QECcST6amFU8lzOeQZv/R5n/Tlc8lp+d/z6cmkyYUz2XWDyW/1o7lZ48m/9FmT6Y/1GWn/81QzpCnZxD
mko/mJdWlf9bO5X/XTuUnv84QUCbQJlPljyUYDuTNp2cmkiYl1Q9lf9Zk2M6kjRDnj9Bm/9BQUZAmU0+lpT/XGFmOpEZZdAiWb9L
Ppz/FXTkK02vSkGf/w577qJIRqX/CIH2Q0yt/wOF+ztUuDFexiZp1Fw8lv8bcuFbP5n/EnrsV0OfUUqn/wSFTD2a/088mv9RPJn/
VDyY/1Y7mP9ZO5f/WzqX/146lv9gOZX/YzmV/2U4lP9oOJNPPZmWlP9mUjyYVzuXXJX/YZOWlP9kOZP/aVo7lf9fOpOSlGddYjqT
kv9qlP9gZTlgOpM6kv9oY5H/a2aQaDoZZtEvWsEQcuEBhv3/OlC0BYP5/0RJqYf+Cn7y/01DoRJ46f9UPpocb93/WTwpZc83Wr8C
h/3/RVCx/4DaoBFR410AoX8A0QYQQoUQYGobOipfatxRX4ciHaXUnWEwQDhFfts/y0DlaKYYIKjYtF51620PdkOEVRbU4TIYFrTh
OjAsKMMyuFooUpAzVSkiO0xbUTTFvdVDl5rYNtMqB21hXlk1dKqTG8NCECaVjIeJeUmk+Mkdnr8/0LT6nZ9uHYp0lDqUfJSR0fXM
cdLXUaVLqZMJKY20IYVmWVIxz5c66QBhlqdZn/owqfPZNJEVcfhZlS5Wj+9Zu2CcS6scviT+dRLdi+rgwQ7HU8JrqkZTuM83CEhf
Pr6CIbkDObkogNiS39a4uDGA+l5xfvCxTxebuwo0LpyQdlOyuNhB39K3o4Uh5FbwnZfDQ7wjRan3Rxz1ATQs1TEslA6gKUGg5WMA
nzeYuXC+DJ/0xgACUffwZQNImtSBj6YmCE5QLgZAhscBrJBfQGT9ANoEK0Mfk+IAVpLPJ1XrB9DoUkeeJQAygI3QJo5HaPjUBiA0
adskY/45TR2ASPSn6aGKGDxABEG6GIDwUw/qYehxplJvjlo6BiD5+9AD2NcCT9/atJ8w9Qwj6zEDkFKdyDwgVyUHEAj9s+kA5DyN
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
bisfAEi0Z4Wuw3EG6G5X+80LnNAzMh7almW5WUZTFwcAYpgRSmgZhxgN0H2S/UvEjtBlHRap4LEj1Azbhu4zQHeUrm4DI8zm/h8O
hQHMv1CqZho9RCcTmxaCQ3X4bCzXmUbhIap9BzDPAxw0LfsRMl4Zh0Y0ABDV8PQFVTk7HMoGeC8gPIENHTm3/Zn7hz7n9ya7Llc0
kwGiJhX7ANG0LToJXZSuoLPpJNBvT5eh27eJf1XysF9XqT3idgNoRDYnW3yJ9acGAHIVMQ6Q2nFnANnp0tb/XuQsAAQqABFt2i5n
0xVm0TpfyDpfx8piytA7O2DHEW3ZMGfRAYf+Aof+Bn3wOl/HFWbQO1/HO2DHEW3ZMGfRh/4xDDmXMQw5mDENOZgxDTmZMg46mgKD
9/sKbtbpElmz1xtDkcUkLm60LBhMogR+7/cMac3lEVu22TARPpwqCjaRLAo3ki4KN5MwCjiUagxBrW0MQa5wDEKvcgxCsCgKNpEq
CjeSLAo3ky4KN5QwCjiVawxBrm0MQa9wDEKwcwxCsXYMQ7ImCjaQCziUMAtuDEKvcA1CsHMNQrF2DUOyeQ1Dsws2kSgLN5IqCzeT
LAs3lC4LOJUwC2sNQa9uDUKwcQ1CsXMNQ7J2DUOzeQ1DtDhsDUJ0DUOydw43kigLN5MqCzeULAs4lS4MOJYxDGwOQrBvDkKxcQ5D
snQOQ7N3DkO0eg5EtScMN5IpDDeTKww4lC0MOJUvDHKTKQw3lCsMOJUtDDiWLww4l20OQrFvDkOycg5Ds3UPQ7R4D0S1ejgNOW0P
QrFwD0Oycg97DTeUKQ04lSsNOJYtDTiXLw1tD0OycA9Ds3MPQ7R1D0S1eA9EtnsQRLc5bg9DsnAQQ7NzEEO0dhBEtXkQRLYrDTiX
LQ05mC8OOZluEEOzcRBDtHMQRLV2AYT5/BRPpM0nHFOiLw08l2gPRq9eHVy6M1Cp2wZ03+0iIl2nXSRnwBN04fMgI12mXyRnwRFP
pM0uEECaN1Cq3SEdU6EmJWGsaB9evyUOPJQeO4S+dxFItiYPPJUWUafRdxFItyEdU6INZ8njaSBfwBJQpM4FfOz1OFGq3gGF+fwh
JF6pKxdJoGEnaMQHdN/uIyVfqi0NOZcjLGtfJ2jDFHXh8wGF+vwVUKXQF0yezWsTSLRhIV6+NFGq3SkfVacwET6cgYCosQ7QISkg
AAEwAIHGQEAQAAQDhYAGEoAAAAEHQAhIgCAj8AgCigAAEAKEACAAGAYAGIoioS6thOAARXLKNnc9AJCsHIAwqgcAAkdqAGLEPQCQ
XjAGICqaAwBJ0jUAQfkcAMgUrgGIzecAQKZwDUBsPgcAMoVrAGLzOQCQKVwDEJvPAYDMHCA579i0btUDABGXbbNN5Br0h8Jpd5C+
DA/UhlKDsoE1gN1Jw6Z3q7PXsmvZ6ooHIDbVYiZOF7sIvNXnY8UA+QwAhIIr35bnS7vsjIRu0l8Dobwy2goI0iVrY0AwHwY9NaDA
bpOEaXf7OCiUBqsHAILADZByK4sS0AMASdsDpERS9xigBwCSwh0gHbXXsoi8HgCIOGCtM/7EZVquAvDycAAOBtbUYS8T5R2gO8fO
jhzQHLGVw/kDALlNLd/6DnkAvL5BAfkHVM2H5xCGq72jQ4yTMD6AeRIz+3Iwa9KzTH7o/gBAbMpsyYZj+ADvWdjtyEGo2J9CupHN
h/kkrHSphLmmeesmBb8YIH0CSg+Q5GpbuRtzWzkbc7ZyG/N7q+Eeks8hzEHKRZhD5/HSUTuArOYAQCQPHNL9D0CsHQBIKiZDP/AA
BIIDAKnikIB5AGL1AEBSYRp6dQCiHfwAQEZL2QBEOzYDAKkmJgMQmL0BgATL6ABEFfAAQCZySBQ9APF7ACCJ9JANoAMQQtwDAMkI
5rmA6QCEE/XVbd8BZDsGACJBHP1WaFWuIBlD5UeZLSh7AFlhZgXMEGRe4OwBs6sYADGz6j57sRoAiBSdAWQY+x4g7x4ACFZX4OGa
pT0X1kNKadS2BkjxDBWsBgAyereGwgAZl9Dqqlxb2iITA6T3S/iioaH+XKngYb1qHW6sdw0ARH1mgJQRDyxgejUAENQygOylT3Ln
D1rK6Vd0JuwAPSOFbsIc0FNU6EzMAb6EDMzlNWCulwG7vAzM5TVguAYAgu8Almna9/Z2elu6KYKnB5oQPkHA3EATwh8YWFtoQY42
D8UT5Q4AVAUAAYb8/gKG/P4RVa7TLlaz3xVJm8k6SqHYStQ6S6HZypzKO0uh2jtMEVav1TBXtOEBhvz+AgZ03+0VSjpLodkVSpvK
FUqcO0uh2jtModoRVq8wV7ThgOaowIEBAccAUEKSGA0SIAEEBxCBROAROATfICRCEwAUgrJJncEAoR1AgjEAkIkd32s9ABHFAEAm
yfN6dwcgUh4AyBQ63B0dgIhhACDze4fbOwCpnw4ApBATHoBwvX0AIGQ03MsBCOpPBwBCluFOdQAivAGAzHwNd3QAQp8eAAj58Hbu
ACTSHgBILdg5jDsAga6s+XcACccAQKZxeDChpVyEnGBGMGMgE56LmBPMCOYMZMIzFwOQwxgASF1KJdE2TIwyFv6pAYCorAcQzQpY
DQBEfTtATOWHZNfwgwwzuwYAolo4QNywpqSJw/CoAYCkvA4QJvFe0hwNS5AHCJfxKhdAHUxxMszsGgAIi5c9go7ZAWJUOgy9NQAQ
6uMA0oJWKzVdAiKTPCKSkX4Cick9gch2o1v3ETtUMb/HAxIXxecfH0iIZE8gIloEH0CypnVrZ7vb3p4QmAqcDZ8OSQ+ZH3gaXC1f
XtmeFDA7JB8kP2QqOBW+uqRepL5kqbhUvnrPw1n32Q8=
"""
