//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import SwiftUI

private struct WallpaperSizeLabel: View {
    let directory: URL
    let isActive: Bool
    @State private var model = WallpaperSizeModel()

    var body: some View {
        Text(model.bytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "…")
            .task(id: isActive ? directory : nil) {
                if isActive { model.load(directory) } else { model.cancel() }
            }
            .onReceive(NotificationCenter.default.publisher(for: WallpaperSizeCache.didInvalidate)) { _ in
                if isActive { model.load(directory) }
            }
            .onDisappear { model.cancel() }
    }
}

struct WallpaperPreview: SubviewOfContentView {
    @Bindable var viewModel: ContentViewModel
    @Bindable var wallpaperViewModel: WallpaperViewModel
    @Bindable var workshopViewModel: WorkshopViewModel
    let isActive: Bool
    
    @Environment(\.undoManager) var undoManager
    
    @State var isEditingId = ""
    @State var title = ""
    @State var newTag = ""
    @FocusState private var titleFieldFocused: Bool
    
    @State var hoveredTag: String?
    @State var isTagsHovered = false
    @State private var isConfirmingUnsubscribe = false
    @StateObject private var conditions = ConditionStore()

    init(contentViewModel viewModel: ContentViewModel,
         wallpaperViewModel: WallpaperViewModel,
         workshopViewModel: WorkshopViewModel = AppDelegate.shared.workshopViewModel,
         isActive: Bool = true) {
        self.viewModel = viewModel
        self.wallpaperViewModel = wallpaperViewModel
        self.workshopViewModel = workshopViewModel
        self.isActive = isActive
    }

    private func beginTitleEditing() {
        title = wallpaperViewModel.previewWallpaper.project.title
        isEditingId = "title"
        titleFieldFocused = true
    }

    private func saveTitle() {
        let value = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty,
              wallpaperViewModel.updateStoredMetadata(title: value) != nil else { return }
        isEditingId = ""
        titleFieldFocused = false
        viewModel.refresh()
    }

    private func saveTags(_ tags: [String]) {
        guard wallpaperViewModel.updateStoredMetadata(tags: tags) != nil else { return }
        viewModel.refresh()
    }
    
    var body: some View {
        let displayKey = wallpaperViewModel.selectedDisplayKey
        let previewWallpaper = wallpaperViewModel.previewWallpaper
        let isInvalid = previewWallpaper.project == .invalid
        let propertyRows = wallpaperViewModel.propertyModel.rows
        let visibleRows = propertyRows.filter { conditions.isVisible($0.property.condition) }
        VStack {
            ScrollViewReader { scrollProxy in
                ScrollView {
                    LazyVStack(spacing: 16) {
                        HStack {
                            Image(systemName: "display")
                                .foregroundStyle(.secondary)
                            Text("正在为 \(wallpaperViewModel.selectedDisplayName) 设置")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(.horizontal)

                        VStack(spacing: 10) {
                            WorkshopImage(wallpaper: previewWallpaper,
                                          contentMode: .fit, isAnimating: isActive,
                                          isLoadingEnabled: isActive, preloadsWhenInactive: false,
                                          preferredSize: CGSize(width: 280, height: 280))
                                .background(Color(nsColor: NSColor.controlBackgroundColor))
                                .frame(width: 280, height: 280)
                                .clipShape(RoundedRectangle(cornerRadius: 16.0))
                                .border(Color.white, width: 4)
                                .overlay(alignment: .topTrailing) {
                                    if wallpaperViewModel.isApplyingSelection {
                                        ProgressView()
                                            .controlSize(.small)
                                            .padding(8)
                                            .background(.regularMaterial, in: Circle())
                                            .padding(8)
                                            .accessibilityLabel(Text("正在应用壁纸…"))
                                            .help("正在应用壁纸…")
                                    }
                                }
                            HStack {
                                if isEditingId == "title" {
                                    TextField("壁纸名称", text: $title)
                                        .focused($titleFieldFocused)
                                        .onSubmit {
                                            saveTitle()
                                        }
                                        .onExitCommand {
                                            isEditingId = ""
                                            titleFieldFocused = false
                                        }
                                } else {
                                    Text(previewWallpaper.project.title.isEmpty ? L("未命名") : previewWallpaper.project.title)
                                        .frame(minWidth: 50)
                                        .id("title")
                                        .lineLimit(1)
                                        .onTapGesture(count: 2) {
                                            beginTitleEditing()
                                        }
                                    Button(action: beginTitleEditing) {
                                        Image(systemName: "square.and.pencil")
                                    }
                                    .buttonStyle(.plain)
                                    .help("编辑壁纸名称")
                                }
                            }
                        }
                        WallpaperPreviewAuthorSection(
                            wallpaper: previewWallpaper,
                            workshopViewModel: workshopViewModel
                        )
                        HStack {
                            HStack(spacing: 5) {
                                Image(systemName: "star")
                                Image(systemName: "star")
                                Image(systemName: "star")
                                Image(systemName: "star")
                                Image(systemName: "star")
                            }
                            .font(.caption)
                            WallpaperPreviewFavoriteButton(
                                wallpaper: previewWallpaper,
                                workshopViewModel: workshopViewModel
                            )
                        }
                        HStack {
                            Text(previewWallpaper.isPreset
                                ? (previewWallpaper.presetStatusDescription.map { L("预设 · %@", $0) }
                                    ?? L("预设 · %@", previewWallpaper.kind.displayName))
                                : previewWallpaper.kind.displayName)
                            WallpaperSizeLabel(directory: previewWallpaper.wallpaperDirectory,
                                               isActive: isActive)
                        }
                        .font(.footnote)

                        if previewWallpaper.project.mirageBake != nil { WallpaperBakeBadge() }

                        if previewWallpaper.isPreset,
                           let dependency = previewWallpaper.presetDependency {
                            Label("基础壁纸：\(dependency.rawValue)", systemImage: "square.stack.3d.up.fill")
                                .font(.caption)
                                .foregroundStyle(previewWallpaper.needsPresetDependency ? .orange : .secondary)
                        }

                        ViewThatFits(in: .horizontal) {
                            tags.animation(.spring(), value: isTagsHovered)
                            ScrollView(.horizontal, showsIndicators: false) {
                                tags.animation(.spring(), value: isTagsHovered)
                            }
                        }
                        .onHover { isTagsHovered = $0 }

                        if isEditingId == "tags" {
                            HStack {
                                Button {
                                    newTag = ""
                                    isEditingId = ""
                                } label: {
                                    Image(systemName: "arrow.uturn.backward")
                                }
                                TextField("新标签", text: $newTag)
                                    .onSubmit {
                                        defer {
                                            newTag = ""
                                            isEditingId = ""
                                        }
                                        guard !newTag.isEmpty else { return }
                                        let current = wallpaperViewModel.previewWallpaper
                                        var tags = current.project.tags ?? []
                                        tags = Array(Set(tags))
                                        tags.append(newTag)
                                        tags = Array(Set(tags))
                                        saveTags(tags.sorted())
                                    }
                            }
                        }
                        WallpaperPreviewWorkshopActions(
                            wallpaper: previewWallpaper,
                            workshopViewModel: workshopViewModel,
                            isConfirmingUnsubscribe: $isConfirmingUnsubscribe
                        )

                        sectionHeader(previewWallpaper.kind == .image ? "图片布局" : "播放控制")
                        VStack(spacing: 16) {
                            if previewWallpaper.kind != .image {
                                HStack {
                                    Label("音量", systemImage: "speaker.wave.3.fill")
                                    Spacer()
                                    MirageSlider(value: Binding(
                                        get: { wallpaperViewModel.playVolume },
                                        set: { wallpaperViewModel.setVolume($0, for: displayKey) }), in: 0...1,
                                        onEditingChanged: { editing in
                                            if !editing { wallpaperViewModel.flushInteractiveChanges(for: displayKey) }
                                        })
                                        .frame(width: 100)
                                    Text(String(format: "%.0f", wallpaperViewModel.playVolume * 100) + "%")
                                        .frame(width: 35)
                                }
                            }
                            if previewWallpaper.kind == .scene ||
                                previewWallpaper.kind == .video {
                                HStack {
                                    Label("速度", systemImage: "gauge.with.dots.needle.67percent")
                                    Spacer()
                                    MirageSlider(value: Binding(
                                        get: { wallpaperViewModel.playRate },
                                        set: { wallpaperViewModel.setSpeed($0, for: displayKey) }), in: 0...2, step: 0.1,
                                        onEditingChanged: { editing in
                                            if !editing { wallpaperViewModel.flushInteractiveChanges(for: displayKey) }
                                        })
                                        .frame(width: 100)
                                    Text(String(format: "%.01fx", wallpaperViewModel.playRate))
                                    .frame(width: 35)
                                }
                            }
                            if previewWallpaper.kind == .video || previewWallpaper.kind == .image {
                                HStack {
                                    Label("填充模式", systemImage: "aspectratio.fill")
                                    Spacer()
                                    Picker("", selection: Binding<FillMode?>(
                                        get: {
                                            let state = wallpaperViewModel.controlState
                                            return state.followsDefaultFillMode ? nil : state.fillMode
                                        },
                                        set: { wallpaperViewModel.setFillMode($0, for: displayKey) })) {
                                        Text(L("跟随全局（%@）", wallpaperViewModel.defaultFillMode.displayName))
                                            .tag(nil as FillMode?)
                                        Divider()
                                        ForEach(FillMode.allCases) { Text($0.displayName).tag(Optional($0)) }
                                    }
                                    .labelsHidden().frame(maxWidth: 165)
                                }
                            }
                        }

                        if previewWallpaper.kind == .scene ||
                            previewWallpaper.kind == .video || previewWallpaper.kind == .image {
                            sectionHeader("画面位置")
                            positionControls
                        }

                        sectionHeader("画面调节")
                        VStack(spacing: 16) {
                            colorSlider("亮度", keyPath: \.brightness)
                            colorSlider("对比度", keyPath: \.contrast)
                            colorSlider("饱和度", keyPath: \.saturation)
                            Button("重置画面调节") {
                                wallpaperViewModel.setColorAdjustment(.init(), for: displayKey)
                                wallpaperViewModel.flushInteractiveChanges(for: displayKey)
                            }
                            .disabled(wallpaperViewModel.controlState.colorAdjustment.isIdentity)
                        }

                        if previewWallpaper.kind != .image {
                            sectionHeader("壁纸属性")
                            if propertyRows.isEmpty {
                                PropertyEmptyState()
                            } else {
                                ForEach(visibleRows) { entry in
                                    PropertyRow(wallpaper: previewWallpaper, key: entry.id,
                                        property: entry.property, valueState: entry.state,
                                        displayKey: displayKey, conditions: conditions)
                                        .environment(wallpaperViewModel)
                                }
                            }
                        }
                        sectionHeader("壁纸")
                        VStack(spacing: 3) {
                            Button {
                                wallpaperViewModel.applyToAllScreens()
                            } label: {
                                Label("覆盖到所有显示器", systemImage: "rectangle.on.rectangle")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            Button {
                                wallpaperViewModel.stopWallpaper()
                            } label: {
                                Label("停止此显示器", systemImage: "stop.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            Button {
                                wallpaperViewModel.stopAllWallpapers()
                            } label: {
                                Label("全部停止", systemImage: "stop.circle.fill")
                                    .frame(maxWidth: .infinity)
                            }
                        }

                        sectionHeader("预设")
                        VStack(spacing: 3) {
                            HStack(spacing: 3) {
                                Button {
                                    if let r = PresetManager.shared.importPreset() {
                                        wallpaperViewModel.runtime = r
                                        wallpaperViewModel.saveRuntime()
                                        wallpaperViewModel.reapplyCurrent()
                                    }
                                } label: {
                                    Label("导入", systemImage: "folder.fill").frame(maxWidth: .infinity)
                                }
                                Button {
                                    PresetManager.shared.exportPreset(for: previewWallpaper,
                                                                      runtime: wallpaperViewModel.runtime)
                                } label: {
                                    Label("导出", systemImage: "square.and.arrow.down.fill").frame(maxWidth: .infinity)
                                }
                            }
                            Button(role: .destructive) {
                                wallpaperViewModel.resetProperties()
                            } label: {
                                Label("重置为默认", systemImage: "arrow.triangle.2.circlepath")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                        }
                    }
                    .modifier(ConditionalBlurModifier(isBlurred: isInvalid, radius: 16.0))
                    .overlay {
                        if isInvalid {
                            Text("请选择一个有效的壁纸")
                        }
                    }
                    .disabled(isInvalid ||
                              previewWallpaper.id != wallpaperViewModel.currentWallpaper.id)
                    .padding([.horizontal, .top])
                    .id("top")
                }
                .onChange(of: "\(displayKey.rawValue):\(previewWallpaper.id)") { _, _ in
                    scrollProxy.scrollTo("top", anchor: .top)
                }
            }

            HStack {
                Spacer()
                Button {
                    AppDelegate.shared.mainWindowController.close()
                } label: {
                    Text("确定").frame(width: 50)
                }
                .buttonStyle(.borderedProminent)
                Button { 
                    AppDelegate.shared.mainWindowController.close()
                } label: {
                    Text("取消").frame(width: 50)
                }
            }
            .padding()
        }
        .environment(\.mirageContentActive, isActive)
        .background {
            PropertyConditionObserver(model: wallpaperViewModel.propertyModel,
                identity: "\(displayKey.rawValue):\(wallpaperViewModel.previewWallpaper.id)",
                conditions: conditions, isActive: isActive)
        }
        .task(id: isActive ? wallpaperViewModel.previewWallpaper.id : nil) {
            guard isActive else { return }
            workshopViewModel.loadInstalledMetadata(for: wallpaperViewModel.previewWallpaper)
        }
        .onChange(of: wallpaperViewModel.previewWallpaper.id) { _, _ in
            isEditingId = ""
            newTag = ""
            titleFieldFocused = false
        }
        .confirmationDialog(
            "取消订阅",
            isPresented: $isConfirmingUnsubscribe,
            presenting: workshopViewModel.installedWorkshopItem(for: wallpaperViewModel.previewWallpaper)
        ) { item in
            Button("取消订阅", role: .destructive) {
                workshopViewModel.unsubscribe(item)
            }
            Button("取消", role: .cancel) { }
        } message: { _ in
            Text("取消订阅后，Mirage 会停止下载并删除 Mirage 下载目录中的副本。Steam 内容目录中的文件不会被删除。")
        }
    }

    private func colorSlider(_ title: LocalizedStringKey, keyPath: WritableKeyPath<WallpaperColorAdjustment, Float>) -> some View {
        let displayKey = wallpaperViewModel.selectedDisplayKey
        return HStack {
            Text(title)
            Spacer()
            MirageSlider(value: Binding(
                get: { wallpaperViewModel.controlState.colorAdjustment[keyPath: keyPath] },
                set: { value in
                    var adjustment = wallpaperViewModel.controlState.colorAdjustment
                    adjustment[keyPath: keyPath] = value
                    wallpaperViewModel.setColorAdjustment(adjustment, for: displayKey)
                }), in: 0...2, step: 0.01,
                onEditingChanged: { editing in
                    if !editing { wallpaperViewModel.flushInteractiveChanges(for: displayKey) }
                })
                .frame(width: 100)
            Text(String(format: "%.0f%%", wallpaperViewModel.controlState.colorAdjustment[keyPath: keyPath] * 100))
                .frame(width: 45)
        }
    }

    private var positionControls: some View {
        let availability = wallpaperViewModel.positionAvailability
        let cover = wallpaperViewModel.controlState.fillMode == .cover
        return VStack(spacing: 12) {
            positionRow("水平位置（X）", horizontal: true, enabled: cover && availability.x)
            positionRow("垂直位置（Y）", horizontal: false, enabled: cover && availability.y)
            if !cover {
                Text("位置调整适用于填充模式")
                    .font(.caption).foregroundStyle(.secondary)
            } else if !availability.known {
                Text("壁纸运行后可调整画面位置")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("仅可调整被裁切的方向，50% 为居中")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button("恢复居中") {
                wallpaperViewModel.setPosition(.center)
            }
            .disabled(wallpaperViewModel.controlState.position == .center)
        }
    }

    private func positionRow(_ title: LocalizedStringKey, horizontal: Bool,
                             enabled: Bool) -> some View {
        let displayKey = wallpaperViewModel.selectedDisplayKey
        let value = Binding<Double>(
            get: {
                let position = wallpaperViewModel.controlState.position
                return horizontal ? position.x : position.y
            },
            set: { value in
                let position = wallpaperViewModel.controlState.position
                wallpaperViewModel.setPosition(WallpaperPosition(
                    x: horizontal ? value : position.x,
                    y: horizontal ? position.y : value), for: displayKey)
            })
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(value.wrappedValue, format: .percent.precision(.fractionLength(1)))
                    .monospacedDigit()
            }
            MirageSlider(value: value, in: 0...1, step: 0.001, onEditingChanged: { editing in
                if !editing { wallpaperViewModel.flushInteractiveChanges(for: displayKey) }
            })
                .accessibilityLabel(Text(title))
                .accessibilityValue(Text(value.wrappedValue, format: .percent.precision(.fractionLength(1))))
                .accessibilityAdjustableAction { direction in
                    guard enabled else { return }
                    switch direction {
                    case .increment: value.wrappedValue = min(1, value.wrappedValue + 0.01)
                    case .decrement: value.wrappedValue = max(0, value.wrappedValue - 0.01)
                    @unknown default: break
                    }
                }
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .help(L(horizontal ? "选择壁纸从左到右的展示区域" : "选择壁纸从上到下的展示区域"))
    }

    func sectionHeader(_ title: LocalizedStringKey) -> some View {
        HStack(spacing: 3) {
            Text(title)
            VStack {
                Divider().frame(height: 1).overlay(Color.accentColor)
            }
        }
    }

    var tags: some View {
        HStack {
            if let tags = wallpaperViewModel.previewWallpaper.project.tags {
                ForEach(tags, id: \.self) { tag in
                    Text(tag)
                        .padding(5)
                        .background {
                            RoundedRectangle(cornerRadius: 25.0)
                                .colorInvert()
                                .foregroundStyle(Color.primary)
                            RoundedRectangle(cornerRadius: 25.0)
                                .stroke(Color.secondary, lineWidth: 1.6)
                        }
                        .overlay(alignment: .topTrailing) {
                            if hoveredTag == tag {
                                Button {
                                    let current = wallpaperViewModel.previewWallpaper
                                    guard var tags = current.project.tags else { return }
                                    
                                    tags = Array(Set(tags))
                                    
                                    guard let index = tags.firstIndex(where: { $0 == tag }) else { return }
                                    
                                    tags.remove(at: index)
                                    
                                    saveTags(tags)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.white, .red)
                                .symbolRenderingMode(.palette)
                                .offset(x: 5, y: -2.5)
                            }
                        }
                        .onHover { hovered in
                            if hovered {
                                hoveredTag = tag
                            } else {
                                hoveredTag = nil
                            }
                        }
                }
            } else {
                Text("暂无标签")
                    .foregroundStyle(Color.secondary)
            }
            
            if isTagsHovered {
                Button {
                    isEditingId = "tags"
                } label: {
                    Image(systemName: "plus")
                        .font(.body)
                }
                .buttonStyle(.plain)
            }
        }
        .font(.footnote)
        .lineLimit(1)
    }
}

private struct ConditionalBlurModifier: ViewModifier {
    let isBlurred: Bool
    let radius: CGFloat

    func body(content: Content) -> some View {
        if isBlurred {
            content.blur(radius: radius)
        } else {
            content
        }
    }
}

private struct WallpaperPreviewAuthorSection: View {
    let wallpaper: WEWallpaper
    var workshopViewModel: WorkshopViewModel

    var body: some View {
        let creator = workshopViewModel.installedCreator(for: wallpaper)
        let name = workshopViewModel.installedAuthorName(for: wallpaper) ?? L("佚名作者")
        Button {
            if let creator {
                workshopViewModel.openCreatorProfile(creator)
            }
        } label: {
            HStack(spacing: 8) {
                WorkshopAvatarImage(url: creator?.avatarURL, size: 32)
                Text(name)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if creator != nil {
                    Image(systemName: "arrow.up.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(creator == nil)
    }
}

private struct WallpaperPreviewFavoriteButton: View {
    let wallpaper: WEWallpaper
    var workshopViewModel: WorkshopViewModel

    private var workshopID: String? {
        wallpaper.steamFavoriteWorkshopID()
    }

    private var isFavorite: Bool {
        if let workshopID {
            return workshopViewModel.isWorkshopFavorite(workshopID)
        }
        return FavoritesManager.shared.isFavorite(wallpaper.id)
    }

    private var isChanging: Bool {
        workshopID.map { workshopViewModel.changingFavoriteIDs.contains($0) } == true
    }

    var body: some View {
        Button {
            if let workshopID {
                workshopViewModel.toggleWorkshopFavorite(workshopId: workshopID)
            } else {
                FavoritesManager.shared.toggle(wallpaper.id)
                NotificationCenter.default.post(name: .favoritesChanged, object: nil)
            }
        } label: {
            if isChanging {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 16, height: 16)
            } else {
                Image(systemName: isFavorite ? "heart.fill" : "heart")
                    .foregroundStyle(isFavorite ? .red : .secondary)
            }
        }
        .disabled(isChanging || (workshopViewModel.directDownloadMode && workshopID != nil))
        .help(L(isFavorite ? "取消收藏" : "加入收藏"))
    }
}

private struct WallpaperPreviewWorkshopActions: View {
    let wallpaper: WEWallpaper
    var workshopViewModel: WorkshopViewModel
    @Binding var isConfirmingUnsubscribe: Bool

    var body: some View {
        if !workshopViewModel.directDownloadMode,
           let item = workshopViewModel.installedWorkshopItem(for: wallpaper) {
            let id = item.publishedFileId
            let state = workshopViewModel.subscriptionState(for: id)
            let isChecking = workshopViewModel.checkingSubscriptionIDs.contains(id)
            let isChanging = workshopViewModel.changingSubscriptionIDs.contains(id)

            VStack(spacing: 3) {
                if workshopViewModel.steamSetupState == .checking {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text(workshopViewModel.steamCheckingMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                } else if workshopViewModel.steamSetupState != .ready {
                    Button {
                        AppDelegate.shared.openSteamSetup()
                    } label: {
                        Label("登录 Steam", systemImage: "person.crop.circle.badge.exclamationmark")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                } else if isChecking || isChanging {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text(LocalizedStringKey(isChanging ? "正在同步订阅状态…" : "正在检查订阅状态…"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                } else if state == .unknown {
                    Button {
                        workshopViewModel.refreshSubscriptionStates(for: [item])
                    } label: {
                        Label("重新检查订阅状态", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                    }
                } else if state == .subscribed {
                    Button {
                        isConfirmingUnsubscribe = true
                    } label: {
                        Label("取消订阅", systemImage: "xmark.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                } else {
                    Button {
                        workshopViewModel.subscribe(item)
                    } label: {
                        Label("订阅并下载", systemImage: "plus.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }

                HStack(spacing: 3) {
                    Button {
                        workshopViewModel.selectedItem = item
                        workshopViewModel.showCustomization = false
                        workshopViewModel.showCreatorProfile = false
                        workshopViewModel.prepareWorkshopInteractions(for: item)
                        AppDelegate.shared.navigationModel.selection = .workshop
                    } label: {
                        Label("评论", systemImage: "text.bubble.fill")
                            .frame(maxWidth: .infinity)
                    }
                    Button {
                        let value = "https://steamcommunity.com/sharedfiles/filedetails/?id=\(item.publishedFileId)"
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(value, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc.fill")
                    }
                    .help(L("复制创意工坊链接"))
                    Button {
                        guard let url = URL(string: "https://steamcommunity.com/sharedfiles/filedetails/?id=\(item.publishedFileId)") else { return }
                        NSWorkspace.shared.open(url)
                    } label: {
                        Image(systemName: "exclamationmark.triangle.fill")
                    }
                    .help(L("在 Steam 中查看或举报"))
                }

                if let error = workshopViewModel.subscriptionActionError(for: id) {
                    Text(error)
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }
            }
        }
    }
}
