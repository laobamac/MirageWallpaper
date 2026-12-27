//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import SwiftUI

protocol SubviewOfContentView: View {
    var viewModel: ContentViewModel { get set }
}

enum MainSection: String, CaseIterable, Hashable {
    case installed
    case discover
    case workshop
    case subscriptions

    var title: String {
        switch self {
        case .installed: return L("已安装")
        case .discover: return L("发现")
        case .workshop: return L("创意工坊")
        case .subscriptions: return L("已订阅")
        }
    }
}

final class MainNavigationModel: ObservableObject {
    @Published var selection: MainSection
    @Published var isMobileDevicesPresented = false

    init(selection: MainSection = .installed) {
        self.selection = selection
    }
}

private struct FilterSidebarLayout<Sidebar: View, Content: View>: View {
    private let viewModel: ContentViewModel
    private let sidebar: () -> Sidebar
    private let content: () -> Content
    @State private var hasMountedSidebar: Bool

    init(
        viewModel: ContentViewModel,
        @ViewBuilder sidebar: @escaping () -> Sidebar,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.viewModel = viewModel
        self.sidebar = sidebar
        self.content = content
        _hasMountedSidebar = State(initialValue: viewModel.isFilterReveal)
    }

    var body: some View {
        let isPresented = viewModel.isFilterReveal
        ZStack(alignment: .leading) {
            content()
                .padding(.leading, isPresented ? 235 : 0)
                .animation(nil, value: isPresented)
            if hasMountedSidebar || isPresented {
                sidebar()
                    .frame(width: 225)
                    .offset(x: isPresented ? 0 : -225)
                    .opacity(isPresented ? 1 : 0)
                    .allowsHitTesting(isPresented)
                    .accessibilityHidden(!isPresented)
                    .animation(.easeInOut(duration: 0.18), value: isPresented)
            }
        }
        .clipped()
        .onChange(of: isPresented) { _, presented in
            if presented && !hasMountedSidebar {
                hasMountedSidebar = true
            }
        }
    }
}

private struct ContentInspectorColumn: View {
    @Environment(GlobalSettingsViewModel.self) private var globalSettingsViewModel
    var viewModel: ContentViewModel
    var wallpaperViewModel: WallpaperViewModel
    var workshopViewModel: WorkshopViewModel
    @ObservedObject var navigationModel: MainNavigationModel
    let interfaceActive: Bool

    var body: some View {
        let showCreatorProfile = workshopViewModel.showCreatorProfile
        let showWallpaperPreview = !showCreatorProfile &&
            (navigationModel.selection == .installed || workshopViewModel.showCustomization)
        let showWorkshopDetail = !showCreatorProfile &&
            navigationModel.selection != .installed && !workshopViewModel.showCustomization

        ZStack {
            WallpaperPreview(
                contentViewModel: viewModel,
                wallpaperViewModel: wallpaperViewModel,
                workshopViewModel: workshopViewModel,
                isActive: interfaceActive && showWallpaperPreview
            )
            .frame(maxWidth: 320)
            .sectionVisibility(showWallpaperPreview)

            WorkshopItemDetail(
                item: workshopViewModel.selectedItem,
                workshopViewModel: workshopViewModel,
                isActive: interfaceActive && showWorkshopDetail
            )
            .frame(maxWidth: 320)
            .sectionVisibility(showWorkshopDetail)

            if showCreatorProfile,
               let creator = workshopViewModel.selectedCreator {
                CreatorProfileView(
                    creator: creator,
                    workshopViewModel: workshopViewModel,
                    animatedPreviewMode: globalSettingsViewModel.animatedPreviewPlaybackMode
                )
                .frame(maxWidth: 420)
            }
        }
        .frame(
            minWidth: showCreatorProfile ? 360 : 320,
            idealWidth: showCreatorProfile ? 420 : 320,
            maxWidth: showCreatorProfile ? 420 : 360
        )
        .layoutPriority(1)
    }
}

private struct MobileTransferOverlayContainer: View {
    var viewModel: ContentViewModel
    @ObservedObject var navigationModel: MainNavigationModel

    var body: some View {
        MobileTransferOverlay(bottomInset: viewModel.isGridMultiSelectActive ? (navigationModel.selection == .installed ? 230 : 132) : 22)
    }
}

private struct ContentModalsModifier: ViewModifier {
    @Environment(GlobalSettingsViewModel.self) private var globalSettingsViewModel
    @Bindable var viewModel: ContentViewModel
    @Bindable var wallpaperViewModel: WallpaperViewModel
    @Bindable var workshopViewModel: WorkshopViewModel
    @ObservedObject var navigationModel: MainNavigationModel
    @ObservedObject private var shortcutManager = WallpaperShortcutManager.shared
    @ObservedObject private var bakeService = WallpaperBakeService.shared
    @ObservedObject private var dynamicLockScreenManager = DynamicLockScreenManager.shared
    @ObservedObject private var screenSaverDynamicLockScreenManager = ScreenSaverDynamicLockScreenManager.shared
    @StateObject private var steamSetupViewModel = SteamSetupViewModel()

    private enum BatchSendFollowUp {
        case sceneExport(SceneMobileExportRequest)
        case manageDevices
    }

    @State private var pendingSceneFileExport: (wallpapers: [WEWallpaper], options: SceneMobileExportOptions)?
    @State private var pendingBatchSendFollowUp: BatchSendFollowUp?

    func body(content: Content) -> some View {
        @Bindable var globalSettingsViewModel = globalSettingsViewModel
        content
            .confirmationDialog("删除壁纸",
                                isPresented: $viewModel.isUnsubscribeConfirming) {
                if let wallpaper = viewModel.hoveredWallpaper {
                    let url = wallpaper.wallpaperDirectory
                    Button("立即删除", role: .destructive) {
                        WEWallpaper.invalidateSizeCache()
                        do { try WallpaperLibrary.shared.delete(wallpaper) }
                        catch {
                            viewModel.alertImportModal(which: .batch(error.localizedDescription))
                            return
                        }
                        viewModel.forgetRemovedWallpaper(url)
                        wallpaperViewModel.removeWallpaper(at: url)
                        viewModel.hoveredWallpaper = nil
                        viewModel.refresh()
                    }
                    Button("移到废纸篓") {
                        WEWallpaper.invalidateSizeCache()
                        do { try WallpaperLibrary.shared.trash(wallpaper) }
                        catch {
                            viewModel.alertImportModal(which: .batch(error.localizedDescription))
                            return
                        }
                        viewModel.forgetRemovedWallpaper(url)
                        wallpaperViewModel.removeWallpaper(at: url)
                        viewModel.hoveredWallpaper = nil
                        viewModel.refresh()
                    }
                }
                Button("取消", role: .cancel) {
                    viewModel.hoveredWallpaper = nil
                }
            } message: {
                Text(L("确定要删除“%@”吗？", viewModel.hoveredWallpaper?.project.title ?? L("该壁纸")))
            }
            .alert(isPresented: $viewModel.importAlertPresented, error: viewModel.importAlertError) { }
            .alert(item: $viewModel.screenSaverFeedback) { feedback in
                if feedback.action == .openFullDiskAccess {
                    return Alert(
                        title: Text(feedback.title),
                        message: Text(feedback.message),
                        primaryButton: .default(Text("打开完全磁盘访问权限设置")) {
                            dynamicLockScreenManager.openFullDiskAccessSettings()
                        },
                        secondaryButton: .cancel(Text("取消"))
                    )
                }
                return Alert(
                    title: Text(feedback.title),
                    message: Text(feedback.message),
                    dismissButton: .default(Text("好"))
                )
            }
            .sheet(item: $viewModel.folderEdit) { edit in
                LibraryFolderEditor(model: viewModel, edit: edit)
            }
            .sheet(isPresented: $dynamicLockScreenManager.isConfirmationPresented) {
                DynamicLockScreenConfirmationSheet(manager: dynamicLockScreenManager)
            }
            .sheet(isPresented: $screenSaverDynamicLockScreenManager.isConfirmationPresented) {
                ScreenSaverDynamicLockScreenConfirmationSheet(manager: screenSaverDynamicLockScreenManager)
            }
            .alert(
                "Steam 收藏",
                isPresented: Binding(
                    get: { workshopViewModel.favoriteActionError != nil },
                    set: { if !$0 { workshopViewModel.dismissFavoriteActionError() } }
                )
            ) {
                Button("确定", role: .cancel) {
                    workshopViewModel.dismissFavoriteActionError()
                }
            } message: {
                Text(workshopViewModel.favoriteActionError ?? "")
            }
            .alert(
                "需要基础壁纸",
                isPresented: Binding(
                    get: { workshopViewModel.presetDependencyPrompt != nil },
                    set: { if !$0 { workshopViewModel.dismissPresetDependencyPrompt() } }
                ),
                presenting: workshopViewModel.presetDependencyPrompt
            ) { prompt in
                Button("一起下载") {
                    workshopViewModel.confirmPresetDependencyDownload(prompt)
                }
                Button("暂不", role: .cancel) {
                    workshopViewModel.dismissPresetDependencyPrompt()
                }
            } message: { prompt in
                Text(prompt.message)
            }
            .sheet(isPresented: $globalSettingsViewModel.isFirstLaunch) {
                FirstLaunchView()
                    .environment(globalSettingsViewModel)
            }
            .sheet(isPresented: $navigationModel.isMobileDevicesPresented) {
                MobileDevicesView(viewModel: AppDelegate.shared.mobileDevicesViewModel)
            }
            .sheet(item: $viewModel.pendingBatchSend, onDismiss: {
                guard let followUp = pendingBatchSendFollowUp else { return }
                pendingBatchSendFollowUp = nil
                switch followUp {
                case .sceneExport(let request):
                    viewModel.pendingSceneMobileExport = request
                case .manageDevices:
                    navigationModel.isMobileDevicesPresented = true
                }
            }) { request in
                BatchSendTargetSheet(
                    wallpapers: request.wallpapers,
                    peerSyncService: AppDelegate.shared.peerSyncService,
                    mobileDevicesViewModel: AppDelegate.shared.mobileDevicesViewModel,
                    onSendViaPeerSync: { items, peer in
                        for item in items {
                            AppDelegate.shared.peerSyncService.send(wallpaper: item, to: peer)
                        }
                    },
                    onSendViaOfficialApp: { items, device in
                        if items.contains(where: { $0.kind == .scene }),
                           let sceneRequest = SceneMobileExportRequest(
                               wallpapers: items,
                               destination: .device(device)
                           ) {
                            pendingBatchSendFollowUp = .sceneExport(sceneRequest)
                        } else {
                            for item in items {
                                AppDelegate.shared.mobileDevicesViewModel.send(wallpaper: item, to: device) { _ in }
                            }
                        }
                    },
                    onManageDevices: {
                        pendingBatchSendFollowUp = .manageDevices
                    }
                )
            }
            .sheet(item: $viewModel.pendingSceneMobileExport, onDismiss: {
                guard let export = pendingSceneFileExport else { return }
                pendingSceneFileExport = nil
                DispatchQueue.main.async {
                    viewModel.presentBatchMobileMPKGSavePanel(for: export.wallpapers, sceneOptions: export.options)
                }
            }) { request in
                SceneMobileExportOptionsView(request: request) { options in
                    switch request.destination {
                    case .device(let device):
                        for wallpaper in request.wallpapers {
                            AppDelegate.shared.mobileDevicesViewModel.send(
                                wallpaper: wallpaper,
                                to: device,
                                sceneOptions: options
                            ) { _ in }
                        }
                    case .file:
                        pendingSceneFileExport = (request.wallpapers, options)
                    }
                }
            }
            .sheet(item: $shortcutManager.recordingWallpaper, onDismiss: {
                shortcutManager.cancelRecording()
            }) { wallpaper in
                WallpaperShortcutRecorderSheet(
                    wallpaper: wallpaper,
                    manager: shortcutManager
                )
            }
            .sheet(item: $bakeService.presentedWallpaper, onDismiss: {
                if !bakeService.jobs.isEmpty { bakeService.showsTasks = true }
            }) { wallpaper in
                WallpaperBakeView(wallpaper: wallpaper)
            }
            .sheet(item: $bakeService.presentedBatch, onDismiss: {
                if !bakeService.jobs.isEmpty { bakeService.showsTasks = true }
            }) { request in
                WallpaperBakeView(wallpapers: request.wallpapers)
            }
            .sheet(isPresented: Binding(get: {
                bakeService.showsTasks && bakeService.presentedWallpaper == nil && bakeService.presentedBatch == nil
            }, set: { bakeService.showsTasks = $0 })) {
                WallpaperBakeTasksView()
            }
            .sheet(item: $viewModel.pendingTrustRequest) { request in
                UnsafeWallpaper(request: request)
                    .frame(width: 600, height: 300)
            }
            .sheet(isPresented: $viewModel.isSteamSetupPresented, onDismiss: {
                steamSetupViewModel.reset()
            }) {
                SteamSetupView(viewModel: steamSetupViewModel)
                    .frame(width: 560, height: 640)
            }
    }
}

struct ContentView: View {
    @Environment(GlobalSettingsViewModel.self) var globalSettingsViewModel
    @ObservedObject private var localization = MirageLocalization.shared

    @Bindable var viewModel: ContentViewModel
    @Bindable var wallpaperViewModel: WallpaperViewModel
    @Bindable var workshopViewModel: WorkshopViewModel
    @ObservedObject var navigationModel: MainNavigationModel
    @State private var loadedSections: Set<MainSection>
    @State private var hasPresentedUI = false

    init(
        viewModel: ContentViewModel,
        wallpaperViewModel: WallpaperViewModel,
        workshopViewModel: WorkshopViewModel = AppDelegate.shared.workshopViewModel,
        navigationModel: MainNavigationModel = AppDelegate.shared.navigationModel
    ) {
        self.viewModel = viewModel
        self.wallpaperViewModel = wallpaperViewModel
        self.workshopViewModel = workshopViewModel
        self.navigationModel = navigationModel
        _loadedSections = State(initialValue: [navigationModel.selection])
    }

    var body: some View {
        let interfaceActive = viewModel.isStaging && viewModel.isWindowVisible
        ZStack {
            HSplitView {
                if hasPresentedUI || viewModel.isStaging {
                    VStack(spacing: 5) {
                        TopTabBar(navigationModel: navigationModel,
                                  wallpaperViewModel: wallpaperViewModel)
                        ProjectFeedbackBanner()
                        ZStack {
                            if loadedSections.contains(.installed) {
                                VStack(spacing: 5) {
                                    ExplorerTopBar(contentViewModel: viewModel)
                                        .environment(globalSettingsViewModel)
                                    FilterSidebarLayout(viewModel: viewModel, sidebar: {
                                        FilterResults(viewModel: viewModel)
                                    }, content: {
                                        WallpaperExplorer(
                                            contentViewModel: viewModel,
                                            wallpaperViewModel: wallpaperViewModel,
                                            isActive: interfaceActive && navigationModel.selection == .installed,
                                            animatedPreviewMode: globalSettingsViewModel.animatedPreviewPlaybackMode
                                        )
                                        .onDrop(of: [.fileURL], delegate: viewModel)
                                        .contextMenu {
                                            ExplorerGlobalMenu(
                                                contentViewModel: viewModel,
                                                wallpaperViewModel: wallpaperViewModel
                                            )
                                        }
                                    })
                                    ExplorerBottomBar(contentViewModel: viewModel,
                                                      wallpaperViewModel: wallpaperViewModel,
                                                      isActive: interfaceActive && navigationModel.selection == .installed)
                                }
                                .sectionVisibility(navigationModel.selection == .installed)
                            }

                            if loadedSections.contains(.discover) {
                                DiscoverView(
                                    workshopViewModel: workshopViewModel,
                                    viewModel: viewModel,
                                    wallpaperViewModel: wallpaperViewModel,
                                    navigationModel: navigationModel,
                                    isActive: interfaceActive && navigationModel.selection == .discover
                                )
                                .sectionVisibility(navigationModel.selection == .discover)
                            }

                            if loadedSections.contains(.workshop) {
                                FilterSidebarLayout(viewModel: viewModel, sidebar: {
                                    WorkshopFilterSidebar(workshopViewModel: workshopViewModel)
                                }, content: {
                                    WorkshopView(
                                        workshopViewModel: workshopViewModel,
                                        viewModel: viewModel,
                                        wallpaperViewModel: wallpaperViewModel,
                                        isActive: interfaceActive && navigationModel.selection == .workshop
                                    )
                                })
                                .sectionVisibility(navigationModel.selection == .workshop)
                            }

                            if loadedSections.contains(.subscriptions) {
                                FilterSidebarLayout(viewModel: viewModel, sidebar: {
                                    SubscribedWorkshopFilterSidebar(workshopViewModel: workshopViewModel)
                                }, content: {
                                    SubscribedWorkshopView(
                                        workshopViewModel: workshopViewModel,
                                        viewModel: viewModel,
                                        wallpaperViewModel: wallpaperViewModel,
                                        isActive: interfaceActive && navigationModel.selection == .subscriptions
                                    )
                                })
                                .sectionVisibility(navigationModel.selection == .subscriptions)
                            }
                        }
                        .isolatedFromParentLayout()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        LibraryActionBar()
                    }
                    .padding()
                    .frame(minWidth: 640)

                    ContentInspectorColumn(
                        viewModel: viewModel,
                        wallpaperViewModel: wallpaperViewModel,
                        workshopViewModel: workshopViewModel,
                        navigationModel: navigationModel,
                        interfaceActive: interfaceActive
                    )
                }
            }
        }
        .modifier(ContentModalsModifier(
            viewModel: viewModel,
            wallpaperViewModel: wallpaperViewModel,
            workshopViewModel: workshopViewModel,
            navigationModel: navigationModel
        ))
        .overlay(alignment: .bottomTrailing) {
            VideoTranscodeOverlay()
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            MobileTransferOverlayContainer(viewModel: viewModel, navigationModel: navigationModel)
        }
        .environment(\.locale, localization.locale)
        .environment(\.mirageContentActive, interfaceActive)
        .frame(minWidth: 1100, minHeight: 640)
        .onChange(of: navigationModel.selection) { _, section in
            if viewModel.isStaging { loadedSections.insert(section) }
        }
        .task(id: viewModel.isStaging) {
            guard viewModel.isStaging else { return }
            hasPresentedUI = true
            loadedSections.insert(navigationModel.selection)
        }
    }
}

private extension View {
    func isolatedFromParentLayout() -> some View {
        Color.clear
            .overlay { self }
            .clipped()
    }

    func sectionVisibility(_ visible: Bool) -> some View {
        opacity(visible ? 1 : 0)
            .transformEnvironment(\.mirageContentActive) { $0 = $0 && visible }
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
            .zIndex(visible ? 1 : 0)
    }
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView(
            viewModel: .init(isStaging: true),
            wallpaperViewModel: .init(),
            navigationModel: MainNavigationModel()
        )
            .environment(GlobalSettingsViewModel())
    }
}
