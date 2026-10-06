import Synchronization
import XCTest
@testable import VUI

private struct ReadRangeA: EnvironmentKey { static let defaultValue = 10 }
private struct ReadRangeB: EnvironmentKey { static let defaultValue = 20 }
private struct ReadRangeDefault: EnvironmentKey {
    static let storage = Mutex(99)
    static var defaultValue: Int { storage.withLock { $0 } }
}
private final class ReadRangeObserver {
    var owners: [ObjectIdentifier?] = []
    var count = 0
}
private struct ReadRangeObserverKey: EnvironmentKey {
    static var defaultValue: ReadRangeObserver? { nil }
}
private struct ReadRangeDerivedA: DerivedEnvironmentKey {
    static func value(in environment: EnvironmentValues) -> Int {
        if let observer = environment[ReadRangeObserverKey.self] {
            observer.count += 1
            observer.owners.append(environment.tracker.map(ObjectIdentifier.init))
        }
        return environment[ReadRangeA.self]
    }
}
private struct ReadRangeDerivedSum: DerivedEnvironmentKey {
    static func value(in environment: EnvironmentValues) -> Int {
        environment[ReadRangeA.self] + environment[ReadRangeB.self]
    }
}

final class PropertyListTrackerReadRangeTests: XCTestCase {
    func testInvalidIdentityPrecedesValidIDsAcrossSignedBoundary() {
        let negative = UniqueID(value: -1)
        XCTAssertLessThan(UniqueID.invalid, negative)
        XCTAssertFalse(negative < .invalid)
        XCTAssertFalse(UniqueID.invalid < .invalid)
        XCTAssertLessThan(UniqueID(value: Int.max), UniqueID(value: Int.min))
    }

    private func seeded() -> EnvironmentValues {
        var value = EnvironmentValues()
        value[ReadRangeA.self] = 11
        value[ReadRangeB.self] = 22
        return value
    }

    func testNewerElementReadDoesNotReplaceLaterCachedOriginalValue() {
        let original = seeded().trackingCopy()
        var copy = original
        copy[ReadRangeA.self] = 33
        XCTAssertEqual(copy[ReadRangeA.self], 33)
        XCTAssertEqual(original[ReadRangeA.self], 11)
        XCTAssertEqual(copy[ReadRangeA.self], 11)
        XCTAssertFalse(original.tracker!.hasDifferentUsedValues(original._plist))
    }

    func testResetReadDoesNotCacheOrDirtyUntilInitialized() {
        let original = seeded().trackingCopy()
        let tracker = original.tracker!
        XCTAssertEqual(original[ReadRangeA.self], 11)
        tracker.reset()
        XCTAssertEqual(original[ReadRangeA.self], 11)
        XCTAssertFalse(tracker.hasDifferentUsedValues(original._plist))
        tracker.initializeValues(from: original._plist)
        var copy = original
        copy[ReadRangeA.self] = 33
        XCTAssertEqual(original[ReadRangeA.self], 11)
        XCTAssertEqual(copy[ReadRangeA.self], 11)
    }

    func testInitialListIdentityShortCircuitsPendingComparisons() {
        let original = seeded().trackingCopy()
        let tracker = original.tracker!
        XCTAssertEqual(original[ReadRangeA.self], 11)
        var copy = original
        copy[ReadRangeA.self] = 33
        XCTAssertTrue(tracker.hasDifferentUsedValues(copy._plist))
        tracker.initializeValues(from: copy._plist)
        XCTAssertFalse(tracker.hasDifferentUsedValues(copy._plist))
    }

    func testMissingValueCachesDefaultProviderInsteadOfItsCurrentValue() {
        ReadRangeDefault.storage.withLock { $0 = 99 }
        defer { ReadRangeDefault.storage.withLock { $0 = 99 } }
        let original = seeded().trackingCopy()
        XCTAssertEqual(original[ReadRangeDefault.self], 99)
        ReadRangeDefault.storage.withLock { $0 = 100 }
        XCTAssertEqual(original[ReadRangeDefault.self], 100)
        var equivalent = seeded()
        equivalent[ReadRangeDefault.self] = 100
        XCTAssertFalse(original.tracker!.hasDifferentUsedValues(equivalent._plist))
    }

    func testInvalidationDoesNotRequireFromListToEqualInitialList() {
        let original = seeded().trackingCopy()
        let tracker = original.tracker!
        XCTAssertEqual(original[ReadRangeA.self], 11)
        var from = seeded()
        from[ReadRangeA.self] = 33
        var to = from
        to[ReadRangeA.self] = 44
        tracker.invalidateValue(for: EnvironmentPropertyKey<ReadRangeA>.self,
                                from: from._plist, to: to._plist)
        XCTAssertEqual(tracker.value(to._plist, for: EnvironmentPropertyKey<ReadRangeA>.self), 44)
        XCTAssertFalse(tracker.hasDifferentUsedValues(original._plist))
    }

    func testDerivedReadsReuseAndResetDistinctNestedTracker() {
        let observer = ReadRangeObserver()
        var seed = seeded()
        seed[ReadRangeObserverKey.self] = observer
        let original = seed.trackingCopy()
        let tracker = original.tracker!
        XCTAssertEqual(original[ReadRangeDerivedA.self], 11)
        XCTAssertEqual(original[ReadRangeDerivedA.self], 11)
        XCTAssertEqual(observer.count, 1)
        XCTAssertNotNil(observer.owners.first!)
        XCTAssertNotEqual(observer.owners.first!, ObjectIdentifier(tracker))
        tracker.reset()
        tracker.initializeValues(from: original._plist)
        XCTAssertEqual(original[ReadRangeDerivedA.self], 11)
        XCTAssertEqual(observer.count, 2)
        XCTAssertEqual(observer.owners[0], observer.owners[1])
    }

    func testDerivedNewerDependencyRemainsUncached() {
        let observer = ReadRangeObserver()
        var seed = seeded()
        seed[ReadRangeObserverKey.self] = observer
        let original = seed.trackingCopy()
        var copy = original
        copy[ReadRangeA.self] = 33
        XCTAssertEqual(copy[ReadRangeDerivedA.self], 33)
        XCTAssertEqual(copy[ReadRangeDerivedA.self], 33)
        XCTAssertEqual(observer.count, 2)
        XCTAssertEqual(original[ReadRangeDerivedA.self], 11)
        XCTAssertEqual(copy[ReadRangeDerivedA.self], 11)
    }

    func testLegacyListMismatchMarksDirtyButStillUsesCachedValue() {
        let original = seeded().trackingCopy()
        let tracker = original.tracker!
        XCTAssertEqual(original[ReadRangeA.self], 11)
        tracker.legacyTrackingMode(for: original._plist)
        var copy = original
        copy[ReadRangeB.self] = 44
        XCTAssertEqual(copy[ReadRangeA.self], 11)
        XCTAssertTrue(tracker.hasDifferentUsedValues(original._plist))
        tracker.reset()
        tracker.initializeValues(from: original._plist)
        XCTAssertEqual(copy[ReadRangeA.self], 11)
        XCTAssertTrue(tracker.hasDifferentUsedValues(original._plist))
    }

    func testMixedDerivedDependencyRangeDirtiesEvenOriginalList() {
        let original = seeded().trackingCopy()
        var copy = original
        copy[ReadRangeA.self] = 33
        XCTAssertEqual(copy[ReadRangeDerivedSum.self], 55)
        XCTAssertTrue(original.tracker!.hasDifferentUsedValues(original._plist))
    }
}
