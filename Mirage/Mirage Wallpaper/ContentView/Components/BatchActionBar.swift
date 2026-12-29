//
//  BatchActionBar.swift
//  Mirage Wallpaper
//
//  Created by dawalishi821 on 2026/12/13.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import SwiftUI

struct BatchActionItem: Identifiable {
    let id: String
    let label: String
    let systemImage: String
    let prominent: Bool
    let enabled: Bool
    let action: () -> Void
}

struct BatchActionBar: View {
    let selectedCount: Int
    let allSelected: Bool
    let hintText: String
    var folderModel: ContentViewModel? = nil
    var members: Set<String> = []
    var onDelete: (() -> Void)? = nil
    let actions: [BatchActionItem]
    let onClose: () -> Void
    let onToggleSelectAll: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(Color.primary.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .help(L("退出多选"))

                VStack(alignment: .leading, spacing: 2) {
                    Text(L("已选 %d 项", selectedCount))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(.easeOut(duration: 0.16), value: selectedCount)

                    if !hintText.isEmpty {
                        Text(hintText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                Button(action: onToggleSelectAll) {
                    Text(allSelected ? L("取消全选") : L("全选"))
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if let folderModel {
                HStack(spacing: 8) {
                    LibraryFolderActions(model: folderModel, members: members)
                    if let onDelete {
                        Button(role: .destructive, action: onDelete) {
                            Label("删除", systemImage: "trash")
                        }
                        .disabled(selectedCount == 0 || folderModel.isRemoving)
                    }
                }
                .buttonStyle(.bordered)
                .fixedSize(horizontal: false, vertical: true)
            }

            if !actions.isEmpty {
                HStack(spacing: 8) {
                    ForEach(actions) { item in
                        Button(action: item.action) {
                            Label(item.label, systemImage: item.systemImage)
                                .font(.callout.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .frame(maxWidth: .infinity)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .foregroundStyle(item.prominent ? Color.white : Color.primary)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(item.prominent ? Color.accentColor : Color.primary.opacity(0.09))
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(!item.enabled)
                        .opacity(item.enabled ? 1 : 0.42)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: 520)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12))
        )
        .shadow(color: .black.opacity(0.22), radius: 16, y: 6)
    }
}

struct WorkshopBatchDownloadBar: View {
    let selectedItems: [WorkshopItem]
    let orderedIDs: [String]
    let multiSelect: GridMultiSelectController
    @Bindable var workshopViewModel: WorkshopViewModel

    var body: some View {
        let downloadable = selectedItems.filter(workshopViewModel.canBatchDownload)
        let alreadyDownloaded = selectedItems.filter { workshopViewModel.isInstalled($0.publishedFileId) }.count
        let hint = alreadyDownloaded > 0
            ? L("其中 %d 项已下载，将自动跳过", alreadyDownloaded)
            : L("按住拖动可连续多选 · ⌘点击增减 · Esc 退出")
        let label = downloadable.isEmpty
            ? L("批量下载")
            : L("批量下载 (%d)", downloadable.count)

        BatchActionBar(
            selectedCount: selectedItems.count,
            allSelected: !orderedIDs.isEmpty && multiSelect.selectedCount >= orderedIDs.count,
            hintText: hint,
            actions: [
                BatchActionItem(
                    id: "download",
                    label: label,
                    systemImage: "arrow.down.circle.fill",
                    prominent: true,
                    enabled: !downloadable.isEmpty
                ) {
                    guard !downloadable.isEmpty else { return }
                    for item in downloadable {
                        workshopViewModel.downloadItem(item)
                    }
                    multiSelect.exit()
                }
            ],
            onClose: { multiSelect.exit() },
            onToggleSelectAll: { multiSelect.toggleSelectAll(orderedIDs: orderedIDs) }
        )
    }
}
