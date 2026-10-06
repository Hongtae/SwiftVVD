import Foundation
import XCTest
@testable import VUI

final class RBLayerMaskCopyTests: XCTestCase {
    private struct Stage: Decodable {
        let flags: UInt32
        let bounds: [Float]
        let alpha: UInt32
        let mode: UInt8
    }
    private struct Reference: Decodable {
        let scene: Int
        let stages: [Stage]
    }

    private func source(_ scene: Int) throws -> (RBDisplayList.LayerClip, RBDisplayList.Contents) {
        let viewport = CGRect(x: 0, y: 0, width: 32, height: 32)
        let list = RBDisplayList(viewport: viewport)
        var context = GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
        context.clip(to: Path(viewport), style: .init(antialiased: false))
        appendMask(&context, scene: scene)
        let clip = try XCTUnwrap(context.storage.state.pointee.clip?.clip as? RBDisplayList.LayerClip)
        return (clip, try XCTUnwrap(list.builder.moveContents()))
    }

    private func basis(_ scene: Int) -> CGAffineTransform {
        scene >= 96 ? .init(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25) : .identity
    }

    func testRetainedMaskCopiesOwnLayersAndApplyEachReceivingStageOnce() throws {
        let references = try JSONDecoder().decode([Reference].self,
            from: XCTUnwrap(Data(base64Encoded: records)))
        XCTAssertEqual(references.count, 16)
        for reference in references {
            var (clip, owner) = try source(reference.scene)
            defer { withExtendedLifetime(owner) {} }
            for (index, expected) in reference.stages.enumerated() {
                let original = clip
                let layer = try XCTUnwrap(original.contents.rootLayer)
                let items = Array(layer.items)
                let originalFlags = layer.flags
                let transforms = try items.map {
                    try XCTUnwrap($0 as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>).transform
                }
                let builder = RBDisplayList.Builder()
                builder.setProfile(.init(rawValue: index == 0 ? 0 : 2))
                let receiving = index == 0 ? basis(reference.scene) : .identity
                let transform = RBDisplayList.CachedTransform(builder: builder, transform: receiving)
                let node = try XCTUnwrap(original.registeredCopy(using: transform, tail: nil, inverse: false))
                let copy = try XCTUnwrap(node.value as? RBDisplayList.LayerClip)
                let copiedLayer = try XCTUnwrap(copy.contents.rootLayer)
                XCTAssertFalse(copiedLayer === layer, "scene \(reference.scene), stage \(index)")
                XCTAssertFalse(copy.contents === original.contents)
                XCTAssertEqual(copiedLayer.flags, expected.flags)
                XCTAssertEqual(copy.opacity.bitPattern, expected.alpha)
                XCTAssertEqual(copy.mode, expected.mode)
                XCTAssertEqual([copy.bounds.origin.x, copy.bounds.origin.y,
                                copy.bounds.size.x, copy.bounds.size.y].map(\.bitPattern),
                               expected.bounds.map(\.bitPattern))
                XCTAssertEqual(copy.command.transform, .identity)
                guard case let .layer(commandContents, _, _) = copy.command.contents else {
                    return XCTFail("A retained layer requires its owned command contents")
                }
                XCTAssertTrue(commandContents === copy.contents)
                let copiedItems = Array(copiedLayer.items)
                XCTAssertEqual(copiedItems.count, items.count)
                for (position, item) in copiedItems.enumerated() {
                    XCTAssertFalse(item === items[position])
                    let typed = try XCTUnwrap(item as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>)
                    XCTAssertEqual(typed.transform,
                        (RBAffineTransform(transforms[position]) * RBAffineTransform(receiving)).cgAffineTransform)
                }
                XCTAssertEqual(layer.flags, originalFlags)
                XCTAssertEqual(Array(layer.items).map(ObjectIdentifier.init), items.map(ObjectIdentifier.init))
                for (position, item) in items.enumerated() {
                    XCTAssertEqual((item as! RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>).transform,
                                   transforms[position])
                }
                XCTAssertNil(node.next)
                clip = copy
                owner = try XCTUnwrap(builder.moveContents())
            }
        }
    }

    func testCopiedMaskOutlivesItsPreparationBuilder() throws {
        let (original, sourceOwner) = try source(100)
        defer { withExtendedLifetime(sourceOwner) {} }
        var receivingOwner: RBDisplayList.Contents?
        weak var observed: RBDisplayList.Builder?
        var result: RBDisplayList.LayerClip?
        do {
            let builder = RBDisplayList.Builder()
            observed = builder
            builder.setProfile(.init(rawValue: 2))
            let transform = RBDisplayList.CachedTransform(builder: builder, transform: basis(100))
            result = try XCTUnwrap(original.registeredValueCopy(using: transform, tail: nil, inverse: false) as? RBDisplayList.LayerClip)
            receivingOwner = builder.moveContents()
        }
        XCTAssertNil(observed)
        let copy = try XCTUnwrap(result)
        let layer = try XCTUnwrap(copy.contents.rootLayer)
        XCTAssertFalse(layer === original.contents.rootLayer)
        XCTAssertEqual(layer.items.count, 2)
        XCTAssertEqual(layer.flags & 2, 2)
        XCTAssertEqual(copy.command.transform, .identity)
        XCTAssertFalse(copy.bounds.isEmpty)
        withExtendedLifetime(receivingOwner) {}
    }

    private func appendMask(_ context: inout GraphicsContext, scene: Int) {
        let kind = scene % 8
        let colored = scene >= 64
        let oval = Path(ellipseIn: CGRect(x: 3.75, y: 2.25, width: 18.5, height: 20.25))
        let small = Path(ellipseIn: CGRect(x: 9.25, y: 7.75, width: 4.5, height: 5.25))
        if kind == 3 { context.translateBy(x: 1.25, y: -0.5) }
        if kind == 5 { context.clip(to: oval) }
        context.clipToLayer(opacity: kind == 2 ? 0.73 : 0.37,
                            options: kind == 1 ? .inverse : []) { mask in
            if kind == 3 { mask.transform = .identity }
            if kind == 4 {
                mask.clipToLayer(opacity: 0.61) { nested in
                    nested.fill(oval, with: .color(.white))
                    nested.fill(small, with: .color(.white))
                }
            }
            mask.fill(oval, with: .color((colored ? Color.black : .white).opacity(kind == 2 ? 0.5 : 1)))
            mask.fill(small, with: .color((colored ? Color.red : .white).opacity(kind == 2 ? 0.25 : 1)))
        }
        if kind == 3 { context.transform = .identity }
        if kind == 7 {
            context.clipToLayer(opacity: 0.83, options: colored ? .inverse : []) { mask in
                mask.fill(Path(CGRect(x: 4, y: 3, width: 17, height: 18)), with: .color(.white))
                mask.fill(Path(ellipseIn: CGRect(x: 15, y: 12, width: 10, height: 12)), with: .color(.white))
            }
        }
    }
    private let records = "W3sic2NlbmUiOjAsInN0YWdlcyI6W3siZmxhZ3MiOjAsImJvdW5kcyI6WzMuNzUsMi4yNSwxOC41LDIwLjI1XSwiYWxwaGEiOjEwNTI2MDI1MzIsIm1vZGUiOjB9LHsiZmxhZ3MiOjIsImJvdW5kcyI6WzMuNzUsMi4yNSwxOC41LDIwLjI1XSwiYWxwaGEiOjEwNTI2MDI1MzIsIm1vZGUiOjB9XX0seyJzY2VuZSI6MSwic3RhZ2VzIjpbeyJmbGFncyI6MCwiYm91bmRzIjpbLTEuNzAxNDExNzMzMTkyNjQ0M2UrMzgsLTEuNzAxNDExNzMzMTkyNjQ0M2UrMzgsMy40MDI4MjM0NjYzODUyODg2ZSszOCwzLjQwMjgyMzQ2NjM4NTI4ODZlKzM4XSwiYWxwaGEiOjEwNTI2MDI1MzIsIm1vZGUiOjF9LHsiZmxhZ3MiOjIsImJvdW5kcyI6Wy0xLjcwMTQxMTczMzE5MjY0NDNlKzM4LC0xLjcwMTQxMTczMzE5MjY0NDNlKzM4LDMuNDAyODIzNDY2Mzg1Mjg4NmUrMzgsMy40MDI4MjM0NjYzODUyODg2ZSszOF0sImFscGhhIjoxMDUyNjAyNTMyLCJtb2RlIjoxfV19LHsic2NlbmUiOjIsInN0YWdlcyI6W3siZmxhZ3MiOjAsImJvdW5kcyI6WzMuNzUsMi4yNSwxOC41LDIwLjI1XSwiYWxwaGEiOjEwNjA4MjMzNjgsIm1vZGUiOjB9LHsiZmxhZ3MiOjIsImJvdW5kcyI6WzMuNzUsMi4yNSwxOC41LDIwLjI1XSwiYWxwaGEiOjEwNjA4MjMzNjgsIm1vZGUiOjB9XX0seyJzY2VuZSI6Mywic3RhZ2VzIjpbeyJmbGFncyI6MCwiYm91bmRzIjpbMy43NSwyLjI1LDE4LjUsMjAuMjVdLCJhbHBoYSI6MTA1MjYwMjUzMiwibW9kZSI6MH0seyJmbGFncyI6MiwiYm91bmRzIjpbMy43NSwyLjI1LDE4LjUsMjAuMjVdLCJhbHBoYSI6MTA1MjYwMjUzMiwibW9kZSI6MH1dfSx7InNjZW5lIjo0LCJzdGFnZXMiOlt7ImZsYWdzIjowLCJib3VuZHMiOlszLjc1LDIuMjUsMTguNSwyMC4yNV0sImFscGhhIjoxMDUyNjAyNTMyLCJtb2RlIjowfSx7ImZsYWdzIjoyLCJib3VuZHMiOlszLjc1LDIuMjUsMTguNSwyMC4yNV0sImFscGhhIjoxMDUyNjAyNTMyLCJtb2RlIjowfV19LHsic2NlbmUiOjUsInN0YWdlcyI6W3siZmxhZ3MiOjAsImJvdW5kcyI6WzMuNzUsMi4yNSwxOC41LDIwLjI1XSwiYWxwaGEiOjEwNTI2MDI1MzIsIm1vZGUiOjB9LHsiZmxhZ3MiOjIsImJvdW5kcyI6WzMuNzUsMi4yNSwxOC41LDIwLjI1XSwiYWxwaGEiOjEwNTI2MDI1MzIsIm1vZGUiOjB9XX0seyJzY2VuZSI6Niwic3RhZ2VzIjpbeyJmbGFncyI6MCwiYm91bmRzIjpbMy43NSwyLjI1LDE4LjUsMjAuMjVdLCJhbHBoYSI6MTA1MjYwMjUzMiwibW9kZSI6MH0seyJmbGFncyI6MiwiYm91bmRzIjpbMy43NSwyLjI1LDE4LjUsMjAuMjVdLCJhbHBoYSI6MTA1MjYwMjUzMiwibW9kZSI6MH1dfSx7InNjZW5lIjo3LCJzdGFnZXMiOlt7ImZsYWdzIjowLCJib3VuZHMiOls0LjAsMy4wLDIxLjAsMjEuMF0sImFscGhhIjoxMDYyNTAxMDg5LCJtb2RlIjowfSx7ImZsYWdzIjoyLCJib3VuZHMiOls0LjAsMy4wLDIxLjAsMjEuMF0sImFscGhhIjoxMDYyNTAxMDg5LCJtb2RlIjowfV19LHsic2NlbmUiOjk2LCJzdGFnZXMiOlt7ImZsYWdzIjowLCJib3VuZHMiOlsyLjk2ODc1LDEuNDY4NzUsMTguNzE4NzUsMjIuNTYyNV0sImFscGhhIjoxMDUyNjAyNTMyLCJtb2RlIjowfSx7ImZsYWdzIjoyLCJib3VuZHMiOlsyLjk2ODc1LDEuNDY4NzUsMTguNzE4NzUsMjIuNTYyNV0sImFscGhhIjoxMDUyNjAyNTMyLCJtb2RlIjowfV19LHsic2NlbmUiOjk3LCJzdGFnZXMiOlt7ImZsYWdzIjowLCJib3VuZHMiOlstMS43MDE0MTE3MzMxOTI2NDQzZSszOCwtMS43MDE0MTE3MzMxOTI2NDQzZSszOCwzLjQwMjgyMzQ2NjM4NTI4ODZlKzM4LDMuNDAyODIzNDY2Mzg1Mjg4NmUrMzhdLCJhbHBoYSI6MTA1MjYwMjUzMiwibW9kZSI6MX0seyJmbGFncyI6MiwiYm91bmRzIjpbLTEuNzAxNDExNzMzMTkyNjQ0M2UrMzgsLTEuNzAxNDExNzMzMTkyNjQ0M2UrMzgsMy40MDI4MjM0NjYzODUyODg2ZSszOCwzLjQwMjgyMzQ2NjM4NTI4ODZlKzM4XSwiYWxwaGEiOjEwNTI2MDI1MzIsIm1vZGUiOjF9XX0seyJzY2VuZSI6OTgsInN0YWdlcyI6W3siZmxhZ3MiOjAsImJvdW5kcyI6WzIuOTY4NzUsMS40Njg3NSwxOC43MTg3NSwyMi41NjI1XSwiYWxwaGEiOjEwNjA4MjMzNjgsIm1vZGUiOjB9LHsiZmxhZ3MiOjIsImJvdW5kcyI6WzIuOTY4NzUsMS40Njg3NSwxOC43MTg3NSwyMi41NjI1XSwiYWxwaGEiOjEwNjA4MjMzNjgsIm1vZGUiOjB9XX0seyJzY2VuZSI6OTksInN0YWdlcyI6W3siZmxhZ3MiOjAsImJvdW5kcyI6WzIuOTY4NzUsMS40Njg3NSwxOC43MTg3NSwyMi41NjI1XSwiYWxwaGEiOjEwNTI2MDI1MzIsIm1vZGUiOjB9LHsiZmxhZ3MiOjIsImJvdW5kcyI6WzIuOTY4NzUsMS40Njg3NSwxOC43MTg3NSwyMi41NjI1XSwiYWxwaGEiOjEwNTI2MDI1MzIsIm1vZGUiOjB9XX0seyJzY2VuZSI6MTAwLCJzdGFnZXMiOlt7ImZsYWdzIjowLCJib3VuZHMiOlsyLjk2ODc1LDEuNDY4NzUsMTguNzE4NzUsMjIuNTYyNV0sImFscGhhIjoxMDUyNjAyNTMyLCJtb2RlIjowfSx7ImZsYWdzIjoyLCJib3VuZHMiOlsyLjk2ODc1LDEuNDY4NzUsMTguNzE4NzUsMjIuNTYyNV0sImFscGhhIjoxMDUyNjAyNTMyLCJtb2RlIjowfV19LHsic2NlbmUiOjEwMSwic3RhZ2VzIjpbeyJmbGFncyI6MCwiYm91bmRzIjpbMi45Njg3NSwxLjQ2ODc1LDE4LjcxODc1LDIyLjU2MjVdLCJhbHBoYSI6MTA1MjYwMjUzMiwibW9kZSI6MH0seyJmbGFncyI6MiwiYm91bmRzIjpbMi45Njg3NSwxLjQ2ODc1LDE4LjcxODc1LDIyLjU2MjVdLCJhbHBoYSI6MTA1MjYwMjUzMiwibW9kZSI6MH1dfSx7InNjZW5lIjoxMDIsInN0YWdlcyI6W3siZmxhZ3MiOjAsImJvdW5kcyI6WzIuOTY4NzUsMS40Njg3NSwxOC43MTg3NSwyMi41NjI1XSwiYWxwaGEiOjEwNTI2MDI1MzIsIm1vZGUiOjB9LHsiZmxhZ3MiOjIsImJvdW5kcyI6WzIuOTY4NzUsMS40Njg3NSwxOC43MTg3NSwyMi41NjI1XSwiYWxwaGEiOjEwNTI2MDI1MzIsIm1vZGUiOjB9XX0seyJzY2VuZSI6MTAzLCJzdGFnZXMiOlt7ImZsYWdzIjowLCJib3VuZHMiOlstMS43MDE0MTE3MzMxOTI2NDQzZSszOCwtMS43MDE0MTE3MzMxOTI2NDQzZSszOCwzLjQwMjgyMzQ2NjM4NTI4ODZlKzM4LDMuNDAyODIzNDY2Mzg1Mjg4NmUrMzhdLCJhbHBoYSI6MTA2MjUwMTA4OSwibW9kZSI6MX0seyJmbGFncyI6MiwiYm91bmRzIjpbLTEuNzAxNDExNzMzMTkyNjQ0M2UrMzgsLTEuNzAxNDExNzMzMTkyNjQ0M2UrMzgsMy40MDI4MjM0NjYzODUyODg2ZSszOCwzLjQwMjgyMzQ2NjM4NTI4ODZlKzM4XSwiYWxwaGEiOjEwNjI1MDEwODksIm1vZGUiOjF9XX1d"
}
