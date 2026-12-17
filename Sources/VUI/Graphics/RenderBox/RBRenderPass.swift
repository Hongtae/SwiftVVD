//
//  File: RBRenderPass.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Synchronization
import VVD

final class RBRenderPass {
    // A single prepared draw can span packed, root and intermediate passes.
    // Its queues share this result without retaining the Frame or task arena.
    final class EncodingStatus: Sendable {
        private let failed = Atomic<Bool>(false)
        private let backdropBounds = Mutex<CGRect>(.null)
        var encodedBounds: CGRect { backdropBounds.withLock { $0 } }

        func includeBackdrop(_ bounds: CGRect) {
            backdropBounds.withLock { $0 = $0.union(bounds) }
        }

        var droppedCommands: Bool { failed.load(ordering: .acquiring) }

        func failEncoding() { failed.store(true, ordering: .releasing) }
    }

    enum InitialState: UInt8 {
        case preserve = 1
        case clear = 2
    }
    struct ExtraAttachments: OptionSet {
        let rawValue: UInt8
        static let coverage = Self(rawValue: 1)
        static let layer = Self(rawValue: 2)
        static let stencil = Self(rawValue: 4)
        static let depth = Self(rawValue: 8)
        static let depthStencil: Self = [.depth, .stencil]
    }
    enum Attachment: Int {
        case backdrop, coverage, layer, depthStencil
    }
    struct AttachmentData {
        var owner: RBTexture.Owner?
        var pixelFormat: PixelFormat
        var mipLevel: UInt32 = 0
        var makeAliasable: Bool

        init(_ owner: RBTexture.Owner? = nil, makeAliasable: Bool = false) {
            self.owner = owner
            self.pixelFormat = owner?.resource.texture.pixelFormat ?? .invalid
            self.makeAliasable = makeAliasable
        }
    }
    let frame: RBRenderFrame
    // A detached pending pass can outlive all of its drawing contexts.
    // Its frame and encoder state borrow this owner while encoding.
    let device: RBDevice.Device
    let descriptor: RenderCommandPass.Descriptor
    let encodingStatus: EncodingStatus?
    let recordsBackdropBounds: Bool
    private(set) var attachments: InlineArray<4, AttachmentData>
    var backdropResource: RBTexture { attachments[0].owner!.resource }
    var colorFormat: PixelFormat { attachments[0].pixelFormat }
    var coverageFormat: PixelFormat { attachments[1].pixelFormat }
    var layerFormat: PixelFormat { attachments[2].pixelFormat }
    var depthFormat: PixelFormat { attachments[3].pixelFormat }
    var initialState: InitialState
    var hasPendingEncoding = false
    // A published descriptor can still have readers after a final flush has
    // cleared the producer pending bit. Fresh descriptors have none.
    var descriptorWasPublished = false
    private(set) var isFinished = false
    let deviceResources: RenderDeviceResources
    private let uploadBufferArena: RenderUploadBufferArena
    let viewport: CGRect
    var bounds: RBBounds
    var depth: Float = 1
    var scale: Float = 0
    var clipDepthState: RBDepthState = .none
    let colorSpace: RBColorSpace
    var blendsThresholdInput = false
    private(set) var outputAttachment = 0
    private(set) var snapsLayerEllipseCoverage = false
    private var thresholdPredecessors: [(plane: RBThresholdNeighborCoverage.Plane, opaque: Bool)]?
    var queue: RBRenderQueue?
    var readMask: UInt8 = 0
    var writeMask: UInt8 = 0
    var bufferBindings: InlineArray<5, RBRenderQueue.Operation.BufferOperand> = .init { _ in .init() }
    var textureBindings: InlineArray<3, RBRenderQueue.Operation.TextureOperand> = .init { _ in .init(identifier: 0, state: 0) }

    var commandBuffers: [RBRenderQueue.Operation.BufferOperand] {
        var count = 5
        while count > 0 && bufferBindings[count - 1].identifier == 0 { count -= 1 }
        return (0..<count).map { bufferBindings[$0] }
    }

    var commandTextures: [RBRenderQueue.Operation.TextureOperand] {
        var count = 3
        while count > 0 && textureBindings[count - 1].identifier == 0 { count -= 1 }
        return (0..<count).map { textureBindings[$0] }
    }

    init?(frame: RBRenderFrame, commandBuffer: CommandBuffer,
          backdrop: Texture, viewport: CGRect,
          deviceResources: RenderDeviceResources,
          uploadBufferArena: RenderUploadBufferArena,
          initialState: InitialState = .preserve,
          extraAttachments: ExtraAttachments = [],
          allocatesOptionalAttachments: Bool = true,
          colorSpace: RBColorSpace? = nil, backdropResource: RBTexture? = nil,
          encodingStatus: EncodingStatus? = nil, recordsBackdropBounds: Bool = false) {
        precondition((frame.commandBuffer as AnyObject?) === (commandBuffer as AnyObject))
        precondition(frame.device.graphicsDevice as AnyObject? === commandBuffer.device as AnyObject)
        guard let width = Int32(exactly: backdrop.width), let height = Int32(exactly: backdrop.height) else { return nil }
        let size = SIMD2(width, height)
        let resolvedColorSpace = colorSpace ?? RBRenderParams.defaultColorSpace(for: backdrop.pixelFormat)
        let attachment = backdropResource ?? RBTexture(texture: backdrop, colorSpace: resolvedColorSpace)
        if attachment.ownerContext == nil { attachment.ownerContext = frame.device }
        let backdropOwner = RBTexture.Owner(attachment)
        precondition(attachment.texture === backdrop)
        frame.device.withQueueContext { frame.useTexture(attachment) }
        func allocateAttachment(format: PixelFormat, colorSpace: RBColorSpace, usage: UInt8) -> RBTexture.Owner? {
            frame.device.withQueueContext {
                guard let allocation = frame.allocatePassAttachment(format: format, size: size,
                    colorSpace: colorSpace, usage: usage) else { return nil }
                let owner = RBTexture.Owner(allocation.resource)
                withExtendedLifetime(allocation) {
                    frame.useTexture(owner.resource)
                }
                return owner
            }
        }
        // Allocation policy may attempt optional storage as well. Required
        // request bits govern admission independently of those attempts.
        let layerFormat: PixelFormat = switch backdrop.pixelFormat {
        case .r8Unorm, .rg8Unorm: .bgra8Unorm
        case .r16Unorm, .rg16Unorm: .rgba16Unorm
        case .r16Float, .rg16Float, .rgb10a2Unorm, .bgr10a2Unorm,
             .rg11b10Float, .rgb9e5Float: .rgba16Float
        case .r32Float, .rg32Float: .rgba32Float
        default: backdrop.pixelFormat
        }
        let optionalAttachments = allocatesOptionalAttachments && frame.device.transientAttachmentMemory
        let coverage = optionalAttachments || extraAttachments.contains(.coverage)
            ? allocateAttachment(format: .rg16Float, colorSpace: .linearSRGB, usage: 4) : nil
        if coverage == nil && extraAttachments.contains(.coverage) { return nil }
        let layer = optionalAttachments || extraAttachments.contains(.layer)
            ? allocateAttachment(format: layerFormat, colorSpace: resolvedColorSpace, usage: 5) : nil
        // Optional storage failure stays on Frame while surviving tasks encode.
        if layer == nil && extraAttachments.contains(.layer) { return nil }
        let requiresDepthStencil = !extraAttachments.intersection(.depthStencil).isEmpty
        // Preserve depth ordering with ordinary attachment storage as well.
        let depthTarget = optionalAttachments || requiresDepthStencil || frame.device.defaultDepth
            ? allocateAttachment(format: depthStencilPixelFormat(frame.device.depthStencilFormat(
                depth: extraAttachments.contains(.depth), stencil: extraAttachments.contains(.stencil))),
                colorSpace: .sRGB, usage: 3) : nil
        if requiresDepthStencil && depthTarget == nil { return nil }
        self.attachments = .init { index in
            switch index {
            case 0: AttachmentData(backdropOwner)
            case 1: AttachmentData(coverage, makeAliasable: coverage != nil)
            case 2: AttachmentData(layer)
            default: AttachmentData(depthTarget, makeAliasable: depthTarget != nil)
            }
        }
        self.descriptor = RenderCommandPass.Descriptor(
            .init(colorAttachments: [
                .init(
                    renderTarget: backdrop,
                    loadAction: initialState == .clear ? .clear : .load,
                    storeAction: .store),
                .init(
                    renderTarget: coverage?.resource.texture,
                    loadAction: coverage == nil ? .dontCare : .clear,
                    storeAction: .dontCare),
                .init(
                    renderTarget: layer?.resource.texture,
                    loadAction: layer == nil ? .dontCare : .clear,
                    storeAction: .dontCare)
            ], depthStencilAttachment: .init(renderTarget: depthTarget?.resource.texture,
                loadAction: depthTarget == nil ? .dontCare : .clear, storeAction: .dontCare,
                clearDepth: 0, clearStencil: 0)))
        self.colorSpace = resolvedColorSpace
        self.encodingStatus = encodingStatus
        self.recordsBackdropBounds = recordsBackdropBounds
        self.frame = frame
        self.device = frame.device
        self.deviceResources = deviceResources
        self.uploadBufferArena = uploadBufferArena
        self.viewport = viewport
        self.bounds = RBBounds(RBRect(viewport))
        self.initialState = initialState
    }

    deinit {
        finish()
        // Flush before aliasing; Frame separately drains CPU encoding before
        // its resource tables retire. Aliasing belongs to the installed
        // attachment, independently of its load/store actions. Slot owners
        // retire in reverse order.
        for index in 0..<4 where attachments[index].makeAliasable {
            attachments[index].owner?.resource.makeAliasable()
        }
        for index in (0..<4).reversed() { attachments[index].owner = nil }
    }

    func setAttachment(_ attachment: Attachment, texture: RBTexture,
                       makeAliasable: Bool = false) {
        precondition(!isFinished)
        let index = attachment.rawValue
        device.withQueueContext {
            if descriptorWasPublished { frame.endEncoding() }
            // The backend descriptor retains its target before the logical
            // Resource owner changes. Equal Resource assignments keep the
            // existing owner instead of retiring and reacquiring it.
            if attachment == .depthStencil {
                descriptor.value.depthStencilAttachment.renderTarget = texture.texture
            } else {
                descriptor.value.colorAttachments[index].renderTarget = texture.texture
                if attachment == .coverage || attachment == .layer {
                    descriptor.value.colorAttachments[index].loadAction = .clear
                    descriptor.value.colorAttachments[index].clearColor = .clear
                }
            }
            if attachments[index].owner?.resource !== texture {
                attachments[index].owner = nil
                attachments[index].owner = RBTexture.Owner(texture)
            }
            attachments[index].pixelFormat = texture.texture.pixelFormat
            attachments[index].mipLevel = 0
            attachments[index].makeAliasable = makeAliasable
            frame.useTexture(texture)
        }
    }

    // Bounds stay in pass coordinates. Only the backend scissor conversion
    // clips them to the fixed viewport and produces unsigned encoder operands.
    var scissor: SIMD4<UInt32>? {
        let region = CGRect(x: Int(bounds.origin.x), y: Int(bounds.origin.y),
                            width: Int(bounds.size.x), height: Int(bounds.size.y))
            .intersectionBounds(viewport)
        guard !region.isEmpty, !region.isNull else { return nil }
        return SIMD4(UInt32(region.minX), UInt32(region.minY), UInt32(region.width), UInt32(region.height))
    }

    // A full attachment needs no scissor operand in a recorded command.
    // Keep the explicit rectangle for the GPU encoder, whose previous state
    // may have been restricted by another command.
    func commandScissor(_ scissor: SIMD4<UInt32>?) -> SIMD4<UInt32>? {
        guard let scissor else { return nil }
        let target = backdropResource.texture
        let full = SIMD4<UInt32>(0, 0, UInt32(target.width), UInt32(target.height))
        return scissor == full ? nil : scissor
    }

    func draw(_ operation: RBRenderQueue.Operation) {
        appendOperation(operation, bounds: operation.bounds)
    }

    // Indexed draws constrain dependency bounds before queue registration.
    // Raw operations keep their explicitly supplied bounds.
    func drawIndexed(_ operation: RBRenderQueue.Operation) {
        var clipped = RBBounds(RBRect(operation.bounds))
        clipped.intersect(bounds)
        guard !clipped.isEmpty else { return }
        appendOperation(operation, bounds: CGRect(x: Int(clipped.origin.x), y: Int(clipped.origin.y),
                                                 width: Int(clipped.size.x), height: Int(clipped.size.y)))
    }

    private func appendOperation(_ operation: RBRenderQueue.Operation, bounds: CGRect) {
        if queue == nil { queue = frame.acquireQueue() }
        if queue!.operations.count >= 1024 {
            frame.flushPass(self, final: false)
            queue = frame.acquireQueue()
        }
        // Encoding closures retain physical Frame operands. Scheduling keys
        // describe logical commands independently of backend upload buffers.
        let buffers = operation.buffers.map {
            RBRenderQueue.Operation.BufferOperand(identifier: frame.commandBufferID($0.identifier),
                                                   offset: $0.offset, length: $0.length)
        }
        queue!.operations.append(.init(bounds: bounds, state: operation.state,
            scissor: operation.scissor, indexBufferID: frame.commandBufferID(operation.indexBufferID),
            buffers: buffers, read: operation.read, write: operation.write, flags: operation.flags,
            stencil: operation.stencil, stencilReference: operation.stencilReference,
            textures: operation.textures, encode: operation.encode))
        readMask |= operation.read
        writeMask |= operation.write
    }

    func quadStrip(count: Int) -> (region: RBBufferRegion, count: Int)? {
        guard (1...Int(UInt16.max) / 4).contains(count) else { return nil }
        let length = count * 5 - 1
        let shared = device.indexRegions[2]
        if length <= shared.size / MemoryLayout<UInt16>.stride { return (shared, length) }
        let indices = RBDevice.Device.quadIndices(count: count)
        guard let region = uploadBufferArena.copyTransport(indices) else { return nil }
        return (region, length)
    }

    func append(
        shader: _Shader, vertices: [_Vertex],
        blend: BlendState, constants: Data? = nil, state: SIMD2<UInt32>,
        bounds: CGRect, scissor: SIMD4<UInt32>?, read: UInt8, write: UInt8,
        indexDraws: [(region: RBBufferRegion, count: Int)]? = nil,
        bindings: ShaderBindingSet? = nil, depthState: RBDepthState = .read,
        textures: [RBRenderQueue.Operation.TextureOperand] = [],
        rasterViewport: CGRect? = nil,
        maskCoordinates: RBImageCoordinateMap? = nil
    ) -> Bool {
        precondition(!isFinished)
        let target: UInt8 = outputAttachment == 2 ? 4 : 2
        if thresholdPredecessors != nil && write & target != 0 {
            let isPlane = outputAttachment == 2 ? shader == .layerPlane :
                shader == .passPlane || shader == .passPlaneSourceOver
            let opaque = read & target == 0
            if isPlane, !opaque || outputAttachment == 2, state.y == blendStateBits(opaque: opaque),
               vertices.count == 4, thresholdPredecessors!.count < 2,
               let plane = RBThresholdNeighborCoverage.Plane(vertices: vertices,
                   viewport: rasterViewport ?? viewport, scissor: scissor) {
                thresholdPredecessors!.append((plane, opaque))
            } else {
                thresholdPredecessors = nil
            }
        }
        let depthRole: RBDepthState = depthFormat.isDepthFormat ? depthState : .none
        var commandState = state
        if write & 1 != 0 {
            commandState.y = (commandState.y & ~0x8000) | (outputAttachment == 2 ? 0x8000 : 0)
        }
        guard
            let pipelineState = self.deviceResources.renderState(frame: frame,
                shader: shader,
                colorFormat: colorFormat, depthFormat: depthFormat,
                blendState: blend, sampleCount: 1, hasPassAttachments: true,
                coverageFormat: coverageFormat,
                layerFormat: layerFormat,
                colorOutput: shader.supportsLayerOutput ? outputAttachment : 0),
            let depthState = self.deviceResources.depthStencilState(depth: depthRole),
            let buffer = depthFormat.isDepthFormat
                ? uploadBufferArena.copyTransport(vertices.map { vertex in
                    _ProjectiveVertex(position: (vertex.position.0, vertex.position.1, depth * 0x1p-32, 1),
                        texcoord: vertex.texcoord, color: vertex.color)
                }) : uploadBufferArena.copyTransport(vertices)
        else { return false }
        if indexDraws == nil {
            // Plane vertices use the canonical TL, TR, BR, BL order.
            precondition(vertices.count == 4)
        }
        var indexDraws = indexDraws ?? device.primitiveIndexDraws(hasInnerMesh: false)
        if shader == .taskImage {
            // Raster snapping gives the two triangles of an affine quad
            // different interpolation planes. Keep each original triangle's
            // own operands when transporting them through a shared shader.
            var triangles: [(region: RBBufferRegion, count: Int)] = []
            for draw in indexDraws {
                let indices = UnsafeBufferPointer(start: draw.region.resource.contents
                    .advanced(by: draw.region.offset).assumingMemoryBound(to: UInt16.self), count: draw.count)
                let firstTriangle = triangles.count
                for index in 0..<max(0, indices.count - 2) {
                    let triangle = [indices[index], indices[index + 1], indices[index + 2]]
                    if triangle.contains(.max) { continue }
                    guard let region = uploadBufferArena.copyTransport(triangle) else { return false }
                    triangles.append((region, 3))
                }
                if triangles.count == firstTriangle { triangles.append(draw) }
            }
            indexDraws = triangles
        }
        let fullScissor = ScissorRect(
            x: Int(viewport.minX), y: Int(viewport.minY),
            width: Int(viewport.width),
            height: Int(viewport.height))
        let semanticViewport = viewport
        let vertexID = frame.transportBufferID(buffer.resource)
        let vertexOffset = buffer.offset
        let partitionsDepth = depthRole == .write && read == 0 && write == 2
        for draw in indexDraws where draw.count > 0 {
            precondition(draw.count <= draw.region.size / MemoryLayout<UInt16>.stride)
            var imageCoordinates: ShaderBindingSet?
            var bufferIDs = [vertexID]
            if shader == .taskImage || shader == .taskImageCoverage || shader == .taskImageCoverageDepth {
                let indices = UnsafeBufferPointer(
                    start: draw.region.resource.contents.advanced(by: draw.region.offset)
                        .assumingMemoryBound(to: UInt16.self), count: draw.count)
                let map = maskCoordinates ?? RBImageCoordinateMap(vertices: vertices, indices: indices,
                    viewport: rasterViewport ?? viewport,
                    snapsToRasterGrid: shader == .taskImage)
                // 256-byte slices satisfy storage-buffer offset alignment on
                // both backends. The frame keeps their arena resource alive.
                guard let coordinates = map.words.withUnsafeBytes({
                    uploadBufferArena.copyTransport($0, alignment: 256)
                }), let bindings = deviceResources.device.makeShaderBindingSet(layout: .init(bindings: [
                    .init(binding: 0, type: .storageBuffer, arrayLength: 1)
                ])) else { return false }
                bindings.setBuffer(coordinates.buffer, offset: coordinates.offset,
                                   length: coordinates.size, binding: 0)
                imageCoordinates = bindings
                bufferIDs.append(frame.transportBufferID(coordinates.resource))
            }
            let indexID = frame.transportBufferID(draw.region.resource)
            let indexOffset = draw.region.offset
            let indexCount = draw.count
            let commandRead = (read & ~1) | (read & 1 == 0 ? 0 : 0x10)
                | (depthRole == .none || partitionsDepth ? 0 : 0x20)
            let commandWrite = (write & ~1) | (write & 1 == 0 ? 0 : 0x10)
                | (depthRole == .write && !partitionsDepth ? 0x20 : 0)
            self.drawIndexed(
                .init(
                    bounds: bounds, state: commandState, scissor: commandScissor(scissor),
                    indexBufferID: indexID, bufferIDs: bufferIDs,
                    // Opaque color writes enter the scheduler with their
                    // logical masks. Its depth partition adds the depth bits
                    // and moves them into the prefix before regular commands.
                    read: commandRead, write: commandWrite,
                    flags: depthRole.rawValue,
                    textures: textures,
                    encode: { state in
                        guard let encoder = state.renderPass?.encoder else {
                            preconditionFailure("A draw command requires its frame's active render encoder.")
                        }
                        if let rasterViewport { RBPrimitiveRaster.setViewport(rasterViewport, on: encoder) }
                        defer { if rasterViewport != nil { RBPrimitiveRaster.setViewport(semanticViewport, on: encoder) } }
                        encoder.setRenderPipelineState(pipelineState)
                        if let bindings { encoder.setResource(bindings, index: 0) }
                        if let imageCoordinates { encoder.setResource(imageCoordinates, index: 3) }
                        encoder.setDepthStencilState(depthState)
                        encoder.setCullMode(.none)
                        encoder.setScissorRect(
                            scissor.map {
                                ScissorRect(
                                    x: Int($0.x), y: Int($0.y),
                                    width: Int($0.z), height: Int($0.w))
                            } ?? fullScissor)
                        if let constants {
                            encoder.pushConstant(
                                stages: .fragment, offset: 0, data: constants)
                        }
                        encoder.setVertexBuffer(
                            state.buffer(at: vertexID)!.buffer, offset: vertexOffset, index: 0)
                        let indexBuffer = state.buffer(at: indexID)!
                        encoder.drawIndexed(indexCount: indexCount, indexType: .uint16,
                            indexBuffer: indexBuffer.buffer, indexBufferOffset: indexOffset,
                            instanceCount: 1, baseVertex: 0, baseInstance: 0)
                    }))
        }
        return true
    }

    func imageBindings(_ texture: Texture?, interpolation: Image.Interpolation? = nil,
                       pixelCoordinates: Bool = false, nearest: Bool = false,
                       transport: GPUBuffer? = nil) -> ShaderBindingSet? {
        precondition(!pixelCoordinates || interpolation == nil && !nearest)
        precondition(!nearest || interpolation == nil)
        guard texture != nil || deviceResources.device.features.contains(.nullResourceBindings) else { return nil }
        if let interpolation {
            return deviceResources.makeImageBindingSet(texture, interpolation: interpolation)
        }
        let bindings: ShaderBindingSet?
        if let transport {
            bindings = deviceResources.device.makeShaderBindingSet(layout: .init(bindings: [
                .init(binding: 0, type: .textureSampler, arrayLength: 1),
                .init(binding: 1, type: .storageBuffer, arrayLength: 1)]))
            bindings?.setSamplerState(deviceResources.defaultSampler, binding: 0)
            bindings?.setBuffer(transport, offset: 0, length: transport.length, binding: 1)
        } else {
            bindings = deviceResources.makeBindingSet1()
        }
        guard let bindings else { return nil }
        bindings.setTexture(texture, binding: 0)
        if pixelCoordinates { bindings.setSamplerState(deviceResources.pixelSampler, binding: 0) }
        if nearest { bindings.setSamplerState(deviceResources.nearestSampler, binding: 0) }
        return bindings
    }

    var usesScalarColor: Bool { colorFormat == .r16Float }

    var colorBlend: BlendState {
        usesScalarColor ? BlendState(sourceRGBBlendFactor: .one,
                                    sourceAlphaBlendFactor: .zero,
                                    destinationRGBBlendFactor: .oneMinusSourceColor,
                                    destinationAlphaBlendFactor: .zero) : .premultipliedAlphaBlend
    }

    func fill(_ color: SIMD4<Float>, bounds: RBBounds) -> Bool {
        let sx = Float(2) / Float(viewport.width)
        let sy = Float(2) / Float(viewport.height)
        let x = Float(bounds.origin.x) - Float(viewport.minX)
        let y = Float(bounds.origin.y) - Float(viewport.minY)
        let width = Float(bounds.size.x) * sx
        let height = -Float(bounds.size.y) * sy
        let tx = Float(-1).addingProduct(x, sx)
        let ty = Float(1).addingProduct(y, -sy)
        let color = SIMD4<Float>(SIMD4<Float16>(color))
        func vertex(_ u: Float, _ v: Float) -> _Vertex {
            _Vertex(position: (tx.addingProduct(u, width),
                               ty.addingProduct(v, height)),
                    texcoord: (0, 0),
                    color: (color.x, color.y, color.z, color.w))
        }
        // The command writes only its plane, while its dependency covers the
        // entire pass so clears cannot move across earlier attachment writes.
        guard append(
            shader: outputAttachment == 2 ? .layerPlane : .passPlane,
            vertices: [vertex(0, 0), vertex(1, 0), vertex(1, 1), vertex(0, 1)],
            blend: .opaque,
            constants: outputAttachment == 0 ? withUnsafeBytes(of: color) { Data($0) } : nil,
            state: SIMD2(2, blendStateBits(opaque: true)),
            bounds: viewport, scissor: nil, read: 0,
            write: outputAttachment == 2 ? 4 : 2, depthState: .write) else { return false }
        depth += 1
        return true
    }

    func pushLayer(tracksThresholdPredecessors: Bool = false, snapsEllipseCoverage: Bool = false) {
        outputAttachment = 2
        snapsLayerEllipseCoverage = snapsEllipseCoverage
        thresholdPredecessors = tracksThresholdPredecessors ? [] : nil
    }

    func popLayer() {
        outputAttachment = 0
        snapsLayerEllipseCoverage = false
        thresholdPredecessors = nil
    }

    func layerThresholdPredecessor(fullDomain: Bool) -> RBThresholdNeighborCoverage.Plane? {
        guard let planes = thresholdPredecessors else { return nil }
        // A full-domain filter can read earlier stores even outside a single
        // opaque plane. The two-plane case requires two source-over draws.
        if fullDomain, planes.count == 1 { return planes[0].plane }
        guard planes.count == 2, !planes[0].opaque, !planes[1].opaque else { return nil }
        return planes[1].plane
    }

    func captureThresholdPredecessor(_ render: () -> Bool) -> (Bool, RBThresholdNeighborCoverage.Plane?) {
        precondition(outputAttachment == 0 && thresholdPredecessors == nil)
        thresholdPredecessors = []
        defer { thresholdPredecessors = nil }
        let rendered = render()
        return (rendered, thresholdPredecessors?.count == 1 ? thresholdPredecessors?.first?.plane : nil)
    }

    func thresholdNeighborBindings(_ coverage: RBThresholdNeighborCoverage) -> ShaderBindingSet? {
        guard let region = coverage.cells.withUnsafeBytes({ uploadBufferArena.copyTransport($0, alignment: 256) }),
              let bindings = deviceResources.device.makeShaderBindingSet(layout: .init(bindings: [
                .init(binding: 0, type: .storageBuffer, arrayLength: 1)
              ])) else { return nil }
        bindings.setBuffer(region.buffer, offset: region.offset, length: region.size, binding: 0)
        _ = frame.transportBufferID(region.resource)
        return bindings
    }

    func blendStateBits(opaque: Bool) -> UInt32 {
        (outputAttachment == 2 ? 32768 : 0) | (opaque ? 0 : 131072)
    }

    func finish() {
        guard !isFinished else { return }
        frame.flushPass(self, final: true)
        isFinished = true
    }
}
