import Foundation
import VVD
import XCTest
@testable import VUI

final class RBCoverageClipTests: XCTestCase {
    private struct PrimitiveCall: Decodable {
        let clip, clipTransform, before, transform, after, afterTransform: [Double]
        let accepted: Bool
    }
    private struct ContainsCall: Decodable {
        let primitive, transform, rect: [Double]
        let result: Bool
    }
    private struct RectCall: Decodable {
        let rect, transform, query: [Double]
        let result: Bool
    }
    private struct ClipData: Decodable {
        let primitive, transform, bounds: [Double]
        let alpha: Float
        let mode, flags: UInt8
    }
    private struct NodeData: Decodable {
        let id: Int
        let clip: ClipData
    }
    private struct ItemData: Decodable {
        let primitive, transform: [Double]
        let clips: [NodeData]
        let paintMatrix: [Double]?
    }
    private struct ItemCall: Decodable { let before, after: ItemData }
    private struct PrefixCall: Decodable {
        let clips: [ClipData]
        let bounds: [Double]
        let rectangular: Bool
    }

    private func decode<T: Decodable>(_ value: String, as type: T.Type) throws -> T {
        let output = OutputStream.toMemory()
        let data = try XCTUnwrap(Data(base64Encoded: value))
        guard case .success = decompress(input: InputStream(data: data), output: output, algorithm: .zstd) else {
            throw NSError(domain: "Fixture", code: 1)
        }
        return try JSONDecoder().decode(type, from: XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
    }

    private func primitive(_ values: [Double]) -> RBCoverage.Primitive {
        var value = RBCoverage.Primitive()
        value.rect = rect(Array(values[0..<4]))
        value.cornerRadii = SIMD4(Float(values[4]), Float(values[5]), Float(values[6]), Float(values[7]))
        value.aspect = Float(values[8])
        value.strokeWidth = Float(values[9])
        value.blurDistance = Float(values[10])
        value.kind = UInt8(values[11])
        value.mode = UInt8(values[12])
        value.flags = UInt8(values[13])
        return value
    }

    private func matrix(_ values: [Double]) -> VUI.CGAffineTransform {
        .init(a: values[0], b: values[1], c: values[2], d: values[3], tx: values[4], ty: values[5])
    }

    private func rect(_ values: [Double]) -> RBRect {
        RBRect(origin: SIMD2(Float(values[0]), Float(values[1])), size: SIMD2(Float(values[2]), Float(values[3])))
    }

    private func clip(_ value: ClipData) -> RBDisplayList.GenericClip<RBCoverage.Primitive> {
        // Execution commands are not consumed by these numeric owner checks.
        let command = GraphicsContext.DrawingClip(transform: matrix(value.transform),
            contents: .path(Path(rect(value.primitive).cgRect), .init(antialiased: value.primitive[12] == 0), []))
        return .init(coverage: primitive(value.primitive), transform: matrix(value.transform),
                     alpha: value.alpha, mode: value.mode, command: command)
    }

    func testCompletePrimitiveReductionOperands() throws {
        let rows = try decode(primitiveRecords, as: [PrimitiveCall].self)
        XCTAssertEqual(rows.count, 148)
        for (index, row) in rows.enumerated() {
            var coverage = primitive(row.before), transform = matrix(row.transform)
            let result = primitive(row.clip).simplify(transform: matrix(row.clipTransform),
                coverage: &coverage, coverageTransform: &transform)
            XCTAssertEqual(result, row.accepted, "row \(index)")
            XCTAssertEqual(coverage, primitive(row.after), "row \(index)")
            XCTAssertEqual(transform, matrix(row.afterTransform), "row \(index)")
        }
    }

    func testCompleteContainmentOperands() throws {
        let rows = try decode(containsRecords, as: [ContainsCall].self)
        XCTAssertEqual(rows.count, 266)
        for (index, row) in rows.enumerated() {
            XCTAssertEqual(primitive(row.primitive).contains(rect(row.rect), transform: matrix(row.transform)),
                           row.result, "primitive row \(index)")
        }
        let rects = try decode(rectRecords, as: [RectCall].self)
        XCTAssertEqual(rects.count, 282)
        for (index, row) in rects.enumerated() {
            XCTAssertEqual(rect(row.rect).contains(rect(row.query), transform: matrix(row.transform)),
                           row.result, "rectangle row \(index)")
        }
    }

    func testCompleteClipFactoryAndPrefixFields() throws {
        let rows = try decode(factoryRecords, as: [ClipData].self)
        XCTAssertEqual(rows.count, 68)
        for (index, row) in rows.enumerated() {
            let value = clip(row)
            XCTAssertEqual(value.bounds, rect(row.bounds), "factory row \(index)")
            XCTAssertEqual(value.flags, row.flags, "factory row \(index)")
        }
        let prefixes = try decode(nodesRecords, as: [PrefixCall].self)
        XCTAssertEqual(prefixes.count, 86)
        for (index, row) in prefixes.enumerated() {
            var node: RBDisplayList.ClipNode?
            for value in row.clips.reversed() { node = .init(clip: clip(value), next: node) }
            XCTAssertEqual(node?.bounds, rect(row.bounds), "prefix row \(index)")
            XCTAssertEqual(node?.isRectangular, row.rectangular, "prefix row \(index)")
        }
    }

    func testColorItemsRetainUnconsumedClipIdentity() throws {
        let rows = try decode(itemsRecords, as: [ItemCall].self)
        XCTAssertEqual(rows.count, 48)
        for (index, row) in rows.enumerated() {
            var nodes: [Int: RBDisplayList.ClipNode] = [:]
            var head: RBDisplayList.ClipNode?
            for node in row.before.clips.reversed() {
                head = .init(clip: clip(node.clip), next: head)
                nodes[node.id] = head
            }
            let item = RBDisplayList.GenericItem(coverage: primitive(row.before.primitive),
                fill: RBFill.Color(value: RecordedColor(SIMD4<Float>(repeating: 1), colorSpace: .sRGB)),
                transform: matrix(row.before.transform), clip: head)
            item.simplify(using: RBDisplayList.Builder())
            XCTAssertEqual(item.coverage, primitive(row.after.primitive), "item row \(index)")
            XCTAssertEqual(item.transform, matrix(row.after.transform), "item row \(index)")
            XCTAssertTrue(item.clip === row.after.clips.first.flatMap { nodes[$0.id] }, "item row \(index)")
        }
    }

    func testCustomItemsPreservePaintBasisDuringClipReduction() throws {
        let rows = try decode(customItemsRecords, as: [ItemCall].self)
        XCTAssertEqual(rows.count, 40)
        for (index, row) in rows.enumerated() {
            var nodes: [Int: RBDisplayList.ClipNode] = [:]
            var head: RBDisplayList.ClipNode?
            for node in row.before.clips.reversed() {
                head = .init(clip: clip(node.clip), next: head)
                nodes[node.id] = head
            }
            let closure = RBCustomShader.Closure(library: ShaderLibrary.default.rbLibrary.library, name: "shape")
            var paint = RBFill.Custom(closure: closure, bounds: RBRect(.zero))
            paint.transform = RBAffineTransform(matrix(try XCTUnwrap(row.before.paintMatrix)))
            let item = RBDisplayList.GenericItem(coverage: primitive(row.before.primitive),
                fill: paint, transform: matrix(row.before.transform), clip: head)
            item.simplify(using: RBDisplayList.Builder())
            XCTAssertEqual(item.coverage, primitive(row.after.primitive), "item row \(index)")
            XCTAssertEqual(item.transform, matrix(row.after.transform), "item row \(index)")
            XCTAssertTrue(item.clip === row.after.clips.first.flatMap { nodes[$0.id] }, "item row \(index)")
            XCTAssertTrue(item.fill.closure === closure)
            XCTAssertEqual(item.fill.bounds, paint.bounds)
            XCTAssertEqual(item.fill.transform,
                RBAffineTransform(matrix(try XCTUnwrap(row.after.paintMatrix))), "item row \(index)")
        }
    }

    func testCopiedStatesSharePrefixAndDetachNewClip() {
        let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 24, height: 24))
        let command = GraphicsContext.DrawingClip(transform: .identity,
            contents: .path(Path(ellipseIn: CGRect(x: 3.25, y: 4.25, width: 18.5, height: 17)),
                            .init(antialiased: false), []))
        list.drawingState.pointee.push(command)
        let original = list.drawingState.pointee.clip
        let copy = list.builder.copyState(list.drawingState)
        defer { list.builder.destroyState(copy) }
        XCTAssertTrue(copy.pointee.clip === original)
        copy.pointee.push(.init(transform: .identity,
            contents: .path(Path(CGRect(x: 7.25, y: 8.25, width: 8.5, height: 7)),
                            .init(antialiased: false), [])))
        XCTAssertTrue(copy.pointee.clip?.next === original)
        XCTAssertTrue(list.drawingState.pointee.clip === original)
        XCTAssertFalse(copy.pointee.clip!.isRectangular)
    }
}

private let primitiveRecords = "KLUv/WCXx70cANJPKxxwBzLccQn+txrgdmToFQpUtydlZqZOcQhUlXgByG2e1i3z0HmPFldLE5cTaSo3MrxWgljjTkb2OjtRe/ZqO+oRBectI3pjW97wTrWRF+kaLqNnwf1L7N6jHZoWpQXvtS4zIuyz/f/////7EQ0KyVIJTGqW5FQ6YBrjCKTmkBQlafQwTmIMSwo4hdxhHALGsBgUJAxAIa8rvNtrrWvRfrVoRS0aH8Y5DBSUg3AEgR6osSYBACQAFJAAwYwxAEgnWW7bQjgUAcBQAIIABAACEAAEAQFUABAcEFQAAUDQkBhGdasFI9fAugTOimygol2RnEYEyjIQHbgIdUP+cSegohJd/snwwh95ErHBdf71PHlVFNGc2d4tjhO1lkjvRShiPgKF6kODUMrTdgvAxYxptUmtWzhJs6Tof0Gtxs7qxkqjEQHcoT8GjW2GgWj57eS/jvETT9mZOqkrFnJt+C7/Q/GLzlSTLKzGBwtni1Xx11BaO/tWfoscNdZ58PT6nPCrFPWzn6yZDliiQBdA4vkFsY25N14Heyt3TE4crU1NKloYOiLpIURDGLRaqKafnqDhsb6WRgikDJXWBAWCMpQkkD89iCtarKeCvHfNgZx0YHpAl4FNhjTHmboAPz+tXHr20+cnRpd+Wfo/H00CfReh8u7me+7dFCFLFBc2YloCMfVQ+Di8c+cqBOCpgLE0PMKvfUzbB51pLMS2JPbHuxvd7uYKZxMiAnkPVrnEdV5OIiLGaflEH18n6I4mqrlIx2/jomCCatpgsp3sicNTa88BxttnDeCwv8EpOlSiqtx2gpRHUie1dS2vtha1ecqJqip2lbHk6WK5CjJvWYFBtCjBNU/UXzGrjCFPM1isgiw38eG44ZIiqZi6LmZBmiKvp3MKb099w63OqelkrMerNmdUXuelNVrBfFIBarDtGveroEex8JRW1tGMs5MPFC//fRFNvWMF/XqBv9fR+16kUbXtJIR+WXwT1SCwpspW05Bf7dh3sSjCrCfH0lTemk+jf4/Yp/mXNzPj5yHfkrj+ojQXqzP2UNMWzAAAsio9zQmVsBpw/5/WrlJT5kTUBSlBFE8OM4Rolo4qfNemC90u4oviuRfZiuAvgWfT+81UyQONC/JkdhOTgvwf+vuqxRlgdY76CxwM1KsH8HhLE0zo0xNyMiBWcyaqHIVT2ccaw2kLsauEzs5uVWiXDAOGT+dbkOQdPtXoZ3M="
private let containsRecords = "KLUv/WBLnpUdANaXPBxwaWIA5jH2BcLyQ4bUqKpSlPJTUibOJM/9/30FRAAuAC8AH6R61SwkFgMAArOQQEASg5EMICyQ1C+DRXkwGElAAjEG8YPBIEAMBBYFAEhiDMLzqftqTB6TDwYjkaBIFAQK5MBQOARHOpZ6Vry3jXWEdZU/KvU1Jv+niWV53jqtvBXu3f71NfaO6R9TGVNaz1Rcg3QBqWO6UfqUZTFSn/RTDp0uVruUn1Jl865m26jkMdUseU4+Bq/koqc1mnaslA31mQGIJ1r+xmSoPrM9yjPa14leLLRSNf2sMG3PLnWp9OZ1V3wWG9Q7jqsl7iD9JssHgPyoMbYRACAAQAAAAEAABohU1TgFQoAUwDAQAUMAARAAIAxAABAcEoxgCAFAgGCAAjhLboMAUm/U4CqAE8iWUtvrXmgq+LZZ8sB5GIAojMAExadc+IRvQAhzOGDLo+0nfPFbaphAmPSzAt+psCDb5QL0XfK9CZ3B8BJW77CG0IzqlDjT2wMD/Jcsspkc+Sd2oKzkYNMCOBzbWJx/OLraioXk9wj13pzpE7QuTesZj2R2cfzt84L2tlBeHfwEshQZRPSzb5hihPaNNjOWgrlF5ErwBymXVqfGnk4L9igwUGQVNI2n981mzdyPeaw33G5IhTSbHHPwZV5NEOh4oILxn40zH0jSLuxKNt+OJZYqGW2HDwkbM7JABHfXASV4myPwRI+LD2BNrWB5KDI6oXvwha3B+kJvSim5Hibq8WmO6GMeuVpZmDBbTl8dC5MmYewyhU1lZDh+xmy2XCe43YszaGX0lnHwBQKQuNcUAP8Xrr+46kfMYDUlBQxLS+BrG6NXWgp5uEwQaCxNlkkYEGm486OVceRjUnzXWvwFuglckYNJO3fUxqFyqN1li0qsxX5mLDcrqlVMqugQcliAx7S7Y6k8ZJ4rSjMGvScGRbkF0k6AqgwlBzBHcbH5JbUmPAisjscsUePXO2qjCq5P4x+1bQAoLsvov6j94LHEAvLtJOp4HPP+Fyj4uFkCzLt28hr2m/4kwnarG6MVQonxM7buDJThvhvkhvqXEUdWPmPyj9YHwOgWzc+yMMWhtd2z4sAc3cQLIFL5c4HMeemZ1Dt34yYJGO079U8QpqAA0Z88C8BQGqUAY5bvebvvEsELB7HYaXF/DvyoYM3FQ2M3+Bh/ZkXYsiheDIfutkIXUXcU6nKgOYQfXlWtFd474HAGchEEY/C++V9j7lXxAfM8DvQ1ZQpKt/5U3wvIL81AmXE="
private let rectRecords = "KLUv/WCRf20dABZZPhpwaTDA38SOgboFjRYASKwXFxEp922HQlWJF0cAMAAxAGkuMc3VPlc60SwoGAMAArOgQFg0DkdjAIGhWByTuKZP5qiIOBwJCwXCwTEJj3vE4SBYGAgwCgAWjWMSRuMacTgaAYrFoYAIrydrkm/xuWWKkOvyiNacwrQiLrd9ZD0ywhswaVzfEo8KzYUsCV90xf6Xcf9xybgYJ3vekdRcGowMz49bNC5emevTLTxm9kOFpJp+80PsjCZFpfghRAras7Iel6bU89owF4nj3NVV3satu5Hy9OfPxJC8ZFXFivYybo6J9a8X47kcXVGmh5Q+VnRYxcowSyltAoD5qHEmEhAgAEAQADAEDJAqqnEOMmgYgzEMAUMAQAAAIAQIBBAAAEEKECQEGAEDAAxJIA2F3C4IbSmsTkJ91GxQN59ZN4r354pGupNoPiw8Q4lViRBl+2NA/PXZPqxMJ3GgM9zVSBTgVeeDjRooIf66GGWIez6El3hUFsqx2oBCi9ZIZfPfZUhh3O/CXKLxZbuGKSjHubdHFBeaUZSbi3uHHxP4eodRPzBMvwcosAS58VLMqGTUmmYThYsAveHHB3y9w3gCs8AWNAvYSPoRbwYE9fU7P0YhoxPlj/H5Lf/KCutVxfVHaN+5GmU0o4RHsLiA8iOLH7jNbgBjNTE/X9+oVfCVwsoKEMVnPTBNycW/QeeHwmLlIBGsNUDJPxYIJZgbY2SlkeAMMGMIXaY9n8qfloxF5x1ZNUF+gW4O8EvsrGXiT4dC5cOhOJCvz6gHqxbo4lx+Ao2GJB20VCWHzkISdIrTu18zv9Go7k8Lu9tIMm6pImNctFQDKUel9vySktxJMTkdgRDIQ4wwq2KOhxR8muzxBvIgeu0Syxi8NYFKStnCxwrI33ChxkmHuHbW37C3yL6ghFcsYjHCBpaC0P6GAZ4mCbaRASey3mjzv0abEAaWkyToAc57KSE/nYLZA5JvaMufxuOkBaxwDYDC32mAsl7GpaXskNQzjwsg3oR6/tj7Pw0vBYGamk3OkhKAH0/Gi/YvU8ykZvMz12FEtdO0WCFU0GedQw7Fb6sVM/yxzFbgz28Z89jlaGMOoLJUcgycMheRnACtQkr1HyBCmX5hfONcnKMuU+cJyQxZY0doPKNCLe5F1e+JIF63XY0ZUL1gYVv8v1wcGn6NAWyKYzUYuy+2CqGhKFHoxHoUjCqTOe9ncGGqmFn5urYt0woYTmfkj5qiab+/GIejirJJ0VUB"
private let itemsRecords = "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"
private let factoryRecords = "KLUv/WDTYh0XABaZSyQwTysAAzxKyZBRRjyS2NSW2sNBjJmZm+ym9L9/zlyXsDAwxgFFAE0AOgALUiZAJJmoE4kgirkoNIEwSa1MD61KjRqa1KQotExFphnNZEaUScqx6y141XgxdWaH7e5FxqsbMkFJYwGZSKplSmrCaASOVbvekIllWmiIkkoR1EAeAAMBzANRoGY+EbSpioIAoAIEHhIRpS4OUyEpD+hFjSpTnwcpKcV86AVEwcCpi8KjPrShDFJGUHWIzMWBao6dmXUzg+ze3CJb7o//3c/O6qrB91TGrss0K5xlqqvWj+vaxsatGcJdbwvueqy5uY6smYNxcUMmJ6mO3bbc7u4dhNxgO8eaIS9brWAT0GbMcXz3+9n3rRcw82PGj1n7MnOqrX23L/8F3C3+dfzrH7IVgJOg0UkcAQFKNCoDYABGZIKaWhnmYSQAhEZUO3BGCPM0wJRQ58DcikhVVPOgXsOkdLQ7ADqQCi038Uimd4qNG5PrQOmfbakmr3Oxs4pKHlTDUZFiodk/+BBKX+jZ/8MhVY32pS4bbahKg32pG0waqpaAUuoTWBn6oaVQQkOosgFedhwsRkANkbi4PBlQ7nIXqvjgkKBO30qhZNNu0sYo5dzUmvTypd7jma3CmJoOtX56uVR7M0dVeLVLZ6lNcSAVXIyj/h80s8WqptJR1o920RvHrUF6Ww3UhlIuly+pb9NpFskkhGWfMwBd16X6vDKwBHuu6feRBEiddVJUx+0aqTt6lbGURi1IETD1lUlDHbfrqD+CgKmHoTQq8hlNbc0oteB1qfHoOJNRinWiphN79FhGv+7EmEjK86tj9L+JqwlSbSTbNZOgmfiZpvDaHGQzmJ5cBqlgyCDlfAxSi1OFkq2mKDJNqFCZxEJ+4IhGFx/TC+8UmSVN4Q73DEVGLTSMZQ5PfkipplD7QdhASWhG6YAan7wy8D73E8z/Baodgh+uDQT2nQDX3pFfnEuHASpAqQI="
private let nodesRecords = "KLUv/aDJBQEAhSQARtlMIiBP9EO4B7FmsCGPCVCPTsEJjSLjUtPkTilbe0lCEAIQGh5EAEwAQAAJEEkmCj1u1JjMQpWnSYrJZGld6nWoUpOiETMXmeadyry0SQph6y3IqvV6xf0MG7sXv5crjuOZSMplUqpMEVSZJFkwAmwxQ6aWaaHhJpVu5DwJwEBAY58lcqaNoE5dFgQAFSCQSDyWykBNjaQ8oBX11qbaBylpY1pa8SgYQJVRSKqlDmWQ8kbV4TEZKKoLUgbvHPYyN2f1VIPvqQs7GUfDmTehFmnF301dsMUyTQqImYpVc47MNRZbN28I2eK2IFvvvZvz+P4OxtUMmaCkEKYCCGPdGGuEHYTdoDv33rDZL1fQCaj/u47s/pif2evX36/f9TvWWDsu8BbZ4/PIv9wz/O5374ftOC4XOYEcqGEuEgABAJCBIABxADDEGCAdZmR3QjgMQjEAAUMBBACAAwBDAAAAQUAgEFQEAQYwEAHGMNHlBcqlWAgi9XY4jSrBS8PjfZmkL6DiRnuRW3yS9ERHbvAs14DbYkMWRToFA0lNjjsx8m51wcBHdqs3vAyyyL+jqV7WJjapdBO7HDYUkb0lXjhLFNT00FMoQQRY0XTv0ybXJL7oGI38QrVH3YPLVPR3B8oaHWfS542sFxi9ldPzvaB7wf9zQZdFOA5IfWmtlEg60S7FIdRMnmnEXvbXs2QN8Q3n6OK5khvFy60ZJ0xFnzYrTnVSghdkULNpbYUx5sd3CU4Zk06mHErwNChLGxkdlwOacqU2BpUJMjVQKqQwZFW03GOHYvb74k3/QaBvPDV+g+iW4runUpx2wX/+xg3UjYcGD3BZRDgKGrFfed7xk9pdQLHr5430G27MLZMeuEBRo+mEkrk3d8OQtzXVG+UfITPLVrTyWBCqmEuF+5s10Ha+yHijW30o27LiQlnJOMRsJ5ox6R/dTCYtIuJm4WGDZ1i3azLGELrH9FD4TWVufQYPaCX8hUZ8n9GS4SegQQ/KWUE4+6RJrIDXkluiOthrChWiQWUABz/hXLzsNm/4EK0Q3/NvCRdtC+T20TrUdM861xVQ0hox54Ob1tHQQihDp+aKVmqSF8je5JGjnfcMmF4pXCFn0WKOijjaw6v1JTSJS4tlvE/04Dna2KV8iglhy9imsAQjLbjWOWXg8EQhHzmWNlDotkRr2I0VMUDiLENux4kxj53JAqLpIAKHlWFTw8UXKjTZp/0xYv1k0a7FYPS3YVUxAiYx7jSdPsVhytaygezmu3YRi4Op8GyiqBXbaVha6PlYIaSMI/CvJX8wLCkfMlqa1/PcP/Pw8wriQUjErpY+yzQPZdczkqkny+sAqRId3gaEEpnrF+0YsT9ZtJViMHvbWHAm1oQYBLedLN8Nc2Ut1NrCiPnziQNDJOdPe1Icn02lqZMQpCYBspJDFwpZ+NPuTiFugiv8lKPi6hx0Mz3MCZrZ/RGvGYo6SSM41GgglHGpLXos9eEkWf9U4n/v/RV6K5JX7XpzH3P6ggj3FX4w0f+wrBsz+wZ+IEanCQZGV0S+KOIMgrn/0y+M8ZoEPQ=="

private let customItemsRecords = "KLUv/aAgHQEArSsAxux6IyBx2/Pe9VbEZmi42b82yLHgnHwaC1FSZmbOIpSrCQBIAEgDgACAAGAAk1r9lFSxPA0joUzUwqcixmmcCWIWIz1L89QyLZJlYiZqSTR7zLZamUsgDAqFWsxUVCyTWptPTRoMpJZCnpIqzhNRSyIhT2U+pcAwiSiNBC3RpJYErlyayLqQIeQpJsOZnIkTVdRSE8okYUTUUxLIuVAL8ymJozieYiJKw1AoDki/7rz6isx2/RIwy+zqcrdlcmJj+UBERmR8bqirGedqpqmrI2KmZlGrQ8OJpsVhgpylnwcD2tXRgSyfWiwqz6ImCaJEAAYCIhjIaZoDgBUgEJnYaJynMnGk9wwe3mMqlojJoCQUVJwnIeJEDMQsvDdJTsPG8lQkR+E9BAj1FFPZCKqO4UqGj9X5DL19YiNza5vi9qc7s1/rz9vQJSK2Mmt8ZWeaq5mnPlx+43y4P6dm8812dfjPtjWTHTdTfm9dZ3SM7Q63+WOu/jcqS2XcFjfvfG53dfrJWvnVc7Udp/9rBxKq/+BH827tvareDBXXc3Vd82/fstezeXUh4/Us1zrLZY/JvtGxrTrmuZo255y/iIj9DDG1Kb4jL/Z3c+2Ok9v28j+yXI0btveWytzomwxXy3Tcdl3PR0bV5vvp2jX3zAGBPajRwRkAAAAAAkBAAbEYQMYQwKRjRTUyWBDAQBTAMAQAQkARAAgBAAAEDAcQMAQSAUQAEAAUwICM6vUBwIXGyiYCqRK32pr17JS6tvJIzOxUiUU63njvJeAD/e9bs4MhapMyHW5s1hLugf7zrbkCDjP4nh/fe8cnj/72N/1w36j8+/iHTiq/kmFavtsL/lM6ipPQOejOenYD1EGVrNW2lgwT/MUSeOWOhNgRd9aJSED/BPovgGXHuARh/no7KHLLL1TXEn5pFPNNO7zo0cLnEThnpWgmGPAEHz30iHadYlo7/OtWusxFo5o2dpBbwfU8RTmuEoz/jP+mpSnq0brF8oPxt/x3m8L/M368Ft4/oy0F8t7fb62Ynsv7fy2YgYHNsqX7J1H2Vj8AvzkA5VwT3R59k1BkbhVMdhfmOkfwfR0WzP4DNmAXEWtc3B9b1mW6Vtbyl2zHAglgcs6RN79RkdKFLDu+87FLq24EX1y0bap/F7p9mdpc9dcgZdVOaL4ZU7XfMmWV3n/ISV4SV6FQ2NI8wsghkvyD5PPoK/4F3cIpNC1ZbSA9U4IhyQo2QGhRAipyUGZiz13NKOAig6UMf1kVczxilcqAy5AUQ1KvQGT/MVKJlG07tfahgcp2w8WqGJzoR3tV4A4lDr4Wq4zS+Kh04MlMMIStcpRu1G6CgbHSRwchWv0mAhkllUefug4gfFiw32dh7G0CAvEqgpvtFkMGzdEJpNYcU9NemAb06b/p79otQEscWlICih/Z47i3BN7R5cIn/9xbfv12HzIRUbR/AAL0Un2Qf7RL8YM9EClI0qxl9SDPbGGAb0mhgj9ZUXVbpvueRMH96eUGitZvejsasHs/zaMOb2knc9PkJz5vMh3RKsVEMf0d26MxNwh03tD8/dbzkAvQ4dYTjh1bQwdH7im7ZwE6cN/n4/MMulg0yYZyQxo9MxtpGn2KSm70hrAywSj2hfnlu18RUNuN7DJ6wwQYu3nIncUmH3x8d5/9nI/Cg0AXx3bDt7M35hM5nvdJL/faMMTk17ap+ymx2NgsUaLSUqlWDOjUmHXRUb4BooS5hvF7+QW8aNrg17bzckRJkZJtVwD87jqEbLMcS0innJR56yFjvF4Mi7ip4SUE3WQa72jycb0Uh/aNN9zgDJzb0dLIrKWA6Te3Hno3xb+QRjF7fBgOyP1PMfANzjWCflo+7hs="
