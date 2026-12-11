//
//  MirageSaverWebSession.swift
//  Mirage Wallpaper
//
//  Created by 王孝慈 on 2026/12/5.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import AppKit
import Darwin

struct MirageWebWallpaperConfiguration {
    let renderDirectory: String
    let entryPath: String
    let assetOverlayDirectories: [String]
    let rawProperties: [String: Any]
    let colorAdjustment: WallpaperColorAdjustment
    let fps: Int
    let loadFromMemory: Bool

    var dictionary: [String: Any] {
        [
            "renderDirectory": renderDirectory, "entryPath": entryPath,
            "assetOverlayDirectories": assetOverlayDirectories, "rawProperties": rawProperties,
            "colorAdjustment": colorAdjustment.dictionary, "fps": fps, "loadFromMemory": loadFromMemory
        ]
    }

    func hasSameResources(as other: Self) -> Bool {
        renderDirectory == other.renderDirectory && entryPath == other.entryPath &&
            assetOverlayDirectories == other.assetOverlayDirectories && loadFromMemory == other.loadFromMemory
    }
}

enum MirageWebResourcePaths {
    static func remap(_ path: String, using mappings: [String: String]) -> String {
        remap(path, using: mappings, roots: mappings.keys.sorted { $0.count > $1.count })
    }

    static func remapProperties(_ properties: [String: Any], using mappings: [String: String]) -> [String: Any] {
        guard !mappings.isEmpty else { return properties }
        let roots = mappings.keys.sorted { $0.count > $1.count }
        func remapValue(_ value: Any) -> Any {
            if let values = value as? [String: Any] { return values.mapValues(remapValue) }
            if let values = value as? [Any] { return values.map(remapValue) }
            guard let string = value as? String else { return value }
            let fileURL = URL(string: string).flatMap { $0.isFileURL ? $0 : nil }
            let path = fileURL?.path ?? string
            let result = remap(path, using: mappings, roots: roots)
            guard path != result else { return string }
            return fileURL == nil ? result : URL(fileURLWithPath: result).absoluteString
        }
        return properties.mapValues(remapValue)
    }

    private static func remap(_ path: String, using mappings: [String: String], roots: [String]) -> String {
        for root in roots where path == root || path.hasPrefix(root + "/") {
            if let destination = mappings[root] { return destination + path.dropFirst(root.count) }
        }
        return path
    }
}

final class MirageSaverWebSession {
    private final class CallbackState: @unchecked Sendable {
        private let lock = NSLock()
        private var handler: ((Bool) -> Void)?

        init(_ handler: @escaping (Bool) -> Void) { self.handler = handler }

        func report(_ ready: Bool) {
            lock.lock()
            let action = handler
            lock.unlock()
            action?(ready)
        }

        func cancel() {
            lock.lock()
            handler = nil
            lock.unlock()
        }
    }

    private final class Library {
        typealias Callback = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Void
        typealias Create = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, Callback?, UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer?
        typealias Pause = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Void
        typealias Update = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Int32
        typealias Destroy = @convention(c) (UnsafeMutableRawPointer?) -> Void

        let create: Create
        let pause: Pause
        let update: Update?
        let destroy: Destroy

        init?(url: URL) {
            guard let handle = dlopen(url.path, RTLD_NOW | RTLD_LOCAL | RTLD_NODELETE),
                  let create = dlsym(handle, "MirageWebSaverCreate"),
                  let pause = dlsym(handle, "MirageWebSaverSetPaused"),
                  let destroy = dlsym(handle, "MirageWebSaverDestroy") else { return nil }
            self.create = unsafeBitCast(create, to: Create.self)
            self.pause = unsafeBitCast(pause, to: Pause.self)
            self.update = dlsym(handle, "MirageWebSaverUpdate").map { unsafeBitCast($0, to: Update.self) }
            self.destroy = unsafeBitCast(destroy, to: Destroy.self)
        }
    }

    private static var libraries: [URL: Library] = [:]
    private let library: Library
    private var engine: UnsafeMutableRawPointer?
    private let callback: CallbackState

    init?(view: NSView, libraryURL: URL, configuration: MirageWebWallpaperConfiguration,
          statusHandler: @escaping (Bool) -> Void) {
        precondition(Thread.isMainThread)
        guard let json = Self.json(configuration),
              let library = Self.libraries[libraryURL] ?? Library(url: libraryURL) else { return nil }
        Self.libraries[libraryURL] = library
        self.library = library
        let callback = CallbackState(statusHandler)
        self.callback = callback
        engine = json.withCString {
            library.create(Unmanaged.passUnretained(view).toOpaque(), $0, { context, status in
                guard let context else { return }
                Unmanaged<CallbackState>.fromOpaque(context).takeUnretainedValue().report(status > 0)
            }, Unmanaged.passUnretained(callback).toOpaque())
        }
        if engine == nil { return nil }
    }

    func update(_ configuration: MirageWebWallpaperConfiguration) -> Bool {
        precondition(Thread.isMainThread)
        guard let engine, let update = library.update, let json = Self.json(configuration) else { return false }
        return json.withCString { update(engine, $0) == 1 }
    }

    private static func json(_ configuration: MirageWebWallpaperConfiguration) -> String? {
        guard JSONSerialization.isValidJSONObject(configuration.dictionary),
              let data = try? JSONSerialization.data(withJSONObject: configuration.dictionary, options: .sortedKeys)
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func setPaused(_ paused: Bool) {
        precondition(Thread.isMainThread)
        if let engine { library.pause(engine, paused ? 1 : 0) }
    }

    func stop() {
        precondition(Thread.isMainThread)
        callback.cancel()
        guard let engine else { return }
        self.engine = nil
        library.destroy(engine)
    }

    deinit {
        callback.cancel()
        if let engine {
            let destroy = library.destroy
            let callback = callback
            if Thread.isMainThread { destroy(engine) }
            else { DispatchQueue.main.async { withExtendedLifetime(callback) { destroy(engine) } } }
        }
    }
}
