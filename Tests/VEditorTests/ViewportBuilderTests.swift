import XCTest
import VVD
@testable import VEditor

final class ViewportBuilderTests: XCTestCase {
    // An editor node can compose existing nodes without registering another
    // kind with the viewport or depending on the game runtime.
    private struct Guides: ViewportNode {
        let offsets: [Double]

        var viewportGroup: ViewportGroup {
            ViewportGroup {
                for x in offsets {
                    GridRenderer(2, 4).translate(x, 0, 0)
                }
            }
        }
    }

    func testGroupsKeepPlacementOrderAndPropagateTransforms() {
        let guides = Guides(offsets: [-1, 1])
        func make(_ visible: Bool, wide: Bool) -> ViewportGroup {
            ViewportGroup {
                if visible {
                    guides.scale(2, 1, 1).translate(3, 0, 0)
                }
                if wide {
                    GridRenderer(10, 5)
                } else {
                    GridRenderer(5, 10)
                }
            }
        }
        let group = make(true, wide: true)
        XCTAssertEqual(group.items.count, 3)
        XCTAssertEqual(group.items.map { $0.transform.translation.x }, [1, 5, 0])
        XCTAssertEqual(group.items.map { $0.transform.matrix3.m11 }, [2, 2, 1])
        XCTAssertEqual(group.items.compactMap { $0.renderer as? GridRenderer },
                       [GridRenderer(2, 4), GridRenderer(2, 4), GridRenderer(10, 5)])
        XCTAssertEqual(guides.viewportGroup.items.map { $0.transform.translation.x }, [-1, 1])
        XCTAssertEqual(group, make(true, wide: true))
        XCTAssertNotEqual(group, make(true, wide: false))
        XCTAssertEqual(make(false, wide: true), GridRenderer(10, 5).viewportGroup)
        XCTAssertNotEqual(guides.viewportGroup, Guides(offsets: [1, -1]).viewportGroup)
        XCTAssertEqual(Guides(offsets: []).viewportGroup, ViewportGroup {})
    }
}
