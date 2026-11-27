import Foundation
import XCTest
@testable import VUI

final class RBLayerStateTests: XCTestCase {
    private func recording() -> GraphicsContext {
        let viewport = CGRect(x: 0, y: 0, width: 32, height: 24)
        return GraphicsContext(recording: RBDisplayList(viewport: viewport),
            environment: .init(), inputs: .init(sceneResources: SceneResources(),
                viewport: viewport, contentScaleFactor: 1, resourceCommandQueue: nil))
    }

    func testNestedPublicChildrenShareTheListWithDistinctActiveStatesAndFreshLocalStyles() throws {
        var root = recording()
        root.translateBy(x: 2, y: 3)
        root.opacity = 0.75
        root.clip(to: Path(CGRect(x: 1, y: 2, width: 20, height: 16)))
        root.addFilter(.blur(radius: 1))
        let list = root.storage.destinationList
        let builder = list.builder
        let parentState = root.storage.state
        let parentStyle = parentState.pointee.style
        let parentClip = parentState.pointee.clip
        try root.drawLayer { child in
            XCTAssertTrue(child.storage.destinationList === list)
            XCTAssertTrue(child.storage.shared === root.storage.shared)
            XCTAssertFalse(child.storage.ownsState)
            XCTAssertNotEqual(child.storage.state, parentState)
            XCTAssertEqual(child.transform, root.transform)
            XCTAssertEqual(child.opacity, 1)
            XCTAssertEqual(child.blendMode, .normal)
            XCTAssertNil(child.storage.state.pointee.style)
            XCTAssertNil(child.storage.state.pointee.clip)
            let frame = try XCTUnwrap(builder.layerState)
            let childIdentifier = child.storage.state.pointee.layerIdentifier
            XCTAssertEqual(frame.layer?.identifier, childIdentifier)
            XCTAssertTrue(frame.next === builder.rootLayerState)
            try child.drawLayer { nested in
                XCTAssertTrue(nested.storage.destinationList === list)
                XCTAssertTrue(builder.layerState?.next === frame)
                XCTAssertNotEqual(nested.storage.state.pointee.layerIdentifier, childIdentifier)
                XCTAssertEqual(builder.layerState?.serial, frame.serial + 1)
                XCTAssertEqual(builder.ownedStateCount, 0)
                nested.fill(Path(CGRect(x: 4, y: 4, width: 3, height: 3)), with: .color(.white))
                XCTAssertEqual(builder.layerState?.layer?.items.count, 1)
                XCTAssertTrue(try XCTUnwrap(frame.layer).isEmpty)
            }
            XCTAssertTrue(builder.layerState === frame)
            XCTAssertEqual(frame.layer?.items.count, 1)
        }
        XCTAssertTrue(builder.layerState === builder.rootLayerState)
        XCTAssertEqual(builder.ownedStateCount, 0)
        XCTAssertTrue(parentState.pointee.style === parentStyle)
        XCTAssertTrue(parentState.pointee.clip === parentClip)
        XCTAssertEqual(list.items.count, 1)
    }

    func testSiblingScopesReuseFramesAndBorrowedStatesIndependentlyOfCopiedStates() throws {
        let root = recording()
        let builder = root.storage.destinationList.builder
        var firstFrame: RBDisplayList.Builder.LayerState?
        var borrowedState: RBDrawingState?
        var copiedState: RBDrawingState?
        var firstIdentifier: UInt32 = 0
        var firstSerial: UInt32 = 0
        root.drawLayer { child in
            firstFrame = builder.layerState
            firstSerial = builder.serial
            borrowedState = child.storage.state
            firstIdentifier = child.storage.state.pointee.layerIdentifier
            XCTAssertEqual(builder.ownedStateCount, 0)
            child.opacity = 0.5
            copiedState = child.storage.state
            XCTAssertNotEqual(copiedState, borrowedState)
            XCTAssertEqual(child.storage.state.pointee.layerIdentifier, firstIdentifier)
            XCTAssertEqual(builder.ownedStateCount, 1)
            child.fill(Path(CGRect(x: 2, y: 3, width: 5, height: 6)), with: .color(.white))
        }
        XCTAssertEqual(builder.ownedStateCount, 0)
        XCTAssertEqual(builder.freeState, borrowedState)
        XCTAssertTrue(builder.freeLayerState === firstFrame)
        XCTAssertNil(firstFrame?.layer)
        root.drawLayer { child in
            XCTAssertTrue(builder.layerState === firstFrame)
            XCTAssertEqual(child.storage.state, borrowedState)
            XCTAssertEqual(child.storage.state.pointee.layerIdentifier, firstIdentifier + 1)
            XCTAssertEqual(builder.serial, firstSerial + 1)
            XCTAssertEqual(builder.freeState, copiedState)
            XCTAssertEqual(child.opacity, 1)
            XCTAssertNil(child.storage.state.pointee.style)
            child.opacity = 0.25
            XCTAssertEqual(child.storage.state, copiedState)
            child.fill(Path(CGRect(x: 9, y: 3, width: 5, height: 6)), with: .color(.white))
        }
        let contents = root.storage.destinationList.moveContents()
        XCTAssertEqual(contents.items.count, 2)
        XCTAssertEqual(builder.ownedStateCount, 0)
        XCTAssertNil(builder.layerState)
        XCTAssertNil(builder.rootLayerState.layer)
        XCTAssertEqual(builder.freeState, borrowedState)
    }

    func testRetainedCallbackContextKeepsItsStateUntilTheLastAliasIsReleased() throws {
        enum Stop: Error { case afterCapture }
        for clipping in [false, true] {
            for throwing in [false, true] {
                var root = recording()
                root.translateBy(x: 3, y: 7)
                let childTransform = root.transform
                let builder = root.storage.destinationList.builder
                var retained: GraphicsContext?
                func capture(_ child: inout GraphicsContext) throws {
                    retained = child
                    if throwing { throw Stop.afterCapture }
                }
                do {
                    if clipping { try root.clipToLayer(content: capture) }
                    else { try root.drawLayer(content: capture) }
                    XCTAssertFalse(throwing)
                } catch Stop.afterCapture { XCTAssertTrue(throwing) }
                let state = try XCTUnwrap(retained?.storage.state)
                XCTAssertTrue(builder.layerState === builder.rootLayerState)
                guard builder.freeState != state else {
                    XCTFail("An escaped callback still references the recycled slot")
                    continue
                }
                _ = root.storage.destinationList.moveContents()
                root.drawLayer { sibling in
                    XCTAssertNotEqual(sibling.storage.state, state)
                    XCTAssertEqual(retained?.transform, childTransform)
                }
                retained = nil
                XCTAssertEqual(builder.freeState, state)
            }
        }
    }

    func testRecycledOrdinaryStatePreservesHeapOwnedStyleUntilContentsRetires() {
        var root: GraphicsContext? = recording()
        weak var builder = root?.storage.destinationList.builder
        weak var style: RBDisplayList.Style?
        var firstAddress: RBDrawingState?
        func copyAndRelease() {
            var copy: GraphicsContext? = root!
            copy!.addFilter(.blur(radius: 2))
            style = copy?.storage.state.pointee.style
            firstAddress = copy?.storage.state
            XCTAssertNotNil(style)
            XCTAssertEqual(builder?.ownedStateCount, 1)
            copy = nil
        }
        copyAndRelease()
        XCTAssertNotNil(style)
        XCTAssertEqual(builder?.ownedStateCount, 0)
        XCTAssertEqual(builder?.freeState, firstAddress)
        func reuse() {
            var copy: GraphicsContext? = root!
            copy!.opacity = 0.5
            XCTAssertEqual(copy?.storage.state, firstAddress)
            XCTAssertNil(copy?.storage.state.pointee.style)
            XCTAssertNil(copy?.storage.state.pointee.next)
            copy = nil
        }
        reuse()
        root = nil
        XCTAssertNil(builder)
        XCTAssertNil(style)
    }
}
