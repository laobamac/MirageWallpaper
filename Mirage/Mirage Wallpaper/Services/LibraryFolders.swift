//
//  LibraryFolders.swift
//  Mirage Wallpaper
//
//  Created by Codex on 2026/12/27.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import Foundation

struct LibraryFolder: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var members: Set<String>

    static func key(_ id: String) -> String {
        id.hasSuffix("/") ? String(id.dropLast()) : id
    }
}

struct LibraryFolders: Codable, Equatable {
    var version = 1
    var pinnedLibrary = false
    var items: [LibraryFolder] = []

    static var location: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Mirage/library-folders.json")
    }

    static func load(from url: URL = location) throws -> Self {
        guard FileManager.default.fileExists(atPath: url.path) else { return Self() }
        let value = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard value.version == 1, Set(value.items.map(\.id)).count == value.items.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return value
    }

    func save(to url: URL = location) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    mutating func reorder(_ id: UUID, to target: UUID) {
        guard let from = items.firstIndex(where: { $0.id == id }),
              let to = items.firstIndex(where: { $0.id == target }), from != to else { return }
        let folder = items.remove(at: from)
        items.insert(folder, at: to)
    }

    mutating func remap(_ mappings: [String: String]) {
        let mapper = WallpaperPathRemapper(mappings)
        for index in items.indices {
            items[index].members = Set(items[index].members.map { LibraryFolder.key(mapper.path($0)) })
        }
    }
}

struct LibraryFolderEdit: Identifiable {
    let id = UUID()
    var existing: LibraryFolder?
    var members = Set<String>()
}

extension ContentViewModel {
    var activeFolder: LibraryFolder? { folders.items.first { $0.id == activeFolderID } }

    @discardableResult
    func changeFolders(_ change: (inout LibraryFolders) -> Void) -> Bool {
        if let folderReadError {
            alertImportModal(which: .batch(folderReadError))
            return false
        }
        var next = folders
        change(&next)
        guard next != folders else { return true }
        do {
            try next.save(to: folderURL)
            folders = next
            if activeFolderID != nil && activeFolder == nil { activeFolderID = nil }
            scheduleRecomputePage()
            return true
        } catch {
            alertImportModal(which: .batch(L("无法保存壁纸文件夹：%@", error.localizedDescription)))
            return false
        }
    }

    func addToFolder(_ id: UUID, members: Set<String>) {
        guard !members.isEmpty else { return }
        guard let index = folders.items.firstIndex(where: { $0.id == id }) else {
            alertImportModal(which: .batch(L("目标文件夹已删除，壁纸仍在总壁纸库中。")))
            return
        }
        changeFolders { $0.items[index].members.formUnion(members.map(LibraryFolder.key)) }
    }

    func removeFromFolder(_ id: UUID, members: Set<String>) {
        guard let index = folders.items.firstIndex(where: { $0.id == id }) else { return }
        changeFolders { $0.items[index].members.subtract(members.map(LibraryFolder.key)) }
    }

    func forgetRemovedWallpaper(_ url: URL) {
        changeFolders { state in
            for index in state.items.indices {
                state.items[index].members.remove(LibraryFolder.key(url.path(percentEncoded: false)))
            }
        }
    }
}
