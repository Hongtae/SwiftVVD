//
//  File: RBVector.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

struct RBVector<let inlineCapacity: Int, Element>: ~Copyable {
    private var inline: InlineArray<inlineCapacity, Element?> = .init { _ in nil }
    private var allocation: UnsafeMutablePointer<Element>?
    private(set) var count = 0
    private(set) var capacity = inlineCapacity

    var isInline: Bool { allocation == nil }

    deinit {
        allocation?.deinitialize(count: count)
        allocation?.deallocate()
    }

    subscript(index: Int) -> Element {
        precondition(index >= 0 && index < count)
        return allocation.map { $0[index] } ?? inline[index]!
    }

    mutating func append(_ value: Element) {
        precondition(count < Int.max)
        if count == capacity { reserve(count + 1) }
        if let allocation {
            allocation.advanced(by: count).initialize(to: value)
        } else {
            inline[count] = value
        }
        count += 1
    }

    private mutating func reserve(_ minimumCapacity: Int) {
        let (grown, overflow) = capacity.addingReportingOverflow(capacity / 2)
        precondition(!overflow)
        let capacity = max(minimumCapacity, grown)
        let destination = UnsafeMutablePointer<Element>.allocate(capacity: capacity)
        if let allocation {
            destination.moveInitialize(from: allocation, count: count)
            allocation.deallocate()
        } else {
            for index in 0..<count {
                destination.advanced(by: index).initialize(to: inline[index]!)
                inline[index] = nil
            }
        }
        // The portable allocator guarantees the requested element capacity.
        // Its additional size-class bytes do not become initialized slots.
        allocation = destination
        self.capacity = capacity
    }
}
