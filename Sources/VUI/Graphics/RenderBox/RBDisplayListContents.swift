//
//  File: RBDisplayListContents.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBDisplayList {
    final class Contents {
        struct Profile: RawRepresentable, Equatable {
            let rawValue: UInt8
        }

        // Moving these owners out of deinit lets a worker retire the graph
        // without capturing or resurrecting the Contents identity itself.
        private final class Retirement {
            var root: Layer?
            var heap: RBHeap.Storage?
            var profile: Profile

            init(root: Layer, profile: Profile) {
                self.root = root
                self.heap = .make(inlineCapacity: 256)
                self.profile = profile
            }

            func destroy() {
                root?.destroy()
                root = nil
                heap = nil
            }
        }

        private var retirement: Retirement?
        var rootLayer: Layer { retirement!.root! }
        var heap: RBHeap.Storage { retirement!.heap! }
        var profile: Profile {
            get { retirement!.profile }
            set { retirement!.profile = newValue }
        }

        init(rootLayer: Layer = Layer(), profile: Profile = Profile(rawValue: 0)) {
            self.retirement = Retirement(root: rootLayer, profile: profile)
        }

        func getImage(size: CGSize, colorSpace: RBColorSpace) -> ImageTexture? {
            let root = rootLayer
            guard root.scale == 0, root.firstFilter == nil, root.flags & 0x1001 == 0,
                  let item = root.singleItem, item.clip == nil, item.style == nil,
                  item.alpha == 1, item.blendMode == .normal,
                  let image = item as? GenericItem1<RBCoverage.Primitive, RBFill.Image>,
                  image.coverage.contains(RBRect(CGRect(origin: .zero, size: size)),
                                          transform: image.transform) else { return nil }
            return image.fill.getImage(size: size, transform: RBAffineTransform(image.transform),
                                       colorSpace: colorSpace)
        }

        deinit {
            let owners = retirement!
            retirement = nil
            let deferred = owners.heap!.withUnsafeMutablePointerToHeader { heap in
                guard let head = heap.pointee.head else { return false }
                return head.pointee.link > 3
            }
            if deferred {
                let transfer = UnsafeSendableBox(owners)
                DispatchQueue.global().async { transfer.value.destroy() }
            } else {
                owners.destroy()
            }
        }
    }
}
