//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import Foundation

/// Shared preparation for file exports and wireless transfers.
enum MobileWallpaperExportService {
    private static let conversionQueue = DispatchQueue(
        label: "cn.laobamac.Mirage.mobile-export",
        qos: .userInitiated,
        attributes: .concurrent
    )

    @MainActor
    static func export(
        _ wallpaper: WEWallpaper,
        to output: URL,
        options: SceneMobileExportOptions,
        progressID: UUID,
        cancellation: MobileTransferQueue.CancellationFlag? = nil
    ) async throws {
        if cancellation?.isCancelled == true { throw CancellationError() }
        let snapshot = wallpaper.kind == .scene && options.preRendered != nil
            ? await WallpaperBakeService.mobileSnapshot(for: wallpaper)
            : nil
        if cancellation?.isCancelled == true { throw CancellationError() }
        let propertyOverridesJSON = wallpaper.kind == .scene && options.preRendered == nil
            ? serializedPropertyOverrides(for: wallpaper)
            : nil
        // Coordinate mobile pre-renders with desktop baking to avoid GPU memory contention.
        let queue = wallpaper.kind == .image || (wallpaper.kind == .scene && options.preRendered != nil)
            ? WallpaperBakeService.renderQueue
            : conversionQueue
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                let progress = MobileTransferProgressModel.shared
                do {
                    if cancellation?.isCancelled == true { throw CancellationError() }
                    try FileManager.default.createDirectory(
                        at: output.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    switch wallpaper.kind {
                    case .video, .image:
                        try MobileMPKGExporter.export(
                            wallpaper,
                            to: output,
                            isCancelled: { cancellation?.isCancelled == true }
                        ) { completed, total in
                            progress.updatePreparation(
                                id: progressID, completedBytes: completed, totalBytes: total
                            )
                        }
                    case .scene:
                        try SceneMobileMPKGExporter.export(
                            wallpaper,
                            to: output,
                            options: options,
                            snapshot: snapshot,
                            propertyOverridesJSON: propertyOverridesJSON,
                            cancellation: cancellation
                        ) {
                            progress.updateConversion(id: progressID, fraction: $0)
                        }
                    case .web, .unsupported:
                        throw MobileMPKGExportError.unsupportedWallpaperType(wallpaper.kind)
                    }
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    @MainActor
    private static func serializedPropertyOverrides(for wallpaper: WEWallpaper) -> String? {
        let model = AppDelegate.shared.wallpaperViewModel
        let runtime = model.loadRuntime(for: wallpaper)
        guard !runtime.propertyOverrides.isEmpty else { return nil }
        // Only emit explicit user runtime overrides (never fall back to base project.json paths)
        // so untrusted project/preset paths cannot be promoted to trusted absolute overrides.
        let properties = wallpaper.project.general?.properties?.items ?? [:]
        var payload: [String: Any] = [:]
        for (key, override) in runtime.propertyOverrides {
            if let prop = properties[key] {
                payload[key] = prop.normalizedComboValue(override).jsonObjectValue
            } else {
                payload[key] = override.jsonObjectValue
            }
        }
        guard !payload.isEmpty,
              JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(
                  withJSONObject: payload, options: [.sortedKeys]
              ),
              let json = String(data: data, encoding: .utf8) else {
            return nil
        }
        return json
    }
}
