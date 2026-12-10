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
        let lifetime: TimeInterval?
        var expiry: TimeInterval?
    }

    private let lock = NSLock()
    private let costLimit: Int
    private let countLimit: Int
    private var entries: [Key: Entry] = [:]
    private var totalCost = 0
    private var access: UInt64 = 0
    private var timer: DispatchSourceTimer?

    init(costLimit: Int, countLimit: Int) {
        self.costLimit = max(0, costLimit)
        self.countLimit = max(0, countLimit)
    }

    private func ensureExpiryTimer() {
        guard timer == nil else { return }
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.setEventHandler { [weak self] in self?.removeExpired() }
        source.schedule(deadline: .distantFuture)
        timer = source
        source.resume()
    }

    deinit { timer?.cancel() }

    private func scheduleExpiry() {
        guard let timer else { return }
        if let next = entries.values.compactMap(\.expiry).min() {
            timer.schedule(deadline: .now() + max(0, next - ProcessInfo.processInfo.systemUptime), leeway: .milliseconds(25))
        } else { timer.schedule(deadline: .distantFuture) }
    }

    private func removeExpired() {
        lock.lock()
        defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        for key in entries.keys.filter({ entries[$0]?.expiry.map { $0 <= now } ?? false }) {
            if let value = entries.removeValue(forKey: key) { totalCost -= value.cost }
        }
        scheduleExpiry()
    }

    func value(forKey key: Key) -> Value? {
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entries[key] else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        if let expiry = entry.expiry, expiry <= now {
            entries[key] = nil
            totalCost -= entry.cost
            scheduleExpiry()
            return nil
        }
        entry.expiry = entry.lifetime.map { now + $0 }
        access &+= 1
        entry.access = access
        entries[key] = entry
        scheduleExpiry()
        return entry.value
    }

    func insert(_ value: Value, forKey key: Key, cost: Int = 1, lifetime: TimeInterval? = nil) {
        lock.lock()
        defer { scheduleExpiry(); lock.unlock() }
        if let previous = entries.removeValue(forKey: key) { totalCost -= previous.cost }
        let cost = max(1, cost)
        guard countLimit > 0, cost <= costLimit else { return }
        while entries.count >= countLimit || totalCost > costLimit - cost {
            guard let oldest = entries.min(by: { $0.value.access < $1.value.access })?.key,
                  let removed = entries.removeValue(forKey: oldest) else { break }
            totalCost -= removed.cost
        }
        let duration = lifetime
        precondition(duration.map { $0 > 0 && $0.isFinite } ?? true)
        if duration != nil { ensureExpiryTimer() }
        access &+= 1
        entries[key] = Entry(value: value, cost: cost, access: access, lifetime: duration, expiry: duration.map { ProcessInfo.processInfo.systemUptime + $0 })
        totalCost += cost
    }

    func removeValue(forKey key: Key) {
        lock.lock()
        defer { lock.unlock() }
        if let removed = entries.removeValue(forKey: key) { totalCost -= removed.cost }
        scheduleExpiry()
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
        totalCost = 0
        scheduleExpiry()
    }
}
