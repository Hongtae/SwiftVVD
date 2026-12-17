//
//  File: RenderBackend+Image.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Synchronization
import VVD

extension RenderBackend {
    private static func isSingleLevelImage(_ texture: Texture) -> Bool {
        texture.type == .type2D && texture.mipmapCount == 1 &&
            texture.arrayLength == 1 && texture.sampleCount == 1
    }

    static func isSingleLevelRGBA8(_ texture: Texture?) -> Bool {
        guard let texture else { return false }
        return texture.pixelFormat == .rgba8Unorm && isSingleLevelImage(texture)
    }

    static func usesSRGB8LinearFiltering(_ texture: Texture?,
                                         interpolation: Image.Interpolation) -> Bool {
        guard let texture, interpolation != .none else { return false }
        return (texture.pixelFormat == .rgba8Unorm_srgb || texture.pixelFormat == .bgra8Unorm_srgb)
            && isSingleLevelImage(texture)
    }

    static func usesRGBA8LinearFiltering(_ texture: Texture?,
                                         interpolation: Image.Interpolation = .low) -> Bool {
        interpolation != .none && isSingleLevelRGBA8(texture)
    }

    // This image-output adapter selects only the encoded RGB targets supported
    // by this receiver. A supplied Surface has its own format and color policy.
    struct ImageOutput {
        let mode: RBColorMode
        let format: PixelFormat
        let renderFormat: PixelFormat
        let isOpaque: Bool
        let imageHeadroom: SIMD2<Float16>

        init?(info: RBColorInfo?, headroomLimit: Float = 1, options: RasterizationOptions? = nil) {
            var mode = RBColorMode()
            if let options, options.colorMode != .nonLinear {
                mode.workingColorSpace = .linearSRGB
                mode.colorSpace = .linearSRGB
                if options.colorMode == .extendedLinear { mode.component = .floating }
            }
            if let info { mode.include(info, headroomLimit: headroomLimit) }
            switch mode.component {
            case .normalized8: format = .rgba8Unorm
            case .normalized16, .extended, .floating: format = .rgba16Float
            default: return nil
            }
            renderFormat = mode.workingColorSpace == .linearSRGB && format == .rgba8Unorm
                ? .bgra8Unorm_srgb : format
            isOpaque = options?.isOpaque == true
            self.mode = mode
            let headroom = info?.headroom ?? 0
            self.imageHeadroom = SIMD2(headroom == 0 ? 1 : headroom, 0)
        }
    }

    func prepareImageTexture(_ image: ImageTexture, texture: Texture? = nil) -> RBTexture? {
        renderFrame.withQueueContext {
            guard let cache = device.textureCache(image, create: true) else { return nil }
            if image.bitmapSource != nil {
                guard let resource = cache.prepareBitmap(in: renderFrame, commands: commandBuffer)
                    ?? device.invalidTexture(on: commandBuffer) else { return nil }
                _ = renderFrame.textureID(resource)
                return resource
            }
            guard let texture = texture ?? image.texture(for: commandBuffer) else { return nil }
            let resource = cache.prepare(texture)
            _ = renderFrame.textureID(resource)
            return resource
        }
    }

    func prepareImageTexture(_ image: RBFill.Image, receiving: RBAffineTransform,
                             workingColor: RBColorSpace) -> RBTexture? {
        finish()
        let params = RBRenderParams(frame: renderFrame, commandBuffer: commandBuffer,
            deviceResources: deviceResources, uploadBufferArena: uploadBufferArena,
            format: renderTargets.colorFormat,
            size: SIMD2(Int32(renderTargets.width), Int32(renderTargets.height)),
            colorSpace: renderTargets.colorSpace, workingColorSpace: workingColor)
        return device.withQueueContext {
            let resource: RBTexture
            if let prepared = image.prepare(params, receiving: receiving) {
                resource = prepared.resource
            } else {
                guard case let .texture(source) = image.image.contents, source.bitmapSource != nil,
                      let fallback = device.invalidTexture(on: commandBuffer) else { return nil }
                resource = fallback
            }
            _ = renderFrame.textureID(resource)
            return resource
        }
    }

    // Image callbacks publish a complete recording before allocating a GPU
    // receiver. The receiver is execution state and never escapes to callbacks.
    static func rasterizeImage(_ contents: any RBDisplayListContents,
                               inputs: GraphicsContext.DrawingInputs,
                               environment: EnvironmentValues,
                               commandQueue: CommandQueue,
                               prefersMask: Bool, options: RasterizationOptions? = nil) -> ImageTexture? {
        guard let provider = RBImageProvider(contents: contents, size: inputs.viewport.size,
                                            device: inputs.renderDevice ?? RBDevice.sharedDevice(commandQueue.device),
                                            options: options)
        else { return nil }
        provider.startRendering(inputs: inputs, environment: environment,
                                commandQueue: commandQueue, prefersMask: prefersMask,
                                asynchronous: !provider.device.rbDevice.isOnQueue)
        // Header admission is independent of backing preparation. The actual
        // receiving Frame or external texture consumer owns any required wait.
        return provider.makeImage()
    }

    // CPU image consumers wait for this completed rendering before requesting
    // a staging copy. The frontend list is already published at this boundary.
    static func readImage(_ contents: any RBDisplayListContents,
                          inputs: GraphicsContext.DrawingInputs,
                          environment: EnvironmentValues,
                          commandQueue: CommandQueue,
                          deviceContext: GraphicsDeviceContext,
                          timeout: TimeInterval) -> VVD.Image? {
        guard let commands = commandQueue.makeCommandBuffer(),
              let rendering = encodeImage(contents, inputs: inputs, environment: environment,
                                          commandBuffer: commands, prefersMask: false) else { return nil }
        defer { withExtendedLifetime(rendering.receiver) {} }
        if rendering.receiver.drawingBackend.renderFrame.hasInvalidResults {
            do {
                try commands.commit()
            } catch {
                Log.error("Command submission failed: \(error)")
            }
            return nil
        }
        let texture = rendering.texture
        guard commitAndWait(commands, timeout: timeout), !Task.isCancelled,
              let staging = deviceContext.makeCPUAccessible(texture: texture) else { return nil }
        return VVD.Image.fromTexture(buffer: staging, width: texture.width,
                                     height: texture.height, pixelFormat: texture.pixelFormat)
    }

    private static func encodeImage(_ contents: any RBDisplayListContents,
                                    inputs: GraphicsContext.DrawingInputs,
                                    environment: EnvironmentValues,
                                    commandBuffer: CommandBuffer,
                                    prefersMask: Bool) -> (receiver: GraphicsContext, texture: Texture)? {
        let published = (contents as? RBMovedDisplayListContents)?.contents
        guard let output = ImageOutput(info: published?.rootLayer.colorInfo),
              let targets = RenderTargetSet(device: commandBuffer.device,
                  resolution: inputs.viewport.size, colorFormat: output.format,
                  colorSpace: output.mode.colorSpace) else { return nil }
        return encodeImage(contents, inputs: inputs, environment: environment,
                           commandBuffer: commandBuffer, prefersMask: prefersMask,
                           output: output, targets: targets)
    }

    static func encodeImage(_ contents: any RBDisplayListContents,
                            inputs: GraphicsContext.DrawingInputs,
                            environment: EnvironmentValues,
                            commandBuffer: CommandBuffer,
                            prefersMask: Bool,
                            output: ImageOutput,
                            targets: RenderTargetSet,
                            frame: RBRenderFrame? = nil,
                            previousOutput: Texture? = nil) -> (receiver: GraphicsContext, texture: Texture)? {
        let published = (contents as? RBMovedDisplayListContents)?.contents
        guard let backend = makeRoot(renderTargets: targets, commandBuffer: commandBuffer,
                                     renderFrame: frame),
              let receiver = GraphicsContext(sceneResources: inputs.sceneResources,
                                             environment: environment,
                                             viewport: inputs.viewport,
                                             contentOffset: .zero,
                                             contentScaleFactor: inputs.contentScaleFactor,
                                             backend: backend) else { return nil }
        return backend.renderFrame.withQueueContext {
            guard receiver.clear(with: .clear) else { return nil }
            var result = RBDisplayList.RenderResult.rejected
            // Linear targets use the receiver that checks each paint and blend
            // against the destination format before preparing a root task.
            if let published, published.profile.rawValue != 0, output.mode.workingColorSpace == .sRGB {
                receiver.finish()
                let target = backend.renderTargets.backdrop
                let params = RBRenderParams(frame: backend.renderFrame, commandBuffer: commandBuffer,
                    deviceResources: backend.deviceResources, uploadBufferArena: backend.uploadBufferArena,
                    format: target.pixelFormat, size: SIMD2(Int32(target.width), Int32(target.height)),
                    colorSpace: backend.renderTargets.colorSpace,
                    workingColorSpace: output.mode.workingColorSpace)
                result = RBDisplayList.render(published, params: params, textureFactory: { target })
            }
            switch result {
            case .rendered, .incomplete:
                // Encoder loss drops its commands; the image can still publish surviving pixels.
                break
            case .rejected:
                contents.draw(in: receiver)
            case .failed:
                guard backend.renderFrame.hasInvalidResults else { return nil }
                receiver.finish()
                return (receiver, backend.renderTargets.backdrop)
            }
            let texture: Texture
            if prefersMask {
                guard let mask = receiver._resolveMaskTexture(receiver.deviceResources.defaultMaskTexture,
                                                             receiver.backdrop, opacity: 1, inverse: false,
                                                             destination: previousOutput)
                else { return nil }
                texture = mask
            } else {
                // Complete all encoding before either submission or readiness signals.
                let rendered = receiver.backdrop
                if output.renderFormat != output.format || output.isOpaque {
                    guard let resolved = backend.resolveImageOutput(rendered, output: output,
                                                                    viewport: inputs.viewport,
                                                                    previousOutput: previousOutput) else { return nil }
                    texture = resolved
                } else {
                    texture = rendered
                }
            }
            return (receiver, texture)
        }
    }

    // Publish the bitmap after blending. An opaque bitmap ignores stored alpha
    // even where a copy or clear operation replaced the entire pixel.
    private func resolveImageOutput(_ source: Texture, output: ImageOutput, viewport: CGRect,
                                    previousOutput: Texture?) -> Texture? {
        let target: Texture
        if let previousOutput {
            // Retry writes the backing already published to scheduled consumers.
            target = previousOutput
        } else {
            guard let texture = commandBuffer.device.makeTexture(descriptor: .init(
                textureType: .type2D, pixelFormat: output.format,
                width: source.width, height: source.height, usage: [.sampled, .renderTarget, .copySource]))
            else { return nil }
            target = texture
        }
        guard let pass = beginRenderPass(viewport: viewport, renderTarget: target,
            loadAction: .clear, clearColor: BackendColor(0, 0, 0, 1), useStencil: false, useMSAA: false)
        else { return nil }
        defer { pass.end() }
        var blend = BlendState.opaque
        if output.isOpaque { blend.writeMask = [.red, .green, .blue] }
        // Sampling the sRGB attachment decodes its stored RGB. Encode straight
        // color before premultiplying for publication in the 8-bit linear bitmap.
        let shader: _Shader = source.pixelFormat == .bgra8Unorm_srgb ? .filterLinearToSrgb : .image
        return encodeDrawCommand(renderPass: pass, shader: shader, stencil: .ignore,
            vertices: fullTextureVertices(), texture: source, blendState: blend) ? target : nil
    }

    private static func commitAndWait(_ commandBuffer: CommandBuffer,
                                      timeout: TimeInterval) -> Bool {
        let condition = NSCondition()
        let completion = Mutex((finished: false, error: Optional<CommandBufferError>.none))
        commandBuffer.addCompletedHandler { _, error in
            condition.lock()
            completion.withLock { $0 = (true, error) }
            condition.broadcast()
            condition.unlock()
        }
        condition.lock()
        defer { condition.unlock() }
        do {
            try commandBuffer.commit()
        } catch {
            Log.error("Command submission failed: \(error)")
            return false
        }
        let deadline = Date(timeIntervalSinceNow: timeout)
        while !completion.withLock({ $0.finished }) {
            if !condition.wait(until: deadline) {
                Log.error("Timed out while rendering a CPU image.")
                return false
            }
        }
        if let error = completion.withLock({ $0.error }) {
            Log.error("CPU image rendering failed: \(error)")
            return false
        }
        return true
    }
}
