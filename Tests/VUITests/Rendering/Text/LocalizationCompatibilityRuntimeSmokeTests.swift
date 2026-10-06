import Foundation
import Testing
@testable import VUI

// XCTest discovery in the current supported Windows toolchain cannot enumerate
// @MainActor test methods. Keep this focused runtime smoke in Swift Testing so
// the compatibility path can be executed without weakening unrelated UI tests.
@Test
func portableLocalizationCompatibilityRuntimeSmoke() throws {
    var interpolation = _StringLocalizationValue.StringInterpolation(
        literalCapacity: 6,
        interpolationCount: 1
    )
    interpolation.appendLiteral("value ")
    interpolation.appendInterpolation(placeholder: .int, specifier: "%lld")
    let value = _StringLocalizationValue(
        stringInterpolation: interpolation
    )

    let resolved = value.resolvedLocalization(
        replacements: [Int64(42)],
        applyReplacementIndexAttribute: true,
        locale: Locale(identifier: "en_US")
    )
    #expect(resolved.string == "value 42")
    #expect(resolved.runs.count == 2)

    let literalRun = try #require(resolved.runs.first)
    #expect(literalRun.text == "value ")
    #expect(literalRun.replacementIndex == nil)
    #expect(literalRun.presentationIntent == nil)

    let replacementRun = try #require(resolved.runs.last)
    #expect(replacementRun.text == "42")
    #expect(replacementRun.replacementIndex == 1)
    #expect(replacementRun.presentationIntent == nil)

    let attributed = value.resolvedAttributedString(
        replacements: [Int64(42)],
        applyReplacementIndexAttribute: true,
        locale: Locale(identifier: "en_US")
    )
    #expect(String(attributed.characters) == "value 42")

    #expect(
        _StringLocalizationValue("greeting").resolvedString(
            bundle: .module,
            locale: Locale(identifier: "en")
        ) == "Hello"
    )

    #expect(
        _StringLocalizationValue("greeting").resolvedString(
            bundle: .module,
            locale: Locale(identifier: "ko")
        ) == "안녕하세요"
    )

    for (language, expected) in [("en", "Hello"), ("ko", "안녕하세요")] {
        let localized = _StringLocalizationValue("greeting").resolvedLocalization(
            bundle: .module, locale: Locale(identifier: language)
        )
        #expect(localized.string == expected)
        #expect(localized.languageIdentifier == language)
        #expect(AnySequence(localized.attributedString().runs).map(\.languageIdentifier) == [language])
    }

    #if !canImport(Darwin)
    let aliasedValue: String.LocalizationValue = "plain"
    #expect(aliasedValue == _StringLocalizationValue("plain"))
    let aliasedResource = LocalizedStringResource(aliasedValue)
    #expect(aliasedResource == _LocalizedStringResource(aliasedValue))
    #endif
}

@Test
func testPortableLocalizedResourceMetadataRuntimeSmoke() throws {
    let literal: _LocalizedStringResource = "portable-resource-missing-key"
    #expect(literal.resolvedString() == "portable-resource-missing-key")
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString + ".bundle")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: url) }

    let info: [String: Any] = [
        "CFBundleIdentifier": "test." + UUID().uuidString,
        "CFBundleDevelopmentRegion": "en",
        "CFBundleLocalizations": ["en", "fr"],
    ]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        .write(to: url.appendingPathComponent("Info.plist"))
    for (language, name) in [("en", "English"), ("fr", "French")] {
        let folder = url.appendingPathComponent(language + ".lproj")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (table, suffix) in [("Localizable", "default"), ("Speech", "speech")] {
            try "\"greeting\" = \"\(name) \(suffix)\";\n"
                .write(to: folder.appendingPathComponent(table + ".strings"),
                       atomically: true, encoding: .utf8)
        }
    }
    _ = try #require(Bundle(url: url))

    let resource = _LocalizedStringResource(
        "greeting", table: "Speech", locale: Locale(identifier: "en_US"),
        bundle: .atURL(url)
    )
    #expect(resource.resolvedString() == "English speech")
    #expect(_LocalizedStringResource(
        "greeting", locale: resource.locale, bundle: resource.bundle
    ).resolvedString() == "English default")
    let mainResource = _LocalizedStringResource(
        "greeting", table: resource.table, locale: resource.locale
    )
    #expect(mainResource.resolvedString() == "greeting")
    #expect(resource != mainResource)
    #expect(resource == _LocalizedStringResource(
        "greeting", table: resource.table, locale: resource.locale, bundle: resource.bundle
    ))

    var french = resource
    french.locale = Locale(identifier: "fr_FR")
    #expect(french.resolvedString() == "French speech")
    #expect(french != resource)
    let overridden = resource.resolvedAttributedString(locale: french.locale)
    #expect(String(overridden.characters) == "French speech")
    #expect(AnySequence(overridden.runs).map(\.languageIdentifier) == ["fr"])
    #expect(resource.locale == Locale(identifier: "en_US"))
    #expect(resource.resolvedString() == "English speech")

#if canImport(Darwin)
    var native = Foundation.LocalizedStringResource(
        "greeting", table: "Speech", locale: resource.locale, bundle: .atURL(url)
    )
    #expect(resource.resolvedString() == String(localized: native))
    native.locale = french.locale
    #expect(french.resolvedString() == String(localized: native))
#else
    #expect(String(localized: resource) == "English speech")
    #expect(String(AttributedString(localized: french).characters) == "French speech")
#endif
}

@Test
func portableLocalizationDevelopmentRegionRuntimeSmoke() throws {
    let cases: [(Any?, String?)] = [
        (nil, nil),
        ("", nil),
        (42, nil),
        ("en", "en"),
        ("ko", "ko")
    ]
    for (developmentRegion, expectedLanguage) in cases {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".bundle")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }

        var info: [String: Any] = ["CFBundleIdentifier": "test." + UUID().uuidString]
        info["CFBundleDevelopmentRegion"] = developmentRegion
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: url.appendingPathComponent("Info.plist"))
        let bundle = try #require(Bundle(url: url))

        let resolved = _StringLocalizationValue("Untranslated").resolvedLocalization(
            table: "Absent",
            bundle: bundle,
            locale: Locale(identifier: "fr")
        )
        #expect(resolved.string == "Untranslated")
        #expect(resolved.languageIdentifier == expectedLanguage)
        #expect(
            AnySequence(resolved.attributedString().runs).map(\.languageIdentifier)
                == [expectedLanguage]
        )
    }

    // Command menu titles classify localized text through the main bundle.
    #expect(!Text("Command Lab").isStyled())
}

@Test
func portableLocalizationPluralRuntimeSmoke() {
    var pluralInterpolation =
        _StringLocalizationValue.StringInterpolation(
            literalCapacity: 7,
            interpolationCount: 1
        )
    pluralInterpolation.appendLiteral("apples ")
    pluralInterpolation.appendInterpolation(
        placeholder: .int,
        specifier: "%lld"
    )
    let plural = _StringLocalizationValue(
        stringInterpolation: pluralInterpolation
    )
    #expect(
        plural.resolvedString(
            replacements: [Int64(1)],
            bundle: .module,
            locale: Locale(identifier: "en")
        ) == "1 apple"
    )
    let englishOther = plural.resolvedLocalization(
        replacements: [Int64(2)],
        applyReplacementIndexAttribute: true,
        bundle: .module,
        locale: Locale(identifier: "en")
    )
    #expect(englishOther.string == "2 apples")
    #expect(englishOther.languageIdentifier == "en")
    #expect(englishOther.runs.count == 1)
    #expect(englishOther.runs.first?.replacementIndex == 1)
    #expect(AnySequence(englishOther.attributedString().runs).map(\.languageIdentifier) == ["en"])

    let koreanOther = plural.resolvedLocalization(
        replacements: [Int64(2)],
        applyReplacementIndexAttribute: true,
        bundle: .module,
        locale: Locale(identifier: "ko")
    )
    #expect(
        koreanOther.string == "사과 2개"
    )
    #expect(koreanOther.runs.count == 1)
    #expect(koreanOther.runs.first?.replacementIndex == 1)
    #expect(koreanOther.languageIdentifier == "ko")
    #expect(AnySequence(koreanOther.attributedString().runs).map(\.languageIdentifier) == ["ko"])
}
