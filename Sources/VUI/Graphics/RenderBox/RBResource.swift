//
//  File: RBResource.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import VVD

class RBResource {
    let object: AnyObject
    private(set) var parent: RBResource?
    private(set) var frameID: UInt32 = 0
    private(set) var age: UInt32 = 0
    var index: UInt32 = 0

    init(object: AnyObject, parent: RBResource? = nil) {
        self.object = object
        self.parent = parent
    }

    deinit {
        // A view's backing resource retires before its own backend object.
        parent = nil
    }

    func setFrameID(_ frameID: UInt32, age: UInt32) {
        guard self.frameID != frameID else { return }
        self.frameID = frameID
        self.age = age
        index = 0
        parent?.setFrameID(frameID, age: age)
    }
}

final class RBBuffer: RBResource {
    var buffer: GPUBuffer { object as! GPUBuffer }
    let length: Int
    let contents: UnsafeMutableRawPointer

    init?(buffer: GPUBuffer) {
        guard let contents = buffer.contents() else { return nil }
        self.length = buffer.length
        self.contents = contents
        super.init(object: buffer)
    }
}

final class RBTexture: RBResource {
    var texture: Texture { object as! Texture }

    init(texture: Texture) {
        super.init(object: texture)
    }
}

struct RBBufferRegion {
    // The Device or Frame owns the wrapper; a region only borrows it.
    unowned let resource: RBBuffer
    let offset: Int
    let size: Int

    var buffer: GPUBuffer { resource.buffer }
}
