//
//  InstalledAuthorIndex.swift
//  Mirage Wallpaper
//
//  Created by Codex on 2026/12/27.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import Foundation
import Observation

struct InstalledAuthorSource: Equatable {
    let workshopID: String?
    let credit: String?

    func matches(_ query: String, in entries: InstalledAuthorIndex.Entries) -> Bool {
        if credit?.localizedCaseInsensitiveContains(query) == true { return true }
        guard let workshopID, let author = entries[workshopID] else { return false }
        return author.steamID == query || author.name?.localizedCaseInsensitiveContains(query) == true
    }

    func hasSameAuthor(as other: Self, in entries: InstalledAuthorIndex.Entries) -> Bool {
        let lhs = workshopID.flatMap { entries[$0]?.steamID }
        let rhs = other.workshopID.flatMap { entries[$0]?.steamID }
        if lhs != nil || rhs != nil { return lhs == rhs }
        guard let credit, let otherCredit = other.credit else { return false }
        return credit.caseInsensitiveCompare(otherCredit) == .orderedSame
    }
}

@Observable
final class InstalledAuthorIndex {
    struct Entry: Codable, Equatable {
        let steamID: String
        let name: String?
        let updated: Date
    }

    typealias Entries = [String: Entry]
    static let shared = InstalledAuthorIndex()

    private(set) var entries: Entries = [:]
    private(set) var isLoading = false
    private(set) var hasLookupFailure = false
    @ObservationIgnored var didUpdate: (() -> Void)?

    private let cacheURL: URL
    private let io = DispatchQueue(label: "cn.laobamac.Mirage.installed-authors", qos: .utility)
    private let fetch: ([String]) async throws -> [WorkshopItem]
    @ObservationIgnored private var installed: Set<String> = []
    @ObservationIgnored private var profiles: [String: Entry] = [:]
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var active = false
    @ObservationIgnored private var priorityID: String?
    @ObservationIgnored private var needsNames = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var saveWork: DispatchWorkItem?
    @ObservationIgnored private var retryAfter: [String: Date] = [:]
    @ObservationIgnored private var failedLookupIDs: Set<String> = []
    @ObservationIgnored private var networkRetryAfter = Date.distantPast
    @ObservationIgnored private var nextCheck = Date.distantPast

    init(cacheURL: URL = URL.cachesDirectory.appending(path: "Mirage/installed-authors-v1.json"),
         fetch: @escaping ([String]) async throws -> [WorkshopItem] = {
             try await SteamWebAPI.shared.getFileDetails(workshopIds: $0)
         }) {
        self.cacheURL = cacheURL
        self.fetch = fetch
        io.async { [weak self] in
            let cached = (try? JSONDecoder().decode(Entries.self, from: Data(contentsOf: cacheURL))) ?? [:]
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let hasUpdates = !self.entries.isEmpty
                self.merge(cached)
                self.loaded = true
                if hasUpdates { self.scheduleSave() }
                self.didUpdate?()
                self.refresh()
            }
        }
    }

    func setInstalled(_ ids: Set<String>) {
        guard installed != ids else { return }
        installed = ids
        failedLookupIDs.formIntersection(ids)
        retryAfter = retryAfter.filter { ids.contains($0.key) }
        refresh()
    }

    func search(active: Bool, priorityID: String?, needsNames: Bool, retry: Bool = false) {
        guard retry || self.active != active || self.priorityID != priorityID || self.needsNames != needsNames ||
              (active && task == nil && Date() >= nextCheck) else { return }
        if retry { networkRetryAfter = .distantPast }
        self.active = active
        self.priorityID = priorityID
        self.needsNames = needsNames
        refresh()
    }

    func remember(_ items: [WorkshopItem], confirmedInstalled: Bool = false) {
        let now = Date()
        var updates: Entries = [:]
        for item in items where item.consumerAppId == 431960 {
            let id = item.publishedFileId
            guard installed.contains(id) || confirmedInstalled,
                  let fileID = UInt64(id), fileID > 0,
                  let creatorID = UInt64(item.creatorSteamId), creatorID > 0 else { continue }
            let old = updates[id] ?? entries[id]
            let name = item.creatorName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if name.isEmpty, old?.steamID == item.creatorSteamId { continue }
            updates[id] = Entry(steamID: item.creatorSteamId, name: name.isEmpty ? nil : name, updated: now)
        }
        guard !updates.isEmpty else { return }
        merge(updates)
        if loaded { scheduleSave() }
        didUpdate?()
        if active && task == nil { updateStatus() }
    }

    private func merge(_ incoming: Entries) {
        var renamed = Set<String>()
        for entry in incoming.values where entry.name != nil {
            let previous = profiles[entry.steamID]
            if let previous, previous.updated >= entry.updated { continue }
            if previous?.name != entry.name { renamed.insert(entry.steamID) }
            profiles[entry.steamID] = entry
        }

        var updates = incoming
        if !renamed.isEmpty {
            for (id, old) in entries where renamed.contains(old.steamID) && updates[id] == nil {
                updates[id] = old
            }
        }
        for (id, entry) in updates {
            if let current = entries[id], current.updated > entry.updated, current.steamID != entry.steamID {
                updates[id] = nil
                continue
            }
            guard let profile = profiles[entry.steamID] else { continue }
            retryAfter[id] = nil
            if entry.name != profile.name {
                updates[id] = Entry(steamID: entry.steamID, name: profile.name,
                                    updated: min(entry.updated, profile.updated))
            }
        }
        entries.merge(updates) { _, new in new }
    }

    private func refresh() {
        task?.cancel()
        task = nil
        hasLookupFailure = false
        isLoading = active && !installed.isEmpty
        guard isLoading, loaded else { return }
        let now = Date()
        guard now >= networkRetryAfter else {
            updateStatus()
            return
        }
        failedLookupIDs.removeAll()
        var pending = installed.filter { id in
            guard retryAfter[id, default: .distantPast] <= now else { return false }
            guard let entry = entries[id] else { return true }
            return now.timeIntervalSince(entry.updated) > 86_400 || (needsNames && entry.name == nil)
        }
        guard !pending.isEmpty else {
            updateStatus()
            return
        }
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            while !pending.isEmpty {
                guard !Task.isCancelled else { return }
                var batch = [String]()
                if let priorityID, pending.remove(priorityID) != nil { batch.append(priorityID) }
                while batch.count < 100, let id = pending.popFirst() {
                    if let entry = entries[id], entry.updated >= now, !needsNames || entry.name != nil { continue }
                    batch.append(id)
                }
                if batch.isEmpty { break }
                do {
                    let items = try await fetch(batch)
                    guard !Task.isCancelled else { return }
                    let requested = Set(batch)
                    remember(items.filter { requested.contains($0.publishedFileId) })
                    for id in batch {
                        if let entry = entries[id] {
                            if entry.name == nil || entry.updated < now {
                                retryAfter[id] = Date().addingTimeInterval(300)
                            }
                        } else {
                            retryAfter[id] = Date().addingTimeInterval(3_600)
                        }
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    failedLookupIDs = pending.union(batch)
                    networkRetryAfter = Date().addingTimeInterval(60)
                    break
                }
            }
            task = nil
            updateStatus()
        }
    }

    private func updateStatus() {
        nextCheck = Date().addingTimeInterval(60)
        isLoading = false
        hasLookupFailure = failedLookupIDs.contains { id in
            guard let entry = entries[id] else { return true }
            return needsNames && entry.name == nil
        }
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.loaded else { return }
            let snapshot = self.entries
            let installed = self.installed
            self.io.async { [cacheURL] in
                let recent = Date().addingTimeInterval(-30 * 86_400)
                let cache = snapshot.filter { installed.contains($0.key) || $0.value.updated > recent }
                guard let data = try? JSONEncoder().encode(cache) else { return }
                try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: cacheURL, options: .atomic)
            }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }
}
