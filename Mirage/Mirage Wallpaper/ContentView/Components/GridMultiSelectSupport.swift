//
//  GridMultiSelectSupport.swift
//  Mirage Wallpaper
//
//  Created by dawalishi821 on 2026/12/13.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class GridMultiSelectController {
    var isActive = false
    var selectedIDs: Set<String> = []
    var isDragSelecting = false

    private var lastAnchorID: String?
    private var dragSelectBaselineIDs: Set<String> = []
    private var dragSelectTargetChecked = true
    private var dragSelectAnchorIndex: Int?
    private var dragSelectColumnCount: Int?

    var selectedCount: Int {
        selectedIDs.count
    }

    func isSelected(_ id: String) -> Bool {
        isActive && selectedIDs.contains(id)
    }

    func rememberAnchor(_ id: String) {
        lastAnchorID = id
    }

    func toggleLibraryItem(_ id: String, in ids: [String]) {
        if !isActive, let anchor = lastAnchorID, anchor != id, ids.contains(anchor) {
            enter(selecting: anchor)
        }
        toggle(id, orderedIDs: ids)
    }

    func selectRange(through id: String, in ids: [String], extending: Bool) {
        guard let anchor = lastAnchorID, let start = ids.firstIndex(of: anchor),
              let end = ids.firstIndex(of: id) else {
            enter(selecting: id)
            return
        }
        let range = ids[min(start, end)...max(start, end)]
        isActive = true
        if extending { selectedIDs.formUnion(range) } else { selectedIDs = Set(range) }
    }

    func enter(selecting id: String) {
        isActive = true
        selectedIDs = [id]
        lastAnchorID = id
    }

    func exit() {
        guard isActive || !selectedIDs.isEmpty || isDragSelecting || lastAnchorID != nil else { return }
        isActive = false
        selectedIDs.removeAll()
        lastAnchorID = nil
        resetDragSelectState()
    }

    func toggle(_ id: String, orderedIDs: [String], modifiers: NSEvent.ModifierFlags = []) {
        if modifiers.contains(.shift),
           let anchorID = lastAnchorID,
           let anchorIndex = orderedIDs.firstIndex(of: anchorID),
           let targetIndex = orderedIDs.firstIndex(of: id) {
            isActive = true
            let lo = min(anchorIndex, targetIndex)
            let hi = max(anchorIndex, targetIndex)
            for idx in lo...hi {
                selectedIDs.insert(orderedIDs[idx])
            }
            return
        }

        isActive = true
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
            if lastAnchorID == id { lastAnchorID = orderedIDs.first { selectedIDs.contains($0) } }
            if selectedIDs.isEmpty {
                exit()
            }
        } else {
            selectedIDs.insert(id)
            lastAnchorID = id
        }
    }

    func selectAll(orderedIDs: [String]) {
        guard !orderedIDs.isEmpty else { return }
        isActive = true
        selectedIDs = Set(orderedIDs)
        if lastAnchorID == nil {
            lastAnchorID = orderedIDs.first
        }
    }

    func toggleSelectAll(orderedIDs: [String]) {
        guard isActive, !orderedIDs.isEmpty else { return }
        if selectedIDs.count >= orderedIDs.count {
            exit()
        } else {
            selectedIDs = Set(orderedIDs)
            if lastAnchorID == nil {
                lastAnchorID = orderedIDs.first
            }
        }
    }

    func beginDragSelect(
        anchorIndex: Int,
        orderedIDs: [String],
        toggleAnchor: Bool,
        columnCount: Int? = nil
    ) {
        guard anchorIndex >= 0, anchorIndex < orderedIDs.count else { return }
        isActive = true
        isDragSelecting = true
        dragSelectAnchorIndex = anchorIndex
        dragSelectColumnCount = columnCount.flatMap { $0 > 0 ? $0 : nil }
        dragSelectBaselineIDs = selectedIDs
        let anchorID = orderedIDs[anchorIndex]
        lastAnchorID = anchorID
        if toggleAnchor {
            dragSelectTargetChecked = !selectedIDs.contains(anchorID)
            applyDragSelectRange(
                anchorIndex: anchorIndex,
                currentIndex: anchorIndex,
                orderedIDs: orderedIDs,
                columnCount: dragSelectColumnCount
            )
        } else {
            dragSelectTargetChecked = selectedIDs.contains(anchorID)
        }
    }

    func updateDragSelect(currentIndex: Int, orderedIDs: [String], columnCount: Int? = nil) {
        guard isDragSelecting,
              let anchorIndex = dragSelectAnchorIndex,
              !orderedIDs.isEmpty else { return }
        if let columnCount, columnCount > 0 {
            dragSelectColumnCount = max(dragSelectColumnCount ?? 0, columnCount)
        }
        applyDragSelectRange(
            anchorIndex: anchorIndex,
            currentIndex: currentIndex,
            orderedIDs: orderedIDs,
            columnCount: dragSelectColumnCount
        )
    }

    func finishDragSelect() {
        resetDragSelectState()
        if isActive && selectedIDs.isEmpty {
            exit()
        }
    }

    private func resetDragSelectState() {
        isDragSelecting = false
        dragSelectBaselineIDs.removeAll()
        dragSelectAnchorIndex = nil
        dragSelectColumnCount = nil
    }

    func reconcile(validIDs: [String]) {
        if let anchor = lastAnchorID, !validIDs.contains(anchor) {
            lastAnchorID = validIDs.first { selectedIDs.contains($0) }
        }
        guard isActive else { return }
        let valid = Set(validIDs)
        let filtered = selectedIDs.intersection(valid)
        if filtered != selectedIDs {
            selectedIDs = filtered
        }
        if selectedIDs.isEmpty && !isDragSelecting {
            exit()
        }
    }

    private func applyDragSelectRange(
        anchorIndex: Int,
        currentIndex: Int,
        orderedIDs: [String],
        columnCount: Int?
    ) {
        let maxIndex = orderedIDs.count - 1
        let clampedAnchor = max(0, min(maxIndex, anchorIndex))
        let clampedCurrent = max(0, min(maxIndex, currentIndex))
        let columns = max(1, columnCount ?? 1)
        let anchorRow = clampedAnchor / columns
        let anchorCol = clampedAnchor % columns
        let currentRow = clampedCurrent / columns
        let currentCol = clampedCurrent % columns
        let rowRange = min(anchorRow, currentRow)...max(anchorRow, currentRow)
        let colRange = min(anchorCol, currentCol)...max(anchorCol, currentCol)
        var next = dragSelectBaselineIDs

        for row in rowRange {
            let rowStart = row * columns
            for col in colRange {
                let idx = rowStart + col
                guard idx <= maxIndex else { continue }
                let id = orderedIDs[idx]
                if dragSelectTargetChecked {
                    next.insert(id)
                } else {
                    next.remove(id)
                }
            }
        }

        if next != selectedIDs {
            selectedIDs = next
        }
    }
}

@MainActor
final class GridFrameTracker {
    private var frames: [String: CGRect] = [:]

    func update(id: String, frame: CGRect) {
        guard frame.width > 0, frame.height > 0 else { return }
        if let existing = frames[id],
           abs(existing.origin.x - frame.origin.x) < 0.5,
           abs(existing.origin.y - frame.origin.y) < 0.5,
           abs(existing.size.width - frame.size.width) < 0.5,
           abs(existing.size.height - frame.size.height) < 0.5 {
            return
        }
        frames[id] = frame
    }

    func remove(id: String) {
        frames.removeValue(forKey: id)
    }

    func prune(keeping validIDs: Set<String>) {
        if frames.count > validIDs.count + 32 {
            frames = frames.filter { validIDs.contains($0.key) }
        }
    }

    func size(of id: String) -> CGSize? { frames[id]?.size }

    func columnCount(orderedIDs: [String]) -> Int? {
        var rows: [(midY: CGFloat, height: CGFloat, count: Int)] = []
        for id in orderedIDs {
            guard let rect = frames[id] else { continue }
            let rowIndex = rows.firstIndex {
                abs($0.midY - rect.midY) < min($0.height, rect.height) * 0.5
            }
            if let rowIndex {
                rows[rowIndex].count += 1
            } else {
                rows.append((midY: rect.midY, height: rect.height, count: 1))
            }
        }
        // Use the widest visible row so a trailing partial row does not reduce the column count.
        return rows.map(\.count).max()
    }

    func hitTestExact(point: CGPoint, orderedIDs: [String]) -> Int? {
        for (index, id) in orderedIDs.enumerated() {
            if let rect = frames[id], rect.contains(point) {
                return index
            }
        }
        return nil
    }

    func hitTestClamped(point: CGPoint, orderedIDs: [String]) -> Int? {
        if let exact = hitTestExact(point: point, orderedIDs: orderedIDs) {
            return exact
        }
        var bestIndex: Int?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for (index, id) in orderedIDs.enumerated() {
            guard let rect = frames[id] else { continue }
            let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
            let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
            let dist = dx * dx + (dy * 1.4) * (dy * 1.4)
            if dist < bestDistance {
                bestDistance = dist
                bestIndex = index
            }
        }
        return bestIndex
    }
}

struct GridCellFrameReporter: View {
    let id: String
    let coordinateSpace: String
    let tracker: GridFrameTracker

    var body: some View {
        GeometryReader { proxy in
            let frame = proxy.frame(in: .named(coordinateSpace))
            Color.clear
                .onAppear {
                    tracker.update(id: id, frame: frame)
                }
                .onChange(of: frame) { _, newFrame in
                    tracker.update(id: id, frame: newFrame)
                }
                .onDisappear {
                    tracker.remove(id: id)
                }
        }
        .allowsHitTesting(false)
    }
}

struct GridDragSelectAnchor: NSViewRepresentable {
    let controller: GridMultiSelectController
    let tracker: GridFrameTracker
    let orderedIDs: [String]
    let isEnabled: Bool
    var library: ContentViewModel? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller, tracker: tracker)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        view.translatesAutoresizingMaskIntoConstraints = false
        context.coordinator.library = library
        context.coordinator.attach(to: view)
        context.coordinator.orderedIDs = orderedIDs
        context.coordinator.isEnabled = isEnabled
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.library = library
        context.coordinator.attach(to: nsView)
        context.coordinator.orderedIDs = orderedIDs
        context.coordinator.isEnabled = isEnabled
        tracker.prune(keeping: Set(orderedIDs))
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    @MainActor
    final class Coordinator: NSObject, NSDraggingSource {
        weak var library: ContentViewModel?
        private var mouseDownEvent: NSEvent?
        private var resultIDs: [String] { library?.wallpaperPage.resultIDs ?? orderedIDs }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? .copy : []
        }

        private func startLibraryDrag(from view: NSView, index: Int) -> Bool {
            guard let library, let event = mouseDownEvent, orderedIDs.indices.contains(index) else { return false }
            let id = orderedIDs[index]
            let members = controller.isSelected(id) ? controller.selectedIDs : [id]
            guard let data = LibraryDrag(members: members).data else { return false }
            let writer = NSPasteboardItem()
            writer.setData(data, forType: NSPasteboard.PasteboardType(LibraryDrag.type.identifier))
            let item = NSDraggingItem(pasteboardWriter: writer)
            let point = view.convert(event.locationInWindow, from: nil)
            let scale = view.window?.backingScaleFactor ?? 1
            let pixels = WorkshopImageLoader.pixels(for: tracker.size(of: id) ?? CGSize(width: 180, height: 180), scale: scale)
            let preview = library.wallpapersByID[id].flatMap { wallpaper in
                let source = WorkshopImageLoader.Source(
                    url: wallpaper.wallpaperDirectory.appending(path: wallpaper.project.preview),
                    directory: wallpaper.wallpaperDirectory, relativePath: wallpaper.project.preview)
                return WorkshopImageLoader.shared.cachedImage(source: source, variant: .init(pixels: pixels, animated: false))?.image
            }
            let size = CGSize(width: 100, height: 94)
            let image = NSImage(size: size, flipped: false) { _ in
                for offset in (0..<min(members.count, 3)).reversed() {
                    let inset = CGFloat(offset) * 4
                    let box = CGRect(x: 2 + inset, y: 2 + inset, width: 74, height: 74)
                    NSColor.windowBackgroundColor.setFill()
                    NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
                    NSColor.separatorColor.setStroke()
                    NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).stroke()
                }
                let thumb = preview ?? NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
                if let thumb {
                    let frame = WallpaperLayout(source: thumb.size, bounds: CGRect(x: 6, y: 6, width: 66, height: 66),
                                                fillMode: "contain", position: .center).frame
                    thumb.draw(in: frame)
                }
                let text = NSAttributedString(string: String(members.count), attributes: [
                    .font: NSFont.boldSystemFont(ofSize: 13), .foregroundColor: NSColor.white
                ])
                let badge = CGRect(x: 96 - max(24, text.size().width + 12), y: 68,
                                   width: max(24, text.size().width + 12), height: 24)
                NSColor.systemRed.setFill()
                NSBezierPath(roundedRect: badge, xRadius: 12, yRadius: 12).fill()
                text.draw(at: CGPoint(x: badge.midX - text.size().width / 2, y: badge.midY - text.size().height / 2))
                return true
            }
            item.setDraggingFrame(CGRect(x: point.x - 40, y: point.y - 40, width: size.width, height: size.height),
                                  contents: image)
            cancelInteractionState()
            library.isFilterReveal = true
            view.beginDraggingSession(with: [item], event: event, source: self)
            return true
        }

        private enum KeyCode {
            static let a: UInt16 = 0
            static let escape: UInt16 = 53
        }

        private static let relevantModifiers: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
        private static let longPressDelay: TimeInterval = 0.32
        private static let dragStartThreshold: CGFloat = 8
        private static let armedDragThreshold: CGFloat = 6
        private static let autoScrollEdge: CGFloat = 52
        private static let autoScrollMaxStep: CGFloat = 14

        private let controller: GridMultiSelectController
        private let tracker: GridFrameTracker
        private weak var anchorView: NSView?

        var orderedIDs: [String] = [] {
            didSet { if oldValue != orderedIDs { cancelInteractionState() } }
        }
        var isEnabled = false {
            didSet {
                if !isEnabled {
                    cancelInteractionState()
                }
            }
        }

        private var eventMonitor: Any?
        private var longPressTimer: Timer?
        private var autoScrollTimer: Timer?

        private var pendingLongPressIndex: Int?
        private var downItemIndex: Int?
        private var downWindowPoint: CGPoint = .zero
        private var lastWindowPoint: CGPoint = .zero
        private var longPressTriggered = false
        private var armedDragSelectAfterLongPress = false
        private var mouseDownInMultiSelect = false
        private var didStartDragSelect = false
        private var suppressNextMouseUp = false

        init(controller: GridMultiSelectController, tracker: GridFrameTracker) {
            self.controller = controller
            self.tracker = tracker
        }

        func attach(to view: NSView) {
            anchorView = view
            installMonitorIfNeeded()
        }

        func teardown() {
            cancelInteractionState()
            if let eventMonitor {
                NSEvent.removeMonitor(eventMonitor)
                self.eventMonitor = nil
            }
        }

        private func installMonitorIfNeeded() {
            guard eventMonitor == nil else { return }
            let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .keyDown]
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
                guard let self else { return event }
                nonisolated(unsafe) let unsafeEvent = event
                let consumed = MainActor.assumeIsolated {
                    self.handle(unsafeEvent)
                }
                return consumed ? nil : event
            }
        }

        private func cancelInteractionState() {
            longPressTimer?.invalidate()
            longPressTimer = nil
            autoScrollTimer?.invalidate()
            autoScrollTimer = nil
            if didStartDragSelect {
                controller.finishDragSelect()
            }
            mouseDownEvent = nil
            pendingLongPressIndex = nil
            downItemIndex = nil
            longPressTriggered = false
            armedDragSelectAfterLongPress = false
            mouseDownInMultiSelect = false
            didStartDragSelect = false
            suppressNextMouseUp = false
        }

        /// Returns `true` when the event is consumed and should not propagate further.
        private func handle(_ event: NSEvent) -> Bool {
            guard isEnabled,
                  let anchorView,
                  let window = anchorView.window,
                  event.window === window,
                  window.isKeyWindow,
                  window.attachedSheet == nil,
                  !anchorView.isHiddenOrHasHiddenAncestor else {
                if event.type == .leftMouseUp {
                    cancelInteractionState()
                }
                return false
            }

            switch event.type {
            case .leftMouseDown:
                return handleMouseDown(event, anchorView: anchorView, window: window)
            case .leftMouseDragged:
                return handleMouseDragged(event, anchorView: anchorView)
            case .leftMouseUp:
                return handleMouseUp()
            case .keyDown:
                return handleKeyDown(event, window: window)
            default:
                return false
            }
        }

        private func handleMouseDown(_ event: NSEvent, anchorView: NSView, window: NSWindow) -> Bool {
            cancelInteractionState()
            guard event.clickCount == 1,
                  !orderedIDs.isEmpty,
                  let scrollView = anchorView.enclosingScrollView,
                  let contentView = window.contentView,
                  let hitView = contentView.hitTest(event.locationInWindow),
                  hitView.isDescendant(of: scrollView.contentView) else {
                return false
            }

            let point = swiftUIPoint(fromWindowPoint: event.locationInWindow, in: anchorView)
            guard let index = tracker.hitTestExact(point: point, orderedIDs: orderedIDs) else {
                return false
            }

            let modifiers = event.modifierFlags.intersection(Self.relevantModifiers)
            downWindowPoint = event.locationInWindow
            lastWindowPoint = event.locationInWindow
            downItemIndex = index

            if library != nil && (modifiers == .shift || modifiers == [.command, .shift]) {
                controller.selectRange(through: orderedIDs[index], in: resultIDs, extending: modifiers.contains(.command))
                suppressNextMouseUp = true
                return true
            }
            if modifiers == .command {
                if library != nil {
                    controller.toggleLibraryItem(orderedIDs[index], in: resultIDs)
                } else {
                    controller.toggle(orderedIDs[index], orderedIDs: orderedIDs, modifiers: modifiers)
                }
                suppressNextMouseUp = true
                return true
            }

            if modifiers == .shift, controller.isActive {
                controller.toggle(orderedIDs[index], orderedIDs: orderedIDs, modifiers: modifiers)
                suppressNextMouseUp = true
                return true
            }

            guard modifiers.isEmpty else {
                return false
            }

            mouseDownEvent = event
            if controller.isActive {
                mouseDownInMultiSelect = true
                return true
            }

            // Normal mode: arm a 0.32s long-press while letting short clicks pass through untouched.
            pendingLongPressIndex = index
            longPressTimer = Timer.scheduledTimer(withTimeInterval: Self.longPressDelay, repeats: false) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.fireLongPress()
                }
            }
            return false
        }

        private func fireLongPress() {
            longPressTimer = nil
            guard isEnabled,
                  let index = pendingLongPressIndex,
                  index >= 0,
                  index < orderedIDs.count else { return }
            pendingLongPressIndex = nil
            longPressTriggered = true
            armedDragSelectAfterLongPress = true
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            controller.enter(selecting: orderedIDs[index])
        }

        private func handleMouseDragged(_ event: NSEvent, anchorView: NSView) -> Bool {
            lastWindowPoint = event.locationInWindow
            let distance = hypot(
                event.locationInWindow.x - downWindowPoint.x,
                event.locationInWindow.y - downWindowPoint.y
            )

            if library != nil, !longPressTriggered, !didStartDragSelect,
               distance >= Self.dragStartThreshold, let index = downItemIndex, orderedIDs.indices.contains(index),
               !controller.isActive || controller.isSelected(orderedIDs[index]),
               startLibraryDrag(from: anchorView, index: index) { return true }

            if pendingLongPressIndex != nil && !longPressTriggered {
                if distance > Self.dragStartThreshold {
                    longPressTimer?.invalidate()
                    longPressTimer = nil
                    pendingLongPressIndex = nil
                }
                return false
            }

            if armedDragSelectAfterLongPress {
                if distance >= Self.armedDragThreshold, let anchorIndex = downItemIndex {
                    armedDragSelectAfterLongPress = false
                    didStartDragSelect = true
                    let columnCount = tracker.columnCount(orderedIDs: orderedIDs)
                    controller.beginDragSelect(
                        anchorIndex: anchorIndex,
                        orderedIDs: orderedIDs,
                        toggleAnchor: false,
                        columnCount: columnCount
                    )
                    updateDragSelect(
                        atWindowPoint: event.locationInWindow,
                        in: anchorView,
                        columnCount: columnCount
                    )
                    startAutoScrollIfNeeded()
                }
                return true
            }

            if mouseDownInMultiSelect {
                var cachedColumnCount: Int?
                if !didStartDragSelect, distance >= Self.dragStartThreshold, let anchorIndex = downItemIndex {
                    didStartDragSelect = true
                    cachedColumnCount = tracker.columnCount(orderedIDs: orderedIDs)
                    controller.beginDragSelect(
                        anchorIndex: anchorIndex,
                        orderedIDs: orderedIDs,
                        toggleAnchor: true,
                        columnCount: cachedColumnCount
                    )
                    startAutoScrollIfNeeded()
                }
                if didStartDragSelect {
                    updateDragSelect(
                        atWindowPoint: event.locationInWindow,
                        in: anchorView,
                        columnCount: cachedColumnCount
                    )
                }
                return true
            }

            if didStartDragSelect {
                updateDragSelect(atWindowPoint: event.locationInWindow, in: anchorView)
                return true
            }

            return false
        }

        private func handleMouseUp() -> Bool {
            longPressTimer?.invalidate()
            longPressTimer = nil
            autoScrollTimer?.invalidate()
            autoScrollTimer = nil

            let wasDragSelecting = didStartDragSelect
            let wasLongPress = longPressTriggered
            let wasMultiSelectTap = mouseDownInMultiSelect && !didStartDragSelect
            let shouldSuppress = suppressNextMouseUp
            let tapIndex = downItemIndex
            if library != nil, !controller.isActive, let index = pendingLongPressIndex, orderedIDs.indices.contains(index) {
                controller.rememberAnchor(orderedIDs[index])
            }

            mouseDownEvent = nil
            pendingLongPressIndex = nil
            downItemIndex = nil
            longPressTriggered = false
            armedDragSelectAfterLongPress = false
            mouseDownInMultiSelect = false
            didStartDragSelect = false
            suppressNextMouseUp = false

            if wasDragSelecting {
                controller.finishDragSelect()
                return !wasLongPress
            }
            if wasMultiSelectTap, let tapIndex, tapIndex >= 0, tapIndex < orderedIDs.count {
                controller.toggle(orderedIDs[tapIndex], orderedIDs: resultIDs)
                return true
            }
            return shouldSuppress
        }

        private func handleKeyDown(_ event: NSEvent, window: NSWindow) -> Bool {
            let modifiers = event.modifierFlags.intersection(Self.relevantModifiers)
            if event.keyCode == KeyCode.escape, modifiers.isEmpty, controller.isActive {
                controller.exit()
                return true
            }
            if event.keyCode == KeyCode.a,
               modifiers == .command,
               canHandleSelectAll(in: window),
               !orderedIDs.isEmpty {
                controller.selectAll(orderedIDs: resultIDs)
                return true
            }
            return false
        }

        private func canHandleSelectAll(in window: NSWindow) -> Bool {
            guard !(window.firstResponder is NSTextView) else { return false }
            if library != nil || controller.isActive { return true }
            guard let anchorView, let scrollView = anchorView.enclosingScrollView else { return false }
            if let responderView = window.firstResponder as? NSView {
                if responderView.isDescendant(of: scrollView) || responderView === window.contentView {
                    return true
                }
                return false
            }
            return window.firstResponder === window || window.firstResponder == nil
        }

        private func updateDragSelect(
            atWindowPoint windowPoint: CGPoint,
            in anchorView: NSView,
            columnCount: Int? = nil
        ) {
            let point = swiftUIPoint(fromWindowPoint: windowPoint, in: anchorView)
            if let hitIndex = tracker.hitTestClamped(point: point, orderedIDs: orderedIDs) {
                controller.updateDragSelect(
                    currentIndex: hitIndex,
                    orderedIDs: orderedIDs,
                    columnCount: columnCount ?? tracker.columnCount(orderedIDs: orderedIDs)
                )
            }
        }

        private func startAutoScrollIfNeeded() {
            guard autoScrollTimer == nil else { return }
            autoScrollTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.autoScrollTick()
                }
            }
        }

        private func autoScrollTick() {
            guard didStartDragSelect,
                  let anchorView,
                  let scrollView = anchorView.enclosingScrollView,
                  let documentView = scrollView.documentView else {
                autoScrollTimer?.invalidate()
                autoScrollTimer = nil
                return
            }

            let clipView = scrollView.contentView
            let visibleRect = clipView.bounds
            let pointInClip = clipView.convert(lastWindowPoint, from: nil)
            let localY = pointInClip.y - visibleRect.minY
            let height = visibleRect.height
            guard height > Self.autoScrollEdge * 2 else { return }

            let isFlipped = clipView.isFlipped
            var deltaY: CGFloat = 0
            if localY < Self.autoScrollEdge {
                let ratio = min(1, max(0, (Self.autoScrollEdge - localY) / Self.autoScrollEdge))
                deltaY = (isFlipped ? -1 : 1) * (2 + Self.autoScrollMaxStep * ratio)
            } else if localY > height - Self.autoScrollEdge {
                let ratio = min(1, max(0, (localY - (height - Self.autoScrollEdge)) / Self.autoScrollEdge))
                deltaY = (isFlipped ? 1 : -1) * (2 + Self.autoScrollMaxStep * ratio)
            }

            guard deltaY != 0 else { return }
            let minOriginY = documentView.bounds.minY
            let maxOriginY = max(minOriginY, documentView.bounds.maxY - visibleRect.height)
            let nextOriginY = min(max(minOriginY, visibleRect.origin.y + deltaY), maxOriginY)
            guard abs(nextOriginY - visibleRect.origin.y) > 0.25 else { return }

            clipView.scroll(to: CGPoint(x: visibleRect.origin.x, y: nextOriginY))
            scrollView.reflectScrolledClipView(clipView)
            updateDragSelect(atWindowPoint: lastWindowPoint, in: anchorView)
        }

        private func swiftUIPoint(fromWindowPoint windowPoint: CGPoint, in view: NSView) -> CGPoint {
            let local = view.convert(windowPoint, from: nil)
            return view.isFlipped
                ? local
                : CGPoint(x: local.x, y: view.bounds.height - local.y)
        }
    }
}

struct MultiSelectCheckBadge: View {
    let isChecked: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(isChecked ? Color.accentColor : Color.black.opacity(0.35))
            Circle()
                .strokeBorder(Color.white.opacity(isChecked ? 0.95 : 0.85), lineWidth: 1.75)
            if isChecked {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .frame(width: 22, height: 22)
        .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
        .animation(.spring(response: 0.2, dampingFraction: 0.78), value: isChecked)
    }
}
