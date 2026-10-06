//
//  File: RBFunctionLibrary+Resources.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBFunctionLibrary {
    // A portable resource library can contain separate compiled modules. The
    // prepared owner keeps all admitted modules independently of Functions.
    final class Resources {
        private struct Key: Hashable {
            let directory: Int
            let name: [UInt16]
        }

        private let selections: [Key: URL]
        private let modules: [URL: Result<PreparedSource, any Error>]
        private let bundleURL: URL

        init(bundle: Bundle, device: GraphicsDevice?) throws {
            let directories = ShaderLibrary.Storage.resourceSubdirectories
            var names = Array(repeating: Set<[UInt16]>(), count: directories.count)
            for (index, directory) in directories.enumerated() {
                for url in bundle.urls(forResourcesWithExtension: "spv", subdirectory: directory) ?? [] {
                    names[index].insert(Array((url as URL).deletingPathExtension().lastPathComponent.utf16))
                }
            }
            // Preserve qualified paths and localized names that the existing
            // Bundle lookup can resolve, including names below a search root.
            if let root = bundle.resourceURL,
               let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) {
                for case let url as URL in files where url.pathExtension.caseInsensitiveCompare("spv") == .orderedSame {
                    let path = Array(url.deletingPathExtension().pathComponents.suffix(files.level))
                    for (index, directory) in directories.enumerated() {
                        let prefix = directory?.split(separator: "/").map(String.init) ?? []
                        guard path.starts(with: prefix), path.count > prefix.count else { continue }
                        let relative = Array(path.dropFirst(prefix.count))
                        names[index].insert(Array(relative.joined(separator: "/").utf16))
                        if relative.first?.hasSuffix(".lproj") == true, relative.count > 1 {
                            names[index].insert(Array(relative.dropFirst().joined(separator: "/").utf16))
                        }
                    }
                }
            }

            var selections: [Key: URL] = [:]
            var modules: [URL: Result<PreparedSource, any Error>] = [:]
            var firstFailure: (any Error)?
            for (index, directory) in directories.enumerated() {
                for units in names[index].sorted(by: { $0.lexicographicallyPrecedes($1) }) {
                    let name = String(decoding: units, as: UTF16.self)
                    guard let url = bundle.url(forResource: name, withExtension: "spv", subdirectory: directory) else { continue }
                    let key = Key(directory: index, name: units)
                    let identity = url.standardizedFileURL
                    if modules[identity] != nil {
                        selections[key] = identity
                        continue
                    }
                    guard let data = try? Data(contentsOf: url) else { continue }
                    selections[key] = identity
                    let prepared = Result {
                        guard let shader = VVD.SPIRVModule(data: data, name: url.lastPathComponent),
                              shader.validate() else {
                            throw ShaderLibrary.BackendError.invalidSPIRV(url.lastPathComponent)
                        }
                        guard shader.functions.contains(where: { $0.stage == .fragment }) else {
                            throw ShaderLibrary.BackendError.invalidStage(url.lastPathComponent,
                                String(describing: shader.functions.map(\.stage)))
                        }
                        return try RBFunctionLibrary.prepareSource(shader, device: device, name: url.lastPathComponent)
                    }
                    modules[identity] = prepared
                    if case let .failure(error) = prepared, firstFailure == nil { firstFailure = error }
                }
            }
            let hasPreparedSource = modules.values.contains {
                if case .success = $0 { return true }
                return false
            }
            guard hasPreparedSource else {
                throw firstFailure ?? ShaderLibrary.BackendError.resourceNotFound("default", bundle.bundleURL)
            }
            self.selections = selections
            self.modules = modules
            self.bundleURL = bundle.bundleURL
        }

        func source(named name: String, usage: Shader.UsageType) throws -> PreparedSource {
            for directory in ShaderLibrary.Storage.resourceSubdirectories.indices {
                for resource in ShaderLibrary.Storage.resourceNames(named: name, usage: usage) {
                    if let url = selections[Key(directory: directory, name: Array(resource.utf16))],
                       let prepared = modules[url] {
                        return try prepared.get()
                    }
                }
            }
            throw ShaderLibrary.BackendError.resourceNotFound(name, bundleURL)
        }
    }
}
