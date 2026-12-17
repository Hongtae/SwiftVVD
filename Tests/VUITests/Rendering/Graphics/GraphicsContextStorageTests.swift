import XCTest
import VVD
@testable import VUI

final class GraphicsContextStorageTests: XCTestCase {
    private func makeContext() throws -> GraphicsContext {
        let device = try makeGraphicsTestDeviceContext()
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        var environment = EnvironmentValues()
        environment.colorScheme = .light
        return try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(), environment: environment,
            viewport: CGRect(x: 0, y: 0, width: 32, height: 24),
            contentOffset: .zero, contentScaleFactor: 1,
            resolution: CGSize(width: 32, height: 24), commandBuffer: commands
        ))
    }

    func testValueCopiesShareDestinationAndDetachOnlyChangedState() throws {
        let original = try makeContext()
        XCTAssertEqual(MemoryLayout<GraphicsContext>.size, MemoryLayout<AnyObject>.size)
        XCTAssertFalse(original.storage.ownsState)
        XCTAssertEqual(original.storage.state, original.storage.shared.list.drawingState)
        var copy = original
        XCTAssertTrue(copy.storage === original.storage)
        copy.opacity = 1 + Double.ulpOfOne
        copy.blendMode = .normal
        copy.transform = .identity
        XCTAssertTrue(copy.storage === original.storage)
        XCTAssertEqual(original.storage.shared.list.ownedStateCount, 0)

        copy.opacity = 0.3
        XCTAssertFalse(copy.storage === original.storage)
        XCTAssertTrue(copy.storage.shared === original.storage.shared)
        XCTAssertNotEqual(copy.storage.state, original.storage.state)
        XCTAssertTrue(copy.storage.ownsState)
        XCTAssertEqual(copy.opacity, Double(Float(0.3)))
        XCTAssertEqual(original.opacity, 1)

        let state = copy.storage.state
        let identity = ObjectIdentifier(copy.storage)
        copy.translateBy(x: 3, y: 4)
        copy.blendMode = .multiply
        XCTAssertEqual(ObjectIdentifier(copy.storage), identity)
        XCTAssertEqual(copy.storage.state, state)
        XCTAssertEqual(original.transform, .identity)
        XCTAssertEqual(original.blendMode, .normal)
        XCTAssertEqual(copy.clipBoundingRect, CGRect(x: -3, y: -4, width: 32, height: 24))
        XCTAssertTrue(copy.drawingBackend === original.drawingBackend)
        XCTAssertTrue(copy.uploadBufferArena === original.uploadBufferArena)
        XCTAssertTrue(copy.pathGeometryScratch === original.pathGeometryScratch)
    }

    func testNonuniqueCopyRetainsOverrideAndCompositingButResetsShapeDistance() throws {
        var original = try makeContext()
        original.opacity = 0.3
        original.blendMode = .multiply
        original.environment.colorScheme = .dark
        original.storage.shapeDistance = 7
        var copy = original
        copy.translateBy(x: 1, y: 2)
        XCTAssertTrue(copy.storage.shared === original.storage.shared)
        XCTAssertNotNil(copy.storage.environmentOverride)
        XCTAssertTrue(copy.storage.shapeDistance.isNaN)
        XCTAssertEqual(copy.environment.colorScheme, .dark)
        copy.environment.colorScheme = .light
        XCTAssertEqual(copy.environment.colorScheme, .light)
        XCTAssertEqual(copy.opacity, original.opacity)
        XCTAssertEqual(copy.blendMode, .multiply)
        XCTAssertEqual(original.environment.colorScheme, .dark)
        XCTAssertEqual(original.storage.shapeDistance, 7)
    }

    func testUniqueMutationKeepsOverrideAndEnvironmentMutationDetachesAnAlias() throws {
        var context = try makeContext()
        context.environment.colorScheme = .dark
        context.storage.shapeDistance = 7
        let identity = ObjectIdentifier(context.storage)
        context.opacity = 0.5
        XCTAssertEqual(ObjectIdentifier(context.storage), identity)
        XCTAssertEqual(context.environment.colorScheme, .dark)
        XCTAssertEqual(context.storage.shapeDistance, 7)
        let alias = context
        context.environment.colorScheme = .light
        XCTAssertFalse(context.storage === alias.storage)
        XCTAssertTrue(context.storage.shared === alias.storage.shared)
        XCTAssertEqual(alias.environment.colorScheme, .dark)
        XCTAssertEqual(context.environment.colorScheme, .light)

        var assigned = alias
        assigned.environment = context.environment
        XCTAssertFalse(assigned.storage === alias.storage)
        XCTAssertEqual(assigned.environment.colorScheme, .light)
        XCTAssertEqual(alias.environment.colorScheme, .dark)

        var scopedEnvironment = context.environment
        scopedEnvironment.colorScheme = .dark
        let content = DisplayList.Content(
            command: .closure(bounds: nil), environment: scopedEnvironment
        ) { rendered in
            XCTAssertEqual(rendered.environment.colorScheme, .dark)
            XCTAssertFalse(rendered.storage === context.storage)
        }
        content.draw(in: context)
        XCTAssertEqual(context.environment.colorScheme, .light)
    }

    func testEnvironmentWritebackPublishesAfterInoutAccessReturns() throws {
        enum Stop: Error { case requested }
        for recorded in [false, true] {
            for override in [false, true] {
                for throwing in [false, true] {
                    var original = try makeContext()
                    if recorded {
                        original = original.recordingContext(size: CGSize(width: 32, height: 24))
                    }
                    if override {
                        var environment = EnvironmentValues()
                        environment.colorScheme = .light
                        original.environment = environment
                    }
                    var copy = original
                    func update(_ values: inout EnvironmentValues) throws {
                        XCTAssertEqual(original.environment.colorScheme, .light)
                        values = EnvironmentValues()
                        values.colorScheme = .dark
                        XCTAssertEqual(values.colorScheme, .dark)
                        XCTAssertEqual(original.environment.colorScheme, .light)
                        if throwing { throw Stop.requested }
                    }
                    do {
                        try update(&copy.environment)
                        XCTAssertFalse(throwing)
                    } catch {
                        XCTAssertTrue(throwing)
                    }
                    XCTAssertFalse(copy.storage === original.storage)
                    XCTAssertTrue(copy.storage.shared === original.storage.shared)
                    XCTAssertEqual(original.environment.colorScheme, .light)
                    XCTAssertEqual(copy.environment.colorScheme, .dark)
                }
            }
        }
    }

    func testChangedColorSpacePreservesBaseAndOverrideInSeparateStorage() throws {
        var original = try makeContext()
        let provider = GraphicsContextSymbols()
        original.symbols = provider
        original.environment.colorScheme = .dark
        original.storage.shared.list.defaultColorSpace = .linearSRGB
        var copy = original
        copy.blendMode = .multiply
        XCTAssertFalse(copy.storage.shared === original.storage.shared)
        XCTAssertTrue(copy.storage.shared.list === original.storage.shared.list)
        XCTAssertEqual(copy.storage.shared.colorSpace, .linearSRGB)
        XCTAssertEqual(copy.storage.shared._environment.colorScheme, .light)
        XCTAssertEqual(original.storage.shared.colorSpace, .sRGB)
        XCTAssertEqual(copy.environment.colorScheme, .dark)
        XCTAssertNotNil(copy.storage.environmentOverride)
        XCTAssertNil(copy.symbols)
        XCTAssertTrue(original.symbols === provider)
    }

    func testEnvironmentCopySeparatesStorageFromTrackedReads() {
        let viewport = CGRect(x: 0, y: 0, width: 32, height: 16)
        for writeback in [false, true] {
            for changed in [false, true] {
                var base = EnvironmentValues()
                base[EnvironmentValues.PlatformColorSchemeKey.self] = .light
                let context = GraphicsContext(
                    recording: RBDisplayList(viewport: viewport),
                    environment: .tracking(base._plist),
                    inputs: .init(sceneResources: SceneResources(),
                                  viewport: viewport,
                                  contentScaleFactor: 1,
                                  resourceCommandQueue: nil)
                )
                XCTAssertEqual(context.environment.colorScheme, .light)
                var copy = context
                if writeback {
                    copy.environment.colorScheme = changed ? .dark : .light
                } else {
                    var environment = copy.environment
                    environment.colorScheme = changed ? .dark : .light
                    copy.environment = environment
                }
                XCTAssertFalse(context.storage === copy.storage)
                XCTAssertTrue(context.storage.shared === copy.storage.shared)
                XCTAssertTrue(copy.storage.ownsState)
                XCTAssertNil(context.storage.environmentOverride)
                XCTAssertNotNil(copy.storage.environmentOverride)
                XCTAssertEqual(context.environment.colorScheme, .light)
                XCTAssertEqual(copy.environment.colorScheme, .light)
            }
        }
    }

    func testLayerEnvironmentsPreserveLocalOverridesAndTheSharedBase() {
        let viewport = CGRect(x: 0, y: 0, width: 24, height: 24)
        for clips in [false, true] {
            for changesSpace in [false, true] {
                for overrides in [false, true] {
                    var environment = EnvironmentValues()
                    environment.colorScheme = .light
                    environment.displayScale = 4
                    let list = RBDisplayList(viewport: viewport)
                    var context = GraphicsContext(recording: list, environment: environment,
                        inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                                      contentScaleFactor: 1, resourceCommandQueue: nil))
                    if overrides {
                        context.environment.colorScheme = .dark
                        context.environment.displayScale = 2
                    }
                    if changesSpace { list.defaultColorSpace = .linearSRGB }
                    let parent = context.storage.shared
                    let inspect: (inout GraphicsContext) -> Void = { child in
                        XCTAssertEqual(child.storage.shared === parent, !changesSpace)
                        XCTAssertEqual(child.storage.shared._environment.displayScale, 4)
                        XCTAssertEqual(child.storage.shared._environment.colorScheme, .light)
                        XCTAssertEqual(child.storage.environmentOverride != nil, overrides)
                        XCTAssertEqual(child.environment.colorScheme, overrides ? .dark : .light)
                        XCTAssertEqual(child.environment.displayScale, overrides ? 2 : 4)
                        child.environment.displayScale = 3
                        child.drawLayer { nested in
                            XCTAssertEqual(nested.environment.displayScale, 3)
                            XCTAssertEqual(nested.environment.colorScheme, overrides ? .dark : .light)
                        }
                    }
                    if clips {
                        context.clipToLayer(content: inspect)
                    } else {
                        context.drawLayer(content: inspect)
                    }
                    XCTAssertTrue(context.storage.shared === parent)
                    XCTAssertEqual(context.storage.environmentOverride != nil, overrides)
                    XCTAssertEqual(context.environment.displayScale, overrides ? 2 : 4)
                    XCTAssertEqual(context.environment.colorScheme, overrides ? .dark : .light)
                }
            }
        }
    }

    func testOwnedStatesAreDestroyedAndBorrowedRootLivesWithItsList() throws {
        var context: GraphicsContext? = try makeContext()
        weak let rootStorage = context?.storage
        weak let list = context?.storage.shared.list
        var copy = context!
        copy.opacity = 0.5
        XCTAssertEqual(list?.ownedStateCount, 1)
        context = nil
        XCTAssertNil(rootStorage)
        XCTAssertNotNil(list)
        XCTAssertEqual(copy.storage.shared.list.drawingState.pointee.transform, .identity)

        func temporaryCopies() {
            var second = copy
            second.scaleBy(x: 2, y: 3)
            XCTAssertEqual(list?.ownedStateCount, 2)
            XCTAssertEqual(second.transform.a, 2)
        }
        temporaryCopies()
        XCTAssertEqual(list?.ownedStateCount, 1)
        // Replacing the final context releases its owned state before the list.
        copy = try makeContext()
        XCTAssertNil(list)
    }

    func testCopiedStateColorSpaceIsIndependentOfListDefault() throws {
        let original = try makeContext()
        var copy = original
        copy.opacity = 0.5
        RBDrawingStateSetDefaultColorSpace(copy.storage.state, .linearSRGB)
        XCTAssertEqual(RBDrawingStateGetDefaultColorSpace(original.storage.state), .sRGB)
        XCTAssertEqual(original.storage.shared.list.defaultColorSpace, .sRGB)
        var child = copy
        child.opacity = 0.25
        XCTAssertFalse(child.storage.shared === copy.storage.shared)
        XCTAssertTrue(child.storage.shared.list === original.storage.shared.list)
        XCTAssertEqual(RBDrawingStateGetDefaultColorSpace(child.storage.state), .linearSRGB)
        XCTAssertEqual(child.storage.shared.colorSpace, .sRGB)
    }

    func testFiltersAndClipMutationsDetachStateWhileBoundsKeepDestinationOwnership() throws {
        let original = try makeContext()
        var copy = original
        copy.addFilter(.blur(radius: 2))
        copy.clipBoundingRect = CGRect(x: 2, y: 3, width: 4, height: 5)
        XCTAssertTrue(original.filters.isEmpty)
        XCTAssertEqual(copy.filters.count, 1)
        XCTAssertEqual(original.clipBoundingRect, original.viewport)
        copy.recordContentBounds(CGRect(x: 0, y: 0, width: 10, height: 10))
        // The input crop precedes the blur; the shared destination tracks its
        // expanded output within the clip captured by the filter.
        XCTAssertEqual(original.contentBoundingRect, CGRect(x: 0, y: 0, width: 12, height: 14))
        XCTAssertEqual(original.contentBoundingRect, copy.contentBoundingRect)
    }

    func testRecordingUsesANewDestinationAndValueCopiesAppendWithoutRetainingContext() throws {
        var original = try makeContext()
        original.symbols = GraphicsContextSymbols()
        var recording: GraphicsContext? = original.recordingContext(size: CGSize(width: 8, height: 6))
        weak let storage = recording?.storage
        weak let list = recording?.storage.shared.list
        XCTAssertFalse(recording!.storage.shared === original.storage.shared)
        XCTAssertFalse(recording!.storage.shared.list === original.storage.shared.list)
        XCTAssertTrue(recording!.symbols === original.symbols)
        XCTAssertTrue(recording!.contentBoundsState !== original.contentBoundsState)
        let commands = recording!.recording!
        func append() {
            var copy = recording!
            copy.opacity = 0.5
            XCTAssertTrue(copy.recording === commands)
            copy.fill(Path(CGRect(x: 1, y: 2, width: 3, height: 2)), with: .color(.red))
        }
        append()
        recording = nil
        XCTAssertNil(storage)
        XCTAssertTrue(list === commands)
        XCTAssertEqual(commands.items.count, 1)
        XCTAssertEqual(commands.boundingRect, CGRect(x: 1, y: 2, width: 3, height: 2))
        XCTAssertEqual(original.contentBoundingRect, .null)
    }

    func testMovingContentsLeavesTheBuilderReusableAndReplayCopiesItsValues() throws {
        let context = try makeContext().recordingContext(size: CGSize(width: 32, height: 24))
        let builder = try XCTUnwrap(context.recording)
        var path = Path(CGRect(x: 1, y: 2, width: 3, height: 2))
        context.fill(path, with: .color(.red))
        let first = builder.moveContents()
        XCTAssertTrue(builder.isEmpty)
        XCTAssertEqual(builder.boundingRect, .null)
        path.addRect(CGRect(x: 12, y: 5, width: 4, height: 3))
        context.fill(path, with: .color(.blue))
        let second = builder.moveContents()
        XCTAssertEqual(first.items.count, 1)
        XCTAssertEqual(first.boundingRect, CGRect(x: 1, y: 2, width: 3, height: 2))
        XCTAssertEqual(second.boundingRect, path.boundingBoxOfPath)
        XCTAssertTrue(builder.isEmpty)

        var destination = context.recordingContext(size: CGSize(width: 32, height: 24))
        destination.translateBy(x: 3, y: 4)
        destination.opacity = 0.5
        first.draw(in: destination)
        let copied = try XCTUnwrap(destination.recording).moveContents()
        XCTAssertEqual(copied.items.count, 1)
        XCTAssertEqual(copied.boundingRect, first.boundingRect.offsetBy(dx: 3, dy: 4))
        XCTAssertEqual(copied.items[0].state.opacity, 0.5)
        XCTAssertEqual(first.items[0].state.opacity, 1)
        XCTAssertEqual(first.boundingRect, CGRect(x: 1, y: 2, width: 3, height: 2))
        guard case let .fill(savedPath, _, _) = first.items[0].contents else {
            return XCTFail("The retained item must keep a typed path payload")
        }
        XCTAssertEqual(savedPath.boundingBoxOfPath, first.boundingRect)
    }

    func testRetainedPrimitiveSymbolDoesNotOwnItsExecutionBackendOrContext() throws {
        weak var backend: RenderBackend?
        weak var storage: GraphicsContext.Storage?
        weak var shared: GraphicsContext.Storage.Shared?
        func makeSymbol() throws -> GraphicsContext.ResolvedSymbol {
            let live = try makeContext()
            backend = live.drawingBackend
            let context = live.recordingContext(size: CGSize(width: 8, height: 6))
            XCTAssertNil(context.storage.backend)
            storage = context.storage
            shared = context.storage.shared
            context.fill(Path(CGRect(x: 1, y: 2, width: 3, height: 2)), with: .color(.red))
            return .init(list: try XCTUnwrap(context.recording), size: CGSize(width: 8, height: 6))
        }
        let symbol = try makeSymbol()
        XCTAssertNil(backend)
        XCTAssertNil(storage)
        XCTAssertNil(shared)
        XCTAssertTrue(symbol.list is RBDisplayList)
        XCTAssertFalse(symbol.list.isEmpty)
        XCTAssertEqual(symbol.list.boundingRect, CGRect(x: 1, y: 2, width: 3, height: 2))
    }
}
