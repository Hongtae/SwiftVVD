//
//  File: RenderPass.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

public enum RenderPassAttachmentLoadAction: Sendable {
    case dontCare
    case load
    case clear
}

public enum RenderPassAttachmentStoreAction: Sendable {
    case dontCare
    case store
}

public enum MultisampleDepthStencilResolveFilter: Sendable {
    case sample0
    case min
    case max
}

public protocol RenderPassAttachmentDescriptor: Sendable {
    var renderTarget: Texture? { get set }
    var loadAction: RenderPassAttachmentLoadAction { get set }
    var storeAction: RenderPassAttachmentStoreAction { get set }
    var resolveTarget: Texture? { get set }
}

public struct RenderPassColorAttachmentDescriptor: RenderPassAttachmentDescriptor {
    public var renderTarget: Texture?
    public var loadAction: RenderPassAttachmentLoadAction
    public var storeAction: RenderPassAttachmentStoreAction
    public var resolveTarget: Texture?

    // The attachment format defines how these already-prepared components are
    // interpreted by the backend clear operation.
    public var clearColor: AnyColor

    public init(renderTarget: Texture? = nil,
                loadAction: RenderPassAttachmentLoadAction = .dontCare,
                storeAction: RenderPassAttachmentStoreAction = .dontCare,
                resolveTarget: Texture? = nil,
                clearColor: AnyColor = .clear) {
        self.renderTarget = renderTarget
        self.loadAction = loadAction
        self.storeAction = storeAction
        self.resolveTarget = resolveTarget
        self.clearColor = clearColor
    }
}

public struct RenderPassDepthStencilAttachmentDescriptor: RenderPassAttachmentDescriptor {
    public var renderTarget: Texture?
    public var loadAction: RenderPassAttachmentLoadAction
    // An omitted aspect action follows the shared load action. Overrides
    // affect only aspects present in the render target's pixel format.
    public var depthLoadAction: RenderPassAttachmentLoadAction?
    public var stencilLoadAction: RenderPassAttachmentLoadAction?
    public var storeAction: RenderPassAttachmentStoreAction
    public var resolveTarget: Texture?
    public var resolveFilter: MultisampleDepthStencilResolveFilter

    public var clearDepth: Double
    public var clearStencil: UInt32

    public init(renderTarget: Texture? = nil,
                loadAction: RenderPassAttachmentLoadAction = .dontCare,
                depthLoadAction: RenderPassAttachmentLoadAction? = nil,
                stencilLoadAction: RenderPassAttachmentLoadAction? = nil,
                storeAction: RenderPassAttachmentStoreAction = .dontCare,
                resolveTarget: Texture? = nil,
                resolveFilter: MultisampleDepthStencilResolveFilter = .sample0,
                clearDepth: Double = 1.0,
                clearStencil: UInt32 = 0) {
        self.renderTarget = renderTarget
        self.loadAction = loadAction
        self.depthLoadAction = depthLoadAction
        self.stencilLoadAction = stencilLoadAction
        self.storeAction = storeAction
        self.resolveTarget = resolveTarget
        self.resolveFilter = resolveFilter
        self.clearDepth = clearDepth
        self.clearStencil = clearStencil
    }
}

public struct RenderPassDescriptor: Sendable {
    public var colorAttachments: [RenderPassColorAttachmentDescriptor]
    public var depthStencilAttachment: RenderPassDepthStencilAttachmentDescriptor

    public var numberOfActiveLayers: Int

    public init(colorAttachments: [RenderPassColorAttachmentDescriptor] = [],
                depthStencilAttachment: RenderPassDepthStencilAttachmentDescriptor = .init(),
                numberOfActiveLayers: Int = 0) {
        self.colorAttachments = colorAttachments
        self.depthStencilAttachment = depthStencilAttachment
        self.numberOfActiveLayers = numberOfActiveLayers
    }
}
