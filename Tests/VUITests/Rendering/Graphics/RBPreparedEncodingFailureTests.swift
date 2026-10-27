import Dispatch
import Foundation
import Synchronization
import XCTest
@testable import VVD
@testable import VUI

final class RBPreparedEncodingFailureTests: XCTestCase {
    private func complete(_ commands: CommandBuffer) throws {
        let done = DispatchSemaphore(value: 0)
        let result = Mutex<CommandBufferError?>(nil)
        commands.addCompletedHandler { _, error in
            result.withLock { $0 = error }
            done.signal()
        }
        try commands.commit()
        XCTAssertEqual(done.wait(timeout: .now() + 15), .success)
        XCTAssertNil(result.withLock { $0 })
    }

    private func block(_ color: [UInt16], dimension: Int = 16) -> Data {
        let pitch = (dimension * 8 + 255) & ~255
        var data = Data(count: pitch * dimension)
        data.withUnsafeMutableBytes { bytes in
            for y in 0..<dimension {
                for x in 0..<dimension {
                    for channel in 0..<4 {
                        bytes.storeBytes(of: color[channel], toByteOffset: y * pitch + x * 8 + channel * 2,
                                         as: UInt16.self)
                    }
                }
            }
        }
        return data
    }

    private func source(_ commands: CommandBuffer, color: [UInt16], dimension: Int = 16) throws -> Texture {
        let pitch = (dimension * 8 + 255) & ~255
        let data = block(color, dimension: dimension)
        let texture = try XCTUnwrap(commands.device.makeTexture(descriptor: .init(textureType: .type2D,
            pixelFormat: .rgba16Float, width: dimension, height: dimension,
            usage: [.sampled, .copySource, .copyDestination])))
        let staging = try XCTUnwrap(commands.device.makeBuffer(length: data.count, storageMode: .shared,
                                                              cpuCacheMode: .writeCombined))
        let pointer = try XCTUnwrap(staging.contents())
        data.withUnsafeBytes { pointer.copyMemory(from: $0.baseAddress!, byteCount: data.count) }
        staging.flush()
        let encoder = try XCTUnwrap(commands.makeCopyCommandEncoder())
        encoder.copy(from: staging, sourceOffset: .init(offset: 0, imageWidth: pitch / 8, imageHeight: dimension),
                     to: texture, destinationOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                     size: .init(width: dimension, height: dimension, depth: 1))
        encoder.endEncoding()
        return texture
    }

    private func copy(_ texture: Texture, commands: CommandBuffer, output: GPUBuffer, offset: Int) throws {
        let pitch = (texture.width * 8 + 255) & ~255
        let encoder = try XCTUnwrap(commands.makeCopyCommandEncoder())
        encoder.copy(from: texture, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                     to: output, destinationOffset: .init(offset: offset, imageWidth: pitch / 8, imageHeight: texture.height),
                     size: .init(width: texture.width, height: texture.height, depth: 1))
        encoder.endEncoding()
    }

    @MainActor
    func testRejectedEncoderDoesNotPublishItsPreparedImageOrDiscardValidSiblings() async throws {
        try await check(level: false)
    }

    @MainActor
    func testRejectedReductionDoesNotPublishDependentLevelsOrDiscardValidSiblings() async throws {
        try await check(level: true)
    }

    @MainActor
    private func check(level: Bool) async throws {
        try await withGraphicsTestDeviceContext { context in
            let dimension = level ? 128 : 16
            let queue = try XCTUnwrap(context.renderQueue())
            let shaderBundleURL = Bundle.module.bundleURL.deletingLastPathComponent().appendingPathComponent(
                Bundle.module.bundleURL.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI"))
            let shaderBundle = try XCTUnwrap(Bundle(url: shaderBundleURL))
            let shaderURL = try XCTUnwrap(shaderBundle.url(forResource: "custom_image.frag", withExtension: "spv",
                                                          subdirectory: "SPIRV"))
            let library = ShaderLibrary(url: shaderURL)
            for deferred in [false, true] {
                for reject in [false, true] {
                    // A is a valid sibling. B is the controlled failed output.
                    let upload = try XCTUnwrap(queue.makeCommandBuffer())
                    let a = try source(upload, color: [0x3c00, 0, 0, 0x3c00], dimension: dimension)
                    let b = try source(upload, color: [0, 0x3c00, 0, 0x3c00], dimension: dimension)
                    try complete(upload)
                    let shaders = level ? [] : [a, b].map { texture in
                        Shader(function: ShaderFunction(library: library, name: "custom_image"),
                            arguments: [.image(VUI.Image(decorative: texture, scale: 1))])
                            .makeRBShader(in: EnvironmentValues())
                    }
                    let owner = RBDevice(device: context.device)
                    let caches = level ? [a, b].map { RBTextureCache(source: $0, device: owner.rbDevice, colorSpace: .sRGB) } : []
                    owner.rbDevice.withQueueContext {
                        for (cache, texture) in zip(caches, [a, b]) { _ = cache.prepare(texture) }
                    }
                    let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(
                        commandQueue: queue, renderDevice: owner.rbDevice))
                    let producer = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                    let first = RBRenderFrame(device: owner.rbDevice, commandBuffer: producer)
                    func prepare(_ index: Int, frame: RBRenderFrame, commands: CommandBuffer) -> Result<RBTexture.Owner, any Error> {
                        frame.withQueueContext {
                            let params = RBRenderParams(frame: frame, commandBuffer: commands,
                                deviceResources: resources, uploadBufferArena: RenderUploadBufferArena(frame: frame),
                                format: .rgba16Float, size: SIMD2(16, 16), workingColorSpace: .sRGB)
                            if level {
                                guard let texture = caches[index].prepare(.init(color: .sRGB, level: 3), params: params) else {
                                    return .failure(NSError(domain: "RejectedImageLevel", code: index))
                                }
                                return .success(RBTexture.Owner(texture))
                            }
                            return shaders[index].closure.prepare(params)[0]
                        }
                    }
                    if deferred {
                        let backdrop = try XCTUnwrap(context.device.makeTexture(descriptor: .init(
                            textureType: .type2D, pixelFormat: .rgba16Float, width: 16, height: 16,
                            usage: [.renderTarget])))
                        try first.withQueueContext {
                            let pass = try XCTUnwrap(RBRenderPass(frame: first, commandBuffer: producer,
                                backdrop: backdrop, viewport: CGRect(x: 0, y: 0, width: 16, height: 16),
                                deviceResources: resources, uploadBufferArena: RenderUploadBufferArena(frame: first),
                                initialState: .clear, allocatesOptionalAttachments: false))
                            for _ in 0..<1025 {
                                pass.draw(.init(bounds: .zero, state: .zero, scissor: nil,
                                    indexBufferID: 0, read: 0, write: 0, encode: { _ in }))
                            }
                            pass.finish()
                        }
                        first.endEncoding()
                        XCTAssertTrue(first.encodesAsynchronously)
                    }
                    let initialEncoders = producer.encoders.count
                    let initialAttempts = producer.descriptors.count
                    let valid = try prepare(0, frame: first, commands: producer).get()
                    first.endEncoding()
                    let validAttempts = producer.descriptors.count
                    producer.rejectNextRenderEncoder = reject
                    let attempted = prepare(1, frame: first, commands: producer)
                    first.endEncoding()
                    let attemptedSuccess: Bool
                    if case .success = attempted { attemptedSuccess = true } else { attemptedSuccess = false }
                    if !deferred || !reject { XCTAssertEqual(attemptedSuccess, !reject) }
                    if case let .success(value) = attempted {
                        XCTAssertEqual(value.resource.canSample(on: producer), !reject)
                    }
                    // Dropped encoder chunks preserve the Frame error byte.
                    // Prepared-output eligibility is a separate portable state.
                    XCTAssertFalse(first.hasInvalidResults)
                    XCTAssertEqual(producer.descriptors.count - initialAttempts, level ? 4 : 2)
                    XCTAssertEqual(producer.encoders.count - initialEncoders, (level ? 4 : 2) - (reject ? 1 : 0))
                    let rejectedTarget = try XCTUnwrap(producer.descriptors.last?.colorAttachments.first?.renderTarget)
                    XCTAssertFalse(rejectedTarget === b)
                    // A completed, independent sentinel makes a bad published result deterministic.
                    let sentinel = try XCTUnwrap(queue.makeCommandBuffer())
                    for descriptor in producer.descriptors.dropFirst(validAttempts) {
                        let target = try XCTUnwrap(descriptor.colorAttachments.first?.renderTarget)
                        let clear = try XCTUnwrap(sentinel.makeRenderCommandEncoder(descriptor: .init(
                            colorAttachments: [.init(renderTarget: target, loadAction: .clear, storeAction: .store,
                                clearColor: AnyColor(0, 0, 1, 1, colorSpace: SRGB.descriptor))])))
                        clear.endEncoding()
                    }
                    try complete(sentinel)
                    let sourceGreen = block([0, 0x3c00, 0, 0x3c00], dimension: dimension)
                    let output = try XCTUnwrap(context.device.makeBuffer(length: 4 * 4096 + sourceGreen.count,
                        storageMode: .shared, cpuCacheMode: .defaultCache))
                    let pointer = try XCTUnwrap(output.contents())
                    pointer.initializeMemory(as: UInt8.self, repeating: 0, count: output.length)
                    output.flush()
                    // Inspect the attempted target in its producing recording.
                    // It must not acquire an untracked later GPU consumer.
                    try copy(b, commands: producer, output: output, offset: 8192)
                    try copy(rejectedTarget, commands: producer, output: output, offset: 8192 + sourceGreen.count)
                    try complete(producer)
                    let consumer = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                    let second = RBRenderFrame(device: owner.rbDevice, commandBuffer: consumer)
                    let reused = try prepare(0, frame: second, commands: consumer).get()
                    let repaired = try prepare(1, frame: second, commands: consumer).get()
                    second.endEncoding()
                    XCTAssertFalse(second.hasInvalidResults)
                    XCTAssertTrue(reused.resource === valid.resource)
                    XCTAssertEqual(repaired.resource.texture === rejectedTarget, !reject)
                    XCTAssertEqual(consumer.descriptors.count, reject ? (level ? 2 : 1) : 0)
                    second.withQueueContext {
                        _ = second.textureID(reused.resource)
                        _ = second.textureID(repaired.resource)
                    }
                    try copy(reused.resource.texture, commands: consumer, output: output, offset: 0)
                    try copy(repaired.resource.texture, commands: consumer, output: output, offset: 4096)
                    try complete(consumer)
                    let red = block([0x3c00, 0, 0, 0x3c00])
                    let green = block([0, 0x3c00, 0, 0x3c00])
                    let blue = block([0, 0, 0x3c00, 0x3c00])
                    let expected = red + green + sourceGreen + (reject ? blue : green) + Data(count: 4096)
                    let actual = Data(bytes: pointer, count: output.length)
                    let changed = zip(actual, expected).filter { $0 != $1 }.count
                    if let path = ProcessInfo.processInfo.environment["VUI_PREPARED_ENCODER_FAILURE_CAPTURE_DIRECTORY"] {
                        let folder = URL(fileURLWithPath: path)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        let name = (level ? "levels-" : "copy-") + (deferred ? "deferred-" : "inline-") + (reject ? "rejected" : "control")
                        try actual.write(to: folder.appendingPathComponent(name + ".rgba"))
                        let metadata: [String: Any] = ["rejected": reject, "level": level, "deferred": deferred, "producerInvalid": first.hasInvalidResults,
                            "producerReturnedPrepared": attemptedSuccess, "producerEncoderAttempts": producer.descriptors.count - initialAttempts,
                            "producerEncoders": producer.encoders.count - initialEncoders, "consumerEncoders": consumer.descriptors.count,
                            "validSiblingReused": reused.resource === valid.resource,
                            "failedStorageReused": repaired.resource.texture === rejectedTarget,
                            "readySourcePixelsPreserved": actual.subdata(in: 8192..<(8192 + sourceGreen.count)) == sourceGreen,
                            "producerGPUCompletionSucceeded": true, "changedBytes": changed]
                        try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys, .prettyPrinted])
                            .write(to: folder.appendingPathComponent(name + ".json"))
                    }
                    XCTAssertEqual(actual, expected, "rejected=\(reject), changed=\(changed)")
                    withExtendedLifetime((shaders, caches, owner, first, second, attempted)) {}
                }
            }
        }
    }
}
