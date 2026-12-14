import Foundation
import VVD
import XCTest
@testable import VUI

final class RBShaderFilenameTests: XCTestCase {
    @MainActor
    func testDefaultCatalogLoadsWithEveryHalfFeatureCombination() async throws {
        try await withGraphicsTestDeviceContext { context in
            let required: GraphicsDeviceFeatures = [.float16Arithmetic, .float16InputOutput]
            let available = context.device.features
            var catalogKeys: Set<_Shader>?
            for features: GraphicsDeviceFeatures in [[], [.float16Arithmetic], [.float16InputOutput], required] {
                let selected = available.subtracting(required).union(available.intersection(features))
                let device = GraphicsDeviceFeatureMask(context.device, features: selected,
                    enforceHalfStageIO: true)
                let library = try RBDefaultLibrary(device: device)
                XCTAssertEqual(library.primitiveOutputUsesFloat16, selected.isSuperset(of: required))
                XCTAssertTrue(device.rejectedHalfStageIOShaders.isEmpty)
                XCTAssertFalse(library.shaderFunctions.isEmpty)
                var keys = Set(library.shaderFunctions.keys)
                let usesSourceOverPlane = keys.remove(.passPlaneSourceOver) != nil
                XCTAssertEqual(usesSourceOverPlane,
                    !library.primitiveOutputUsesFloat16 && selected.contains(.colorAttachmentInput))
                let ellipse = keys.remove(.primitiveEllipseLayer) != nil
                XCTAssertEqual(ellipse, usesSourceOverPlane)
                if ellipse {
                    let functions = try XCTUnwrap(library.shaderFunctions[.primitiveEllipseLayer])
                    XCTAssertNil(functions.fragmentFunction)
                    let layer = try XCTUnwrap(functions.layerFragmentFunction)
                    XCTAssertEqual(layer.colorAttachmentInputIndices.sorted(), [2])
                }
                for key: _Shader in [.pathColorTask, .pathEvenOddColorTask] {
                    let functions = try XCTUnwrap(library.shaderFunctions[key])
                    let root = functions.normalizedSourceOverFragmentFunction
                    let layer = functions.layerNormalizedSourceOverFragmentFunction
                    XCTAssertEqual(root != nil, usesSourceOverPlane)
                    XCTAssertEqual(layer != nil, usesSourceOverPlane)
                    if let root, let layer {
                        XCTAssertEqual(root.colorAttachmentInputIndices.sorted(), [0, 1])
                        XCTAssertEqual(layer.colorAttachmentInputIndices.sorted(), [1, 2])
                    }
                }
                if let catalogKeys { XCTAssertEqual(keys, catalogKeys) }
                else { catalogKeys = keys }
                XCTAssertEqual(library.shaderFunctions[.image]?.vertexFunction.functionName, "default_vertex")
                let color = device.loadedShaderOutputs.filter {
                    $0.key.split(separator: ".").first == "primitive_color"
                }
                XCTAssertEqual(color.count, 1)
                XCTAssertEqual(color.values.first, [library.primitiveOutputUsesFloat16 ? .half4 : .float4])
            }
        }
    }
}
