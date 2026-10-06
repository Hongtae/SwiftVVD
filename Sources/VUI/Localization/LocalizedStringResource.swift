//
//  File: LocalizedStringResource.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

/// A testable counterpart for the localized-resource carrier missing from
/// some Foundation ports.
///
/// Stores the lookup metadata consumed by localized text and routes it through
/// the shared compatibility resolver. Class-based bundles, comments, Codable,
/// and the full default-value and interpolation surfaces remain unsupported.
public struct _LocalizedStringResource: Equatable, ExpressibleByStringLiteral {
    public enum BundleDescription: Equatable, Sendable {
        case main
        case atURL(URL)
    }

    let value: _StringLocalizationValue
    public let table: String?
    public var locale: Locale
    public let bundle: BundleDescription

    public init(stringLiteral value: String) {
        self.init(value)
    }

    public init(
        _ value: String,
        table: String? = nil,
        locale: Locale = .current,
        bundle: BundleDescription = .main
    ) {
        self.init(_StringLocalizationValue(value), table: table, locale: locale, bundle: bundle)
    }

    public init(
        _ value: _StringLocalizationValue,
        table: String? = nil,
        locale: Locale = .current,
        bundle: BundleDescription = .main
    ) {
        self.value = value
        self.table = table
        self.locale = locale
        self.bundle = bundle
    }

    func resolvedAttributedString(locale: Locale? = nil) -> AttributedString {
        value.resolvedAttributedString(
            table: table,
            bundle: resolvedBundle,
            locale: locale ?? self.locale
        )
    }

    func resolvedString() -> String {
        value.resolvedString(table: table, bundle: resolvedBundle, locale: locale)
    }

    private var resolvedBundle: Bundle {
        switch bundle {
        case .main:
            return .main
        case let .atURL(url):
            guard let bundle = Bundle(url: url) else {
                preconditionFailure("Cannot load localization bundle at \(url)")
            }
            return bundle
        }
    }
}

extension LocalizedStringResource {
    /// Resolves a stored resource using the current text environment's locale.
    func resolve(in environment: EnvironmentValues) -> AttributedString {
#if canImport(Darwin)
        var resource = self
        resource.locale = environment.locale
        return AttributedString(localized: resource)
#else
        return resolvedAttributedString(locale: environment.locale)
#endif
    }
}
