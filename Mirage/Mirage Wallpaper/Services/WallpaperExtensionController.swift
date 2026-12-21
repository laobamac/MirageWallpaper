//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import AppKit
import Darwin
import Foundation

enum WallpaperExtensionController {
    static let restartAcknowledgementTimeout: TimeInterval = 75

    struct Failure: LocalizedError {
        enum Reason {
            case notFound, unreadableResponse, conflictingCopies
            case notEnabled, unexpectedResults, commandFailed, connectionFailed, runtimeMismatch
        }

        let reason: Reason
        let diagnostics: String
        var conflictingPaths: [String] = []

        var errorDescription: String? { diagnostics }

        static func wrapping(_ error: Error) -> Self {
            error as? Self ?? Self(reason: .connectionFailed, diagnostics: error.localizedDescription)
        }
    }

    enum SelectionState: String {
        case selected, notSelected, unknown
    }

    struct Registration {
        enum Outcome {
            case awaitingSystemSettings
            case acknowledged(MirageLockReport)
            case failed(Failure)
        }

        let identity: WallpaperExtensionIdentity
        var fingerprint: String { identity.fingerprint }
        let probe: MirageLockProbe
        let selection: SelectionState
        let outcome: Outcome

        var report: MirageLockReport? {
            if case .acknowledged(let report) = outcome { return report }
            return nil
        }

        var errorMessage: String? {
            if case .failed(let failure) = outcome { return failure.diagnostics }
            return nil
        }
    }

    struct System {
        var run: (String, [String]) -> (success: Bool, output: String)
        var restart: (String, () -> Bool) throws -> Void
        var selection: (String) -> SelectionState
        var reports: (MirageLockProbe, URL, String, URL) -> [MirageLockReport]
        var invalidateSettingsCache: (String, WallpaperSettingsCache.Policy, () -> Bool) throws -> Bool
        var notify: () -> Void
        var now: () -> TimeInterval
        var sleep: (TimeInterval) -> Void
        var applications: (String) -> [URL] = { NSWorkspace.shared.urlsForApplications(withBundleIdentifier: $0) }
        var log: (String) -> Void = { NSLog("[MirageLock] %@", $0) }

        static var live: Self {
            Self(run: { runTool($0, arguments: $1) }, restart: restartServices,
                 selection: selectionState,
                 reports: { probe, url, _, container in
                     guard let identifier = Bundle(url: url)?.bundleIdentifier else { return [] }
                     return runningReports(probe: probe, identifier: identifier, container: container)
                 },
                 invalidateSettingsCache: { try WallpaperSettingsCache.invalidate(identifier: $0, policy: $1, isCurrent: $2) },
                 notify: { MirageLockBridge.post(MirageLockBridge.probeNotification) },
                 now: { ProcessInfo.processInfo.systemUptime }, sleep: Thread.sleep(forTimeInterval:))
        }
    }

    private static func isTemporaryLocation(_ url: URL) -> Bool {
        let url = url.standardizedFileURL.resolvingSymlinksInPath()
        let components = url.pathComponents
        return (try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true
            || components.indices.contains {
                components[$0] == "AppTranslocation" && $0 + 2 < components.count
                    && UUID(uuidString: components[$0 + 1]) != nil && components[$0 + 2] == "d"
            }
    }

    private static func registrationTarget(appURL: URL, identity: WallpaperExtensionIdentity,
                                           records: [WallpaperExtensionRecord], system: System,
                                           isCurrent: () -> Bool) throws -> URL {
        guard isTemporaryLocation(appURL) else { return identity.extensionURL }
        var candidates = records.map { URL(fileURLWithPath: $0.path) }
        if let identifier = identity.appIdentifier {
            candidates += system.applications(identifier).map {
                $0.appendingPathComponent("Contents/Extensions/MirageWallpaperExtension.appex")
            }
        }
        var visited = Set<String>()
        for candidate in candidates {
            try check(isCurrent)
            let path = MirageLockBridge.normalizedPath(candidate)
            guard visited.insert(path).inserted,
                  let app = WallpaperExtensionIdentity.appURL(for: candidate),
                  !isTemporaryLocation(app), identity.matches(candidate) else { continue }
            system.log("registration location resolved: running=\(appURL.path) installed=\(app.path)")
            return URL(fileURLWithPath: path)
        }
        return identity.extensionURL
    }

    static func register(appURL: URL, extensionURL: URL, container: URL,
                         previousFingerprint: String?, forceRestart: Bool,
                         forceRegistration: Bool = false, requireAcknowledgement: Bool = false,
                         initialAcknowledgementTimeout: TimeInterval = 8,
                         system: System = .live,
                         isCurrent: () -> Bool) throws -> Registration {
        try check(isCurrent)
        system.log("registration app=\(appURL.path) target=\(extensionURL.path) macOS=\(ProcessInfo.processInfo.operatingSystemVersionString) forceRegistration=\(forceRegistration) forceRestart=\(forceRestart)")
        let identity = try WallpaperExtensionIdentity(extensionURL: extensionURL, log: system.log)
        let fingerprint = identity.fingerprint
        let identifier = identity.identifier
        let targetPath = MirageLockBridge.normalizedPath(extensionURL)
        let appBundle = Bundle(url: appURL)
        let extensionBundle = Bundle(url: extensionURL)
        system.log("registration identifier=\(identifier) appVersion=\(appBundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") ?? "unknown") appBuild=\(appBundle?.object(forInfoDictionaryKey: "CFBundleVersion") ?? "unknown") extensionVersion=\(extensionBundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") ?? "unknown") extensionBuild=\(extensionBundle?.object(forInfoDictionaryKey: "CFBundleVersion") ?? "unknown") fingerprint=\(fingerprint)")
        let versionChanged = previousFingerprint != fingerprint
        var registrationURL = identity.extensionURL
        let registrationNeeded = try withServiceLock(isCurrent: isCurrent) {
            let previous = try records(identifier: identifier, all: true, run: system.run, log: system.log)
            try check(isCurrent)
            let current = previous.contains { $0.path != targetPath }
                ? try records(identifier: identifier, all: false, run: system.run, log: system.log) : previous
            let needsCleanup = previous.contains { obsoleteRegistration($0, identity: identity) }
            registrationURL = try registrationTarget(appURL: appURL, identity: identity,
                                                       records: current + previous, system: system, isCurrent: isCurrent)
            let selected = registeredExtension(in: current, identity: identity)
            let registrationApp = WallpaperExtensionIdentity.appURL(for: registrationURL) ?? appURL
            let needsRelocation = selected.flatMap(WallpaperExtensionIdentity.appURL).map(isTemporaryLocation) == true
                && !isTemporaryLocation(registrationApp)
            let needed = forceRegistration || versionChanged || needsCleanup || selected == nil || needsRelocation
            if needed {
                registrationURL = try updateRegistration(appURL: registrationApp, extensionURL: registrationURL,
                    identity: identity, previous: previous, system: system, isCurrent: isCurrent)
            } else if let selected {
                registrationURL = selected
            }
            return needed
        }
        try check(isCurrent)
        let data = try Data(contentsOf: container.appendingPathComponent(MirageLockBridge.configurationName))
        let probe = MirageLockProbe(configurationData: data)
        try MirageLockBridge.writeProbe(probe, in: container)
        var selection = system.selection(identifier)
        var needsAcknowledgement = requireAcknowledgement || selection != .notSelected
        var restarted = false
        var recovered = forceRegistration && forceRestart
        var lastReportSummary = "no matching extension reports"
        do {
            if forceRestart || registrationNeeded {
                try withServiceLock(isCurrent: isCurrent) {
                    _ = try system.invalidateSettingsCache(identifier, .all, isCurrent)
                    try check(isCurrent)
                    try system.restart(identifier, isCurrent)
                }
                restarted = true
            }
            for recovery in 0..<2 {
                try check(isCurrent)
                system.notify()
                let acknowledgementTimeout = restarted ? restartAcknowledgementTimeout : initialAcknowledgementTimeout
                var deadline = system.now() + (needsAcknowledgement ? acknowledgementTimeout : 1)
                var reportedError: String?
                var mismatchSince: TimeInterval?
                var mismatch: Failure?
                while system.now() < deadline {
                    try check(isCurrent)
                    selection = system.selection(identifier)
                    if !needsAcknowledgement, selection != .notSelected {
                        needsAcknowledgement = true
                        deadline = system.now() + acknowledgementTimeout
                    }
                    let configurationData = try Data(contentsOf: container.appendingPathComponent(MirageLockBridge.configurationName))
                    let digest = MirageLockBridge.digest(configurationData)
                    let reports = system.reports(probe, identity.extensionURL, fingerprint, container)
                    let health = connectionHealth(reports: reports, probe: probe, identity: identity,
                                                  configurationDigest: digest)
                    mismatch = health.mismatch
                    if mismatch != nil {
                        let since = mismatchSince ?? system.now()
                        mismatchSince = since
                        if system.now() - since >= 0.5 { break }
                    } else {
                        mismatchSince = nil
                    }
                    if !reports.isEmpty {
                        lastReportSummary = reports.map(reportSummary).joined(separator: "; ")
                    }
                    if let report = health.report {
                        NSLog("[MirageLock] settings acknowledged: %@ build %@ pid %d selection %@",
                              report.extensionPath, report.version, report.processID, selection.rawValue)
                        return Registration(identity: identity, probe: probe, selection: selection,
                                            outcome: .acknowledged(report))
                    }
                    if let error = health.errorMessage { reportedError = error }
                    system.sleep(0.1)
                }
                try check(isCurrent)
                if let mismatch, recovered || recovery > 0 {
                    return Registration(identity: identity, probe: probe, selection: selection,
                                        outcome: .failed(mismatch))
                }
                if mismatch == nil, let reportedError {
                    return Registration(identity: identity, probe: probe, selection: selection,
                                        outcome: .failed(Failure(reason: .connectionFailed, diagnostics: reportedError)))
                }
                if mismatch == nil, !needsAcknowledgement {
                    if recovery == 0, !recovered {
                        let refreshed = try withServiceLock(isCurrent: isCurrent) {
                            guard try system.invalidateSettingsCache(identifier, .emptyDesktop, isCurrent) else { return false }
                            try check(isCurrent)
                            try system.restart(identifier, isCurrent)
                            return true
                        }
                        if refreshed {
                            restarted = true
                            recovered = true
                            continue
                        }
                    }
                    NSLog("[MirageLock] registration recorded; awaiting System Wallpaper Settings: %@ probe %@",
                          targetPath, probe.id.uuidString)
                    return Registration(identity: identity, probe: probe, selection: selection,
                                        outcome: .awaitingSystemSettings)
                }
                guard recovery == 0, !recovered else { break }
                try check(isCurrent)
                system.log("repairing registration: \(targetPath) selection=\(selection.rawValue) \(mismatch?.diagnostics ?? lastReportSummary)")
                try withServiceLock(isCurrent: isCurrent) {
                    let current = try records(identifier: identifier, all: true, run: system.run, log: system.log)
                    registrationURL = try registrationTarget(appURL: appURL, identity: identity,
                        records: current, system: system, isCurrent: isCurrent)
                    registrationURL = try updateRegistration(
                        appURL: WallpaperExtensionIdentity.appURL(for: registrationURL) ?? appURL,
                        extensionURL: registrationURL, identity: identity,
                        previous: current, system: system, isCurrent: isCurrent)
                    try check(isCurrent)
                    _ = try system.invalidateSettingsCache(identifier, .all, isCurrent)
                    try check(isCurrent)
                    try system.restart(identifier, isCurrent)
                }
                restarted = true
                recovered = true
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return Registration(identity: identity, probe: probe, selection: selection,
                                outcome: .failed(Failure.wrapping(error)))
        }
        return Registration(identity: identity, probe: probe, selection: selection,
                            outcome: .failed(Failure(reason: .connectionFailed, diagnostics: "Wallpaper settings were not acknowledged after recovery: \(targetPath); selection=\(selection.rawValue); \(lastReportSummary)")))
    }

    private static func reportSummary(_ report: MirageLockReport) -> String {
        "pid=\(report.processID) path=\(report.extensionPath) build=\(report.version) fingerprint=\(report.fingerprint) settingsReady=\(report.settingsReady) digest=\(report.configurationDigest ?? "nil") error=\(report.error ?? "nil")"
    }

    struct Health {
        var report: MirageLockReport?
        var errorMessage: String?
        var mismatch: Failure?
    }

    static func connectionHealth(reports: [MirageLockReport], probe: MirageLockProbe,
                                 identity: WallpaperExtensionIdentity, configurationDigest: String) -> Health {
        let responding = reports.filter { $0.probeID == probe.id }
        let matching = responding.filter {
            $0.fingerprint == identity.fingerprint && (identity.build == nil || identity.build == $0.version)
                && identity.matches(URL(fileURLWithPath: $0.extensionPath))
        }
        if matching.isEmpty, !responding.isEmpty {
            let details = responding.map(reportSummary).joined(separator: "; ")
            let paths = Array(Set(responding.map(\.extensionPath))).sorted()
            let failure = Failure(reason: .runtimeMismatch,
                diagnostics: "Expected \(identity.extensionURL.path) build=\(identity.build ?? "unknown") fingerprint=\(identity.fingerprint); running: \(details)",
                conflictingPaths: paths)
            return Health(mismatch: failure)
        }
        let current = matching.filter { $0.configurationDigest == configurationDigest || $0.configurationDigest == nil }
        if let error = current.compactMap(\.error).first { return Health(errorMessage: error) }
        let ready = current.filter { $0.settingsReady && $0.configurationDigest == configurationDigest }
        return Health(report: ready.max(by: { $0.readyDisplayIDs.count < $1.readyDisplayIDs.count }))
    }

    private static func updateRegistration(appURL: URL, extensionURL: URL, identity: WallpaperExtensionIdentity,
                                           previous: [WallpaperExtensionRecord], system: System,
                                           isCurrent: () -> Bool) throws -> URL {
        let targetPath = MirageLockBridge.normalizedPath(extensionURL)
        let identifier = identity.identifier
        for record in previous where record.path != targetPath && obsoleteRegistration(record, identity: identity) {
            try check(isCurrent)
            system.log("removing obsolete extension registration: \(record.path)")
            try runRequired("/usr/bin/pluginkit", ["-r", record.path], run: system.run)
        }
        try check(isCurrent)
        try runRequired("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister",
                        ["-f", appURL.path], run: system.run)
        try check(isCurrent)
        try runRequired("/usr/bin/pluginkit", ["-a", extensionURL.path], run: system.run)
        try check(isCurrent)
        try runRequired("/usr/bin/pluginkit", ["-e", "use", "-i", identifier], run: system.run)
        let deadline = system.now() + 5
        var current: [WallpaperExtensionRecord] = []
        repeat {
            try check(isCurrent)
            current = try records(identifier: identifier, all: false, run: system.run, log: system.log)
            try check(isCurrent)
            if let selected = registeredExtension(in: current, identity: identity) {
                system.log("registration verified: requested=\(targetPath) selected=\(selected.path)")
                return selected
            }
            if system.now() >= deadline { break }
            system.sleep(0.25)
        } while system.now() < deadline
        try check(isCurrent)
        let all = try records(identifier: identifier, all: true, run: system.run, log: system.log)
        try check(isCurrent)
        let detail = "Registration verification failed: target=\(targetPath); current=\(current); all=\(all)"
        if current.isEmpty { throw Failure(reason: .notFound, diagnostics: detail) }
        let otherPaths = Array(Set(current.map(\.path).filter { !identity.matches(URL(fileURLWithPath: $0)) })).sorted()
        if !otherPaths.isEmpty {
            throw Failure(reason: .conflictingCopies, diagnostics: detail, conflictingPaths: otherPaths)
        }
        if current.count != 1 { throw Failure(reason: .unexpectedResults, diagnostics: detail) }
        throw Failure(reason: .notEnabled, diagnostics: detail)
    }

    private static func registeredExtension(in records: [WallpaperExtensionRecord],
                                            identity: WallpaperExtensionIdentity) -> URL? {
        guard records.count == 1, records[0].elected else { return nil }
        let url = URL(fileURLWithPath: records[0].path)
        return identity.matches(url) ? url : nil
    }

    private static func isMissing(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) != 0 else { return false }
        return errno == ENOENT || errno == ENOTDIR
    }

    private static func obsoleteRegistration(_ record: WallpaperExtensionRecord,
                                             identity: WallpaperExtensionIdentity) -> Bool {
        guard record.identifier == identity.identifier, record.path != identity.extensionURL.path else { return false }
        if isMissing(record.path) { return true }
        let url = URL(fileURLWithPath: record.path)
        guard let app = WallpaperExtensionIdentity.appURL(for: url),
              let appIdentifier = identity.appIdentifier,
              app.deletingLastPathComponent().pathComponents.suffix(3) == ["Build", "Products", "Release"],
              Bundle(url: app)?.bundleIdentifier == appIdentifier,
              let bundle = Bundle(url: url), bundle.bundleIdentifier == identity.identifier,
              bundle.object(forInfoDictionaryKey: "MirageSceneRuntimeFingerprint") == nil else { return false }
        return isMissing(url.appendingPathComponent("Contents/Resources/scene-runtime.json").path)
            && isMissing(url.appendingPathComponent("Contents/Frameworks/libMirageSceneSaver.dylib").path)
    }

    static func runningReports(probe: MirageLockProbe, identifier: String, container: URL) -> [MirageLockReport] {
        MirageLockBridge.readReports(in: container).filter {
            guard $0.probeID == probe.id else { return false }
            let url = URL(fileURLWithPath: $0.extensionPath)
            return WallpaperExtensionProcess.matches(processID: $0.processID, extensionURL: url)
                && Bundle(url: url)?.bundleIdentifier == identifier
        }
    }

    static func records(identifier: String, all: Bool,
                        run: (String, [String]) -> (success: Bool, output: String) = { runTool($0, arguments: $1) },
                        log: (String) -> Void = { NSLog("[MirageLock] %@", $0) }) throws -> [WallpaperExtensionRecord] {
        let arguments = [all ? "-mADv" : "-mv", "-i", identifier]
        let result = run("/usr/bin/pluginkit", arguments)
        let detail = "pluginkit \(arguments.joined(separator: " ")) success=\(result.success)\n\(result.output)"
        log(detail)
        guard result.success else { throw Failure(reason: .commandFailed, diagnostics: detail) }
        let parsed = WallpaperExtensionRecord.parseOutput(result.output, identifier: identifier)
        guard parsed.unparsedLines.isEmpty else {
            throw Failure(reason: .unreadableResponse, diagnostics: detail)
        }
        log("parsed records: \(parsed.records)")
        return parsed.records
    }

    static func runTool(_ executable: String, arguments: [String], timeout: TimeInterval = 10,
                        log: (String) -> Void = { NSLog("[MirageLock] %@", $0) })
        -> (success: Bool, output: String) {
        let process = Process()
        let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent("mirage-extension-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: outputURL) }
        do {
            try Data().write(to: outputURL, options: .withoutOverwriting)
            let handle = try FileHandle(forWritingTo: outputURL)
            defer { try? handle.close() }
            let completion = DispatchSemaphore(value: 0)
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.standardOutput = handle
            process.standardError = handle
            process.terminationHandler = { _ in completion.signal() }
            try process.run()
            let timedOut = completion.wait(timeout: .now() + timeout) == .timedOut
            if timedOut {
                process.terminate()
                if completion.wait(timeout: .now() + 0.5) == .timedOut, process.isRunning {
                    _ = Darwin.kill(process.processIdentifier, SIGKILL)
                    _ = completion.wait(timeout: .now() + 1)
                }
            }
            let output = String(decoding: try Data(contentsOf: outputURL), as: UTF8.self)
            let status = process.isRunning ? "running" : String(process.terminationStatus)
            log("command=\(executable) arguments=\(arguments) status=\(status) timedOut=\(timedOut)\n\(output)")
            if timedOut { return (false, "\(executable) timed out\n\(output)") }
            return (!process.isRunning && process.terminationStatus == 0, output)
        } catch {
            log("command=\(executable) arguments=\(arguments) launchOrIOError=\(error.localizedDescription)")
            return (false, error.localizedDescription)
        }
    }

    private static func runRequired(_ executable: String, _ arguments: [String],
                                    run: (String, [String]) -> (success: Bool, output: String)) throws {
        let result = run(executable, arguments)
        guard result.success else {
            throw Failure(reason: .commandFailed,
                          diagnostics: "\(executable) \(arguments): \(result.output)")
        }
    }

    private static func check(_ isCurrent: () -> Bool) throws {
        if !isCurrent() { throw CancellationError() }
    }

    private static func withServiceLock<T>(isCurrent: () -> Bool, _ work: () throws -> T) throws -> T {
        WallpaperServiceCoordinator.lock.lock()
        defer { WallpaperServiceCoordinator.lock.unlock() }
        try check(isCurrent)
        return try work()
    }

    private static func restartServices(identifier: String, isCurrent: () -> Bool) throws {
        try check(isCurrent)
        let agentID = "com.apple.wallpaper.agent"
        let agents = NSRunningApplication.runningApplications(withBundleIdentifier: agentID)
        let extensions = WallpaperExtensionProcess.running(identifier: identifier)
        guard !agents.isEmpty || !extensions.isEmpty else { return }
        extensions.forEach { $0.terminate() }
        agents.forEach { _ = $0.terminate() }
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while ProcessInfo.processInfo.systemUptime < deadline,
              agents.contains(where: { !hasExited($0) }) || extensions.contains(where: \.isRunning) {
            try check(isCurrent)
            Thread.sleep(forTimeInterval: 0.05)
        }
        extensions.filter(\.isRunning).forEach { $0.terminate(force: true) }
        for application in agents where !hasExited(application) {
            if !application.forceTerminate() { _ = Darwin.kill(application.processIdentifier, SIGKILL) }
        }
        let recoveryDeadline = ProcessInfo.processInfo.systemUptime + 5
        let oldAgentIDs = Set(agents.map(\.processIdentifier))
        while ProcessInfo.processInfo.systemUptime < recoveryDeadline {
            try check(isCurrent)
            let relaunched = NSRunningApplication.runningApplications(withBundleIdentifier: agentID)
                .contains { !oldAgentIDs.contains($0.processIdentifier) && !hasExited($0) }
            if agents.allSatisfy(hasExited), !extensions.contains(where: \.isRunning),
               agents.isEmpty || relaunched { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw MirageLockBridge.failure("Wallpaper services did not restart successfully")
    }

    private static func hasExited(_ application: NSRunningApplication) -> Bool {
        application.isTerminated || (Darwin.kill(application.processIdentifier, 0) != 0 && errno == ESRCH)
    }

    static func selectionState(identifier: String) -> SelectionState {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store/Index.plist")
        return selectionState(identifier: identifier, storeURL: url)
    }

    static func selectionState(identifier: String, storeURL: URL) -> SelectionState {
        guard let data = try? Data(contentsOf: storeURL),
              let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              ["Displays", "Spaces", "SystemDefault"].contains(where: { root[$0] != nil }) else { return .unknown }
        func contains(_ value: Any) -> Bool {
            if let dictionary = value as? [String: Any] {
                if dictionary["Provider"] as? String == identifier { return true }
                return dictionary.values.contains(where: contains)
            }
            return (value as? [Any])?.contains(where: contains) ?? false
        }
        return [root["Displays"], root["Spaces"], root["SystemDefault"]].compactMap { $0 }.contains(where: contains)
            ? .selected : .notSelected
    }
}
