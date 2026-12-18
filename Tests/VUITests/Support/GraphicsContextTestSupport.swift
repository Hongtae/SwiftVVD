import Foundation
import Synchronization
import VVD
@testable import VUI

// Standalone texture fixtures keep a stable identity across content changes.
struct TestTextureRevision: ~Copyable, Sendable {
    private let current = Mutex(TextureRevision(textureID: TextureID()))

    var value: TextureRevision {
        current.withLock { $0 }
    }

    func advance() {
        current.withLock { $0 = $0.nextRevision() }
    }
}

extension GraphicsContext {
    init?(sceneResources: SceneResources,
          environment: EnvironmentValues,
          viewport: CGRect,
          contentOffset: CGPoint,
          contentScaleFactor: CGFloat,
          renderTargets: RenderTargetSet,
          commandBuffer: CommandBuffer,
          renderFrame: RBRenderFrame? = nil,
          uploadBufferArena: RenderUploadBufferArena? = nil,
          pathGeometryScratch: StencilPathGeometryScratch? = nil,
          colorInfo: RenderColorInfo? = nil,
          sharingResourcesFrom source: Storage? = nil) {
        guard let backend = RenderBackend.makeRoot(
            renderTargets: renderTargets, commandBuffer: commandBuffer,
            renderFrame: renderFrame, uploadBufferArena: uploadBufferArena,
            pathGeometryScratch: pathGeometryScratch, colorInfo: colorInfo
        ) else { return nil }
        self.init(sceneResources: sceneResources, environment: environment,
                  viewport: viewport, contentOffset: contentOffset,
                  contentScaleFactor: contentScaleFactor, backend: backend,
                  sharingResourcesFrom: source)
    }

    init?(sceneResources: SceneResources,
          environment: EnvironmentValues,
          viewport: CGRect,
          contentOffset: CGPoint,
          contentScaleFactor: CGFloat,
          resolution: CGSize,
          commandBuffer: CommandBuffer,
          renderFrame: RBRenderFrame? = nil,
          uploadBufferArena: RenderUploadBufferArena? = nil,
          pathGeometryScratch: StencilPathGeometryScratch? = nil,
          colorFormat: PixelFormat = .rgba8Unorm,
          colorInfo: RenderColorInfo? = nil,
          sharingResourcesFrom source: Storage? = nil) {
        guard let backend = RenderBackend.makeRoot(
            resolution: resolution, commandBuffer: commandBuffer,
            renderFrame: renderFrame, uploadBufferArena: uploadBufferArena,
            pathGeometryScratch: pathGeometryScratch, colorFormat: colorFormat, colorInfo: colorInfo
        ) else { return nil }
        self.init(sceneResources: sceneResources, environment: environment,
                  viewport: viewport, contentOffset: contentOffset,
                  contentScaleFactor: contentScaleFactor, backend: backend,
                  sharingResourcesFrom: source)
    }
}
