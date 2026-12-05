import SwiftUI

struct ScreenSaverPage: SettingsPage {
    private struct Status {
        let isInstalled: Bool
        let configuredTitle: String

        init(manager: ScreenSaverManager) {
            isInstalled = manager.isInstalled
            configuredTitle = manager.configuredWallpaperTitle() ?? "尚未选择"
        }
    }

    @Bindable var viewModel: GlobalSettingsViewModel
    @Bindable private var wallpaperViewModel: WallpaperViewModel
    @ObservedObject private var dynamicLockScreenManager = DynamicLockScreenManager.shared
    @ObservedObject private var screenSaverDynamicLockScreenManager = ScreenSaverDynamicLockScreenManager.shared
    @ObservedObject private var followService = WallpaperFollowService.shared
    @State private var followDisplays = DisplayRegistry.shared.connected
    @State private var status: Status
    @State private var message = ""
    @State private var showingError = false
    @State private var showingFullDiskAccessPrompt = false
    @State private var isWorking = false

    init(globalSettings viewModel: GlobalSettingsViewModel) {
        self.viewModel = viewModel
        wallpaperViewModel = AppDelegate.shared.wallpaperViewModel
        _status = State(initialValue: Status(manager: .shared))
    }

    private var manager: ScreenSaverManager { .shared }
    private var wallpaper: WEWallpaper { wallpaperViewModel.currentWallpaper }
    private func refreshStatus() {
        status = Status(manager: manager)
    }

    var body: some View {
        Form {
            Section {
                Toggle("屏保跟随桌面", isOn: Binding(
                    get: { viewModel.settings.screenSaverFollowsDesktop ?? false },
                    set: { viewModel.settings.screenSaverFollowsDesktop = $0 }
                ))
                Toggle("动态锁屏跟随桌面", isOn: Binding(
                    get: { viewModel.settings.lockScreenFollowsDesktop ?? false },
                    set: { viewModel.settings.lockScreenFollowsDesktop = $0 }
                ))
                if followDisplays.count > 1 || viewModel.settings.wallpaperFollowDisplayKey != nil {
                    Picker("跟随来源", selection: Binding(
                        get: { viewModel.settings.wallpaperFollowDisplayKey ?? "" },
                        set: { viewModel.settings.wallpaperFollowDisplayKey = $0.isEmpty ? nil : $0 }
                    )) {
                        Text("系统主显示器").tag("")
                        ForEach(followDisplays) { display in
                            Text(display.name).tag(display.key.rawValue)
                        }
                        if let key = viewModel.settings.wallpaperFollowDisplayKey,
                           !followDisplays.contains(where: { $0.key.rawValue == key }) {
                            Text("未连接的显示器").tag(key)
                        }
                    }
                }
                if viewModel.settings.screenSaverFollowsDesktop ?? false {
                    followStatus(followService.screenSaverStatus, target: .screenSaver)
                }
                if viewModel.settings.lockScreenFollowsDesktop ?? false {
                    followStatus(followService.lockScreenStatus, target: .lockScreen)
                }
            } header: {
                Label("自动跟随桌面", systemImage: "arrow.triangle.2.circlepath")
            } footer: {
                Text("保存后生效。手动选择壁纸和播放列表切换都会同步。默认跟随系统主显示器；屏保支持网页壁纸。来源未连接或目标不支持当前壁纸时保留上次配置。")
                    .font(.caption)
            }

            Section {
                HStack {
                    Label(LocalizedStringKey(status.isInstalled ? "Mirage 动态屏保已安装" : "Mirage 动态屏保尚未安装"),
                          systemImage: status.isInstalled ? "checkmark.seal.fill" : "rectangle.dashed")
                        .foregroundStyle(status.isInstalled ? .green : .secondary)
                    Spacer()
                    Button(LocalizedStringKey(status.isInstalled ? "重新安装" : "安装")) {
                        performAsync { try manager.install() }
                    }
                    if status.isInstalled {
                        Button("卸载", role: .destructive) {
                            followService.beginManualConfiguration(.screenSaver)
                            performAsync { try manager.uninstall() }
                        }
                    }
                }
                .disabled(isWorking)
                if isWorking {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("正在更新屏保组件…").foregroundStyle(.secondary)
                    }
                }
                Button("打开系统屏保设置") { manager.openSystemSettings() }
                    .disabled(!status.isInstalled)
            } header: {
                Label("屏保组件", systemImage: "sparkles.tv")
            } footer: {
                Text("Mirage 会把独立的屏保组件安装到当前用户的“Library/Screen Savers”目录。安装后仍需在系统设置中选择 Mirage。")
                    .font(.caption)
            }

            Section {
                LabeledContent("当前屏保壁纸", value: status.configuredTitle)
                LabeledContent("正在播放", value: wallpaper.presentationIsValid ? wallpaper.project.title : "无")
                Button("将正在播放的壁纸设为屏保") {
                    performLockScreenConfiguration { try await configureCurrentWallpaper() }
                }
                .disabled(!wallpaper.presentationIsValid || wallpaper.kind == .unsupported)
            } header: {
                Label("屏保壁纸", systemImage: "photo.on.rectangle.angled")
            } footer: {
                Text("屏保始终静音，并保存当前预设、自定义属性、色彩和帧率设置。视频与场景还会保存填充方式。之后对同一壁纸的自定义修改会自动同步。")
                    .font(.caption)
            }

            Section {
                Text("视频、场景和网页壁纸由独立屏保组件加载，不要求 Mirage 主程序保持运行。屏保始终静音；网页视频和动画继续播放，音频响应使用静默输入。")
                    .foregroundStyle(.secondary)
            } header: {
                Label("运行方式", systemImage: "info.circle")
            }

            Section {
                Toggle("启用动态锁屏方案 A", isOn: Binding(
                    get: { dynamicLockScreenManager.isEnabled },
                    set: { dynamicLockScreenManager.setEnabled($0) }
                ))
                .disabled(!dynamicLockScreenManager.isAvailable)
                if dynamicLockScreenManager.isEnabled {
                    HStack(spacing: 8) {
                        if dynamicLockScreenManager.connectionState == .preparing {
                            ProgressView().controlSize(.small)
                        }
                        Text(dynamicLockScreenManager.connectionStatusMessage)
                            .foregroundStyle(.secondary)
                    }
                }
                if let registrationErrorMessage = dynamicLockScreenManager.registrationErrorMessage {
                    Text(registrationErrorMessage)
                        .foregroundStyle(.red)
                }
                if dynamicLockScreenManager.canRetryConnection {
                    Button(LocalizedStringKey("重试动态锁屏连接")) {
                        dynamicLockScreenManager.retryConnection()
                    }
                }
                if !dynamicLockScreenManager.isAvailable {
                    Text(LocalizedStringKey("动态锁屏需要 macOS 26 或更高版本。"))
                        .foregroundStyle(.secondary)
                } else {
                    LabeledContent("方案 A 锁屏壁纸", value: dynamicLockScreenManager.configuredWallpaperTitle ?? L("尚未设置"))
                    Button("将正在播放的壁纸设为动态锁屏") {
                        performLockScreenConfiguration { try await configureCurrentDynamicLockScreen() }
                    }
                    .disabled(isWorking || !dynamicLockScreenManager.canUse || !wallpaper.presentationIsValid || (wallpaper.kind != .video && wallpaper.kind != .scene))
                    Button("打开系统墙纸设置") {
                        dynamicLockScreenManager.openSystemSettings()
                    }
                    Text(LocalizedStringKey("动态锁屏使用逆向得到的系统 API，可能随 macOS 更新失效。动态锁屏支持视频和场景壁纸。启用后请前往墙纸内切换为Mirage动态锁屏。"))
                        .foregroundStyle(.secondary)
                }
                Toggle("启用动态锁屏方案 B", isOn: Binding(
                    get: { screenSaverDynamicLockScreenManager.isEnabled },
                    set: { screenSaverDynamicLockScreenManager.setEnabled($0) }
                ))
                .disabled(!screenSaverDynamicLockScreenManager.isAvailable)
                if let recoveryErrorMessage = screenSaverDynamicLockScreenManager.recoveryErrorMessage {
                    Text(recoveryErrorMessage).foregroundStyle(.red)
                }
                if !screenSaverDynamicLockScreenManager.isAvailable {
                    Text(LocalizedStringKey("动态锁屏方案 B 需要 macOS 14.2 或更高版本。"))
                        .foregroundStyle(.secondary)
                } else {
                    LabeledContent("方案 B 锁屏壁纸", value: screenSaverDynamicLockScreenManager.configuredWallpaperTitle ?? L("尚未设置"))
                    Button("将正在播放的壁纸设为方案 B 锁屏") {
                        performLockScreenConfiguration { try await configureCurrentScreenSaverDynamicLockScreen() }
                    }
                    .disabled(isWorking || !screenSaverDynamicLockScreenManager.isEnabled || !wallpaper.presentationIsValid || (wallpaper.kind != .video && wallpaper.kind != .scene))
                    Text(LocalizedStringKey("方案 B 使用 Mirage 屏保组件，仅在锁屏时临时接管系统墙纸槽位，解锁后恢复原桌面配置。"))
                        .foregroundStyle(.secondary)
                }
            } header: {
                Label("动态锁屏", systemImage: "lock.rectangle")
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: DisplayRegistry.didChangeNotification)) { _ in
            followDisplays = DisplayRegistry.shared.connected
        }
        .onReceive(DistributedNotificationCenter.default().publisher(
            for: Notification.Name("cn.laobamac.Mirage.screensaver.configurationChanged"))
            .receive(on: DispatchQueue.main)) { _ in refreshStatus() }
        .onReceive(followService.$screenSaverStatus) { _ in refreshStatus() }
        .alert("屏保操作失败", isPresented: $showingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(message)
        }
        .alert("动态锁屏需要完全磁盘访问权限", isPresented: $showingFullDiskAccessPrompt) {
            Button("打开完全磁盘访问权限设置") {
                dynamicLockScreenManager.openFullDiskAccessSettings()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("由于当前 Mirage 版本未使用开发者证书签名，macOS 不允许 Mirage 与动态锁屏扩展共享部署文件。请在“隐私与安全性 > 完全磁盘访问权限”中添加并启用 Mirage，然后重新打开 Mirage 并再次设置动态锁屏。")
        }
        .sheet(isPresented: $dynamicLockScreenManager.isConfirmationPresented) {
            DynamicLockScreenConfirmationSheet(manager: dynamicLockScreenManager)
        }
        .sheet(isPresented: $screenSaverDynamicLockScreenManager.isConfirmationPresented) {
            ScreenSaverDynamicLockScreenConfirmationSheet(manager: screenSaverDynamicLockScreenManager)
        }
    }

    @ViewBuilder
    private func followStatus(_ status: WallpaperFollowService.Status, target: WallpaperFollowService.Target) -> some View {
        HStack {
            LabeledContent(LocalizedStringKey(target == .screenSaver ? "屏保同步状态" : "锁屏同步状态")) {
                Text(status.message)
                    .foregroundStyle(.secondary)
            }
            if case .failed = status {
                Button("重试同步") { followService.retry(target) }
            } else if status == .waitingForScreenSaver {
                Button("安装并同步") { followService.retry(target) }
            }
        }
    }

    private func configureCurrentWallpaper() async throws {
        followService.beginManualConfiguration(.screenSaver)
        let requestID = manager.beginConfigurationRequest()
        let wallpaper = wallpaperViewModel.currentWallpaper
        let sourceDisplay = wallpaperViewModel.selectedDisplayKey
        let requestedAt = ProcessInfo.processInfo.systemUptime
        await wallpaperViewModel.refreshScriptStorage(for: wallpaper)
        let runtime = wallpaperViewModel.loadRuntime(for: wallpaper)
        let properties = wallpaperViewModel.effectiveProperties(for: wallpaper, runtime: runtime)
        let fps = Int(viewModel.settings.fps)
        var context = ScreenSaverManager.ConfigurationContext(
            wallpaperID: wallpaper.id, runtime: runtime, fps: fps, sourceDisplay: sourceDisplay)
        context.capturedAt = requestedAt
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    try manager.configure(with: wallpaper, runtime: runtime, properties: properties,
                                          fps: fps, context: context, requestID: requestID)
                })
            }
        }
        wallpaperViewModel.saveRuntime()
    }

    private func configureCurrentDynamicLockScreen() async throws {
        guard wallpaper.kind == .video || wallpaper.kind == .scene else {
            throw DynamicLockScreenError.unsupportedWallpaper
        }
        let displayIDs = wallpaperViewModel.connectedDisplays.compactMap { DisplayRegistry.shared.displayID(for: $0.key) }
        try await dynamicLockScreenManager.configureCurrentWallpaper(
            wallpaperViewModel.currentWallpaper,
            runtime: wallpaperViewModel.runtime,
            properties: wallpaperViewModel.effectiveProperties(for: wallpaperViewModel.currentWallpaper),
            fps: Int(viewModel.settings.fps),
            displayIDs: displayIDs
        )
    }

    private func configureCurrentScreenSaverDynamicLockScreen() async throws {
        try await screenSaverDynamicLockScreenManager.configureCurrentWallpaper(
            wallpaperViewModel.currentWallpaper,
            runtime: wallpaperViewModel.runtime,
            properties: wallpaperViewModel.effectiveProperties(for: wallpaperViewModel.currentWallpaper),
            fps: Int(viewModel.settings.fps)
        )
    }

    private func perform(_ operation: () throws -> Void) {
        do {
            try operation()
            refreshStatus()
        } catch {
            show(error)
        }
    }

    private func performLockScreenConfiguration(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !isWorking else { return }
        isWorking = true
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await operation()
                refreshStatus()
            } catch is CancellationError {
                return
            } catch {
                show(error)
            }
        }
    }

    private func performAsync(_ operation: @escaping () throws -> Void) {
        isWorking = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try operation() }
            DispatchQueue.main.async {
                isWorking = false
                switch result {
                case .success:
                    refreshStatus()
                    followService.refresh()
                case .failure(let error): show(error)
                }
            }
        }
    }

    private func show(_ error: Error) {
        if case DynamicLockScreenError.fullDiskAccessRequired = error {
            showingFullDiskAccessPrompt = true
            return
        }
        message = error.localizedDescription
        showingError = true
    }
}
