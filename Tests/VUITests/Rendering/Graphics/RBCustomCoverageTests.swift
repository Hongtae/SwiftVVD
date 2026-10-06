import Foundation
import VVD
import XCTest
@testable import VUI

final class RBCustomCoverageTests: XCTestCase {
    private struct Input: Decodable {
        let primitive, matrix: [Double]
        let blend: Int
        let passSize, renderBounds: [Int]
    }
    private struct Globals: Decodable {
        let transform: [Float]
        let unitWidth: Float
        let edges, corners, innerInsets, distance: [Float]?
        let strokeRadius: Float?
    }
    private struct Call: Decodable {
        let input: Input
        let output: Globals
        let frame: [Float]
        let kind: UInt32
        let bounds: [Int]
    }

    private func calls(_ records: String) throws -> [Call] {
        let output = OutputStream.toMemory()
        let data = try XCTUnwrap(Data(base64Encoded: records))
        guard case .success = decompress(input: InputStream(data: data), output: output, algorithm: .zstd) else {
            throw NSError(domain: "Fixture", code: 1)
        }
        return try JSONDecoder().decode([Call].self, from: XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
    }

    func testInitializedPrimitiveGlobalsAndInvocationFrames() throws {
        let rows = try calls(records)
        XCTAssertEqual(rows.count, 92)
        try verify(rows)
    }

    func testMixedPrimitiveMaskGlobalsAndInvocationFrames() throws {
        let rows = try calls(mixedMaskRecords)
        XCTAssertEqual(rows.count, 28)
        try verify(rows)
    }

    private func verify(_ rows: [Call]) throws {
        for (index, row) in rows.enumerated() {
            let p = row.input.primitive, m = row.input.matrix
            var coverage = RBCoverage.Primitive()
            coverage.rect = RBRect(origin: SIMD2(Float(p[0]), Float(p[1])), size: SIMD2(Float(p[2]), Float(p[3])))
            coverage.cornerRadii = SIMD4(Float(p[4]), Float(p[5]), Float(p[6]), Float(p[7]))
            coverage.aspect = Float(p[8])
            coverage.strokeWidth = Float(p[9])
            coverage.blurDistance = Float(p[10])
            coverage.kind = UInt8(p[11])
            coverage.mode = UInt8(p[12])
            coverage.flags = UInt8(p[13])
            let transform = VUI.CGAffineTransform(a: m[0] * Double(coverage.aspect), b: m[1] * Double(coverage.aspect),
                                                  c: m[2], d: m[3], tx: m[4], ty: m[5])
            let bounds = row.input.renderBounds
            let clip = CGRect(x: bounds[0], y: bounds[1], width: bounds[2], height: bounds[3])
            let mode = row.input.blend & 2 != 0 ? row.input.blend >> 2 : (row.input.blend & 1 != 0 ? 55 : 54)
            let discard = mode > 23 || (0x47ffff >> mode) & 1 != 0
            let value = try XCTUnwrap(coverage.lowering(pixelTransform: transform, clipBounds: clip,
                                                       mayDiscardAlpha: discard, requiresClipCoverage: !discard))
            XCTAssertEqual(value.kind, row.kind, "row \(index)")
            XCTAssertEqual([value.frame.origin.x, value.frame.origin.y, value.frame.width, value.frame.height]
                .map { Float($0).bitPattern }, row.frame.map(\.bitPattern), "frame row \(index)")
            XCTAssertEqual((value.expandedWidth * value.reciprocalHeight).bitPattern,
                           row.output.unitWidth.bitPattern, "width row \(index)")
            let sx = 2 / Float(row.input.passSize[0]), sy = -2 / Float(row.input.passSize[1])
            let x = Float(transform.tx.addingProduct(transform.a, value.frame.origin.x)
                .addingProduct(transform.c, value.frame.origin.y))
            let y = Float(transform.ty.addingProduct(transform.b, value.frame.origin.x)
                .addingProduct(transform.d, value.frame.origin.y))
            let matrix: [Float] = [Float(value.frame.width * transform.a) * sx, Float(value.frame.width * transform.b) * sy,
                          Float(value.frame.height * transform.c) * sx, Float(value.frame.height * transform.d) * sy,
                          Float(-1).addingProduct(x, sx), Float(1).addingProduct(y, sy)]
            XCTAssertEqual(matrix.map(\.bitPattern), row.output.transform.map(\.bitPattern), "matrix row \(index)")
            if let edges = row.output.edges {
                XCTAssertEqual([value.edges.x, value.edges.y].map(\.bitPattern), edges.map(\.bitPattern), "edges row \(index)")
            }
            if (3...5).contains(row.kind), let corners = row.output.corners {
                XCTAssertEqual(value.cornerRadii.x.bitPattern, corners[0].bitPattern, "corner row \(index)")
            }
        }
    }
}

private let records = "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"

private let mixedMaskRecords = "KLUv/WDVMV0jAEb9lCBQTWMAODaDIrS7OUVc42IdyPSJp/QpKSlTwvNlWQRAQ6cAjgB7AJmQIWehaSgFjbJAnFroraGrRU7bRj3ENj50AAAApbcoDZDjwDgSHguDaRoIx6mKRVeqLjZAzqOxQDgCmIQ5tcirnFAIHg/Gw6lm5DSWpOHg1MLQDZAjoTANw+HUwuqlhqzwyVYt6Slet6ErakP80kNZiaeLKTG3EzoD5CQRSqM4KMzDqcMkzZIgjwbGgaNB4SAnaZTHqURO8mAsPBwK5DQQD4tyKAwCd4ys9N67fWvW1umdVtFvP7u++rWvfGd13v19Xz0eWfvyh77MN04p5R2RVfavm/iE2IrscDmtISMis19xaZce4oNTipzGojCcWhi6ljK6AxRz4pqu4g3lARwYTMKpigRhYTQPpXGQ84BQGoyBhMHBNI8meSwCTLIsyqnFJdVDXt0zycI4EBKFRnLqVFETWqrZaXefTpvTUkJMNOYXvrIwGcuyuDSfvsm2nxC/1rTPvJqWaomTsY2fes/4lJPdpl41S4rJyfCJ3La/Zy+yNmb+Xm/yD/MwZdrZElv3oqNd/Qrr+hov/Rgb9Qut7zZd/7YjIixG6069rbyGDu1az62aftc0xDyapaVkGQvVG7rM0ytFe8pIc9M2qWUlJnw33/hPTcynb82j86klvkt56Cxx+779lLoVq7G27Jfcr/TC0n13om6vPrWs7BS13iZ2rWpi7VXX6jEnxdP+M53i9eIZpr1FVpp7mvDblsl7mIgsn6m4h+nauAm103SPnSlhNqKmNMWk9g6AyKBBNVMABIYEAgAbRABQxoAACBonjBbP3930s9zJn7spyTqy9Haou3JxIq1lwkT/NRbjtuMD1uN0sTyc2o1hAE3AYQVvS+ANfmnEU/NaZhMjtuPFJZ4/eZ3vvGMxOjAUkK7Rd/CagzuA3ydJ6zkCXtrRYDfDzHVtei+mT6emLPdu6vwhEq42kvNEwfGQsBp2eBOVkUSHurKoKxHRqapxGZJqB4iumkMloUJzpL/Vj6f0QKum+OOdGjQSdch8SPw2vrjF9oSkXBlO0jfE6FhvdxhPyYD/+nGNM7IVEJeImsrlIcvd5zOjW5XiAvzNT9hWjVL5Xan7oaJiiqYiVWRzpTisv08jw789OOJhGfPDRSc4/rzcBxQ4CE0GwHbNu5cF6OSlzt//SnhsTKJU/FLRwwe68TeM2JBDhCCJpUmGkQHkWzzklZBBP8TKeg97h3ThKHBf5hfqPagBVARkj+Yp+UxE6gi8jyDdkkPluM4POC067St/y4+fqXvQCrANUDRTmocjV4uVAxmrZXirAQJUIrujctKRFxzUUXQDlXxvorDYBdpgX3BL5e+ZicUGaIuay8nErzgv0zVaoeVH8lD5rgV4+hGI3E6hYlQkcMT2+bC04tRQR3waPMd3+BaLwbQXut0WnYF/czSjxR4RDkJb7uFoZo2+bT7w1Ghu6nZCpbbsVmCOmMu/0QAX7q4anxc/UC+A6Q=="
