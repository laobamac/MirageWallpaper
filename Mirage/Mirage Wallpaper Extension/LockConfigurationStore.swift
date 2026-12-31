//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import Foundation

enum MirageLockAnyValue: Codable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: MirageLockAnyValue])
    case array([MirageLockAnyValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null; return }
        if let value = try? container.decode(Bool.self) { self = .bool(value); return }
        if let value = try? container.decode(Double.self) { self = .number(value); return }
        if let value = try? container.decode(String.self) { self = .string(value); return }
        if let value = try? container.decode([String: MirageLockAnyValue].self) { self = .object(value); return }
        self = .array(try container.decode([MirageLockAnyValue].self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    var foundationValue: Any {
        switch self {
        case .string(let value): return value
        case .number(let value): return value
        case .bool(let value): return value
        case .object(let value): return value.mapValues { $0.foundationValue }
        case .array(let value): return value.map(\.foundationValue)
        case .null: return NSNull()
        }
    }
}

struct MirageLockDisplayConfiguration: Codable, Equatable {
    let displayID: UInt32
    let wallpaperID: String
    let title: String
    let kind: String
    let renderDirectory: String
    let entryPath: String
    var previewPath: String?
    var desktopFallbackPath: String?
    let rawProperties: [String: MirageLockAnyValue]
    let fps: Int
    let fillMode: String
    var blurPortraitImages: Bool? = nil
    var position: WallpaperPosition? = nil
    let loadFromMemory: Bool?
    var sceneBackend: SceneBackend? = nil
    var renderedPreviewPath: String? = nil
    var displayKey: String? = nil
    var speed: Float? = nil
    var colorAdjustment: WallpaperColorAdjustment? = nil
    var scriptStorage: [String: String]? = nil
    var runtimeRevision: UUID? = nil
    var assetOverlayDirectories: [String]? = nil
    var webTrusted: Bool? = nil

    var playbackSpeed: Float {
        guard let speed, speed.isFinite, speed > 0 else { return 1 }
        return speed
    }

    var renderIdentity: String {
        var value = self
        value.previewPath = nil
        value.renderedPreviewPath = nil
        value.desktopFallbackPath = nil
        value.runtimeRevision = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(value)).map(MirageLockBridge.digest) ?? ""
    }
}

struct MirageLockConfiguration: Codable {
    let version: Int
    let enabled: Bool?
    let displays: [String: MirageLockDisplayConfiguration]

    func display(for displayID: UInt32?, displayKey: String? = nil,
                 selectedKey: String? = nil, isPreview: Bool = false) -> MirageLockDisplayConfiguration? {
        let selected = selectedKey.flatMap { displays[$0] }
        if isPreview, let selected { return selected }
        let byID = displayID.flatMap { displays["display-\($0)"] }
        let byDisplayID: (MirageLockDisplayConfiguration, MirageLockDisplayConfiguration) -> Bool = {
            $0.displayID < $1.displayID
        }
        if let displayKey {
            if let byID, byID.displayKey == displayKey { return byID }
            if let byKey = displays.values.filter({ $0.displayKey == displayKey }).min(by: byDisplayID) { return byKey }
        }
        if let byID, displayKey == nil || byID.displayKey == nil { return byID }
        return selected ?? displays.values.min(by: byDisplayID)
    }
}


struct MirageLockRuntimeIdentity {
    static let current = Self()
    let path: String
    let fingerprint: String
    let version: String

    private init() {
        path = MirageLockBridge.normalizedPath(Bundle.main.bundleURL)
        fingerprint = (try? MirageLockBridge.fingerprint(at: Bundle.main.bundleURL)) ?? ""
        version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
    }
}

final class MirageLockConfigurationStore {
    static let shared = MirageLockConfigurationStore()
    private let lock = NSLock()
    private let containerURL: URL?
    private var stored: (configuration: MirageLockConfiguration, data: Data)?

    init(containerURL: URL? = nil) {
        self.containerURL = containerURL
    }

    func load() throws -> (configuration: MirageLockConfiguration, data: Data) {
        lock.lock()
        defer { lock.unlock() }
        let container = try containerURL ?? MirageLockBridge.containerURL()
        let data = try Data(contentsOf: container.appendingPathComponent(MirageLockBridge.configurationName))
        if let stored, stored.data == data { return stored }
        let configuration = try JSONDecoder().decode(MirageLockConfiguration.self, from: data)
        guard (1...2).contains(configuration.version), !configuration.displays.isEmpty,
              configuration.displays.values.allSatisfy({
                  $0.kind == "image" || $0.kind == "video" || $0.kind == "scene" || ($0.kind == "web" && $0.webTrusted == true)
              }) else {
            throw MirageLockBridge.failure("Unsupported lock screen configuration")
        }
        let result = (configuration, data)
        stored = result
        return result
    }

    var lastKnownConfiguration: MirageLockConfiguration? {
        lock.lock()
        defer { lock.unlock() }
        return stored?.configuration
    }
}
