//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import SwiftUI

struct WallpaperExplorer: SubviewOfContentView {
    private static let gridCoordinateSpace = "installedExplorerGrid"

    @Bindable var viewModel: ContentViewModel
    @Bindable var wallpaperViewModel: WallpaperViewModel
    let isActive: Bool
    let animatedPreviewMode: GSAnimatedPreviewPlayback

    @State private var multiSelect = GridMultiSelectController()
    @State private var frameTracker = GridFrameTracker()

    init(contentViewModel viewModel: ContentViewModel,
         wallpaperViewModel: WallpaperViewModel,
         isActive: Bool = true,
         animatedPreviewMode: GSAnimatedPreviewPlayback = .hover) {
        self.viewModel = viewModel
        self.wallpaperViewModel = wallpaperViewModel
        self.isActive = isActive
        self.animatedPreviewMode = animatedPreviewMode
    }

    var body: some View {
        let page = viewModel.wallpaperPage
        let selectedDirectory = wallpaperViewModel.previewWallpaper.wallpaperDirectory
        let currentPage = page.number
        let orderedIDs = page.items.map(\.id)
        let pageIsCurrent = viewModel.activeFolderID == page.folderID
        let isMultiSelectActive = multiSelect.isActive
        let selectedItems = isMultiSelectActive ? selectedWallpapers(in: page.resultIDs) : []

        ZStack(alignment: .bottom) {
            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(spacing: 0) {
                    if page.items.isEmpty, viewModel.activeFolder?.members.isEmpty == true {
                        ContentUnavailableView {
                            Label("此文件夹为空", systemImage: "folder")
                        } description: {
                            Text("拖入文件或从壁纸库添加壁纸。")
                        } actions: {
                            Button(L("导入到“%@”", viewModel.activeFolder?.name ?? "")) {
                                AppDelegate.shared.openImportFromFolderPanel()
                            }
                        }
                        .padding(.top, 30)
                    } else if page.items.isEmpty, viewModel.authorIndex?.isLoading == true {
                        ProgressView("正在获取作者信息…")
                            .frame(maxWidth: .infinity)
                            .padding(.top, 50)
                    } else if page.items.isEmpty, viewModel.authorIndex?.hasLookupFailure == true {
                        ContentUnavailableView {
                            Label("暂无匹配结果", systemImage: "magnifyingglass")
                        } description: {
                            Text("部分作者信息暂不可用")
                        } actions: {
                            Button("重试") { viewModel.updateAuthorSearch(retry: true) }
                        }
                        .padding(.top, 30)
                    } else if page.items.isEmpty {
                        HStack {
                            Spacer()
                            Text("""
                                没有找到匹配的壁纸。
                                请调整或重置左侧筛选条件，或更换搜索关键词。
                                也可以点击底部“导入壁纸”添加新壁纸。
                                """)
                            .font(.title)
                            .foregroundStyle(Color.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(nil)
                            .lineSpacing(10)
                            Spacer()
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 50)
                    } else {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(
                                minimum: viewModel.explorerIconSize,
                                maximum: viewModel.explorerIconSize * 2
                            ), spacing: 14)],
                            alignment: .leading,
                            spacing: 14
                        ) {
                            ForEach(page.items) { wallpaper in
                                ExplorerItem(
                                    wallpaper: wallpaper,
                                    isSelected: wallpaper.wallpaperDirectory == selectedDirectory,
                                    isActive: isActive,
                                    animatedPreviewMode: animatedPreviewMode,
                                    isMultiSelectMode: isMultiSelectActive,
                                    isMultiSelected: multiSelect.isSelected(wallpaper.id)
                                )
                                .background(
                                    GridCellFrameReporter(
                                        id: wallpaper.id,
                                        coordinateSpace: Self.gridCoordinateSpace,
                                        tracker: frameTracker
                                    )
                                )
                                .contextMenu {
                                    LibraryFolderActions(model: viewModel, members: multiSelect.isSelected(wallpaper.id)
                                        ? multiSelect.selectedIDs : [wallpaper.id])
                                    Divider()
                                    ExplorerItemMenu(
                                        contentViewModel: viewModel,
                                        wallpaperViewModel: wallpaperViewModel,
                                        current: wallpaper,
                                        deletionTargets: multiSelect.isSelected(wallpaper.id) ? selectedItems : [wallpaper],
                                        showsInstalledAuthorFilter: true
                                    )
                                    ExplorerGlobalMenu(
                                        contentViewModel: viewModel,
                                        wallpaperViewModel: wallpaperViewModel
                                    )
                                }
                            }
                        }
                        .coordinateSpace(name: Self.gridCoordinateSpace)
                        .background(
                            GridDragSelectAnchor(
                                controller: multiSelect,
                                tracker: frameTracker,
                                orderedIDs: orderedIDs,
                                isEnabled: isActive && pageIsCurrent && !page.items.isEmpty,
                                library: viewModel
                            )
                        )
                        .padding(.trailing)
                    }

                    if isMultiSelectActive {
                        Color.clear.frame(height: page.pageCount > 1 ? 220 : 160)
                    } else if page.pageCount > 1 {
                        Color.clear.frame(height: 58)
                    }
                    }
                    .frame(maxWidth: .infinity)
                    .id("top")
                }
                .onChange(of: page.folderID) { _, _ in
                    scrollProxy.scrollTo("top", anchor: .top)
                }
                .onChange(of: viewModel.authorFilter) { _, _ in
                    scrollProxy.scrollTo("top", anchor: .top)
                }
                .onChange(of: page.number) { _, _ in
                    scrollProxy.scrollTo("top", anchor: .top)
                }
            }

            VStack(spacing: 6) {
                if page.pageCount > 1 {
                    PageNavigator(currentPage: currentPage, pageCount: page.pageCount) { page in
                        viewModel.currentPage = page
                    }
                }
                if isMultiSelectActive {
                    batchBar(selectedItems: selectedItems, orderedIDs: page.resultIDs)
                        .padding(.horizontal, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.bottom, 12)
        }
        .allowsHitTesting(pageIsCurrent)
        .animation(.spring(response: 0.28, dampingFraction: 0.85), value: isMultiSelectActive)
        .onChange(of: page.resultIDs) { _, newIDs in
            multiSelect.reconcile(validIDs: newIDs)
        }
        .onChange(of: isActive, initial: true) { _, active in
            viewModel.authorLookupEnabled = active
            if !active {
                multiSelect.exit()
            }
        }
        .onChange(of: isMultiSelectActive) { _, active in
            viewModel.isGridMultiSelectActive = active
        }
        .onDisappear {
            multiSelect.exit()
            viewModel.isGridMultiSelectActive = false
        }
    }

    private func selectedWallpapers(in ids: [String]) -> [WEWallpaper] {
        let selected = multiSelect.selectedIDs
        let library = viewModel.wallpapersByID
        return ids.compactMap { selected.contains($0) ? library[$0] : nil }
    }

    private func batchBar(selectedItems: [WEWallpaper], orderedIDs: [String]) -> some View {
        let exportable = selectedItems.filter(\.supportsMobileMPKGExport)
        let sendable = selectedItems.filter(\.supportsMiragePeerSync)
        let bakeable = selectedItems.filter(\.supportsBake)

        let actions: [BatchActionItem] = [
            BatchActionItem(
                id: "export",
                label: exportable.isEmpty ? L("导出 MPKG") : L("导出 MPKG (%d)", exportable.count),
                systemImage: "arrow.down.doc",
                prominent: false,
                enabled: !exportable.isEmpty
            ) {
                startBatchExport(exportable)
            },
            BatchActionItem(
                id: "send",
                label: sendable.isEmpty ? L("发送") : L("发送 (%d)", sendable.count),
                systemImage: "iphone.radiowaves.left.and.right",
                prominent: true,
                enabled: !sendable.isEmpty
            ) {
                startBatchSend(sendable)
            },
            BatchActionItem(
                id: "bake",
                label: bakeable.isEmpty ? L("烘焙") : L("烘焙 (%d)", bakeable.count),
                systemImage: "flame.fill",
                prominent: false,
                enabled: !bakeable.isEmpty
            ) {
                startBatchBake(bakeable)
            }
        ]

        return BatchActionBar(
            selectedCount: selectedItems.count,
            allSelected: !orderedIDs.isEmpty && selectedItems.count == orderedIDs.count,
            hintText: L("拖到文件夹添加 · ⇧ 连选 · ⌘ 增减 · Esc 退出"),
            folderModel: viewModel,
            members: multiSelect.selectedIDs,
            onDelete: { viewModel.requestRemoval(selectedItems) },
            actions: actions,
            onClose: { multiSelect.exit() },
            onToggleSelectAll: { multiSelect.toggleSelectAll(orderedIDs: orderedIDs) }
        )
    }

    private func startBatchExport(_ eligible: [WEWallpaper]) {
        guard !eligible.isEmpty else { return }
        multiSelect.exit()
        if eligible.contains(where: { $0.kind == .scene }) {
            viewModel.pendingSceneMobileExport = SceneMobileExportRequest(
                wallpapers: eligible,
                destination: .file
            )
        } else {
            viewModel.presentBatchMobileMPKGSavePanel(for: eligible)
        }
    }

    private func startBatchSend(_ eligible: [WEWallpaper]) {
        guard !eligible.isEmpty else { return }
        multiSelect.exit()
        viewModel.pendingBatchSend = BatchSendRequest(wallpapers: eligible)
    }

    private func startBatchBake(_ eligible: [WEWallpaper]) {
        guard !eligible.isEmpty else { return }
        multiSelect.exit()
        if eligible.count == 1, let single = eligible.first {
            WallpaperBakeService.shared.presentedWallpaper = single
        } else {
            WallpaperBakeService.shared.presentedBatch = WallpaperBakeService.BatchRequest(wallpapers: eligible)
        }
    }
}
