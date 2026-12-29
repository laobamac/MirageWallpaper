//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import Foundation
import Security
import Darwin

final class SteamServiceManager: ObservableObject, @unchecked Sendable {
    static let shared = SteamServiceManager()
    private static let communityCommands: Set<String> = ["listSubscriptions", "checkSubscriptionStates", "subscribe", "unsubscribe", "listFavorites", "favorite", "unfavorite", "getComments", "postComment"]

    @Published private(set) var isAvailable = false
    @Published private(set) var isLoggedIn = false
    @Published private(set) var loginState: SteamLoginState = .idle
    @Published private(set) var authenticationState: SteamServiceState = .unknown
    @Published private(set) var accountName = ""
    @Published private(set) var steamId = ""
    @Published private(set) var workshopFavoriteIDs: Set<String> = []

    var savedUsername: String {
        get { UserDefaults.standard.string(forKey: usernameKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: usernameKey) }
    }

    var contentDirectory: URL {
        let root = WallpaperLibrary.shared.managedWorkshopDirectory
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private let ioQueue = DispatchQueue(label: "cn.laobamac.Mirage.steam-service", qos: .userInitiated)
    private let keychainService = "cn.laobamac.Mirage.SteamService"
    private let usernameKey = "SteamServiceUsername"
    private let loginIDKey = "SteamServiceLoginID"
    private let loginID: UInt32
    private var process: Process?
    private var input: FileHandle?
    private var outputBuffer = Data()
    private enum RequestHandler {
        case basic((Bool, String?, String?) -> Void)
        case data((Bool, [String: Any]?, String?, String?) -> Void)

        func finish(success: Bool, data: [String: Any]?, message: String?, errorCode: String?) {
            switch self {
            case .basic(let handler): handler(success, message, errorCode)
            case .data(let handler): handler(success, data, message, errorCode)
            }
        }
    }

    private var requestHandlers: [String: RequestHandler] = [:]
    private var downloadHandlers: [String: (DownloadState) -> Void] = [:]
    private var downloadWorkshopIDs: [String: String] = [:]
    private var editorSessionRequested = false
    private var editorTransfer: (id: String, handler: ([String: Any]) -> Void)?
    private var restoringSession = false
    private var reconnectingSession = false
    private var restoreRetryCount = 0
    private var restoreRetryWorkItem: DispatchWorkItem?
    private var restartRetryCount = 0
    private var restartRetryWorkItem: DispatchWorkItem?
    private var explicitShutdown = false
    private var favoriteRefreshGeneration = 0
    private var healthCheckWorkItem: DispatchWorkItem?
    private var heartbeatRequestID: String?
    private var heartbeatSentAt: TimeInterval?
    private var lastResponseAt: TimeInterval = 0
    private var requestStartedAt: [String: TimeInterval] = [:]
    private let healthCheckInterval: TimeInterval = 15
    private let heartbeatTimeout: TimeInterval = 30
    private let requestTimeout: TimeInterval = 120

    private var restoreOperationPending: Bool {
        restoringSession || restoreRetryWorkItem != nil
    }

    private struct LaunchConfiguration {
        let executableURL: URL
        let arguments: [String]
        let environment: [String: String]?
    }

    private struct SubscriptionPagePayload: Decodable {
        struct Item: Decodable {
            let workshopId: String
            let subscribedAt: TimeInterval
            let updatedAt: TimeInterval
            let contentHash: String
            let fileSize: Int64
        }

        let total: Int
        let startIndex: Int
        let items: [Item]
    }

    private struct SubscriptionStatesPayload: Decodable {
        struct Item: Decodable {
            let workshopId: String
            let subscribed: Bool
        }

        let items: [Item]
    }

    private struct FavoritePagePayload: Decodable {
        let total: Int
        let startIndex: Int
        let nextStartIndex: Int
        let workshopIds: [String]
    }

    private struct CommentPagePayload: Decodable {
        struct Item: Decodable {
            let commentId: String
            let authorSteamId: String
            let timestamp: TimeInterval
            let text: String
            let upvotes: Int
            let hidden: Bool
        }

        let total: Int
        let canPost: Bool
        let startIndex: Int
        let nextStartIndex: Int
        let items: [Item]
    }

    private init() {
        loginID = Self.loadLoginID(forKey: loginIDKey)
    }

    func start() {
        ioQueue.async { [weak self] in
            self?.startOnQueue()
        }
    }

    func startForEditor() {
        ioQueue.async {
            self.editorSessionRequested = true
            if self.process?.isRunning != true { self.startOnQueue() }
            else if !self.isLoggedIn && !self.restoreOperationPending { self.restoreSessionOnQueue() }
        }
    }

    func editorRequest(_ command: String, fields: [String: Any] = [:]) async throws -> [String: Any] {
        try await withCheckedThrowingContinuation { continuation in
            sendDataCommand(command, fields: fields) { success, data, message, code in
                if success, let data { continuation.resume(returning: data) }
                else { continuation.resume(throwing: EditorServiceError(code: code ?? "STEAM_REQUEST_FAILED", detail: message)) }
            }
        }
    }

    func downloadEditor(planId: String, output: URL, onEvent: @escaping ([String: Any]) -> Void) {
        ioQueue.async {
            let id = UUID().uuidString
            self.editorTransfer = (id, onEvent)
            self.sendCommandOnQueue("editorDownload", fields: ["taskId": id, "planId": planId, "outputRoot": output.path]) { success, message, code in
                if !success {
                    self.editorTransfer = nil
                    self.updateOnMain { onEvent(["state": "failed", "message": message ?? "", "errorCode": code ?? "STEAM_REQUEST_FAILED"]) }
                }
            }
        }
    }

    func cancelEditorDownload() { sendCommand("cancelEditorDownload") }
    func cancelEditorRequest() { sendCommand("cancelEditorRequest") }

    func restoreSessionIfNeeded() {
        ioQueue.async { [weak self] in
            self?.restoreSessionOnQueue()
        }
    }

    func loginWithQR() {
        ioQueue.async { [weak self] in
            guard let self else { return }
            guard !self.restoreOperationPending else { return }
            self.cancelRestoreRetry()
            self.restoringSession = false
            self.updateOnMain {
                self.loginState = .loggingIn
                self.authenticationState = .checking
            }
            self.sendCommandOnQueue("loginQr", fields: ["loginId": self.loginID]) { success, message, errorCode in
                if !success { self.failAuthenticationRequest(code: errorCode, detail: message) }
            }
        }
    }

    func login(username: String, password: String) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            guard !self.restoreOperationPending else { return }
            self.cancelRestoreRetry()
            self.restoringSession = false
            self.updateOnMain {
                self.loginState = .loggingIn
                self.authenticationState = .checking
            }
            var fields: [String: Any] = [
                "username": username,
                "password": password,
                "loginId": self.loginID
            ]
            if let guardData = self.keychainValue(account: self.guardDataAccount(username)) {
                fields["guardData"] = guardData
            }
            self.sendCommandOnQueue("loginPassword", fields: fields) { success, message, errorCode in
                if !success { self.failAuthenticationRequest(code: errorCode, detail: message) }
            }
        }
    }

    func useGuardCode() {
        sendCommand("useGuardCode")
    }

    @discardableResult
    func submitGuardCode(_ code: String) -> Bool {
        guard !code.isEmpty else { return false }
        sendCommand("submitChallenge", fields: ["code": code])
        return true
    }

    func cancelLogin() {
        ioQueue.async { [weak self] in
            guard let self else { return }
            guard !self.restoreOperationPending else { return }
            self.cancelRestoreRetry()
            self.restoringSession = false
            self.sendCommandOnQueue("cancelLogin")
            self.updateOnMain {
                self.loginState = self.isLoggedIn ? .success : .idle
            }
        }
    }

    func logout(completion: @escaping (Result<Void, Error>) -> Void) {
        let username = savedUsername
        updateOnMain {
            self.favoriteRefreshGeneration += 1
            self.isLoggedIn = false
            self.steamId = ""
            self.workshopFavoriteIDs = []
            self.loginState = .idle
        }
        sendCommand("logout") { [weak self] _, _, _ in
            guard let self else { return }
            self.cancelRestoreRetry()
            let statuses = [
                self.deleteKeychainValue(account: self.refreshTokenAccount(username)),
                self.deleteKeychainValue(account: self.guardDataAccount(username))
            ].filter { $0 != errSecSuccess && $0 != errSecItemNotFound }
            self.savedUsername = ""
            self.restoringSession = false
            self.updateOnMain {
                self.favoriteRefreshGeneration += 1
                self.isLoggedIn = false
                self.accountName = ""
                self.steamId = ""
                self.workshopFavoriteIDs = []
                self.loginState = .idle
                self.authenticationState = .needsAction(L("需要登录 Steam"))
                if let status = statuses.first {
                    completion(.failure(self.keychainError(status)))
                } else {
                    completion(.success(()))
                }
            }
        }
    }

    func downloadItem(workshopId: String, taskId: String,
                      onProgress: @escaping (DownloadState) -> Void) {
        if DirectWorkshopService.shared.isEnabled {
            DirectWorkshopService.shared.download(workshopId: workshopId, taskId: taskId,
                                                  outputRoot: contentDirectory, progress: onProgress)
            return
        }
        ioQueue.async { [weak self] in
            guard let self else { return }
            self.downloadHandlers[taskId] = onProgress
            self.downloadWorkshopIDs[taskId] = workshopId
            self.startDownloadOnQueue(workshopId: workshopId, taskId: taskId)
        }
    }

    func cancelDownload(taskId: String) {
        DirectWorkshopService.shared.cancel(taskId: taskId)
        ioQueue.async { [weak self] in
            guard let self else { return }
            guard self.process?.isRunning == true else {
                let handler = self.downloadHandlers.removeValue(forKey: taskId)
                self.downloadWorkshopIDs.removeValue(forKey: taskId)
                self.updateOnMain { handler?(.failed(L("下载已取消"))) }
                return
            }
            self.sendCommandOnQueue("cancelDownload", fields: ["taskId": taskId])
        }
    }

    private func startDownloadOnQueue(workshopId: String, taskId: String) {
        sendCommandOnQueue("download", fields: [
            "taskId": taskId,
            "workshopId": workshopId,
            "outputRoot": contentDirectory.path
        ]) { [weak self] success, message, errorCode in
            guard let self, !success else { return }
            guard self.downloadWorkshopIDs[taskId] == workshopId else { return }
            let handler = self.downloadHandlers.removeValue(forKey: taskId)
            self.downloadWorkshopIDs.removeValue(forKey: taskId)
            let localized = self.localizedError(code: errorCode, detail: message)
            self.updateOnMain { handler?(.failed(localized)) }
        }
    }

    private func resumeDownloadsOnQueue() {
        for (taskId, workshopId) in downloadWorkshopIDs where downloadHandlers[taskId] != nil {
            startDownloadOnQueue(workshopId: workshopId, taskId: taskId)
        }
    }

    func downloadedItemDirectory(workshopId: String) -> URL? {
        let url = contentDirectory.appending(path: workshopId, directoryHint: .isDirectory)
        return FileManager.default.fileExists(atPath: url.appending(path: "project.json").path) ? url : nil
    }

    func fetchSubscriptions(startIndex: Int, completion: @escaping (Result<WorkshopSubscriptionPage, Error>) -> Void) {
        sendDecodableCommand(
            "listSubscriptions",
            fields: ["startIndex": max(0, startIndex)],
            as: SubscriptionPagePayload.self
        ) { result in
            completion(result.map { payload in
                WorkshopSubscriptionPage(
                    total: payload.total,
                    startIndex: payload.startIndex,
                    subscriptions: payload.items.map { item in
                        WorkshopSubscription(
                            publishedFileId: item.workshopId,
                            subscribedAt: Date(timeIntervalSince1970: item.subscribedAt),
                            updatedAt: Date(timeIntervalSince1970: item.updatedAt),
                            contentHash: item.contentHash,
                            fileSize: item.fileSize
                        )
                    }
                )
            })
        }
    }

    func refreshWorkshopFavorites(completion: ((Result<Set<String>, Error>) -> Void)? = nil) {
        favoriteRefreshGeneration += 1
        fetchWorkshopFavorites(
            startIndex: 0,
            accumulated: [],
            generation: favoriteRefreshGeneration,
            completion: completion
        )
    }

    func setWorkshopFavorite(
        workshopId: String,
        favorited: Bool,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        sendCommand(
            favorited ? "favorite" : "unfavorite",
            fields: ["workshopId": workshopId]
        ) { [weak self] success, message, errorCode in
            guard let self else { return }
            guard success else {
                let error = self.requestError(code: errorCode, detail: message)
                self.updateOnMain { completion(.failure(error)) }
                return
            }
            self.updateOnMain {
                self.favoriteRefreshGeneration += 1
                if favorited {
                    self.workshopFavoriteIDs.insert(workshopId)
                } else {
                    self.workshopFavoriteIDs.remove(workshopId)
                }
                completion(.success(()))
            }
        }
    }

    private func fetchWorkshopFavorites(
        startIndex: Int,
        accumulated: Set<String>,
        generation: Int,
        completion: ((Result<Set<String>, Error>) -> Void)?
    ) {
        sendDecodableCommand(
            "listFavorites",
            fields: ["startIndex": max(0, startIndex)],
            as: FavoritePagePayload.self
        ) { [weak self] result in
            guard let self else { return }
            guard generation == self.favoriteRefreshGeneration else { return }
            switch result {
            case .success(let payload):
                let merged = accumulated.union(payload.workshopIds)
                if payload.nextStartIndex < payload.total {
                    self.fetchWorkshopFavorites(
                        startIndex: payload.nextStartIndex,
                        accumulated: merged,
                        generation: generation,
                        completion: completion
                    )
                } else {
                    self.workshopFavoriteIDs = merged
                    completion?(.success(merged))
                }
            case .failure(let error):
                completion?(.failure(error))
            }
        }
    }

    func fetchSubscriptionStates(workshopIds: [String], completion: @escaping (Result<[String: Bool], Error>) -> Void) {
        let ids = Array(Set(workshopIds)).filter { !$0.isEmpty }
        guard !ids.isEmpty else {
            completion(.success([:]))
            return
        }
        sendDecodableCommand(
            "checkSubscriptionStates",
            fields: ["workshopIds": ids],
            as: SubscriptionStatesPayload.self
        ) { result in
            completion(result.map { payload in
                Dictionary(uniqueKeysWithValues: payload.items.map { ($0.workshopId, $0.subscribed) })
            })
        }
    }

    func subscribe(workshopId: String, completion: @escaping (Result<Void, Error>) -> Void) {
        sendCommand("subscribe", fields: ["workshopId": workshopId]) { [weak self] success, message, errorCode in
            guard let self else { return }
            let result: Result<Void, Error> = success
                ? .success(())
                : .failure(self.requestError(code: errorCode, detail: message))
            self.updateOnMain { completion(result) }
        }
    }

    func unsubscribe(workshopId: String, completion: @escaping (Result<Void, Error>) -> Void) {
        sendCommand("unsubscribe", fields: ["workshopId": workshopId]) { [weak self] success, message, errorCode in
            guard let self else { return }
            let result: Result<Void, Error> = success
                ? .success(())
                : .failure(self.requestError(code: errorCode, detail: message))
            self.updateOnMain { completion(result) }
        }
    }

    func fetchComments(item: WorkshopItem, startIndex: Int, count: Int = 30, completion: @escaping (Result<WorkshopCommentPage, Error>) -> Void) {
        sendDecodableCommand(
            "getComments",
            fields: [
                "workshopId": item.publishedFileId,
                "creatorSteamId": item.creatorSteamId,
                "startIndex": max(0, startIndex),
                "count": min(50, max(1, count))
            ],
            as: CommentPagePayload.self
        ) { result in
            completion(result.map { payload in
                WorkshopCommentPage(
                    total: payload.total,
                    canPost: payload.canPost,
                    startIndex: payload.startIndex,
                    nextStartIndex: payload.nextStartIndex,
                    comments: payload.items.map { item in
                        WorkshopComment(
                            id: item.commentId,
                            authorSteamId: item.authorSteamId,
                            createdAt: Date(timeIntervalSince1970: item.timestamp),
                            text: item.text,
                            upvotes: item.upvotes,
                            isHidden: item.hidden
                        )
                    }
                )
            })
        }
    }

    func postComment(item: WorkshopItem, text: String, completion: @escaping (Result<Void, Error>) -> Void) {
        sendCommand("postComment", fields: [
            "workshopId": item.publishedFileId,
            "creatorSteamId": item.creatorSteamId,
            "text": text
        ]) { [weak self] success, message, errorCode in
            guard let self else { return }
            let result: Result<Void, Error> = success
                ? .success(())
                : .failure(self.requestError(code: errorCode, detail: message))
            self.updateOnMain { completion(result) }
        }
    }

    func shutdown() {
        DirectWorkshopService.shared.shutdown()
        ioQueue.sync {
            explicitShutdown = true
            cancelServiceRestartOnQueue()
            cancelRestoreRetry()
            cancelHealthCheckOnQueue()
            guard let process else { return }
            process.terminationHandler = nil
            sendCommandOnQueue("shutdown")
            try? input?.close()
            waitForExit(process, timeout: 1.2)
            if process.isRunning {
                process.terminate()
                waitForExit(process, timeout: 0.5)
            }
            if process.isRunning {
                let pid = process.processIdentifier
                if pid > 0 { Darwin.kill(pid, SIGKILL) }
                waitForExit(process, timeout: 0.3)
            }
            detachProcessIO(process)
            self.process = nil
            input = nil
            outputBuffer.removeAll(keepingCapacity: true)
            requestHandlers.removeAll()
            requestStartedAt.removeAll()
        }
    }

    private func startOnQueue() {
        guard !explicitShutdown, process?.isRunning != true else { return }
        if let process {
            handleTermination(process: process, status: process.terminationStatus, reason: process.terminationReason)
            restartRetryWorkItem?.cancel()
            restartRetryWorkItem = nil
        }
        guard let launch = serviceLaunchConfiguration() else {
            let message = L("Steam 服务组件不可用")
            failActiveDownloadsOnQueue(message)
            updateOnMain {
                self.isAvailable = false
                self.authenticationState = .unavailable(message)
            }
            return
        }
        let process = Process()
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.executableURL = launch.executableURL
        process.arguments = launch.arguments
        process.environment = launch.environment
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.terminationHandler = { [weak self] process in
            let status = process.terminationStatus
            let reason = process.terminationReason
            self?.ioQueue.async {
                self?.handleTermination(process: process, status: status, reason: reason)
            }
        }
        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self, weak process] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            self?.ioQueue.async {
                guard let self, self.process === process else { return }
                self.consumeOutput(data)
            }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            guard let text = String(data: data, encoding: .utf8) else { return }
            MirageLogService.shared.append(text, source: "steam-service")
        }
        do {
            let descriptor = stdinPipe.fileHandleForWriting.fileDescriptor
            let flags = fcntl(descriptor, F_GETFL)
            guard flags >= 0,
                  fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0,
                  fcntl(descriptor, F_SETNOSIGPIPE, 1) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            try process.run()
            self.process = process
            input = stdinPipe.fileHandleForWriting
            explicitShutdown = false
            updateOnMain {
                self.isAvailable = true
                self.authenticationState = .checking
            }
            sendCommandOnQueue("hello")
            restoreSessionOnQueue()
            scheduleHealthCheckOnQueue()
        } catch {
            detachProcessIO(process)
            let message = L("Steam 服务启动失败：%@", error.localizedDescription)
            failActiveDownloadsOnQueue(message)
            updateOnMain {
                self.isAvailable = false
                self.authenticationState = .unavailable(message)
            }
        }
    }

    private func serviceLaunchConfiguration() -> LaunchConfiguration? {
        if let configured = ProcessInfo.processInfo.environment["MIRAGE_STEAM_SERVICE_PATH"], !configured.isEmpty {
            let url = URL(fileURLWithPath: configured)
            if FileManager.default.isExecutableFile(atPath: url.path) {
                return LaunchConfiguration(executableURL: url, arguments: [], environment: nil)
            }
        }
        #if arch(arm64)
        let architecture = "arm64"
        #elseif arch(x86_64)
        let architecture = "x86_64"
        #else
        return nil
        #endif
        guard let root = Bundle.main.resourceURL?
            .appending(path: "SteamService/\(architecture)", directoryHint: .isDirectory) else { return nil }
        let singleFile = root.appending(path: "MirageSteamService")
        if FileManager.default.isExecutableFile(atPath: singleFile.path) {
            var environment = ProcessInfo.processInfo.environment
            environment["DOTNET_EnableDiagnostics"] = "0"
            return LaunchConfiguration(
                executableURL: singleFile,
                arguments: [],
                environment: environment
            )
        }
        let runtime = root.appending(path: "runtime", directoryHint: .isDirectory)
        let executable = runtime.appending(path: "dotnet")
        let assembly = root.appending(path: "app/MirageSteamService.dll")
        guard FileManager.default.isExecutableFile(atPath: executable.path),
              FileManager.default.fileExists(atPath: assembly.path) else { return nil }
        var environment = ProcessInfo.processInfo.environment
        environment["DOTNET_ROOT"] = runtime.path
        return LaunchConfiguration(
            executableURL: executable,
            arguments: [assembly.path],
            environment: environment
        )
    }

    private func restoreSessionOnQueue() {
        guard editorSessionRequested || !DirectWorkshopService.shared.requestsDirectMode else {
            updateOnMain { self.authenticationState = .needsAction(L("免登录下载已开启")) }
            return
        }
        let username = savedUsername
        guard !username.isEmpty else {
            updateOnMain {
                self.authenticationState = .needsAction(L("需要登录 Steam"))
                self.loginState = .idle
            }
            return
        }
        let token: String
        switch keychainRead(account: refreshTokenAccount(username)) {
        case .value(let value):
            token = value
        case .notFound:
            updateOnMain {
                self.authenticationState = .needsAction(L("需要登录 Steam"))
                self.loginState = .idle
            }
            return
        case .failure(let status):
            let message = L("无法读取保存的 Steam 会话：%@", keychainError(status).localizedDescription)
            updateOnMain {
                self.loginState = .failed(message)
                self.authenticationState = .unavailable(message)
            }
            return
        }
        restoringSession = true
        updateOnMain {
            self.loginState = .loggingIn
            self.authenticationState = .checking
        }
        sendCommandOnQueue("restoreSession", fields: [
            "username": username,
            "refreshToken": token,
            "loginId": loginID
        ]) { [weak self] success, message, errorCode in
            guard let self, !success else { return }
            self.restoringSession = false
            if self.scheduleRestoreRetryIfNeeded(code: errorCode) { return }
            self.failAuthenticationRequest(code: errorCode, detail: message)
        }
    }

    private func scheduleRestoreRetryIfNeeded(code: String?) -> Bool {
        guard code == "AUTH_SERVICE_TEMPORARY" || code == "CONNECTION_LOST",
              restoreRetryCount < 3 else { return false }
        let delays: [TimeInterval] = [1, 3, 8]
        let delay = delays[restoreRetryCount]
        restoreRetryCount += 1
        restoreRetryWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.restoreRetryWorkItem = nil
            self.restoreSessionOnQueue()
        }
        restoreRetryWorkItem = work
        ioQueue.asyncAfter(deadline: .now() + delay, execute: work)
        updateOnMain {
            self.loginState = .loggingIn
            self.authenticationState = .checking
        }
        return true
    }

    private func cancelRestoreRetry() {
        restoreRetryWorkItem?.cancel()
        restoreRetryWorkItem = nil
        restoreRetryCount = 0
    }

    private func scheduleServiceRestartOnQueue() {
        guard !explicitShutdown, restartRetryWorkItem == nil else { return }
        guard restartRetryCount < 6 else {
            let message = L("Steam 服务多次启动失败，请重试")
            failActiveDownloadsOnQueue(message)
            updateOnMain {
                self.loginState = .failed(message)
                self.authenticationState = .unavailable(message)
            }
            return
        }
        let delay = min(30.0, pow(2.0, Double(min(restartRetryCount, 5))))
        restartRetryCount += 1
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.restartRetryWorkItem = nil
            self.startOnQueue()
        }
        restartRetryWorkItem = work
        ioQueue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelServiceRestartOnQueue() {
        restartRetryWorkItem?.cancel()
        restartRetryWorkItem = nil
        restartRetryCount = 0
    }

    private func scheduleHealthCheckOnQueue(after delay: TimeInterval? = nil) {
        guard !explicitShutdown, process?.isRunning == true else { return }
        healthCheckWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.healthCheckWorkItem = nil
            self.runHealthCheckOnQueue()
        }
        healthCheckWorkItem = work
        ioQueue.asyncAfter(deadline: .now() + (delay ?? healthCheckInterval), execute: work)
    }

    private func cancelHealthCheckOnQueue() {
        healthCheckWorkItem?.cancel()
        healthCheckWorkItem = nil
        heartbeatRequestID = nil
        heartbeatSentAt = nil
    }

    private func runHealthCheckOnQueue() {
        guard !explicitShutdown, let process, process.isRunning else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let sentAt = heartbeatSentAt {
            if now - sentAt >= heartbeatTimeout {
                terminateUnresponsiveServiceOnQueue(process, reason: "heartbeat timeout")
                return
            }
            scheduleHealthCheckOnQueue(after: min(healthCheckInterval, heartbeatTimeout - (now - sentAt)))
            return
        }
        if let oldestRequest = requestStartedAt.values.min() {
            if now - max(oldestRequest, lastResponseAt) >= requestTimeout {
                terminateUnresponsiveServiceOnQueue(process, reason: "request timeout")
                return
            }
            scheduleHealthCheckOnQueue()
            return
        }
        sendHeartbeatOnQueue()
        scheduleHealthCheckOnQueue()
    }

    private func sendHeartbeatOnQueue() {
        guard process?.isRunning == true, let input else { return }
        let requestID = UUID().uuidString
        let payload: [String: Any] = ["command": "ping", "requestId": requestID]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
        heartbeatRequestID = requestID
        heartbeatSentAt = ProcessInfo.processInfo.systemUptime
        do {
            try writeToService(data + Data([0x0A]), input: input)
        } catch {
            heartbeatRequestID = nil
            heartbeatSentAt = nil
            if let process { terminateUnresponsiveServiceOnQueue(process, reason: "heartbeat write failed") }
        }
    }

    private func terminateUnresponsiveServiceOnQueue(_ process: Process, reason: String) {
        guard self.process === process else { return }
        cancelHealthCheckOnQueue()
        MirageLogService.shared.append("Steam service unresponsive: \(reason)", source: "steam-service")
        if process.isRunning {
            process.terminate()
            waitForExit(process, timeout: 0.5)
        }
        if process.isRunning {
            let pid = process.processIdentifier
            if pid > 0 { Darwin.kill(pid, SIGKILL) }
            waitForExit(process, timeout: 0.3)
        }
    }

    private func waitForExit(_ process: Process, timeout: TimeInterval) {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
            usleep(20_000)
        }
    }

    private func detachProcessIO(_ process: Process) {
        (process.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        (process.standardError as? Pipe)?.fileHandleForReading.readabilityHandler = nil
    }

    private func writeToService(_ data: Data, input: FileHandle) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 0.25
        try data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(input.fileDescriptor, base.advanced(by: offset), buffer.count - offset)
                if count > 0 {
                    offset += count
                } else if count < 0 && errno != EAGAIN && errno != EINTR {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                } else {
                    guard ProcessInfo.processInfo.systemUptime < deadline else {
                        throw POSIXError(.ETIMEDOUT)
                    }
                    usleep(5_000)
                }
            }
        }
    }

    private func sendCommand(_ command: String, fields: [String: Any] = [:], completion: ((Bool, String?, String?) -> Void)? = nil) {
        ioQueue.async { [weak self] in
            self?.sendCommandOnQueue(command, fields: fields, completion: completion)
        }
    }

    private func sendCommandOnQueue(_ command: String, fields: [String: Any] = [:], completion: ((Bool, String?, String?) -> Void)? = nil) {
        if DirectWorkshopService.shared.blocksSteamCommunity && Self.communityCommands.contains(command) {
            completion?(false, nil, "DIRECT_DOWNLOAD_ONLY")
            return
        }
        guard process?.isRunning == true, let input else {
            completion?(false, L("Steam 服务组件不可用"), nil)
            return
        }
        let requestId = UUID().uuidString
        var payload = fields.filter { !($0.value is NSNull) }
        payload["command"] = command
        payload["requestId"] = requestId
        if let completion {
            requestHandlers[requestId] = .basic(completion)
            requestStartedAt[requestId] = ProcessInfo.processInfo.systemUptime
        }
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              var line = String(data: data, encoding: .utf8) else {
            requestHandlers.removeValue(forKey: requestId)
            requestStartedAt.removeValue(forKey: requestId)
            completion?(false, L("Steam 服务请求无法编码"), nil)
            return
        }
        line.append("\n")
        do {
            try writeToService(Data(line.utf8), input: input)
        } catch {
            requestHandlers.removeValue(forKey: requestId)
            requestStartedAt.removeValue(forKey: requestId)
            completion?(false, error.localizedDescription, nil)
            if !explicitShutdown, let process { terminateUnresponsiveServiceOnQueue(process, reason: "command write failed") }
        }
    }

    private func sendDataCommand(_ command: String, fields: [String: Any] = [:], completion: @escaping (Bool, [String: Any]?, String?, String?) -> Void) {
        ioQueue.async { [weak self] in
            self?.sendDataCommandOnQueue(command, fields: fields, completion: completion)
        }
    }

    private func sendDataCommandOnQueue(_ command: String, fields: [String: Any] = [:], completion: @escaping (Bool, [String: Any]?, String?, String?) -> Void) {
        if DirectWorkshopService.shared.blocksSteamCommunity && Self.communityCommands.contains(command) {
            completion(false, nil, nil, "DIRECT_DOWNLOAD_ONLY")
            return
        }
        guard process?.isRunning == true, let input else {
            completion(false, nil, L("Steam 服务组件不可用"), nil)
            return
        }
        let requestId = UUID().uuidString
        var payload = fields.filter { !($0.value is NSNull) }
        payload["command"] = command
        payload["requestId"] = requestId
        requestHandlers[requestId] = .data(completion)
        requestStartedAt[requestId] = ProcessInfo.processInfo.systemUptime
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              var line = String(data: data, encoding: .utf8) else {
            requestHandlers.removeValue(forKey: requestId)
            requestStartedAt.removeValue(forKey: requestId)
            completion(false, nil, L("Steam 服务请求无法编码"), nil)
            return
        }
        line.append("\n")
        do {
            try writeToService(Data(line.utf8), input: input)
        } catch {
            requestHandlers.removeValue(forKey: requestId)
            requestStartedAt.removeValue(forKey: requestId)
            completion(false, nil, error.localizedDescription, nil)
            if !explicitShutdown, let process { terminateUnresponsiveServiceOnQueue(process, reason: "command write failed") }
        }
    }

    private func sendDecodableCommand<T: Decodable>(_ command: String, fields: [String: Any], as type: T.Type, completion: @escaping (Result<T, Error>) -> Void) {
        sendDataCommand(command, fields: fields) { [weak self] success, payload, message, errorCode in
            guard let self else { return }
            let result: Result<T, Error>
            if success {
                result = Result { try self.decodePayload(payload, as: type) }
            } else {
                result = .failure(self.requestError(code: errorCode, detail: message))
            }
            self.updateOnMain { completion(result) }
        }
    }

    private func decodePayload<T: Decodable>(_ payload: [String: Any]?, as type: T.Type) throws -> T {
        guard let payload,
              JSONSerialization.isValidJSONObject(payload) else {
            throw SteamServiceRequestError(code: "MALFORMED_RESPONSE", message: L("Steam 服务返回了无效数据"))
        }
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func consumeOutput(_ data: Data) {
        outputBuffer.append(data)
        while let newline = outputBuffer.firstIndex(of: 0x0A) {
            let line = outputBuffer[..<newline]
            outputBuffer.removeSubrange(...newline)
            guard !line.isEmpty,
                  let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            handleEvent(object)
        }
    }

    private func handleEvent(_ event: [String: Any]) {
        guard let type = event["type"] as? String else { return }
        switch type {
        case "hello":
            updateOnMain { self.isAvailable = true }
        case "pong":
            guard let requestID = event["requestId"] as? String,
                  requestID == heartbeatRequestID else { return }
            heartbeatRequestID = nil
            heartbeatSentAt = nil
        case "response":
            lastResponseAt = ProcessInfo.processInfo.systemUptime
            guard let requestId = event["requestId"] as? String,
                  let handler = requestHandlers.removeValue(forKey: requestId) else { return }
            requestStartedAt.removeValue(forKey: requestId)
            handler.finish(
                success: event["success"] as? Bool == true,
                data: event["data"] as? [String: Any],
                message: event["message"] as? String,
                errorCode: event["errorCode"] as? String
            )
        case "authState":
            handleAuthEvent(event)
        case "downloadState":
            if let transfer = editorTransfer, event["taskId"] as? String == transfer.id {
                if ["completed", "failed", "cancelled"].contains(event["state"] as? String ?? "") { editorTransfer = nil }
                updateOnMain { transfer.handler(event) }
            } else {
                handleDownloadEvent(event)
            }
        default:
            break
        }
    }

    private func handleAuthEvent(_ event: [String: Any]) {
        guard let state = event["state"] as? String else { return }
        let username = event["accountName"] as? String
        let steamId = event["steamId"] as? String ?? ""
        let detail = event["message"] as? String
        let errorCode = event["errorCode"] as? String
        switch state {
        case "connecting", "authenticating":
            updateOnMain {
                self.loginState = .loggingIn
                self.authenticationState = .checking
            }
        case "reconnecting":
            reconnectingSession = true
            updateOnMain {
                self.isLoggedIn = false
                self.steamId = ""
                self.loginState = .loggingIn
                self.authenticationState = .checking
            }
        case "qr":
            if let challenge = event["challengeUrl"] as? String {
                updateOnMain { self.loginState = .waitingForQR(challenge) }
            }
        case "waitingMobile":
            let canUseCode = errorCode != "GUARD_CODE_UNAVAILABLE"
            updateOnMain { self.loginState = .waitingForGuard(.mobileConfirm(canUseCode: canUseCode)) }
        case "mobileCode":
            updateOnMain { self.loginState = .waitingForGuard(.mobile) }
        case "emailCode":
            updateOnMain { self.loginState = .waitingForGuard(.email) }
        case "loggedIn":
            let resolvedUsername = username ?? savedUsername
            let wasRestoring = restoringSession
            let wasReconnecting = reconnectingSession
            let refreshTokenStatus: OSStatus
            if let token = event["refreshToken"] as? String, !token.isEmpty {
                refreshTokenStatus = setKeychainValue(
                    token, account: refreshTokenAccount(resolvedUsername))
            } else {
                refreshTokenStatus = (wasRestoring || wasReconnecting) ? errSecSuccess : errSecDecode
            }
            var auxiliaryStatus = errSecSuccess
            if let guardData = event["guardData"] as? String, !guardData.isEmpty {
                auxiliaryStatus = setKeychainValue(
                    guardData, account: guardDataAccount(resolvedUsername))
            }
            if refreshTokenStatus == errSecSuccess {
                savedUsername = resolvedUsername
            } else if !wasRestoring && !wasReconnecting {
                savedUsername = ""
            }
            let persistenceStatus = refreshTokenStatus == errSecSuccess
                ? auxiliaryStatus
                : refreshTokenStatus
            restoringSession = false
            reconnectingSession = false
            cancelRestoreRetry()
            restartRetryCount = 0
            resumeDownloadsOnQueue()
            updateOnMain {
                self.isLoggedIn = true
                self.accountName = resolvedUsername
                self.steamId = steamId
                self.loginState = .success
                if persistenceStatus == errSecSuccess {
                    self.authenticationState = .available(L("会话已验证"))
                } else {
                    self.authenticationState = .unavailable(
                        L("Steam 已登录，但无法保存会话：%@", self.keychainError(persistenceStatus).localizedDescription))
                }
                self.refreshWorkshopFavorites()
            }
        case "failed":
            var message = localizedError(code: errorCode, detail: detail)
            if restoringSession {
                restoringSession = false
                if scheduleRestoreRetryIfNeeded(code: errorCode) { return }
                if errorCode == "AUTH_FAILED" {
                    message = L("保存的 Steam 会话已失效，请重新登录")
                }
            }
            failActiveDownloadsOnQueue(message)
            updateOnMain {
                self.favoriteRefreshGeneration += 1
                self.isLoggedIn = false
                self.steamId = ""
                self.workshopFavoriteIDs = []
                self.loginState = .failed(message)
                self.authenticationState = .unavailable(message)
            }
        case "loggedOut":
            if errorCode == "AUTH_CANCELLED" { return }
            reconnectingSession = false
            let message: String
            if errorCode == "AUTH_FAILED" {
                message = L("保存的 Steam 会话已失效，请重新登录")
            } else {
                message = errorCode == nil && (detail?.isEmpty != false)
                ? L("需要登录 Steam")
                : localizedError(code: errorCode, detail: detail)
            }
            if errorCode != "CONNECTION_LOST" {
                failActiveDownloadsOnQueue(message)
            }
            updateOnMain {
                self.favoriteRefreshGeneration += 1
                self.isLoggedIn = false
                self.steamId = ""
                self.workshopFavoriteIDs = []
                self.loginState = .idle
                self.authenticationState = .needsAction(message)
            }
        default:
            break
        }
    }

    private func handleDownloadEvent(_ event: [String: Any]) {
        guard let taskId = event["taskId"] as? String,
              let state = event["state"] as? String,
              let handler = downloadHandlers[taskId] else { return }
        let next: DownloadState
        switch state {
        case "resolving":
            next = .resolving
        case "downloading":
            next = .downloading(DownloadProgress(
                receivedBytes: int64(event["receivedBytes"]),
                totalBytes: int64(event["totalBytes"]),
                bytesPerSecond: event["bytesPerSecond"] as? Double ?? 0,
                etaSeconds: event["etaSeconds"] as? Double
            ))
        case "validating":
            next = .validating
        case "completed":
            next = .completed
            downloadHandlers.removeValue(forKey: taskId)
            downloadWorkshopIDs.removeValue(forKey: taskId)
        case "cancelled":
            next = .failed(L("下载已取消"))
            downloadHandlers.removeValue(forKey: taskId)
            downloadWorkshopIDs.removeValue(forKey: taskId)
        case "failed":
            next = .failed(localizedError(code: event["errorCode"] as? String, detail: event["message"] as? String))
            downloadHandlers.removeValue(forKey: taskId)
            downloadWorkshopIDs.removeValue(forKey: taskId)
        default:
            return
        }
        updateOnMain { handler(next) }
    }

    private func handleTermination(process terminatedProcess: Process, status: Int32, reason: Process.TerminationReason) {
        guard process === terminatedProcess else { return }
        cancelHealthCheckOnQueue()
        detachProcessIO(terminatedProcess)
        process = nil
        input = nil
        outputBuffer.removeAll(keepingCapacity: true)
        cancelRestoreRetry()
        restoringSession = false
        let requests = Array(requestHandlers.values)
        requestHandlers.removeAll()
        requestStartedAt.removeAll()
        guard !explicitShutdown else { return }
        let reasonText: String
        let message: String
        switch reason {
        case .exit:
            reasonText = "exit"
            message = L("Steam 服务意外退出（状态 %@）", String(status))
        case .uncaughtSignal:
            reasonText = "uncaughtSignal"
            message = L("Steam 服务被信号终止（信号 %@）", String(status))
        @unknown default:
            reasonText = "unknown"
            message = L("Steam 服务意外退出（状态 %@）", String(status))
        }
        MirageLogService.shared.append(
            "Steam service terminated: reason=\(reasonText) status=\(status) message=\(message)",
            source: "steam-service"
        )
        for request in requests {
            request.finish(success: false, data: nil, message: L("Steam 服务连接已中断"), errorCode: "CONNECTION_LOST")
        }
        updateOnMain {
            self.favoriteRefreshGeneration += 1
            self.isAvailable = false
            self.isLoggedIn = false
            self.steamId = ""
            self.workshopFavoriteIDs = []
            self.loginState = .loggingIn
            self.authenticationState = .checking
            for handler in self.downloadHandlers.values { handler(.resolving) }
        }
        scheduleServiceRestartOnQueue()
    }

    private func failAuthenticationRequest(code: String?, detail: String?) {
        let message = localizedError(code: code, detail: detail)
        failActiveDownloadsOnQueue(message)
        updateOnMain {
            self.favoriteRefreshGeneration += 1
            self.isLoggedIn = false
            self.steamId = ""
            self.workshopFavoriteIDs = []
            self.loginState = .failed(message)
            self.authenticationState = .unavailable(message)
        }
    }

    private func failActiveDownloadsOnQueue(_ message: String) {
        if let transfer = editorTransfer {
            editorTransfer = nil
            updateOnMain { transfer.handler(["state": "failed", "message": message, "errorCode": "CONNECTION_LOST"]) }
        }
        let handlers = Array(downloadHandlers.values)
        downloadHandlers.removeAll()
        downloadWorkshopIDs.removeAll()
        updateOnMain {
            for handler in handlers {
                handler(.failed(message))
            }
        }
    }

    private func localizedError(code: String?, detail: String?) -> String {
        switch code {
        case "DIRECT_DOWNLOAD_ONLY": return L("免登录模式仅支持下载，请关闭此模式并登录 Steam 以使用社区功能")
        case "AUTH_FAILED": return L("Steam 登录失败，请检查账户信息或重新扫码")
        case "AUTH_SERVICE_TEMPORARY": return L("Steam 认证服务暂时未响应，请稍后重试")
        case "CONNECTION_LOST": return L("Steam 连接已中断")
        case "APP_INFO_UNAVAILABLE", "CONTENT_ACCESS_DENIED": return L("当前 Steam 账号无法访问 Wallpaper Engine 内容，请确认已拥有该应用")
        case "WORKSHOP_DETAILS_UNAVAILABLE": return L("Steam 未返回该创意工坊作品的有效信息")
        case "WRONG_APP": return L("该作品不属于 Wallpaper Engine 创意工坊")
        case "CONTENT_MANIFEST_MISSING", "WORKSHOP_DEPOT_MISSING", "MANIFEST_ACCESS_DENIED", "EMPTY_MANIFEST": return L("无法解析该创意工坊作品的下载内容")
        case "NO_CONTENT_SERVER", "MANIFEST_DOWNLOAD_FAILED", "CHUNK_DOWNLOAD_FAILED": return L("Steam 内容服务器下载失败，请稍后重试")
        case "VALIDATION_FAILED": return L("下载内容校验失败，请重试")
        case "PROJECT_JSON_MISSING": return L("下载内容中缺少 project.json")
        case "UNSAFE_PATH", "UNSUPPORTED_SYMLINK": return L("下载内容包含不安全的文件路径")
        case "NOT_AUTHENTICATED": return L("Steam 会话不可用，请重新登录")
        case "AUTH_CANCELLED": return L("登录已取消")
        case "DOWNLOAD_CANCELLED": return L("下载已取消")
        case "DOWNLOAD_INTERRUPTED": return L("下载意外中断，请重试")
        case "SUBSCRIPTIONS_UNAVAILABLE": return L("无法获取 Steam 已订阅作品")
        case "SUBSCRIPTION_STATUS_UNAVAILABLE": return L("无法确认 Steam 订阅状态")
        case "SUBSCRIBE_FAILED": return L("订阅失败，请稍后重试")
        case "UNSUBSCRIBE_FAILED": return L("取消订阅失败，请稍后重试")
        case "COMMENTS_UNAVAILABLE": return L("无法加载 Steam 评论")
        case "FAVORITES_UNAVAILABLE": return L("无法加载 Steam 创意工坊收藏")
        case "FAVORITE_ADD_FAILED": return L("收藏失败，请稍后重试")
        case "FAVORITE_REMOVE_FAILED": return L("取消收藏失败，请稍后重试")
        case "FAVORITE_SESSION_FAILED": return L("无法建立 Steam 收藏会话，请重新登录")
        case "COMMENT_POST_FAILED": return L("评论发布失败，请稍后重试")
        case "INVALID_WORKSHOP_ID", "INVALID_COMMENT_REQUEST": return L("创意工坊作品信息无效")
        case "STEAM_REQUEST_FAILED": return L("Steam 未完成该请求，请稍后重试")
        default:
            if let detail, !detail.isEmpty { return L("Steam 服务错误：%@", detail) }
            return L("Steam 服务操作失败")
        }
    }

    private func requestError(code: String?, detail: String?) -> SteamServiceRequestError {
        SteamServiceRequestError(code: code, message: localizedError(code: code, detail: detail))
    }

    private func int64(_ value: Any?) -> Int64 {
        if let number = value as? NSNumber { return number.int64Value }
        return 0
    }

    private func updateOnMain(_ block: @escaping () -> Void) {
        DispatchQueue.main.async(execute: block)
    }

    private static func loadLoginID(forKey key: String) -> UInt32 {
        if let number = UserDefaults.standard.object(forKey: key) as? NSNumber,
           number.uint32Value != 0 {
            return number.uint32Value
        }
        let value = UInt32.random(in: 1...UInt32.max)
        UserDefaults.standard.set(Int(value), forKey: key)
        return value
    }

    private func refreshTokenAccount(_ username: String) -> String { "refresh-token:\(username.lowercased())" }
    private func guardDataAccount(_ username: String) -> String { "guard-data:\(username.lowercased())" }

    private enum KeychainRead {
        case value(String)
        case notFound
        case failure(OSStatus)
    }

    private func keychainValue(account: String) -> String? {
        guard case .value(let value) = keychainRead(account: account) else { return nil }
        return value
    }

    private func keychainRead(account: String) -> KeychainRead {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return .notFound }
        guard status == errSecSuccess else { return .failure(status) }
        guard let data = result as? Data,
              let value = String(data: data, encoding: .utf8), !value.isEmpty else {
            return .failure(errSecDecode)
        }
        return .value(value)
    }

    private func setKeychainValue(_ value: String, account: String) -> OSStatus {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var item = query
            item.merge(attributes) { _, new in new }
            return SecItemAdd(item as CFDictionary, nil)
        }
        return updateStatus
    }

    private func deleteKeychainValue(account: String) -> OSStatus {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account
        ]
        return SecItemDelete(query as CFDictionary)
    }

    private func keychainError(_ status: OSStatus) -> NSError {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? L("钥匙串错误 %@", String(status))
        return NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
            NSLocalizedDescriptionKey: message
        ])
    }
}
