import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextImageSourceColorTests: XCTestCase {
    @MainActor
    func testImageSourceColorAcrossMatchedReceivers() async throws {
        try await withGraphicsTestDeviceContext { device in
            try check(device: device, disableHalf: false)
        }
    }

    @MainActor
    func testImageSourceColorAcrossMatchedReceiversWithoutHalfFeatures() async throws {
        try await withGraphicsTestDeviceContext { device in
            try check(device: device, disableHalf: true)
        }
    }

    private func check(device sourceDevice: GraphicsDeviceContext, disableHalf: Bool) throws {
        var device = sourceDevice
        if disableHalf {
            device = GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(device.device,
                features: device.device.features.subtracting([.float16Arithmetic, .float16InputOutput])))
        }
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        let output = ProcessInfo.processInfo.environment["VUI_IMAGE_SOURCE_COLOR_CAPTURE_DIRECTORY"].map {
            URL(fileURLWithPath: $0)
        }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
        let size = CGSize(width: 32, height: 32)
        var sharedPrepared: Texture?
        var sharedAlpha: Texture?
        for profile in 0..<7 {
            let floating = profile != 0 && profile != 4
            let half: [Float16] = profile == 1
                ? [2.25, 0.125, 0.25, 0.75, 0.375, 0.5, 0.25, 0.5, 0.75, 0.125, 0.75, 0.75, 0.375, 0.25, 0.5, 0.5]
                : [1.208984375, 0.333740234375, 0.45947265625, 0.75, 0.4404296875, 0.5, 0.36767578125, 0.5,
                   0.75, 0.333740234375, 0.75, 0.75, 0.4404296875, 0.36767578125, 0.5, 0.5]
            let alpha: [Float16] = [0.25, 0.5, 0.75, 0,
                0.0004, 0.0007, 0.001, 0.00099945068359375,
                0.0004, 0.0007, 0.001, 0.00100040435791015625,
                0.0004, 0.0007, 0.001, 0.0010013580322265625]
            let sourceValues = profile >= 5 ? alpha : half
            let bytes = !floating ? Data([191,32,64,191,32,128,64,128,64,32,191,191,32,64,128,128])
                : sourceValues.withUnsafeBytes { Data($0) }
            // Sample the same GPU object with both encodings after its first
            // prepared entry exists; source color must remain part of identity.
            let reused = profile == 3 ? sharedPrepared : profile == 6 ? sharedAlpha : nil
            let texture = try XCTUnwrap(reused ?? device.device.makeTexture(descriptor: .init(textureType: .type2D,
                pixelFormat: floating ? .rgba16Float : profile == 4 ? .rgba8Unorm_srgb : .rgba8Unorm, width: 2, height: 2,
                usage: [.sampled, .copySource, .copyDestination])))
            if profile == 2 { sharedPrepared = texture }
            if profile == 5 { sharedAlpha = texture }
            let upload = try XCTUnwrap(queue.makeCommandBuffer())
            let buffer = try XCTUnwrap(device.device.makeBuffer(length: bytes.count,
                storageMode: .shared, cpuCacheMode: .writeCombined))
            bytes.withUnsafeBytes { buffer.contents()!.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
            buffer.flush()
            let copy = try XCTUnwrap(upload.makeCopyCommandEncoder())
            copy.copy(from: buffer, sourceOffset: .init(offset: 0, imageWidth: 2, imageHeight: 2),
                to: texture, destinationOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                size: .init(width: 2, height: 2, depth: 1))
            copy.endEncoding()
            let uploaded = expectation(description: "source upload")
            upload.addCompletedHandler { _ in uploaded.fulfill() }
            XCTAssertNoThrow(try upload.commit())
            wait(for: [uploaded], timeout: 10)
            let actualSource = try XCTUnwrap(device.makeCPUAccessible(texture: texture))
            XCTAssertEqual(Data(bytes: try XCTUnwrap(actualSource.contents()), count: bytes.count), bytes)
            let image = VUI.Image(decorative: texture, scale: 1, orientation: .up)
            let resource = ImageTexture(texture, colorSpace: profile == 3 || profile == 6 ? .sRGB : nil,
                metadataSource: .gpuTexture)
            if reused != nil {
                XCTAssertEqual(ImageTexture(texture, metadataSource: .gpuTexture),
                    ImageTexture(texture, colorSpace: .linearSRGB, metadataSource: .gpuTexture))
                XCTAssertNotEqual(ImageTexture(texture, metadataSource: .gpuTexture), resource)
            }
            for tint in [false, true] {
                for clipped in [false, true] {
                    let scene = (floating ? 24 : 0) + (tint ? 1 : 0) + (clipped ? 10000 : 0)
                    let referenceKey = "\(profile):\(scene % 10000)"
                    let packed = try XCTUnwrap(Data(base64Encoded: Self.references[referenceKey]!))
                    let stream = OutputStream.toMemory()
                    guard case .success = decompress(input: InputStream(data: packed), output: stream, algorithm: .zstd)
                    else { return XCTFail("Invalid image reference") }
                    let native = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
                    var first: [UInt8]?
                    for route in 0..<4 {
                        let recorded = route & 1 != 0
                        let grouped = route >= 2
                        let key = "profile-\(profile)-scene-\(scene)-recorded-\(recorded)-grouped-\(grouped)-half-disabled-\(disableHalf)"
                        let commands = try XCTUnwrap(queue.makeCommandBuffer())
                        let targets = try XCTUnwrap(RenderTargetSet(device: device.device, width: 32, height: 32,
                            colorFormat: floating ? .rgba16Float : .rgba8Unorm, colorSpace: .sRGB))
                        let backend = try XCTUnwrap(RenderBackend(renderTargets: targets, commandBuffer: commands,
                            renderFrame: nil, uploadBufferArena: nil, pathGeometryScratch: nil))
                        var environment = EnvironmentValues()
                        environment.disableMSAA = true
                        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                            environment: environment, viewport: CGRect(origin: .zero, size: size),
                            contentOffset: .zero, contentScaleFactor: 1, backend: backend))
                        context.clear(with: .clear)
                        func draw(_ receiver: inout GraphicsContext) {
                            if clipped { receiver.clip(to: Path(CGRect(origin: .zero, size: size)), style: .init(antialiased: false)) }
                            func paint(_ child: inout GraphicsContext) {
                                var resolved = child.resolve(image)
                                resolved.resolved.contents = .texture(resource)
                                if tint { resolved.shading = .color(.green.opacity(0.7)) }
                                child.draw(resolved, in: CGRect(x: 6.25, y: 7.5, width: 19.5, height: 15.75))
                            }
                            if grouped { receiver.drawLayer(content: paint) } else { paint(&receiver) }
                        }
                        if recorded {
                            var recorder = context.recordingContext(size: size)
                            draw(&recorder)
                            recorder.recording!.moveContents().draw(in: context)
                        } else { draw(&context) }
                        let target = context.backdrop
                        XCTAssertEqual(context.renderTargets.colorSpace, .sRGB)
                        let done = expectation(description: key)
                        commands.addCompletedHandler { _ in done.fulfill() }
                        XCTAssertNoThrow(try commands.commit())
                        wait(for: [done], timeout: 10)
                        let pixels = try readGraphicsRGBA8(target, device: device)
                        let maximum = zip(pixels, native).map { abs(Int($0)-Int($1)) }.max()!
                        let staging = try XCTUnwrap(device.makeCPUAccessible(texture: target))
                        let raw = Data(bytes: try XCTUnwrap(staging.contents()), count: 32*32*(floating ? 8 : 4))
                        if floating {
                            let expected = Self.rawSamples[referenceKey]!
                            let values = raw.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }
                            for (sample, point) in [(10, 10), (22, 10), (10, 20), (22, 20)].enumerated() {
                                for channel in 0..<4 {
                                    let actual = Float16(bitPattern: values[(point.1 * 32 + point.0) * 4 + channel])
                                    let reference = Float16(bitPattern: expected[sample * 4 + channel])
                                    XCTAssertLessThanOrEqual(abs(Float(actual) - Float(reference)),
                                        Float(reference.ulp) * 2, key + ": raw sample \(sample), channel \(channel)")
                                }
                            }
                        }
                        if let first { XCTAssertEqual(pixels, first, key) } else { first = pixels }
                        if let output {
                            try raw.write(to: output.appendingPathComponent(key + ".bin"))
                            try Data(pixels).write(to: output.appendingPathComponent(key + ".rgba"))
                        }
                        XCTAssertLessThanOrEqual(maximum, 2, key)
                        print("IMAGE_SOURCE_COLOR \(key) format=\(target.pixelFormat) working=\(context.renderTargets.colorSpace) max=\(maximum)")
                    }
                }
            }
        }
    }
    private static let references: [String: String] = [
        "0:0": "KLUv/WAAD8UVAKZnmDtwCtsB5TlSYXFonyV2pfoihbIeR42ozqmpY5t9pSkDuFBv4fkwrVlY+0xsA1S6W9iWo2xZ/aJwSuZ8BIIAigCLAMenEKfwJlUlAHzVmiSsqkKhWVWTaFXnoFZrUbYau3CrnyHWcShpTsrjHI8bgnhBrbWvz/aiWduBcm6PAt/eTMIdCZW7cGjuqhLddU5195jtHsNw978r8FoVGvp3CPV7AX6/4yt/gwnf1kF8jtvxZyXId/1kHmNI8xQwNQ9g6XwIZ0M5wiRfldBnZ25i7ZJpc5sxJO+TCIRvVI4ytC/n6A5KS0GmNQ/Hkf0Da2+gZ4qdXOhXw9djz7NHqax9uQlxkcveGwMzhGWGSnnmhzMvS4BopsiBuklbsm1gTrfNP8UuPIEJDl+DQs8GC8xaFp2bK3z63qHyCLcYnTJRhWcm9oroIk5Bbex4YB9hUXfFZ6ctr3ZoZcM1QrG97AkOTiLhyUs438zgY4V+acQaggCkDfWiuSM8M1biRWWQr9HkszpIWNtTpLlTFpFX6MeDi3oo8roTzghEXGil2ky9pPG0F7xy7qbfiQ3wpYuRrzbNZ5/MWDsgpuZGjbpXGuywDwqLPC15mYNyTJrIBq2NNnzs9UV0I/1RvMMDEREPDhISrNTEBCtFQbFSVVSsVBYWqtXFhWrFeYqFgZFiZWS0Wg4P0hxf1/4se+JqW57MdUc03hdHg+EQD1n2CJlnGo6mNUbqWsazbdfJfX+PY56D8vhKBHy2KOXVIqkzN8mE9jLtPuAGuJvsBLKbn2omtIQNXz1BpmLTLuFt4Vvil6tOH19/Aioo4HpHAkEM4ekCI2Di/+8lStsBATBQ+Xw+8PBYwoArB1swKkc0R8URDVE7qmlUjmqMiiMaonZU06gc1fRougAnwj221OQaLEE1F40IBaOwk7Ia2A==",
        "0:1": "KLUv/WAAD9UFAAQJAA40F0MNMxdCDTIWQA0wFT4MLhU7DCwUOQsrEzcLKRI0CicSMgolETAJJBAuCSMQLQAZYSt8G2gvhmcuhBpkLYAZYCt7GFwpdhdZKHIWVSZtFVIlaRROI2QUSyFgE0cgWxJGH1oRQR1TABdYJ3EPOxpMAAAAAAQQBxUUBA8HEwQOBhIDDQYREAMMBQ8DCwUOECAwt1sOAaCg8vlWALWAAG3AS3ir8pMaQAlEenNFR4RIEFJAknI12Q==",
        "1:24": "KLUv/WAAD5UTAHZjgjzADrsBBPeS1xL72Brdru1EnFeasXDMUibcz8X6fdbzjNJ4Wopg/T8U8Z9bclj807UIu4ot/ByunGNZrFp4AGsAbAD+29KGdXoyIGvzMOSdmrpntcpxBJ6As+aR1D6jymiqXKV20sBuhJmLSTGcSzFZn0i9UeLmKRjeVafuV57/4sovWyllD2jS8xHREOlgoBECMrIRMkJiYAFJyQGQEhOODxMUBB4oKQk6UkIdHCGRx4aIU1CA6z4IdJ+1y+LNmhKpDUXXXbEuJlc4x1RZ11DvG9TmEky8z0bd0zj/c6lTQ9+sJhe1L67XTY0X0xHnUcz6RfWWCTeveeH9xqX7O/3HCf0yh3RwmpUUo5YEi7mlmItRL5xhyKxXot4turkL5D1W6n6mC/pTmfVVohZWat2arwbLvpw8+7KmkfSu4G1+oeOdh+ue97JDHolmbYHUkuB4YygbbFE4y05Zz0p6077NdUa873TdZxD5r6HkuJuzUhW1LBV5yVCGYyHONpW17EVvnNPmE1x4z173Flr8x6DyyxERAQRISGwDJia2CAqKbaKiYqOwsNgqLi42CwyM7SIjY8sAgTYQCADoA57MWjlqLce6l4NhzNnkzM205ijs3bLDuYindwgcvF/x8P+DEGVZOzWYVcajlsYT7403g3G8m2keTet0emOYm/O08L6BpfueFf8/lCACPKihTCzRRJKRfPMQX0cCcQVF8ECRgOL/bzSo5AFAqXw+xV4/GMNcOUlwHGCl3UAGLGwvpvCBSYyZHoPEA6/BVb7JmMBEA6+BKp9ETEb6oayIrt8DfwlK1+AEYSZRWmhi+Ggoq68I",
        "1:25": "KLUv/WAAD9UFABQJAA40F0MNNBdCDTIWQA0wFj4MLhU7DCwUOQsrEzcLKRI0CicRMgolETAJJBAuCSMQLQAZYSt8G2kvhmcuhBpkLYAZYCt7GFwpdhdZKHIWVSZtFVIlaRROI2QUSyJgE0cgWxJFH1kRQR1TABdYJ3EPOxpLAAAAAAQQBxUUBA8HEwQOBhIDDQYRAwwGEAUPAwsFDg8gILlbDgGgoPL5ViAqwwvOCW9Vf1IDKIFIb654RIgERwpIUq4KGw==",
        "2:24": "KLUv/WAAD00SAIagdzzg7LoBxMtOzOm2RHB9MhfNyK2XFp4mUhIlJRETCQpX29nOm/1AHskSEYabgGa1DBiYYQYZLVXfdwEZxqBuAGEAYgAjt3sKJiv3nyxliO0KtdJaRFaLZlNtrMqqnW3VDz8QcfbGrEFS7/Fu/ip5h5Xdj5TejF3zm5T/PLmnjAiV0ZgCmAicBJggJAacJCYKnCYoICIoKk4RFRZZZnFhILvAOJBhZCDIMlAJMlRKQZbSBC+k+WHuP2NINlRa3bzOch7FH33lEcwaV71D6uYklveSsfsUFwz3nz1rcGj1g3Z2ox92fa9ca9ZX1BvEbp5jZPcm15sq/P7TAmxBA612gJ31AD/MhTh/Nms76v0iN49A8h73nx1UODS0Sj06C35QTG5khnUhWoJLb/1tnhLyzrv1ZsxofvP+cwOKakOr3tZZulFsuZuxS0SLfHqTgJufVN5XxO5fMsjcf85U0BholeM663EUh16ZL80aBuo9okXet8vozZ0OAI7Hs+l8PhsPCLT5PDxwQKEQJyQScUSjUWdEInlIpZKnpFmhtFpZnbUtF8YeNucNROtuwt5eCecfS+/hBe/FGNMcNfx//3m2OEhpFWx1tnZQXH6MOQQCTMe82D6hKJwF5P0l7B5mhkM+qCFYydVEIsHkkWQH0HpHAqEFRZgZVvyvxEwGKeQBQIHK57NAlAsAV65cMRlUoaPiIWiU3WhqwAgs1iOhCh+L0YhhI2NWF4QpWlKDEcNGxqxPDEyfF2QvQ30N+ocG8jtGi9SnlrIasA==",
        "2:25": "KLUv/WAAD9UFABQJAA40F0MNNBdCDTIWQA0wFj4MLhU7DCwUOQsrEzcLKRI0CicRMgolETAJJBAuCSMQLQAZYSt8G2kvhmcuhBpkLYAZYCt7GFwpdhdZKHIWVSZtFVIlaRROI2QUSyJgE0cgWxJFH1kRQR1TABdYJ3EPOxpLAAAAAAQQBxUUBA8HEwQOBhIDDQYRAwwGEAUPAwsFDg8gILlbDgGgoPL5ViAqwwvOCW9Vf1IDKIFIb654RIgERwpIUq4KGw==",
        "3:24": "KLUv/WAAD60TAFaigT2gTtoGsNiT/Ejy5kRFrUS/YGcTUtccoQCNcOgjiwIGHkMRZBh6hGoZpXDhUDlKn4vA1wJ21e5auecUXgUUdwBrAG4AvGTx/qJL+XPm72IyLdhYKz9ulJ3IaBCLJCiEM+FIG9pq0pmXK+YuHkucXzVrUqZ3jNx81uK9hXZfQX/eTOcvSR+EzARESKRDBMRBR4MFIx4MRkgGhJCUFAApMfk4YIJi4AOFhIAA6QTicQITCADDEI4wRQFHSigh7zxg9z4UPhAPFKmN2ao5q7jbQuvhMoZzjsw6xqU3DWvzHuU9gqp7HZQ/eUrn79GZWtSquFSTLF1urGaDWWg422JZlyp651qby4i821X3vPuvDQJJ7air5phzua/yYlgN5xkta5YVvWuvHf5DyZ/+iwBylah9eVUTxnW7u3GHe6ybjJPio3dCvfNqcyCQ9wuo7jWY/Mnhe+hhpai9rVSzhJUX5kWDdy6d3BuzvhH1xnTzCSref1LdWzj5c/8MOOGKWhZaNesMd8sVHoYhcd69suax9L7i5jkBACZEom+CguILUFHxiSwsPoqLi88CA+O7yMj4MDQ0JDI2Nr6N0egbjSRGIdkJtTasprmy3avSYQzW5AzmaJ2SsDdKc37C0Pupg/elEOdJGvF/EOwBtTFiNWfE262hMhgntMk84Y7Oqp9dAdx8o3jfcOoBQKihVCoRJck/9CC9IwHSCiqGIejJxgiU8P9XXqi0HQGwqXw+LfNUhh9XLIeaBA7pPiIPpwIvMgciKXY6BYMtfxLEg0uRn0Bgywc0/vCWHRKR2ZV3DSp1BTk2++Jb12AO2Ci/DMwlgGhQps0h",
        "3:25": "KLUv/WAAD9UFABQJAA40F0MNNBdCDTIWQA0wFj4MLhU7DCwUOQsrEzcLKRI0CicRMgolETAJJBAuCSMQLQAZYSt8G2kvhmcuhBpkLYAZYCt7GFwpdhdZKHIWVSZtFVIlaRROI2QUSyJgE0cgWxJFH1kRQR1TABdYJ3EPOxpLAAAAAAQQBxUUBA8HEwQOBhIDDQYRAwwGEAUPAwsFDg8gILlbDgGgoPL5ViAqwwvOCW9Vf1IDKIFIb654RIgERwpIUq4KGw==",
        "4:0": "KLUv/WAADyUWANanmjxwDq4B5EkVyY+1IU8kVzhd7LarqsWhQ9K2uxL1D9gKD1O7MBHsIoJIA2McShgRS4xHgBaErz3IB3J45z6LAIkAiwAiK4f792VV3HotcTQsliyxXSMUl709G312m3caLANfQ3XoayuI+5UgRVRv158jZlgwRtw2v9wi6ZhdTBz9UhprWNJpx0KguCuMyWU9CPrHLWd/YRr4GcpDT1vxEO5oQ8QuxAbghVgLX8jDJPysVPGv2qMoJYNHKNtydNI1SaWfkyQinqwVyOdKAUcEP0rTqXGv+GVf8TQPhzH6GNTVSl/RbvaYuEkOJU+pRXUWF2aXslPeZeOmh1kj3M//4oKoMS755RySY+6FvDSw6KuJQ9g+/gzgIjxozsS56CXvdD9p4fAqGxX6lVXnHvnTNqjG78iXZ0rUbINrdAGksN4ZmXZvqIL/fgpyoW5GL9Lk/fiiwMMcdR8xfPuy0laaS2oqOoXmqqPvzF4gy+EyMV9e0yrqNyx4z+kg4S1kmPQYVpS75id3MzU28r6M3Jnmpc6DduY+apWbzo7WgnjLi8wZxJg6Tetkj1cHeAka0n5eW+6Yb4K7qXEQ+GUiUGNG+lz0EuRWO3c/+5lD4iy2Zi59n/rLK7rLsFz4mpOD3maluREEKgVI4kIAyIMxAOQJVYA+3+LzEakf0OjiAyKFPhPr90yURJ4Jk0gCADGlxs32y85WNK+wJVrKatQxHih7SkCFyytWnpNqdR3Ua985ufwH09vjK+2ev0vIqvFS9uWmS5pR3A0aClvVLa/WbtBy8QcsLcdh4fQJKt5+gQPI72QQe3s13jd/54OpAS0o4HpHAlEMoREcXFji/++lpe0BMFD5fD5AipNucMXgBUTliOaoOKIpKkdojNpRzVFxRFNUjtAYtaOaR7FYAIyJBgfqCb7uzDUIQWsuEtEIXiFOylVgAw==",
        "4:1": "KLUv/WAAD9UFAAQJAA40F0MNMxdCDTIWQA0wFT4MLhU7DCwUOQsrEzcLKRI0CicSMgolETAJJBAuCSMQLQAZYSt8G2gvhmcuhBpkLYAZYCt7GFwpdhdZKHIWVSZtFVIlaRROI2QUSyFgE0cgWxJGH1oRQR1TABdYJ3EPOxpMAAAAAAQQBxUUBA8HEwQOBhIDDQYREAMMBQ8DCwUOECAwt1sOAaCg8vlWALWAAG3AS3ir8pMaQAlEenNFR4RIEFJAknI12Q==",
        "5:24": "KLUv/WAAD0UAAAgAAQD894EQ",
        "5:25": "KLUv/WAAD0UAAAgAAQD894EQ",
        "6:24": "KLUv/WAAD0UAAAgAAQD894EQ",
        "6:25": "KLUv/WAAD0UAAAgAAQD894EQ",
    ]

    private static let rawSamples: [String: [UInt16]] = [
        "1:24": [15576, 13654, 14169, 14848, 14094, 14336, 13797, 14336, 14848, 13654, 14848, 14848, 14094, 13797, 14336, 14336],
        "1:25": [11995, 13966, 12766, 14388, 11410, 13407, 12243, 13722, 11995, 13966, 12766, 14388, 11410, 13407, 12243, 13722],
        "2:24": [15205, 14383, 14547, 14848, 14225, 14336, 14077, 14336, 14848, 14383, 14848, 14848, 14225, 14077, 14336, 14336],
        "2:25": [11995, 13966, 12766, 14388, 11410, 13407, 12243, 13722, 11995, 13966, 12766, 14388, 11410, 13407, 12243, 13722],
        "3:24": [15574, 13655, 14170, 14848, 14092, 14336, 13794, 14336, 14848, 13655, 14848, 14848, 14092, 13794, 14336, 14336],
        "3:25": [11995, 13966, 12766, 14388, 11410, 13407, 12243, 13722, 11995, 13966, 12766, 14388, 11410, 13407, 12243, 13722],
        "5:24": [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4468, 4867, 5145, 5146],
        "5:25": [0, 0, 0, 0, 2221, 4217, 3073, 4540, 2223, 4218, 3074, 4541, 2224, 4219, 3075, 4542],
        "6:24": [13312, 14336, 14848, 0, 3726, 4540, 5145, 5144, 3726, 4540, 5145, 5145, 3726, 4540, 5145, 5146],
        "6:25": [0, 0, 0, 0, 2221, 4217, 3073, 4540, 2223, 4218, 3074, 4541, 2224, 4219, 3075, 4542],
    ]

}
