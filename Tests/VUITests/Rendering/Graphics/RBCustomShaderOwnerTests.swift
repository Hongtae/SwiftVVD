import Foundation
import XCTest
@testable import VUI

final class RBCustomShaderOwnerTests: XCTestCase {
    private final class RetirementCompletion {
        let done: DispatchSemaphore
        init(_ done: DispatchSemaphore) { self.done = done }
        deinit { done.signal() }
    }

    private final class WeakOwner {
        weak var shader: RBShader?
        weak var wrapper: AnyObject?
        weak var closure: RBCustomShader.Closure?
        weak var function: RBCustomShader.Function?
        weak var library: RBCustomShader.Library?

        init(_ shader: RBShader? = nil) {
            self.shader = shader
            wrapper = shader?.library
            closure = shader?.closure
            function = shader?.closure.function
            library = shader?.closure.function.library
        }
    }

    private func expectRetirement(_ owner: WeakOwner,
                                  file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(5)
        while (owner.library != nil || owner.function != nil) && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.005)
        }
        XCTAssertNil(owner.shader, file: file, line: line)
        XCTAssertNil(owner.wrapper, file: file, line: line)
        XCTAssertNil(owner.closure, file: file, line: line)
        XCTAssertNil(owner.function, file: file, line: line)
        XCTAssertNil(owner.library, file: file, line: line)
    }

    func testResolvedNamesPreserveUTF16IdentityWithinOneLibrary() {
        for library in [ShaderLibrary(data: Data([0])), ShaderLibrary(url: URL(fileURLWithPath: "/shader-owner.spv"))] {
            let composed = "shade_한글"
            let decomposed = "shade_\u{1112}\u{1161}\u{11ab}\u{1100}\u{1173}\u{11af}"
            XCTAssertEqual(composed, decomposed)
            XCTAssertNotEqual(Array(composed.utf16), Array(decomposed.utf16))
            for (first, second) in [(composed, decomposed), ("CaseSensitive", "casesensitive"), ("", "_other")] {
                let a = Shader(function: library[dynamicMember: first], arguments: []).makeRBShader(in: nil)
                let same = Shader(function: library[dynamicMember: first], arguments: []).makeRBShader(in: nil)
                let b = Shader(function: library[dynamicMember: second], arguments: []).makeRBShader(in: nil)
                XCTAssertEqual(a, same)
                XCTAssertNotEqual(a, b)
            }
        }
    }

    @inline(never)
    private func installStyle(_ kind: Int, in list: RBDisplayList) -> WeakOwner {
        let library = ShaderLibrary(data: Data([0]))
        var shader = Shader(function: library[dynamicMember: "entry"], arguments: [.float(0.25)])
        if kind == 0 { shader.options.insert(.colorFilter) }
        if kind == 1 { shader.options.insert(.distortionFilter) }
        let resolved = shader.makeRBShader(in: nil)
        let weak = WeakOwner()
        weak.shader = resolved
        weak.wrapper = Mirror(reflecting: library).children.first!.value as AnyObject
        let style: RBDisplayList.Style
        if kind == 0 {
            style = RBDisplayList.FilterStyle(builder: list.builder,
                filter: RBFilter.Custom(closure: resolved.closure, options: resolved.options),
                transform: .identity, hasClip: false, filterOptions: [])
        } else {
            let border = CGSize(width: 2, height: 3)
            style = RBDisplayList.CustomEffectStyle(builder: list.builder,
                closure: resolved.closure, options: resolved.options, border: border,
                transform: .identity, hasClip: false, filterOptions: [])
        }
        list.drawingState.pointee.addStyle(style)
        return weak
    }

    func testRecordedStylesReleaseShaderAndPublicLibraryWrappers() {
        for kind in 0..<3 {
            let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 32, height: 24))
            let weak = installStyle(kind, in: list)
            XCTAssertNil(weak.shader, "kind \(kind)")
            XCTAssertNil(weak.wrapper, "kind \(kind)")
            withExtendedLifetime(list) {}
        }
    }

    func testInactiveFunctionReusesIdentityAndOneActiveLibraryLease() {
        for source in [ShaderLibrary.Storage.Source.data(Data([0])), .url(URL(fileURLWithPath: "/shader-owner.spv"))] {
            let wrapper = RBShaderLibrary(source: source)
            let library = wrapper.library
            XCTAssertEqual(library.referenceCount, 1)
            let first = library.internFunction("entry")
            let identifier = first.identifier
            XCTAssertEqual(library.referenceCount, 2)
            XCTAssertEqual(first.referenceCount, 1)
            let second = library.internFunction("entry")
            XCTAssertTrue(first === second)
            XCTAssertEqual(first.referenceCount, 2)
            XCTAssertEqual(library.referenceCount, 2)
            let other = library.internFunction("other")
            XCTAssertEqual(library.referenceCount, 3)
            first.release()
            XCTAssertEqual(second.referenceCount, 1)
            second.release()
            XCTAssertEqual(first.referenceCount, 0)
            XCTAssertEqual(library.referenceCount, 2)
            let reactivated = library.internFunction("entry")
            XCTAssertTrue(reactivated === first)
            XCTAssertEqual(reactivated.identifier, identifier)
            XCTAssertEqual(reactivated.referenceCount, 1)
            XCTAssertEqual(library.referenceCount, 3)
            reactivated.release()
            other.release()
            XCTAssertEqual(library.referenceCount, 1)
            withExtendedLifetime(wrapper) {}
        }
    }

    func testLibraryIdentitySeparatesEqualSourcesAndFunctionIdentifiers() {
        let first = ShaderLibrary(data: Data([0]))
        let second = ShaderLibrary(data: Data([0]))
        let a = Shader(function: first[dynamicMember: "entry"], arguments: []).makeRBShader(in: nil)
        let b = Shader(function: second[dynamicMember: "entry"], arguments: []).makeRBShader(in: nil)
        XCTAssertNotEqual(first, second)
        XCTAssertNotEqual(a, b)
        XCTAssertFalse(a.closure.function === b.closure.function)
        let identifiers = [first.rbLibrary.library.identifier, second.rbLibrary.library.identifier,
                           a.closure.function.identifier, b.closure.function.identifier]
        XCTAssertEqual(Set(identifiers).count, 4)
    }

    func testShaderCopySharesClosureUntilMutationAddsFunctionReference() {
        let library = ShaderLibrary(data: Data([0]))
        let shader = Shader(function: library[dynamicMember: "entry"], arguments: [.float(0.25)]).makeRBShader(in: nil)
        let function = shader.closure.function
        XCTAssertEqual(function.referenceCount, 1)
        var copy: RBShader? = shader.copy()
        XCTAssertTrue(shader.closure === copy?.closure)
        XCTAssertEqual(function.referenceCount, 1)
        copy?.setArgument(.init(type: .float, floats: [0.75]), at: 0)
        XCTAssertFalse(shader.closure === copy?.closure)
        XCTAssertTrue(function === copy?.closure.function)
        XCTAssertEqual(function.referenceCount, 2)
        XCTAssertEqual(library.rbLibrary.library.referenceCount, 2)
        XCTAssertEqual(shader.arguments[0].floats, [0.25])
        XCTAssertEqual(copy?.arguments[0].floats, [0.75])
        copy = nil
        XCTAssertEqual(function.referenceCount, 1)
        withExtendedLifetime(shader) {}
    }

    @inline(never)
    private func retainClosure(_ destination: inout RBCustomShader.Closure?) -> WeakOwner {
        let library = ShaderLibrary(data: Data([0]))
        let shader = Shader(function: library[dynamicMember: "entry"], arguments: [.float(0.25)]).makeRBShader(in: nil)
        destination = shader.closure
        return WeakOwner(shader)
    }

    func testClosureOutlivesWrappersAndRetiresFunctionTable() {
        var closure: RBCustomShader.Closure?
        let owner = retainClosure(&closure)
        XCTAssertNil(owner.shader)
        XCTAssertNil(owner.wrapper)
        XCTAssertEqual(owner.function?.referenceCount, 1)
        XCTAssertEqual(owner.library?.referenceCount, 1)
        XCTAssertEqual(closure?.arguments[0].floats, [0.25])
        closure = nil
        expectRetirement(owner)
    }

    @inline(never)
    private func recordPublicFilter(_ kind: Int, in list: RBDisplayList) -> WeakOwner {
        let library = ShaderLibrary(data: Data([0]))
        let shader = Shader(function: library[dynamicMember: "entry"], arguments: [.float(0.25)])
        var drawing = GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: CGRect(x: 0, y: 0, width: 32, height: 24),
                          contentScaleFactor: 1, resourceCommandQueue: nil))
        let filter: GraphicsContext.Filter
        switch kind {
        case 0: filter = .colorShader(shader)
        case 1: filter = .distortionShader(shader, maxSampleOffset: CGSize(width: 2, height: 3))
        default: filter = .layerShader(shader, maxSampleOffset: CGSize(width: 2, height: 3))
        }
        drawing.addFilter(filter, options: .linearColor)
        let owner = WeakOwner()
        owner.wrapper = library.rbLibrary
        if case let .resolvedShader(closure, _, _) = list.drawingState.pointee.style!.executionFilter.style {
            owner.closure = closure
            owner.function = closure.function
            owner.library = closure.function.library
        } else {
            XCTFail("Recorded filter must retain its resolved operand")
        }
        return owner
    }

    @inline(never)
    private func retireContents(of list: RBDisplayList) {
        let contents = list.moveContents()
        withExtendedLifetime(contents) {}
    }

    func testPublicFilterCopySurvivesSourceArenaAndRetiresWithReceiver() throws {
        for kind in 0..<3 {
            let viewport = CGRect(x: 0, y: 0, width: 32, height: 24)
            let source = RBDisplayList(viewport: viewport)
            let receiver = RBDisplayList(viewport: viewport)
            let sourceDone = DispatchSemaphore(value: 0)
            source.builder.heap.ownObject(RetirementCompletion(sourceDone))
            let owner = recordPublicFilter(kind, in: source)
            XCTAssertNil(owner.wrapper)
            let original = try XCTUnwrap(source.drawingState.pointee.style)
            let copied = original.copy(using: receiver.builder)
            receiver.drawingState.pointee.addStyle(copied)
            XCTAssertFalse(original === copied)
            retireContents(of: source)
            XCTAssertEqual(sourceDone.wait(timeout: .now() + 5), .success)
            XCTAssertEqual(owner.function?.referenceCount, 1)
            XCTAssertEqual(owner.library?.referenceCount, 1)
            if case let .resolvedShader(closure, options, border) = copied.executionFilter.style {
                XCTAssertTrue(closure === owner.closure)
                XCTAssertEqual(closure.arguments[0].floats, [0.25])
                XCTAssertEqual(options.contains(.colorFilter), kind == 0)
                XCTAssertEqual(options.contains(.distortionFilter), kind == 1)
                XCTAssertEqual(border, kind == 0 ? .zero : CGSize(width: 2, height: 3))
            } else {
                XCTFail("Receiving Style lost its resolved operand")
            }
            XCTAssertEqual(copied.filterOptions, .linearColor)
            retireContents(of: receiver)
            expectRetirement(owner)
            withExtendedLifetime((source, receiver, original, copied)) {}
        }
    }
}
