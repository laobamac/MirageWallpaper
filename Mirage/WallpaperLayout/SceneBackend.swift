//
//  SceneBackend.swift
//  Mirage Wallpaper
//
//  Created on 2026/12/31.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import Foundation

enum SceneBackend: String, CaseIterable, Codable, Sendable {
    case vulkan
    case metal

    init(storedValue: String?) {
        self = storedValue.flatMap(Self.init(rawValue:)) ?? .vulkan
    }

    init(from decoder: Decoder) throws {
        self.init(storedValue: try? decoder.singleValueContainer().decode(String.self))
    }

    var wallpaperExecutable: String { self == .metal ? "SceneWallpaperMetal" : "SceneWallpaper" }
    var bakerExecutable: String { self == .metal ? "SceneBakerMetal" : "SceneBaker" }
    var libraryName: String { self == .metal ? "libMirageSceneMetal.dylib" : "libMirageSceneSaver.dylib" }

    func libraryURL(in contents: URL) -> URL {
        contents.appendingPathComponent("Frameworks/\(libraryName)")
    }

    static func supportsBoth(in bundle: Bundle) -> Bool {
        guard bundle.object(forInfoDictionaryKey: "MirageSceneRuntimeABI") as? Int == 2,
              bundle.object(forInfoDictionaryKey: "MirageSceneBackend") as? String == vulkan.rawValue,
              let backends = bundle.object(forInfoDictionaryKey: "MirageSceneBackends") as? [String]
        else { return false }
        return backends == allCases.map(\.rawValue)
    }
}
