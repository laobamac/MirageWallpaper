//
//  WallpaperBakeService.swift
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import AppKit
import AVFoundation
import Combine
import Foundation
import Darwin

struct WallpaperBakeSettings: Codable, Equatable {
    var width = 1920
    var height = 1080
    var fps = 30
    var duration = 30
    var warmup = 2
    var audio = false
    var highQuality = false
    var seed: UInt32 = 1

    var isValid: Bool {
        (128...4096).contains(width) && (128...4096).contains(height) &&
        width.isMultiple(of: 2) && height.isMultiple(of: 2) && [24, 30, 60].contains(fps) &&
        (1...600).contains(duration) && (0...10).contains(warmup)
    }

    var estimatedBytes: Int64 {
        guard isValid else { return 0 }
        let bitrate = min(80_000_000, max(2_000_000, Double(width * height * fps) * (highQuality ? 0.16 : 0.09)))
        return Int64((bitrate + (audio ? 192_000 : 0)) * Double(duration) / 8)
    }
}

enum WallpaperBakeError: Error, LocalizedError {
    case code(String)
    var errorDescription: String? {
        switch self {
        case .code(let value):
            switch value {
            case "cancelled": return L("烘焙已取消")
            case "capture_permission": return L("网页烘焙需要屏幕录制权限。请在系统设置中允许 Mirage，重新启动后重试。")
            case "capture_too_slow": return L("网页捕获速度不足，请降低分辨率或帧率后重试。")
            case "capture_timeout", "render_timeout": return L("烘焙等待画面超时，请检查壁纸资源后重试。")
            case "source_changed": return L("壁纸源文件在烘焙期间发生变化，请重新烘焙。")
            case "disk_space": return L("可用磁盘空间不足，无法完成烘焙。")
            case "helper_missing": return L("未找到烘焙组件，请重新构建或安装完整的 Mirage。")
            case "invalid_request": return L("烘焙参数无效，请检查尺寸、时长和播放速度。")
            case "hdr_unsupported": return L("当前烘焙输出仅支持 SDR，不能烘焙 HDR 视频。")
            case "encoder_unavailable": return L("当前设备无法以所选尺寸启动视频编码器。")
            case "decode_failed", "invalid_source": return L("无法读取壁纸或解码其视频。")
            case "audio_failed": return L("无法读取壁纸音轨，烘焙未完成。")
            default: return L("烘焙失败，未生成壁纸。请检查任务日志后重试。")
            }
        }
    }
}

final class WallpaperBakeCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var process: Process?

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    func launch(_ process: Process) throws {
        lock.lock()
        defer { lock.unlock() }
        if stopped { throw WallpaperBakeError.code("cancelled") }
        try process.run()
        self.process = process
    }

    func clearProcess() { lock.lock(); process = nil; lock.unlock() }

    func cancel() {
        lock.lock(); stopped = true; let running = process; lock.unlock()
        guard let running, running.isRunning else { return }
        running.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) {
            if running.isRunning { kill(running.processIdentifier, SIGKILL) }
        }
    }

    func check() throws { if isCancelled { throw WallpaperBakeError.code("cancelled") } }
}

@MainActor
final class WallpaperBakeService: ObservableObject {
    static let shared = WallpaperBakeService()
    nonisolated static let renderQueue = DispatchQueue(label: "cn.laobamac.Mirage.baking", qos: .userInitiated)

    struct Job: Identifiable {
        let id: UUID
        let wallpaper: WEWallpaper
        let settings: WallpaperBakeSettings
        var state = "queued"
        var progress: WallpaperBakeProgress?
        var error: String?
        var output: URL?
        var log: URL?
        var finished = false
        let cancellation: WallpaperBakeCancellation
    }

    struct Request {
        let id: UUID
        let title: String
        let wallpaper: WEWallpaper
        let settings: WallpaperBakeSettings
        let snapshot: WallpaperRenderSnapshot
        let volume: Float
        let destination: URL
        let cancellation: WallpaperBakeCancellation
        var renderDuration: Double? = nil
    }

    struct BatchRequest: Identifiable {
        let id = UUID()
        let wallpapers: [WEWallpaper]
    }

    @Published var presentedWallpaper: WEWallpaper?
    @Published var presentedBatch: BatchRequest?
    @Published var showsTasks = false
    @Published private(set) var jobs: [Job] = []
    private var pending: [Request] = []
    private var running = false

    static func mobileSnapshot(for wallpaper: WEWallpaper) async -> WallpaperRenderSnapshot {
        let model = AppDelegate.shared.wallpaperViewModel
        await model.refreshScriptStorage(for: wallpaper)
        let runtime = model.loadRuntime(for: wallpaper)
        return model.renderSnapshots(for: wallpaper.id)[model.selectedDisplayKey.rawValue] ??
            WallpaperRenderSnapshot(runtime: runtime,
                properties: model.effectiveProperties(for: wallpaper, runtime: runtime),
                scriptStorage: WallpaperRenderSnapshot.storedScriptStorage(for: wallpaper))
    }

    nonisolated static func exportMobile(_ wallpaper: WEWallpaper, to output: URL,
        options: SceneMobileExportOptions.PreRendered, snapshot: WallpaperRenderSnapshot,
        cancellation: WallpaperBakeCancellation = WallpaperBakeCancellation(),
        progress: ((Double) -> Void)?) throws {
        if cancellation.isCancelled { throw CancellationError() }
        let resolution = try options.outputResolution(source: SceneMobileMPKGExporter.sourceResolution(wallpaper))
        var settings = WallpaperBakeSettings()
        settings.width = resolution.width; settings.height = resolution.height
        let duration = try options.duration.map(Double.init) ??
            SceneMobileMPKGExporter.automaticDuration(wallpaper, fps: options.fps, speed: Double(snapshot.speed))
        settings.fps = options.fps; settings.duration = Int(duration.rounded(.up))
        settings.highQuality = true
        var snapshot = snapshot
        snapshot.fillMode = "cover"
        snapshot.position = WallpaperPosition(x: options.alignment, y: options.alignment)
        let root = FileManager.default.temporaryDirectory.appending(path: "Mirage-Mobile-Bake-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let request = Request(id: UUID(), title: wallpaper.project.title, wallpaper: wallpaper,
            settings: settings, snapshot: snapshot, volume: 0, destination: root,
            cancellation: cancellation, renderDuration: duration)
        progress?(0)
        let baked: URL
        do {
            baked = try run(request) { state, value, _ in
                if state == "progress", let fraction = value?.fraction { progress?(fraction * 0.9) }
            }
        } catch {
            if cancellation.isCancelled { throw CancellationError() }
            throw error
        }
        if cancellation.isCancelled { throw CancellationError() }
        let project = try JSONDecoder().decode(WEProject.self, from: Data(contentsOf: baked.appending(path: "project.json")))
        try MobileMPKGExporter.export(
            WEWallpaper(using: project, where: baked),
            to: output,
            isCancelled: { cancellation.isCancelled }
        ) { done, total in
            if total > 0 { progress?(0.9 + Double(done) / Double(total) * 0.1) }
        }
        progress?(1)
    }

    func enqueue(_ wallpaper: WEWallpaper, settings: WallpaperBakeSettings) async {
        await enqueueBatch([wallpaper], settings: settings)
    }

    func enqueueBatch(_ wallpapers: [WEWallpaper], settings: WallpaperBakeSettings) async {
        guard settings.isValid else { return }
        let eligible = wallpapers.filter(\.supportsBake)
        guard !eligible.isEmpty else { return }
        let model = AppDelegate.shared.wallpaperViewModel
        for wallpaper in eligible {
            await model.refreshScriptStorage(for: wallpaper)
            let runtime = model.loadRuntime(for: wallpaper)
            let properties = model.effectiveProperties(for: wallpaper, runtime: runtime)
            let snapshot = model.renderSnapshots(for: wallpaper.id)[model.selectedDisplayKey.rawValue] ??
                WallpaperRenderSnapshot(runtime: runtime, properties: properties,
                    scriptStorage: WallpaperRenderSnapshot.storedScriptStorage(for: wallpaper))
            let id = UUID(), cancellation = WallpaperBakeCancellation()
            jobs.append(Job(id: id, wallpaper: wallpaper, settings: settings, cancellation: cancellation))
            pending.append(Request(id: id, title: L("%@ · 已烘焙", wallpaper.project.title), wallpaper: wallpaper, settings: settings, snapshot: snapshot,
                volume: runtime.muted ? 0 : runtime.volume, destination: WallpaperLibrary.shared.importedDirectory,
                cancellation: cancellation))
        }
        presentedWallpaper = nil
        presentedBatch = nil
        showsTasks = true
        startNext()
    }

    func cancel(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), !jobs[index].finished else { return }
        jobs[index].cancellation.cancel()
        if let pendingIndex = pending.firstIndex(where: { $0.id == id }) {
            pending.remove(at: pendingIndex)
            jobs[index].state = "cancelled"; jobs[index].finished = true
        } else { jobs[index].state = "cancelling" }
    }

    func cancelAll() { jobs.filter { !$0.finished }.forEach { cancel($0.id) } }
    func clearFinished() { jobs.removeAll { $0.finished } }

    private func startNext() {
        guard !running, !pending.isEmpty else { return }
        running = true
        let request = pending.removeFirst()
        Task {
            let result: Result<URL, Error> = await withCheckedContinuation { continuation in
                Self.renderQueue.async {
                    let result = Result { try Self.run(request) { event, progress, log in
                        DispatchQueue.main.sync {
                            MainActor.assumeIsolated {
                                guard let index = self.jobs.firstIndex(where: { $0.id == request.id }) else { return }
                                guard !self.jobs[index].finished else { return }
                                if !self.jobs[index].cancellation.isCancelled {
                                    self.jobs[index].state = event
                                    self.jobs[index].progress = progress
                                }
                                if let log { self.jobs[index].log = log }
                            }
                        }
                    } }
                    continuation.resume(returning: result)
                }
            }
            if let index = jobs.firstIndex(where: { $0.id == request.id }) {
                jobs[index].finished = true
                switch result {
                case .success(let url):
                    jobs[index].state = "complete"
                    jobs[index].progress = WallpaperBakeProgress(completed: 1, total: 1)
                    jobs[index].output = url
                    AppDelegate.shared.contentViewModel.refresh()
                case .failure(let error):
                    jobs[index].state = request.cancellation.isCancelled ? "cancelled" : "failed"
                    jobs[index].error = error.localizedDescription
                }
            }
            running = false
            startNext()
        }
    }

    nonisolated private static func run(_ job: Request, update: @escaping (String, WallpaperBakeProgress?, URL?) -> Void) throws -> URL {
        let fm = FileManager.default
        let stage = job.destination.appendingPathComponent(".mirage-bake-\(job.id.uuidString)", isDirectory: true)
        let logRoot = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Mirage/Baking/Logs")
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stage) }
        try fm.createDirectory(at: logRoot, withIntermediateDirectories: true)
        let logURL = logRoot.appendingPathComponent("\(job.id.uuidString).log")
        fm.createFile(atPath: logURL.path, contents: nil)
        update("checking", nil, logURL)
        let available = try job.destination.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? 0
        guard available > job.settings.estimatedBytes * 2 + 512 * 1024 * 1024 else { throw WallpaperBakeError.code("disk_space") }
        try job.cancellation.check()
        let renderDuration = job.renderDuration ?? Double(job.settings.duration)
        guard renderDuration.isFinite, (1...600).contains(renderDuration),
              job.settings.isValid, job.wallpaper.kind == .image || (job.snapshot.speed.isFinite && (0.1...4).contains(job.snapshot.speed)) else {
            throw WallpaperBakeError.code("invalid_request")
        }
        let source = job.wallpaper.resolvedEntryURL
        let roots = [job.wallpaper.renderDirectory] + job.wallpaper.assetOverlayDirectories
        let before = try WallpaperBakeIO.digest(roots, check: job.cancellation.check) { update("checking", $0, nil) }
        update("preparing", nil, nil)
        let projectRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let resources = Bundle.main.resourceURL ?? projectRoot
        let name: String
        switch job.wallpaper.kind {
        case .scene: name = "SceneBaker"
        case .web: name = "WebBaker"
        case .image: name = "PictureMovie"
        case .video: name = "VideoBaker"
        case .unsupported: throw WallpaperBakeError.code("invalid_source")
        }
        let bundled = resources.appending(path: "Renderers/\(name)")
        #if arch(arm64)
        let preset = "macos-arm64-clang-release"
        #else
        let preset = "macos-clang-release"
        #endif
        let relative = job.wallpaper.kind == .scene ? "SceneRenderer/build/\(preset)" : job.wallpaper.kind == .web ? "WebRenderer/build/release" : "VideoRenderer/build/release"
        let binary: URL
        if job.wallpaper.kind == .image {
            guard let host = Bundle.main.executableURL else { throw WallpaperBakeError.code("helper_missing") }
            binary = host
        } else {
            binary = fm.isExecutableFile(atPath: bundled.path) ? bundled : projectRoot.appending(path: "\(relative)/Tools/\(name)/\(name)")
        }
        guard fm.isExecutableFile(atPath: binary.path) else { throw WallpaperBakeError.code("helper_missing") }
        let assetBundle = resources.appending(path: "assets")
        let assets = fm.fileExists(atPath: assetBundle.path) ? assetBundle : projectRoot.appending(path: "assets")
        let cache = stage.appending(path: "cache")
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        let output = stage.appending(path: "wallpaper.mp4")
        var properties = job.snapshot.rawProperties.mapValues(\.foundationValue)
        if job.wallpaper.kind == .web {
            properties = job.snapshot.properties(for: job.wallpaper).mapValues { ["value": $0.value.jsonObjectValue] }
        }
        let request: [String: Any] = [
            "schema": 1, "source": source.path, "directory": job.wallpaper.renderDirectory.path,
            "overlays": job.wallpaper.assetOverlayDirectories.map(\.path), "assets": assets.path,
            "cache": cache.path, "output": output.path, "properties": properties,
            "storage": job.snapshot.scriptStorage ?? [:], "width": job.settings.width, "height": job.settings.height,
            "fps": job.settings.fps, "duration": renderDuration, "warmup": job.settings.warmup,
            "audio": job.settings.audio && job.wallpaper.kind != .web && job.wallpaper.kind != .image, "volume": job.volume,
            "speed": job.wallpaper.kind == .web || job.wallpaper.kind == .image ? 1.0 : Double(job.snapshot.speed), "seed": job.settings.seed,
            "fillMode": job.snapshot.fillMode, "positionX": job.snapshot.position.x, "positionY": job.snapshot.position.y,
            "quality": job.settings.highQuality ? "high" : "standard"
        ]
        let requestURL = stage.appending(path: "request.json")
        if job.wallpaper.kind == .image {
            try PictureMovie.write(source: source, to: output,
                size: CGSize(width: job.settings.width, height: job.settings.height),
                fps: job.settings.fps, duration: renderDuration, highQuality: job.settings.highQuality,
                fill: job.snapshot.fillMode, position: job.snapshot.position, adjustment: job.snapshot.colorAdjustment ?? .init(),
                check: job.cancellation.check) { frame, count in
                update("progress", WallpaperBakeProgress(completed: Double(frame), total: Double(count)), nil)
            }
        } else {
            try runHelper(job, request: request, requestURL: requestURL, binary: binary,
                          stage: stage, resources: resources, logURL: logURL, update: update)
        }
        let after = try WallpaperBakeIO.digest(roots, check: job.cancellation.check) { update("rechecking", $0, nil) }
        guard before == after else { throw WallpaperBakeError.code("source_changed") }
        update("preview", nil, nil)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: output))
        generator.appliesPreferredTrackTransform = true
        let image = try generator.copyCGImage(at: .zero, actualTime: nil)
        guard let preview = NSBitmapImageRep(cgImage: image).representation(using: .jpeg,
            properties: [.compressionFactor: 0.85]) else { throw WallpaperBakeError.code("decode_failed") }
        try preview.write(to: stage.appending(path: "preview.jpg"), options: .atomic)
        update("finalizing", nil, nil)
        var project = WEProject(author: job.wallpaper.project.resolvedAuthor, contentrating: job.wallpaper.project.contentrating,
            file: "wallpaper.mp4", preview: "preview.jpg", tags: job.wallpaper.project.tags,
            title: job.title, type: "video")
        project.mirageBake = WallpaperBakeMetadata(id: job.id, sourceTitle: job.wallpaper.project.title,
            sourceKind: job.wallpaper.kind.rawValue, sourceDigest: before, createdAt: Date(),
            width: job.settings.width, height: job.settings.height, fps: job.settings.fps, duration: job.settings.duration)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(project).write(to: stage.appending(path: "project.json"), options: .atomic)
        var receipt = request
        if job.wallpaper.kind == .image { receipt["colorAdjustment"] = (job.snapshot.colorAdjustment ?? .init()).dictionary }
        receipt.removeValue(forKey: "output"); receipt.removeValue(forKey: "cache")
        receipt["sourceDigest"] = before; receipt["rendererDigest"] = try WallpaperBakeIO.digest([binary], check: job.cancellation.check)
        try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys]).write(to: stage.appending(path: "bake.json"), options: .atomic)
        try? fm.removeItem(at: cache); try? fm.removeItem(at: requestURL)
        try? fm.removeItem(at: stage.appending(path: "decoded.mp4"))
        try job.cancellation.check()
        let destination = job.destination.appendingPathComponent("Mirage-Baked-\(job.id.uuidString)", isDirectory: true)
        try fm.moveItem(at: stage, to: destination)
        return destination
    }

    nonisolated private static func runHelper(_ job: Request, request: [String: Any], requestURL: URL,
                                              binary: URL, stage: URL, resources: URL, logURL: URL,
                                              update: @escaping (String, WallpaperBakeProgress?, URL?) -> Void) throws {
        let fm = FileManager.default
        try JSONSerialization.data(withJSONObject: request, options: [.sortedKeys]).write(to: requestURL, options: .atomic)
        let process = Process(), pipe = Pipe()
        process.executableURL = binary; process.arguments = [requestURL.path]
        process.currentDirectoryURL = stage
        process.standardInput = FileHandle.nullDevice; process.standardOutput = pipe
        let log = try FileHandle(forWritingTo: logURL)
        defer { try? log.close() }
        process.standardError = log
        var environment = ProcessInfo.processInfo.environment
        for key in environment.keys where key.hasPrefix("SCENERENDERER_") { environment.removeValue(forKey: key) }
        let icds = [resources.appending(path: "Renderers/vulkan/icd.d/MoltenVK_icd.json"),
            URL(fileURLWithPath: "/opt/homebrew/etc/vulkan/icd.d/MoltenVK_icd.json"),
            URL(fileURLWithPath: "/usr/local/etc/vulkan/icd.d/MoltenVK_icd.json")]
        if let icd = icds.first(where: { fm.fileExists(atPath: $0.path) }) {
            environment["VK_ICD_FILENAMES"] = icd.path; environment["VK_DRIVER_FILES"] = icd.path
        }
        environment["DYLD_FALLBACK_LIBRARY_PATH"] = Bundle.main.bundleURL.appending(path: "Contents/Frameworks").path + ":/usr/local/lib:/opt/homebrew/lib"
        process.environment = environment
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Mirage wallpaper baking")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        try job.cancellation.launch(process)
        defer {
            if process.isRunning {
                process.terminate()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
                process.waitUntilExit()
            }
            job.cancellation.clearProcess()
        }
        try? pipe.fileHandleForWriting.close()
        defer { try? pipe.fileHandleForReading.close() }
        var complete = false, failure: String?
        try WallpaperBakeIO.readLines(from: pipe.fileHandleForReading, check: job.cancellation.check) { line in
            try log.write(contentsOf: line + Data([10]))
            guard let event = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  let state = event["event"] as? String else { return }
            if state == "complete" {
                complete = true
                update("finalizing", nil, nil)
                return
            }
            if state == "error" { failure = event["code"] as? String ?? "render_failed"; return }
            guard !complete, failure == nil,
                  ["preparing", "transcoding", "warming", "progress", "finishing", "muxing", "verifying"].contains(state) else { return }
            update(state, WallpaperBakeProgress(event: event), nil)
        }
        process.waitUntilExit()
        try job.cancellation.check()
        guard process.terminationStatus == 0, complete, failure == nil else { throw WallpaperBakeError.code(failure ?? "render_failed") }
    }

}
