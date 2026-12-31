#if canImport(WatchConnectivity)
import Foundation
import OSLog
import WatchConnectivity
#if os(iOS)
import UIKit
#endif

/// Real Apple `WCSession` transport shared by both iOS and watchOS targets.
final class WCSessionTransport: NSObject, WatchConnectivityTransport, @unchecked Sendable {
    private let logger = Logger(subsystem: "com.zhouwei.shouxia", category: "watch-sync")
    private let lock = NSLock()
    private var eventHandler: (@Sendable (WatchTransportEvent) -> Void)?
    private var requestHandler: (@Sendable (WatchWireDictionary) async -> WatchWireDictionary?)?
    private var userInfoHandler: (@Sendable (WatchWireDictionary) async -> Void)?
    private var applicationContextHandler: (@Sendable (WatchWireDictionary) async -> Void)?
    private var activatedOnce = false
    private var pendingReactivation = false
    private var activeDeliveryCount = 0
    private var activationWaiters: [WatchVoidContinuationGuard] = []
    private var drainWaiters: [WatchVoidContinuationGuard] = []

    override init() {
        super.init()
    }

    private var session: WCSession? {
        WCSession.isSupported() ? WCSession.default : nil
    }

    var connectionState: WatchConnectionState {
        guard let session else { return .unsupported }
        return Self.mapState(from: session, error: nil)
    }

    var receivedApplicationContext: WatchWireDictionary? {
        guard let session else { return nil }
        let context = session.receivedApplicationContext
        return context.isEmpty ? nil : WatchWireDictionary(context)
    }

    func setEventHandler(_ handler: @escaping @Sendable (WatchTransportEvent) -> Void) {
        lock.withLock {
            eventHandler = handler
        }
    }

    func setRequestHandler(
        _ handler: @escaping @Sendable (WatchWireDictionary) async -> WatchWireDictionary?
    ) {
        lock.withLock {
            requestHandler = handler
        }
    }

    func setUserInfoHandler(_ handler: @escaping @Sendable (WatchWireDictionary) async -> Void) {
        lock.withLock {
            userInfoHandler = handler
        }
    }

    func setApplicationContextHandler(_ handler: @escaping @Sendable (WatchWireDictionary) async -> Void) {
        lock.withLock {
            applicationContextHandler = handler
        }
    }

    func activate() {
        guard let session else {
            emit(.stateChanged(.unsupported))
            resumeActivationWaiters()
            return
        }
        let action = lock.withLock { () -> Int in
            session.delegate = self
            if session.activationState == .activated {
                activatedOnce = true
                return 0
            }
            if activatedOnce && !pendingReactivation {
                return 1
            }
            activatedOnce = true
            return 2
        }
        switch action {
        case 0:
            emit(.stateChanged(Self.mapState(from: session, error: nil)))
            resumeActivationWaiters()
        case 1:
            // Activation is already in flight; delegate callback will emit final state.
            break
        default:
            emit(.stateChanged(.connecting))
            session.activate()
        }
    }

    func waitForActivation(timeoutNanoseconds: UInt64 = 2_000_000_000) async {
        guard let session else { return }
        if session.activationState == .activated { return }
        activate()
        if session.activationState == .activated { return }

        await withCheckedContinuation { continuation in
            let guardBox = WatchVoidContinuationGuard(continuation)
            let alreadyDone = lock.withLock { () -> Bool in
                if session.activationState == .activated {
                    return true
                }
                activationWaiters.append(guardBox)
                return false
            }
            if alreadyDone {
                guardBox.resume()
                return
            }
            Task {
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                guardBox.resume()
            }
        }
    }

    #if os(watchOS)
    /// Waits until `WCSession` is activated, `hasContentPending` is `false`, and all tracked
    /// async delegate deliveries have completed (bounded by `timeoutNanoseconds`).
    func waitUntilBackgroundDeliveriesComplete(timeoutNanoseconds: UInt64 = 10_000_000_000) async {
        guard let session else { return }
        activate()

        let deadline = Date().addingTimeInterval(Double(timeoutNanoseconds) / 1_000_000_000)
        let activationObs = session.observe(\.activationState, options: [.new]) { [weak self] _, _ in
            self?.notifyDrainWaiters()
        }
        let pendingObs = session.observe(\.hasContentPending, options: [.new]) { [weak self] _, _ in
            self?.notifyDrainWaiters()
        }
        defer {
            activationObs.invalidate()
            pendingObs.invalidate()
        }

        while Date() < deadline {
            let isQuiescent = lock.withLock {
                session.activationState == .activated
                    && !session.hasContentPending
                    && activeDeliveryCount == 0
            }
            if isQuiescent {
                // Brief settle window so any delegate callback dispatched concurrently with
                // `hasContentPending` flipping to `false` registers before we complete the task.
                try? await Task.sleep(nanoseconds: 150_000_000)
                let stillQuiescent = lock.withLock {
                    session.activationState == .activated
                        && !session.hasContentPending
                        && activeDeliveryCount == 0
                }
                if stillQuiescent {
                    return
                }
                continue
            }

            let remaining = max(0.05, deadline.timeIntervalSinceNow)
            let waitNanos = UInt64(min(remaining, 0.5) * 1_000_000_000)
            await waitForDrainSignal(maxNanoseconds: waitNanos)
        }
    }
    #endif

    func updateApplicationContext(_ context: WatchWireDictionary) throws {
        guard let session else { throw WatchTransportError.unsupported }
        guard session.activationState == .activated else {
            throw WatchTransportError.sessionNotActivated
        }
        #if os(iOS)
        guard session.isPaired else {
            throw WatchTransportError.counterpartUnavailable
        }
        #endif
        do {
            try session.updateApplicationContext(context.storage)
        } catch {
            let description = Self.describeWCError(error)
            #if os(iOS)
            logger.error("WCSession updateApplicationContext failed: \(description, privacy: .public) (paired=\(session.isPaired), installed=\(session.isWatchAppInstalled), reachable=\(session.isReachable))")
            #else
            logger.error("WCSession updateApplicationContext failed: \(description, privacy: .public) (reachable=\(session.isReachable))")
            #endif
            throw error
        }
    }

    func sendMessage(_ message: WatchWireDictionary) async throws -> WatchWireDictionary? {
        guard let session else { throw WatchTransportError.unsupported }
        guard session.activationState == .activated else {
            throw WatchTransportError.sessionNotActivated
        }
        guard session.isReachable else {
            throw WatchTransportError.notReachable
        }

        return try await withCheckedThrowingContinuation { continuation in
            let guardBox = WatchMessageContinuationGuard(continuation)
            let timeoutTask = Task {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guardBox.resume(throwing: WatchTransportError.sendFailed("等待 iPhone 响应超时"))
            }

            session.sendMessage(
                message.storage,
                replyHandler: { reply in
                    timeoutTask.cancel()
                    guardBox.resume(returning: reply.isEmpty ? nil : WatchWireDictionary(reply))
                },
                errorHandler: { [logger] error in
                    timeoutTask.cancel()
                    let description = Self.describeWCError(error)
                    logger.error("WCSession sendMessage failed: \(description, privacy: .public)")
                    guardBox.resume(throwing: WatchTransportError.sendFailed(description))
                }
            )
        }
    }

    private static func describeWCError(_ error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == WCErrorDomain, let code = WCError.Code(rawValue: nsError.code) {
            switch code {
            case .notReachable:
                return "对方暂不可达(7007)"
            case .sessionNotActivated:
                return "会话未激活(7004)"
            case .deviceNotPaired:
                return "设备未配对(7005)"
            case .watchAppNotInstalled:
                return "未安装手表端(7006)"
            case .messageReplyFailed:
                return "iPhone 回复失败(7011)"
            case .messageReplyTimedOut:
                return "iPhone 响应超时(7012)"
            case .deliveryFailed:
                return "通道投递失败(7014)"
            case .payloadTooLarge:
                return "数据超出限制(7009)"
            default:
                return "WCError(\(nsError.code))"
            }
        }
        return error.localizedDescription
    }

    func sendOneWayMessage(_ message: WatchWireDictionary) {
        sendOneWayMessage(message, allowRetry: true)
    }

    private func sendOneWayMessage(_ message: WatchWireDictionary, allowRetry: Bool) {
        guard let session,
              session.activationState == .activated,
              session.isReachable
        else {
            return
        }
        session.sendMessage(message.storage, replyHandler: nil) { [weak self, logger] error in
            let description = Self.describeWCError(error)
            logger.debug("One-way Watch message failed: \(description, privacy: .public)")
            guard allowRetry, let self else { return }
            Task {
                try? await Task.sleep(nanoseconds: 400_000_000)
                self.sendOneWayMessage(message, allowRetry: false)
            }
        }
    }

    func transferUserInfo(_ userInfo: WatchWireDictionary, deduplicatingOperationID: UUID?) throws {
        guard let session else { throw WatchTransportError.unsupported }
        guard session.activationState == .activated else {
            throw WatchTransportError.sessionNotActivated
        }
        #if os(iOS)
        guard session.isPaired else {
            throw WatchTransportError.counterpartUnavailable
        }
        #endif

        if let operationID = deduplicatingOperationID {
            let alreadyQueued = session.outstandingUserInfoTransfers.contains { transfer in
                transfer.isTransferring && WatchSyncCodec.operationID(in: transfer.userInfo) == operationID
            }
            if alreadyQueued {
                return
            }
        } else if let kind = WatchSyncCodec.envelopeKind(in: userInfo.storage) {
            switch kind {
            case .syncRequest:
                let alreadyQueued = session.outstandingUserInfoTransfers.contains { transfer in
                    transfer.isTransferring && WatchSyncCodec.envelopeKind(in: transfer.userInfo) == .syncRequest
                }
                if alreadyQueued {
                    return
                }
            case .snapshotMessage:
                for transfer in session.outstandingUserInfoTransfers where transfer.isTransferring {
                    if WatchSyncCodec.envelopeKind(in: transfer.userInfo) == .snapshotMessage {
                        transfer.cancel()
                    }
                }
            case .operation, .operationAck, .applicationContext:
                break
            }
        }
        _ = session.transferUserInfo(userInfo.storage)
    }

    private func emit(_ event: WatchTransportEvent) {
        let handler = lock.withLock { eventHandler }
        handler?(event)
    }

    private func currentRequestHandler() -> (@Sendable (WatchWireDictionary) async -> WatchWireDictionary?)? {
        lock.withLock { requestHandler }
    }

    private func currentUserInfoHandler() -> (@Sendable (WatchWireDictionary) async -> Void)? {
        lock.withLock { userInfoHandler }
    }

    private func currentApplicationContextHandler() -> (@Sendable (WatchWireDictionary) async -> Void)? {
        lock.withLock { applicationContextHandler }
    }

    private func runTrackedDelivery(_ work: @escaping @Sendable () async -> Void) {
        lock.withLock { activeDeliveryCount += 1 }
        Task { [weak self] in
            defer { self?.finishTrackedDelivery() }
            await work()
        }
    }

    private func finishTrackedDelivery() {
        let waiters = lock.withLock { () -> [WatchVoidContinuationGuard] in
            activeDeliveryCount = max(0, activeDeliveryCount - 1)
            let list = drainWaiters
            drainWaiters.removeAll()
            return list
        }
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func notifyDrainWaiters() {
        let waiters = lock.withLock { () -> [WatchVoidContinuationGuard] in
            let list = drainWaiters
            drainWaiters.removeAll()
            return list
        }
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func resumeActivationWaiters() {
        let waiters = lock.withLock { () -> [WatchVoidContinuationGuard] in
            let list = activationWaiters
            activationWaiters.removeAll()
            return list
        }
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func waitForDrainSignal(maxNanoseconds: UInt64) async {
        await withCheckedContinuation { continuation in
            let guardBox = WatchVoidContinuationGuard(continuation)
            lock.withLock {
                drainWaiters.append(guardBox)
            }
            Task {
                try? await Task.sleep(nanoseconds: maxNanoseconds)
                guardBox.resume()
            }
        }
    }

    private static func mapState(from session: WCSession, error: Error?) -> WatchConnectionState {
        if let error {
            return .error(error.localizedDescription)
        }
        switch session.activationState {
        case .notActivated, .inactive:
            return .inactive
        case .activated:
            // Reachability proves the counterpart app is live right now even if iOS transiently
            // reports stale `isWatchAppInstalled == false` (multi-Watch / post-Airplane-Mode).
            if session.isReachable {
                return .connectedReachable
            }
            #if os(iOS)
            if !session.isPaired {
                return .notPaired
            }
            if !session.isWatchAppInstalled {
                return .watchAppNotInstalled
            }
            #endif
            return .connectedBackground
        @unknown default:
            return .inactive
        }
    }
}

extension WCSessionTransport: WCSessionDelegate {
    func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        if let error {
            logger.error("WCSession activation failed: \(error.localizedDescription, privacy: .public)")
        }
        let wasReactivating = lock.withLock { () -> Bool in
            guard pendingReactivation else { return false }
            if activationState == .activated {
                pendingReactivation = false
                return true
            }
            return false
        }
        emit(.stateChanged(Self.mapState(from: session, error: error)))
        if wasReactivating {
            emit(.sessionReactivated)
        }
        let context = session.receivedApplicationContext
        if !context.isEmpty {
            let wire = WatchWireDictionary(context)
            if let handler = currentApplicationContextHandler() {
                runTrackedDelivery {
                    await handler(wire)
                }
            } else {
                emit(.receivedApplicationContext(wire))
            }
        }
        resumeActivationWaiters()
        notifyDrainWaiters()
    }

    #if os(iOS)
    func sessionDidBecomeInactive(_ session: WCSession) {
        emit(.stateChanged(.inactive))
    }

    func sessionDidDeactivate(_ session: WCSession) {
        lock.withLock {
            pendingReactivation = true
        }
        emit(.stateChanged(.connecting))
        session.activate()
    }

    func sessionWatchStateDidChange(_ session: WCSession) {
        logger.debug("WCSession watch state changed: paired=\(session.isPaired), installed=\(session.isWatchAppInstalled), reachable=\(session.isReachable), activation=\(session.activationState.rawValue)")
        emit(.stateChanged(Self.mapState(from: session, error: nil)))
    }
    #endif

    func sessionReachabilityDidChange(_ session: WCSession) {
        emit(.stateChanged(Self.mapState(from: session, error: nil)))
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard !applicationContext.isEmpty else { return }
        let wire = WatchWireDictionary(applicationContext)
        if let handler = currentApplicationContextHandler() {
            runTrackedDelivery {
                await handler(wire)
            }
            return
        }
        emit(.receivedApplicationContext(wire))
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard !message.isEmpty else { return }
        emit(.receivedMessage(WatchWireDictionary(message)))
    }

    func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        let wire = WatchWireDictionary(message)
        guard let handler = currentRequestHandler() else {
            emit(.receivedMessage(wire))
            replyHandler([:])
            return
        }
        let replyBox = WatchReplyHandlerBox(replyHandler)
        Task {
            #if os(iOS)
            let bgToken = await MainActor.run { () -> UIBackgroundTaskIdentifier in
                UIApplication.shared.beginBackgroundTask(withName: "ShouxiaWatchSyncReply")
            }
            defer {
                if bgToken != .invalid {
                    Task { @MainActor in
                        UIApplication.shared.endBackgroundTask(bgToken)
                    }
                }
            }
            #endif
            let reply = await handler(wire)
            replyBox.invoke(reply?.storage ?? [:])
        }
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        guard !userInfo.isEmpty else { return }
        let wire = WatchWireDictionary(userInfo)
        if let handler = currentUserInfoHandler() {
            runTrackedDelivery {
                #if os(iOS)
                let bgToken = await MainActor.run { () -> UIBackgroundTaskIdentifier in
                    UIApplication.shared.beginBackgroundTask(withName: "ShouxiaWatchUserInfo")
                }
                defer {
                    if bgToken != .invalid {
                        Task { @MainActor in
                            UIApplication.shared.endBackgroundTask(bgToken)
                        }
                    }
                }
                #endif
                await handler(wire)
            }
            return
        }
        emit(.receivedUserInfo(wire))
    }

    func session(_ session: WCSession, didFinish userInfoTransfer: WCSessionUserInfoTransfer, error: Error?) {
        guard let error else { return }
        logger.error("WCSession userInfo transfer failed: \(error.localizedDescription, privacy: .public)")
        let opID = WatchSyncCodec.operationID(in: userInfoTransfer.userInfo)
        emit(.userInfoTransferFailed(operationID: opID, errorMessage: error.localizedDescription))
    }
}

private final class WatchReplyHandlerBox: @unchecked Sendable {
    private let handler: ([String: Any]) -> Void

    init(_ handler: @escaping ([String: Any]) -> Void) {
        self.handler = handler
    }

    func invoke(_ dictionary: [String: Any]) {
        handler(dictionary)
    }
}

private final class WatchMessageContinuationGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<WatchWireDictionary?, Error>?

    init(_ continuation: CheckedContinuation<WatchWireDictionary?, Error>) {
        self.continuation = continuation
    }

    func resume(returning value: WatchWireDictionary?) {
        let target = lock.withLock { () -> CheckedContinuation<WatchWireDictionary?, Error>? in
            defer { continuation = nil }
            return continuation
        }
        target?.resume(returning: value)
    }

    func resume(throwing error: Error) {
        let target = lock.withLock { () -> CheckedContinuation<WatchWireDictionary?, Error>? in
            defer { continuation = nil }
            return continuation
        }
        target?.resume(throwing: error)
    }
}

private final class WatchVoidContinuationGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func resume() {
        let target = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            defer { continuation = nil }
            return continuation
        }
        target?.resume()
    }
}
#endif
