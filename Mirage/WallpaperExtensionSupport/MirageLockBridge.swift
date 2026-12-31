//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import CryptoKit
import Foundation

enum MirageLockBridge {
    private static let hostIdentifier: String = {
        switch Bundle.main.bundleIdentifier {
        case "cn.laobamac.Mirage", "cn.laobamac.Mirage.WallpaperExtension":
            return "cn.laobamac.Mirage"
        default:
            return "cn.laobamac.Mirage.Development"
        }
    }()
    static let groupID = "group." + hostIdentifier
    private static let notificationPrefix = hostIdentifier + ".dynamicLockScreen"
    static let configurationName = "dynamic-lock-screen.json"
    static let probeNotification = notificationPrefix + ".probe"
    static let statusNotification = notificationPrefix + ".status"
    static let configurationNotification = notificationPrefix + ".configurationChanged"
    static let previewNotification = notificationPrefix + ".previewChanged"
    static let desktopFallbackNotification = notificationPrefix + ".desktopFallbackChanged"
    static let lockedNotification = notificationPrefix + ".locked"
    static let unlockedNotification = notificationPrefix + ".unlocked"
    static let desktopReadyNotification = notificationPrefix + ".desktopReady"
    static let wakeNotification = notificationPrefix + ".wake"
    static let sleepNotification = notificationPrefix + ".sleep"
    static let desktopHandoffTimeout: TimeInterval = 4

    static func containerURL() throws -> URL {
        guard let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) else {
            throw failure("Shared container is unavailable")
        }
        return url
    }

    static func failure(_ message: String) -> NSError {
        NSError(domain: "MirageWallpaperExtension", code: 10,
                userInfo: [NSLocalizedDescriptionKey: message])
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func normalizedPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    static let fingerprintFilePaths = [
        "Contents/Info.plist", "Contents/MacOS/MirageWallpaperExtension",
        "Contents/Frameworks/libMirageSceneSaver.dylib",
        "Contents/Frameworks/libMirageSceneMetal.dylib",
        "Contents/Frameworks/libMoltenVK.dylib",
        "Contents/Resources/scene-runtime.json"
    ]

    static func fingerprint(at extensionURL: URL) throws -> String {
        let fm = FileManager.default
        guard let bundle = Bundle(url: extensionURL),
              SceneBackend.supportsBoth(in: bundle) else {
            throw failure("Wallpaper extension runtime is incompatible")
        }
        var hasher = SHA256()
        for path in fingerprintFilePaths.prefix(2) {
            hasher.update(data: Data(path.utf8))
            hasher.update(data: try Data(contentsOf: extensionURL.appendingPathComponent(path), options: .mappedIfSafe))
        }
        let contents = extensionURL.appendingPathComponent("Contents", isDirectory: true)
        var directory: ObjCBool = false
        guard fm.fileExists(atPath: contents.appendingPathComponent("Resources/assets").path,
                            isDirectory: &directory), directory.boolValue else {
            throw failure("Wallpaper extension scene resources are missing")
        }
        for path in fingerprintFilePaths.dropFirst(2) {
            hasher.update(data: Data(path.dropFirst("Contents/".count).utf8))
            hasher.update(data: try Data(contentsOf: extensionURL.appendingPathComponent(path), options: .mappedIfSafe))
        }
        let signature = extensionURL.appendingPathComponent("Contents/_CodeSignature/CodeResources")
        if fm.fileExists(atPath: signature.path) {
            hasher.update(data: try Data(contentsOf: signature, options: .mappedIfSafe))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func runtimeDirectory(in container: URL) -> URL {
        container.appendingPathComponent("DynamicLockScreen/Runtime", isDirectory: true)
    }

    private static func desktopHandoffURL(in container: URL) -> URL {
        runtimeDirectory(in: container).appendingPathComponent("desktop-handoff.json")
    }

    static func beginDesktopHandoff(in container: URL) throws {
        try FileManager.default.createDirectory(at: runtimeDirectory(in: container), withIntermediateDirectories: true)
        let deadline = Date().addingTimeInterval(desktopHandoffTimeout)
        try JSONEncoder().encode(deadline).write(to: desktopHandoffURL(in: container), options: .atomic)
    }

    static func desktopHandoffRemaining(in container: URL) -> TimeInterval? {
        guard let data = try? Data(contentsOf: desktopHandoffURL(in: container)),
              let deadline = try? JSONDecoder().decode(Date.self, from: data) else { return nil }
        let remaining = deadline.timeIntervalSinceNow
        return remaining > 0 && remaining <= desktopHandoffTimeout ? remaining : nil
    }

    static func endDesktopHandoff(in container: URL) {
        try? FileManager.default.removeItem(at: desktopHandoffURL(in: container))
    }

    static func readProbe(in container: URL) throws -> MirageLockProbe {
        try JSONDecoder().decode(MirageLockProbe.self, from: Data(contentsOf:
            runtimeDirectory(in: container).appendingPathComponent("probe.json")))
    }

    static func writeProbe(_ probe: MirageLockProbe, in container: URL) throws {
        let directory = runtimeDirectory(in: container)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(probe).write(to: directory.appendingPathComponent("probe.json"), options: .atomic)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where file.lastPathComponent.hasPrefix("status-") {
            if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               date < Date().addingTimeInterval(-86_400) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    static func readReports(in container: URL) -> [MirageLockReport] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: runtimeDirectory(in: container), includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix("status-") }.compactMap {
            guard let data = try? Data(contentsOf: $0) else { return nil }
            return try? JSONDecoder().decode(MirageLockReport.self, from: data)
        }
    }

    static func post(_ name: String) {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(name as CFString), nil, nil, true)
    }
}

struct MirageLockProbe: Codable, Equatable {
    let id: UUID
    let createdAt: Date
    let configurationDigest: String

    init(configurationData: Data) {
        id = UUID()
        createdAt = Date()
        configurationDigest = MirageLockBridge.digest(configurationData)
    }
}

struct MirageLockReport: Codable {
    let probeID: UUID
    let instanceID: UUID
    let processID: Int32
    let extensionPath: String
    let fingerprint: String
    let version: String
    let configurationDigest: String?
    let settingsReady: Bool
    let readyDisplayIDs: [UInt32]
    let error: String?

    func matches(_ probe: MirageLockProbe, extensionURL: URL, fingerprint expected: String) -> Bool {
        probeID == probe.id && fingerprint == expected
            && extensionPath == MirageLockBridge.normalizedPath(extensionURL)
            && configurationDigest == probe.configurationDigest
    }

    func write(in container: URL) throws {
        let url = MirageLockBridge.runtimeDirectory(in: container)
            .appendingPathComponent("status-\(instanceID.uuidString).json")
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
        MirageLockBridge.post(MirageLockBridge.statusNotification)
    }
}
