//
//  File: RBTextureCache.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import VVD

// The supplied GPU source and its prepared wrapper have separate lifetimes.
// This cache handles the existing sampled-image input without conversion.
final class RBTextureCache {
    weak var source: (any Texture)?
    private(set) var resource: RBTexture?

    init(source: Texture) {
        self.source = source
        resource = RBTexture(texture: source)
    }

    func prune(completed: UInt32, recent: UInt32, expired: UInt32,
               nextCollection: inout UInt32) -> Bool {
        guard let resource else { return true }
        if Int32(bitPattern: resource.frameID &- completed) > 0 { return false }
        if source == nil || resource.age <= expired || resource.age <= recent {
            self.resource = nil
            return true
        }
        nextCollection = min(nextCollection, resource.age &- recent)
        return false
    }
}
