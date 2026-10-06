import Foundation
import XCTest
@testable import VUI

final class FontConfigLocaleFaceTests: XCTestCase {
    private let locales = ["", "und", "en", "en_US", "en-GB", "ko_KR", "ja_JP",
        "zh_CN", "zh_TW", "zh_HK", "zh-Hant-TW", "zh-Hans-SG", "sr_Cyrl_RS",
        "sr_Latn_RS", "ar_EG", "th_TH", "he_IL", "fr_CA", "zz_ZZ"]

    private func source(index: Int = 9, overrides: [String: Int]) -> BundledFontSource {
        BundledFontSource(file: "Configured.ttf", faceIndex: index,
            localeFaceIndices: overrides, isItalic: false, weight: nil, weightAxis: nil)
    }

    // Keep an independent reference for the configured source's lookup order.
    private func referenceIndex(_ source: BundledFontSource, locale: Locale) -> Int {
        let language = locale.language.languageCode?.identifier.lowercased()
        let script = locale.language.script?.identifier.lowercased()
        let region = locale.region?.identifier.lowercased()
        var candidates: [String] = []
        func append(_ candidate: String?) {
            guard let candidate, !candidate.isEmpty, !candidates.contains(candidate) else { return }
            candidates.append(candidate)
        }
        append(Locale.canonicalLanguageIdentifier(from: locale.identifier)
            .replacingOccurrences(of: "_", with: "-").lowercased())
        if let language, let script, let region { append("\(language)-\(script)-\(region)") }
        if let language, let script { append("\(language)-\(script)") }
        if let language, let region { append("\(language)-\(region)") }
        append(language)
        return candidates.lazy.compactMap { source.localeFaceIndices[$0] }.first ?? source.faceIndex
    }

    func testEmptyOverridesKeepTheConfiguredIndexForEveryLocale() {
        for index in [0, 1, 9, 0xffff] {
            let source = source(index: index, overrides: [:])
            for identifier in locales {
                XCTAssertEqual(source.faceIndex(for: Locale(identifier: identifier)), index, identifier)
            }
        }
    }

    func testNonemptyOverridesKeepExactScriptRegionAndLanguagePriority() {
        let tables: [[String: Int]] = [
            ["en-us": 1, "en-latn-us": 2, "en-latn": 3, "en": 4],
            ["zh-hant-tw": 1, "zh-hant": 2, "zh-tw": 3, "zh": 4],
            ["sr-cyrl-rs": 1, "sr-cyrl": 2, "sr-rs": 3, "sr": 4],
            ["ko": 1, "ja": 2, "zh-hk": 3, "zh-hant": 4, "zh-hans": 5],
            ["xx-unmatched": 0]
        ]
        for table in tables {
            let source = source(overrides: table)
            for identifier in locales {
                let locale = Locale(identifier: identifier)
                XCTAssertEqual(source.faceIndex(for: locale), referenceIndex(source, locale: locale), identifier)
            }
        }
        XCTAssertEqual(source(overrides: ["en-us": 1, "en": 2]).faceIndex(for: Locale(identifier: "en_US")), 1)
        XCTAssertEqual(source(overrides: ["ko": 0]).faceIndex(for: Locale(identifier: "ko_KR")), 0)
        XCTAssertEqual(source(overrides: ["ja": 2]).faceIndex(for: Locale(identifier: "ko_KR")), 9)
    }

    func testConfiguredSourcesKeepTheOrderedLocaleLookup() {
        for descriptor in BundledFontCatalog.shared.configuration.fontDescriptors.values {
            for source in descriptor.sources {
                for identifier in locales {
                    let locale = Locale(identifier: identifier)
                    XCTAssertEqual(source.faceIndex(for: locale), referenceIndex(source, locale: locale),
                        "\(source.file): \(identifier)")
                }
            }
        }
    }
}
