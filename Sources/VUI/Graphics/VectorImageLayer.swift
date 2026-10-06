//
//  File: VectorImageLayer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Synchronization
import VVD

struct VectorImageLayer: Hashable {
    var contents: VectorImageContents
    var location: Image.Location?
    var name: String?

    init(_ contents: VectorImageContents) { self.contents = contents }

    var size: CGSize { contents.size }
    var displayList: any RBDisplayListContents { contents.displayList }

    func image(size: CGSize, imageScale: CGFloat, prefersMask: Bool,
               in context: GraphicsContext) -> ImageTexture? {
        contents.image(size: size, imageScale: imageScale, prefersMask: prefersMask, in: context)
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.contents === rhs.contents }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(contents)) }
}

class VectorImageContents {
    var size: CGSize { preconditionFailure("Abstract vector image size") }
    var displayList: any RBDisplayListContents { preconditionFailure("Abstract vector display list") }
    func image(size: CGSize, imageScale: CGFloat, prefersMask: Bool,
               in context: GraphicsContext) -> ImageTexture? {
        preconditionFailure("Abstract vector image rasterization")
    }
}

class CachedVectorImageContents: VectorImageContents {
    struct CacheKey: Hashable {
        var hasColor: Bool
    }

    private let imageCache = Mutex<[CacheKey: ImageTexture]>([:])

    func draw(in context: inout GraphicsContext) {
        preconditionFailure("Abstract vector image drawing")
    }

    override func image(size: CGSize, imageScale: CGFloat, prefersMask: Bool,
                        in context: GraphicsContext) -> ImageTexture? {
        let render = {
            context.rasterizeImage(size: size, imageScale: imageScale, prefersMask: prefersMask) { drawing in
                drawing.scaleBy(x: size.width / self.size.width, y: size.height / self.size.height)
                self.draw(in: &drawing)
            }
        }
        guard size == self.size else { return render() }
        return imageCache.withLock { cache in
            let key = CacheKey(hasColor: !prefersMask)
            // GPU resources are device-local. A purged resource or a different
            // device needs a new raster, even when the document is unchanged.
            if let cached = cache[key], let texture = cached.texture,
               texture.device as AnyObject === context.resourceCommandQueue.device as AnyObject {
                return cached
            }
            let image = render()
            cache[key] = image
            return image
        }
    }
}

class DrawableImageContents: CachedVectorImageContents {
    let _size: CGSize
    private var _displayList: (any RBDisplayListContents)?
    private let displayListLock = NSLock()

    init(size: CGSize) { self._size = size }
    override var size: CGSize { _size }

    override var displayList: any RBDisplayListContents {
        displayListLock.withLock {
            if let _displayList { return _displayList }
            let viewport = CGRect(origin: .zero, size: size)
            let list = RBDisplayList(viewport: viewport, colorSpace: .sRGB)
            var context = GraphicsContext(recording: list, environment: EnvironmentValues(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                    contentScaleFactor: 1, resourceCommandQueue: nil))
            draw(in: &context)
            let result = list.moveContents()
            _displayList = result
            return result
        }
    }
}

final class SVGImageContents: DrawableImageContents {
    let document: SVG

    init(_ document: SVG) {
        self.document = document
        super.init(size: document.intrinsicSize ?? document.viewBox.size)
    }

    override func draw(in context: inout GraphicsContext) {
        context.draw(document, in: CGRect(origin: .zero, size: size))
    }
}
