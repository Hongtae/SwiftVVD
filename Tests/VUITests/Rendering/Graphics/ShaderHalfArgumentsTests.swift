import Foundation
import XCTest
import VVD
@testable import VUI

final class ShaderHalfArgumentsTests: XCTestCase {
    private func fixture(_ name: String) throws -> (Data, VVD.SPIRVModule) {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "spv"))
        let data = try Data(contentsOf: url)
        return (data, try XCTUnwrap(VVD.SPIRVModule(data: data, name: "natural_color")))
    }

    private func request(_ data: Data, argument: VUI.Shader.Argument) -> RBShader {
        VUI.Shader(function: ShaderFunction(library: ShaderLibrary(data: data), name: "natural_color"),
                   arguments: [argument]).makeRBShader(in: EnvironmentValues())
    }

    func testScalarColorMarshallingSupportsNaturalHalfStorage() throws {
        let (data, shader) = try fixture("natural_color_scalar")
        XCTAssertEqual(shader.pushConstantLayouts.first?.size, 8)
        XCTAssertEqual(shader.pushConstantLayouts.first?.members.first?.dataType, .half4)
        let cases: [(VUI.Color, [UInt8])] = [
            (.init(.sRGBLinear, red: 0.8, green: 0.25, blue: 0.5, opacity: 0.75),
             [0x6f, 0x39, 0x75, 0x36, 0x6c, 0x38, 0x00, 0x3a]),
            (.init(.sRGB, red: 0.125, green: 0.5, blue: 0.25, opacity: 0.5),
             [0x01, 0x2c, 0x01, 0x34, 0x00, 0x30, 0x00, 0x38]),
            (.clear, [UInt8](repeating: 0, count: 8))
        ]
        for (color, bytes) in cases {
            let value = request(data, argument: .color(color))
            XCTAssertNoThrow(try value.closure.validateArguments(for: shader, usage: .shapeStyle))
            do {
                let packed = try value.backendArguments(for: shader, boundingRect: .zero)
                XCTAssertEqual(packed.pushConstants, Data(bytes))
            } catch { XCTFail("Natural scalar Half storage failed: \(error)") }
        }
    }

    func testColorArrayMarshallingSupportsNaturalHalfStride() throws {
        let (data, shader) = try fixture("natural_color_array")
        let member = try XCTUnwrap(shader.pushConstantLayouts.first?.members.first)
        XCTAssertEqual(member.dataType, .half4)
        XCTAssertEqual(member.count, 2)
        XCTAssertEqual(member.stride, 8)
        let value = request(data, argument: .colorArray([
            .init(.sRGBLinear, red: 0.8, green: 0.25, blue: 0.5, opacity: 0.75),
            .init(.sRGB, red: 0.125, green: 0.5, blue: 0.25, opacity: 0.5)]))
        XCTAssertNoThrow(try value.closure.validateArguments(for: shader, usage: .shapeStyle))
        do {
            let packed = try value.backendArguments(for: shader, boundingRect: .zero)
            XCTAssertEqual(packed.pushConstants, Data([
                0x6f, 0x39, 0x75, 0x36, 0x6c, 0x38, 0x00, 0x3a,
                0x01, 0x2c, 0x01, 0x34, 0x00, 0x30, 0x00, 0x38]))
        } catch { XCTFail("Natural array Half storage failed: \(error)") }
    }
}
