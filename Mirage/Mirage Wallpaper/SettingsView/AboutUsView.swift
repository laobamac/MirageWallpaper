//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import SwiftUI
import ImageIO

extension AppDelegate {
    @objc func showAboutUs() {
        // "About" now lives inside the unified settings panel that floats over
        // the main window. Open the panel and select the About section.
        globalSettingsViewModel.selection = 4
        openSettingsWindow()
    }
}

struct AboutUsView: View {
    @ObservedObject private var localization = MirageLocalization.shared
    @State private var copiedUSDTAddress = false
    @State private var enlargedQR: SponsorQRModel?
    @Namespace private var qrNamespace

    private static let developers: [DeveloperCredit] = [
        .init(name: "Xiaoci Wang", username: "laobamac", role: "项目作者 · 开发者"),
        .init(name: "Jiale Yu", username: "dawalishi821", role: "开发者"),
        .init(name: "Pikachu Ren", username: "PIKACHUIM", role: "开发者"),
        .init(name: "Yinan Qin", username: "elysia-best", role: "开发者"),
    ]

    private let afdianURL = URL(string: "https://www.ifdian.net/a/laobamac")!
    private let usdtAddress = "0xFc0a5C52e3A085FEc7b077FE3D2C413114Bf880D"

    private let wechatModel = SponsorQRModel(id: "wechat-pay", resource: "wechat-pay", fileExtension: "png", title: "微信支付", subtitle: "使用微信扫一扫")
    private let alipayModel = SponsorQRModel(id: "alipay", resource: "alipay", fileExtension: "jpg", title: "支付宝", subtitle: "使用支付宝扫一扫")

    private var zoomAnimation: Animation { .spring(response: 0.42, dampingFraction: 0.82) }
    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    private var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? L("开发构建")
    }

    private var commit: String {
        String((Bundle.main.infoDictionary?["MirageGitCommit"] as? String ?? "unknown").prefix(12))
    }

    var body: some View {
        ZStack {
            ScrollView {
                VStack(spacing: 24) {
                    HStack(spacing: 20) {
                        if let icon = NSImage(named: "AppIcon") {
                            Image(nsImage: icon)
                                .resizable()
                                .frame(width: 88, height: 88)
                        }
                        Divider().frame(maxHeight: 90)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Mirage").bold().font(.largeTitle)
                            Text("macOS 动态壁纸引擎").font(.footnote).foregroundStyle(.secondary)
                            Text("场景 · 网页 · 视频 · 图片").font(.caption).foregroundStyle(.tertiary)
                        }
                    }

                    VStack(spacing: 14) {
                        Text("版本 \(version)（构建 \(build)）").foregroundStyle(.secondary)
                        Text("提交 \(commit)").font(.caption.monospaced()).foregroundStyle(.tertiary)
                        Link("github.com/laobamac/MirageWallpaper",
                             destination: URL(string: "https://github.com/laobamac/MirageWallpaper")!)
                            .font(.footnote)
                    }
                    .font(.callout)

                    developersSection

                    sponsorSection

                    ProjectFeedbackBanner(showsActions: false)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
            }
            .textSelection(.enabled)

            enlargedOverlay
        }
        .environment(\.locale, localization.locale)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var enlargedOverlay: some View {
        if let model = enlargedQR {
            ZStack {
                // Dimmed backdrop; tapping anywhere dismisses.
                Rectangle()
                    .fill(.black.opacity(0.55))
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .onTapGesture { dismissEnlarged() }

                VStack(spacing: 16) {
                    SponsorQRImageView(
                        resource: model.resource,
                        fileExtension: model.fileExtension,
                        maxPixelSize: 600
                    )
                    .frame(width: 300, height: 300)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .matchedGeometryEffect(id: model.id, in: qrNamespace)
                    Text(model.title)
                        .font(.title3.bold())
                        .foregroundStyle(.white)
                    Text(model.subtitle)
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.8))
                }
                .padding(28)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
                .shadow(color: .black.opacity(0.35), radius: 30, y: 12)
                .onTapGesture { dismissEnlarged() }
            }
            .zIndex(1)
        }
    }

    private func enlarge(_ model: SponsorQRModel) {
        withAnimation(zoomAnimation) { enlargedQR = model }
    }

    private func dismissEnlarged() {
        withAnimation(zoomAnimation) { enlargedQR = nil }
    }

    private var developersSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("开发团队", systemImage: "person.3")
                .font(.title3.bold())
                .accessibilityAddTraits(.isHeader)

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                ForEach(Self.developers) { developer in
                    GridRow {
                        Text(verbatim: developer.name)
                            .font(.callout.weight(.semibold))
                            .fixedSize()
                        Text(developer.role)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Link(destination: developer.profileURL) {
                            HStack(spacing: 4) {
                                Text(verbatim: "@\(developer.username)")
                                Image(systemName: "arrow.up.right")
                                    .font(.caption2)
                                    .accessibilityHidden(true)
                            }
                        }
                        .font(.callout)
                        .fixedSize()
                        .help(L("打开 %@ 的 GitHub 主页", developer.name))
                        .accessibilityLabel(Text(L("打开 %@ 的 GitHub 主页", developer.name)))
                        .gridColumnAlignment(.trailing)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.primary.opacity(0.08))
        }
    }

    private var sponsorSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "heart.fill")
                    .foregroundStyle(.pink)
                Text("支持 Mirage")
                    .font(.title3.bold())
            }

            Text("Mirage 会继续免费开放开发。若它为你的桌面带来了价值，欢迎按自己的意愿赞助；每一份支持都会用于持续维护与兼容性改进。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            // All four donation options sit on a single row; the USDT card
            // stretches to fill the space beside the three QR codes.
            HStack(alignment: .top, spacing: 16) {
                Link(destination: afdianURL) {
                    SponsorQRCode(resource: "afdian", fileExtension: "jpg", title: "爱发电", subtitle: "点击打开爱发电")
                }
                .buttonStyle(.plain)

                tappableQRCode(wechatModel)
                tappableQRCode(alipayModel)

                usdtCard
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.pink.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.pink.opacity(0.25))
        }
    }

    @ViewBuilder
    private func tappableQRCode(_ model: SponsorQRModel) -> some View {
        SponsorQRCode(resource: model.resource, fileExtension: model.fileExtension,
                      title: LocalizedStringKey(model.title), subtitle: LocalizedStringKey(model.subtitle))
            // The enlarged copy owns the matched geometry while zoomed, so hide
            // the source card to avoid a duplicate ghost during the transition.
            .opacity(enlargedQR?.id == model.id ? 0 : 1)
            .matchedGeometryEffect(id: model.id, in: qrNamespace, isSource: enlargedQR?.id != model.id)
            .contentShape(Rectangle())
            .onTapGesture { enlarge(model) }
            .help(L("点击放大"))
    }

    private var usdtCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("USDT", systemImage: "bitcoinsign.circle")
                .font(.headline)
            Text("海外赞助")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("接收 USDT")
                .font(.caption)
            Text(usdtAddress)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(usdtAddress, forType: .string)
                copiedUSDTAddress = true
            } label: {
                Label(LocalizedStringKey(copiedUSDTAddress ? "地址已复制" : "复制地址"), systemImage: copiedUSDTAddress ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DeveloperCredit: Identifiable {
    let name: String
    let username: String
    let role: LocalizedStringKey

    var id: String { username }

    var profileURL: URL {
        URL(string: "https://github.com/\(username)")!
    }
}

private struct SponsorQRModel: Identifiable, Equatable {
    let id: String
    let resource: String
    let fileExtension: String
    let title: String
    let subtitle: String
}

private enum SponsorQRImageCache {
    private static let lock = NSLock()
    private static var images: [String: NSImage] = [:]

    static func cachedImage(resource: String, fileExtension: String, maxPixelSize: Int) -> NSImage? {
        let key = "\(resource).\(fileExtension)@\(maxPixelSize)"
        lock.lock()
        defer { lock.unlock() }
        return images[key]
    }

    static func loadImage(resource: String, fileExtension: String, maxPixelSize: Int) -> NSImage? {
        let key = "\(resource).\(fileExtension)@\(maxPixelSize)"
        if let existing = cachedImage(resource: resource, fileExtension: fileExtension, maxPixelSize: maxPixelSize) {
            return existing
        }
        guard let url = Bundle.main.url(forResource: resource, withExtension: fileExtension),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        lock.lock()
        images[key] = image
        lock.unlock()
        return image
    }
}

private struct SponsorQRImageView: View {
    let resource: String
    let fileExtension: String
    let maxPixelSize: Int
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image = image ?? SponsorQRImageCache.cachedImage(
                resource: resource,
                fileExtension: fileExtension,
                maxPixelSize: maxPixelSize
            ) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
            } else {
                Color.primary.opacity(0.05)
            }
        }
        .task(id: "\(resource).\(fileExtension)@\(maxPixelSize)") {
            if let cached = SponsorQRImageCache.cachedImage(
                resource: resource,
                fileExtension: fileExtension,
                maxPixelSize: maxPixelSize
            ) {
                image = cached
                return
            }
            let resource = resource
            let fileExtension = fileExtension
            let maxPixelSize = maxPixelSize
            let loaded = await Task.detached(priority: .userInitiated) {
                SponsorQRImageCache.loadImage(
                    resource: resource,
                    fileExtension: fileExtension,
                    maxPixelSize: maxPixelSize
                )
            }.value
            if !Task.isCancelled {
                image = loaded
            }
        }
    }
}

private struct SponsorQRCode: View {
    let resource: String
    let fileExtension: String
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey

    var body: some View {
        VStack(spacing: 6) {
            SponsorQRImageView(resource: resource, fileExtension: fileExtension, maxPixelSize: 320)
                .frame(width: 118, height: 154)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            Text(title).font(.headline)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(width: 118)
    }
}

struct AboutUsView_Previews: PreviewProvider {
    static var previews: some View {
        AboutUsView()
    }
}
