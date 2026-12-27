//
//  LibraryFolderView.swift
//  Mirage Wallpaper
//
//  Created by Codex on 2026/12/27.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import SwiftUI
import UniformTypeIdentifiers

struct LibraryDrag: Codable {
    static let type = UTType(exportedAs: "cn.laobamac.mirage.library-items")
    private static let token = UUID()
    private var session = token
    var folder: UUID?
    var members: Set<String> = []

    var data: Data? { try? JSONEncoder().encode(self) }

    static func read(_ provider: NSItemProvider, into id: UUID, model: ContentViewModel) {
        provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
            guard let data, let value = try? JSONDecoder().decode(Self.self, from: data),
                  value.session == token else { return }
            DispatchQueue.main.async {
                if let source = value.folder {
                    model.changeFolders { $0.reorder(source, to: id) }
                } else {
                    model.addToFolder(id, members: value.members.filter { model.wallpapersByID[$0] != nil })
                }
            }
        }
    }

    init(folder: UUID? = nil, members: Set<String> = []) {
        self.folder = folder
        self.members = members
    }
}

struct LibraryFolderSection: View {
    @Bindable var model: ContentViewModel
    @State private var deleting: LibraryFolder?
    @State private var targeted: UUID?
    @State private var targetingLibrary = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("壁纸文件夹").font(.headline)
                Spacer()
                Button { model.folderEdit = LibraryFolderEdit() } label: {
                    Image(systemName: "folder.badge.plus").frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("新建文件夹")
            }
            .padding(.horizontal, 6)
            row(nil, count: model.wallpapers.count, highlighted: targetingLibrary)
                .onDrop(of: [.fileURL], isTargeted: $targetingLibrary) {
                    model.importProviders($0, into: nil)
                }
                .contextMenu {
                    if !model.folders.pinnedLibrary {
                        Button("创建总壁纸库") { model.changeFolders { $0.pinnedLibrary = true } }
                    }
                    Button("新建文件夹") { model.folderEdit = LibraryFolderEdit() }
                }
            ForEach(model.folders.items) { folder in
                folderRow(folder)
            }
        }
        .confirmationDialog("删除文件夹", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { folder in
            Button("删除文件夹", role: .destructive) {
                model.changeFolders { $0.items.removeAll { $0.id == folder.id } }
            }
            Button("取消", role: .cancel) {}
        } message: { folder in
            Text(L("删除“%@”后，其中的壁纸仍保留在总壁纸库和其他文件夹中。", folder.name))
        }
    }

    private func folderRow(_ folder: LibraryFolder) -> some View {
        let available = model.librarySnapshot.folderKeys
        let count = folder.members.reduce(0) { $0 + (available.contains($1) ? 1 : 0) }
        return row(folder, count: count, highlighted: targeted == folder.id)
            .contextMenu {
                Button("重命名文件夹") { model.folderEdit = LibraryFolderEdit(existing: folder) }
                Button("删除文件夹", role: .destructive) { deleting = folder }
            }
            .onDrag {
                let provider = NSItemProvider()
                let value = LibraryDrag(folder: folder.id).data
                provider.registerDataRepresentation(forTypeIdentifier: LibraryDrag.type.identifier, visibility: .ownProcess) {
                    $0(value, nil)
                    return nil
                }
                return provider
            }
            .onDrop(of: [LibraryDrag.type, .fileURL], isTargeted: Binding(
                get: { targeted == folder.id },
                set: { if $0 { targeted = folder.id } else if targeted == folder.id { targeted = nil } }
            )) { providers in
                if let local = providers.first(where: { $0.hasItemConformingToTypeIdentifier(LibraryDrag.type.identifier) }) {
                    LibraryDrag.read(local, into: folder.id, model: model)
                    return true
                }
                return model.importProviders(providers, into: folder.id)
            }
    }

    private func row(_ folder: LibraryFolder?, count: Int, highlighted: Bool) -> some View {
        let selected = model.activeFolderID == folder?.id
        let title = folder?.name ?? (model.folders.pinnedLibrary ? L("总壁纸库") : L("全部壁纸"))
        return Button {
            model.activeFolderID = folder?.id
        } label: {
            HStack(spacing: 7) {
                Image(systemName: folder == nil ? "square.grid.2x2.fill" : selected ? "folder.fill" : "folder")
                    .foregroundStyle(selected ? Color.white : Color.accentColor)
                    .frame(width: 18)
                Text(verbatim: title).lineLimit(1)
                Spacer(minLength: 2)
                Text(verbatim: String(count)).monospacedDigit().font(.caption)
                    .foregroundStyle(selected ? Color.white.opacity(0.85) : .secondary)
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .foregroundStyle(selected ? Color.white : .primary)
            .background(selected ? Color.accentColor : highlighted ? Color.accentColor.opacity(0.14) : .clear,
                        in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(highlighted ? Color.accentColor : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
    }
}

struct LibraryFolderEditor: View {
    let model: ContentViewModel
    let edit: LibraryFolderEdit
    @State private var name = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let creatingRoot = title == L("总壁纸库") && !model.folders.pinnedLibrary && edit.existing == nil
        let duplicate = model.folders.items.contains {
            $0.id != edit.existing?.id && $0.name.localizedCaseInsensitiveCompare(title) == .orderedSame
        } || (!creatingRoot && [L("总壁纸库"), L("全部壁纸")].contains(title))
        VStack(alignment: .leading, spacing: 14) {
            Text(edit.existing == nil ? L("新建文件夹") : L("重命名文件夹")).font(.headline)
            TextField("文件夹名称", text: $name).focused($focused)
            if duplicate { Text("该文件夹名称已被使用").foregroundStyle(.secondary) }
            if edit.existing == nil && !model.folders.pinnedLibrary {
                Button("创建总壁纸库") {
                    if model.changeFolders({ $0.pinnedLibrary = true }) {
                        model.isFilterReveal = true
                        model.activeFolderID = nil
                    }
                    dismiss()
                }
                .buttonStyle(.link)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    let folderID = edit.existing?.id ?? UUID()
                    let saved = model.changeFolders { folders in
                        if creatingRoot {
                            folders.pinnedLibrary = true
                        } else if let index = folders.items.firstIndex(where: { $0.id == folderID }) {
                            folders.items[index].name = title
                        } else if edit.existing == nil {
                            folders.items.append(LibraryFolder(id: folderID, name: title,
                                members: Set(edit.members.map(LibraryFolder.key))))
                        }
                    }
                    if saved {
                        model.isFilterReveal = true
                        if creatingRoot { model.activeFolderID = nil }
                        else if edit.existing == nil && edit.members.isEmpty { model.activeFolderID = folderID }
                    }
                    dismiss()
                }
                .disabled(title.isEmpty || duplicate)
                .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 310)
        .padding(22)
        .onAppear {
            name = edit.existing?.name ?? ""
            focused = true
        }
    }
}

struct LibraryFolderActions: View {
    let model: ContentViewModel
    let members: Set<String>

    var body: some View {
        Menu {
            ForEach(model.folders.items) { folder in
                Button(folder.name) { model.addToFolder(folder.id, members: members) }
                    .disabled(members.allSatisfy { folder.members.contains(LibraryFolder.key($0)) })
            }
            Divider()
            Button("新建文件夹") { model.folderEdit = LibraryFolderEdit(members: members) }
        } label: { Label("添加到文件夹", systemImage: "folder.badge.plus") }
        if let id = model.activeFolderID {
            Button { model.removeFromFolder(id, members: members) } label: {
                Label("从当前文件夹移除", systemImage: "folder.badge.minus")
            }
        }
    }
}
