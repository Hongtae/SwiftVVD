import Foundation
import XCTest
import VVD
@testable import VUI

final class RBHeapTests: XCTestCase {
    private struct Request: Decodable {
        let size: Int
        let mask: Int
        let result: [Int]
        let current: [Int]
        let end: [Int]
        let entries: [[[Int]]]
    }
    private struct Reference: Decodable {
        let capacity: Int
        let offset: Int
        let requests: [Request]
    }
    private struct Region {
        let address: UInt
        let size: Int
    }

    private func references() throws -> [Reference] {
        let output = OutputStream.toMemory()
        let input = InputStream(data: try XCTUnwrap(Data(base64Encoded: records, options: .ignoreUnknownCharacters)))
        guard case .success = decompress(input: input, output: output, algorithm: .zstd) else {
            throw NSError(domain: "HeapFixture", code: 1)
        }
        return try JSONDecoder().decode([Reference].self,
            from: XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
    }

    func testAllocationProfilesPreservePayloadsAlignmentMetadataAndBorrowedBuffers() throws {
        let controls = try references()
        XCTAssertEqual(controls.count, 15)
        XCTAssertEqual(controls.reduce(0) { $0 + $1.requests.count }, 134)
        var ownedAllocations = 0
        for (identifier, control) in controls.enumerated() {
            let inline = control.capacity == 0 ? nil : UnsafeMutableRawPointer.allocate(
                byteCount: control.capacity + control.offset, alignment: 16)
            defer { inline?.deallocate() }
            let buffer = inline?.advanced(by: control.offset)
            var heap = RBHeap()
            defer { heap.reset(buffer: nil, capacity: 0) }
            heap.reset(buffer: buffer, capacity: control.capacity)
            var regions = buffer.map { [Region(address: UInt(bitPattern: $0), size: control.capacity)] } ?? []
            var payloads: [(UnsafeMutableRawPointer, Int, UInt8)] = []

            func location(_ pointer: UInt, arenaEnd: UInt? = nil) throws -> [Int] {
                if pointer == 0 { return [-1, 0] }
                let index = try XCTUnwrap(regions.firstIndex { region in
                    if let arenaEnd { return region.address + UInt(region.size) == arenaEnd }
                    return pointer >= region.address && pointer < region.address + UInt(region.size)
                })
                return [index, Int(pointer - regions[index].address)]
            }

            for (index, request) in control.requests.enumerated() {
                let result = heap.allocateSlow(byteCount: request.size, alignmentMask: request.mask)
                XCTAssertEqual(UInt(bitPattern: result) & UInt(request.mask), 0)
                let pattern = UInt8(truncatingIfNeeded: identifier * 17 + index)
                result.initializeMemory(as: UInt8.self, repeating: pattern, count: request.size)
                payloads.append((result, request.size, pattern))
                for (pointer, count, pattern) in payloads {
                    XCTAssertTrue(UnsafeRawBufferPointer(start: pointer, count: count).allSatisfy { $0 == pattern },
                                  "control \(identifier), request \(index) must preserve earlier payloads")
                }
                var nodes: [(UInt, RBHeap.Entry)] = []
                var node = heap.head
                while let current = node {
                    XCTAssertLessThan(nodes.count, 256)
                    guard nodes.count < 256 else { break }
                    nodes.append((UInt(bitPattern: current), current.pointee))
                    XCTAssertEqual(current.pointee.link & 3, 0)
                    node = current.pointee.next
                }
                for (address, entry) in nodes.reversed() {
                    let value = UInt(bitPattern: entry.value)
                    if !regions.contains(where: { $0.address == value }) {
                        XCTAssertTrue(value == address || entry.value == result)
                        regions.append(Region(address: value, size: value == address ? 4096 : request.size))
                    }
                }
                let end = UInt(bitPattern: heap.end)
                XCTAssertEqual(try location(UInt(bitPattern: result)), request.result)
                XCTAssertEqual(try location(UInt(bitPattern: heap.current), arenaEnd: end), request.current)
                XCTAssertEqual(try location(end, arenaEnd: end), request.end)
                XCTAssertEqual(try nodes.map { [try location($0.0), try location(UInt(bitPattern: $0.1.value))] },
                               request.entries, "control \(identifier), request \(index)")
                XCTAssertEqual(heap.entryCount, request.entries.count)
            }
            ownedAllocations += heap.entryCount
            let replacement = UnsafeMutableRawPointer.allocate(byteCount: 256, alignment: 16)
            defer { replacement.deallocate() }
            heap.reset(buffer: replacement, capacity: 256)
            XCTAssertNil(heap.head)
            XCTAssertEqual(heap.current, replacement)
            XCTAssertEqual(heap.end, replacement.advanced(by: 256))
            buffer?.storeBytes(of: UInt8(0xad), as: UInt8.self)
            XCTAssertEqual(buffer?.load(as: UInt8.self), buffer == nil ? nil : 0xad)
            let reused = heap.allocateSlow(byteCount: 128, alignmentMask: 15)
            XCTAssertEqual(reused, replacement)
            XCTAssertEqual(heap.current, replacement.advanced(by: 128))
            XCTAssertNil(heap.head)
            // Detach the borrowed replacement before its deferred deallocation.
            heap.reset(buffer: nil, capacity: 0)
        }
        XCTAssertEqual(ownedAllocations, 46)
    }

    func testLiveTaskStateUsesArenaStorageAndItsLeaseSurvivesAnExternalOwner() throws {
        var heap: RBHeap.Storage? = .make(inlineCapacity: 1024)
        weak var observedHeap: RBHeap.Storage?
        observedHeap = heap
        let start = try XCTUnwrap(heap?.withUnsafeMutablePointerToHeader { $0.pointee.current })
        let mask = MemoryLayout<RBRenderTask.Storage>.alignment - 1
        let address = (UInt(bitPattern: start) + UInt(mask)) & ~UInt(mask)
        let payload = try XCTUnwrap(UnsafeMutablePointer<RBRenderTask.Storage>(bitPattern: address))
        var task: RBRenderTask? = RBRenderTask(heap: try XCTUnwrap(heap), size: SIMD2(13, 19))
        XCTAssertEqual(payload.pointee.size, SIMD2(13, 19))
        payload.pointee.origin = SIMD2(23, 29)
        XCTAssertEqual(task?.origin, SIMD2(23, 29))
        heap = nil
        XCTAssertNotNil(observedHeap)
        XCTAssertEqual(task?.size, SIMD2(13, 19))
        task = nil
        XCTAssertNil(observedHeap)
    }

    private let records = """
    KLUv/WBBREUiAPZnWhuAS+DghLY3uwX2ct79DJgZ2ycvZZIJjjpC4mBuAEcASABlqdkzlp5SrCGWiGwqRKXSSKwv37OWRnLMbURFdo0pjSQpCQsRBEEc
    iwSBgnGHFkBIHCUxCAmFgiHgKMlRIYI4GAYMi4IFwMFRCHEkHAgWxwOCOBaMRYJhIaFgJBYDAwlHIeJoYBAEACgABBwPSG1b/5z9NeTV2K6j/izead00
    Z+w2Wz10dc7zVzPXd/ojk0rHN2f3GmnSNa2pXa4qs3XUOirkLvKUiPpy1CJ53j5eybS2broyV+c8fzVzfac/Mql0Ssc3vjm7s3vtNdKka1pTu6r8c/bX
    kFdju476s3inddOcsdts9ZCPvTrn+auZ6zv9kUml45uze410Te0SyVlv6mqp1EjqNzo35qpSqTIiH0/s7WNP6z6GyBhDP/rszKXNZ11Xz9nqmZ4S7wyR
    bJLOa58j782dEpnj75z5ePPt811YZz2rjw2ByKhxPdWEQA8FAIFCAABWBsAAMiAUJsQgBADFBCADQQACAAAgBAJgFDBAQASGGLC0OmohdUwfZfkIk4tH
    mFw4wuTCPRm8vcABVzhgeezQysRRrk7cDO9M4y0uKGJUc+hEc2hE80PQCx5SCocZNTFZZq47WRfk9mOXRp7uTpmpAYp5hTFfhXAHcz+rGg1TkVSG0iT9
    AA7xij6JpBeGNk76gYctNQL/wSio7cjyHZUwlou1NlRRXhhxHskncqR8elxxPeNIfWW9slbEkvPx/CIZIQfz6XFFHIAj5dPjFE9vuBoJmPdCPPSlPUv3
    kD6Za9GGJuzspC/ZaUK8PW1QAbhaeYFa+jAALbOmJ1MUYIut+nCnTEyZggOcdS7qxOI2QKQXqX52kSoGF6nqDdAgO1RGkYZPNMMo0vCJZhhFGj7RDKOI
    RICY2GmiPx0Txzl/+tOHb/r4pg9/+rhfYBMNmGNrOe1HEniL7kJLn7EqDKGSY6ozVoUhVHKhRhoJUmEIlRxTnbEqDKGSY6ozVoURNdIrnGqAqc5YFYZQ
    yTHVGavCECqK7ctYqprjgJCZWMJEKGEilDARSpgILKIwQaRpCnMg05UmJ3JhISvreDKSuSKyEyhLcTIUImsE1ZY/gExEy8KQzAqRTUBZhJNBEFkVBP46
    v/eTVsFOFfkIlJM4GQmRG5LyESg3Q0mrDnk+O6wLBcqdEnCxHpR1MYCd1/vM5hkuS5rN16rtcTvBk6Jt8l3o9kqWG56wG3f4Annv0EEYOK0K1vNe8Ueu
    k4s+U/nJ91yuZnD3RWVlD3ulzmnGBLWM2lqck7zotTPoMgHg7gCIwRUjCrRmcCvwesw0JFsJiPd0p3AgQXUcJwSsyYBiHVcZex3N8leemuPsP2S2tVZs
    qNNdzk6f38E+o9QKmwfrQcjvr/9Zoq8boTdJqo9Ih7jl+ODMBAYJFccgh0+u4q9eellBL/uob7yC1zoX/T0=
    """
}
