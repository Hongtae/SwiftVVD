import Dispatch
import XCTest
@testable import VUI

final class DynamicPropertyCacheTests: XCTestCase {
    private struct Field<Value>: DynamicProperty {
        var value: Value
    }

    private struct Container<Padding> {
        var padding: Padding
        var first: Field<Int>
        var unrelated: UInt8
        var second: Field<Double>
    }

    func testIndependentWindowsCanDiscoverModifierFieldsConcurrently() {
        DispatchQueue.concurrentPerform(iterations: 64) { worker in
            for iteration in 0..<32 {
                switch (worker + iteration) % 4 {
                case 0: Self.checkLayout(UInt8.self)
                case 1: Self.checkLayout(SIMD4<Double>.self)
                case 2: Self.checkLayout(String.self)
                default: Self.checkLayout((Int, Int, Int).self)
                }
                XCTAssertTrue(DynamicPropertyCache.fields(of: EmptyView.self).isEmpty)
            }
        }
    }

    private static func checkLayout<T>(_ padding: T.Type) {
        let fields = DynamicPropertyCache.fields(of: Container<T>.self)
        XCTAssertEqual(fields.entries.map(\.offset), [
            MemoryLayout<Container<T>>.offset(of: \.first)!,
            MemoryLayout<Container<T>>.offset(of: \.second)!
        ])
        XCTAssertEqual(fields.entries.map { ObjectIdentifier($0.type) }, [
            ObjectIdentifier(Field<Int>.self), ObjectIdentifier(Field<Double>.self)
        ])
    }
}
