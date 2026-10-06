import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextBlurInputLimitsTests: XCTestCase {
    func testOpacityIsAppliedOnceAfterBlur() throws {
        try checkScenes(Array(0..<20))
    }

    func testLargeSourceUsesBoundedInput() throws {
        try checkScenes(Array(20..<24) + Array(32..<36))
    }

    func testExtremeSourceDoesNotTrap() throws {
        // This is an allocation/trap guard. Extreme-coordinate geometry
        // selection is distinct from the retained complete-image controls.
        try checkScenes(Array(24..<28), comparePixels: false)
    }

    func testOutsideSourceDoesNotAllocateInput() throws {
        try checkScenes(Array(28..<32))
    }

    private func checkScenes(_ scenes: [Int], comparePixels: Bool = true) throws {
        let device = try makeGraphicsTestDeviceContext()
        let limited = TextureLimitDevice(device.device)
        let owner = RBDevice(device: limited)
        defer { withExtendedLifetime(owner) {} }
        let size = CGSize(width: 32, height: 32)
        let capture = ProcessInfo.processInfo.environment[
            "VUI_BLUR_INPUT_LIMITS_CAPTURE_DIRECTORY"
        ].map { URL(fileURLWithPath: $0) }
        if let capture {
            try FileManager.default.createDirectory(at: capture, withIntermediateDirectories: true)
        }
        var retainedDeviceResources: AnyObject?
        for scene in scenes {
            let compressed = try XCTUnwrap(Data(base64Encoded: blurInputLimitsReferences[scene]!))
            let output = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed),
                                             output: output, algorithm: .zstd) else {
                XCTFail("Invalid reference for scene \(scene)")
                return
            }
            let reference = Array(try XCTUnwrap(
                output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            XCTAssertEqual(reference.count, 4096)
            var immediate: [UInt8] = []
            for recorded in [false, true] {
                let queue = try XCTUnwrap(device.renderQueue())
                let commands = RenderPassCountingCommandBuffer(
                    try XCTUnwrap(queue.makeCommandBuffer()))
                commands.deviceOverride = limited
                let frame = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
                limited.requests.removeAll()
                var context = try XCTUnwrap(GraphicsContext(
                    sceneResources: SceneResources(), environment: .init(),
                    viewport: CGRect(origin: .zero, size: size),
                    contentOffset: .zero, contentScaleFactor: 1,
                    resolution: size, commandBuffer: commands,
                    renderFrame: frame))
                retainedDeviceResources = context.deviceResources
                context.clear(with: .clear)
                if recorded {
                    var recorder = context.recordingContext(size: size)
                    blurInputLimitsScene(&recorder, scene: scene)
                    recorder.recording!.moveContents().draw(in: context)
                } else {
                    blurInputLimitsScene(&context, scene: scene)
                }
                context.finish()
                let done = expectation(description: "blur input limits readback")
                commands.addCompletedHandler { _ in done.fulfill() }
                XCTAssertTrue(commands.commit())
                wait(for: [done], timeout: 10)
                XCTAssertTrue(limited.requests.allSatisfy { $0.width <= 56 && $0.height <= 38 },
                    "scene \(scene), recorded \(recorded), requests \(limited.requests)")
                if (20..<28).contains(scene) {
                    XCTAssertTrue(limited.requests.contains(CGSize(width: 56, height: 30)))
                } else if scene >= 32 {
                    XCTAssertTrue(limited.requests.contains(CGSize(width: 44, height: 26)))
                } else if scene >= 28 {
                    XCTAssertTrue(limited.requests.allSatisfy { $0 == size })
                }
                let actual = try readGraphicsRGBA8(context.backdrop, device: device)
                if let capture {
                    try Data(actual).write(to: capture.appendingPathComponent(
                        "vui-\(scene)-\(recorded).rgba"))
                }
                let maximum = zip(actual, reference).map { abs(Int($0) - Int($1)) }.max()!
                if comparePixels {
                    XCTAssertLessThanOrEqual(maximum, 2,
                        "scene \(scene), recorded \(recorded), maximum \(maximum)")
                }
                if recorded { XCTAssertEqual(actual, immediate) }
                else { immediate = actual }
            }
        }
        withExtendedLifetime(retainedDeviceResources) {}
    }

    // Reject excessive requests before the real backend can assert. Successful
    // requests still execute on the real GPU and are checked against full images.
    private final class TextureLimitDevice: GraphicsDevice, @unchecked Sendable {
        let base: GraphicsDevice
        var requests: [CGSize] = []
        var name: String { base.name }
        var features: GraphicsDeviceFeatures { base.features }

        init(_ base: GraphicsDevice) { self.base = base }

        func makeTexture(descriptor: TextureDescriptor) -> Texture? {
            requests.append(CGSize(width: descriptor.width, height: descriptor.height))
            guard descriptor.width <= 256, descriptor.height <= 256 else { return nil }
            return base.makeTexture(descriptor: descriptor)
        }
        func makeTransientRenderTarget(type: TextureType, pixelFormat: PixelFormat,
                                       width: Int, height: Int, depth: Int, sampleCount: Int) -> Texture? {
            requests.append(CGSize(width: width, height: height))
            guard width <= 256, height <= 256 else { return nil }
            return base.makeTransientRenderTarget(type: type, pixelFormat: pixelFormat,
                width: width, height: height, depth: depth, sampleCount: sampleCount)
        }
        func makeCommandQueue(flags: CommandQueueFlags) -> CommandQueue? { base.makeCommandQueue(flags: flags) }
        func makeShaderModule(from shader: VVD.SPIRVModule) -> ShaderModule? { base.makeShaderModule(from: shader) }
        func makeShaderBindingSet(layout: ShaderBindingSetLayout) -> ShaderBindingSet? {
            base.makeShaderBindingSet(layout: layout)
        }
        func makeRenderPipelineState(descriptor: RenderPipelineDescriptor,
                                     reflection: UnsafeMutablePointer<PipelineReflection>?) -> RenderPipelineState? {
            base.makeRenderPipelineState(descriptor: descriptor, reflection: reflection)
        }
        func makeComputePipelineState(descriptor: ComputePipelineDescriptor,
                                      reflection: UnsafeMutablePointer<PipelineReflection>?) -> ComputePipelineState? {
            base.makeComputePipelineState(descriptor: descriptor, reflection: reflection)
        }
        func makeDepthStencilState(descriptor: DepthStencilDescriptor) -> DepthStencilState? {
            base.makeDepthStencilState(descriptor: descriptor)
        }
        func makeBuffer(length: Int, storageMode: StorageMode, cpuCacheMode: CPUCacheMode) -> GPUBuffer? {
            base.makeBuffer(length: length, storageMode: storageMode, cpuCacheMode: cpuCacheMode)
        }
        func makeSamplerState(descriptor: SamplerDescriptor) -> SamplerState? {
            base.makeSamplerState(descriptor: descriptor)
        }
        func makeEvent() -> GPUEvent? { base.makeEvent() }
        func makeSemaphore() -> GPUSemaphore? { base.makeSemaphore() }
    }
}

private func blurInputLimitsScene(_ context: inout GraphicsContext, scene: Int) {
    let plain = FillStyle(antialiased: false)
    let opacities = [1.0, 0.5, 0.25, 0.7]
    let variant = scene / 4
    if variant == 4 {
        context.fill(Path(CGRect(x: 0, y: 0, width: 32, height: 32)),
                     with: .color(.blue), style: plain)
        context.blendMode = .copy
    }
    if variant == 8 {
        context.clip(to: Path(CGRect(x: 8, y: 8, width: 16, height: 16)), style: plain)
    }
    context.opacity = opacities[scene % 4]
    context.addFilter(.blur(radius: variant == 0 || variant == 4 ? 2 : 7))
    let frame: CGRect
    if variant == 5 || variant == 8 {
        frame = CGRect(x: -50000, y: 0, width: 100000, height: 32)
    } else if variant == 6 {
        frame = CGRect(x: -5e24, y: 0, width: 1e25, height: 32)
    } else if variant == 7 {
        frame = CGRect(x: 50000, y: 0, width: 100000, height: 32)
    } else {
        frame = CGRect(x: 0, y: 0, width: 32, height: 32)
    }
    if variant == 2 {
        let image = Image(size: CGSize(width: 8, height: 8)) { drawing in
            drawing.fill(Path(CGRect(x: 0, y: 0, width: 8, height: 8)),
                         with: .color(.white), style: plain)
        }
        context.draw(image, in: frame, style: plain)
    } else if variant == 3 {
        context.drawLayer { layer in
            layer.fill(Path(frame), with: .color(.white), style: plain)
        }
    } else {
        context.fill(Path(frame), with: .color(.white),
                     style: FillStyle(antialiased: variant != 0 && variant != 4))
    }
}

private let blurInputLimitsReferences: [Int: String] = [
    0: "KLUv/WAADxUFADQFXHeJk5eYmZiXk4l3mrK+w8XGxcO+spqyzdzi5OXk4tzNsr7c7PL09fTy7Ny+k5fE4vL5+/z7+fLixJeZxeT0+/3+/fv05MWZxuX1/P7//vz15cZdqFA8kIUERA2yDqXi//9HgzcDffB56INORx9sOvog09EHl448qORAYQbxuQCSsyr5lTddzrEohfEQyTtfeGMkj5TvM+Y1BOn/wg2okA==",
    1: "KLUv/WAAD30EAKIEDxKgwQMsGbEu0+Z2nwsNCK6qegyG069gfWJzyf7rnfMst9Wr3rSBitqTN1IkR5dXzxEsabIguSCGnQ0RgFWoUDyAhwREDRIeIWPi///nrJsBffB56INORx9sOvog09EHl448qOSgMIPxOGJx9iC+ypuqN9EgDDYOsd3xj6KdEwHY18NIkL7/58xQ6UIF",
    2: "KLUv/WAADx0EACQDFx4iJSYlIh4nLTAxMC0nMzc4OTg3My0wNzs9OzcwJSYxOD0+Pz49ODEmMTk9QD89OUA/qHA8UAkBgKgDwUo0Ff+PxH9ybgZ98CT6oEP2wQqxD5JUH1xoaVAoSuOSyGuQ9ZDMj9d335RFKMzZzCXQcrcqoYwlKLm/ZSnR86vm2FIc",
    3: "KLUv/WAAD60EAMLEEBawwQYkuc/I5dCupUBnKbHbKOieZzEDiNWvwHrFqCT7D2t45yyG28ILvWjkNGhX3oHeSbq8msw5TJR4x4hBrBgZAhBXqFA8gIcERA1CHlGp+P//QepmffB56INORx9sOvog09EHl448qOSgMIP4ObFxMrmJNCV/4T3bORwWAbvjPkUbJZKxr5JVIHT/v5ITNggV",
    4: "KLUv/WAAD1UWAIahgz8QodYA38IIppUxYJEQmlZvHomwYEX9P9bpHREIcI08TWvcrFiFiZmsc4qJAscR6Ya3JihUGAEAAAAAAAAAgKpyAHEAcQATtYtFzynTCMSiFkrBwSVdW7jhx/LsoFpBrFQOsxz/Brhd08tBgWRiXlCOB/QykEr/hIpRp18ijV6Qh4NezIkkQjBBsCikKvtpQ6IXfkWh9sOqqYIFYUIQGYhIDChmBXOimQ2ns3Y4mwx6YiomxUASGQi0ixvPNYA6hw7UyPH7gma35v+yJ0YFkVKqV4x20/VwX46R+/Ce7kaLvVQpEkjFVFLPa5Lpl01Ru+V2vJu3y91qFPaLlk2wJ62YCZyF0ZdVrdqWzWo2C1ttJrPrlkr+owU1waRYUBY0MqVmmuWqJ2A2LG5HFf2HepbDMzr4nnhEJpFHYs93ZOC5We3wRaomVJpdMlwvB+4fPbF4NBaH/ccOzHs4mWsuhTSZliSzYjYd/tN3XtiD9EJ+138DdLYYSya1GfTDENN1Be72/YAee5AP7h76z3fjKmo6ZvigJ/v+uWUHGk0EgPu67ujBVAWsTvdHRMzfZU8J4A3X2Zth0bgpBlCJK4oAfFzhGMK2uDE4eBBjchlSIGSZNILwHBi3hQ0Rw+uLWsFsvFwP9kWkkkDIUoks9kE959lgKxS8dtwTLVHb+TZ24fCYVC6VyeNQuG/4djUJ+hSCNqhy+AMyNwQEABjiDi0GImQQERGRQYAAAAGRczqSBo8RtJxe5NV7KmXQ9zc7J1GDpX8C8z9ug9RafXDznuXH2Xn4BoUHIP7Jh8Fo8z4IPTnci7bdCHvwxRLvTb42iD/mT7lB8z7RCD22doAZLE8nOZhHHQOQQTKQ7yD6+mHIYH5vRv6PBmmcFnB0QBzc8mF2DwZEdGfZ+oX6cr7aJ4/Vj9TnbM/Bb8g357ONuY/oPa0PC11VmBIqDA==",
    5: "KLUv/WAAD00TAEagbiTQJnsiBlChJXvObqJepmT2tZkgGaKJgLSjukFbcYUXXOEFswRkAGEAZACeJuMtFeziO08IQ4LKm3dJpm0XzmM8Z9m0TNL5zlTCUDhIFENbvF8TLKNolAybXJ1bOlPSoUAIOCQmRdbb4g9Ij3TIg1tbZ8WUOAQQAAgFA0KaqEVuOHS1K+1o5AU1SQhDgQAQ5YmmHnVVPSl6lmP4NZas7wWluaTiux+OpHl20M5pkmNI0PmKhGtqygId23z3QXHkkKVZkpxR3PzOb1i38iQpNL+yzWu8vwFDsUAMwc33MtyWXVwrJMSUN7+wisVnOu/7X5wHcgzStXVDsCgWwSG3XVMDDuhxGUQ7Htil24wmqrKt+4bg0Ou2rIqa46a7YA9HY2CyZb5InqnKtiD3dUEtq6YnKf7MNuGNbF2a98CxPFN1/bQfdlXTsxxBz2uXlRe7ZxbND8cMxgCDunQSp/FSB79ApggWmf00+MShq46nQ1bV3hEN8wtMdG1fOB4djGL4bVfULPgYLbKrrmE+seyoHzckikcHo1gUcj9qpxQ/jNarTvFfSJ4eFvTCongUi+AXxHpOMvw8pVcakgWCEKhC+ANSJwQEABjCDiC4eCAeJCAPAgIAYAEU0vAhWQevn4KXH0IOWsuTg0lbARysf2puGCENEm96jT/S4DS8Q7koKxX5I4PaaO342//oQGiPOFqkrcHsCF5+Sg9CO/PBcy0cmF9Cg+Yc7D5KB8u3fJB8ywfrLSdKofBDZJCe54N7jQ+4LRYm1noMAwKeWQvyMK4HONQnFNyXA0zJhIl95OQygvuI60A8fn6q",
    6: "KLUv/WAAD1UPALLMJxegiM4B8nf6e7ennHK0T/5l4JMmTY4zBMfdyXEK1puH+dY+7CcrXhgCXKVTbsCpb5Da3DwCj86WwvbOFL0Nj2FrBTNP6zoBy+GsTcEpNPnWCZNnL1LNbEZbGh/7BEmqPZmVRS/KlSohj/bijK+Njg4DQb/apNVWOtt65Io192CUU0aoHBUE4dVizT3X2B8EojAOJEn+aqn3lCAARkEMAoEoqFH5ADGuCc0KA5IMJiw0WEQYS4jIhwgEHAnwloOvpQ+6BvpgK7UPst4+uKrvg6pNH8zDpEtt4HIQapcH90K+fVA/6IP59D6If/7gX78HfdMHcyikq212Vcn9cAAPPPDM4NIBGiHUX4Xt/wmYXO7g9f5gxCFj3n/N/2O3g4OWWsIB/gfJ8f1v9j+4D21SkHyI+gD7I+IHyfnyb75L8Bf2D4NaVBPwoKZa+a3s9T9UFh1ER7tYwFDM9tPD9J+gpg423aHrYhtyfN63W/kr/xlHDpLl+DDLImbmFmMvo4n6I65unphM1KZA97jnJ7o9i86PnduQCT439/ua+a+292JdHR7jjzBStE7QXaz/0yK59sevjbgVGe6x4ulfdpf54Po8X+O+xvy1fO8h+aNB1+IiNJQ1URar42F/xf7zrHJ7gKufWr4emgs=",
    7: "KLUv/WAAD00UAEagdS4A6w5fY5mZGiWuy7UiOWkYChCetdRRxNoll1t8iwWfiNQ0e71GEQEAAAAAAIwJaQBnAGkA6UmKoJdFHIyHRPMsfixNNOV8taN+Toqa5egtniZ5MBaNS0LAfaDPjKRmY57mRkOOGQ9+XCa5GouAgcYjgmkV77OEF4/xl9DyeRUNizwaAwEAAguG44JMsIxS4Tqv4yqUDJtALgdjIQAQsTzTNcpG1fQsxw1u+0lLX4BNuHA8/7rgwiWT/DA/yKYS7C6s/xxDbgLRPk+i6tqKXpjkEDuQ4FfUripK+k+DXBgHiiX6P2wbGr0M7yjUgj4fLUWQwy5HJPNAkTzT71lBCW0CCMHzAxoOaESSaRvPV/qur3LcpmXSCMTRXLjNgEzXEGya6zsiX7F01iqPuOvZBIcQUtJgo4AHqEfhLck06sZVuUSuwm8ULZdeBQ96AFKyL3OqrAiOT3Rt3yk8dds1fYphEfvPzJdhBb5MP63bENvmRdETSBDYz1X67LMQ6gmxhaE1JcNN716HU9d5HubstAzxbOMS+j5RMbHrErg9xwxt58R4HcZU2zeeUamctbcoKihaOytPoeb4bVUT0/nNZ93Sqb5VK31vTbR2faW661PJZf/Gd9wlghaoUvgDcidlBA7iDikGIorILwIQAQADASRFmXBSGrymB+Xg/9wWKAV00HiQnVASRx+NUJNqTB6sdoA+yBaIjVBSenCavTj6/o9BaXziIKJBHkxLgz6IVtsHP82u/8FTIKSUowg/fIPSwPlOUoNV044Eg8jBGs71P82Bg317BwHNw0MKBvnbPfhv+cC15Fl6y53tyx6rK6s87lMR78u2YF7QTmitlRuzfCh+oY4arL0=",
    8: "KLUv/WAADw0WAHbhgz4QwfgPc21TSxsMzmeVt9eLJCzUdX9ksv1BJ/jUnMsPpg/55LWTTlfLx75tW/UryZNlpGcCAAAAAAAAAACABnQAcABzADBXTcvwy44+GgvCZXOqJBciXs10Bat10WJV0PMqhnBJ6rm5IBRUFDZm2sC2qJRETKGSVRSxRArVsg2puVGoFAwcVC6azomOVpLp1LoPbnsykdYRenY0l8rBgACBQYIFk+F4TFAoFamiNAT6eDgZjCXBgEAgeL6DBHkRPgiy53iH7X7Rccvg4aBsSmbFNmw53i/Xd49dz3+8nG0jxpJTLMrJnKsLz63YTbvldj0f7uvtcjfaHWvNsLueGUwnLb3xzHrZ96x2w3HgbrXZbb9Yc/yW0g7GovmM2BeW6doFszNktyzDDuhpwsKu7fKPEf8/OSKTyOPJ74985LuabTFxQhdMMA2b6X57sC/5T4pHY5H4l/TB/aebwWjYtAAqRcwuDRwvB/K9P/xN/qHf80ABPJyGa44ogcwVtaptmg7XgUGSXugLexIeqOM6ml2vUKvpYWhj+nXbOgKmg4PD+1oEyDTIQaCO52h2LaNW8855d4hYNIbQIgB0KEJxj+qDfHFz4B4ivokxuUwZkLJMGk18EQ+c476QH1R31ZLhfDsv/ItIJUrKUoks/kJ+9+FkrZWrilpVjXHr6SH9kHhMKpfK5JE47EP03g2jVrWigjKocvgDUi8EJAAD8g4rBiIgIn9ISIBAAAU+Gnfwekvv4fmH5DLou21KKZKW48HqZ/b4h9cgNa31wdFns+GwQWFn5xd8HIxGn30QWjr0wdFNdZj4DkopBuIeSTgID10dlDOYNkgSNk9Y8QdlEJ1sHg4j/87zfwzuT6po//aOg+Yj1IchBt01VocGg+gf1Aj3/10PnmZV61V3lv3+v+uhq+6y/P3/rgfPutMoul/UGg==",
    9: "KLUv/WAAD70SAEYgbyPw5nwDIuw7gjADkdxuqeyR/JMXRGJggpD7oi1+wRPZRDahIWUAYwBkACDF+xFIhnW+oYMBEW3efUPbOEn3J7+LcJvW8J3vCGEoCDwRAWV1jzky7bE9tMyB+W5RO3oECoSAAQSU2BS3+rXwDL+4usWpnYAQAwEEAELBcHigSNqTgqp4RSmmLUXQczAUCAABqMq2GPd1MS2roiYpUiKa51JEXQ3I/wpI80zVlV3V9DTJgq+DNC4qgibLZ9z/xLE0LyeaoufFLCvi97nMWxP0JKqOadyngGJlJEtLSY4VEfQ6TsN6lXgO0OYdyyCR731gKIYBHTheDNo3ljc0p+bQGzl+W4PLCHbaglJcmeSrmCnrwrE8b+jNLMewy6Zm5ZNkl2LqDs4Ty1NtXTjWyLOsiWG3Vc9S9DhHn7aFbR8cTVRt3TcTZ+DXbVXUHMG/YdaWuNciFJE0AwSCyCDhDp/3dJTPSQ80Qh8ibTgzKahqxaxnVXHO2CaiJWXfeKbrzkGnpuf4ZVOLONkYvGJsk7BEVzcjbzh156BTczZyxl3RMpxsjMo/fkieKgbWzDSn7tQcetbAGPUkw//wFbXQAoIGqAL4B2InBCQAA/IOLw8iskAeRAQAA33wbZsPurVJaFKNOFjtzw597w8GqenZobN/MDhN70DuLqEDDRlUiwJvoBOE1PI/DEbbi4Oqpw9C6/PBdS0cmh9Cg+pvPphe44PoNT541zpQCYUeIIP2PR/ka3zQUW1RePCQHCQOySGJYPUgiZC0iMghMVUCQqmNlUBIVp3gh1MP",
    10: "KLUv/WAAD1UPALLMJxegiM4B8nf6e7ennHK0T/5l4JMmTY4zBMfdyXEK1puH+dY+7CcrXhgCXKVTbsCpb5Da3DwCj86WwvbOFL0Nj2FrBTNP6zoBy+GsTcEpNPnWCZNnL1LNbEZbGh/7BEmqPZmVRS/KlSohj/bijK+Njg4DQb/apNVWOtt65Io192CUU0aoHBUE4dVizT3X2B8EojAOJEn+aqn3lCAARkEMAoEoqFH5ADGuCc0KA5IMJiw0WEQYS4jIhwgEHAnwloOvpQ+6BvpgK7UPst4+uKrvg6pNH8zDpEtt4HIQapcH90K+fVA/6IP59D6If/7gX78HfdMHcyikq212Vcn9cAAPPPDM4NIBGiHUX4Xt/wmYXO7g9f5gxCFj3n/N/2O3g4OWWsIB/gfJ8f1v9j+4D21SkHyI+gD7I+IHyfnyb75L8Bf2D4NaVBPwoKZa+a3s9T9UFh1ER7tYwFDM9tPD9J+gpg423aHrYhtyfN63W/kr/xlHDpLl+DDLImbmFmMvo4n6I65unphM1KZA97jnJ7o9i86PnduQCT439/ua+a+292JdHR7jjzBStE7QXaz/0yK59sevjbgVGe6x4ulfdpf54Po8X+O+xvy1fO8h+aNB1+IiNJQ1URar42F/xf7zrHJ7gKufWr4emgs=",
    11: "KLUv/WAAD00UAEagdS4A6w5fY5mZGiWuy7UiOWkYChCetdRRxNoll1t8iwWfiNQ0e71GEQEAAAAAAIwJaQBnAGkA6UmKoJdFHIyHRPMsfixNNOV8taN+Toqa5egtniZ5MBaNS0LAfaDPjKRmY57mRkOOGQ9+XCa5GouAgcYjgmkV77OEF4/xl9DyeRUNizwaAwEAAguG44JMsIxS4Tqv4yqUDJtALgdjIQAQsTzTNcpG1fQsxw1u+0lLX4BNuHA8/7rgwiWT/DA/yKYS7C6s/xxDbgLRPk+i6tqKXpjkEDuQ4FfUripK+k+DXBgHiiX6P2wbGr0M7yjUgj4fLUWQwy5HJPNAkTzT71lBCW0CCMHzAxoOaESSaRvPV/qur3LcpmXSCMTRXLjNgEzXEGya6zsiX7F01iqPuOvZBIcQUtJgo4AHqEfhLck06sZVuUSuwm8ULZdeBQ96AFKyL3OqrAiOT3Rt3yk8dds1fYphEfvPzJdhBb5MP63bENvmRdETSBDYz1X67LMQ6gmxhaE1JcNN716HU9d5HubstAzxbOMS+j5RMbHrErg9xwxt58R4HcZU2zeeUamctbcoKihaOytPoeb4bVUT0/nNZ93Sqb5VK31vTbR2faW661PJZf/Gd9wlghaoUvgDcidlBA7iDikGIorILwIQAQADASRFmXBSGrymB+Xg/9wWKAV00HiQnVASRx+NUJNqTB6sdoA+yBaIjVBSenCavTj6/o9BaXziIKJBHkxLgz6IVtsHP82u/8FTIKSUowg/fIPSwPlOUoNV044Eg8jBGs71P82Bg317BwHNw0MKBvnbPfhv+cC15Fl6y53tyx6rK6s87lMR78u2YF7QTmitlRuzfCh+oY4arL0=",
    12: "KLUv/WAADw0WAHbhgz4QwfgPc21TSxsMzmeVt9eLJCzUdX9ksv1BJ/jUnMsPpg/55LWTTlfLx75tW/UryZNlpGcCAAAAAAAAAACABnQAcABzADBXTcvwy44+GgvCZXOqJBciXs10Bat10WJV0PMqhnBJ6rm5IBRUFDZm2sC2qJRETKGSVRSxRArVsg2puVGoFAwcVC6azomOVpLp1LoPbnsykdYRenY0l8rBgACBQYIFk+F4TFAoFamiNAT6eDgZjCXBgEAgeL6DBHkRPgiy53iH7X7Rccvg4aBsSmbFNmw53i/Xd49dz3+8nG0jxpJTLMrJnKsLz63YTbvldj0f7uvtcjfaHWvNsLueGUwnLb3xzHrZ96x2w3HgbrXZbb9Yc/yW0g7GovmM2BeW6doFszNktyzDDuhpwsKu7fKPEf8/OSKTyOPJ74985LuabTFxQhdMMA2b6X57sC/5T4pHY5H4l/TB/aebwWjYtAAqRcwuDRwvB/K9P/xN/qHf80ABPJyGa44ogcwVtaptmg7XgUGSXugLexIeqOM6ml2vUKvpYWhj+nXbOgKmg4PD+1oEyDTIQaCO52h2LaNW8855d4hYNIbQIgB0KEJxj+qDfHFz4B4ivokxuUwZkLJMGk18EQ+c476QH1R31ZLhfDsv/ItIJUrKUoks/kJ+9+FkrZWrilpVjXHr6SH9kHhMKpfK5JE47EP03g2jVrWigjKocvgDUi8EJAAD8g4rBiIgIn9ISIBAAAU+Gnfwekvv4fmH5DLou21KKZKW48HqZ/b4h9cgNa31wdFns+GwQWFn5xd8HIxGn30QWjr0wdFNdZj4DkopBuIeSTgID10dlDOYNkgSNk9Y8QdlEJ1sHg4j/87zfwzuT6po//aOg+Yj1IchBt01VocGg+gf1Aj3/10PnmZV61V3lv3+v+uhq+6y/P3/rgfPutMoul/UGg==",
    13: "KLUv/WAAD70SAEYgbyPw5nwDIuw7gjADkdxuqeyR/JMXRGJggpD7oi1+wRPZRDahIWUAYwBkACDF+xFIhnW+oYMBEW3efUPbOEn3J7+LcJvW8J3vCGEoCDwRAWV1jzky7bE9tMyB+W5RO3oECoSAAQSU2BS3+rXwDL+4usWpnYAQAwEEAELBcHigSNqTgqp4RSmmLUXQczAUCAABqMq2GPd1MS2roiYpUiKa51JEXQ3I/wpI80zVlV3V9DTJgq+DNC4qgibLZ9z/xLE0LyeaoufFLCvi97nMWxP0JKqOadyngGJlJEtLSY4VEfQ6TsN6lXgO0OYdyyCR731gKIYBHTheDNo3ljc0p+bQGzl+W4PLCHbaglJcmeSrmCnrwrE8b+jNLMewy6Zm5ZNkl2LqDs4Ty1NtXTjWyLOsiWG3Vc9S9DhHn7aFbR8cTVRt3TcTZ+DXbVXUHMG/YdaWuNciFJE0AwSCyCDhDp/3dJTPSQ80Qh8ibTgzKahqxaxnVXHO2CaiJWXfeKbrzkGnpuf4ZVOLONkYvGJsk7BEVzcjbzh156BTczZyxl3RMpxsjMo/fkieKgbWzDSn7tQcetbAGPUkw//wFbXQAoIGqAL4B2InBCQAA/IOLw8iskAeRAQAA33wbZsPurVJaFKNOFjtzw597w8GqenZobN/MDhN70DuLqEDDRlUiwJvoBOE1PI/DEbbi4Oqpw9C6/PBdS0cmh9Cg+pvPphe44PoNT541zpQCYUeIIP2PR/ka3zQUW1RePCQHCQOySGJYPUgiZC0iMghMVUCQqmNlUBIVp3gh1MP",
    14: "KLUv/WAAD1UPALLMJxegiM4B8nf6e7ennHK0T/5l4JMmTY4zBMfdyXEK1puH+dY+7CcrXhgCXKVTbsCpb5Da3DwCj86WwvbOFL0Nj2FrBTNP6zoBy+GsTcEpNPnWCZNnL1LNbEZbGh/7BEmqPZmVRS/KlSohj/bijK+Njg4DQb/apNVWOtt65Io192CUU0aoHBUE4dVizT3X2B8EojAOJEn+aqn3lCAARkEMAoEoqFH5ADGuCc0KA5IMJiw0WEQYS4jIhwgEHAnwloOvpQ+6BvpgK7UPst4+uKrvg6pNH8zDpEtt4HIQapcH90K+fVA/6IP59D6If/7gX78HfdMHcyikq212Vcn9cAAPPPDM4NIBGiHUX4Xt/wmYXO7g9f5gxCFj3n/N/2O3g4OWWsIB/gfJ8f1v9j+4D21SkHyI+gD7I+IHyfnyb75L8Bf2D4NaVBPwoKZa+a3s9T9UFh1ER7tYwFDM9tPD9J+gpg423aHrYhtyfN63W/kr/xlHDpLl+DDLImbmFmMvo4n6I65unphM1KZA97jnJ7o9i86PnduQCT439/ua+a+292JdHR7jjzBStE7QXaz/0yK59sevjbgVGe6x4ulfdpf54Po8X+O+xvy1fO8h+aNB1+IiNJQ1URar42F/xf7zrHJ7gKufWr4emgs=",
    15: "KLUv/WAAD00UAEagdS4A6w5fY5mZGiWuy7UiOWkYChCetdRRxNoll1t8iwWfiNQ0e71GEQEAAAAAAIwJaQBnAGkA6UmKoJdFHIyHRPMsfixNNOV8taN+Toqa5egtniZ5MBaNS0LAfaDPjKRmY57mRkOOGQ9+XCa5GouAgcYjgmkV77OEF4/xl9DyeRUNizwaAwEAAguG44JMsIxS4Tqv4yqUDJtALgdjIQAQsTzTNcpG1fQsxw1u+0lLX4BNuHA8/7rgwiWT/DA/yKYS7C6s/xxDbgLRPk+i6tqKXpjkEDuQ4FfUripK+k+DXBgHiiX6P2wbGr0M7yjUgj4fLUWQwy5HJPNAkTzT71lBCW0CCMHzAxoOaESSaRvPV/qur3LcpmXSCMTRXLjNgEzXEGya6zsiX7F01iqPuOvZBIcQUtJgo4AHqEfhLck06sZVuUSuwm8ULZdeBQ96AFKyL3OqrAiOT3Rt3yk8dds1fYphEfvPzJdhBb5MP63bENvmRdETSBDYz1X67LMQ6gmxhaE1JcNN716HU9d5HubstAzxbOMS+j5RMbHrErg9xwxt58R4HcZU2zeeUamctbcoKihaOytPoeb4bVUT0/nNZ93Sqb5VK31vTbR2faW661PJZf/Gd9wlghaoUvgDcidlBA7iDikGIorILwIQAQADASRFmXBSGrymB+Xg/9wWKAV00HiQnVASRx+NUJNqTB6sdoA+yBaIjVBSenCavTj6/o9BaXziIKJBHkxLgz6IVtsHP82u/8FTIKSUowg/fIPSwPlOUoNV044Eg8jBGs71P82Bg317BwHNw0MKBvnbPfhv+cC15Fl6y53tyx6rK6s87lMR78u2YF7QTmitlRuzfCh+oY4arL0=",
    16: "KLUv/WAADw0FADQFXHeJk5eYmZiXk4l3mrK+xMXGxcS+spqyzdzi5OXk4tzNsr7c7PL09fTy7Ny+k5fE4vL5+/z7+fLixJeZxeT0+/3+/fv05MWZxuX1/P7//vz15cZdqFD8oJcBarIOpeL//0eDNwN98Hnog05HH2w6+iDT0QeXjjyo5EBhBvBsegnAnBPGZI6pT1bCUETm7gurzB27dE/IJBGkf4RlUFUB",
    17: "KLUv/WAAD3UEAEKEDhOggQ2/vWaFIX7Zgytk8KwCCFAVZE/gLLlvJ0Dq/dmVUUKst8I03KfZJI6SuprlBp4cxwVRdlYiBAFRqHD8gCsD1KIdoZTi///nrJsBffB59EHn2Qebxz7IvPrg8pYHdVCYO9bBWG7jAKOx0hyM4U8lU80dx9P2u+0ic3LtbU/K4+PQvL8yzYQrDAk=",
    18: "KLUv/WAADx0EACQDFx4iJSYlIh4nLTAxMC0nMzc4OTg3My0wNzs9OzcwJSYxOD0+Pz49ODEmMTk9QD89OUA/qHA8UAkBgKgDwUo0Ff+PxH9ybgZ98CT6oEP2wQqxD5JUH1xoaVAoSuOSyGuQ9ZDMj9d335RFKMzZzCXQcrcqoYwlKLm/ZSnR86vm2FIc",
    19: "KLUv/WAAD60EAMLEEBawwQYkuc/I5dCupUBnKbHbKOieZzEDiNWvwHrFqCT7D2t45yyG28ILvWjkNGhX3oHeSbq8msw5TJR4x4hBrBgZAhBXqFA8gIcERA1CHlGp+P//QepmffB56INORx9sOvog09EHl448qOSgMIP4ObFxMrmJNCV/4T3bORwWAbvjPkUbJZKxr5JVIHT/v5ITNggV",
    20: "KLUv/WAADwUCAPiHmKe0wMvW3ubs8fb5/P7//vz59vHs5t7Wy8C0p5iHH1gBABD+///XH5xzzjnnnHPOOad8zjnnnHPOec45HwE=",
    21: "KLUv/WAAD+0BAOhETFNaYGZrb3N2eXt9fn9+fXt5dnNva2ZgWlNMRB1YAQAQ/v//148BnHPOOeecc8655Oecc84555znnIs=",
    22: "KLUv/WAAD/UBAOgiJiotMDM1ODk7PD0+P0A/Pj08Ozk4NTMwLSomIh1YAQAQ/v//1zucc8455zjnnAM//OVzzjnOOeec81wE",
    23: "KLUv/WAAD+0BAOhfanV+ho6WnKGlqayusLKwr6yppaGclo6GfnVqXx1YAQAQ/v//148BnHPOOeecc8655Oecc84555znnIs=",
    24: "KLUv/WAAD0UAAAgAAQD894EQ",
    25: "KLUv/WAAD0UAAAgAAQD894EQ",
    26: "KLUv/WAAD0UAAAgAAQD894EQ",
    27: "KLUv/WAAD0UAAAgAAQD894EQ",
    28: "KLUv/WAAD0UAAAgAAQD894EQ",
    29: "KLUv/WAAD0UAAAgAAQD894EQ",
    30: "KLUv/WAAD0UAAAgAAQD894EQ",
    31: "KLUv/WAAD0UAAAgAAQD894EQ",
    32: "KLUv/WAADzUCALgA5gDsAPEA9gD5APwA/gD//gD5APEA5hmoIH5gLacgDxD+///d0TUdjC+08QYVAbxBRtG8QaVh1xsgJCJmIjESk8BBWiE=",
    33: "KLUv/WAADy0CAKgAcwB2AHkAewB9AH4Af34AewAAAHMWqDD6QCu3sA4Q/v//xWlcDB2ML8DM3aDbfDDSIN5gU7n2DmZmkogJJSdSDiTgAQ==",
    34: "KLUv/WAADw0CAIAAOQA7ADwAPQA+AD9APjw5FqiAPiAvt7AOEP7//7VpbDEdjC9S1xuUVK03CLm+ngHJnnStN5AZU5RIJjSBg8Rl",
    35: "KLUv/WAADyUCAKAAoQClAKkArACuALAAsgCvAKkAoRaoQPpAK7ewDhD+///FaVwMHYwvxOQNOlLHG4TB4+GDLK53MDMjRJwQOSLlQIIZ",
]
