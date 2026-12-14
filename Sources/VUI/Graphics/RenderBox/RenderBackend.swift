//
//  File: RenderBackend.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

// GPU encoding resources have a separate lifetime from value-state copies.
// A new render target needs its own bindings; copies within that target
// continue using the same arena and encoder resources.
final class RenderBackend {
    let device: RBDevice.Device
    let renderFrame: RBRenderFrame
    private(set) var renderPass: RBRenderPass?
    private var queuedPublications: [(CGRect?) -> Void] = []
    private(set) var hasQueuedFilterInput = false
    // Local to this target set. An unavailable encoder in an empty layer
    // must not turn its initial clear into a successful draw.
    private(set) var hasDroppedCommands = false
    var hasExtendedFilterInput = false
    // Draw-local coordinate operands. Keep their composition order at each
    // consumer; precomposing a shared matrix changes floating-point rounding.
    struct DrawingCoordinates {
        let transform: CGAffineTransform
        let viewTransform: CGAffineTransform
        let viewport: CGRect
        let contentOffset: CGPoint
        let contentScaleFactor: CGFloat
        let userToDeviceScale: CGFloat
    }

    // Only unsupported geometry may try another renderer. A resource
    // failure consumes the selected draw without submitting another paint.
    enum PaintResult {
        case unsupported, encoded, empty, failed

        var succeeded: Bool { self == .encoded || self == .empty }
    }

    struct FilterReceiver {
        let viewport: CGRect
        let viewTransform: CGAffineTransform
        let contentOffset: CGPoint
        let fragmentOutputOffset: CGPoint
    }
    // Input padding changes texture extent, not the receiving output pass.
    var customFilterReceiver: FilterReceiver?
    struct StyleRasterReceiver {
        let coordinates: DrawingCoordinates
        let size: SIMD2<Int>
    }
    // A final Style belongs to the receiving pass, independently of
    // the temporary allocation used to generate its filtered source.
    var styleRasterReceiver: StyleRasterReceiver?
    // A padded filter target retains the receiving pass's pixel basis for
    // fragment-output operations, independently of shader user positions.
    var fragmentOutputOffset = CGPoint.zero
    var copiesLayerContents = false
    // Alpha-only layers retain floating-point input precision even when
    // their parent ultimately writes a normalized color target.
    var discardsColor = false
    let usesSuppliedColorFormat: Bool
    let initialColorFormat: PixelFormat
    let colorInfo: RenderColorInfo
    private var colorMatrixBindings: ShaderBindingSet?
    let renderTargets: RenderTargetSet
    var commandBuffer: CommandBuffer { renderFrame.commandBuffer! }
    let deviceResources: RenderDeviceResources
    let uploadBufferArena: RenderUploadBufferArena
    let pathGeometryScratch: StencilPathGeometryScratch
    let bindingSet1: ShaderBindingSet
    let bindingSet2: ShaderBindingSet

    init?(renderTargets: RenderTargetSet,
          commandBuffer: CommandBuffer, renderFrame: RBRenderFrame?,
          device: RBDevice.Device? = nil, usesSuppliedColorFormat: Bool = true,
          uploadBufferArena: RenderUploadBufferArena?,
          pathGeometryScratch: StencilPathGeometryScratch?, colorInfo: RenderColorInfo? = nil) {
        guard let deviceResources = RenderDeviceResources.sharedInstance(
            commandQueue: commandBuffer.commandQueue,
            renderDevice: renderFrame?.device ?? device
        ), let bindingSet1 = deviceResources.makeBindingSet1(),
           let bindingSet2 = deviceResources.makeBindingSet2() else {
            Log.error("Failed to create drawing backend bindings.")
            return nil
        }
        let device = renderFrame?.device ?? device ?? deviceResources.renderDevice
        guard let graphicsDevice = device.graphicsDevice,
              (graphicsDevice as AnyObject) === (commandBuffer.device as AnyObject),
              renderFrame == nil ||
                (renderFrame?.commandBuffer as AnyObject?) === (commandBuffer as AnyObject) else {
            Log.error("The render frame belongs to a different graphics device or command buffer.")
            return nil
        }
        guard deviceResources.prepareDefaultMask(on: commandBuffer) else { return nil }
        self.device = device
        self.renderFrame = renderFrame ?? RBRenderFrame(device: device, commandBuffer: commandBuffer)
        self.renderTargets = renderTargets
        self.usesSuppliedColorFormat = usesSuppliedColorFormat
        self.initialColorFormat = renderTargets.colorFormat
        self.colorInfo = colorInfo ?? RenderColorInfo()
        self.deviceResources = deviceResources
        self.uploadBufferArena = uploadBufferArena ?? RenderUploadBufferArena(frame: self.renderFrame)
        precondition(self.uploadBufferArena.frame === self.renderFrame)
        self.pathGeometryScratch = pathGeometryScratch ?? StencilPathGeometryScratch()
        self.bindingSet1 = bindingSet1
        self.bindingSet2 = bindingSet2
    }

    func queuedRenderPass(viewport: CGRect,
                          extraAttachments: RBRenderPass.ExtraAttachments = [],
                          recordsBackdropBounds: Bool = true) -> RBRenderPass? {
        if let renderPass { return renderPass }
        let pass = RBRenderPass(frame: renderFrame,
                                commandBuffer: commandBuffer,
                                backdrop: renderTargets.backdrop,
                                viewport: viewport,
                                deviceResources: deviceResources,
                                uploadBufferArena: uploadBufferArena,
                                extraAttachments: extraAttachments,
                                encodingStatus: .init(),
                                recordsBackdropBounds: recordsBackdropBounds)
        if pass == nil { hasDroppedCommands = true }
        renderPass = pass
        return pass
    }

    // A nil restriction means every command reached its destination. After
    // an encoder failure only completed backdrop writes can contribute.
    func afterEncoding(_ pass: RBRenderPass, publish: @escaping (CGRect?) -> Void) {
        precondition(pass === renderPass && pass.recordsBackdropBounds)
        queuedPublications.append(publish)
    }

    func finish() {
        let pass = renderPass
        renderPass = nil
        pass?.finish()
        renderFrame.endEncoding()
        guard let pass, let status = pass.encodingStatus else { return }
        if status.droppedCommands { hasDroppedCommands = true }
        guard pass.recordsBackdropBounds else { return }
        let written = status.encodedBounds
        if hasExtendedFilterInput && !written.isNull { hasQueuedFilterInput = true }
        let restriction = status.droppedCommands ? written : nil
        for publish in queuedPublications { publish(restriction) }
        queuedPublications.removeAll(keepingCapacity: true)
    }

    @discardableResult
    func clear(color: BackendColor) -> Bool {
        finish()
        // This adapter owns a complete target set, including pixels outside
        // the logical viewport that filters may sample. Task-local clearing
        // instead submits its explicit Bounds directly to the receiving pass.
        let target = renderTargets.backdrop
        let fullViewport = CGRect(x: 0, y: 0, width: target.width, height: target.height)
        guard let pass = queuedRenderPass(viewport: fullViewport, recordsBackdropBounds: false) else { return false }
        let color = color.float4
        let filled = pass.fill(SIMD4(color.0, color.1, color.2, color.3),
                               bounds: RBBounds(RBRect(fullViewport)))
        finish()
        hasQueuedFilterInput = false
        // A queued clear must reach the encoder before the target can be sampled.
        guard filled, pass.encodingStatus?.droppedCommands == false else {
            Log.error("Failed to clear drawing region.")
            return false
        }
        hasDroppedCommands = false
        return true
    }

    func beginRenderPass(viewport: CGRect,
                         renderTarget: Texture,
                         loadAction: RenderPassAttachmentLoadAction,
                         clearColor: BackendColor,
                         useStencil: Bool,
                         useMSAA: Bool) -> RenderCommandPass? {
        let useMSAA = useMSAA && loadAction != .load

        let colorAttachment: RenderPassColorAttachmentDescriptor
        if useMSAA {
            guard let msaaTarget = renderTargets.multisampleColorTarget(for: renderTarget) else {
                hasDroppedCommands = true
                return nil
            }
            colorAttachment = RenderPassColorAttachmentDescriptor(
                renderTarget: msaaTarget,
                loadAction: .clear,
                storeAction: .dontCare,
                resolveTarget: renderTarget,
                clearColor: clearColor.anyColor)
        } else {
            colorAttachment = RenderPassColorAttachmentDescriptor(
                renderTarget: renderTarget,
                loadAction: loadAction,
                storeAction: .store,
                clearColor: clearColor.anyColor)
        }

        var descriptor = RenderPassDescriptor(colorAttachments: [colorAttachment])
        if useStencil {
            let stencil: Texture
            if useMSAA {
                guard let target = renderTargets.multisampleStencilTarget(for: renderTarget) else {
                    hasDroppedCommands = true
                    return nil
                }
                stencil = target
            } else {
                stencil = renderTargets.stencilBuffer
            }
            descriptor.depthStencilAttachment = RenderPassDepthStencilAttachmentDescriptor(
                renderTarget: stencil, loadAction: .clear, storeAction: .dontCare, clearStencil: 0)
        }
        let sampleCount = useMSAA ? self.renderTargets.msaaSampleCount : 1
        return self.beginRenderPass(descriptor: descriptor,
                                    viewport: viewport,
                                    sampleCount: sampleCount)
    }

    func beginRenderPass(descriptor: RenderPassDescriptor,
                         viewport: CGRect,
                         sampleCount: Int = 1) -> RenderCommandPass? {
        finish()
        let pass = RenderCommandPass(commandBuffer: commandBuffer,
                                     descriptor: descriptor,
                                     viewport: viewport,
                                     sampleCount: sampleCount)
        if pass == nil { hasDroppedCommands = true }
        return pass
    }

    @discardableResult
    func encodeDrawCommand(renderPass: RenderCommandPass,
                           shader: _Shader,
                           stencil: _Stencil,
                           vertices: [_Vertex],
                           texture: Texture?,
                           blendState: BlendState,
                           fragmentConstants: UnsafeRawBufferPointer? = nil,
                           bindsTexture: Bool = false,
                           bindings: ShaderBindingSet? = nil) -> Bool {
        guard !bindsTexture || texture != nil ||
              deviceResources.device.features.contains(.nullResourceBindings) else { return false }

        guard let vertexBuffer = prepareDraw(renderPass: renderPass, shader: shader,
                                             stencil: stencil, vertices: vertices,
                                             blendState: blendState) else { return false }
        let encoder = renderPass.encoder
        if let fragmentConstants {
            encoder.pushConstant(stages: .fragment, offset: 0,
                                 data: fragmentConstants)
        }
        if let bindings {
            encoder.setResource(bindings, index: 0)
        } else if texture != nil || bindsTexture {
            self.bindingSet1.setTexture(texture, binding: 0)
            encoder.setResource(self.bindingSet1, index: 0)
        }

        renderPass.drawTriangles(vertexBuffer, count: vertices.count)
        return true
    }

    // The caller binds shader-specific resources after a successful upload.
    // The arena is shared across a frame. Attribute a missing upload to
    // the target that requested it, so a later layer can still draw.
    func upload<T>(_ values: [T]) -> RBBufferRegion? {
        let region = uploadBufferArena.copy(values)
        if region == nil && !values.isEmpty { hasDroppedCommands = true }
        return region
    }

    func upload(_ bytes: UnsafeRawBufferPointer,
                alignment: Int = RenderUploadBufferArena.allocationAlignment,
                transport: Bool = false) -> RBBufferRegion? {
        let region = transport ? uploadBufferArena.copyTransport(bytes, alignment: alignment) :
            uploadBufferArena.copy(bytes, alignment: alignment)
        if region == nil && !bytes.isEmpty { hasDroppedCommands = true }
        return region
    }

    // The frame caches states for all of its targets. A failed lookup drops
    // a draw only on the target that requested it.
    func pipeline(for pass: RenderCommandPass, shader: _Shader,
                  blendState: BlendState) -> RenderPipelineState? {
        let pipeline = deviceResources.renderState(frame: renderFrame, shader: shader,
            colorFormat: pass.colorFormat, depthFormat: pass.depthFormat,
            blendState: blendState, sampleCount: pass.sampleCount)
        if pipeline == nil { hasDroppedCommands = true }
        return pipeline
    }

    func depthStencilState(_ stencil: _Stencil) -> DepthStencilState? {
        let state = deviceResources.depthStencilState(stencil)
        if state == nil { hasDroppedCommands = true }
        return state
    }

    func prepareDraw(renderPass: RenderCommandPass, shader: _Shader, stencil: _Stencil,
                     vertices: [_Vertex], blendState: BlendState) -> RBBufferRegion? {
        assert(shader != .stencil)
        guard !vertices.isEmpty else { return nil }
        guard let renderState = pipeline(for: renderPass, shader: shader, blendState: blendState) else {
            Log.err("RenderBackend error: deviceResources.renderState failed.")
            return nil
        }
        guard let depthState = depthStencilState(stencil) else {
            Log.err("RenderBackend error: deviceResources.depthStencilState failed.")
            return nil
        }
        guard let vertexBuffer = upload(vertices) else {
            Log.err("RenderBackend error: _makeBuffer failed.")
            return nil
        }

        let encoder = renderPass.encoder
        encoder.setRenderPipelineState(renderState)
        encoder.setDepthStencilState(depthState)
        return vertexBuffer
    }

    func makeColorInputBindings() -> ShaderBindingSet? {
        if colorMatrixBindings == nil {
            colorMatrixBindings = deviceResources.makeColorMatrixBindings()
        }
        guard let bindings = colorMatrixBindings,
              let buffer = colorInfo.makeBuffer(device: commandBuffer.device) else { return nil }
        bindings.setBuffer(buffer, offset: 0, length: 16, binding: 1)
        return bindings
    }
}
