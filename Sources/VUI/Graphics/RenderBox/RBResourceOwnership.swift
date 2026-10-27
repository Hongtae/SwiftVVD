//
//  File: RBResourceOwnership.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

// One transferable CPU owner. Finalization can transfer the live resource to
// a Device pool before ARC destroys the wrapper; it never resurrects deinit.
final class RBResourceOwner<Resource: RBResource> {
    let resource: Resource

    init(_ resource: Resource) {
        self.resource = resource
        resource.withRecyclingContext { resource.retainOwner() }
    }

    deinit {
        resource.withRecyclingContext { resource.releaseOwner() }
    }
}

// Separate Device resource families use separate lists. The shared storage
// adapter preserves oldest-first and reverse traversal and transferable owners.
final class RBResourcePool<Resource: RBResource> {
    final class Node {
        var owner: RBResourceOwner<Resource>?
        weak var previous: Node?
        var next: Node?
        init(owner: RBResourceOwner<Resource>) { self.owner = owner }
    }

    private let byteSize: (Resource) -> Int
    private(set) var first: Node?
    private(set) var last: Node?
    private(set) var count = 0
    private(set) var bytes = 0

    init(byteSize: @escaping (Resource) -> Int) { self.byteSize = byteSize }

    func append(_ owner: RBResourceOwner<Resource>) {
        let node = Node(owner: owner)
        node.previous = last
        if let last { last.next = node } else { first = node }
        last = node
        count += 1
        bytes += byteSize(owner.resource)
    }

    func remove(_ node: Node) -> RBResourceOwner<Resource> {
        let owner = node.owner!
        if let previous = node.previous { previous.next = node.next } else { first = node.next }
        if let next = node.next { next.previous = node.previous } else { last = node.previous }
        node.owner = nil
        node.previous = nil
        node.next = nil
        count -= 1
        bytes -= byteSize(owner.resource)
        return owner
    }

    func removeAll() {
        while let first { _ = remove(first) }
    }

    deinit { removeAll() }
}
