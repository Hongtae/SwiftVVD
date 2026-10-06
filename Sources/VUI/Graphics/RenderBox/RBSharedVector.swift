//
//  File: RBSharedVector.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Synchronization

// One producer appends; readers borrow a published allocation and fixed count.
// The owner must drain readers before destroying the vector. Entries in a
// resource table are unmanaged pointers: copying a prefix adds no resource owner.
final class RBSharedVector<Element> {
    fileprivate final class Allocation {
        var previous: Allocation?
        let count = Atomic<Int>(0)
        let capacity: Int
        let entries: UnsafeMutablePointer<Element>

        init(capacity: Int, previous: Allocation? = nil) {
            self.capacity = capacity
            self.previous = previous
            entries = .allocate(capacity: capacity)
            if let previous {
                let count = previous.count.load(ordering: .acquiring)
                entries.initialize(from: previous.entries, count: count)
                self.count.store(count, ordering: .relaxed)
            }
        }

        deinit {
            previous = nil
            entries.deinitialize(count: count.load(ordering: .relaxed))
            entries.deallocate()
        }
    }

    struct Snapshot {
        fileprivate unowned let allocation: Allocation
        let count: Int

        subscript(index: Int) -> Element {
            precondition(index >= 0 && index < count)
            return allocation.entries[index]
        }
    }

    private var allocation: Allocation
    private let published: Atomic<UnsafeRawPointer>

    init() {
        let allocation = Allocation(capacity: 8)
        self.allocation = allocation
        published = Atomic(UnsafeRawPointer(Unmanaged.passUnretained(allocation).toOpaque()))
    }

    var snapshot: Snapshot {
        let pointer = published.load(ordering: .acquiring)
        let allocation = Unmanaged<Allocation>.fromOpaque(pointer).takeUnretainedValue()
        return Snapshot(allocation: allocation, count: allocation.count.load(ordering: .acquiring))
    }

    @discardableResult
    func append(_ element: Element) -> Int {
        let count = allocation.count.load(ordering: .relaxed)
        if count == allocation.capacity {
            allocation = Allocation(capacity: count + count / 2, previous: allocation)
            published.store(UnsafeRawPointer(Unmanaged.passUnretained(allocation).toOpaque()),
                            ordering: .releasing)
        }
        allocation.entries.advanced(by: count).initialize(to: element)
        allocation.count.store(count + 1, ordering: .releasing)
        return count
    }
}
