//
//  DesktopWallpaperStore.swift
//  Mirage Wallpaper
//
//  Created by 王孝慈 on 2026/11/5.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import AppKit

struct DesktopWallpaperOptions: Codable {
    var scaling: Int?
    var allowClipping: Bool?
    var fillColor: Data?

    init(_ options: [NSWorkspace.DesktopImageOptionKey: Any]) {
        scaling = (options[.imageScaling] as? NSNumber)?.intValue
        allowClipping = (options[.allowClipping] as? NSNumber)?.boolValue
        if let color = options[.fillColor] as? NSColor {
            fillColor = try? NSKeyedArchiver.archivedData(
                withRootObject: color, requiringSecureCoding: true)
        }
    }

    var workspaceOptions: [NSWorkspace.DesktopImageOptionKey: Any] {
        var result: [NSWorkspace.DesktopImageOptionKey: Any] = [:]
        if let scaling { result[.imageScaling] = scaling }
        if let allowClipping { result[.allowClipping] = allowClipping }
        if let fillColor,
           let color = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: fillColor) {
            result[.fillColor] = color
        }
        return result
    }

    func matches(_ options: [NSWorkspace.DesktopImageOptionKey: Any]) -> Bool {
        let current = DesktopWallpaperOptions(options)
        guard scaling == current.scaling, allowClipping == current.allowClipping else { return false }
        return workspaceOptions[.fillColor] as? NSColor == current.workspaceOptions[.fillColor] as? NSColor
    }
}

struct DesktopWallpaperBackup: Codable {
    let url: URL
    let options: DesktopWallpaperOptions?
    let encodedOptions: Data?
}

struct DesktopWallpaperStore {
    private static let managedDisplaySpaces: (() -> [[String: Any]]?)? = {
        guard let process = dlopen(nil, RTLD_LAZY) else { return nil }
        defer { dlclose(process) }
        guard let connection = dlsym(process, "CGSMainConnectionID"),
              let copySpaces = dlsym(process, "CGSCopyManagedDisplaySpaces") else { return nil }
        let mainConnection = unsafeBitCast(connection, to: (@convention(c) () -> Int32).self)
        let spaces = unsafeBitCast(copySpaces, to: (@convention(c) (Int32) -> Unmanaged<CFArray>?).self)
        return { spaces(mainConnection())?.takeRetainedValue() as? [[String: Any]] }
    }()

    struct Picture: Equatable {
        let url: URL
        let encodedOptions: Data?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.url == rhs.url && DesktopWallpaperStore.equalOptions(lhs.encodedOptions, rhs.encodedOptions)
        }

        var options: DesktopWallpaperOptions? {
            guard let encodedOptions,
                  let object = try? PropertyListSerialization.propertyList(
                    from: encodedOptions, format: nil) as? [String: Any],
                  let values = object["values"] as? [String: Any],
                  let placement = values["placement"] as? [String: Any],
                  let picker = placement["picker"] as? [String: Any],
                  let selected = picker["_0"] as? [String: Any],
                  selected["id"] as? String == "Crop",
                  let colorValue = values["color"] as? [String: Any],
                  let colorCase = colorValue["color"] as? [String: Any],
                  let colorPayload = colorCase["_0"] as? [String: Any],
                  let color = colorPayload["color"] as? [String: Any],
                  let components = color["components"] as? [CGFloat],
                  let spaceData = color["colorSpace"] as? Data,
                  let spaceName = try? PropertyListSerialization.propertyList(
                    from: spaceData, format: nil) as? String,
                  let space = CGColorSpace(name: spaceName as CFString),
                  components.count == space.numberOfComponents + 1,
                  let cgColor = CGColor(colorSpace: space, components: components),
                  let nsColor = NSColor(cgColor: cgColor) else { return nil }
            return DesktopWallpaperOptions([
                .imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue,
                .allowClipping: true,
                .fillColor: nsColor
            ])
        }
    }

    static var location: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Application Support/com.apple.wallpaper/Store/Index.plist")
    }

    private let root: [String: Any]
    let referencedURLs: Set<URL>?

    init?(data: Data) {
        guard let root = try? PropertyListSerialization.propertyList(
            from: data, format: nil) as? [String: Any],
              ["Displays", "Spaces", "SystemDefault", "AllSpacesAndDisplays"].contains(where: {
                  root[$0] is [String: Any]
              }), ["Displays", "Spaces", "SystemDefault", "AllSpacesAndDisplays"].allSatisfy({
                  Self.isUnset(root[$0]) || root[$0] is [String: Any]
              }) else { return nil }
        self.root = root
        var references: Set<URL> = []
        var complete = true
        Self.collectReferences(root, into: &references, complete: &complete)
        referencedURLs = complete ? references : nil
    }

    static func read() -> Self? {
        guard let data = try? Data(contentsOf: location) else { return nil }
        return Self(data: data)
    }

    static func activeSpace(for displayUUID: String) -> String? {
        guard let displays = managedDisplaySpaces?() else { return nil }
        let display = displays.first {
            ($0["Display Identifier"] as? String)?.caseInsensitiveCompare(displayUUID) == .orderedSame
        } ?? displays.first { $0["Display Identifier"] as? String == "Main" }
        return (display?["Current Space"] as? [String: Any])?["uuid"] as? String
    }

    func picture(for displayUUID: String, in space: String?) -> Picture? {
        guard let desktops = desktops(for: displayUUID, in: space) else { return nil }
        let pictures = desktops.compactMap(Self.picture)
        guard pictures.count == desktops.count, let first = pictures.first,
              pictures.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    func hasDesktopSlot(for displayUUID: String, in space: String?) -> Bool {
        desktops(for: displayUUID, in: space) != nil
    }

    func usesMirageExtension(for displayUUID: String, in space: String?) -> Bool {
        guard let desktops = desktops(for: displayUUID, in: space) else { return false }
        return desktops.allSatisfy { desktop in
            guard let choice = Self.singleChoice(desktop),
                  let provider = choice["Provider"] as? String else { return false }
            return provider == "cn.laobamac.Mirage.WallpaperExtension"
                || provider == "cn.laobamac.Mirage.Development.WallpaperExtension"
        }
    }

    func matches(_ url: URL, for displayUUID: String, in space: String?) -> Bool {
        guard let desktops = desktops(for: displayUUID, in: space) else { return false }
        return desktops.allSatisfy {
            Self.picture($0)?.url == url.resolvingSymlinksInPath()
        }
    }

    func matches(_ backup: DesktopWallpaperBackup, for displayUUID: String, in space: String?) -> Bool {
        guard matches(backup.url, for: displayUUID, in: space),
              let desktops = desktops(for: displayUUID, in: space) else { return false }
        return desktops.allSatisfy {
            Self.equalOptions(Self.picture($0)?.encodedOptions, backup.encodedOptions)
        }
    }

    private static func equalOptions(_ lhs: Data?, _ rhs: Data?) -> Bool {
        if lhs == rhs { return true }
        guard let lhs, let rhs,
              let left = try? PropertyListSerialization.propertyList(from: lhs, format: nil) as? NSDictionary,
              let right = try? PropertyListSerialization.propertyList(from: rhs, format: nil) as? NSDictionary
        else { return false }
        return left.isEqual(right)
    }

    private static func isUnset(_ value: Any?) -> Bool {
        value == nil || value as? String == "$null"
    }

    private static func desktopSlot(_ value: Any?) -> [String: Any]? {
        guard let slot = value as? [String: Any] else { return nil }
        if slot["Type"] as? String == "idle",
           slot["Idle"] is [String: Any],
           isUnset(slot["Desktop"]),
           isUnset(slot["Linked"]) {
            return nil
        }
        return slot
    }

    private func desktops(for displayUUID: String, in spaceID: String?) -> [[String: Any]]? {
        if let spaceID {
            let space = (root["Spaces"] as? [String: Any])?[spaceID] as? [String: Any]
            let spaceDisplays = space?["Displays"] as? [String: Any]
            let rootDisplays = root["Displays"] as? [String: Any]
            guard let slot = Self.desktopSlot(root["AllSpacesAndDisplays"])
                ?? Self.desktopSlot(spaceDisplays?[displayUUID])
                ?? Self.desktopSlot(space?["Default"])
                ?? Self.desktopSlot(rootDisplays?[displayUUID])
                ?? Self.desktopSlot(root["SystemDefault"]),
                let desktop = slot["Desktop"] as? [String: Any] else { return nil }
            return [desktop]
        }
        var slots: [[String: Any]] = []
        if let shared = Self.desktopSlot(root["AllSpacesAndDisplays"]) {
            slots.append(shared)
        } else if let shared = root["AllSpacesAndDisplays"] as? String, shared != "$null" {
            return nil
        }
        if let displays = root["Displays"] as? [String: Any],
           let display = Self.desktopSlot(displays[displayUUID]) {
            slots.append(display)
        }
        if let spaces = root["Spaces"] as? [String: Any] {
            for key in spaces.keys.sorted() {
                guard let space = spaces[key] as? [String: Any] else { return nil }
                if let displays = space["Displays"] as? [String: Any],
                   let display = Self.desktopSlot(displays[displayUUID]) {
                    slots.append(display)
                } else if let fallback = Self.desktopSlot(space["Default"]) {
                    slots.append(fallback)
                }
            }
        }
        if slots.isEmpty, let fallback = Self.desktopSlot(root["SystemDefault"]) {
            slots.append(fallback)
        }
        let desktops = slots.compactMap { $0["Desktop"] as? [String: Any] }
        guard desktops.count == slots.count, !desktops.isEmpty else { return nil }
        return desktops
    }

    private static func singleChoice(_ desktop: [String: Any]) -> [String: Any]? {
        guard let content = desktop["Content"] as? [String: Any],
              isUnset(content["Shuffle"]),
              let choices = content["Choices"] as? [[String: Any]], choices.count == 1 else { return nil }
        return choices.first
    }

    private static func picture(_ desktop: [String: Any]) -> Picture? {
        guard let choice = singleChoice(desktop),
              choice["Provider"] as? String == "com.apple.wallpaper.choice.image",
              let references = imageReferences(choice),
              let url = references.picture else { return nil }
        let content = desktop["Content"] as? [String: Any]
        return Picture(url: url, encodedOptions: content?["EncodedOptionValues"] as? Data)
    }

    private static func imageReferences(_ choice: [String: Any]) -> (urls: Set<URL>, picture: URL?)? {
        var urls: Set<URL> = []
        var fileCount = 0
        if let value = choice["Files"] {
            guard let files = value as? [[String: Any]] else { return nil }
            fileCount = files.count
            for file in files {
                guard let relative = file["relative"] as? String,
                      let url = fileURL(relative) else { return nil }
                urls.insert(url)
            }
        }
        if let value = choice["Configuration"] {
            guard let data = value as? Data,
                  let configuration = try? PropertyListSerialization.propertyList(
                    from: data, format: nil) as? [String: Any],
                  configuration["type"] == nil || configuration["type"] as? String == "imageFile"
            else { return nil }
            if let value = configuration["url"] {
                guard let location = value as? [String: Any],
                      let relative = location["relative"] as? String,
                      let url = fileURL(relative) else { return nil }
                urls.insert(url)
            }
        }
        guard !urls.isEmpty else { return nil }
        return (urls, fileCount <= 1 && urls.count == 1 ? urls.first : nil)
    }

    private static func fileURL(_ value: String) -> URL? {
        if value.hasPrefix("/") { return URL(fileURLWithPath: value).resolvingSymlinksInPath() }
        guard let url = URL(string: value), url.isFileURL, url.path.hasPrefix("/") else { return nil }
        return url.resolvingSymlinksInPath()
    }

    private static func collectReferences(_ value: Any, into urls: inout Set<URL>,
                                          complete: inout Bool) {
        if let dictionary = value as? [String: Any] {
            if dictionary["Provider"] as? String == "com.apple.wallpaper.choice.image" {
                guard let references = imageReferences(dictionary)
                else { complete = false; return }
                urls.formUnion(references.urls)
            }
            for (key, nested) in dictionary where key != "EncodedOptionValues" {
                collectReferences(nested, into: &urls, complete: &complete)
            }
        } else if let array = value as? [Any] {
            for nested in array { collectReferences(nested, into: &urls, complete: &complete) }
        } else if let data = value as? Data {
            if data.isEmpty { return }
            if let nested = try? PropertyListSerialization.propertyList(from: data, format: nil) {
                collectReferences(nested, into: &urls, complete: &complete)
            } else if let nested = try? JSONSerialization.jsonObject(with: data) {
                collectReferences(nested, into: &urls, complete: &complete)
            } else if let string = String(data: data, encoding: .utf8),
                      let url = fileURL(string) {
                urls.insert(url)
            } else if let string = String(data: data, encoding: .utf8),
                      string.hasPrefix("display-"),
                      UInt32(string.dropFirst("display-".count)) != nil {
                return
            } else {
                complete = false
            }
        } else if let string = value as? String, let url = fileURL(string) {
            urls.insert(url)
        }
    }
}
