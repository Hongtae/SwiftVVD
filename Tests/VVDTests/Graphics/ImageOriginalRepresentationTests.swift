import Foundation
import XCTest
import VVD

final class ImageOriginalRepresentationTests: XCTestCase {
    private func word<T: FixedWidthInteger>(_ value: T) -> Data {
        withUnsafeBytes(of: value) { Data($0) }
    }

    private func checksum(_ bytes: Data) -> UInt32 {
        var crc: UInt32 = 0xffffffff
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc >> 1) ^ (crc & 1 == 0 ? 0 : 0xedb88320)
            }
        }
        return crc ^ 0xffffffff
    }

    private func chunk(_ kind: String, _ payload: Data) -> Data {
        let body = Data(kind.utf8) + payload
        return word(UInt32(payload.count).bigEndian) + body + word(checksum(body).bigEndian)
    }

    // Stored deflate blocks keep fixture creation independent of image codecs.
    private func compressed(_ bytes: Data) -> Data {
        precondition(bytes.count < 65536)
        let length = UInt16(bytes.count)
        var stream = Data([0x78, 0x01, 0x01])
        stream += word(length.littleEndian) + word((~length).littleEndian) + bytes
        var a: UInt32 = 1
        var b: UInt32 = 0
        for byte in bytes {
            a = (a + UInt32(byte)) % 65521
            b = (b + a) % 65521
        }
        return stream + word(((b << 16) | a).bigEndian)
    }

    private func png(width: Int = 17, height: Int = 9, bits: Int, color: Int,
                     rows: Data, chunks: [(String, Data)] = [], interlace: Bool = false) -> Data {
        let header = word(UInt32(width).bigEndian) + word(UInt32(height).bigEndian)
            + Data([UInt8(bits), UInt8(color), 0, 0, interlace ? 1 : 0])
        var result = Data([137,80,78,71,13,10,26,10]) + chunk("IHDR", header)
        for (name, payload) in chunks { result += chunk(name, payload) }
        return result + chunk("IDAT", compressed(rows)) + chunk("IEND", Data())
    }

    private func fixture(bits: Int = 16, color: Int = 6, linear: Bool = false,
                         tagged: Bool = true, chunks: [(String, Data)] = []) -> (png: Data, original: Data) {
        var rows = Data()
        var original = Data()
        let channels = [0: [0], 2: [0, 1, 2], 4: [0, 3], 6: [0, 1, 2, 3]][color]!
        for y in 0..<9 {
            rows.append(0)
            for x in 0..<17 {
                let values = bits == 16
                    ? [(4099*x+109*y+17)%65536, (811*x+4001*y+29)%65536,
                       (1237*x+211*y+47)%65536,
                       [0,1,2,257,4096,16384,32768,49152,65535][(17*y+x)%9]]
                    : [(13*x+7*y+11)%256, (3*x+17*y+29)%256,
                       (19*x+5*y+47)%256, [0,1,2,16,64,128,192,255][(17*y+x)%8]]
                for channel in channels {
                    if bits == 16 {
                        rows += word(UInt16(values[channel]).bigEndian)
                        original += word(UInt16(values[channel]))
                    } else {
                        rows.append(UInt8(values[channel]))
                        original.append(UInt8(values[channel]))
                    }
                }
            }
        }
        let encoding: [(String, Data)] = !tagged ? [] : linear
            ? [("gAMA", word(UInt32(100000).bigEndian))] : [("sRGB", Data([0]))]
        return (png(bits: bits, color: color, rows: rows, chunks: encoding + chunks), original)
    }

    func testDecodedPNGSourcePreservesSixteenBitStraightComponents() throws {
        let input = fixture()
        let decoded = try XCTUnwrap(input.png.withUnsafeBytes { Image(data: $0, preservingSource: true) })
        XCTAssertEqual(decoded.withUnsafeBytes { Data($0) }, input.original)
    }

    func testComponentLayoutsAndColorDeclarationsPreserveWholeSources() throws {
        let formats: [Int: [ImagePixelFormat]] = [8: [.r8, .rgb8, .rg8, .rgba8],
                                                 16: [.r16, .rgb16, .rg16, .rgba16]]
        for bits in [8, 16] {
            for (index, color) in [0, 2, 4, 6].enumerated() {
                for declaration in 0..<3 {
                    let input = fixture(bits: bits, color: color, linear: declaration == 1,
                                        tagged: declaration != 2)
                    let source = try XCTUnwrap(input.png.withUnsafeBytes { Image(data: $0, preservingSource: true) })
                    XCTAssertEqual(source.width, 17)
                    XCTAssertEqual(source.height, 9)
                    XCTAssertEqual(source.pixelFormat, formats[bits]![index])
                    XCTAssertEqual(source.bytesPerRow, input.original.count / 9)
                    XCTAssertEqual(source.withUnsafeBytes { Data($0) }, input.original)
                    let info = try XCTUnwrap(source.colorInformation)
                    XCTAssertEqual(info.model, color == 0 || color == 4 ? .monochrome : .rgb)
                    XCTAssertEqual(info.alpha, color == 4 || color == 6 ? .straight : .none)
                    XCTAssertEqual(info.sRGBRenderingIntent, declaration == 0 ? 0 : nil)
                    XCTAssertEqual(info.gamma, declaration == 1 ? 1 : nil)
                    XCTAssertNil(info.chromaticities)
                    XCTAssertNil(info.iccProfile)
                }
            }
        }
    }

    func testSourceOwnsItsInputAndAllowsThrowingReads() throws {
        let fixture = fixture()
        var encoded = fixture.png
        var source = try XCTUnwrap(encoded.withUnsafeBytes { Image(data: $0, preservingSource: true) }) as Image?
        encoded.resetBytes(in: 0..<encoded.count)
        encoded.removeAll()
        let retained = try XCTUnwrap(source)
        source = nil
        XCTAssertEqual(retained.withUnsafeBytes { Data($0) }, fixture.original)
        enum ReadError: Error { case test }
        XCTAssertThrowsError(try retained.withUnsafeBytes { _ -> Int in throw ReadError.test })
        XCTAssertEqual(retained.withUnsafeBytes { $0.count }, fixture.original.count)
    }

    func testGammaAndChromaticitiesRemainMetadata() throws {
        let coordinates: [UInt32] = [31270,32900,64000,33000,30000,60000,15000,6000]
        let chromaticities = coordinates.reduce(into: Data()) { $0 += word($1.bigEndian) }
        let input = fixture(tagged: false, chunks: [("gAMA", word(UInt32(12345).bigEndian)),
                                                    ("cHRM", chromaticities)])
        let source = try XCTUnwrap(input.png.withUnsafeBytes { Image(data: $0, preservingSource: true) })
        XCTAssertEqual(source.withUnsafeBytes { Data($0) }, input.original)
        XCTAssertEqual(source.colorInformation?.gamma, 0.12345)
        XCTAssertNil(source.colorInformation?.sRGBRenderingIntent)
        let value = try XCTUnwrap(source.colorInformation?.chromaticities)
        XCTAssertEqual(value.white, SIMD2(0.3127, 0.329))
        XCTAssertEqual(value.red, SIMD2(0.64, 0.33))
        XCTAssertEqual(value.green, SIMD2(0.3, 0.6))
        XCTAssertEqual(value.blue, SIMD2(0.15, 0.06))
    }

    func testTruncatedAndDamagedSourcesFailWhileRetainedSourceSurvives() throws {
        let input = fixture()
        let source = try XCTUnwrap(input.png.withUnsafeBytes { Image(data: $0, preservingSource: true) })
        for count in 0..<input.png.count {
            XCTAssertNil(input.png.prefix(count).withUnsafeBytes { Image(data: $0, preservingSource: true) }, "prefix \(count)")
        }
        var damaged = input.png
        damaged[damaged.count - 13] ^= 1
        XCTAssertNil(damaged.withUnsafeBytes { Image(data: $0, preservingSource: true) })
        XCTAssertNil(Data([0xff,0xd8,0xff,0,0,0,0,0]).withUnsafeBytes { Image(data: $0, preservingSource: true) })
        XCTAssertEqual(source.withUnsafeBytes { Data($0) }, input.original)
    }

    func testPaletteAndTransparencyPreserveUnassociatedColors() throws {
        let palette = Data([17,35,69, 103,137,171, 205,239,49, 66,83,100])
        let alpha: [UInt8] = [0,1,128,255]
        let input = png(width: 4, height: 2, bits: 2, color: 3, rows: Data([0,0x1b,0,0xe4]),
                        chunks: [("PLTE", palette), ("tRNS", Data(alpha))])
        let source = try XCTUnwrap(input.withUnsafeBytes { Image(data: $0, preservingSource: true) })
        let expected = [0,1,2,3,3,2,1,0].reduce(into: Data()) { data, index in
            data += palette[(index*3)..<(index*3+3)]
            data.append(alpha[index])
        }
        XCTAssertEqual(source.pixelFormat, .rgba8)
        XCTAssertEqual(source.colorInformation?.model, .rgb)
        XCTAssertEqual(source.colorInformation?.alpha, .straight)
        XCTAssertEqual(source.bytesPerRow, 16)
        XCTAssertEqual(source.withUnsafeBytes { Data($0) }, expected)
    }

    func testPackedGrayAndTransparencyPreserveChannelMeaning() throws {
        for bits in [1, 2, 4] {
            for transparent in [false, true] {
                let maximum = (1 << bits) - 1
                let samples = (0..<10).map { ($0 * 3 + 1) & maximum }
                var rows = Data()
                for y in 0..<2 {
                    rows.append(0)
                    var packed = [UInt8](repeating: 0, count: (5*bits+7)/8)
                    for x in 0..<5 {
                        packed[x*bits/8] |= UInt8(samples[y*5+x] << (8-bits-(x*bits)%8))
                    }
                    rows += Data(packed)
                }
                let chunks: [(String, Data)] = transparent ? [("tRNS", word(UInt16(1).bigEndian))] : []
                let input = png(width: 5, height: 2, bits: bits, color: 0, rows: rows, chunks: chunks)
                let source = try XCTUnwrap(input.withUnsafeBytes { Image(data: $0, preservingSource: true) })
                let expected = samples.reduce(into: Data()) { bytes, value in
                    bytes.append(UInt8(value*255/maximum))
                    if transparent { bytes.append(value == 1 ? 0 : 255) }
                }
                XCTAssertEqual(source.pixelFormat, transparent ? .rg8 : .r8)
                XCTAssertEqual(source.colorInformation?.model, .monochrome)
                XCTAssertEqual(source.colorInformation?.alpha, transparent ? Image.AlphaInfo.straight : Image.AlphaInfo.none)
                XCTAssertEqual(source.withUnsafeBytes { Data($0) }, expected)
            }
        }
    }

    func testAdam7PreservesEveryEightAndSixteenBitComponent() throws {
        for bits in [8, 16] {
            let original = fixture(bits: bits).original
            let pixelBytes = bits / 8 * 4
            var rows = Data()
            for (startX,startY,stepX,stepY) in [(0,0,8,8),(4,0,8,8),(0,4,4,8),
                                              (2,0,4,4),(0,2,2,4),(1,0,2,2),(0,1,1,2)] {
                for y in stride(from: startY, to: 9, by: stepY) {
                    rows.append(0)
                    for x in stride(from: startX, to: 17, by: stepX) {
                        let offset = (y*17+x)*pixelBytes
                        if bits == 8 {
                            rows += original[offset..<(offset+pixelBytes)]
                        } else {
                            for channel in 0..<4 {
                                let value = original.withUnsafeBytes {
                                    $0.loadUnaligned(fromByteOffset: offset+channel*2, as: UInt16.self)
                                }
                                rows += word(value.bigEndian)
                            }
                        }
                    }
                }
            }
            let input = png(bits: bits, color: 6, rows: rows, interlace: true)
            let source = try XCTUnwrap(input.withUnsafeBytes { Image(data: $0, preservingSource: true) })
            XCTAssertEqual(source.withUnsafeBytes { Data($0) }, original)
        }
    }

    func testICCProfileAndPixelsOutliveDecoderStorage() throws {
        let profile = Data(base64Encoded: Self.profile.filter { !$0.isWhitespace })!
        let chunk = Data("source".utf8) + Data([0,0]) + compressed(profile)
        let input = fixture(tagged: false, chunks: [("iCCP", chunk)])
        let source = try XCTUnwrap(input.png.withUnsafeBytes { Image(data: $0, preservingSource: true) })
        XCTAssertEqual(source.colorInformation?.iccProfile, profile)
        XCTAssertEqual(source.withUnsafeBytes { Data($0) }, input.original)
        for count in [1, 13, 64] {
            XCTAssertNil(input.png.dropLast(count).withUnsafeBytes { Image(data: $0, preservingSource: true) })
        }
    }

    func testPreservedPNGEncodingRoundTripsComponentsAndMetadata() throws {
        let control = fixture()
        let oldRepresentation = Image(width: 17,height: 9,pixelFormat: .rgba16,data: control.original)
        let oldEncoding = try XCTUnwrap(oldRepresentation.encode(format: .png))
        let oldRoundTrip = try XCTUnwrap(oldEncoding.withUnsafeBytes {
            Image(data: $0,preservingSource: true)
        })
        XCTAssertNotEqual(oldRoundTrip.withUnsafeBytes { Data($0) },control.original)
        for bits in [8, 16] {
            for color in [0, 2, 4, 6] {
                for declaration in 0..<3 {
                    let input = fixture(bits: bits, color: color, linear: declaration == 1,
                                        tagged: declaration != 2)
                    let image = try XCTUnwrap(input.png.withUnsafeBytes {
                        Image(data: $0, preservingSource: true)
                    })
                    XCTAssertTrue(image.canEncode(toImageFormat: .png))
                    let encoded = try XCTUnwrap(image.encode(format: .png))
                    let copy = try XCTUnwrap(encoded.withUnsafeBytes {
                        Image(data: $0, preservingSource: true)
                    })
                    XCTAssertEqual(copy.pixelFormat, image.pixelFormat)
                    XCTAssertEqual(copy.colorInformation, image.colorInformation)
                    XCTAssertEqual(copy.withUnsafeBytes { Data($0) }, input.original)
                    XCTAssertEqual(image.withUnsafeBytes { Data($0) }, input.original)
                }
            }
        }
        let coordinates: [UInt32] = [31270,32900,64000,33000,30000,60000,15000,6000]
        let chromaticities = coordinates.reduce(into: Data()) { $0 += word($1.bigEndian) }
        let profile = Data(base64Encoded: Self.profile.filter { !$0.isWhitespace })!
        for chunks in [[("gAMA",word(UInt32(12345).bigEndian)),("cHRM",chromaticities)],
                       [("iCCP",Data("source".utf8)+Data([0,0])+compressed(profile))]] {
            let input = fixture(tagged: false,chunks: chunks)
            let image = try XCTUnwrap(input.png.withUnsafeBytes {
                Image(data: $0, preservingSource: true)
            })
            let encoded = try XCTUnwrap(image.encode(format: .png))
            let copy = try XCTUnwrap(encoded.withUnsafeBytes {
                Image(data: $0, preservingSource: true)
            })
            XCTAssertEqual(copy.colorInformation,image.colorInformation)
            XCTAssertEqual(copy.withUnsafeBytes { Data($0) },input.original)
        }
    }

    func testMetadataAndPixelsFollowImageValueSemanticsAndResampling() throws {
        let input = fixture()
        let original = try XCTUnwrap(input.png.withUnsafeBytes {
            Image(data: $0, preservingSource: true)
        })
        var modified = original
        modified.writePixel(x: 0,y: 0,value: (1,0,0,1))
        XCTAssertEqual(original.withUnsafeBytes { Data($0) },input.original)
        XCTAssertNotEqual(modified.withUnsafeBytes { Data($0) },input.original)
        XCTAssertEqual(modified.colorInformation,original.colorInformation)
        let resized = try XCTUnwrap(modified.resample(width: 7,height: 5,format: .rgba16,interpolation: .nearest))
        XCTAssertEqual(resized.bytesPerRow,56)
        XCTAssertEqual(resized.colorInformation,original.colorInformation)
        let narrowed = try XCTUnwrap(modified.resample(format: .rgba8))
        XCTAssertEqual(narrowed.colorInformation,original.colorInformation)
        let changedLayout = try XCTUnwrap(modified.resample(format: .r8))
        XCTAssertNil(changedLayout.colorInformation)
        XCTAssertFalse(original.canEncode(toImageFormat: .jpeg))
        XCTAssertNil(original.encode(format: .jpeg))
    }

    func testDefaultDecodingAndGenericImageCodecsKeepTheirExistingContract() throws {
        let input = fixture()
        let decoded = try XCTUnwrap(input.png.withUnsafeBytes { Image(data: $0) })
        XCTAssertNil(decoded.colorInformation)
        XCTAssertNotEqual(decoded.withUnsafeBytes { Data($0) },input.original)
        let bytes = Data([17,35,69,103,137,171,205,239,49,66,83,100])
        let image = Image(width: 2,height: 2,pixelFormat: .rgb8,data: bytes)
        XCTAssertNil(image.colorInformation)
        for format in [ImageFormat.png,.jpeg,.bmp] {
            let encoded = try XCTUnwrap(image.encode(format: format))
            let copy = try XCTUnwrap(encoded.withUnsafeBytes { Image(data: $0) })
            if format != .jpeg { XCTAssertEqual(copy.withUnsafeBytes { Data($0) },bytes) }
            if format != .png {
                XCTAssertNil(encoded.withUnsafeBytes { Image(data: $0,preservingSource: true) })
            }
        }
    }

    private static let profile = """
    AAAMSExpbm8CEAAAbW50clJHQiBYWVogB84AAgAJAAYAMQAAYWNzcE1TRlQAAAAASUVDIHNSR0IAAAAAAAAAAAAAAAAAAPbW
    AAEAAAAA0y1IUCAgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAARY3BydAAAAVAAAAAz
    ZGVzYwAAAYQAAABsd3RwdAAAAfAAAAAUYmtwdAAAAgQAAAAUclhZWgAAAhgAAAAUZ1hZWgAAAiwAAAAUYlhZWgAAAkAAAAAU
    ZG1uZAAAAlQAAABwZG1kZAAAAsQAAACIdnVlZAAAA0wAAACGdmlldwAAA9QAAAAkbHVtaQAAA/gAAAAUbWVhcwAABAwAAAAk
    dGVjaAAABDAAAAAMclRSQwAABDwAAAgMZ1RSQwAABDwAAAgMYlRSQwAABDwAAAgMdGV4dAAAAABDb3B5cmlnaHQgKGMpIDE5
    OTggSGV3bGV0dC1QYWNrYXJkIENvbXBhbnkAAGRlc2MAAAAAAAAAEnNSR0IgSUVDNjE5NjYtMi4xAAAAAAAAAAAAAAASc1JH
    QiBJRUM2MTk2Ni0yLjEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAFhZWiAAAAAA
    AADzUQABAAAAARbMWFlaIAAAAAAAAAAAAAAAAAAAAABYWVogAAAAAAAAb6IAADj1AAADkFhZWiAAAAAAAABimQAAt4UAABja
    WFlaIAAAAAAAACSgAAAPhAAAts9kZXNjAAAAAAAAABZJRUMgaHR0cDovL3d3dy5pZWMuY2gAAAAAAAAAAAAAABZJRUMgaHR0
    cDovL3d3dy5pZWMuY2gAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAZGVzYwAAAAAAAAAu
    SUVDIDYxOTY2LTIuMSBEZWZhdWx0IFJHQiBjb2xvdXIgc3BhY2UgLSBzUkdCAAAAAAAAAAAAAAAuSUVDIDYxOTY2LTIuMSBE
    ZWZhdWx0IFJHQiBjb2xvdXIgc3BhY2UgLSBzUkdCAAAAAAAAAAAAAAAAAAAAAAAAAAAAAGRlc2MAAAAAAAAALFJlZmVyZW5j
    ZSBWaWV3aW5nIENvbmRpdGlvbiBpbiBJRUM2MTk2Ni0yLjEAAAAAAAAAAAAAACxSZWZlcmVuY2UgVmlld2luZyBDb25kaXRp
    b24gaW4gSUVDNjE5NjYtMi4xAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAB2aWV3AAAAAAATpP4AFF8uABDPFAAD7cwABBML
    AANcngAAAAFYWVogAAAAAABMCVYAUAAAAFcf521lYXMAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAAAAAKPAAAAAnNpZyAAAAAA
    Q1JUIGN1cnYAAAAAAAAEAAAAAAUACgAPABQAGQAeACMAKAAtADIANwA7AEAARQBKAE8AVABZAF4AYwBoAG0AcgB3AHwAgQCG
    AIsAkACVAJoAnwCkAKkArgCyALcAvADBAMYAywDQANUA2wDgAOUA6wDwAPYA+wEBAQcBDQETARkBHwElASsBMgE4AT4BRQFM
    AVIBWQFgAWcBbgF1AXwBgwGLAZIBmgGhAakBsQG5AcEByQHRAdkB4QHpAfIB+gIDAgwCFAIdAiYCLwI4AkECSwJUAl0CZwJx
    AnoChAKOApgCogKsArYCwQLLAtUC4ALrAvUDAAMLAxYDIQMtAzgDQwNPA1oDZgNyA34DigOWA6IDrgO6A8cD0wPgA+wD+QQG
    BBMEIAQtBDsESARVBGMEcQR+BIwEmgSoBLYExATTBOEE8AT+BQ0FHAUrBToFSQVYBWcFdwWGBZYFpgW1BcUF1QXlBfYGBgYW
    BicGNwZIBlkGagZ7BowGnQavBsAG0QbjBvUHBwcZBysHPQdPB2EHdAeGB5kHrAe/B9IH5Qf4CAsIHwgyCEYIWghuCIIIlgiq
    CL4I0gjnCPsJEAklCToJTwlkCXkJjwmkCboJzwnlCfsKEQonCj0KVApqCoEKmAquCsUK3ArzCwsLIgs5C1ELaQuAC5gLsAvI
    C+EL+QwSDCoMQwxcDHUMjgynDMAM2QzzDQ0NJg1ADVoNdA2ODakNww3eDfgOEw4uDkkOZA5/DpsOtg7SDu4PCQ8lD0EPXg96
    D5YPsw/PD+wQCRAmEEMQYRB+EJsQuRDXEPURExExEU8RbRGMEaoRyRHoEgcSJhJFEmQShBKjEsMS4xMDEyMTQxNjE4MTpBPF
    E+UUBhQnFEkUahSLFK0UzhTwFRIVNBVWFXgVmxW9FeAWAxYmFkkWbBaPFrIW1hb6Fx0XQRdlF4kXrhfSF/cYGxhAGGUYihiv
    GNUY+hkgGUUZaxmRGbcZ3RoEGioaURp3Gp4axRrsGxQbOxtjG4obshvaHAIcKhxSHHscoxzMHPUdHh1HHXAdmR3DHeweFh5A
    HmoelB6+HukfEx8+H2kflB+/H+ogFSBBIGwgmCDEIPAhHCFIIXUhoSHOIfsiJyJVIoIiryLdIwojOCNmI5QjwiPwJB8kTSR8
    JKsk2iUJJTglaCWXJccl9yYnJlcmhya3JugnGCdJJ3onqyfcKA0oPyhxKKIo1CkGKTgpaymdKdAqAio1KmgqmyrPKwIrNitp
    K50r0SwFLDksbiyiLNctDC1BLXYtqy3hLhYuTC6CLrcu7i8kL1ovkS/HL/4wNTBsMKQw2zESMUoxgjG6MfIyKjJjMpsy1DMN
    M0YzfzO4M/E0KzRlNJ402DUTNU01hzXCNf02NzZyNq426TckN2A3nDfXOBQ4UDiMOMg5BTlCOX85vDn5OjY6dDqyOu87LTtr
    O6o76DwnPGU8pDzjPSI9YT2hPeA+ID5gPqA+4D8hP2E/oj/iQCNAZECmQOdBKUFqQaxB7kIwQnJCtUL3QzpDfUPARANER0SK
    RM5FEkVVRZpF3kYiRmdGq0bwRzVHe0fASAVIS0iRSNdJHUljSalJ8Eo3Sn1KxEsMS1NLmkviTCpMcky6TQJNSk2TTdxOJU5u
    TrdPAE9JT5NP3VAnUHFQu1EGUVBRm1HmUjFSfFLHUxNTX1OqU/ZUQlSPVNtVKFV1VcJWD1ZcVqlW91dEV5JX4FgvWH1Yy1ka
    WWlZuFoHWlZaplr1W0VblVvlXDVchlzWXSddeF3JXhpebF69Xw9fYV+zYAVgV2CqYPxhT2GiYfViSWKcYvBjQ2OXY+tkQGSU
    ZOllPWWSZedmPWaSZuhnPWeTZ+loP2iWaOxpQ2maafFqSGqfavdrT2una/9sV2yvbQhtYG25bhJua27Ebx5veG/RcCtwhnDg
    cTpxlXHwcktypnMBc11zuHQUdHB0zHUodYV14XY+dpt2+HdWd7N4EXhueMx5KnmJeed6RnqlewR7Y3vCfCF8gXzhfUF9oX4B
    fmJ+wn8jf4R/5YBHgKiBCoFrgc2CMIKSgvSDV4O6hB2EgITjhUeFq4YOhnKG14c7h5+IBIhpiM6JM4mZif6KZIrKizCLlov8
    jGOMyo0xjZiN/45mjs6PNo+ekAaQbpDWkT+RqJIRknqS45NNk7aUIJSKlPSVX5XJljSWn5cKl3WX4JhMmLiZJJmQmfyaaJrV
    m0Kbr5wcnImc951kndKeQJ6unx2fi5/6oGmg2KFHobaiJqKWowajdqPmpFakx6U4pammGqaLpv2nbqfgqFKoxKk3qamqHKqP
    qwKrdavprFys0K1ErbiuLa6hrxavi7AAsHWw6rFgsdayS7LCszizrrQltJy1E7WKtgG2ebbwt2i34LhZuNG5SrnCuju6tbsu
    u6e8IbybvRW9j74KvoS+/796v/XAcMDswWfB48JfwtvDWMPUxFHEzsVLxcjGRsbDx0HHv8g9yLzJOsm5yjjKt8s2y7bMNcy1
    zTXNtc42zrbPN8+40DnQutE80b7SP9LB00TTxtRJ1MvVTtXR1lXW2Ndc1+DYZNjo2WzZ8dp22vvbgNwF3IrdEN2W3hzeot8p
    36/gNuC94UThzOJT4tvjY+Pr5HPk/OWE5g3mlucf56noMui86Ubp0Opb6uXrcOv77IbtEe2c7ijutO9A78zwWPDl8XLx//KM
    8xnzp/Q09ML1UPXe9m32+/eK+Bn4qPk4+cf6V/rn+3f8B/yY/Sn9uv5L/tz/bf//
    """
}
