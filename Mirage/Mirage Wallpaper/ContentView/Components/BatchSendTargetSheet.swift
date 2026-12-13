//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import SwiftUI

struct BatchSendRequest: Identifiable {
    let id = UUID()
    let wallpapers: [WEWallpaper]
}

/// Device picker sheet for batch-sending selected wallpapers via Mirage Peer Sync
/// or Official Wallpaper Engine Android (MPKG), aligning with MirageMobile's `MiuixSendMenu`.
struct BatchSendTargetSheet: View {
    let wallpapers: [WEWallpaper]
    @ObservedObject var peerSyncService: MirageSyncService
    @ObservedObject var mobileDevicesViewModel: MobileDevicesViewModel
    let onSendViaPeerSync: ([WEWallpaper], MirageSyncDiscoveredPeer) -> Void
    let onSendViaOfficialApp: ([WEWallpaper], MobileDevice) -> Void
    let onManageDevices: () -> Void

    @Environment(\.dismiss) private var dismiss

    private var peerEligible: [WEWallpaper] {
        wallpapers.filter(\.supportsMiragePeerSync)
    }

    private var officialEligible: [WEWallpaper] {
        wallpapers.filter(\.supportsMobileMPKGExport)
    }

    private var onlinePeers: [MirageSyncDiscoveredPeer] {
        peerSyncService.onlineTrustedPeers.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private var connectedDevices: [MobileDevice] {
        mobileDevicesViewModel.devices
            .filter(\.isConnected)
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var hasAnyTarget: Bool {
        (!peerEligible.isEmpty && !onlinePeers.isEmpty)
            || (!officialEligible.isEmpty && !connectedDevices.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "iphone.radiowaves.left.and.right")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("批量发送壁纸")
                        .font(.headline)
                    Text(L("已选择 %d 项壁纸，将按顺序排队发送", wallpapers.count))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)

            Divider()

            if !hasAnyTarget {
                VStack(spacing: 12) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary)
                    Text("暂无在线的已配对设备")
                        .font(.headline)
                    Text("请先在“移动端”中配对设备并保持对方在线。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button {
                        dismiss()
                        onManageDevices()
                    } label: {
                        Label("管理设备与配对", systemImage: "iphone.badge.plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24)
                .padding(.vertical, 32)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if !peerEligible.isEmpty && !onlinePeers.isEmpty {
                            targetSection(
                                title: L("Mirage 互传（原版壁纸）"),
                                subtitle: batchHint(eligible: peerEligible.count, total: wallpapers.count)
                            ) {
                                ForEach(onlinePeers) { peer in
                                    targetRow(
                                        title: L("发送至 %@", peer.name),
                                        subtitle: peer.host,
                                        systemImage: peer.platformSymbolName
                                    ) {
                                        dismiss()
                                        onSendViaPeerSync(peerEligible, peer)
                                    }
                                }
                            }
                        }

                        if !officialEligible.isEmpty && !connectedDevices.isEmpty {
                            targetSection(
                                title: L("官方 Wallpaper Engine (MPKG)"),
                                subtitle: batchHint(eligible: officialEligible.count, total: wallpapers.count)
                            ) {
                                ForEach(connectedDevices) { device in
                                    targetRow(
                                        title: L("发送至 %@", device.name),
                                        subtitle: device.model,
                                        systemImage: "iphone"
                                    ) {
                                        dismiss()
                                        onSendViaOfficialApp(officialEligible, device)
                                    }
                                }
                            }
                        }
                    }
                    .padding(20)
                }
                .frame(maxHeight: 320)
            }

            Divider()

            HStack {
                if hasAnyTarget {
                    Button {
                        dismiss()
                        onManageDevices()
                    } label: {
                        Label("管理设备与配对", systemImage: "iphone.badge.plus")
                    }
                }
                Spacer()
                Button("取消") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 440)
    }

    @ViewBuilder
    private func targetSection<Content: View>(
        title: String,
        subtitle: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            VStack(spacing: 6) {
                content()
            }
        }
    }

    private func targetRow(
        title: String,
        subtitle: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 32, height: 32)
                    .background(
                        Color.accentColor.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func batchHint(eligible: Int, total: Int) -> String {
        let skipped = max(0, total - eligible)
        if skipped > 0 {
            return L("将排队发送 %d 项（跳过 %d 项不支持）", eligible, skipped)
        }
        return L("将排队发送 %d 项壁纸", eligible)
    }
}
