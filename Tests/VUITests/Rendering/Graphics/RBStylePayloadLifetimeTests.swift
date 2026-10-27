import Foundation
import XCTest
@testable import VUI

final class RBStylePayloadLifetimeTests: XCTestCase {
    private final class Token {
        let retired: DispatchSemaphore
        init(_ retired: DispatchSemaphore) { self.retired = retired }
        deinit { retired.signal() }
    }

    private struct Filter: RecordedFilter {
        let token: Token
        var executionFilter: GraphicsContext.Filter { .blur(radius: 2) }
        var supportsColorOperations: Bool { false }
        func bounds(_ bounds: RBRect, basis: RBAffineTransform) -> RBRect { bounds }
        func mapROI(_ bounds: inout RBRect, basis: inout RBAffineTransform,
                    transform: RBAffineTransform) {}
    }

    @inline(never)
    private func addTrackedStyle(to list: RBDisplayList, retired: DispatchSemaphore) {
        let style = RBDisplayList.FilterStyle(builder: list.builder, filter: Filter(token: Token(retired)),
            transform: .identity, hasClip: false, filterOptions: [])
        list.drawingState.pointee.addStyle(style)
    }

    @inline(never)
    private func retireContents(of list: RBDisplayList) {
        let contents = list.moveContents()
        withExtendedLifetime(contents) {}
    }

    func testMovedContentsDestroysOperandsBeforeDetachedStateAndWrapper() throws {
        for count in [1, 3] {
            let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 32, height: 24))
            let retired = DispatchSemaphore(value: 0)
            for _ in 0..<count { addTrackedStyle(to: list, retired: retired) }
            let state = RBDrawingStateInit(list.drawingState)
            let style = try XCTUnwrap(state.pointee.style)
            let identity = ObjectIdentifier(style)
            XCTAssertEqual(list.ownedStateCount, 1)
            retireContents(of: list)
            for _ in 0..<count {
                XCTAssertEqual(retired.wait(timeout: .now() + 5), .success)
            }
            // Only wrapper identity is read after retirement, never its payload.
            XCTAssertEqual(state.pointee.style.map(ObjectIdentifier.init), identity)
            XCTAssertNil(list.drawingState.pointee.style)
            XCTAssertEqual(list.ownedStateCount, 1)
            RBDrawingStateDestroy(state)
            XCTAssertEqual(list.ownedStateCount, 0)
            XCTAssertEqual(list.builder.freeState, state)
            withExtendedLifetime((list, style)) {}
            XCTAssertEqual(retired.wait(timeout: .now()), .timedOut)
        }
    }

    func testReceivingPayloadSurvivesSourceRetirementWithoutRetainingItsArena() throws {
        let source = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 32, height: 24))
        let receiver = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 32, height: 24))
        let sourceDone = DispatchSemaphore(value: 0)
        let operandDone = DispatchSemaphore(value: 0)
        // The older entry completes after the copied source's fields retire.
        addTrackedStyle(to: source, retired: sourceDone)
        addTrackedStyle(to: source, retired: operandDone)
        let original = try XCTUnwrap(source.drawingState.pointee.style)
        let copied = original.copy(using: receiver.builder)
        receiver.drawingState.pointee.addStyle(copied)
        retireContents(of: source)
        XCTAssertEqual(sourceDone.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(operandDone.wait(timeout: .now()), .timedOut)
        if case let .blur(radius, _) = copied.executionFilter.style {
            XCTAssertEqual(radius, 2)
        } else {
            XCTFail("The receiving payload must still provide its original filter")
        }
        retireContents(of: receiver)
        XCTAssertEqual(operandDone.wait(timeout: .now() + 5), .success)
        withExtendedLifetime((source, receiver, original, copied)) {}
    }

    func testConcreteCopyUsesReceivingArenaAndInstallsHeaderAfterCopy() throws {
        let source = RBDisplayList.Builder()
        let receiver = RBDisplayList.Builder()
        defer { withExtendedLifetime((source, receiver)) {} }
        let style = RBDisplayList.ColorFilterStyle(builder: source,
            filter: RBColorStyle.Contrast(amount: 1.25), transform: .init(translationX: 3, y: 4),
            hasClip: true, filterOptions: .linearColor)
        style.clipBoundingRect = CGRect(x: 1, y: 2, width: 30, height: 40)
        source.heap.ownObject(style)
        let initial = try XCTUnwrap(receiver.heap.withUnsafeMutablePointerToHeader { $0.pointee.current })
        let rawCopy = try XCTUnwrap(style.copy(using: receiver)
            as? RBDisplayList.ColorFilterStyle<RBColorStyle.Contrast>)
        receiver.heap.ownObject(rawCopy)
        let payload = rawCopy.value(as: RBColorStyle.Contrast.self)
        let end = try XCTUnwrap(receiver.heap.withUnsafeMutablePointerToHeader { $0.pointee.current })
        XCTAssertGreaterThanOrEqual(UInt(bitPattern: payload), UInt(bitPattern: initial))
        XCTAssertLessThan(UInt(bitPattern: payload), UInt(bitPattern: end))
        XCTAssertNotEqual(payload, style.value(as: RBColorStyle.Contrast.self))
        XCTAssertEqual(rawCopy.transform, .identity)
        XCTAssertNil(rawCopy.clip)
        XCTAssertNil(rawCopy.next)
        XCTAssertFalse(rawCopy.hasClip)
        XCTAssertEqual(rawCopy.clipBoundingRect, .infinite)
        XCTAssertEqual(rawCopy.filterOptions, .linearColor)
        XCTAssertEqual(rawCopy.filter.amount, 1.25)
        payload.pointee = RBColorStyle.Contrast(amount: 1)
        XCTAssertTrue(rawCopy.isIdentityColorFilter)
        XCTAssertEqual(style.filter.amount, 1.25)
        let cache = RBDisplayList.CachedTransform(builder: receiver,
            transform: .init(scaleX: 2, y: 3))
        let installed = try XCTUnwrap(cache.transformStyle(style))
        XCTAssertEqual(installed.transform, style.transform.concatenating(.init(scaleX: 2, y: 3)))
        XCTAssertTrue(installed.hasClip)
        XCTAssertEqual(installed.clipBoundingRect, style.clipBoundingRect.applying(VUI.CGAffineTransform(scaleX: 2, y: 3)))
    }
}
