import Foundation
import XCTest
import VVD
@testable import VUI

final class FontResourceFailureTests: XCTestCase {
    private func fixture(valid: Bool = true) throws -> (FontResourceCatalog, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("font-failure-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let configuration = try FontFallbackConfiguration(data: Data("""
        {"version":2,"fonts":{
          "Primary":{"sources":[{"file":"Font.ttf","faceIndex":0,"weight":400}],"syntheticWeight":false},
          "Terminal":{"sources":[{"file":"Font.ttf","faceIndex":0,"weight":400}],"syntheticWeight":false}
        },"defaultLocale":"en",
          "designs":{"default":{"systemFont":"Primary","locales":{"en":["Primary"]}}},
          "missingGlyphFont":"Terminal"}
        """.utf8))
        let url = directory.appendingPathComponent("Font.ttf")
        if valid {
            try FileManager.default.copyItem(at: BundledFontCatalog.shared.resources.resourceDirectory
                .appendingPathComponent("Roboto/Roboto-VariableFont_wdth,wght.ttf"), to: url)
        } else {
            try Data([0]).write(to: url)
        }
        return (FontResourceCatalog(configuration: configuration, resourceDirectory: directory), url)
    }

    private func withApp(_ body: (FontFailureAppContext) throws -> Void) rethrows {
        let previous = appContext
        let app = FontFailureAppContext()
        appContext = app
        defer { appContext = previous }
        try body(app)
    }

    private func font(_ resource: BundledFontResource,
                      mode: VUI.Font.RenderingMode = .vector()) -> VUI.Font {
        VUI.Font(typefaceProvider: BundledFontProvider(resource: resource, size: 17,
            weight: .regular, renderingMode: mode))
    }

    func testLoadFailureRejectsTheFileAndOtherExistingResourceHandles() throws {
        let (catalog, url) = try fixture()
        let first = try XCTUnwrap(catalog.resource(file: "Font.ttf", index: 0))
        let second = try XCTUnwrap(catalog.resource(file: "Font.ttf", index: 1))
        let identity = Set([first, second])
        try FileManager.default.removeItem(at: url)
        withApp { app in
            XCTAssertNil(font(first).typeface(forContext: SceneResources(), dpi: 72))
            XCTAssertNil(catalog.resource(file: "Font.ttf", index: 0))
            XCTAssertNil(catalog.resource(file: "Font.ttf", index: 1))
            let lookups = app.dataLookups
            XCTAssertNil(font(second).typeface(forContext: SceneResources(), dpi: 72))
            XCTAssertEqual(app.dataLookups, lookups)
        }
        XCTAssertTrue(identity.contains(first))
        XCTAssertEqual(first, BundledFontResource(url: url, faceIndex: 0))
    }

    func testInvalidFaceDoesNotRejectOtherMembersOfTheFile() throws {
        let (catalog, _) = try fixture()
        let invalid = try XCTUnwrap(catalog.resource(file: "Font.ttf", index: 0xffff))
        withApp { _ in
            XCTAssertNil(font(invalid).typeface(forContext: SceneResources(), dpi: 72))
            XCTAssertNil(catalog.resource(file: "Font.ttf", index: 0xffff))
            let valid = catalog.resource(file: "Font.ttf", index: 0)
            XCTAssertNotNil(valid)
            XCTAssertNotNil(valid.flatMap { font($0).typeface(forContext: SceneResources(), dpi: 72) })
        }
    }

    func testCachedTypefaceSurvivesSourceFailureInAnotherContext() throws {
        let (catalog, url) = try fixture()
        let resource = try XCTUnwrap(catalog.resource(file: "Font.ttf", index: 0))
        try withApp { app in
            let context = SceneResources()
            let request = font(resource)
            let first = try XCTUnwrap(request.typeface(forContext: context, dpi: 72) as? VectorTypeface)
            try FileManager.default.removeItem(at: url)
            app.data.removeAll()
            XCTAssertNil(request.typeface(forContext: SceneResources(), dpi: 72))
            XCTAssertNil(catalog.resource(file: "Font.ttf", index: 0))
            let cached = try XCTUnwrap(request.typeface(forContext: context, dpi: 72) as? VectorTypeface)
            XCTAssertTrue(first === cached)
            XCTAssertNotNil(cached.glyph(for: "A"))
        }
    }

    func testDeviceAndVariationFailuresDoNotRejectTheResource() throws {
        let (catalog, _) = try fixture()
        let resource = try XCTUnwrap(catalog.resource(file: "Font.ttf", index: 0))
        withApp { _ in
            XCTAssertNil(font(resource, mode: .bitmap()).typeface(forContext: SceneResources(), dpi: 72))
            let badVariation = VUI.Font(typefaceProvider: BundledFontProvider(resource: resource,
                size: 17, weight: .regular, renderingMode: .vector(),
                variations: [.init(tag: 0x77676874, value: .nan)]))
            XCTAssertNil(badVariation.typeface(forContext: SceneResources(), dpi: 72))
            XCTAssertNotNil(catalog.resource(file: "Font.ttf", index: 0))
            XCTAssertNotNil(font(resource).typeface(forContext: SceneResources(), dpi: 72))
        }
    }

    func testDeferredFailureUsesTheNextFaceForGlyphsAndLineMetrics() throws {
        let (badCatalog, _) = try fixture(valid: false)
        let (goodCatalog, _) = try fixture()
        let badResource = try XCTUnwrap(badCatalog.resource(file: "Font.ttf", index: 0))
        let goodResource = try XCTUnwrap(goodCatalog.resource(file: "Font.ttf", index: 0))
        try withApp { app in
            let context = SceneResources()
            let bad = DeferredTypeface(font: font(badResource), context: context, dpi: 72, identifier: "bad")
            let good = DeferredTypeface(font: font(goodResource), context: context, dpi: 72, identifier: "good")
            let wrappedBad = ShapingFeatureTypeface(bad, features: [])
            let reference = try XCTUnwrap(font(goodResource).typeface(forContext: context, dpi: 72))
            for text in ["A", "\tA\nB", "\u{200d}A", "\u{10ffff}"] {
                let failed = ResolvedTextSource(runs: [.text([wrappedBad, good, TerminalFallbackTypeface(bad)], text)],
                    scaleFactor: 1, drawMissingGlyphs: true).makeGlyphs()
                let expected = ResolvedTextSource(runs: [.text([reference], text)],
                    scaleFactor: 1, drawMissingGlyphs: true).makeGlyphs()
                XCTAssertEqual(failed.map(\.width), expected.map(\.width), text)
                XCTAssertEqual(failed.map(\.ascender), expected.map(\.ascender), text)
                XCTAssertEqual(failed.map(\.descender), expected.map(\.descender), text)
                XCTAssertEqual(failed.flatMap(\.glyphs).map(\.glyphIndex),
                               expected.flatMap(\.glyphs).map(\.glyphIndex), text)
            }
            XCTAssertNil(badCatalog.resource(file: "Font.ttf", index: 0))
            let lookups = app.dataLookups
            XCTAssertFalse(bad.resolveIfNeeded())
            XCTAssertEqual(app.dataLookups, lookups)
            let cascade = TypefaceCascade(ordinaryFaces: [bad, good], missingGlyphFace: nil)
            XCTAssertEqual(cascade.runFaces.count, 1)
            XCTAssertTrue(cascade.runFaces[0].resolveIfNeeded())
        }
    }

    func testMetadataFailureIsSharedWithResourceSelection() throws {
        let (catalog, _) = try fixture(valid: false)
        XCTAssertNotNil(catalog.resource(file: "Font.ttf", index: 0))
        XCTAssertNil(catalog.face(file: "Font.ttf", index: 0))
        XCTAssertNil(catalog.resource(file: "Font.ttf", index: 0))
        XCTAssertNotNil(catalog.resource(file: "Font.ttf", index: 1))
    }

    func testResourceHandleDoesNotRetainCatalogOrMetadataSnapshots() throws {
        weak var releasedCatalog: FontResourceCatalog?
        weak var releasedFace: FontResourceCatalog.Face?
        var resource: BundledFontResource?
        do {
            let (catalog, _) = try fixture()
            let face = try XCTUnwrap(catalog.face(file: "Font.ttf", index: 0))
            releasedCatalog = catalog
            releasedFace = face
            resource = face.resource
        }
        XCTAssertNil(releasedCatalog)
        XCTAssertNil(releasedFace)
        XCTAssertNotNil(resource)
        XCTAssertTrue(resource?.state?.isAvailable(for: 0) == true)
    }
}

private final class FontFailureAppContext: AppContext {
    var graphicsDeviceContext: GraphicsDeviceContext? { nil }
    var audioDeviceContext: AudioDeviceContext? { nil }
    var appWindowsController: AppWindowsController? { nil }
    var data: [URL: any DataProtocol] = [:]
    var dataLookups = 0
    func resourceData(forURL url: URL) -> (any DataProtocol)? {
        dataLookups += 1
        return data[url]
    }
    func setResource(data: (any DataProtocol)?, forURL url: URL) { self.data[url] = data }
}
