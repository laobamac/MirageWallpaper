//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

struct MirageSyncDevicesView: View {
    private static let mirageMobileDownloadURL = "https://github.com/dawalishi821/MirageMobile/"

    @ObservedObject var peerSyncService: MirageSyncService

    @State private var pairingTargetPeer: MirageSyncDiscoveredPeer?
    @State private var pairingPINInput = ""
    @State private var manualHostPort = ""
    @State private var manualPIN = ""
    @State private var isPairingRequestPending = false
    @State private var syncStatusMessage: String?
    @State private var showMobileDownloadQR = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                headerSection
                serviceCard
                nearbyPeersCard
                manualConnectCard
                if !peerSyncService.trustedPeers.isEmpty {
                    trustedPeersCard
                }
                mobileDownloadCard
            }
            .padding(20)
        }
        .sheet(item: $pairingTargetPeer) { peer in
            pinPromptSheet(for: peer)
        }
        .sheet(isPresented: $showMobileDownloadQR) {
            mobileDownloadQRSheet
        }
        .onDisappear {
            showMobileDownloadQR = false
        }
    }

    // MARK: - Sections

    private var headerSection: some View {
        VStack(alignment: .center, spacing: 6) {
            Text("Mirage 互传")
                .font(.largeTitle)
                .multilineTextAlignment(.center)
            Text("与兼容的 Mirage Mobile 或 Mirage Wallpaper 设备互传原版图片、视频、场景和网页壁纸。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }

    private var serviceCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(peerSyncService.isRunning ? L("互传服务运行中") : L("互传服务未运行"))
                        .font(.headline)
                    let addrText = peerSyncService.localAddresses.isEmpty
                        ? "127.0.0.1"
                        : peerSyncService.localAddresses.joined(separator: " / ")
                    let portValue = peerSyncService.listenPort > 0
                        ? peerSyncService.listenPort
                        : MirageSyncProtocol.defaultPort
                    Text(L("地址：%@ · 端口 %@", addrText, String(portValue)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer()
                if peerSyncService.activePIN != nil {
                    Button("结束配对") {
                        peerSyncService.cancelPairing()
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button("开启配对 (PIN / 二维码)") {
                        peerSyncService.beginPairing()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            if let pin = peerSyncService.activePIN {
                Divider()
                HStack(alignment: .center, spacing: 18) {
                    if let qrURI = peerSyncService.activeQRURI {
                        MirageSyncQRCodeImage(payload: qrURI, sideLength: 156, padding: 12, cornerRadius: 10)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("在另一台 Mirage 设备输入此 6 位 PIN 或扫描二维码：")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(verbatim: pin)
                            .font(.system(size: 30, weight: .medium, design: .monospaced))
                            .tracking(4)
                            .textSelection(.enabled)
                    }
                    Spacer()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var nearbyPeersCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("附近 Mirage 设备")
                .font(.headline)
            if peerSyncService.discoveredPeers.isEmpty {
                Text("正在搜索同局域网内的 Mirage 设备…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                let trustedSet = peerSyncService.trustedIDs
                ForEach(peerSyncService.discoveredPeers) { peer in
                    nearbyPeerRow(
                        peer,
                        isTrusted: !peer.deviceID.isEmpty && trustedSet.contains(peer.deviceID)
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func nearbyPeerRow(_ peer: MirageSyncDiscoveredPeer, isTrusted: Bool) -> some View {
        let platformLabel = peer.platform.isEmpty ? "mirage" : peer.platform
        return HStack(spacing: 12) {
            Image(systemName: peer.platformSymbolName)
                .font(.title3)
                .foregroundStyle(isTrusted ? .green : .accentColor)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: peer.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Text(verbatim: "\(peer.host):\(peer.port) · \(platformLabel)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if isTrusted {
                Text("已信任 · 在线")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.green.opacity(0.14), in: Capsule())
            } else {
                Button("输入 PIN 配对") {
                    pairingPINInput = ""
                    pairingTargetPeer = peer
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }

    private var canConnectManualHostPort: Bool {
        !isPairingRequestPending
            && !manualHostPort.trimmingCharacters(in: .whitespaces).isEmpty
            && !manualPIN.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var manualConnectCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("手动连接")
                .font(.headline)
            HStack(spacing: 8) {
                TextField("IP:端口 (如 192.168.1.25:7895)", text: $manualHostPort)
                    .textFieldStyle(.roundedBorder)
                TextField("6 位 PIN", text: $manualPIN)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 96)
                Button("PIN 配对") {
                    connectManualHostPort()
                }
                .disabled(!canConnectManualHostPort)
            }
            if let syncStatusMessage {
                Text(verbatim: syncStatusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.quaternary.opacity(0.2), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var trustedPeersCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("已信任设备")
                    .font(.headline)
                Spacer()
                Button {
                    peerSyncService.refreshSavedPeerReachability(force: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.plain)
                .disabled(peerSyncService.isProbingSavedPeers)
                .help("刷新")
            }
            let onlineIDs = peerSyncService.onlineTrustedIDs
            ForEach(peerSyncService.trustedPeers) { peer in
                let isOnline = onlineIDs.contains(peer.deviceID)
                HStack(spacing: 12) {
                    Image(systemName: peer.platformSymbolName)
                        .foregroundStyle(isOnline ? .green : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: peer.deviceName)
                            .font(.body)
                        let endpointSuffix = (!peer.lastHost.isEmpty && peer.lastPort > 0)
                            ? " · \(peer.lastHost):\(peer.lastPort)"
                            : ""
                        let shortFP = String(peer.fingerprintHex.prefix(12)).uppercased()
                        Text(verbatim: "\(peer.platform) · \(shortFP)\(endpointSuffix)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if isOnline {
                        Text("已信任 · 在线")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.green.opacity(0.14), in: Capsule())
                    }
                    Button {
                        peerSyncService.removeTrustedPeer(id: peer.deviceID)
                    } label: {
                        Image(systemName: "trash")
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                    .help("移除已信任设备")
                }
                .padding(.vertical, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.quaternary.opacity(0.2), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var mobileDownloadCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("获取 Mirage Mobile")
                    .font(.headline)
                Text("在 Android 手机安装客户端，即可与本机互传原版壁纸。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Button {
                    openExternalURL(Self.mirageMobileDownloadURL)
                } label: {
                    Label("下载 Mirage Mobile", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.borderedProminent)
                .help("在浏览器中打开 Mirage Mobile GitHub 页面")

                Button {
                    showMobileDownloadQR = true
                } label: {
                    Label("显示下载二维码", systemImage: "qrcode")
                }
                .buttonStyle(.bordered)
                .help("显示可扫码打开 GitHub 下载页的二维码")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.quaternary.opacity(0.2), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Sheets

    private func pinPromptSheet(for peer: MirageSyncDiscoveredPeer) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("配对 %@", peer.name))
                .font(.headline)
            Text("请输入对方设备上显示的 6 位配对 PIN：")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextField("6 位 PIN", text: $pairingPINInput)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") {
                    pairingTargetPeer = nil
                }
                Button("配对") {
                    let pin = pairingPINInput
                    isPairingRequestPending = true
                    peerSyncService.pairWithPeer(host: peer.host, port: peer.port, pin: pin) { result in
                        isPairingRequestPending = false
                        switch result {
                        case .success:
                            pairingTargetPeer = nil
                        case .failure(let error):
                            peerSyncService.errorMessage = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    isPairingRequestPending
                        || pairingPINInput.trimmingCharacters(in: .whitespaces).isEmpty
                )
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    private var mobileDownloadQRSheet: some View {
        VStack(spacing: 14) {
            Text("下载 Mirage Mobile")
                .font(.headline)
            Text("使用手机扫描下方二维码打开 GitHub 页面")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            MirageSyncQRCodeImage(
                payload: Self.mirageMobileDownloadURL,
                sideLength: 180,
                padding: 14,
                cornerRadius: 12
            )

            Text(verbatim: Self.mirageMobileDownloadURL)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .multilineTextAlignment(.center)

            HStack(spacing: 10) {
                Button("在浏览器打开") {
                    openExternalURL(Self.mirageMobileDownloadURL)
                }
                .buttonStyle(.bordered)
                Spacer()
                Button("关闭") {
                    showMobileDownloadQR = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    // MARK: - Actions

    private func connectManualHostPort() {
        let pin = manualPIN.trimmingCharacters(in: .whitespacesAndNewlines)
        let endpoint: (host: String, port: UInt16)
        do {
            endpoint = try MirageSyncEndpointParser.parseHostPort(manualHostPort)
        } catch {
            syncStatusMessage = nil
            peerSyncService.errorMessage = error.localizedDescription
            return
        }

        isPairingRequestPending = true
        syncStatusMessage = L("正在连接并验证 PIN…")
        peerSyncService.pairWithPeer(host: endpoint.host, port: endpoint.port, pin: pin) { result in
            isPairingRequestPending = false
            switch result {
            case .success(let peer):
                syncStatusMessage = L("已配对：%@", peer.deviceName)
                manualPIN = ""
            case .failure(let error):
                syncStatusMessage = nil
                peerSyncService.errorMessage = error.localizedDescription
            }
        }
    }

    private func openExternalURL(_ string: String) {
        guard let url = URL(string: string) else { return }
        NSWorkspace.shared.open(url)
    }
}

// MARK: - Cached QR Code View

private struct MirageSyncQRCodeImage: View {
    let payload: String
    let sideLength: CGFloat
    let padding: CGFloat
    let cornerRadius: CGFloat

    private static let context = CIContext()
    private static let cache: NSCache<NSString, NSImage> = {
        let store = NSCache<NSString, NSImage>()
        store.countLimit = 16
        return store
    }()

    var body: some View {
        if let image = Self.qrImage(for: payload) {
            Image(nsImage: image)
                .interpolation(.none)
                .resizable()
                .frame(width: sideLength, height: sideLength)
                .padding(padding)
                .background(Color.white, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }

    private static func qrImage(for text: String) -> NSImage? {
        let cacheKey = text as NSString
        if let cached = cache.object(forKey: cacheKey) {
            return cached
        }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "L"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        let image = NSImage(
            cgImage: cgImage,
            size: NSSize(width: scaled.extent.width, height: scaled.extent.height)
        )
        cache.setObject(image, forKey: cacheKey)
        return image
    }
}
