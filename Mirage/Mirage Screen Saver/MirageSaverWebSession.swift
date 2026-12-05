//
//  MirageSaverWebSession.swift
//  Mirage Wallpaper
//
//  Created by 王孝慈 on 2026/12/5.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import AppKit
import Darwin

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
        typealias Destroy = @convention(c) (UnsafeMutableRawPointer?) -> Void

        let create: Create
        let pause: Pause
        let destroy: Destroy

        init?(url: URL) {
            guard let handle = dlopen(url.path, RTLD_NOW | RTLD_LOCAL | RTLD_NODELETE),
                  let create = dlsym(handle, "MirageWebSaverCreate"),
                  let pause = dlsym(handle, "MirageWebSaverSetPaused"),
                  let destroy = dlsym(handle, "MirageWebSaverDestroy") else { return nil }
            self.create = unsafeBitCast(create, to: Create.self)
            self.pause = unsafeBitCast(pause, to: Pause.self)
            self.destroy = unsafeBitCast(destroy, to: Destroy.self)
        }
    }

    private static var libraries: [URL: Library] = [:]
    private let library: Library
    private var engine: UnsafeMutableRawPointer?
    private let callback: CallbackState

    init?(view: NSView, libraryURL: URL, configuration: [String: Any], statusHandler: @escaping (Bool) -> Void) {
        precondition(Thread.isMainThread)
        guard let data = try? JSONSerialization.data(withJSONObject: configuration, options: .sortedKeys),
              let json = String(data: data, encoding: .utf8),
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
