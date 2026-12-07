import Foundation
import VVD
import XCTest

final class CompressionTests: XCTestCase {
    func testZstdRoundTripThroughMemoryStreams() throws {
        let input = Data(repeating: 0x5a, count: 4096)
        let encoded = OutputStream.toMemory()
        guard case .success = compress(input: InputStream(data: input),
                                       inputBytes: input.count, output: encoded,
                                       method: .balance) else {
            return XCTFail("Zstandard compression failed")
        }
        let compressed = try XCTUnwrap(encoded.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)

        let decoded = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: compressed),
                                         output: decoded, algorithm: .zstd) else {
            return XCTFail("Zstandard decompression failed")
        }
        XCTAssertEqual(decoded.property(forKey: .dataWrittenToMemoryStreamKey) as? Data, input)
    }
}
