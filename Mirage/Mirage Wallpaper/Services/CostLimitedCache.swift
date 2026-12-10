//
//  CostLimitedCache.swift
//  Mirage Wallpaper
//
//  Created on 2026/12/07.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import Foundation

final class CostLimitedCache<Key: Hashable, Value>: @unchecked Sendable {
    private struct Entry {
        let value: Value
        let cost: Int
        var access: UInt64
    }

    private let lock = NSLock()
    private let costLimit: Int
    private let countLimit: Int
    private var entries: [Key: Entry] = [:]
    private var totalCost = 0
    private var access: UInt64 = 0

    init(costLimit: Int, countLimit: Int) {
        self.costLimit = max(0, costLimit)
        self.countLimit = max(0, countLimit)
    }

    func value(forKey key: Key) -> Value? {
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entries[key] else { return nil }
        access &+= 1
        entry.access = access
        entries[key] = entry
        return entry.value
    }

    func insert(_ value: Value, forKey key: Key, cost: Int = 1) {
        lock.lock()
        defer { lock.unlock() }
        if let previous = entries.removeValue(forKey: key) { totalCost -= previous.cost }
        let cost = max(1, cost)
        guard countLimit > 0, cost <= costLimit else { return }
        while entries.count >= countLimit || totalCost > costLimit - cost {
            guard let oldest = entries.min(by: { $0.value.access < $1.value.access })?.key,
                  let removed = entries.removeValue(forKey: oldest) else { break }
            totalCost -= removed.cost
        }
        access &+= 1
        entries[key] = Entry(value: value, cost: cost, access: access)
        totalCost += cost
    }

    func removeValue(forKey key: Key) {
        lock.lock()
        defer { lock.unlock() }
        if let removed = entries.removeValue(forKey: key) { totalCost -= removed.cost }
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
        totalCost = 0
    }
}
