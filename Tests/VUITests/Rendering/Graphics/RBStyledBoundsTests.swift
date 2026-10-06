import Foundation
import XCTest
@testable import VUI
final class RBStyledBoundsTests: XCTestCase {
    func testBasisBounds() throws {
        let viewport = CGRect(x: 0, y: 0, width: 32, height: 32)
        for scene in 0..<basisSelectionSceneCount {
            let list = RBDisplayList(viewport: viewport)
            var context = GraphicsContext(recording: list, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
            context.clip(to: Path(viewport), style: .init(antialiased: false))
            basisSelectionScene(&context, scene: scene)
            XCTAssertEqual(list.items.count, 2)
            let item = try XCTUnwrap(list.items.last)
            let b = item.styledBounds(item.style, flags: [])
            let bits = [b.origin.x,b.origin.y,b.size.x,b.size.y].map(\.bitPattern)
            XCTAssertEqual(bits, basisReferences[scene], "scene \(scene)")
        }
    }
}
private let basisSelectionSceneCount = 64
private func basisSelectionScene(_ context: inout GraphicsContext, scene: Int) {
    let full = CGRect(x: 0, y: 0, width: 32, height: 32)
    let hard = FillStyle(antialiased: false)
    context.fill(Path(full), with: .color(.blue), style: hard)
    context.clip(to: Path(CGRect(x: 8.25, y: 6.75, width: 18.5, height: 19.25)), style: hard)
    let bases = [
        CGAffineTransform.identity,
        CGAffineTransform(a: 1.3, b: 0, c: 0, d: 0.7, tx: 1.1, ty: -0.9),
        CGAffineTransform(a: 0.8660254037844386, b: 0.5, c: -0.5, d: 0.8660254037844386, tx: 5.2, ty: -1.7),
        CGAffineTransform(a: 1, b: 0.3, c: -0.2, d: 0.8, tx: 1.1, ty: -0.9),
        CGAffineTransform(a: -0.9, b: 0.2, c: 0.15, d: 1.2, tx: 24, ty: 1.5),
        CGAffineTransform(a: 1, b: 1, c: 1, d: 1.0015, tx: 0.25, ty: -0.4),
        CGAffineTransform(a: 0, b: 0, c: 0, d: 1, tx: 12, ty: 0.75),
        CGAffineTransform(a: 0, b: 0, c: 0, d: 0, tx: 10, ty: 10)
    ]
    context.transform = bases[scene / 8]
    let effect = scene % 8 / 2
    if scene % 2 == 0 { context.addFilter(.blur(radius: 0.35)) }
    switch effect {
    case 0: context.addFilter(.brightness(0.125))
    case 1: context.addFilter(.blur(radius: 1.1))
    case 2: context.addFilter(.shadow(color: .black, radius: 1.2, x: 1.3, y: -0.7))
    default:
        var projection = ProjectionTransform()
        projection.m13 = 0.0175
        projection.m23 = -0.013
        context.addFilter(.projectionTransform(projection))
    }
    if scene % 2 != 0 { context.addFilter(.blur(radius: 0.35)) }
    context.transform = .identity
    context.blendMode = .copy
    context.fill(Path(CGRect(x: 6.125, y: 4.375, width: 15.75, height: 13.5)), with: .color(.white), style: hard)
}

private let basisReferences: [[UInt32]] = [
    [1090781184, 1087897600, 1097465856, 1094844416],
    [1090781184, 1087897600, 1097465856, 1094844416],
    [1090781184, 1087897600, 1100218368, 1098973184],
    [1090781184, 1087897600, 1100218368, 1098973184],
    [1090781184, 1087897600, 1100218368, 1097633630],
    [1090781184, 1087897600, 1100218368, 1097633630],
    [1090781184, 1087897600, 1094466410, 1097526622],
    [1090781184, 1087897600, 1094248056, 1098493952],
    [1090781184, 1087897600, 1097780432, 1094529844],
    [1090781184, 1087897600, 1097780432, 1094529844],
    [1090781184, 1087897600, 1100218368, 1097465858],
    [1090781184, 1087897600, 1100218368, 1097465858],
    [1090781184, 1087897600, 1100218368, 1096482292],
    [1090781184, 1087897600, 1100218368, 1096482294],
    [1090781184, 1087897600, 1099151483, 1100566446],
    [1090781184, 1087897600, 1099142210, 1100611584],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1099937630, 1099232890],
    [1090781184, 1087897600, 1099937630, 1099232890],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1099073791, 1098834672],
    [1090781184, 1087897600, 1099073791, 1098834672],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1090781184, 1087897600, 1100218368, 1100611584],
    [1094713344, 1086062592, 0, 0],
    [1094713344, 1086062592, 0, 0],
    [1094713344, 1089208320, 0, 0],
    [1094713344, 1089208320, 0, 0],
    [1094713344, 1079257333, 0, 0],
    [1094713344, 1079257333, 0, 1087834686],
    [1094713344, 1087860572, 0, 0],
    [1094713344, 1087676945, 0, 0],
    [1092616192, 1092616192, 0, 0],
    [1092616192, 1092616192, 0, 0],
    [1092616192, 1092616192, 0, 0],
    [1092616192, 1092616192, 0, 0],
    [1092616192, 1092616192, 0, 0],
    [1092616192, 1092616192, 0, 0],
    [1092616192, 1092616192, 0, 0],
    [1092616192, 1092616192, 0, 0],
]
