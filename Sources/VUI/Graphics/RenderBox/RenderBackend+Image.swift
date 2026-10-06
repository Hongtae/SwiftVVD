//
//  File: RenderBackend+Image.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RenderBackend {
    // Image callbacks publish a complete recording before allocating a GPU
    // receiver. The receiver is execution state and never escapes to callbacks.
    static func rasterizeImage(_ contents: any RBDisplayListContents,
                               inputs: GraphicsContext.DrawingInputs,
                               environment: EnvironmentValues,
                               commandQueue: CommandQueue,
                               prefersMask: Bool) -> ImageTexture? {
        guard let commands = commandQueue.makeCommandBuffer(),
              let ready = commandQueue.device.makeSemaphore(),
              let rendering = encodeImage(contents, inputs: inputs, environment: environment,
                                          commandBuffer: commands, prefersMask: prefersMask) else { return nil }
        defer { withExtendedLifetime(rendering.receiver) {} }
        let texture = rendering.texture
        // Raster resources may outlive the receiver and cross queues. Retain
        // the producer dependency with the image without waiting on the CPU.
        commands.encodeSignalSemaphore(ready, value: 1)
        let image = ImageTexture(texture, ready: ready, producer: commandQueue)
        commands.addCompletedHandler { [weak image] _ in image?.completeProduction() }
        guard commands.commit() else { return nil }
        return image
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
        guard let backend = makeRoot(resolution: inputs.viewport.size, commandBuffer: commandBuffer),
              let receiver = GraphicsContext(sceneResources: inputs.sceneResources,
                                             environment: environment,
                                             viewport: inputs.viewport,
                                             contentOffset: .zero,
                                             contentScaleFactor: inputs.contentScaleFactor,
                                             backend: backend) else { return nil }
        receiver.clear(with: .clear)
        contents.draw(in: receiver)
        let texture: Texture
        if prefersMask {
            guard let mask = receiver._resolveMaskTexture(receiver.deviceResources.defaultMaskTexture,
                                                         receiver.backdrop, opacity: 1, inverse: false)
            else { return nil }
            texture = mask
        } else {
            // Complete all encoding before either submission or readiness signals.
            texture = receiver.backdrop
        }
        return (receiver, texture)
    }

    private static func commitAndWait(_ commandBuffer: CommandBuffer,
                                      timeout: TimeInterval) -> Bool {
        let condition = NSCondition()
        var completed = false
        commandBuffer.addCompletedHandler { _ in
            condition.lock()
            completed = true
            condition.broadcast()
            condition.unlock()
        }
        condition.lock()
        defer { condition.unlock() }
        guard commandBuffer.commit() else { return false }
        let deadline = Date(timeIntervalSinceNow: timeout)
        while !completed {
            if !condition.wait(until: deadline) {
                Log.error("Timed out while rendering a CPU image.")
                return false
            }
        }
        return true
    }
}
