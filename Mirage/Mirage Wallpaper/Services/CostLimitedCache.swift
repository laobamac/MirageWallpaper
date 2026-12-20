//
//  CostLimitedCache.swift
//  Mirage Wallpaper
//
//  Created on 2026/12/07.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import Foundation

final class CostLimitedCache<Key: Hashable, Value>: @unchecked Sendable {
    private final class Node {
        let key: Key
        var value: Value
        var cost: Int
        var lifetime: TimeInterval?
        var expiry: TimeInterval?
        weak var prev: Node?
        var next: Node?

        init(key: Key, value: Value, cost: Int, lifetime: TimeInterval?, expiry: TimeInterval?) {
            self.key = key
            self.value = value
            self.cost = cost
            self.lifetime = lifetime
            self.expiry = expiry
        }
    }

    private let lock = NSLock()
    private let costLimit: Int
    private let countLimit: Int
    private var entries: [Key: Node] = [:]
    private var head: Node?
    private var tail: Node?
    private var totalCost = 0
    private var expiringCount = 0
    private var scheduledExpiry: TimeInterval?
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

    private func appendToTail(_ node: Node) {
        node.prev = tail
        node.next = nil
        if let tail {
            tail.next = node
        } else {
            head = node
        }
        tail = node
    }

    private func unlink(_ node: Node) {
        let prev = node.prev
        let next = node.next
        if let prev {
            prev.next = next
        } else {
            head = next
        }
        if let next {
            next.prev = prev
        } else {
            tail = prev
        }
        node.prev = nil
        node.next = nil
    }

    private func moveToTail(_ node: Node) {
        guard tail !== node else { return }
        unlink(node)
        appendToTail(node)
    }

    private func removeNode(_ node: Node) {
        unlink(node)
        entries[node.key] = nil
        totalCost -= node.cost
        if node.expiry != nil { expiringCount -= 1 }
    }

    private func scheduleExpiry(force: Bool = false) {
        guard let timer else { return }
        guard expiringCount > 0 else {
            if scheduledExpiry != nil || force {
                scheduledExpiry = nil
                timer.schedule(deadline: .distantFuture)
            }
            return
        }
        var earliest: TimeInterval?
        var current = head
        while let node = current {
            if let expiry = node.expiry {
                earliest = earliest.map { min($0, expiry) } ?? expiry
            }
            current = node.next
        }
        if let next = earliest {
            if force || scheduledExpiry == nil || abs(next - scheduledExpiry!) > 0.025 {
                scheduledExpiry = next
                timer.schedule(deadline: .now() + max(0, next - ProcessInfo.processInfo.systemUptime),
                               leeway: .milliseconds(25))
            }
        } else if scheduledExpiry != nil || force {
            scheduledExpiry = nil
            timer.schedule(deadline: .distantFuture)
        }
    }

    private func removeExpired() {
        lock.lock()
        defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        var current = head
        while let node = current {
            let next = node.next
            if let expiry = node.expiry, expiry <= now {
                removeNode(node)
            }
            current = next
        }
        scheduleExpiry(force: true)
    }

    func value(forKey key: Key) -> Value? {
        lock.lock()
        defer { lock.unlock() }
        guard let node = entries[key] else { return nil }
        if let expiry = node.expiry {
            let now = ProcessInfo.processInfo.systemUptime
            if expiry <= now {
                removeNode(node)
                scheduleExpiry(force: true)
                return nil
            }
            let newExpiry = node.lifetime.map { now + $0 }
            let wasEarliest = scheduledExpiry.map { abs(expiry - $0) <= 0.025 } ?? false
            node.expiry = newExpiry
            moveToTail(node)
            if wasEarliest { scheduleExpiry(force: true) }
            return node.value
        }
        moveToTail(node)
        return node.value
    }

    func insert(_ value: Value, forKey key: Key, cost: Int = 1, lifetime: TimeInterval? = nil) {
        lock.lock()
        var needsExpiryReschedule = false
        defer {
            if needsExpiryReschedule { scheduleExpiry() }
            lock.unlock()
        }
        if let previous = entries[key] {
            if previous.expiry != nil { needsExpiryReschedule = true }
            removeNode(previous)
        }
        let cost = max(1, cost)
        guard countLimit > 0, cost <= costLimit else { return }
        while entries.count >= countLimit || totalCost > costLimit - cost {
            guard let oldest = head else { break }
            if oldest.expiry != nil { needsExpiryReschedule = true }
            removeNode(oldest)
        }
        precondition(lifetime.map { $0 > 0 && $0.isFinite } ?? true)
        let expiry: TimeInterval?
        if let duration = lifetime {
            ensureExpiryTimer()
            expiry = ProcessInfo.processInfo.systemUptime + duration
            expiringCount += 1
            if let currentScheduled = scheduledExpiry {
                if expiry! < currentScheduled { needsExpiryReschedule = true }
            } else {
                needsExpiryReschedule = true
            }
        } else {
            expiry = nil
        }
        let node = Node(key: key, value: value, cost: cost, lifetime: lifetime, expiry: expiry)
        entries[key] = node
        appendToTail(node)
        totalCost += cost
    }

    func removeValue(forKey key: Key) {
        lock.lock()
        defer { lock.unlock() }
        guard let removed = entries[key] else { return }
        let hadExpiry = removed.expiry != nil
        removeNode(removed)
        if hadExpiry { scheduleExpiry() }
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        var current = head
        while let node = current {
            let next = node.next
            node.prev = nil
            node.next = nil
            current = next
        }
        entries.removeAll()
        head = nil
        tail = nil
        totalCost = 0
        expiringCount = 0
        scheduleExpiry(force: true)
    }
}
