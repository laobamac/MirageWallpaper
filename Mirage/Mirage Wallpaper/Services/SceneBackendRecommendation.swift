//
//  SceneBackendRecommendation.swift
//  Mirage Wallpaper
//
//  Created on 2026/12/31.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import Foundation

struct SceneBackendRecommendation {
    private let defaults: UserDefaults
    private let release: String
    private let shownKey = "Mirage.SceneBackend.RecommendedRelease"
    private let declinedKey = "Mirage.SceneBackend.DeclinedMetal"

    init(defaults: UserDefaults = .standard, bundle: Bundle = .main) {
        self.defaults = defaults
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        release = "\(version) (\(build))"
    }

    func shouldPresent(selection: SceneBackend?) -> Bool {
        selection == nil && !defaults.bool(forKey: declinedKey) && defaults.string(forKey: shownKey) != release
    }

    func didPresent() { defaults.set(release, forKey: shownKey) }
    func decline() { defaults.set(true, forKey: declinedKey) }
}
