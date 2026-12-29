//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import SwiftUI

struct GeneralPage: SettingsPage {
    @Bindable var viewModel: GlobalSettingsViewModel
    @ObservedObject private var updateManager = UpdateManager.shared

    @State private var librarySources: [WallpaperLibrarySource]
    @State private var showMirrorWarning = false

    private var apiKeyIsEmpty: Bool {
        viewModel.settings.normalizedSteamAPIKey.isEmpty
    }

    init(globalSettings viewModel: GlobalSettingsViewModel) {
        self.viewModel = viewModel
        _librarySources = State(initialValue: [])
    }

    private func applyEndpointChange() {
        AppDelegate.shared.workshopViewModel.items = []
        AppDelegate.shared.workshopViewModel.currentPage = 1
        AppDelegate.shared.workshopViewModel.search()
    }

    private func refreshLibrarySources() {
        DispatchQueue.global(qos: .userInitiated).async {
            let sources = WallpaperLibrary.shared.librarySources
            DispatchQueue.main.async {
                librarySources = sources
            }
        }
    }

    private func chooseDirectory(message: String, completion: @escaping (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = L("选择")
        panel.message = L(message)
        panel.begin { resp in
            if resp == .OK, let url = panel.url { completion(url) }
        }
    }

    @ViewBuilder
    private func librarySourceRow(_ source: WallpaperLibrarySource) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(source.title).font(.callout)
                if source.role == .managedWorkshop {
                    Text("当前下载位置")
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.15))
                        .clipShape(Capsule())
                } else if !source.exists {
                    Text("尚未创建")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Text(source.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(source.url.path(percentEncoded: false))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
            HStack {
                if source.role == .steam || source.role == .customSteam {
                    Button("选择目录…") {
                        chooseDirectory(message: "选择 Wallpaper Engine 创意工坊壁纸所在目录（431960）") { url in
                            WallpaperLibrary.shared.setWorkshopDirectory(url)
                            refreshLibrarySources()
                            AppDelegate.shared.contentViewModel.refresh()
                        }
                    }
                } else if source.role == .imported {
                    Button("选择目录…") {
                        chooseDirectory(message: "选择用于存放导入壁纸的目录") { url in
                            WallpaperLibrary.shared.setImportedDirectory(url)
                            refreshLibrarySources()
                            AppDelegate.shared.contentViewModel.refresh()
                        }
                    }
                }
                Button("在访达中显示") {
                    if !source.exists {
                        try? FileManager.default.createDirectory(at: source.url, withIntermediateDirectories: true)
                    }
                    NSWorkspace.shared.activateFileViewerSelecting([source.url])
                    refreshLibrarySources()
                }
                if source.role == .customSteam && WallpaperLibrary.shared.isWorkshopDirectoryCustomized {
                    Button("恢复默认") {
                        WallpaperLibrary.shared.setWorkshopDirectory(nil)
                        refreshLibrarySources()
                        AppDelegate.shared.contentViewModel.refresh()
                    }
                } else if source.role == .imported && WallpaperLibrary.shared.isImportedDirectoryCustomized {
                    Button("恢复默认") {
                        WallpaperLibrary.shared.setImportedDirectory(nil)
                        refreshLibrarySources()
                        AppDelegate.shared.contentViewModel.refresh()
                    }
                }
            }
        }
    }

    var body: some View {
        Form {
            Section {
                HStack {
                    Text("安装、修复、清理或卸载编辑器。")
                    Spacer()
                    Button("管理编辑器…") { EditorManager.shared.manage() }
                }
            } header: {
                Label("编辑器", systemImage: "pencil.and.outline")
            }

            Section {
                Picker("启动时显示", selection: $viewModel.settings.startupSection) {
                    ForEach(MainSection.allCases, id: \.self) { section in
                        Text(section.title).tag(section)
                    }
                }
                Text("保存后在下次启动 Mirage 时生效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("开机时自动启动 Mirage", isOn: $viewModel.settings.autoStart)
                if viewModel.loginItemStatus == .requiresApproval {
                    HStack {
                        Label(L("需要在系统设置中批准"), systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Spacer()
                        Button(L("打开登录项设置")) {
                            viewModel.openLoginItemSettings()
                        }
                    }
                } else if let loginItemError = viewModel.loginItemError {
                    Label(loginItemError, systemImage: "xmark.circle.fill")
                        .foregroundStyle(.red)
                }
                Toggle(L("隐藏菜单栏图标"), isOn: Binding(
                    get: { viewModel.settings.shouldHideMenuBarIcon },
                    set: { viewModel.settings.hideMenuBarIcon = $0 }
                ))
                Picker("菜单栏图标", selection: Binding(
                    get: { viewModel.settings.shouldUseMonochromeMenuBarIcon },
                    set: { viewModel.settings.monochromeMenuBarIcon = $0 }
                )) {
                    Text("彩色").tag(false)
                    Text("黑白").tag(true)
                }
            } header: {
                Label("启动", systemImage: "star.fill")
            }

            Section {
                Toggle("自动检查更新", isOn: Binding(
                    get: { viewModel.settings.shouldAutomaticallyUpdate },
                    set: { viewModel.settings.automaticUpdatesEnabled = $0 }
                ))
                    .onChange(of: viewModel.settings.shouldAutomaticallyUpdate) { _, _ in
                        UpdateManager.shared.applyAutomaticUpdatePreference()
                    }
                Toggle("接收测试版更新", isOn: Binding(
                    get: { viewModel.settings.shouldReceivePrereleaseUpdates },
                    set: { viewModel.settings.receivePrereleaseUpdates = $0 }
                ))
                .onChange(of: viewModel.settings.shouldReceivePrereleaseUpdates) { _, _ in
                    UpdateManager.shared.applyUpdateChannelPreference()
                }
                LabeledContent("更新状态") {
                    HStack(spacing: 6) {
                        if updateManager.isChecking {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: updateManager.statusSymbolName)
                        }
                        Text(updateManager.statusText)
                    }
                    .foregroundStyle(.secondary)
                }
                Button("立即检查更新") {
                    updateManager.checkForUpdates(nil)
                }
                .disabled(updateManager.isChecking)
                Text("开启后，Mirage 会在启动时及后台定期检查更新，发现新版本时提示，由你确认后下载和安装；关闭后仍可手动检查。开启测试版后，Mirage 也会检查测试版更新。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Label("软件更新", systemImage: "arrow.triangle.2.circlepath")
            }

            Section {
                Picker("语言", selection: $viewModel.settings.language) {
                    Text("跟随系统").tag(GSLocalization.followSystem)
                    Text("English").tag(GSLocalization.en_US)
                    Text("简体中文").tag(GSLocalization.zh_CN)
                    Text("繁體中文").tag(GSLocalization.zh_TW)
                }
            } header: {
                Label("语言", systemImage: "character.bubble")
            }

            Section {
                Picker("默认填充模式", selection: Binding(
                    get: { viewModel.settings.effectiveDefaultFillMode },
                    set: { viewModel.settings.defaultFillMode = $0 }
                )) {
                    ForEach(FillMode.allCases) { Text($0.displayName).tag($0) }
                }
                Text("适用于跟随全局设置的图片和视频壁纸。")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("竖图模糊填充", isOn: Binding(
                    get: { viewModel.settings.shouldBlurPortraitImages },
                    set: { viewModel.settings.blurPortraitImages = $0 }
                ))
                Text("在适应模式下，用竖版静态图片的模糊背景填充两侧，保留完整原图。")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Label("壁纸布局", systemImage: "aspectratio")
            }

            Section {
                Picker("外观", selection: $viewModel.settings.appearance) {
                    Text("浅色").tag(GSAppearance.light)
                    Text("深色").tag(GSAppearance.dark)
                    Text("跟随系统").tag(GSAppearance.followSystem)
                }

                Toggle("主窗口毛玻璃", isOn: Binding(
                    get: { viewModel.settings.shouldBlurMainWindow },
                    set: { viewModel.settings.blurMainWindow = $0 }
                ))
                Text("透过主窗口背景显示桌面或后方窗口的模糊画面。系统开启“减少透明度”时暂停此效果。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("覆盖壁纸", isOn: Binding(
                    get: { viewModel.settings.shouldOverrideWallpaper },
                    set: { viewModel.settings.overrideWallpaper = $0 }
                ))
                Text("Mirage 会用当前壁纸的画面替换系统桌面图片，让菜单栏与程序坞的取色与壁纸一致。开启后将持续覆盖，退出 Mirage 后依然保留；关闭时仅在 Mirage 运行期间覆盖，退出会自动还原你原本的桌面图片。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("刘海屏优化", isOn: Binding(
                    get: { viewModel.settings.shouldOptimizeNotch },
                    set: { viewModel.settings.notchOptimization = $0 }
                ))
                Text("将 Mirage 生成的静态桌面图片顶部刘海区域设为黑色，不改变动态壁纸的布局。仅对带刘海的显示器生效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if #available(macOS 26, *) {
                    Toggle("自动清理 macOS 壁纸缓存", isOn: Binding(
                        get: { viewModel.settings.shouldAutomaticallyCleanWallpaperCache },
                        set: { viewModel.settings.automaticWallpaperCacheCleaning = $0 }
                    ))
                    Button("立即清理壁纸缓存…") {
                        DesktopOverrideService.shared.requestSystemCacheAccessAndClean()
                    }
                    Text("Mirage 只会清理自己产生且已不再使用的缓存。首次手动清理时，macOS 可能要求你授权 Wallpaper Agent 的图像缓存目录。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Label("外观", systemImage: "paintpalette.fill")
            }

            Section {
                HStack {
                    Text("全局音量")
                    MirageSlider(value: $viewModel.settings.masterVolume, in: 0...1)
                        .onChange(of: viewModel.settings.masterVolume) { _, _ in
                            AppDelegate.shared.wallpaperViewModel.reapplyVolume()
                        }
                    Text("\(Int(viewModel.settings.masterVolume * 100))%")
                        .monospacedDigit().frame(width: 40)
                }
                Toggle("全局静音", isOn: $viewModel.settings.globalMuted)
                    .onChange(of: viewModel.settings.globalMuted) { _, _ in
                        AppDelegate.shared.wallpaperViewModel.reapplyVolume()
                    }
            } header: {
                Label("音频", systemImage: "speaker.wave.3.fill")
            }

            Section {
                ForEach(librarySources) { source in
                    librarySourceRow(source)
                }

                Toggle("自动刷新壁纸库", isOn: $viewModel.settings.autoRefresh)
            } header: {
                Label("壁纸库", systemImage: "folder.fill")
            }

            DirectWorkshopSettingsSection()

            if MirageRegion.isMainlandChina {
                Section {
                    Picker("Steam API 线路", selection: $viewModel.settings.steamAPIEndpoint) {
                        Text("Steam 官方 Web API").tag(GSSteamAPIEndpoint.official)
                        Text("SteamCF 镜像").tag(GSSteamAPIEndpoint.mirror)
                    }
                    .onChange(of: viewModel.settings.steamAPIEndpoint) { _, newValue in
                        if newValue == .mirror {
                            showMirrorWarning = true
                        } else {
                            applyEndpointChange()
                        }
                    }
                } header: {
                    Label("创意工坊", systemImage: "network")
                }
                .alert("SteamCF 镜像警告", isPresented: $showMirrorWarning) {
                    Button("仍要使用") {
                        applyEndpointChange()
                    }
                    Button("取消", role: .cancel) {
                        viewModel.settings.steamAPIEndpoint = .official
                    }
                } message: {
                    Text("该镜像仅允许中国大陆用户访问，且并非 Steam 官方服务，不保证安全性和可用性。它只代理浏览 API，不能加速 Steam 登录或壁纸下载。")
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 4) {
                    if !viewModel.settings.hasValidCustomSteamAPIKey {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "exclamationmark.key.fill")
                                .font(.title2)
                                .foregroundStyle(.orange)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(LocalizedStringKey(apiKeyIsEmpty ? "请设置您自己的 Steam Web API Key" : "Steam Web API Key 格式无效"))
                                    .font(.callout)
                                    .bold()
                                Text(apiKeyIsEmpty
                                     ? "内置 Key 由所有用户共享，可能因请求过多而暂时不可用。设置专属 Key 可显著提高创意工坊浏览稳定性。它只用于浏览，不影响 Steam 登录和壁纸下载。"
                                     : "Steam Web API Key 应为 32 位十六进制字符。当前将继续使用内置 Key。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(10)
                        .background(Color.orange.opacity(0.1))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }

                    TextField("Steam Web API Key", text: $viewModel.settings.steamAPIKey)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                    if viewModel.settings.hasValidCustomSteamAPIKey {
                        Label("已设置专属 API Key", systemImage: "checkmark.seal.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                    Text("可前往 [Steam API Key 申请页面](https://steamcommunity.com/dev/apikey) 申请，并按页面要求填写域名。Key 仅用于 Mirage 在本机请求创意工坊浏览数据，请勿分享。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Label("Steam API Key", systemImage: "key.fill")
            }

            Section {
                Toggle(L("开发模式"), isOn: Binding(
                    get: { viewModel.settings.isDeveloperModeEnabled },
                    set: { viewModel.settings.developerMode = $0 }
                ))
                HStack {
                    Text("重置所有设置")
                    Spacer()
                    Button {
                        viewModel.settings = GlobalSettings()
                    } label: {
                        Text("重置").frame(width: 100)
                    }
                    .tint(.red)
                    .buttonStyle(.borderedProminent)
                }
            } header: {
                Label("高级", systemImage: "wrench.and.screwdriver.fill")
            }
        }
        .formStyle(.grouped)
        .task {
            let sources = await Task.detached(priority: .userInitiated) {
                WallpaperLibrary.shared.librarySources
            }.value
            if !Task.isCancelled {
                librarySources = sources
            }
        }
    }
}
