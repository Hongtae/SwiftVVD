//
//  File: RenderTargetSet.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

class RenderTargetSet {
    var source: Texture     // blend source, temporary
    var backdrop: Texture   // output (swap with composited)
    var composited: Texture // composited output
    var temporary: Texture  // temporary buffer for iteration (blur)
    let stencilBuffer: Texture

    var renderTargetMSAA: Texture?
    private(set) var stencilBufferMSAA: Texture?
    let msaaSampleCount = 4

    var width: Int { backdrop.width }
    var height: Int { backdrop.height }
    var dimensions: (Int, Int, Int) { (self.width, self.height, 1) }

    var colorFormat: PixelFormat { backdrop.pixelFormat }
    var depthFormat: PixelFormat { stencilBuffer.pixelFormat }
    // Every color role keeps the same sample encoding across swaps and
    // precision promotion, independently of its current pixel format.
    let colorSpace: RBColorSpace

    convenience init?(device: GraphicsDevice, resolution: CGSize, colorFormat: PixelFormat,
                      colorSpace: RBColorSpace? = nil) {
        let width = Int(resolution.width.rounded())
        let height = Int(resolution.height.rounded())
        guard width > 0, height > 0 else {
            Log.error("Invalid resolution")
            return nil
        }
        self.init(device: device, width: width, height: height,
                  colorFormat: colorFormat, colorSpace: colorSpace)
    }

    init?(device: GraphicsDevice, width: Int, height: Int, colorFormat: PixelFormat = .rgba8Unorm,
          colorSpace: RBColorSpace? = nil) {
        self.colorSpace = colorSpace ?? RBRenderParams.defaultColorSpace(for: colorFormat)
        let makeRenderTarget = {
            (format: PixelFormat, usage: TextureUsage) -> Texture? in
            device.makeTexture(
                descriptor: TextureDescriptor(textureType: .type2D,
                                              pixelFormat: format,
                                              width: width,
                                              height: height,
                                              usage: usage))
        }
        let usage: TextureUsage = [.renderTarget, .sampled, .copySource]
        if let renderTarget = makeRenderTarget(colorFormat, usage) {
            self.source = renderTarget
        } else { return nil }
        if let renderTarget = makeRenderTarget(colorFormat, usage) {
            self.backdrop = renderTarget
        } else { return nil }
        if let renderTarget = makeRenderTarget(colorFormat, usage) {
            self.composited = renderTarget
        } else { return nil }
        if let renderTarget = makeRenderTarget(colorFormat, usage) {
            self.temporary = renderTarget
        } else { return nil }
        if let renderTarget = device.makeTransientRenderTarget(
            type: .type2D,
            pixelFormat: .stencil8,
            width: width, height: height, depth: 1, sampleCount: 1) {
            self.stencilBuffer = renderTarget
        } else { return nil }
    }

    func multisampleColorTarget(for target: Texture) -> Texture? {
        if let cached = renderTargetMSAA, cached.pixelFormat == target.pixelFormat,
           cached.width == target.width, cached.height == target.height { return cached }
        renderTargetMSAA = makeMultisampleTarget(for: target, format: target.pixelFormat)
        return renderTargetMSAA
    }

    func multisampleStencilTarget(for target: Texture) -> Texture? {
        if let cached = stencilBufferMSAA,
           cached.width == target.width, cached.height == target.height { return cached }
        stencilBufferMSAA = makeMultisampleTarget(for: target, format: .stencil8)
        return stencilBufferMSAA
    }

    private func makeMultisampleTarget(for target: Texture, format: PixelFormat) -> Texture? {
        target.device.makeTransientRenderTarget(type: .type2D, pixelFormat: format,
            width: target.width, height: target.height, depth: 1, sampleCount: msaaSampleCount)
    }

    func switchSourceToComposited() {
        let tmp = self.source
        self.source = self.composited
        self.composited = tmp
    }

    func switchSourceToBackdrop() {
        let tmp = self.source
        self.source = self.backdrop
        self.backdrop = tmp
    }

    func switchCompositedToBackdrop() {
        let tmp = self.composited
        self.composited = self.backdrop
        self.backdrop = tmp
    }

    func switchTemporaryToSource() {
        let tmp = self.temporary
        self.temporary = self.source
        self.source = tmp
    }

    func switchTemporaryToComposited() {
        let tmp = self.temporary
        self.temporary = self.composited
        self.composited = tmp
    }

    func switchTemporaryToBackdrop() {
        let tmp = self.temporary
        self.temporary = self.backdrop
        self.backdrop = tmp
    }
}
