import Foundation
@testable import VUI

private final class ClipHeapRetirement {
    let signal: DispatchSemaphore
    init(_ signal: DispatchSemaphore) { self.signal = signal }
    deinit { signal.signal() }
}

extension RBHeap.Storage {
    // Contents may retire the root and its clip heap on a worker.
    func signalClipRetirement(_ signal: DispatchSemaphore) {
        ownObject(ClipHeapRetirement(signal))
    }
}

extension RBDisplayList.Clip {
    // Consume the borrowed copy-list while its actual CachedTransform owner is
    // alive; the returned concrete Clip belongs to receiving Contents instead.
    func registeredValueCopy(using transform: RBDisplayList.CachedTransform,
                             tail: RBDisplayList.ClipList?, inverse: Bool) -> RBDisplayList.Clip? {
        defer { withExtendedLifetime(transform) {} }
        return registeredCopy(using: transform, tail: tail, inverse: inverse)?.value
    }

    // Direct copy tests are the registration caller. Production normally does
    // this in CachedTransform after collecting the returned plain Clip list.
    func registeredCopy(using transform: RBDisplayList.CachedTransform,
                        tail: RBDisplayList.ClipList?, inverse: Bool) -> RBDisplayList.ClipList? {
        let result = copy(using: transform, tail: tail, inverse: inverse)
        var node = result
        while let current = node, current !== tail {
            transform.builder.heap.ownObject(current.value)
            node = current.next
        }
        return result
    }
}

extension RBDisplayList.Item {
    func registeredClip(using builder: RBDisplayList.Builder, alpha: Float, mode: UInt8) -> RBDisplayList.Clip {
        var clips = RBVector<4, RBDisplayList.Clip>()
        makeClip(using: builder, alpha: alpha, mode: mode, into: &clips)
        precondition(clips.count == 1, "This fixture expects one converted Clip.")
        let clip = clips[0]
        builder.heap.ownObject(clip)
        return clip
    }
}
