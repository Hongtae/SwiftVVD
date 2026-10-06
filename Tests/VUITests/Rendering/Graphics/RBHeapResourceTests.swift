import Foundation
import XCTest
@testable import VUI

final class RBHeapResourceTests: XCTestCase {
    private struct Step: Decodable {
        let operation: [Int]
        let entries: [[Int]]
    }
    private struct Reference: Decodable {
        let capacity: Int
        let resources: Int
        let steps: [Step]
        let destroyed: [Int]
    }
    private final class Resource {
        let value = 1
        let cleanup: () -> Void
        init(_ cleanup: @escaping () -> Void) { self.cleanup = cleanup }
        deinit { cleanup() }
    }

    func testResourceEntriesPreserveTransferDuplicatesMixedWindowsAndCleanup() throws {
        let data = try XCTUnwrap(Data(base64Encoded: records, options: .ignoreUnknownCharacters))
        let references = try JSONDecoder().decode([Reference].self, from: data)
        XCTAssertEqual(references.count, 12)
        XCTAssertEqual(references.reduce(0) { $0 + $1.steps.count }, 75)
        for reference in references {
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: max(reference.capacity, 1), alignment: 16)
            defer { buffer.deallocate() }
            var destroyed: [Int] = []
            let resources = (0..<reference.resources).map { index in
                Unmanaged.passRetained(Resource { destroyed.append(index) })
            }
            var heap = RBHeap()
            heap.reset(buffer: buffer, capacity: reference.capacity)
            for step in reference.steps {
                let operation = step.operation
                if operation[0] == 0 {
                    let bytes = heap.allocateSlow(byteCount: operation[1], alignmentMask: operation[2])
                    bytes.initializeMemory(as: UInt8.self, repeating: 0x5a, count: operation[1])
                } else {
                    let resource = operation[1] < 0 ? nil : resources[operation[1]]
                    if operation[2] == 0 { _ = resource?.retain() }
                    heap.addEntry(kind: .resource, value: resource?.toOpaque(), retaining: operation[2] != 0)
                }
                var entries: [[Int]] = []
                var node = heap.head
                while let entry = node {
                    let value = entry.pointee
                    let resource = resources.firstIndex { $0.toOpaque() == value.value } ?? -1
                    entries.append([Int(value.kind.rawValue), resource])
                    node = value.next
                }
                XCTAssertEqual(entries, step.entries)
            }
            resources.forEach { $0.release() }
            XCTAssertTrue(destroyed.isEmpty)
            heap.reset(buffer: nil, capacity: 0)
            XCTAssertEqual(destroyed, reference.destroyed)
        }
    }

    private let records = "W3siY2FwYWNpdHkiOjI1NiwicmVzb3VyY2VzIjowLCJzdGVwcyI6W3sib3BlcmF0aW9uIjpbMiwtMSwxXSwiYWRkZWQiOmZhbHNlLCJlbnRyaWVzIjpbXSwiZGVsdGEiOjB9LHsib3BlcmF0aW9uIjpbMiwtMSwwXSwiYWRkZWQiOmZhbHNlLCJlbnRyaWVzIjpbXSwiZGVsdGEiOjB9XSwiZGVzdHJveWVkIjpbXX0seyJjYXBhY2l0eSI6MjU2LCJyZXNvdXJjZXMiOjEsInN0ZXBzIjpbeyJvcGVyYXRpb24iOlsyLDAsMV0sImFkZGVkIjp0cnVlLCJlbnRyaWVzIjpbWzIsMF1dLCJkZWx0YSI6MX0seyJvcGVyYXRpb24iOlsyLDAsMV0sImFkZGVkIjpmYWxzZSwiZW50cmllcyI6W1syLDBdXSwiZGVsdGEiOjB9XSwiZGVzdHJveWVkIjpbMF19LHsiY2FwYWNpdHkiOjI1NiwicmVzb3VyY2VzIjoxLCJzdGVwcyI6W3sib3BlcmF0aW9uIjpbMiwwLDBdLCJhZGRlZCI6dHJ1ZSwiZW50cmllcyI6W1syLDBdXSwiZGVsdGEiOjF9LHsib3BlcmF0aW9uIjpbMiwwLDBdLCJhZGRlZCI6ZmFsc2UsImVudHJpZXMiOltbMiwwXV0sImRlbHRhIjowfV0sImRlc3Ryb3llZCI6WzBdfSx7ImNhcGFjaXR5IjowLCJyZXNvdXJjZXMiOjEsInN0ZXBzIjpbeyJvcGVyYXRpb24iOlsyLDAsMF0sImFkZGVkIjp0cnVlLCJlbnRyaWVzIjpbWzIsMF0sWzAsLTFdXSwiZGVsdGEiOjF9LHsib3BlcmF0aW9uIjpbMiwwLDFdLCJhZGRlZCI6ZmFsc2UsImVudHJpZXMiOltbMiwwXSxbMCwtMV1dLCJkZWx0YSI6MH0seyJvcGVyYXRpb24iOlsyLDAsMF0sImFkZGVkIjpmYWxzZSwiZW50cmllcyI6W1syLDBdLFswLC0xXV0sImRlbHRhIjowfV0sImRlc3Ryb3llZCI6WzBdfSx7ImNhcGFjaXR5IjoyNTYsInJlc291cmNlcyI6OCwic3RlcHMiOlt7Im9wZXJhdGlvbiI6WzIsMCwxXSwiYWRkZWQiOnRydWUsImVudHJpZXMiOltbMiwwXV0sImRlbHRhIjoxfSx7Im9wZXJhdGlvbiI6WzIsMSwxXSwiYWRkZWQiOnRydWUsImVudHJpZXMiOltbMiwxXSxbMiwwXV0sImRlbHRhIjoxfSx7Im9wZXJhdGlvbiI6WzIsMiwxXSwiYWRkZWQiOnRydWUsImVudHJpZXMiOltbMiwyXSxbMiwxXSxbMiwwXV0sImRlbHRhIjoxfSx7Im9wZXJhdGlvbiI6WzIsMywxXSwiYWRkZWQiOnRydWUsImVudHJpZXMiOltbMiwzXSxbMiwyXSxbMiwxXSxbMiwwXV0sImRlbHRhIjoxfSx7Im9wZXJhdGlvbiI6WzIsNCwxXSwiYWRkZWQiOnRydWUsImVudHJpZXMiOltbMiw0XSxbMiwzXSxbMiwyXSxbMiwxXSxbMiwwXV0sImRlbHRhIjoxfSx7Im9wZXJhdGlvbiI6WzIsNSwxXSwiYWRkZWQiOnRydWUsImVudHJpZXMiOltbMiw1XSxbMiw0XSxbMiwzXSxbMiwyXSxbMiwxXSxbMiwwXV0sImRlbHRhIjoxfSx7Im9wZXJhdGlvbiI6WzIsNiwxXSwiYWRkZWQiOnRydWUsImVudHJpZXMiOltbMiw2XSxbMiw1XSxbMiw0XSxbMiwzXSxbMiwyXSxbMiwxXSxbMiwwXV0sImRlbHRhIjoxfSx7Im9wZXJhdGlvbiI6WzIsNywxXSwiYWRkZWQiOnRydWUsImVudHJpZXMiOltbMiw3XSxbMiw2XSxbMiw1XSxbMiw0XSxbMiwzXSxbMiwyXSxbMiwxXSxbMiwwXV0sImRlbHRhIjoxfSx7Im9wZXJhdGlvbiI6WzIsMCwxXSwiYWRkZWQiOmZhbHNlLCJlbnRyaWVzIjpbWzIsN10sWzIsNl0sWzIsNV0sWzIsNF0sWzIsM10sWzIsMl0sWzIsMV0sWzIsMF1dLCJkZWx0YSI6MH1dLCJkZXN0cm95ZWQiOls3LDYsNSw0LDMsMiwxLDBdfSx7ImNhcGFjaXR5IjoyNTYsInJlc291cmNlcyI6OSwic3RlcHMiOlt7Im9wZXJhdGlvbiI6WzIsMCwxXSwiYWRkZWQiOnRydWUsImVudHJpZXMiOltbMiwwXV0sImRlbHRhIjoxfSx7Im9wZXJhdGlvbiI6WzIsMSwxXSwiYWRkZWQiOnRydWUsImVudHJpZXMiOltbMiwxXSxbMiwwXV0sImRlbHRhIjoxfSx7Im9wZXJhdGlvbiI6WzIsMiwxXSwiYWRkZWQiOnRydWUsImVudHJpZXMiOltbMiwyXSxbMiwxXSxbMiwwXV0sImRlbHRhIjoxfSx7Im9wZXJhdGlvbiI6WzIsMywxXSwiYWRkZWQiOnRydWUsImVudHJpZXMiOltbMiwzXSxbMiwyXSxbMiwxXSxbMiwwXV0sImRlbHRhIjoxfSx7Im9wZXJhdGlvbiI6WzIsNCwxXSwiYWRkZWQiOnRydWUsImVudHJpZXMiOltbMiw0XSxbMiwzXSxbMiwyXSxbMiwxXSxbMiwwXV0sImRlbHRhIjoxfSx7Im9wZXJhdGlvbiI6WzIsNSwxXSwiYWRkZWQiOnRydWUsImVudHJpZXMiOltbMiw1XSxbMiw0XSxbMiwzXSxbMiwyXSxbMiwxXSxbMiwwXV0sImRlbHRhIjoxfSx7Im9wZXJhdGlvbiI6WzIsNiwxXSwiYWRkZWQiOnRydWUsImVudHJpZXMiOltbMiw2XSxbMiw1XSxbMiw0XSxbMiwzXSxbMiwyXSxbMiwxXSxbMiwwXV0sImRlbHRhIjoxfSx7Im9wZXJhdGlvbiI6WzIsNywxXSwiYWRkZWQiOnRydWUsImVudHJpZXMiOltbMiw3XSxbMiw2XSxbMiw1XSxbMiw0XSxbMiwzXSxbMiwyXSxbMiwxXSxbMiwwXV0sImRlbHRhIjoxfSx7Im9wZXJhdGlvbiI6WzIsOCwxXSwiYWRkZWQiOnRydWUsImVudHJpZXMiOltbMiw4XSxbMiw3XSxbMiw2XSxbMiw1XSxbMiw0XSxbMiwzXSxbMiwyXSxbMiwxXSxbMiwwXV0sImRlbHRhIjoxfSx7Im9wZXJhdGlvbiI6WzIsMCwwXSwiYWRkZWQiOnRydWUsImVudHJpZXMiOltbMiwwXSxbMiw4XSxbMiw3XSxbMiw2XSxbMiw1XSxbMiw0XSxbMiwzXSxbMiwyXSxbMiwxXSxbMiwwXV0sImRlbHRhIjoxfV0sImRlc3Ryb3llZCI6WzgsNyw2LDUsNCwzLDIsMSwwXX0seyJjYXBhY2l0eSI6MjU2LCJyZXNvdXJjZXMiOjEsInN0ZXBzIjpbeyJvcGVyYXRpb24iOlsyLDAsMV0sImFkZGVkIjp0cnVlLCJlbnRyaWVzIjpbWzIsMF1dLCJkZWx0YSI6MX0seyJvcGVyYXRpb24iOlswLDIwMjYsN10sImVudHJpZXMiOltbMCwtMV0sWzIsMF1dfSx7Im9wZXJhdGlvbiI6WzAsMjAyNiw3XSwiZW50cmllcyI6W1swLC0xXSxbMCwtMV0sWzIsMF1dfSx7Im9wZXJhdGlvbiI6WzAsMjAyNiw3XSwiZW50cmllcyI6W1swLC0xXSxbMCwtMV0sWzAsLTFdLFsyLDBdXX0seyJvcGVyYXRpb24iOlswLDIwMjYsN10sImVudHJpZXMiOltbMCwtMV0sWzAsLTFdLFswLC0xXSxbMCwtMV0sWzIsMF1dfSx7Im9wZXJhdGlvbiI6WzAsMjAyNiw3XSwiZW50cmllcyI6W1swLC0xXSxbMCwtMV0sWzAsLTFdLFswLC0xXSxbMCwtMV0sWzIsMF1dfSx7Im9wZXJhdGlvbiI6WzAsMjAyNiw3XSwiZW50cmllcyI6W1swLC0xXSxbMCwtMV0sWzAsLTFdLFswLC0xXSxbMCwtMV0sWzAsLTFdLFsyLDBdXX0seyJvcGVyYXRpb24iOlswLDIwMjYsN10sImVudHJpZXMiOltbMCwtMV0sWzAsLTFdLFswLC0xXSxbMCwtMV0sWzAsLTFdLFswLC0xXSxbMCwtMV0sWzIsMF1dfSx7Im9wZXJhdGlvbiI6WzIsMCwxXSwiYWRkZWQiOmZhbHNlLCJlbnRyaWVzIjpbWzAsLTFdLFswLC0xXSxbMCwtMV0sWzAsLTFdLFswLC0xXSxbMCwtMV0sWzAsLTFdLFsyLDBdXSwiZGVsdGEiOjB9XSwiZGVzdHJveWVkIjpbMF19LHsiY2FwYWNpdHkiOjI1NiwicmVzb3VyY2VzIjoxLCJzdGVwcyI6W3sib3BlcmF0aW9uIjpbMiwwLDFdLCJhZGRlZCI6dHJ1ZSwiZW50cmllcyI6W1syLDBdXSwiZGVsdGEiOjF9LHsib3BlcmF0aW9uIjpbMCwyMDI2LDddLCJlbnRyaWVzIjpbWzAsLTFdLFsyLDBdXX0seyJvcGVyYXRpb24iOlswLDIwMjYsN10sImVudHJpZXMiOltbMCwtMV0sWzAsLTFdLFsyLDBdXX0seyJvcGVyYXRpb24iOlswLDIwMjYsN10sImVudHJpZXMiOltbMCwtMV0sWzAsLTFdLFswLC0xXSxbMiwwXV19LHsib3BlcmF0aW9uIjpbMCwyMDI2LDddLCJlbnRyaWVzIjpbWzAsLTFdLFswLC0xXSxbMCwtMV0sWzAsLTFdLFsyLDBdXX0seyJvcGVyYXRpb24iOlswLDIwMjYsN10sImVudHJpZXMiOltbMCwtMV0sWzAsLTFdLFswLC0xXSxbMCwtMV0sWzAsLTFdLFsyLDBdXX0seyJvcGVyYXRpb24iOlswLDIwMjYsN10sImVudHJpZXMiOltbMCwtMV0sWzAsLTFdLFswLC0xXSxbMCwtMV0sWzAsLTFdLFswLC0xXSxbMiwwXV19LHsib3BlcmF0aW9uIjpbMCwyMDI2LDddLCJlbnRyaWVzIjpbWzAsLTFdLFswLC0xXSxbMCwtMV0sWzAsLTFdLFswLC0xXSxbMCwtMV0sWzAsLTFdLFsyLDBdXX0seyJvcGVyYXRpb24iOlswLDIwMjYsN10sImVudHJpZXMiOltbMCwtMV0sWzAsLTFdLFswLC0xXSxbMCwtMV0sWzAsLTFdLFswLC0xXSxbMCwtMV0sWzAsLTFdLFsyLDBdXX0seyJvcGVyYXRpb24iOlsyLDAsMF0sImFkZGVkIjp0cnVlLCJlbnRyaWVzIjpbWzIsMF0sWzAsLTFdLFswLC0xXSxbMCwtMV0sWzAsLTFdLFswLC0xXSxbMCwtMV0sWzAsLTFdLFswLC0xXSxbMiwwXV0sImRlbHRhIjoxfV0sImRlc3Ryb3llZCI6WzBdfSx7ImNhcGFjaXR5IjowLCJyZXNvdXJjZXMiOjksInN0ZXBzIjpbeyJvcGVyYXRpb24iOlsyLDAsMF0sImFkZGVkIjp0cnVlLCJlbnRyaWVzIjpbWzIsMF0sWzAsLTFdXSwiZGVsdGEiOjF9LHsib3BlcmF0aW9uIjpbMCw4MDAwLDddLCJlbnRyaWVzIjpbWzAsLTFdLFsyLDBdLFswLC0xXV19LHsib3BlcmF0aW9uIjpbMiwxLDFdLCJhZGRlZCI6dHJ1ZSwiZW50cmllcyI6W1syLDFdLFswLC0xXSxbMiwwXSxbMCwtMV1dLCJkZWx0YSI6MX0seyJvcGVyYXRpb24iOlsyLDIsMV0sImFkZGVkIjp0cnVlLCJlbnRyaWVzIjpbWzIsMl0sWzIsMV0sWzAsLTFdLFsyLDBdLFswLC0xXV0sImRlbHRhIjoxfSx7Im9wZXJhdGlvbiI6WzIsMywxXSwiYWRkZWQiOnRydWUsImVudHJpZXMiOltbMiwzXSxbMiwyXSxbMiwxXSxbMCwtMV0sWzIsMF0sWzAsLTFdXSwiZGVsdGEiOjF9LHsib3BlcmF0aW9uIjpbMiw0LDFdLCJhZGRlZCI6dHJ1ZSwiZW50cmllcyI6W1syLDRdLFsyLDNdLFsyLDJdLFsyLDFdLFswLC0xXSxbMiwwXSxbMCwtMV1dLCJkZWx0YSI6MX0seyJvcGVyYXRpb24iOlsyLDUsMV0sImFkZGVkIjp0cnVlLCJlbnRyaWVzIjpbWzIsNV0sWzIsNF0sWzIsM10sWzIsMl0sWzIsMV0sWzAsLTFdLFsyLDBdLFswLC0xXV0sImRlbHRhIjoxfSx7Im9wZXJhdGlvbiI6WzIsNiwxXSwiYWRkZWQiOnRydWUsImVudHJpZXMiOltbMiw2XSxbMiw1XSxbMiw0XSxbMiwzXSxbMiwyXSxbMiwxXSxbMCwtMV0sWzIsMF0sWzAsLTFdXSwiZGVsdGEiOjF9LHsib3BlcmF0aW9uIjpbMiw3LDFdLCJhZGRlZCI6dHJ1ZSwiZW50cmllcyI6W1syLDddLFsyLDZdLFsyLDVdLFsyLDRdLFsyLDNdLFsyLDJdLFsyLDFdLFswLC0xXSxbMiwwXSxbMCwtMV1dLCJkZWx0YSI6MX0seyJvcGVyYXRpb24iOlsyLDgsMV0sImFkZGVkIjp0cnVlLCJlbnRyaWVzIjpbWzIsOF0sWzIsN10sWzIsNl0sWzIsNV0sWzIsNF0sWzIsM10sWzIsMl0sWzIsMV0sWzAsLTFdLFsyLDBdLFswLC0xXV0sImRlbHRhIjoxfSx7Im9wZXJhdGlvbiI6WzIsMCwwXSwiYWRkZWQiOnRydWUsImVudHJpZXMiOltbMiwwXSxbMiw4XSxbMiw3XSxbMiw2XSxbMiw1XSxbMiw0XSxbMiwzXSxbMiwyXSxbMiwxXSxbMCwtMV0sWzIsMF0sWzAsLTFdXSwiZGVsdGEiOjF9XSwiZGVzdHJveWVkIjpbOCw3LDYsNSw0LDMsMiwxLDBdfSx7ImNhcGFjaXR5IjoxNiwicmVzb3VyY2VzIjoyLCJzdGVwcyI6W3sib3BlcmF0aW9uIjpbMCw4MDAwLDddLCJlbnRyaWVzIjpbWzAsLTFdXX0seyJvcGVyYXRpb24iOlsyLDAsMV0sImFkZGVkIjp0cnVlLCJlbnRyaWVzIjpbWzIsMF0sWzAsLTFdLFswLC0xXV0sImRlbHRhIjoxfSx7Im9wZXJhdGlvbiI6WzIsMSwwXSwiYWRkZWQiOnRydWUsImVudHJpZXMiOltbMiwxXSxbMiwwXSxbMCwtMV0sWzAsLTFdXSwiZGVsdGEiOjF9LHsib3BlcmF0aW9uIjpbMiwwLDBdLCJhZGRlZCI6ZmFsc2UsImVudHJpZXMiOltbMiwxXSxbMiwwXSxbMCwtMV0sWzAsLTFdXSwiZGVsdGEiOjB9XSwiZGVzdHJveWVkIjpbMSwwXX0seyJjYXBhY2l0eSI6MjU2LCJyZXNvdXJjZXMiOjEsInN0ZXBzIjpbeyJvcGVyYXRpb24iOlsyLDAsMF0sImFkZGVkIjp0cnVlLCJlbnRyaWVzIjpbWzIsMF1dLCJkZWx0YSI6MX0seyJvcGVyYXRpb24iOlswLDIwMjYsN10sImVudHJpZXMiOltbMCwtMV0sWzIsMF1dfSx7Im9wZXJhdGlvbiI6WzAsMjAyNiw3XSwiZW50cmllcyI6W1swLC0xXSxbMCwtMV0sWzIsMF1dfSx7Im9wZXJhdGlvbiI6WzAsMjAyNiw3XSwiZW50cmllcyI6W1swLC0xXSxbMCwtMV0sWzAsLTFdLFsyLDBdXX0seyJvcGVyYXRpb24iOlswLDIwMjYsN10sImVudHJpZXMiOltbMCwtMV0sWzAsLTFdLFswLC0xXSxbMCwtMV0sWzIsMF1dfSx7Im9wZXJhdGlvbiI6WzAsMjAyNiw3XSwiZW50cmllcyI6W1swLC0xXSxbMCwtMV0sWzAsLTFdLFswLC0xXSxbMCwtMV0sWzIsMF1dfSx7Im9wZXJhdGlvbiI6WzAsMjAyNiw3XSwiZW50cmllcyI6W1swLC0xXSxbMCwtMV0sWzAsLTFdLFswLC0xXSxbMCwtMV0sWzAsLTFdLFsyLDBdXX0seyJvcGVyYXRpb24iOlswLDIwMjYsN10sImVudHJpZXMiOltbMCwtMV0sWzAsLTFdLFswLC0xXSxbMCwtMV0sWzAsLTFdLFswLC0xXSxbMCwtMV0sWzIsMF1dfSx7Im9wZXJhdGlvbiI6WzIsMCwwXSwiYWRkZWQiOmZhbHNlLCJlbnRyaWVzIjpbWzAsLTFdLFswLC0xXSxbMCwtMV0sWzAsLTFdLFswLC0xXSxbMCwtMV0sWzAsLTFdLFsyLDBdXSwiZGVsdGEiOjB9XSwiZGVzdHJveWVkIjpbMF19LHsiY2FwYWNpdHkiOjI1NiwicmVzb3VyY2VzIjoyLCJzdGVwcyI6W3sib3BlcmF0aW9uIjpbMiwwLDFdLCJhZGRlZCI6dHJ1ZSwiZW50cmllcyI6W1syLDBdXSwiZGVsdGEiOjF9LHsib3BlcmF0aW9uIjpbMiwxLDFdLCJhZGRlZCI6dHJ1ZSwiZW50cmllcyI6W1syLDFdLFsyLDBdXSwiZGVsdGEiOjF9LHsib3BlcmF0aW9uIjpbMiwwLDBdLCJhZGRlZCI6ZmFsc2UsImVudHJpZXMiOltbMiwxXSxbMiwwXV0sImRlbHRhIjowfSx7Im9wZXJhdGlvbiI6WzIsMSwwXSwiYWRkZWQiOmZhbHNlLCJlbnRyaWVzIjpbWzIsMV0sWzIsMF1dLCJkZWx0YSI6MH1dLCJkZXN0cm95ZWQiOlsxLDBdfV0="
}
