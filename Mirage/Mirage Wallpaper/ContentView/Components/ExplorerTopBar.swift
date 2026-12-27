//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import SwiftUI

struct ExplorerTopBar: SubviewOfContentView {
    @Bindable var viewModel: ContentViewModel
    
    init(contentViewModel viewModel: ContentViewModel) {
        self.viewModel = viewModel
    }
    
    var body: some View {
        HStack {
            MirageSearchField("搜索作品或作者", text: $viewModel.searchText)
                .frame(minWidth: 155, idealWidth: 190, maxWidth: 205)
                .help("搜索作品、作者或作品 ID...")
            Button {
                viewModel.isFilterReveal.toggle()
            } label: {
                Label(viewModel.activeFolder?.name ?? L("文件夹与筛选"), systemImage: "sidebar.left")
                    .lineLimit(1).frame(maxWidth: 144)
            }
            .buttonStyle(.borderedProminent)
            Button {
                viewModel.refresh()
            } label: {
                Group {
                    if viewModel.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                    }
                }
                .frame(width: 16, height: 16)
            }
            .disabled(viewModel.isRefreshing)
            .help("刷新壁纸库")
            WallpaperGridViewMenu(viewModel: viewModel, showsPageSize: true)
            Spacer()
            Button { 
                if viewModel.sortingSequence == .decrease {
                    viewModel.sortingSequence = .increase
                } else {
                    viewModel.sortingSequence = .decrease
                }
            } label: {
                Image(systemName: viewModel.sortingSequence == .increase ?
                      "arrowtriangle.down.fill" : "arrowtriangle.up.fill")
            }
            .buttonStyle(.plain)
            Picker("排序", selection: $viewModel.sortingBy) {
                ForEach(WEWallpaperSortingMethod.allCases) { method in
                    Text(LocalizedStringKey(method.rawValue)).tag(method)
                }
            }
            .labelsHidden()
            .frame(width: 120)
        }
        let loading = viewModel.authorIndex?.isLoading == true && !viewModel.wallpaperPage.items.isEmpty
        let incomplete = viewModel.authorIndex?.isIncomplete == true && !viewModel.wallpaperPage.items.isEmpty
        if viewModel.authorFilter != nil || loading || incomplete {
            HStack(spacing: 8) {
                if let title = viewModel.authorFilterTitle {
                    Button(action: viewModel.clearAuthorFilter) {
                        HStack(spacing: 6) {
                            Text(title).truncationMode(.middle)
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                    }
                    .help("清除作者筛选")
                    .accessibilityLabel("清除作者筛选")
                    .accessibilityValue(title)
                }
                if loading {
                    ProgressView().controlSize(.small)
                    if viewModel.authorFilter == nil {
                        Text("正在获取作者信息…").foregroundStyle(.secondary)
                    }
                } else if incomplete {
                    Label("部分作者信息暂不可用", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                        .layoutPriority(1)
                    Button("重试") { viewModel.updateAuthorSearch(retry: true) }
                        .fixedSize()
                }
                Spacer(minLength: 0)
            }
            .lineLimit(1)
            .controlSize(.small)
        }
    }
}
