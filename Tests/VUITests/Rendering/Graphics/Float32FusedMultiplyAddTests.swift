import Foundation
import VVD
import XCTest
@testable import VUI

final class Float32FusedMultiplyAddTests: XCTestCase {
    @MainActor
    func testFusedArithmeticPreservesRoundingAndIndependentDivision() async throws {
        try await withGraphicsTestDeviceContext { context in
            let device = context.device
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: .compute))
            // IEEE boundaries, cancellation and arbitrary exponent/sign patterns.
            // The oracle uses the CPU fused operation, independent of the shader.
            let boundary: [UInt32] = [0, 0x80000000, 1, 0x80000001,
                0x7fffff, 0x807fffff, 0x800000, 0x80800000, 0x3f800000,
                0xbf800000, 0x3f800001, 0x3f7fffff, 0x7f7fffff, 0xff7fffff,
                0x7f800000, 0xff800000, 0x7fc00123]
            var operands: [SIMD4<UInt32>] = [
                SIMD4(Float(28.75).bitPattern, Float(7.1875).bitPattern, 0, 0),
                SIMD4(Float(5.375).bitPattern, Float(0.1111111119389534).bitPattern,
                      Float(-0.20659732818603516).bitPattern, 0)
            ]
            for a in boundary {
                for b in boundary {
                    for c in boundary { operands.append(SIMD4(a, b, c, 0)) }
                }
            }
            var seed: UInt64 = 0x923bd189ef09cd72
            func randomBits() -> UInt32 {
                seed ^= seed << 13
                seed ^= seed >> 7
                seed ^= seed << 17
                return UInt32(truncatingIfNeeded: seed)
            }
            for index in 0..<16384 {
                let a = randomBits(), b = randomBits()
                let c = index.isMultiple(of: 4)
                    ? (-(Float(bitPattern: a) * Float(bitPattern: b))).bitPattern : randomBits()
                operands.append(SIMD4(a, b, c, 0))
            }
            operands[0].w = UInt32(operands.count)
            let expected = operands.map {
                Float(bitPattern: $0.z).addingProduct(Float(bitPattern: $0.x),
                                                     Float(bitPattern: $0.y)).bitPattern
            }
            let length = operands.count * MemoryLayout<SIMD4<UInt32>>.stride
            let input = try XCTUnwrap(device.makeBuffer(length: length,
                storageMode: .shared, cpuCacheMode: .defaultCache))
            operands.withUnsafeBytes { bytes in
                input.contents()!.copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
            }
            input.flush()
            var division: UInt32?
            let variants = device.features.contains(.float32FusedMultiplyAdd)
                ? ["float32_fma", "float32_fma_native"] : ["float32_fma"]
            for name in variants {
                let url = try XCTUnwrap(Bundle.module.url(forResource: name + ".comp", withExtension: "spv"))
                let shader = try XCTUnwrap(SPIRVModule(data: Data(contentsOf: url), name: name))
                let module = try XCTUnwrap(device.makeShaderModule(from: shader))
                let pipeline = try XCTUnwrap(device.makeComputePipelineState(descriptor: .init(
                    computeFunction: module.makeFunction(name: name, stage: .compute))))
                let bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
                    .init(binding: 0, type: .storageBuffer, arrayLength: 1),
                    .init(binding: 1, type: .storageBuffer, arrayLength: 1)
                ])))
                let outputLength = operands.count * MemoryLayout<SIMD2<UInt32>>.stride
                let output = try XCTUnwrap(device.makeBuffer(length: outputLength,
                    storageMode: .shared, cpuCacheMode: .defaultCache))
                output.contents()!.initializeMemory(as: UInt8.self, repeating: 0, count: outputLength)
                output.flush()
                bindings.setBuffer(input, offset: 0, length: length, binding: 0)
                bindings.setBuffer(output, offset: 0, length: outputLength, binding: 1)
                let command = try XCTUnwrap(queue.makeCommandBuffer())
                let encoder = try XCTUnwrap(command.makeComputeCommandEncoder())
                encoder.setComputePipelineState(pipeline)
                encoder.setResource(bindings, index: 0)
                encoder.dispatch(numGroupX: (operands.count + 63) / 64, numGroupY: 1, numGroupZ: 1)
                encoder.endEncoding()
                let completed = DispatchSemaphore(value: 0)
                command.addCompletedHandler { _, error in
                    XCTAssertNil(error)
                    completed.signal()
                }
                try command.commit()
                XCTAssertEqual(completed.wait(timeout: .now() + 30), .success)
                let actual = output.contents()!.assumingMemoryBound(to: SIMD2<UInt32>.self)
                var failures = 0
                for index in operands.indices {
                    let bits = actual[index].x
                    let bothNaN = (bits & 0x7fffffff) > 0x7f800000 &&
                                  (expected[index] & 0x7fffffff) > 0x7f800000
                    if bits != expected[index] && !bothNaN {
                        failures += 1
                        if failures <= 8 {
                            XCTFail("\(name) input \(operands[index]): \(String(bits, radix: 16)) != \(String(expected[index], radix: 16))")
                        }
                    }
                }
                XCTAssertEqual(failures, 0, "\(name): \(operands.count) fused results")
                if let division {
                    XCTAssertEqual(actual[0].y, division,
                        "Float32 RTE for explicit FMA must preserve independent division policy")
                } else { division = actual[0].y }
                print("FMA_GPU \(name) inputs=\(operands.count) failures=\(failures) division=\(String(actual[0].y, radix: 16))")
            }
        }
    }
}
