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
        let currentPage = min(max(viewModel.currentPage, 1), page.pageCount)
        let orderedIDs = page.items.map(\.id)
        let isMultiSelectActive = multiSelect.isActive
        let selectedItems = isMultiSelectActive
            ? page.items.filter { multiSelect.selectedIDs.contains($0.id) }
            : []

        ScrollViewReader { proxy in
            ZStack(alignment: .bottom) {
                ScrollView {
                    Color.clear
                        .frame(height: 0)
                        .id("libraryTop")

                    if page.items.isEmpty {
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
                                    ExplorerItemMenu(
                                        contentViewModel: viewModel,
                                        wallpaperViewModel: wallpaperViewModel,
                                        current: wallpaper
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
                                isEnabled: isActive && !page.items.isEmpty
                            )
                        )
                        .id(orderedIDs)
                        .padding(.trailing)
                    }

                    if isMultiSelectActive {
                        Color.clear.frame(height: 118)
                    } else if page.pageCount > 1 {
                        Color.clear.frame(height: 58)
                    }
                }

                if isMultiSelectActive {
                    batchBar(selectedItems: selectedItems, orderedIDs: orderedIDs)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if page.pageCount > 1 {
                    PageNavigator(currentPage: currentPage, pageCount: page.pageCount) { page in
                        viewModel.currentPage = page
                    }
                    .padding(.bottom, 12)
                }
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.85), value: isMultiSelectActive)
            .onChange(of: viewModel.currentPage) { _, _ in
                multiSelect.exit()
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo("libraryTop", anchor: .top)
                }
            }
            .onChange(of: orderedIDs) { _, newIDs in
                multiSelect.reconcile(validIDs: newIDs)
            }
            .onChange(of: isActive) { _, active in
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
            allSelected: !orderedIDs.isEmpty && multiSelect.selectedCount >= orderedIDs.count,
            hintText: L("按住拖动可连续多选 · ⌘点击增减 · Esc 退出"),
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
