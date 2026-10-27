import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextAlphaThresholdExtentTests: XCTestCase {
    private var device: GraphicsDeviceContext!
    private var retainedDeviceResources: AnyObject?

    override func setUpWithError() throws {
        device = try makeGraphicsTestDeviceContext()
    }

    override func tearDownWithError() throws {
        retainedDeviceResources = nil
        device = nil
    }

    func testTargetExtentsAndPlanePlacement() throws {
        try check(repeated: false)
    }

    func testRepeatedCompositionPrefixes() throws {
        try check(repeated: true)
    }

    private func check(repeated: Bool) throws {
        for reference in thresholdExtentReferences where (reference.name == "repeated") == repeated {
            let compressed = try XCTUnwrap(Data(base64Encoded: reference.compressed))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed),
                                             output: stream, algorithm: .zstd) else {
                return XCTFail("Invalid threshold extent reference")
            }
            let expected = Array(try XCTUnwrap(
                stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            XCTAssertEqual(expected.count, reference.width * reference.height * 4)
            var immediate: [UInt8] = []
            for recorded in [false, true] {
                let actual = try render(reference, recorded: recorded)
                XCTAssertEqual(actual.count, expected.count)
                if recorded {
                    XCTAssertEqual(actual, immediate, "Replay input \(reference.id)")
                } else {
                    immediate = actual
                }
                let error = zip(actual, expected).map { abs(Int($0) - Int($1)) }.max()!
                XCTAssertLessThanOrEqual(error, 2,
                    "Input \(reference.id), \(reference.name), prefix \(reference.iterations), max error \(error)")
                if let folder = ProcessInfo.processInfo.environment["VUI_THRESHOLD_EXTENT_CAPTURE_DIRECTORY"] {
                    let directory = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try Data(actual).write(to: directory.appendingPathComponent(
                        "\(reference.id)-\(recorded).rgba"))
                }
            }
        }
    }

    private func render(_ reference: ThresholdExtentReference, recorded: Bool) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = CGSize(width: CGFloat(reference.width), height: CGFloat(reference.height))
        var context = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        func draw(_ context: inout GraphicsContext) {
            context.addFilter(.alphaThreshold(min: -0.125, max: 0,
                color: Color(.sRGB, red: 1, green: 0, blue: 0)))
            let alphas = [0.001, 0.25, 0.5, 0.75, 1, 1.25, 0.49999]
            for index in 0..<reference.iterations {
                context.fill(Path(CGRect(
                    x: CGFloat(reference.planeX + index * reference.planeStep),
                    y: CGFloat(reference.planeY), width: CGFloat(reference.planeWidth),
                    height: CGFloat(reference.planeHeight))),
                    with: .color(Color(.sRGBLinear, white: 1,
                                       opacity: alphas[index % alphas.count])),
                    style: .init(antialiased: false))
            }
        }
        if recorded {
            var recorder = context.recordingContext(size: size)
            draw(&recorder)
            recorder.recording!.moveContents().draw(in: context)
        } else {
            draw(&context)
        }
        context.finish()
        let done = expectation(description: "threshold extent readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        return try readGraphicsRGBA8(context.backdrop, device: device)
    }
}

private struct ThresholdExtentReference {
    let id: Int
    let name: String
    let width: Int
    let height: Int
    let planeX: Int
    let planeY: Int
    let planeWidth: Int
    let planeHeight: Int
    let planeStep: Int
    let iterations: Int
    let compressed: String
}

private let thresholdExtentReferences: [ThresholdExtentReference] = [
    .init(id: 1, name: "default", width: 24, height: 12,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 1,
          compressed: "KLUv/WCAA10AACCAAACAAQB5+C8R"),
    .init(id: 2, name: "default", width: 24, height: 12,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 2,
          compressed: "KLUv/WCAA+UAAGDAAADAgAAAgL8AAL8FAB2M4QfggKUUAQRBXyI="),
    .init(id: 3, name: "default", width: 24, height: 12,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 3,
          compressed: "KLUv/WCAAyUCAEQC2AAA2OAAAODAAADAsAAAsL8AAL/gAADg2AAA2NQAANSoAACoC4DwQo0P4aAaGqJyk59YAs43kGsMU7nxTBoEQa4M"),
    .init(id: 4, name: "default", width: 24, height: 12,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 4,
          compressed: "KLUv/WCAA00CAIQC5wAA5/AAAPDgAADg2AAA2N8AAN/qAADq8AAA8OcAAOfiAADiwwAAwwyAAMOLD+GgGhqicpMTOw+SN5BrDBOAB9hLBAIhtwU="),
    .init(id: 5, name: "default", width: 24, height: 12,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 5,
          compressed: "KLUv/WCAA10CAIQC8AAA8PgAAPjwAADw7AAA7O8AAO/wAADw6gAA6vAAAPDrAADr1gAA1g2g4EIXmQfwLOYB4VTiBCcnjjLdRNRo8gk+sKzIswLiSQ=="),
    .init(id: 6, name: "default", width: 24, height: 12,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 6,
          compressed: "KLUv/WCAA3UCAIQC9gAA9vwAAPz4AAD49gAA9vcAAPf1AAD1+gAA+vYAAPbxAADx4wAA4w+gEEOND/AsmNQx4aAyEk4wOUfGyTuCGp14cuPCQHHOmDXkpA=="),
    .init(id: 7, name: "default", width: 24, height: 12,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 7,
          compressed: "KLUv/WCAA40CAMQC+QAA+f4AAP78AAD8+wAA+/wAAPz6AAD6+wAA+/4AAP72AAD2+QAA+ewAAOwPgKDCngPhoDKyOOFOuEi4kzu3xpgzWAH3TgQBwIEByyBXBg=="),
    .init(id: 8, name: "wide", width: 48, height: 12,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 1,
          compressed: "KLUv/WAACF0AACCAAACAAQD54F8i"),
    .init(id: 9, name: "wide", width: 48, height: 12,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 2,
          compressed: "KLUv/WAACP0AAIDAAADAgAAAgL8AAL/AAADABAA9GBofRADlgCDoSwQ="),
    .init(id: 10, name: "wide", width: 48, height: 12,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 3,
          compressed: "KLUv/WAACIUBAMDgAADgwAAAwLAAALC/AAC/4AAA4NgAANgIAGWDH4CG1NBQAHAk4lIykzgICPoSAQ=="),
    .init(id: 11, name: "wide", width: 48, height: 12,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 4,
          compressed: "KLUv/WAACMUBAAQC8AAA8OAAAODYAADY3wAA3+AAAODqAADq8AAA8OcAAOcIIHAtd2X/YBpSQwrgSIDiMRUQ9CcC"),
    .init(id: 12, name: "wide", width: 48, height: 12,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 5,
          compressed: "KLUv/WAACMUBAOD4AAD48AAA8OwAAOzvAADv8AAA8OoAAOr4AAD4CgBlgx8cDanhUzAyCMhuopkPwEoAJ2AR9CUC"),
    .init(id: 13, name: "wide", width: 48, height: 12,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 6,
          compressed: "KLUv/WAACGUCAIQC/AAA/PgAAPj2AAD29wAA9/gAAPj1AAD1+AAA+PoAAPr8AAD89gAA9g2g4EIXmQdgKccDFfnXNijVKLKJ4vTUMCUHKQUFiduK1j4="),
    .init(id: 14, name: "wide", width: 48, height: 12,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 7,
          compressed: "KLUv/WAACCUCAAQC/gAA/vwAAPz7AAD7/AAA/PoAAPr7AAD7/gAA/vkAAPkPoODCDzAtLe0V+dc2KNVoZJOC6alhyrlAyrgLBXBmC3rU"),
    .init(id: 15, name: "tall", width: 24, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 1,
          compressed: "KLUv/WAACF0AACCAAACAAQD54F8i"),
    .init(id: 16, name: "tall", width: 24, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 2,
          compressed: "KLUv/WAACPUAAIDAAADAgAAAgL8AAL/AAADABACdGIMPAg4HL0FfIg=="),
    .init(id: 17, name: "tall", width: 24, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 3,
          compressed: "KLUv/WAACJ0BAMDgAADgwAAAwLAAALC/AAC/4AAA4NQAANQJAHG7PzRMsDQaamgTyDFMJNeQmc/BStCXCA=="),
    .init(id: 18, name: "tall", width: 24, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 4,
          compressed: "KLUv/WAACN0BAAQC8AAA8OAAAODYAADY3wAA3+AAAODqAADq8AAA8OIAAOIJAHG7PzRMsDQGemgoyDFMBDAcYAIBQV8i"),
    .init(id: 19, name: "tall", width: 24, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 5,
          compressed: "KLUv/WAACOUBAOD4AAD48AAA8OwAAOzvAADv8AAA8OoAAOrrAADrDIAwQ+45cbu/hz9ZGsaBZHfWGKglgDM/WBVwYIm+LQ=="),
    .init(id: 20, name: "tall", width: 24, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 6,
          compressed: "KLUv/WAACB0CAEQC/AAA/PgAAPj2AAD29wAA9/gAAPj1AAD1+AAA+PoAAPrxAADxC4CgQt5zcbu/homlcffQJjnGXAIRYBAQMGBBXxE="),
    .init(id: 21, name: "tall", width: 24, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 7,
          compressed: "KLUv/WAACAUCAEQC/gAA/vwAAPz7AAD7/AAA/PoAAPr7AAD79gAA9v4AAP72AAD2C6BAgh9QKTHwcePvoSk8zfEkLjYGmdlCMxs="),
    .init(id: 22, name: "double", width: 48, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 1,
          compressed: "KLUv/WAAEV0AACCAAACAAQD5ob9E"),
    .init(id: 23, name: "double", width: 48, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 2,
          compressed: "KLUv/WAAEf0AAIDAAADAgAAAgL8AAL/AAADABAA9MTQ9iADKAUHQlwg="),
    .init(id: 24, name: "double", width: 48, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 3,
          compressed: "KLUv/WAAET0CAEQC2AAA2OAAAODAAADAsAAAsL8AAL/gAADg2AAA2NQAANSoAACoC4DwQo0P4QZvcL3VHOX4EDGgPg25NjRUDZeeSYMgyJUB"),
    .init(id: 25, name: "double", width: 48, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 4,
          compressed: "KLUv/WAAEX0CAMQC5wAA5/AAAPDgAADg2AAA2N8AAN/gAADg6gAA6vAAAPDnAADn4gAA4sMAAMMLIPAux3Hhhg9DhIAWFB1HIJaCpwioDVO8T3mYCggEcgE="),
    .init(id: 26, name: "double", width: 48, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 5,
          compressed: "KLUv/WAAEY0CAMQC8AAA8PgAAPjwAADw7AAA7O8AAO/wAADw6gAA6vgAAPjwAADw6wAA69YAANYNIOAyUXrh5oMIaJmiIwRiU7ATAbWhFK8g0XxgJXDCIhDBBQ=="),
    .init(id: 27, name: "double", width: 48, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 6,
          compressed: "KLUv/WAAEeUCAIQD9gAA9vwAAPz4AAD4+AAA+PYAAPb3AAD3+AAA+PUAAPX4AAD4+gAA+vwAAPz2AAD28QAA8eMAAOMMIAAvx3Hhhg9DhICWKTpCIBYFTxBQG6J4mfJIBkQcg1Qu"),
    .init(id: 28, name: "double", width: 48, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 7,
          compressed: "KLUv/WAAEcUCAAQD+QAA+f4AAP78AAD8/AAA/PsAAPv8AAD8+gAA+vsAAPv+AAD++QAA+fYAAPbsAADsDgDhBj4MEQhoOYqOD4EYUPA0BNSGhuLtTgRwtBMBCAhgAqwEuVw="),
    .init(id: 29, name: "odd", width: 31, height: 17,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 17,
          planeStep: 3, iterations: 1,
          compressed: "KLUv/WA8B10AACCAAACAAQA14F8i"),
    .init(id: 30, name: "odd", width: 31, height: 17,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 17,
          planeStep: 3, iterations: 2,
          compressed: "KLUv/WA8B/UAAIDAAADAgAAAgL8AAL/AAADABAC9/+EHDRAHL0FfIg=="),
    .init(id: 31, name: "odd", width: 31, height: 17,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 17,
          planeStep: 3, iterations: 3,
          compressed: "KLUv/WA8BwUCAAQC2AAA2OAAAODAAADAsAAAsL8AAL/gAADg2AAA2NQAANQLgCDDiw8xgj/BBHA9MBPALczx/zCVLnLmC6wh9wc="),
    .init(id: 32, name: "odd", width: 31, height: 17,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 17,
          planeStep: 3, iterations: 4,
          compressed: "KLUv/WA8By0CAEQC5wAA5/AAAPDgAADg2AAA2N8AAN/qAADq8AAA8OcAAOfiAADiDIAwQ4oPMYIfOA4mA+NYmC7M8X+YCpAA9BIBAiB3BA=="),
    .init(id: 33, name: "odd", width: 31, height: 17,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 17,
          planeStep: 3, iterations: 5,
          compressed: "KLUv/WA8B2UCAMQC8AAA8PgAAPjwAADw7AAA7O8AAO/wAADw6gAA6vAAAPDwAADw6wAA6/gAAPgMIDAp8zH+FElhz0GVwi0C4i/loHB0wiI5wSKQygU="),
    .init(id: 34, name: "odd", width: 31, height: 17,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 17,
          planeStep: 3, iterations: 6,
          compressed: "KLUv/WA8B5UCAAQD9gAA9vwAAPz4AAD49gAA9vcAAPf4AAD49QAA9fgAAPj6AAD6/AAA/PYAAPbxAADxDSBgKcMDMf7AgWuCQQeWEyzogP9NPJIjERBOaBHI4AI="),
    .init(id: 35, name: "odd", width: 31, height: 17,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 17,
          planeStep: 3, iterations: 7,
          compressed: "KLUv/WA8B2UCAIQC+QAA+f4AAP78AAD8+wAA+/wAAPz6AAD6+wAA+/4AAP75AAD59gAA9g+g8EIXDzAtLewx/jgPk0HnOlmIw/8/lcm5CwWxrK1ARgo="),
    .init(id: 36, name: "translated", width: 48, height: 24,
          planeX: 9, planeY: 4, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 1,
          compressed: "KLUv/WAAES0BAKBgAABggAAAgGAAAGBQAABQgAAAgAQA3QYfGieXCnqASjnU5QI="),
    .init(id: 37, name: "translated", width: 48, height: 24,
          planeX: 9, planeY: 4, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 2,
          compressed: "KLUv/WAAEb0BAOCcAACcwAAAwJwAAJyHAACHwAAAwIAAAIC/AAC/CADNuR+aMHw+6LiUAIIAgcbJpYIeoFIOdbk="),
    .init(id: 38, name: "translated", width: 48, height: 24,
          planeX: 9, planeY: 4, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 3,
          compressed: "KLUv/WAAEf0BAAQCwQAAweAAAODBAADBrQAAreAAAODAAADAsAAAsL8AAL8JAM25H5owfD5UXApmEgcBAQKNk0sFPUClHOpyAQ=="),
    .init(id: 39, name: "translated", width: 48, height: 24,
          planeX: 9, planeY: 4, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 4,
          compressed: "KLUv/WAAET0DAIQD2AAA2PAAAPDYAADYxwAAx/AAAPDsAADs4AAA4NgAANjfAADf4AAA4OoAAOrsAADs6gAA6skAAMkPoOBCjRYP0FRuN81d/uLzO/peA/2TmCuKLyHVhlEmoACmYHA2TlLrTS2HWjY="),
    .init(id: 40, name: "translated", width: 48, height: 24,
          planeX: 9, planeY: 4, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 5,
          compressed: "KLUv/WAAEXUDAMQD5wAA5/gAAPjnAADn2QAA2fgAAPjzAADz8AAA8OwAAOzvAADv8AAA8OoAAOrzAADz8QAA8fAAAPDaAADaEaDwwo3NA9BWWloHzT384vs/6GvNBKucU0am09EQSoBQEyGgHBZzNU5W0YNiDgVR"),
    .init(id: 41, name: "translated", width: 48, height: 24,
          planeX: 9, planeY: 4, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 6,
          compressed: "KLUv/WAAER0DAMQC8AAA8PwAAPzwAADw5QAA5fwAAPz4AAD49gAA9vcAAPf1AAD1+gAA+uYAAOYVoGDjxeagVDRhrAPN/f/4+BvkrVZy1MDKKeVLkNoQ1Azi2BREdFAuLbGaQjZOolYPlRwq7w=="),
    .init(id: 42, name: "translated", width: 48, height: 24,
          planeX: 9, planeY: 4, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 7,
          compressed: "KLUv/WAAEb0CAALECA7QgQDA90c1fwAAAKCUB+GgJYtY7O2Nhyx7suzNAwZa82gFEqDgQhabBwAtTVg3zd1/8e03wT2GmmPqFyGtDU2dSA/XQgLyW1qN2zhJZS9qOZT/AQ=="),
    .init(id: 43, name: "repeated", width: 48, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 1,
          compressed: "KLUv/WAAEV0AACCAAACAAQD5ob9E"),
    .init(id: 44, name: "repeated", width: 48, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 2,
          compressed: "KLUv/WAAEf0AAIDAAADAgAAAgL8AAL/AAADABAA9MTQ9iADKAUHQlwg="),
    .init(id: 45, name: "repeated", width: 48, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 3,
          compressed: "KLUv/WAAET0CAEQC2AAA2OAAAODAAADAsAAAsL8AAL/gAADg2AAA2NQAANSoAACoC4DwQo0P4QZvcL3VHOX4EDGgPg25NjRUDZeeSYMgyJUB"),
    .init(id: 46, name: "repeated", width: 48, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 4,
          compressed: "KLUv/WAAEX0CAMQC5wAA5/AAAPDgAADg2AAA2N8AAN/gAADg6gAA6vAAAPDnAADn4gAA4sMAAMMLIPAux3Hhhg9DhIAWFB1HIJaCpwioDVO8T3mYCggEcgE="),
    .init(id: 47, name: "repeated", width: 48, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 5,
          compressed: "KLUv/WAAEY0CAMQC8AAA8PgAAPjwAADw7AAA7O8AAO/wAADw6gAA6vgAAPjwAADw6wAA69YAANYNIOAyUXrh5oMIaJmiIwRiU7ATAbWhFK8g0XxgJXDCIhDBBQ=="),
    .init(id: 48, name: "repeated", width: 48, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 6,
          compressed: "KLUv/WAAEeUCAIQD9gAA9vwAAPz4AAD4+AAA+PYAAPb3AAD3+AAA+PUAAPX4AAD4+gAA+vwAAPz2AAD28QAA8eMAAOMMIAAvx3Hhhg9DhICWKTpCIBYFTxBQG6J4mfJIBkQcg1Qu"),
    .init(id: 49, name: "repeated", width: 48, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 7,
          compressed: "KLUv/WAAEcUCAAQD+QAA+f4AAP78AAD8/AAA/PsAAPv8AAD8+gAA+vsAAPv+AAD++QAA+fYAAPbsAADsDgDhBj4MEQhoOYqOD4EYUPA0BNSGhuLtTgRwtBMBCAhgAqwEuVw="),
    .init(id: 50, name: "repeated", width: 48, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 8,
          compressed: "KLUv/WAAEU0CAEQC+wAA+/8AAP/+AAD+/gAA/v0AAP3/AAD/+wAA+/kAAPnyAADyDADhBg+D6wU1R9HxIRADCp6GgNrQULzfidoZYSYBECTI5QI="),
    .init(id: 51, name: "repeated", width: 48, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 9,
          compressed: "KLUv/WAAEc0BAMD9AAD9/wAA//4AAP79AAD9+wAA+/YAAPYLgFDjxQPhBt59WXPU8YFSQHkaWGtoKA+m7zyDFeC1AQ=="),
    .init(id: 52, name: "repeated", width: 48, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 10,
          compressed: "KLUv/WAAEW0BAOD+AAD+/wAA//4AAP78AAD8/wAA//kAAPn/AAD/BACddz4XJykVeoBKOdTlAg=="),
    .init(id: 53, name: "repeated", width: 48, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 11,
          compressed: "KLUv/WAAEQ0BAID/AAD//gAA/v8AAP/8AAD8BAAVBh8kTi6VFAKVB1GXCA=="),
    .init(id: 54, name: "repeated", width: 48, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 12,
          compressed: "KLUv/WAAEb0AAED/AAD//gAA/gMASQU+qPJFVCSK6hIB"),
    .init(id: 55, name: "repeated", width: 48, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 13,
          compressed: "KLUv/WAAEV0AACD/AAD/AQD5ob9E"),
    .init(id: 56, name: "repeated", width: 48, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 24,
          planeStep: 3, iterations: 14,
          compressed: "KLUv/WAAEV0AACD/AAD/AQD5ob9E"),
    .init(id: 57, name: "height-only", width: 24, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 1,
          compressed: "KLUv/WAACF0AACCAAACAAQD54F8i"),
    .init(id: 58, name: "height-only", width: 24, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 2,
          compressed: "KLUv/WAACA0BAIDAAADAgAAAgL8AAL/AAADABQBlwA81jOEHAYeDl6AvEQ=="),
    .init(id: 59, name: "height-only", width: 24, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 3,
          compressed: "KLUv/WAACL0BAMDgAADgwAAAwLAAALC/AAC/4AAA4NQAANQKAGUc4YeEbgUNEyyNhhraBHIME8k1ZOZzsBL0JQI="),
    .init(id: 60, name: "height-only", width: 24, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 4,
          compressed: "KLUv/WAACP0BAAQC8AAA8OAAAODYAADY3wAA3+AAAODqAADq8AAA8OIAAOIKAGVc9UNCt4KGCZbGQA8NBTmGiQCGA0wgIOhLBA=="),
    .init(id: 61, name: "height-only", width: 24, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 5,
          compressed: "KLUv/WAACP0BAOD4AAD48AAA8OwAAOzvAADv8AAA8OoAAOrrAADrDYBAQ+45ZTz1J3TVHv5kaRgH0u5cY6CWAGa+YA3AASv62g=="),
    .init(id: 62, name: "height-only", width: 24, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 6,
          compressed: "KLUv/WAACDUCAEQC/AAA/PgAAPj2AAD29wAA9/gAAPj1AAD1+AAA+PoAAPrxAADxDIDAQt5zZfz8JXQrGyZL4+yhTTnGtAQiQCAg4MCKvjA="),
    .init(id: 63, name: "height-only", width: 24, height: 24,
          planeX: 3, planeY: 0, planeWidth: 3, planeHeight: 12,
          planeStep: 3, iterations: 7,
          compressed: "KLUv/WAACB0CAEQC/gAA/vwAAPz7AAD7/AAA/PoAAPr7AAD79gAA9v4AAP72AAD2DKBwwg9QKTHwZfhJiFUPTwPSHE/iujHIrC00ewE="),
]
