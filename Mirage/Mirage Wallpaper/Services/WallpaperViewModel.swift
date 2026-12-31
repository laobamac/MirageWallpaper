//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import SwiftUI
import Observation
import CoreGraphics
import Combine

struct WallpaperRuntimeState: Codable, Equatable {
    var volume: Float = 1.0
    var speed: Float = 1.0
    var muted: Bool = false
    var fillMode: FillMode = .cover
    var followsDefaultFillMode = true
    var blurPortraitImages = false
    private var displayFillModes: [String: FillMode]?
    var position: WallpaperPosition = .center
    var colorAdjustment = WallpaperColorAdjustment()
    var propertyOverrides: [String: WEPropertyValue] = [:]

    mutating func storeFillMode(for display: DisplayKey, merging previous: Self?) {
        var preferences = previous?.displayFillModes ?? [:]
        preferences[display.rawValue] = followsDefaultFillMode ? nil : fillMode
        displayFillModes = preferences
    }

    mutating func restoreFillMode(for display: DisplayKey) {
        guard let preferences = displayFillModes else { return }
        let mode = preferences[display.rawValue]
        followsDefaultFillMode = mode == nil
        if let mode { fillMode = mode }
        displayFillModes = nil
    }

    mutating func resolveLayout(for kind: WallpaperKind, defaultMode: FillMode, blur: Bool) {
        guard kind == .image || kind == .video else { return }
        if followsDefaultFillMode { fillMode = defaultMode }
        blurPortraitImages = kind == .image && blur
    }

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        volume = try values.decodeIfPresent(Float.self, forKey: .volume) ?? 1
        speed = try values.decodeIfPresent(Float.self, forKey: .speed) ?? 1
        muted = try values.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        displayFillModes = try values.decodeIfPresent([String: FillMode].self, forKey: .displayFillModes)
        let storedMode = try values.decodeIfPresent(FillMode.self, forKey: .fillMode)
        fillMode = storedMode ?? .cover
        followsDefaultFillMode = try values.decodeIfPresent(Bool.self, forKey: .followsDefaultFillMode) ?? (storedMode == nil)
        blurPortraitImages = try values.decodeIfPresent(Bool.self, forKey: .blurPortraitImages) ?? false
        position = try values.decodeIfPresent(WallpaperPosition.self, forKey: .position) ?? .center
        colorAdjustment = try values.decodeIfPresent(WallpaperColorAdjustment.self, forKey: .colorAdjustment) ?? .init()
        propertyOverrides = try values.decodeIfPresent([String: WEPropertyValue].self,
                                                        forKey: .propertyOverrides) ?? [:]
    }
}

struct DisplayWallpaperState: Codable, Equatable {
    var wallpaper: WEWallpaper
    var runtime: WallpaperRuntimeState
}

@Observable
class WallpaperViewModel: PlaylistPlayback {
    let renderer = RendererController()
    let propertyModel = WallpaperPropertyModel()
    let controlState = WallpaperControlState()
    private var externalLockPreparation: UUID?
    private var resetStorageAssignments: [DisplayKey: UUID] = [:]
    private var scriptStorageSnapshots: [DisplayKey: (wallpaperID: String, values: [String: String])] = [:]

    func renderSnapshots(for wallpaperID: String) -> [String: WallpaperRenderSnapshot] {
        Dictionary(uniqueKeysWithValues: displayStates.compactMap { key, state in
            let wallpaper = state.wallpaper
            guard wallpaper.id == wallpaperID else { return nil }
            let storage = scriptStorageSnapshots[key].flatMap {
                $0.wallpaperID == wallpaper.id ? $0.values : nil
            }
            return (key.rawValue, WallpaperRenderSnapshot(runtime: state.runtime,
                properties: effectiveProperties(for: wallpaper, runtime: state.runtime), scriptStorage: storage))
        })
    }

    @MainActor
    func refreshScriptStorage(for wallpaper: WEWallpaper? = nil, timeout: TimeInterval = 2) async {
        await renderer.refreshScriptStorage(wallpaperID: wallpaper?.id, timeout: timeout)
    }

    private struct PreviewSelection {
        let id: UUID
        var wallpaper: WEWallpaper
        var runtime: WallpaperRuntimeState
        var assignmentID: UUID?
        var isApplying = true
    }

    @ObservationIgnored private var previewSelections: [DisplayKey: PreviewSelection] = [:]
    private(set) var previewWallpaper = WallpaperViewModel.invalidWallpaper
    private(set) var isApplyingSelection = false
    @ObservationIgnored private let persistsChanges: Bool

    private struct AppliedPlaybackState: Equatable {
        let paused: Bool
        let muted: Bool
        let volume: Float
        let speed: Float
        let powerState: MiragePowerState
        let fps: Int
    }

    private struct PendingAssignmentProposal {
        let id: UUID
        let key: DisplayKey
        let state: DisplayWallpaperState
        let restoreFocus: Bool
        let completion: AssignmentCompletion?
    }

    private final class AssignmentCompletion {
        private var callback: ((Bool) -> Void)?

        init(_ callback: @escaping (Bool) -> Void) {
            self.callback = callback
        }

        func finish(_ success: Bool) {
            let callback = callback
            self.callback = nil
            callback?(success)
        }
    }

    private struct FailedAssignmentRecovery {
        let proposalID: UUID
        let committedAssignmentID: UUID
        let displayID: CGDirectDisplayID
        var waiterID: UUID?
    }

    private static let assignmentsDefaultsKey = "DisplayAssignments"
    private static let selectedDisplayDefaultsKey = "SelectedDisplay"
    private static let legacyWallpaperDefaultsKey = "CurrentWallpaper"
    private static let runtimeKeyPrefix = "Runtime_"
    private static let positionDefaultsKey = "WallpaperPositionsByDisplay"
    private static let colorDefaultsKey = "WallpaperColorsByDisplay"
    private static let sessionPauseRepairDefaultsKey = "DidRepairSessionPausedRuntimes"

    private(set) var displayStates: [DisplayKey: DisplayWallpaperState] = [:] {
        didSet {
            refreshSelectedState()
            displayStatesChanges.send(displayStates)
        }
    }

    let displayStatesChanges = CurrentValueSubject<[DisplayKey: DisplayWallpaperState], Never>([:])
    let wallpaperChangeRequests = PassthroughSubject<DisplayKey, Never>()
    @ObservationIgnored var onCommittedWallpaperChanged: ((DisplayKey) -> Void)?
    private var selectedWallpaperSnapshot = WallpaperViewModel.invalidWallpaper
    private var selectedRuntimeSnapshot = WallpaperRuntimeState()
    private(set) var defaultFillMode: FillMode = .cover
    private var blurPortraitImages = false
    private var positionAvailabilityGeneration: UInt64 = 0
    private var pendingPreparations: [DisplayKey: UUID] = [:]
    private var preparationWorkers: [DisplayKey: LatestValueWorker<URL, WEWallpaper>] = [:]

    var selectedDisplayKey: DisplayKey {
        didSet {
            guard selectedDisplayKey != oldValue else { return }
            if persistsChanges {
                UserDefaults.standard.set(selectedDisplayKey.rawValue,
                                          forKey: Self.selectedDisplayDefaultsKey)
            }
            refreshSelectedState()
            syncStatusItems()
        }
    }

    var currentByScreen: [Int: WEWallpaper] = [:]

    private var pendingScreenAssignments: [CGDirectDisplayID: UUID] = [:]
    private var pendingSceneBackendChanges = Set<DisplayKey>()
    private var pendingAssignmentProposals: [CGDirectDisplayID: [PendingAssignmentProposal]] = [:]
    private var failedAssignmentRecoveries: [DisplayKey: FailedAssignmentRecovery] = [:]
    private var committedAssignmentIDs: [DisplayKey: UUID] = [:]
    private var lastAppliedPlayback: [DisplayKey: AppliedPlaybackState] = [:]
    private var stoppedByPlaybackPolicy: Set<DisplayKey> = []
    private let persistenceQueue = CoalescingWorkQueue(label: "cn.laobamac.Mirage.wallpaper.persistence")
    private var savedRuntimeSnapshots: [String: WallpaperRuntimeState] = [:]
    private var statesSaveWorkItem: DispatchWorkItem?
    private var runtimeSaveWorkItems: [DisplayKey: DispatchWorkItem] = [:]
    @ObservationIgnored private let playbackCommands = LatestValueThrottler<DisplayKey>()
    @ObservationIgnored private let propertyCommands = LatestValueThrottler<DisplayKey>()
    @ObservationIgnored private let positionCommands = LatestValueThrottler<DisplayKey>()
    @ObservationIgnored private let colorCommands = LatestValueThrottler<DisplayKey>()
    private var colorsByDisplay: [String: [String: WallpaperColorAdjustment]] = {
        guard let data = UserDefaults.standard.data(forKey: WallpaperViewModel.colorDefaultsKey),
              let colors = try? JSONDecoder().decode([String: [String: WallpaperColorAdjustment]].self, from: data) else { return [:] }
        return colors
    }()
    private var positionCaptureWorkItems: [DisplayKey: DispatchWorkItem] = [:]
    private var positionsByDisplay: [String: [String: WallpaperPosition]] = {
        guard let data = UserDefaults.standard.data(forKey: WallpaperViewModel.positionDefaultsKey),
              let positions = try? JSONDecoder().decode([String: [String: WallpaperPosition]].self,
                                                        from: data) else { return [:] }
        return positions
    }()
    private var pendingPropertyCommands: [DisplayKey: [String: WEProjectProperty]] = [:]
    private var sessionPaused = false
    private var dynamicLockScreenPaused = false
    private var externalLockScreenSuspended = false
    private var externalLockHandoff: (id: UUID, completion: () -> Void, deadline: DispatchWorkItem)?
    private var externalLockHandoffWaiters: [CGDirectDisplayID: UUID] = [:]
    private var sessionMuted = false

    static var invalidWallpaper: WEWallpaper {
        WEWallpaper(using: .invalid, where: URL(fileURLWithPath: "/dev/null"))
    }

    init(initialStates: [DisplayKey: DisplayWallpaperState]? = nil) {
        persistsChanges = initialStates == nil
        let registry = DisplayRegistry.shared
        let stored = UserDefaults.standard.string(forKey: Self.selectedDisplayDefaultsKey)
            .map(DisplayKey.init(rawValue:))
        let connectedKeys = registry.connectedKeys
        if let first = initialStates?.keys.sorted(by: { $0.rawValue < $1.rawValue }).first {
            selectedDisplayKey = first
        } else if let stored, connectedKeys.contains(stored) {
            selectedDisplayKey = stored
        } else {
            selectedDisplayKey = registry.mainKey ?? DisplayKey(rawValue: "idx:0")
        }

        var loaded = initialStates ?? Self.loadPersistedStates()
        if initialStates == nil, loaded.isEmpty, let migrated = Self.loadLegacyState(),
           let mainKey = registry.mainKey {
            loaded[mainKey] = migrated
        }
        if initialStates == nil && Self.repairRuntimesZeroedByLegacyPause() {
            for (key, state) in loaded {
                var repaired = state
                if repaired.runtime.speed == 0 { repaired.runtime.speed = 1 }
                if repaired.runtime.volume == 0 { repaired.runtime.volume = 1 }
                guard repaired != state else { continue }
                loaded[key] = repaired
            }
        }
        if initialStates == nil {
            let settings = AppDelegate.shared.globalSettingsViewModel.savedSettings
            defaultFillMode = settings.effectiveDefaultFillMode
            blurPortraitImages = settings.shouldBlurPortraitImages
            for (key, state) in loaded {
                var runtime = state.runtime
                runtime.restoreFillMode(for: key)
                loaded[key]?.runtime = resolvedLayout(runtime, for: state.wallpaper)
            }
        }
        displayStates = loaded
        refreshSelectedState()
        displayStatesChanges.send(loaded)
        committedAssignmentIDs = Dictionary(uniqueKeysWithValues: loaded.keys.map { ($0, UUID()) })

        renderer.onScriptStorageChanged = { [weak self] displayID, wallpaperID, assignmentID, values in
            guard let self, self.persistsChanges,
                  let key = DisplayRegistry.shared.info(forDisplay: displayID)?.key,
                  let state = self.displayStates[key], state.wallpaper.id == wallpaperID,
                  assignmentID == self.committedAssignmentIDs[key],
                  assignmentID != self.resetStorageAssignments[key] else { return }
            self.resetStorageAssignments[key] = nil
            if let previous = self.scriptStorageSnapshots[key],
               previous.wallpaperID == wallpaperID, previous.values == values { return }
            self.scriptStorageSnapshots[key] = (wallpaperID, values)
            self.scheduleRuntimeSave(for: key)
        }
        renderer.isWallpaperTrusted = { WallpaperViewModel.isWallpaperTrusted($0) }
        renderer.onPositionAvailabilityChanged = { [weak self] displayID in
            guard let self, self.selectedDisplay?.displayID == displayID else { return }
            self.positionAvailabilityGeneration &+= 1
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(displayTopologyChanged(_:)),
            name: DisplayRegistry.didChangeNotification, object: DisplayRegistry.shared)
        persistStates()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: 显示器状态

    var connectedDisplays: [DisplayInfo] {
        DisplayRegistry.shared.connected
    }

    var selectedDisplay: DisplayInfo? {
        DisplayRegistry.shared.info(for: selectedDisplayKey)
    }

    var selectedDisplayName: String {
        DisplayRegistry.shared.displayName(for: selectedDisplayKey)
    }

    var hasAnyWallpaper: Bool {
        !displayStates.isEmpty
    }

    func state(for key: DisplayKey) -> DisplayWallpaperState? {
        displayStates[key]
    }

    func wallpaper(for key: DisplayKey) -> WEWallpaper {
        displayStates[key]?.wallpaper ?? WallpaperViewModel.invalidWallpaper
    }

    func runtime(for key: DisplayKey) -> WallpaperRuntimeState {
        displayStates[key]?.runtime ?? WallpaperRuntimeState()
    }

    func isRendering(_ key: DisplayKey) -> Bool {
        guard let displayID = DisplayRegistry.shared.displayID(for: key) else { return false }
        return renderer.isRendering(onDisplay: displayID)
    }

    // MARK: 选中显示器的门面

    var currentWallpaper: WEWallpaper {
        get { selectedWallpaperSnapshot }
        set { assign(newValue, to: selectedDisplayKey, restoreFocus: true) }
    }

    private func refreshSelectedState() {
        let state = displayStates[selectedDisplayKey]
        let wallpaper = state?.wallpaper ?? Self.invalidWallpaper
        let runtime = state?.runtime ?? WallpaperRuntimeState()
        if !selectedWallpaperSnapshot.hasSamePresentation(as: wallpaper) {
            selectedWallpaperSnapshot = wallpaper
        }
        if selectedRuntimeSnapshot != runtime {
            selectedRuntimeSnapshot = runtime
        }
        refreshPreviewState()
    }

    private func refreshPreviewState() {
        let selection = previewSelections[selectedDisplayKey]
        let wallpaper = selection?.wallpaper ?? selectedWallpaperSnapshot
        let runtime = wallpaper.id == selectedWallpaperSnapshot.id
            ? selectedRuntimeSnapshot : selection?.runtime ?? WallpaperRuntimeState()
        if !previewWallpaper.hasSamePresentation(as: wallpaper) { previewWallpaper = wallpaper }
        let applying = selection?.isApplying ?? false
        if isApplyingSelection != applying { isApplyingSelection = applying }
        propertyModel.update(properties: wallpaper.project.general?.properties?.items ?? [:],
                             overrides: runtime.propertyOverrides)
        controlState.update(selectedRuntimeSnapshot)
    }

    private func beginPreview(_ wallpaper: WEWallpaper, runtime: WallpaperRuntimeState,
                              for key: DisplayKey, id: UUID, assignmentID: UUID? = nil) {
        previewSelections[key] = PreviewSelection(id: id, wallpaper: wallpaper, runtime: runtime,
                                                  assignmentID: assignmentID)
        if key == selectedDisplayKey { refreshPreviewState() }
    }

    private func finishPreview(for key: DisplayKey, id: UUID) {
        guard previewSelections[key]?.id == id else { return }
        previewSelections[key] = nil
        if key == selectedDisplayKey { refreshPreviewState() }
    }

    func cancelPendingPreview(wallpaperID: String, onDisplay displayID: CGDirectDisplayID? = nil) {
        for key in Array(previewSelections.keys) {
            guard displayID == nil || DisplayRegistry.shared.displayID(for: key) == displayID else { continue }
            cancelPendingPreview(wallpaperID: wallpaperID, for: key)
        }
    }

    func cancelPendingPreview(wallpaperID: String, for key: DisplayKey) {
        guard let selection = previewSelections[key], selection.wallpaper.id == wallpaperID,
              selection.assignmentID == nil else { return }
        pendingPreparations[key] = nil
        preparationWorkers[key]?.cancel()
        finishPreview(for: key, id: selection.id)
    }

    @discardableResult
    func updateStoredMetadata(title: String? = nil,
                              tags: [String]? = nil,
                              for key: DisplayKey? = nil) -> WEWallpaper? {
        let targetKey = key ?? selectedDisplayKey
        guard let current = displayStates[targetKey],
              let updated = current.wallpaper.updateStoredMetadata(title: title, tags: tags) else {
            return nil
        }
        let targetID = current.wallpaper.id
        var states = displayStates
        for displayKey in states.keys {
            guard states[displayKey]?.wallpaper.id == targetID else { continue }
            states[displayKey]?.wallpaper = updated
        }
        displayStates = states

        var currentWallpapers = currentByScreen
        for screen in currentWallpapers.keys {
            guard currentWallpapers[screen]?.id == targetID else { continue }
            currentWallpapers[screen] = updated
        }
        currentByScreen = currentWallpapers

        for displayID in pendingAssignmentProposals.keys {
            guard let proposals = pendingAssignmentProposals[displayID] else { continue }
            pendingAssignmentProposals[displayID] = proposals.map { proposal in
                guard proposal.state.wallpaper.id == targetID else { return proposal }
                var state = proposal.state
                state.wallpaper = updated
                return PendingAssignmentProposal(id: proposal.id, key: proposal.key, state: state,
                                                restoreFocus: proposal.restoreFocus,
                                                completion: proposal.completion)
            }
        }
        persistStates()
        return updated
    }

    var runtime: WallpaperRuntimeState {
        get { selectedRuntimeSnapshot }
        set {
            guard var state = displayStates[selectedDisplayKey] else { return }
            state.runtime = Self.normalizedRuntime(newValue, for: state.wallpaper)
            displayStates[selectedDisplayKey] = state
            persistStates()
        }
    }

    var playVolume: Float {
        get { controlState.volume }
        set { setVolume(newValue, for: selectedDisplayKey) }
    }

    var playRate: Float {
        get { controlState.speed }
        set { setSpeed(newValue, for: selectedDisplayKey) }
    }

    // MARK: 全局设置桥接

    private var masterVolume: Float {
        Float(AppDelegate.shared.globalSettingsViewModel.settings.masterVolume)
    }
    private var globalMuted: Bool {
        AppDelegate.shared.globalSettingsViewModel.settings.globalMuted
    }
    private var globalFps: Int {
        Int(AppDelegate.shared.globalSettingsViewModel.settings.fps)
    }
    private var enableSpectrum: Bool {
        AppDelegate.shared.globalSettingsViewModel.settings.enableSpectrum
    }
    private func currentPlaybackPolicy(for key: DisplayKey) -> GSPlayback {
        externalLockScreenSuspended ? .stop
            : AppDelegate.shared.globalSettingsViewModel.effectivePlaybackAction(for: key)
    }

    private func isPaused(_ state: WallpaperRuntimeState, action: GSPlayback) -> Bool {
        sessionPaused || dynamicLockScreenPaused || state.speed == 0 || action == .pause
    }

    private func isMuted(_ state: WallpaperRuntimeState, action: GSPlayback) -> Bool {
        sessionMuted || dynamicLockScreenPaused || state.muted || globalMuted || state.volume == 0 || action == .mute
    }

    // MARK: 信任（网页壁纸安全确认）

    private static let sessionTrustLock = NSLock()
    nonisolated(unsafe) private static var sessionTrusted: Set<String> = []

    private static func trustID(for wallpaper: WEWallpaper) -> String {
        wallpaper.wallpaperDirectory.standardizedFileURL.path
    }

    static func trustForSession(_ w: WEWallpaper) {
        sessionTrustLock.lock()
        sessionTrusted.insert(trustID(for: w))
        sessionTrustLock.unlock()
    }

    static func clearSessionTrust() {
        sessionTrustLock.lock()
        sessionTrusted.removeAll()
        sessionTrustLock.unlock()
    }

    static func isWallpaperTrusted(_ w: WEWallpaper) -> Bool {
        let id = trustID(for: w)
        if isWallpaperPersistentlyTrusted(atPath: w.id) { return true }
        sessionTrustLock.lock()
        defer { sessionTrustLock.unlock() }
        return sessionTrusted.contains(id)
    }

    static func isWallpaperPersistentlyTrusted(atPath path: String) -> Bool {
        let list = UserDefaults.standard.stringArray(forKey: "TrustedWallpapers") ?? []
        return list.contains(path) || list.contains(URL(fileURLWithPath: path).standardizedFileURL.path)
    }

    func isTrusted(_ w: WEWallpaper) -> Bool {
        WallpaperViewModel.isWallpaperTrusted(w)
    }

    func trust(_ w: WEWallpaper) {
        let existing = UserDefaults.standard.stringArray(forKey: "TrustedWallpapers") ?? []
        var list = Set(existing.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        list.insert(Self.trustID(for: w))
        UserDefaults.standard.set(list.sorted(), forKey: "TrustedWallpapers")
    }

    func trustAndApply(_ w: WEWallpaper) {
        trust(w)
        assign(w, to: selectedDisplayKey, restoreFocus: true)
    }

    func requestApply(_ wallpaper: WEWallpaper) {
        requestApply(wallpaper, to: selectedDisplayKey)
    }

    func requestApply(_ wallpaper: WEWallpaper, to key: DisplayKey) {
        prepareWallpaper(wallpaper, for: key) { [weak self] fresh in
            self?.requestPreparedWallpaper(fresh, to: key)
        }
    }

    func prepareWallpaper(_ wallpaper: WEWallpaper, for key: DisplayKey,
                          completion: @escaping (WEWallpaper) -> Void) {
        wallpaperChangeRequests.send(key)
        let token = UUID()
        pendingPreparations[key] = token
        var initial = displayStates[key]?.wallpaper.id == wallpaper.id
            ? runtime(for: key) : savedRuntimeSnapshots[wallpaper.id] ?? WallpaperRuntimeState()
        initial.restoreFillMode(for: key)
        beginPreview(wallpaper, runtime: resolvedLayout(initial, for: wallpaper), for: key, id: token)
        let worker = preparationWorkers[key] ?? LatestValueWorker<URL, WEWallpaper>(
            label: "cn.laobamac.Mirage.wallpaper.prepare.\(key.rawValue)", process: WEWallpaper.load)
        preparationWorkers[key] = worker
        worker.submit(wallpaper.wallpaperDirectory) { [weak self] fresh in
            guard let self, self.pendingPreparations[key] == token else { return }
            self.pendingPreparations[key] = nil
            if (fresh.presentationIsValid && fresh.kind != .unsupported) || fresh.needsPresetDependency {
                if self.previewSelections[key]?.id == token {
                    self.previewSelections[key]?.wallpaper = fresh
                    self.previewSelections[key]?.isApplying = !fresh.needsPresetDependency
                    if key == self.selectedDisplayKey { self.refreshPreviewState() }
                }
            } else {
                self.finishPreview(for: key, id: token)
            }
            completion(fresh)
        }
    }

    func requestPreparedWallpaper(_ wallpaper: WEWallpaper, to key: DisplayKey) {
        guard wallpaper.presentationIsValid, wallpaper.kind != .unsupported else {
            cancelPendingPreview(wallpaperID: wallpaper.id, for: key)
            return
        }
        if wallpaper.kind == .web, !isTrusted(wallpaper) {
            guard let displayID = DisplayRegistry.shared.displayID(for: key) else {
                cancelPendingPreview(wallpaperID: wallpaper.id, for: key)
                return
            }
            previewSelections[key]?.isApplying = false
            if key == selectedDisplayKey { refreshPreviewState() }
            AppDelegate.shared.contentViewModel.warningUnsafeWallpaperModal(
                which: wallpaper, action: .applyOnDisplay(displayID))
            return
        }
        assign(wallpaper, to: key, restoreFocus: true)
    }

    // MARK: 指派与停止

    func assign(_ wallpaper: WEWallpaper, to key: DisplayKey, restoreFocus: Bool = false,
                preservingPlaybackState: Bool = false, completion: ((Bool) -> Void)? = nil) {
        if !preservingPlaybackState { wallpaperChangeRequests.send(key) }
        let completion = completion.map(AssignmentCompletion.init)
        pendingPreparations[key] = nil
        preparationWorkers[key]?.cancel()
        guard wallpaper.presentationIsValid, wallpaper.kind != .unsupported else {
            clear(key)
            completion?.finish(false)
            return
        }
        let previous = displayStates[key]
        if !preservingPlaybackState { clearSessionPlaybackOverrides() }
        var resolved: WallpaperRuntimeState
        if let previous, previous.wallpaper.id == wallpaper.id {
            resolved = previous.runtime
        } else {
            resolved = storedRuntime(for: wallpaper, on: key)
            resolved.position = positionsByDisplay[key.rawValue]?[wallpaper.id] ?? .center
        }
        let state = DisplayWallpaperState(wallpaper: wallpaper, runtime: resolvedLayout(resolved, for: wallpaper))
        let previewID = UUID()
        beginPreview(wallpaper, runtime: state.runtime, for: key, id: previewID)
        cancelPendingProperties(for: key)
        let shouldRestoreFocus = restoreFocus && Thread.isMainThread && NSApp.isActive &&
            AppDelegate.shared.mainWindowController?.window?.isVisible == true

        guard let displayID = DisplayRegistry.shared.displayID(for: key) else {
            discardPendingAssignment(for: key)
            commitAssignmentState(state, assignmentID: UUID(), for: key)
            finishPreview(for: key, id: previewID)
            if shouldRestoreFocus { AppDelegate.shared.restoreMainWindowFocus() }
            syncStatusItems()
            completion?.finish(true)
            return
        }
        if currentPlaybackPolicy(for: key) == .stop {
            pendingScreenAssignments[displayID] = nil
            pendingAssignmentProposals[displayID] = nil
            commitAssignmentState(state, assignmentID: UUID(), for: key)
            finishPreview(for: key, id: previewID)
            if shouldRestoreFocus { AppDelegate.shared.restoreMainWindowFocus() }
            completion?.finish(true)
        } else {
            submitAssignment(state, to: displayID, key: key, reuseActive: true,
                             restoreFocus: shouldRestoreFocus, completion: completion)
            if shouldRestoreFocus { AppDelegate.shared.restoreMainWindowFocus() }
        }
        syncStatusItems()
    }

    private func submitAssignment(_ state: DisplayWallpaperState,
                                  to displayID: CGDirectDisplayID,
                                  key: DisplayKey,
                                  reuseActive: Bool,
                                  restoreFocus: Bool,
                                  completion: AssignmentCompletion? = nil) {
        let requestID = UUID()
        let proposal = PendingAssignmentProposal(id: requestID, key: key, state: state,
                                                 restoreFocus: restoreFocus, completion: completion)
        if previewSelections[key] == nil || previewSelections[key]?.wallpaper.id == state.wallpaper.id {
            beginPreview(state.wallpaper, runtime: state.runtime, for: key,
                         id: requestID, assignmentID: requestID)
        }
        cancelFailedAssignmentRecovery(for: key)
        pendingAssignmentProposals[displayID, default: []].append(proposal)
        apply(state, to: displayID, key: key, reuseActive: reuseActive,
              assignmentID: proposal.id, requestID: requestID) { [weak self] success in
            self?.completeAssignment(proposal, on: displayID, success: success)
        }
    }

    private func completeAssignment(_ proposal: PendingAssignmentProposal,
                                    on displayID: CGDirectDisplayID,
                                    success: Bool) {
        guard var proposals = pendingAssignmentProposals[displayID],
              let index = proposals.firstIndex(where: { $0.id == proposal.id }) else {
            proposal.completion?.finish(false)
            return
        }
        let wasLatest = proposals.last?.id == proposal.id
        proposals.remove(at: index)
        if proposals.isEmpty {
            pendingAssignmentProposals[displayID] = nil
        } else {
            pendingAssignmentProposals[displayID] = proposals
        }

        if proposal.restoreFocus {
            AppDelegate.shared.restoreMainWindowFocus()
        }

        if success {
            let committed = assignmentStateMergingCurrentRuntime(
                proposal.state, for: proposal.key)
            commitAssignmentState(committed, assignmentID: proposal.id, for: proposal.key)
            commit(committed, to: displayID, key: proposal.key)
            applyPlaybackPolicy(currentPlaybackPolicy(for: proposal.key),
                                for: proposal.key, force: true)
        } else if wasLatest && proposals.isEmpty {
            reconcileCurrentWallpaper(on: displayID, key: proposal.key)
            recoverCommittedAssignmentIfUncovered(
                on: displayID, key: proposal.key, failedProposalID: proposal.id)
            if displayStates[proposal.key] != nil {
                applyPlaybackPolicy(currentPlaybackPolicy(for: proposal.key),
                                    for: proposal.key, force: true)
            } else if renderer.currentWallpaper(onDisplay: displayID) != nil {
                renderer.stop(displayID: displayID)
            }
        }
        syncStatusItems()
        finishPreview(for: proposal.key, id: proposal.id)
        proposal.completion?.finish(success)
        if proposals.isEmpty, pendingSceneBackendChanges.remove(proposal.key) != nil {
            reapplySceneBackend(for: proposal.key)
        }
    }

    private func assignmentStateMergingCurrentRuntime(
        _ proposed: DisplayWallpaperState,
        for key: DisplayKey
    ) -> DisplayWallpaperState {
        var committed = proposed
        if let current = displayStates[key],
           current.wallpaper.id == committed.wallpaper.id {
            // Runtime controls may have changed while a same-wallpaper restart
            // was preparing. Never overwrite those newer edits with the
            // immutable snapshot captured when the request started.
            committed.runtime = current.runtime
        }
        committed.runtime = resolvedLayout(committed.runtime, for: committed.wallpaper)
        return committed
    }

    private func hasPendingAssignment(on displayID: CGDirectDisplayID,
                                      for key: DisplayKey) -> Bool {
        pendingAssignmentProposals[displayID]?.contains { $0.key == key } ?? false
    }

    private func commitAssignmentState(_ state: DisplayWallpaperState,
                                       assignmentID: UUID,
                                       for key: DisplayKey) {
        if let previous = displayStates[key], previous.wallpaper.id != state.wallpaper.id {
            cancelRuntimeSave(for: key)
            persistRuntime(previous.runtime, for: previous.wallpaper, on: key)
        }
        displayStates[key] = state
        cancelFailedAssignmentRecovery(for: key)
        committedAssignmentIDs[key] = assignmentID
        lastAppliedPlayback[key] = nil
        persistStates()
        onCommittedWallpaperChanged?(key)
    }

    private func ensureCommittedAssignmentID(for key: DisplayKey) -> UUID {
        if let assignmentID = committedAssignmentIDs[key] { return assignmentID }
        let assignmentID = UUID()
        committedAssignmentIDs[key] = assignmentID
        return assignmentID
    }

    private func discardPendingAssignment(for key: DisplayKey) {
        pendingSceneBackendChanges.remove(key)
        let displayIDs = Array(pendingAssignmentProposals.keys)
        for displayID in displayIDs {
            guard let proposals = pendingAssignmentProposals[displayID] else { continue }
            let removedIDs = Set(proposals.lazy.filter { $0.key == key }.map(\.id))
            guard !removedIDs.isEmpty else { continue }
            let remaining = proposals.filter { !removedIDs.contains($0.id) }
            pendingAssignmentProposals[displayID] = remaining.isEmpty ? nil : remaining
            if let pending = pendingScreenAssignments[displayID], removedIDs.contains(pending) {
                pendingScreenAssignments[displayID] = nil
            }
        }
    }

    func applyOnDisplay(_ w: WEWallpaper, displayID targetDisplayID: CGDirectDisplayID,
                        restoreFocus: Bool = true) {
        guard let key = DisplayRegistry.shared.key(forDisplay: targetDisplayID) else { return }
        assign(w, to: key, restoreFocus: restoreFocus)
    }

    func applyOnScreen(_ w: WEWallpaper, screen: Int, restoreFocus: Bool = false) {
        guard let key = DisplayRegistry.shared.key(forScreenIndex: screen) else { return }
        assign(w, to: key, restoreFocus: restoreFocus)
    }

    func applyToAllDisplays(_ w: WEWallpaper, restoreFocus: Bool = true) {
        guard w.isValid, w.kind != .unsupported else { return }
        for info in DisplayRegistry.shared.connected {
            assign(w, to: info.key, restoreFocus: restoreFocus)
        }
    }

    func applyToAllScreens() {
        guard let state = displayStates[selectedDisplayKey] else { return }
        applyToAllDisplays(state.wallpaper, restoreFocus: true)
    }

    func clear(_ key: DisplayKey) {
        previewSelections[key] = nil
        wallpaperChangeRequests.send(key)
        pendingPreparations[key] = nil
        preparationWorkers[key]?.cancel()
        discardPendingAssignment(for: key)
        if let state = displayStates[key] {
            cancelRuntimeSave(for: key)
            persistRuntime(state.runtime, for: state.wallpaper, on: key)
        }
        displayStates[key] = nil
        pendingSceneBackendChanges.remove(key)
        cancelFailedAssignmentRecovery(for: key)
        committedAssignmentIDs[key] = nil
        lastAppliedPlayback[key] = nil
        cancelPendingProperties(for: key)
        persistStates()
        if let index = DisplayRegistry.shared.screenIndex(for: key) {
            currentByScreen[index] = nil
        }
        if let displayID = DisplayRegistry.shared.displayID(for: key) {
            pendingScreenAssignments[displayID] = nil
            pendingAssignmentProposals[displayID] = nil
            renderer.stop(displayID: displayID)
        }
        onCommittedWallpaperChanged?(key)
        syncStatusItems()
    }

    func stopWallpaper() {
        clear(selectedDisplayKey)
    }

    func stopAllWallpapers() {
        let clearedKeys = Array(displayStates.keys)
        previewSelections.removeAll()
        for info in DisplayRegistry.shared.connected { wallpaperChangeRequests.send(info.key) }
        pendingPreparations.removeAll()
        preparationWorkers.values.forEach { $0.cancel() }
        for (key, state) in displayStates {
            cancelRuntimeSave(for: key)
            persistRuntime(state.runtime, for: state.wallpaper, on: key)
            cancelPendingProperties(for: key)
        }
        cancelAllFailedAssignmentRecoveries()
        renderer.stopAll()
        pendingScreenAssignments.removeAll()
        pendingAssignmentProposals.removeAll()
        pendingSceneBackendChanges.removeAll()
        committedAssignmentIDs.removeAll()
        displayStates.removeAll()
        lastAppliedPlayback.removeAll()
        currentByScreen.removeAll()
        stoppedByPlaybackPolicy.removeAll()
        persistStates()
        for key in clearedKeys { onCommittedWallpaperChanged?(key) }
        syncStatusItems()
    }

    func reloadReplacedWallpapers(_ replacements: [String: WEWallpaper]) {
        persistenceQueue.submit(key: "replacement:" + UUID().uuidString) {
            ScreenSaverManager.shared.refreshReplacedPictures(replacements)
        }
        var changed = false
        for (key, state) in displayStates {
            guard let updated = replacements[state.wallpaper.id], updated.presentationIsValid else { continue }
            changed = true
            displayStates[key]?.wallpaper = updated
            if let index = DisplayRegistry.shared.screenIndex(for: key) { currentByScreen[index] = updated }
            if let displayID = DisplayRegistry.shared.displayID(for: key), currentPlaybackPolicy(for: key) != .stop {
                if !hasPendingAssignment(on: displayID, for: key) { reapply(for: key) }
            } else {
                onCommittedWallpaperChanged?(key)
            }
        }
        for (displayID, proposals) in pendingAssignmentProposals {
            guard let last = proposals.last, let updated = replacements[last.state.wallpaper.id],
                  last.state.wallpaper.project.preview != updated.project.preview else { continue }
            var state = last.state
            state.wallpaper = updated
            submitAssignment(state, to: displayID, key: last.key, reuseActive: false, restoreFocus: false)
        }
        if changed { persistStates() }
    }

    func removeWallpapers(_ ids: Set<String>) {
        for (key, preview) in previewSelections where ids.contains(preview.wallpaper.id) {
            cancelPendingPreview(wallpaperID: preview.wallpaper.id, for: key)
        }
        for (key, state) in displayStates where ids.contains(state.wallpaper.id) {
            if let displayID = DisplayRegistry.shared.displayID(for: key),
               let latest = pendingAssignmentProposals[displayID]?.last, !ids.contains(latest.state.wallpaper.id) {
                cancelRuntimeSave(for: key)
                displayStates[key] = nil
                committedAssignmentIDs[key] = nil
                lastAppliedPlayback[key] = nil
                if let index = DisplayRegistry.shared.screenIndex(for: key) { currentByScreen[index] = nil }
                persistStates()
            } else {
                clear(key)
            }
        }
        for (displayID, proposals) in pendingAssignmentProposals {
            guard let last = proposals.last, ids.contains(last.state.wallpaper.id) else {
                pendingAssignmentProposals[displayID]?.removeAll { ids.contains($0.state.wallpaper.id) }
                continue
            }
            discardPendingAssignment(for: last.key)
            pendingScreenAssignments[displayID] = nil
            previewSelections[last.key] = nil
            if displayStates[last.key] != nil {
                reapply(for: last.key)
            } else {
                renderer.stop(displayID: displayID)
            }
        }
        refreshSelectedState()
    }

    // MARK: 渲染

    func restoreAllDisplays() {
        for info in DisplayRegistry.shared.connected {
            guard !hasPendingAssignment(on: info.displayID, for: info.key),
                  let state = displayStates[info.key],
                  currentPlaybackPolicy(for: info.key) != .stop else { continue }
            apply(state, to: info.displayID, key: info.key, reuseActive: false,
                  assignmentID: ensureCommittedAssignmentID(for: info.key))
        }
        applyPlaybackPolicies(
            AppDelegate.shared.globalSettingsViewModel.effectivePlaybackActions,
            force: true)
        syncStatusItems()
    }

    func reapply(for key: DisplayKey) {
        guard let state = displayStates[key],
              let displayID = DisplayRegistry.shared.displayID(for: key) else { return }
        cancelPendingProperties(for: key)
        if currentPlaybackPolicy(for: key) != .stop {
            // A user-triggered reapply is itself an assignment transaction. If
            // another request is in flight this queues deterministically behind
            // it and keeps UI/persistence aligned with the eventual renderer.
            submitAssignment(state, to: displayID, key: key, reuseActive: false,
                             restoreFocus: false)
        }
        applyPlaybackPolicy(currentPlaybackPolicy(for: key), for: key, force: true)
    }

    func reapplySceneBackend() {
        for display in DisplayRegistry.shared.connected {
            reapplySceneBackend(for: display.key)
        }
    }

    private func reapplySceneBackend(for key: DisplayKey) {
        guard let displayID = DisplayRegistry.shared.displayID(for: key),
              currentPlaybackPolicy(for: key) != .stop else { return }
        if hasPendingAssignment(on: displayID, for: key) {
            pendingSceneBackendChanges.insert(key)
            return
        }
        guard let state = displayStates[key], state.wallpaper.kind == .scene else { return }
        flushInteractiveChanges(for: key)
        apply(state, to: displayID, key: key, reuseActive: true,
              assignmentID: ensureCommittedAssignmentID(for: key))
    }

    func reapplyCurrent() {
        reapply(for: selectedDisplayKey)
    }

    private func apply(_ state: DisplayWallpaperState, to displayID: CGDirectDisplayID,
                       key: DisplayKey, reuseActive: Bool,
                       assignmentID: UUID,
                       requestID: UUID = UUID(),
                       onResult: ((Bool) -> Void)? = nil) {
        let options = makeRenderOptions(
            for: state.wallpaper, runtime: state.runtime, assignmentID: assignmentID,
            playbackAction: currentPlaybackPolicy(for: key))
        pendingScreenAssignments[displayID] = requestID
        let accepted = renderer.render(
            state.wallpaper,
            onDisplay: displayID,
            options: options,
            reuseActive: reuseActive
        ) { [weak self] success in
            guard let self else { return }
            if let onResult {
                if self.pendingScreenAssignments[displayID] == requestID {
                    self.pendingScreenAssignments[displayID] = nil
                }
                onResult(success)
                return
            }
            guard self.pendingScreenAssignments[displayID] == requestID else { return }
            self.pendingScreenAssignments[displayID] = nil
            if success {
                self.commit(state, to: displayID, key: key)
            }
        }
        if !accepted, pendingScreenAssignments[displayID] == requestID {
            pendingScreenAssignments[displayID] = nil
            onResult?(false)
        }
    }

    private func commit(_ state: DisplayWallpaperState, to displayID: CGDirectDisplayID,
                        key: DisplayKey) {
        if let index = DisplayRegistry.shared.screenIndex(for: key) {
            currentByScreen[index] = state.wallpaper
        }
        DesktopOverrideService.shared.scheduleCapture(
            forDisplay: displayID, wallpaper: state.wallpaper)
    }

    private func reconcileCurrentWallpaper(on displayID: CGDirectDisplayID,
                                           key: DisplayKey) {
        guard let index = DisplayRegistry.shared.screenIndex(for: key) else { return }
        currentByScreen[index] = renderer.currentWallpaper(onDisplay: displayID)
    }

    private func recoverCommittedAssignmentIfUncovered(
        on displayID: CGDirectDisplayID,
        key: DisplayKey,
        failedProposalID: UUID
    ) {
        cancelFailedAssignmentRecovery(for: key)
        guard currentPlaybackPolicy(for: key) != .stop,
              DisplayRegistry.shared.displayID(for: key) == displayID,
              displayStates[key] != nil,
              !hasPendingAssignment(on: displayID, for: key) else { return }
        let committedAssignmentID = ensureCommittedAssignmentID(for: key)
        if renderer.isRendering(onDisplay: displayID) { return }

        failedAssignmentRecoveries[key] = FailedAssignmentRecovery(
            proposalID: failedProposalID,
            committedAssignmentID: committedAssignmentID,
            displayID: displayID,
            waiterID: nil)
        let waiterID = renderer.whenCoverageOrWorkSettles(
            onDisplay: displayID
        ) { [weak self] in
            self?.finishFailedAssignmentRecovery(
                for: key, failedProposalID: failedProposalID,
                committedAssignmentID: committedAssignmentID, displayID: displayID)
        }
        guard var recovery = failedAssignmentRecoveries[key],
              recovery.proposalID == failedProposalID,
              recovery.committedAssignmentID == committedAssignmentID,
              recovery.displayID == displayID else {
            renderer.cancelCoverageOrWorkWaiter(waiterID, onDisplay: displayID)
            return
        }
        recovery.waiterID = waiterID
        failedAssignmentRecoveries[key] = recovery
    }

    private func finishFailedAssignmentRecovery(
        for key: DisplayKey,
        failedProposalID: UUID,
        committedAssignmentID: UUID,
        displayID: CGDirectDisplayID
    ) {
        guard let recovery = failedAssignmentRecoveries[key],
              recovery.proposalID == failedProposalID,
              recovery.committedAssignmentID == committedAssignmentID,
              recovery.displayID == displayID else { return }
        failedAssignmentRecoveries[key] = nil
        if renderer.isRendering(onDisplay: displayID) { return }
        guard currentPlaybackPolicy(for: key) != .stop,
              DisplayRegistry.shared.displayID(for: key) == displayID,
              committedAssignmentIDs[key] == committedAssignmentID,
              let state = displayStates[key],
              !hasPendingAssignment(on: displayID, for: key),
              !renderer.hasCoverageOrWork(onDisplay: displayID) else { return }
        // This fallback is deliberately non-transactional: a second failure
        // ends without registering another recovery waiter.
        apply(state, to: displayID, key: key, reuseActive: true,
              assignmentID: committedAssignmentID)
    }

    private func cancelFailedAssignmentRecovery(for key: DisplayKey) {
        guard let recovery = failedAssignmentRecoveries.removeValue(forKey: key),
              let waiterID = recovery.waiterID else { return }
        renderer.cancelCoverageOrWorkWaiter(waiterID, onDisplay: recovery.displayID)
    }

    private func cancelAllFailedAssignmentRecoveries() {
        for key in Array(failedAssignmentRecoveries.keys) {
            cancelFailedAssignmentRecovery(for: key)
        }
    }

    func diagnoseSceneColors(_ wallpaper: WEWallpaper) {
        guard wallpaper.kind == .scene else { return }
        Task { @MainActor in
            await refreshScriptStorage(for: wallpaper)
            guard let display = connectedDisplays.first(where: { renderer.currentWallpaper(onDisplay: $0.displayID)?.id == wallpaper.id })
                    ?? connectedDisplays.first(where: \.isMain) ?? connectedDisplays.first else { return }
            let runtime = loadRuntime(for: wallpaper)
            let options = makeRenderOptions(for: wallpaper, runtime: runtime, assignmentID: UUID(), playbackAction: .keepRunning)
            let bundle = Bundle.main
            guard let resources = bundle.resourceURL else { return }
            do {
                let properties = try JSONSerialization.data(withJSONObject: WallpaperPropertyEncoding.values(options.userProperties), options: [.sortedKeys])
                let snapshot = try JSONSerialization.data(withJSONObject: ["speed": runtime.speed,
                    "scriptStorage": WallpaperRenderSnapshot.storedScriptStorage(for: wallpaper)])
                var arguments = ["--fps", "30", "--display-id", String(display.displayID),
                                 "--render-scale", String(options.renderScale), "--msaa", String(options.msaaSamples),
                                 "--fill", options.fillMode.rawValue, "--position-x", String(options.position.x),
                                 "--position-y", String(options.position.y)]
                if options.loadFromMemory { arguments.append("--load-from-memory") }
                SceneColorDiagnosticWindow.show(SceneDiagnosticRequest(
                    package: wallpaper.resolvedEntryURL, assets: resources.appending(path: "assets"),
                    renderer: resources.appending(path: "Renderers/SceneWallpaper"),
                    frameworks: bundle.bundleURL.appending(path: "Contents/Frameworks"),
                    payload: resources.appending(path: "SceneDiagnostics"), properties: properties, runtime: snapshot,
                    arguments: arguments, metadata: ["version": bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
                        "build": bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
                        "commit": bundle.object(forInfoDictionaryKey: "MirageGitCommit") as? String ?? "",
                        "wallpaper_id": wallpaper.id, "original_fps": String(options.fps),
                        "original_spectrum": String(options.enableSpectrum)],
                    fastMath: ProcessInfo.processInfo.environment["MVK_CONFIG_FAST_MATH_ENABLED"] ?? "default",
                    metalFX: options.enableMetalFX))
            } catch {
                let alert = NSAlert()
                alert.messageText = L("场景颜色诊断")
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    private func makeRenderOptions(for w: WEWallpaper,
                                   runtime state: WallpaperRuntimeState,
                                   assignmentID: UUID,
                                   playbackAction: GSPlayback) -> RenderOptions {
        let settings = AppDelegate.shared.globalSettingsViewModel.settings
        let action = playbackAction
        var opts = RenderOptions()
        opts.assignmentID = assignmentID
        opts.fps = globalFps
        opts.enableSpectrum = enableSpectrum
        opts.muted = isMuted(state, action: action)
        opts.volume = state.volume * masterVolume
        opts.speed = state.speed
        opts.fillMode = state.fillMode
        opts.blurPortraitImages = state.blurPortraitImages
        opts.position = state.position
        opts.colorAdjustment = state.colorAdjustment
        opts.userProperties = Self.propertyValues(for: w, runtime: state)
        opts.developerModeEnabled = settings.isDeveloperModeEnabled
        let throttledFps = AppDelegate.shared.globalSettingsViewModel
            .throttledFps(base: globalFps)
        let paused = isPaused(state, action: action)
        opts.powerState = paused ? .pause
            : (throttledFps < globalFps ? .throttle : .run)
        opts.powerFps = throttledFps
        opts.loadFromMemory = (settings.wallpaperLoadSource ?? .disk) == .memory
        opts.enableHDRVideo = settings.shouldEnableHDRVideo
        opts.shareVideoPlayback = w.kind == .video && settings.shouldShareVideoPlayback
        if w.kind == .scene {
            opts.sceneBackend = AppDelegate.shared.globalSettingsViewModel.savedSettings.effectiveSceneBackend
        }
        opts.enableMetalFX = settings.shouldEnableMetalFX
        switch settings.textureResolution {
        case .highQuality: opts.renderScale = 1.0
        case .automatic: opts.renderScale = 0.75
        case .highPerformance: opts.renderScale = 0.5
        }
        switch settings.antiAliasing {
        case .none: opts.msaaSamples = 1
        case .msaa_x2: opts.msaaSamples = 2
        case .msaa_x4: opts.msaaSamples = 4
        case .msaa_x8: opts.msaaSamples = 8
        }
        return opts
    }

    // MARK: 拓扑变化

    @objc private func displayTopologyChanged(_ notification: Notification) {
        guard let change = DisplayRegistry.Change.from(notification) else { return }
        let connected = change.connected
        guard change.topologyChanged else {
            rebuildCurrentByScreen(connected)
            syncStatusItems()
            return
        }
        let connectedIDs = Set(connected.map(\.displayID))
        let connectedKeys = Set(connected.map(\.key))

        let staleRecoveryKeys = failedAssignmentRecoveries.compactMap { key, recovery in
            !connectedKeys.contains(key) ||
                DisplayRegistry.shared.displayID(for: key) != recovery.displayID ? key : nil
        }
        for key in staleRecoveryKeys {
            cancelFailedAssignmentRecovery(for: key)
        }

        renderer.stopDisplays(except: connectedIDs)
        pendingScreenAssignments = pendingScreenAssignments.filter { connectedIDs.contains($0.key) }
        pendingAssignmentProposals = pendingAssignmentProposals.filter {
            connectedIDs.contains($0.key)
        }
        lastAppliedPlayback = lastAppliedPlayback.filter { connectedKeys.contains($0.key) }
        pendingSceneBackendChanges.formIntersection(connectedKeys)

        if !connectedKeys.contains(selectedDisplayKey) {
            selectedDisplayKey = DisplayRegistry.shared.mainKey
                ?? connected.first?.key ?? selectedDisplayKey
        }

        let inherited = DisplayRegistry.shared.mainKey.flatMap { displayStates[$0] }
            ?? displayStates[selectedDisplayKey]
        var seeded = false
        for info in connected {
            if hasPendingAssignment(on: info.displayID, for: info.key) { continue }
            if displayStates[info.key] == nil, var inherited {
                if inherited.wallpaper.kind == .image || inherited.wallpaper.kind == .video {
                    let saved = storedRuntime(for: inherited.wallpaper, on: info.key)
                    inherited.runtime.followsDefaultFillMode = saved.followsDefaultFillMode
                    inherited.runtime.fillMode = saved.fillMode
                    inherited.runtime = resolvedLayout(inherited.runtime, for: inherited.wallpaper)
                }
                if currentPlaybackPolicy(for: info.key) == .stop {
                    displayStates[info.key] = inherited
                    committedAssignmentIDs[info.key] = UUID()
                    lastAppliedPlayback[info.key] = nil
                    seeded = true
                } else {
                    submitAssignment(inherited, to: info.displayID,
                                     key: info.key, reuseActive: true,
                                     restoreFocus: false)
                    continue
                }
            }
            guard let state = displayStates[info.key] else { continue }
            if currentPlaybackPolicy(for: info.key) != .stop {
                apply(state, to: info.displayID, key: info.key, reuseActive: true,
                      assignmentID: ensureCommittedAssignmentID(for: info.key))
            }
        }
        if seeded { persistStates() }

        rebuildCurrentByScreen(connected)

        DesktopOverrideService.shared.scheduleCaptureForAllScreens()
        updateExternalLockScreenHandoff()
        stoppedByPlaybackPolicy = stoppedByPlaybackPolicy.intersection(connectedKeys)
        applyPlaybackPolicies(
            AppDelegate.shared.globalSettingsViewModel.effectivePlaybackActions,
            force: true)
        syncStatusItems()
    }

    private func rebuildCurrentByScreen(_ connected: [DisplayInfo]) {
        var rebuilt: [Int: WEWallpaper] = [:]
        for info in connected {
            guard let wallpaper = renderer.currentWallpaper(onDisplay: info.displayID) else { continue }
            rebuilt[info.index] = wallpaper
        }
        currentByScreen = rebuilt
    }

    // MARK: 运行时状态持久化

    private static func runtimeKey(for w: WEWallpaper) -> String { "\(runtimeKeyPrefix)\(w.id)" }

    static func remapPersistedPaths(_ mappings: [String: String]) {
        guard !mappings.isEmpty else { return }
        let remapper = WallpaperPathRemapper(mappings)
        let defaults = UserDefaults.standard
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()

        func remapRuntime(_ value: WallpaperRuntimeState) -> WallpaperRuntimeState {
            var result = value
            for (key, property) in result.propertyOverrides {
                guard case .string(let path) = property else { continue }
                let remapped = remapper.path(path)
                if remapped != path { result.propertyOverrides[key] = .string(remapped) }
            }
            return result
        }

        func remapWallpaper(_ value: WEWallpaper) -> WEWallpaper {
            var result = value
            result.wallpaperDirectory = remapper.url(result.wallpaperDirectory)
            result.renderDirectory = remapper.url(result.renderDirectory)
            result.assetOverlayDirectories = result.assetOverlayDirectories.map(remapper.url)
            return result
        }

        if let data = defaults.data(forKey: assignmentsDefaultsKey),
           var states = try? decoder.decode([String: DisplayWallpaperState].self, from: data) {
            for key in states.keys {
                guard var state = states[key] else { continue }
                state.wallpaper = remapWallpaper(state.wallpaper)
                state.runtime = remapRuntime(state.runtime)
                states[key] = state
            }
            if let remapped = try? encoder.encode(states) {
                defaults.set(remapped, forKey: assignmentsDefaultsKey)
            }
        }

        if let data = defaults.data(forKey: legacyWallpaperDefaultsKey),
           let wallpaper = try? decoder.decode(WEWallpaper.self, from: data),
           let remapped = try? encoder.encode(remapWallpaper(wallpaper)) {
            defaults.set(remapped, forKey: legacyWallpaperDefaultsKey)
        }

        let keys = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(runtimeKeyPrefix) }
        for key in keys {
            let id = String(key.dropFirst(runtimeKeyPrefix.count))
            let remappedID = remapper.path(id)
            guard let data = defaults.data(forKey: key),
                  let runtime = try? decoder.decode(WallpaperRuntimeState.self, from: data),
                  let remappedData = try? encoder.encode(remapRuntime(runtime)) else { continue }
            let remappedKey = runtimeKeyPrefix + remappedID
            defaults.set(remappedData, forKey: remappedKey)
            if remappedKey != key { defaults.removeObject(forKey: key) }
        }

        if let trusted = defaults.stringArray(forKey: "TrustedWallpapers") {
            let remapped = trusted.map(remapper.path).map {
                URL(fileURLWithPath: $0).standardizedFileURL.path
            }
            defaults.set(Array(Set(remapped)).sorted(), forKey: "TrustedWallpapers")
        }
    }

    private static func repairRuntimesZeroedByLegacyPause() -> Bool {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: sessionPauseRepairDefaultsKey) else { return false }
        defaults.set(true, forKey: sessionPauseRepairDefaultsKey)
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix(runtimeKeyPrefix) {
            guard let data = defaults.data(forKey: key),
                  var saved = try? decoder.decode(WallpaperRuntimeState.self, from: data)
            else { continue }
            var changed = false
            if saved.speed == 0 {
                saved.speed = 1
                changed = true
            }
            if saved.volume == 0 {
                saved.volume = 1
                changed = true
            }
            guard changed, let repaired = try? encoder.encode(saved) else { continue }
            defaults.set(repaired, forKey: key)
        }
        return true
    }

    private func storedRuntime(for wallpaper: WEWallpaper, on key: DisplayKey) -> WallpaperRuntimeState {
        var state = savedRuntimeSnapshots[wallpaper.id] ??
            (persistsChanges ? Self.loadPersistedRuntime(for: wallpaper) : WallpaperRuntimeState())
        state.restoreFillMode(for: key)
        return state
    }

    func loadRuntime(for w: WEWallpaper) -> WallpaperRuntimeState {
        if let current = displayStates[selectedDisplayKey], current.wallpaper.id == w.id {
            return current.runtime
        }
        var state = storedRuntime(for: w, on: selectedDisplayKey)
        state.position = positionsByDisplay[selectedDisplayKey.rawValue]?[w.id] ?? .center
        state.colorAdjustment = colorsByDisplay[selectedDisplayKey.rawValue]?[w.id] ?? state.colorAdjustment
        return resolvedLayout(state, for: w)
    }

    private static func loadPersistedRuntime(for w: WEWallpaper) -> WallpaperRuntimeState {
        if let data = UserDefaults.standard.data(forKey: runtimeKey(for: w)),
           let saved = try? JSONDecoder().decode(WallpaperRuntimeState.self, from: data) {
            let normalized = normalizedRuntime(saved, for: w)
            if normalized != saved, let migrated = try? JSONEncoder().encode(normalized) {
                UserDefaults.standard.set(migrated, forKey: runtimeKey(for: w))
            }
            return normalized
        }
        return WallpaperRuntimeState()
    }

    func saveRuntime() {
        if var state = displayStates[selectedDisplayKey] {
            let normalized = Self.normalizedRuntime(state.runtime, for: state.wallpaper)
            if normalized != state.runtime {
                state.runtime = normalized
                displayStates[selectedDisplayKey] = state
            }
        }
        for (key, state) in displayStates {
            cancelRuntimeSave(for: key)
            persistRuntime(state.runtime, for: state.wallpaper, on: key)
        }
        persistStates()
    }

    func flushPendingSaves() {
        persistenceQueue.flush()
    }

    private func persistRuntime(_ state: WallpaperRuntimeState, for wallpaper: WEWallpaper,
                                on key: DisplayKey) {
        guard persistsChanges, wallpaper.presentationIsValid else { return }
        let normalized = Self.normalizedRuntime(state, for: wallpaper)
        positionsByDisplay[key.rawValue, default: [:]][wallpaper.id] = normalized.position
        colorsByDisplay[key.rawValue, default: [:]][wallpaper.id] = normalized.colorAdjustment
        let storedColors = colorsByDisplay
        persistenceQueue.submit(key: "colors") {
            if let data = try? JSONEncoder().encode(storedColors) {
                UserDefaults.standard.set(data, forKey: Self.colorDefaultsKey)
            }
        }
        let storedPositions = positionsByDisplay
        persistenceQueue.submit(key: "positions") {
            if let data = try? JSONEncoder().encode(storedPositions) {
                UserDefaults.standard.set(data, forKey: Self.positionDefaultsKey)
            }
        }
        var shared = normalized
        shared.position = .center
        if wallpaper.kind == .image || wallpaper.kind == .video {
            let previous = savedRuntimeSnapshots[wallpaper.id] ?? Self.loadPersistedRuntime(for: wallpaper)
            shared.storeFillMode(for: key, merging: previous)
        }
        savedRuntimeSnapshots[wallpaper.id] = shared
        let properties = Self.propertyValues(for: wallpaper, runtime: normalized)
        let context = ScreenSaverManager.ConfigurationContext(
            wallpaperID: wallpaper.id, runtime: normalized,
            fps: Int(AppDelegate.shared.globalSettingsViewModel.settings.fps), sourceDisplay: key)
        persistenceQueue.submit(key: "runtime:" + wallpaper.id) {
            guard let data = try? JSONEncoder().encode(shared) else { return }
            UserDefaults.standard.set(data, forKey: Self.runtimeKey(for: wallpaper))
            ScreenSaverManager.shared.updateRuntimeIfConfigured(
                wallpaper: wallpaper, runtime: normalized, properties: properties, context: context)
        }
        if let displayID = DisplayRegistry.shared.displayID(for: key) {
            MainActor.assumeIsolated {
                if let snapshot = context.runtimeByDisplay[key.rawValue] {
                    DynamicLockScreenManager.shared.updateRuntime(snapshot, wallpaper: wallpaper,
                        displayKey: key.rawValue, displayID: displayID)
                }
            }
        }
    }

    private func scheduleRuntimeSave(for key: DisplayKey) {
        guard persistsChanges else { return }
        runtimeSaveWorkItems[key]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.runtimeSaveWorkItems[key] = nil
            guard let state = self.displayStates[key] else { return }
            self.persistRuntime(state.runtime, for: state.wallpaper, on: key)
        }
        runtimeSaveWorkItems[key] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func cancelRuntimeSave(for key: DisplayKey) {
        runtimeSaveWorkItems[key]?.cancel()
        runtimeSaveWorkItems[key] = nil
    }

    private func persistStates() {
        guard persistsChanges else { return }
        statesSaveWorkItem?.cancel()
        statesSaveWorkItem = nil
        writeStates()
    }

    private func scheduleStatesSave() {
        guard persistsChanges else { return }
        statesSaveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.statesSaveWorkItem = nil
            self.writeStates()
        }
        statesSaveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func writeStates() {
        let raw = Dictionary(uniqueKeysWithValues: displayStates.map { ($0.key.rawValue, $0.value) })
        let mainState = DisplayRegistry.shared.mainKey.flatMap { displayStates[$0] }
        persistenceQueue.submit(key: "assignments") {
            if let data = try? JSONEncoder().encode(raw) {
                UserDefaults.standard.set(data, forKey: Self.assignmentsDefaultsKey)
            }
            if let mainState, let data = try? JSONEncoder().encode(mainState.wallpaper) {
                UserDefaults.standard.set(data, forKey: Self.legacyWallpaperDefaultsKey)
            } else if mainState == nil {
                UserDefaults.standard.removeObject(forKey: Self.legacyWallpaperDefaultsKey)
            }
        }
    }

    private static func loadPersistedStates() -> [DisplayKey: DisplayWallpaperState] {
        guard let data = UserDefaults.standard.data(forKey: assignmentsDefaultsKey),
              let raw = try? JSONDecoder().decode([String: DisplayWallpaperState].self, from: data)
        else { return [:] }
        var result: [DisplayKey: DisplayWallpaperState] = [:]
        for (rawKey, stored) in raw {
            guard FileManager.default.fileExists(
                atPath: stored.wallpaper.wallpaperDirectory.path) else { continue }
            let refreshed = WEWallpaper.load(from: stored.wallpaper.wallpaperDirectory)
            guard refreshed.isValid, refreshed.kind != .unsupported else { continue }
            result[DisplayKey(rawValue: rawKey)] = DisplayWallpaperState(
                wallpaper: refreshed,
                runtime: normalizedRuntime(stored.runtime, for: refreshed))
        }
        return result
    }

    private static func loadLegacyState() -> DisplayWallpaperState? {
        guard let data = UserDefaults.standard.data(forKey: legacyWallpaperDefaultsKey),
              let stored = try? JSONDecoder().decode(WEWallpaper.self, from: data),
              FileManager.default.fileExists(atPath: stored.wallpaperDirectory.path)
        else { return nil }
        let refreshed = WEWallpaper.load(from: stored.wallpaperDirectory)
        guard refreshed.isValid, refreshed.kind != .unsupported else { return nil }
        return DisplayWallpaperState(wallpaper: refreshed,
                                     runtime: loadPersistedRuntime(for: refreshed))
    }

    // MARK: 属性合并

    func effectiveProperties(for w: WEWallpaper) -> [String: WEProjectProperty] {
        effectiveProperties(for: w, runtime: runtime(for: selectedDisplayKey))
    }

    func effectiveProperties(for w: WEWallpaper,
                             runtime runtimeState: WallpaperRuntimeState) -> [String: WEProjectProperty] {
        Self.resolveProperties(Self.propertyValues(for: w, runtime: runtimeState), for: w)
    }

    private static func propertyValues(for wallpaper: WEWallpaper,
                                       runtime: WallpaperRuntimeState) -> [String: WEProjectProperty] {
        var result = wallpaper.project.general?.properties?.items ?? [:]
        for (key, override) in runtime.propertyOverrides {
            if var property = result[key] {
                property.value = property.normalizedComboValue(override)
                result[key] = property
            }
        }
        return result
    }

    private final class ResolvedProperties {
        let wallpaper: WEWallpaper
        let input: [String: WEProjectProperty]
        let result: [String: WEProjectProperty]

        init(wallpaper: WEWallpaper, input: [String: WEProjectProperty], result: [String: WEProjectProperty]) {
            self.wallpaper = wallpaper
            self.input = input
            self.result = result
        }
    }

    private static let propertyResolutionCache: NSCache<NSString, ResolvedProperties> = {
        let cache = NSCache<NSString, ResolvedProperties>()
        cache.countLimit = 32
        return cache
    }()

    static func invalidatePropertyResolutionCache() {
        propertyResolutionCache.removeAllObjects()
    }

    static func resolveProperties(_ input: [String: WEProjectProperty],
                                   for w: WEWallpaper) -> [String: WEProjectProperty] {
        let cacheKey = w.id as NSString
        if let cached = propertyResolutionCache.object(forKey: cacheKey),
           cached.wallpaper == w, cached.wallpaper.renderDirectory == w.renderDirectory,
           cached.wallpaper.assetOverlayDirectories == w.assetOverlayDirectories,
           cached.input == input {
            return cached.result
        }
        var result = input
        for (key, var property) in result where property.propertyType == .usershortcut {
            property.mirageShortcutIcon = UserTextureCache.shared.shortcutIconPath(
                for: property.value.stringValue)
            result[key] = property
        }
        if !w.assetOverlayDirectories.isEmpty {
            let baseProperties = loadBaseProperties(for: w)
            let presetKeys = Set(w.project.preset?.keys.map { $0 } ?? [])
            for (key, var property) in result where property.propertyType == .file ||
                property.propertyType == .scenetexture || property.propertyType == .directory {
                let path = property.value.stringValue
                guard !path.isEmpty else { continue }
                if isWindowsAbsolutePath(path) || ((path as NSString).isAbsolutePath &&
                    !FileManager.default.fileExists(atPath: path)) {
                    if presetKeys.contains(key), let fallback = baseProperties[key]?.value {
                        property.value = fallback
                        result[key] = property
                    }
                } else if !(path as NSString).isAbsolutePath,
                          let resolved = resolvedPresetAsset(path, in: w.assetOverlayDirectories) {
                    property.value = .string(resolved.path)
                    result[key] = property
                } else if !(path as NSString).isAbsolutePath,
                          presetKeys.contains(key), path.hasPrefix("files/"),
                          let fallback = baseProperties[key]?.value {
                    property.value = fallback
                    result[key] = property
                }
            }
        }
        propertyResolutionCache.setObject(ResolvedProperties(wallpaper: w, input: input, result: result),
                                          forKey: cacheKey)
        return result
    }

    private static func normalizedRuntime(_ source: WallpaperRuntimeState,
                                          for wallpaper: WEWallpaper) -> WallpaperRuntimeState {
        var result = source
        result.colorAdjustment = source.colorAdjustment.normalized
        let properties = wallpaper.project.general?.properties?.items ?? [:]
        for (key, value) in result.propertyOverrides {
            guard let property = properties[key] else { continue }
            result.propertyOverrides[key] = property.normalizedComboValue(value)
        }
        return result
    }

    private static func loadBaseProperties(for wallpaper: WEWallpaper) -> [String: WEProjectProperty] {
        let url = wallpaper.renderDirectory.appending(path: "project.json")
        guard let data = try? Data(contentsOf: url),
              let project = try? JSONDecoder().decode(WEProject.self, from: data) else { return [:] }
        return project.general?.properties?.items ?? [:]
    }

    private static func isWindowsAbsolutePath(_ path: String) -> Bool {
        path.range(of: "^[A-Za-z]:[\\\\/]", options: .regularExpression) != nil
    }

    private static func resolvedPresetAsset(_ relativePath: String, in directories: [URL]) -> URL? {
        for directory in directories {
            let root = directory.standardizedFileURL.resolvingSymlinksInPath()
            let candidate = root.appending(path: relativePath).standardizedFileURL.resolvingSymlinksInPath()
            let isInside = candidate.path == root.path || candidate.path.hasPrefix(root.path + "/")
            if isInside, FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    // MARK: 属性实时下发

    func setProperty(key: String, value: WEPropertyValue) {
        setProperty(key: key, value: value, for: selectedDisplayKey)
    }

    func setProperty(key propertyKey: String, value: WEPropertyValue, for displayKey: DisplayKey) {
        guard let state = displayStates[displayKey],
              var prop = state.wallpaper.project.general?.properties?.items[propertyKey] else { return }
        let normalizedValue = prop.normalizedComboValue(value)
        guard (state.runtime.propertyOverrides[propertyKey] ?? prop.value) != normalizedValue else { return }
        prop.value = normalizedValue
        if prop.propertyType == .usershortcut {
            prop.mirageShortcutIcon = UserTextureCache.shared.shortcutIconPath(
                for: normalizedValue.stringValue)
        }
        if displayKey == selectedDisplayKey, previewWallpaper.id == state.wallpaper.id {
            propertyModel.setOverride(normalizedValue, for: propertyKey)
        }
        mutateRuntime(for: displayKey) { $0.propertyOverrides[propertyKey] = normalizedValue }

        switch state.wallpaper.kind {
        case .web, .scene:
            pendingPropertyCommands[displayKey, default: [:]][propertyKey] = prop
            let wallpaperID = state.wallpaper.id
            propertyCommands.submit(key: displayKey) { [weak self] in
                guard let self else { return }
                let commands = self.pendingPropertyCommands.removeValue(forKey: displayKey) ?? [:]
                guard let displayID = DisplayRegistry.shared.displayID(for: displayKey) else { return }
                var assignmentIDs: Set<UUID> = []
                if self.displayStates[displayKey]?.wallpaper.id == wallpaperID {
                    assignmentIDs.insert(self.ensureCommittedAssignmentID(for: displayKey))
                }
                for proposal in self.pendingAssignmentProposals[displayID] ?? []
                where proposal.key == displayKey && proposal.state.wallpaper.id == wallpaperID {
                    assignmentIDs.insert(proposal.id)
                }
                for (key, property) in commands {
                    for assignmentID in assignmentIDs {
                        self.renderer.setProperty(
                            key: key, property: property, onDisplay: displayID,
                            assignmentID: assignmentID)
                    }
                }
            }
        case .video, .image, .unsupported:
            break
        }
    }

    private func cancelPendingProperties(for key: DisplayKey) {
        playbackCommands.cancel(key: key)
        positionCommands.cancel(key: key)
        colorCommands.cancel(key: key)
        positionCaptureWorkItems.removeValue(forKey: key)?.cancel()
        propertyCommands.cancel(key: key)
        pendingPropertyCommands[key] = nil
    }

    private func resolvedLayout(_ runtime: WallpaperRuntimeState, for wallpaper: WEWallpaper) -> WallpaperRuntimeState {
        var result = runtime
        result.resolveLayout(for: wallpaper.kind, defaultMode: defaultFillMode, blur: blurPortraitImages)
        return result
    }

    func updateLayoutSettings(_ settings: GlobalSettings) {
        defaultFillMode = settings.effectiveDefaultFillMode
        blurPortraitImages = settings.shouldBlurPortraitImages
        for (key, state) in displayStates {
            let updated = resolvedLayout(state.runtime, for: state.wallpaper)
            guard updated != state.runtime else { continue }
            mutateRuntime(for: key) { $0 = updated }
            sendLayout(updated, for: key, wallpaperID: state.wallpaper.id)
        }
        for (displayID, proposals) in pendingAssignmentProposals {
            for proposal in proposals where proposal.state.wallpaper.id != displayStates[proposal.key]?.wallpaper.id {
                let runtime = resolvedLayout(proposal.state.runtime, for: proposal.state.wallpaper)
                guard proposal.state.wallpaper.kind == .image || proposal.state.wallpaper.kind == .video else { continue }
                renderer.setFillMode(runtime.fillMode, onDisplay: displayID, assignmentID: proposal.id,
                                     blurPortraitImages: runtime.blurPortraitImages)
            }
        }
    }

    func setFillMode(_ mode: FillMode?) {
        setFillMode(mode, for: selectedDisplayKey)
    }

    func setFillMode(_ mode: FillMode?, for key: DisplayKey) {
        guard let state = displayStates[key] else { return }
        var runtime = state.runtime
        runtime.followsDefaultFillMode = mode == nil
        runtime.fillMode = mode ?? defaultFillMode
        mutateRuntime(for: key) { $0 = runtime }
        sendLayout(runtime, for: key, wallpaperID: state.wallpaper.id)
    }

    private func sendLayout(_ runtime: WallpaperRuntimeState, for key: DisplayKey, wallpaperID: String) {
        guard let displayID = DisplayRegistry.shared.displayID(for: key) else { return }
        var assignmentIDs: Set<UUID> = [ensureCommittedAssignmentID(for: key)]
        for proposal in pendingAssignmentProposals[displayID] ?? []
        where proposal.key == key && proposal.state.wallpaper.id == wallpaperID {
            assignmentIDs.insert(proposal.id)
        }
        for assignmentID in assignmentIDs {
            renderer.setFillMode(runtime.fillMode, onDisplay: displayID, assignmentID: assignmentID,
                                 blurPortraitImages: runtime.blurPortraitImages)
        }
        schedulePositionCapture(for: key, wallpaperID: wallpaperID)
    }

    var positionAvailability: WallpaperPositionAvailability {
        _ = positionAvailabilityGeneration
        guard let displayID = selectedDisplay?.displayID else { return .init() }
        return renderer.positionAvailability(onDisplay: displayID, wallpaperID: currentWallpaper.id)
    }

    func positions(for wallpaperID: String) -> [String: WallpaperPosition] {
        var result = positionsByDisplay.compactMapValues { $0[wallpaperID] }
        for (key, state) in displayStates where state.wallpaper.id == wallpaperID {
            result[key.rawValue] = state.runtime.position
        }
        return result
    }

    func setColorAdjustment(_ adjustment: WallpaperColorAdjustment, for key: DisplayKey) {
        guard let state = displayStates[key], state.runtime.colorAdjustment != adjustment.normalized else { return }
        let wallpaperID = state.wallpaper.id
        mutateRuntime(for: key) { $0.colorAdjustment = adjustment.normalized }
        colorCommands.submit(key: key) { [weak self] in
            guard let self, let current = self.displayStates[key], current.wallpaper.id == wallpaperID,
                  let displayID = DisplayRegistry.shared.displayID(for: key) else { return }
            var assignments: Set<UUID> = [self.ensureCommittedAssignmentID(for: key)]
            for proposal in self.pendingAssignmentProposals[displayID] ?? []
            where proposal.key == key && proposal.state.wallpaper.id == wallpaperID { assignments.insert(proposal.id) }
            for assignmentID in assignments {
                self.renderer.setColorAdjustment(current.runtime.colorAdjustment, onDisplay: displayID, assignmentID: assignmentID)
            }
        }
        schedulePositionCapture(for: key, wallpaperID: wallpaperID)
    }

    func setPosition(_ position: WallpaperPosition) {
        setPosition(position, for: selectedDisplayKey)
    }

    func setPosition(_ position: WallpaperPosition, for key: DisplayKey) {
        guard let state = displayStates[key], state.runtime.position != position else { return }
        let wallpaperID = state.wallpaper.id
        mutateRuntime(for: key) { $0.position = position }
        positionCommands.submit(key: key) { [weak self] in
            guard let self else { return }
            guard let current = self.displayStates[key], current.wallpaper.id == wallpaperID,
                  let displayID = DisplayRegistry.shared.displayID(for: key) else { return }
            var assignments: Set<UUID> = [self.ensureCommittedAssignmentID(for: key)]
            for proposal in self.pendingAssignmentProposals[displayID] ?? []
            where proposal.key == key && proposal.state.wallpaper.id == wallpaperID {
                assignments.insert(proposal.id)
            }
            for assignmentID in assignments {
                self.renderer.setPosition(current.runtime.position, onDisplay: displayID,
                                          assignmentID: assignmentID)
            }
        }
        schedulePositionCapture(for: key, wallpaperID: wallpaperID)
    }

    private func schedulePositionCapture(for key: DisplayKey, wallpaperID: String) {
        positionCaptureWorkItems[key]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.positionCaptureWorkItems[key] = nil
            guard let state = self.displayStates[key], state.wallpaper.id == wallpaperID,
                  let displayID = DisplayRegistry.shared.displayID(for: key) else { return }
            DesktopOverrideService.shared.scheduleCapture(forDisplay: displayID,
                                                          wallpaper: state.wallpaper)
        }
        positionCaptureWorkItems[key] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    func resetProperties() {
        let key = selectedDisplayKey
        guard var state = displayStates[key] else { return }
        state.runtime = resolvedLayout(WallpaperRuntimeState(), for: state.wallpaper)
        scriptStorageSnapshots[key] = (state.wallpaper.id, [:])
        resetStorageAssignments[key] = committedAssignmentIDs[key]
        displayStates[key] = state
        lastAppliedPlayback[key] = nil
        persistStates()
        cancelRuntimeSave(for: key)
        persistRuntime(state.runtime, for: state.wallpaper, on: key)
        if state.wallpaper.kind == .scene {
            if let displayID = DisplayRegistry.shared.displayID(for: key) {
                renderer.resetScriptStorage(onDisplay: displayID)
            }
            clearSceneScriptStorage(for: state.wallpaper)
        }
        reapply(for: key)
        syncStatusItems()
    }

    private func clearSceneScriptStorage(for wallpaper: WEWallpaper) {
        let sceneID = wallpaper.resolvedEntryURL.deletingLastPathComponent().lastPathComponent
        guard !sceneID.isEmpty else { return }
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Mirage/SceneStorage")
            .appending(path: "\(sceneID).json")
        try? FileManager.default.removeItem(at: file)
    }

    // MARK: 播放控制

    private func mutateRuntime(for key: DisplayKey,
                               _ transform: (inout WallpaperRuntimeState) -> Void) {
        guard var state = displayStates[key] else { return }
        let previous = state.runtime
        transform(&state.runtime)
        guard state.runtime != previous else { return }
        displayStates[key] = state
        scheduleStatesSave()
        scheduleRuntimeSave(for: key)
    }

    func setVolume(_ value: Float, for key: DisplayKey) {
        guard let state = displayStates[key], state.runtime.volume != value else { return }
        mutateRuntime(for: key) { $0.volume = value }
        schedulePlaybackPolicyApplication(for: key)
        syncStatusItems()
    }

    func setSpeed(_ value: Float, for key: DisplayKey) {
        guard let state = displayStates[key], state.runtime.speed != value else { return }
        mutateRuntime(for: key) { $0.speed = value }
        schedulePlaybackPolicyApplication(for: key)
        syncStatusItems()
    }

    func muteAll() {
        guard !sessionMuted else { return }
        sessionMuted = true
        applyPlaybackPolicies(
            AppDelegate.shared.globalSettingsViewModel.effectivePlaybackActions,
            force: true)
        syncStatusItems()
    }

    func unmuteAll() {
        guard sessionMuted else { return }
        sessionMuted = false
        applyPlaybackPolicies(
            AppDelegate.shared.globalSettingsViewModel.effectivePlaybackActions,
            force: true)
        syncStatusItems()
    }

    func pauseAll() {
        guard !sessionPaused else { return }
        sessionPaused = true
        applyPlaybackPolicies(
            AppDelegate.shared.globalSettingsViewModel.effectivePlaybackActions,
            force: true)
        syncStatusItems()
    }

    func resumeAll() {
        guard sessionPaused else { return }
        sessionPaused = false
        applyPlaybackPolicies(
            AppDelegate.shared.globalSettingsViewModel.effectivePlaybackActions,
            force: true)
        syncStatusItems()
    }

    func setDynamicLockScreenPaused(_ paused: Bool) {
        guard dynamicLockScreenPaused != paused else { return }
        dynamicLockScreenPaused = paused
        applyPlaybackPolicies(
            AppDelegate.shared.globalSettingsViewModel.effectivePlaybackActions,
            force: true)
    }

    @MainActor
    func prepareForExternalLockScreen() async -> Bool {
        guard !externalLockScreenSuspended, !dynamicLockScreenPaused else { return false }
        let request = UUID()
        externalLockPreparation = request
        await refreshScriptStorage(timeout: 0.35)
        guard externalLockPreparation == request else { return false }
        externalLockPreparation = nil
        saveRuntime()
        flushPendingSaves()
        ScreenSaverManager.shared.flushConfigurationUpdates()
        DynamicLockScreenManager.shared.flushConfigurationUpdates()
        pauseForExternalLockScreen()
        return true
    }

    func pauseForExternalLockScreen() {
        guard !dynamicLockScreenPaused else { return }
        dynamicLockScreenPaused = true
        UserDefaults.standard.set(true, forKey: "Mirage.DynamicLockScreen.Locked")
        UserDefaults.standard.synchronize()
        applyPlaybackPolicies(
            AppDelegate.shared.globalSettingsViewModel.effectivePlaybackActions,
            force: true)
    }

    func suspendForExternalLockScreen() {
        guard !externalLockScreenSuspended else { return }
        externalLockScreenSuspended = true
        previewSelections.removeAll()
        refreshPreviewState()
        for info in DisplayRegistry.shared.connected { wallpaperChangeRequests.send(info.key) }
        pendingPreparations.removeAll()
        preparationWorkers.values.forEach { $0.cancel() }
        pendingScreenAssignments.removeAll()
        pendingAssignmentProposals.removeAll()
        pendingSceneBackendChanges.removeAll()
        cancelAllFailedAssignmentRecoveries()
        lastAppliedPlayback.removeAll()
        UserDefaults.standard.set(true, forKey: "Mirage.DynamicLockScreen.Locked")
        UserDefaults.standard.synchronize()
        renderer.suspendAllAndWait()
        currentByScreen.removeAll()
    }

    func resumeAfterExternalLockScreen(onSettled: (() -> Void)? = nil) {
        externalLockPreparation = nil
        if dynamicLockScreenPaused && !externalLockScreenSuspended {
            dynamicLockScreenPaused = false
            UserDefaults.standard.set(false, forKey: "Mirage.DynamicLockScreen.Locked")
            UserDefaults.standard.synchronize()
            DisplayRegistry.shared.invalidate()
            for info in DisplayRegistry.shared.connected {
                guard renderer.currentWallpaper(onDisplay: info.displayID) == nil,
                      !hasPendingAssignment(on: info.displayID, for: info.key),
                      let state = displayStates[info.key],
                      currentPlaybackPolicy(for: info.key) != .stop else { continue }
                apply(state, to: info.displayID, key: info.key, reuseActive: true,
                      assignmentID: ensureCommittedAssignmentID(for: info.key))
            }
            applyPlaybackPolicies(
                AppDelegate.shared.globalSettingsViewModel.effectivePlaybackActions,
                force: true)
            syncStatusItems()
            if let onSettled { onSettled() }
            return
        }
        guard externalLockScreenSuspended, renderer.resumeAfterSuspension() else {
            if externalLockHandoff == nil { onSettled?() }
            return
        }
        externalLockScreenSuspended = false
        UserDefaults.standard.set(false, forKey: "Mirage.DynamicLockScreen.Locked")
        UserDefaults.standard.synchronize()
        if let onSettled {
            let id = UUID()
            let deadline = DispatchWorkItem { [weak self] in
                guard let self, self.externalLockHandoff?.id == id else { return }
                NSLog("[MirageLock] desktop handoff timed out")
                self.finishExternalLockScreenHandoff()
            }
            externalLockHandoff = (id, onSettled, deadline)
            DispatchQueue.main.asyncAfter(deadline: .now() + MirageLockBridge.desktopHandoffTimeout, execute: deadline)
        }
        DisplayRegistry.shared.invalidate()
        restoreAllDisplays()
        updateExternalLockScreenHandoff()
    }

    private func updateExternalLockScreenHandoff() {
        guard let id = externalLockHandoff?.id else { return }
        let connected = DisplayRegistry.shared.connected
        guard !connected.isEmpty else { return }
        let waiting = Set(connected.compactMap { info -> CGDirectDisplayID? in
            let displayID = info.displayID
            guard currentPlaybackPolicy(for: info.key) != .stop,
                  renderer.currentWallpaper(onDisplay: displayID) == nil,
                  renderer.hasCoverageOrWork(onDisplay: displayID) else { return nil }
            return displayID
        })
        for displayID in Set(externalLockHandoffWaiters.keys).subtracting(waiting) {
            if let waiter = externalLockHandoffWaiters.removeValue(forKey: displayID) {
                renderer.cancelCoverageOrWorkWaiter(waiter, onDisplay: displayID)
            }
        }
        guard !waiting.isEmpty else {
            finishExternalLockScreenHandoff()
            return
        }
        for displayID in waiting where externalLockHandoffWaiters[displayID] == nil {
            externalLockHandoffWaiters[displayID] = renderer.whenCoverageOrWorkSettles(onDisplay: displayID) { [weak self] in
                guard let self, self.externalLockHandoff?.id == id else { return }
                self.externalLockHandoffWaiters[displayID] = nil
                self.updateExternalLockScreenHandoff()
            }
        }
    }

    func cancelExternalLockScreenHandoff() {
        externalLockHandoff?.deadline.cancel()
        externalLockHandoff = nil
        for (displayID, waiter) in externalLockHandoffWaiters {
            renderer.cancelCoverageOrWorkWaiter(waiter, onDisplay: displayID)
        }
        externalLockHandoffWaiters.removeAll()
    }

    private func finishExternalLockScreenHandoff() {
        let completion = externalLockHandoff?.completion
        cancelExternalLockScreenHandoff()
        completion?()
    }

    private func clearSessionPlaybackOverrides() {
        guard sessionPaused || sessionMuted else { return }
        sessionPaused = false
        sessionMuted = false
        applyPlaybackPolicies(
            AppDelegate.shared.globalSettingsViewModel.effectivePlaybackActions,
            force: true)
        syncStatusItems()
    }

    func allowsPlaylistAdvance(on key: DisplayKey, manually: Bool, updateOnPause: Bool) -> Bool {
        guard DisplayRegistry.shared.info(for: key) != nil else { return false }
        let policy = currentPlaybackPolicy(for: key)
        guard policy != .stop else { return false }
        return manually || updateOnPause || !isPaused(runtime(for: key), action: policy)
    }

    private func schedulePlaybackPolicyApplication(for key: DisplayKey) {
        playbackCommands.submit(key: key) { [weak self] in
            guard let self else { return }
            self.applyPlaybackPolicy(self.currentPlaybackPolicy(for: key), for: key)
        }
    }

    func flushInteractiveChanges(for key: DisplayKey) {
        propertyCommands.flush(key: key)
        playbackCommands.flush(key: key)
        positionCommands.flush(key: key)
        colorCommands.flush(key: key)
    }

    func reapplyVolume() {
        applyPlaybackPolicies(
            AppDelegate.shared.globalSettingsViewModel.effectivePlaybackActions)
    }

    func reapplyFrameRate() {
        applyPlaybackPolicies(
            AppDelegate.shared.globalSettingsViewModel.effectivePlaybackActions,
            force: true)
    }

    func reapplyVideoDynamicRange() {
        applyPlaybackPolicies(
            AppDelegate.shared.globalSettingsViewModel.effectivePlaybackActions,
            force: true)
        for (key, state) in displayStates where state.wallpaper.kind == .video {
            persistRuntime(state.runtime, for: state.wallpaper, on: key)
        }
    }

    private func commitPendingAssignmentForStoppedPolicy(for key: DisplayKey) {
        guard let displayID = DisplayRegistry.shared.displayID(for: key),
              let proposals = pendingAssignmentProposals[displayID],
              let proposal = proposals.last(where: { $0.key == key }) else { return }
        pendingAssignmentProposals[displayID] = nil
        pendingScreenAssignments[displayID] = nil
        let committed = assignmentStateMergingCurrentRuntime(
            proposal.state, for: proposal.key)
        if let previous = displayStates[proposal.key],
           previous.wallpaper.id != committed.wallpaper.id {
            cancelRuntimeSave(for: proposal.key)
            persistRuntime(previous.runtime, for: previous.wallpaper, on: key)
        }
        displayStates[proposal.key] = committed
        committedAssignmentIDs[proposal.key] = proposal.id
        finishPreview(for: proposal.key, id: proposal.id)
        lastAppliedPlayback[proposal.key] = nil
        persistStates()
        onCommittedWallpaperChanged?(proposal.key)
        syncStatusItems()
        proposal.completion?.finish(true)
    }

    func applyPlaybackPolicy(_ action: GSPlayback, force: Bool = false) {
        let actions = Dictionary(uniqueKeysWithValues:
            DisplayRegistry.shared.connected.map { ($0.key, action) })
        applyPlaybackPolicies(actions, force: force)
    }

    func applyPlaybackPolicies(_ actions: [DisplayKey: GSPlayback],
                               force: Bool = false) {
        for info in DisplayRegistry.shared.connected {
            applyPlaybackPolicy(actions[info.key] ?? .keepRunning,
                                for: info.key, force: force)
        }
    }

    private func applyPlaybackPolicy(_ action: GSPlayback, for key: DisplayKey,
                                     force: Bool = false) {
        guard !externalLockScreenSuspended else { return }
        guard let displayID = DisplayRegistry.shared.displayID(for: key) else { return }
        if action == .stop {
            pendingSceneBackendChanges.remove(key)
            if stoppedByPlaybackPolicy.insert(key).inserted || force {
                cancelFailedAssignmentRecovery(for: key)
                commitPendingAssignmentForStoppedPolicy(for: key)
                renderer.stop(displayID: displayID)
                if let index = DisplayRegistry.shared.screenIndex(for: key) {
                    currentByScreen[index] = nil
                }
            }
            lastAppliedPlayback[key] = nil
            return
        }

        if stoppedByPlaybackPolicy.remove(key) != nil,
           let state = displayStates[key],
           !hasPendingAssignment(on: displayID, for: key) {
            lastAppliedPlayback[key] = nil
            apply(state, to: displayID, key: key, reuseActive: true,
                  assignmentID: ensureCommittedAssignmentID(for: key))
        }

        if let state = displayStates[key] {
            let runtimeState = state.runtime
            let throttledFps = AppDelegate.shared.globalSettingsViewModel
                .throttledFps(base: globalFps)
            let paused = isPaused(runtimeState, action: action)
            let powerState: MiragePowerState = paused ? .pause
                : (throttledFps < globalFps ? .throttle : .run)

            let applied = AppliedPlaybackState(
                paused: paused,
                muted: isMuted(runtimeState, action: action),
                volume: runtimeState.volume * masterVolume,
                speed: runtimeState.speed,
                powerState: powerState,
                fps: throttledFps
            )
            let committedAssignmentID = ensureCommittedAssignmentID(for: key)
            if force || applied != lastAppliedPlayback[key] {
                let options = makeRenderOptions(
                    for: state.wallpaper, runtime: runtimeState,
                    assignmentID: committedAssignmentID, playbackAction: action)
                renderer.applyPlaybackOptions(
                    options, assignmentID: committedAssignmentID, onDisplay: displayID)
                lastAppliedPlayback[key] = applied
            }
        }

        for proposal in pendingAssignmentProposals[displayID] ?? []
        where proposal.key == key {
            let proposalState = assignmentStateMergingCurrentRuntime(
                proposal.state, for: proposal.key)
            let options = makeRenderOptions(
                for: proposalState.wallpaper, runtime: proposalState.runtime,
                assignmentID: proposal.id, playbackAction: action)
            renderer.applyPlaybackOptions(
                options, assignmentID: proposal.id, onDisplay: displayID)
        }
    }

    // MARK: 状态栏菜单项文字同步

    func syncStatusItems() {
        syncStatusPauseItem(isPaused: sessionPaused)
        syncStatusMuteItem(isMuted: sessionMuted)
    }

    private func syncStatusPauseItem(isPaused: Bool) {
        guard let menu = AppDelegate.shared.statusItem?.menu else { return }
        let pauseTitle = L("暂停")
        let resumeTitle = L("继续")
        for item in menu.items {
            if isPaused, item.title == pauseTitle {
                item.title = resumeTitle
                item.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)
                item.action = #selector(AppDelegate.resume)
                item.target = AppDelegate.shared
            } else if !isPaused, item.title == resumeTitle {
                item.title = pauseTitle
                item.image = NSImage(systemSymbolName: "pause.fill", accessibilityDescription: nil)
                item.action = #selector(AppDelegate.pause)
                item.target = AppDelegate.shared
            }
        }
    }

    private func syncStatusMuteItem(isMuted: Bool) {
        guard let menu = AppDelegate.shared.statusItem?.menu else { return }
        let muteTitle = L("静音")
        let unmuteTitle = L("取消静音")
        for (i, item) in menu.items.enumerated() {
            if isMuted, item.title == muteTitle {
                let replacement = NSMenuItem(title: unmuteTitle, systemImage: "speaker.fill",
                                             action: #selector(AppDelegate.unmute), keyEquivalent: "")
                replacement.target = AppDelegate.shared
                menu.items[i] = replacement
            } else if !isMuted, item.title == unmuteTitle {
                let replacement = NSMenuItem(title: muteTitle, systemImage: "speaker.slash.fill",
                                             action: #selector(AppDelegate.mute), keyEquivalent: "")
                replacement.target = AppDelegate.shared
                menu.items[i] = replacement
            }
        }
    }
}
