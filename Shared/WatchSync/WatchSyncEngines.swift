import Foundation

/// Access under the transport lock. A completed attempt, including a failure,
/// must never block the next explicit activation.
struct WatchActivationGate {
    enum Action { case alreadyActive, wait, start }
    private(set) var inFlight = false

    mutating func begin(isActive: Bool) -> Action {
        if isActive { return .alreadyActive }
        guard !inFlight else { return .wait }
        inFlight = true
        return .start
    }

    mutating func complete() {
        inFlight = false
    }
}

enum WatchConnectionState: Equatable, Sendable {
    case unsupported
    case notPaired
    case watchAppNotInstalled
    case inactive
    case connecting
    case connectedReachable
    case connectedBackground
    case error(String)

    var isActivated: Bool {
        switch self {
        case .connectedReachable, .connectedBackground:
            true
        case .unsupported, .notPaired, .watchAppNotInstalled, .inactive, .connecting, .error:
            false
        }
    }

    /// True when `WCSession` is activated and paired, even if iOS transiently reports
    /// `isWatchAppInstalled == false` (a known multi-Watch / post-Airplane-Mode WCSession quirk).
    var canAttemptTransport: Bool {
        switch self {
        case .connectedReachable, .connectedBackground, .watchAppNotInstalled:
            true
        case .unsupported, .notPaired, .inactive, .connecting, .error:
            false
        }
    }

    var isReachable: Bool {
        self == .connectedReachable
    }

    var shortStatusText: String {
        switch self {
        case .unsupported: "不支持连接"
        case .notPaired: "未配对"
        case .watchAppNotInstalled: "未安装手表端"
        case .inactive: "未连接"
        case .connecting: "正在连接"
        case .connectedReachable: "已连接 iPhone"
        case .connectedBackground: "后台可同步"
        case .error: "连接异常"
        }
    }
}

enum WatchTransportError: Error, Equatable, Sendable {
    case unsupported
    case sessionNotActivated
    case counterpartUnavailable
    case notReachable
    case encodingFailed
    case sendFailed(String)
}

/// Sendable wrapper for Property-List dictionaries carried across WatchConnectivity.
struct WatchWireDictionary: @unchecked Sendable {
    let storage: [String: Any]

    init(_ storage: [String: Any]) {
        self.storage = storage
    }
}

/// Events emitted by a `WatchConnectivityTransport` implementation.
enum WatchTransportEvent: Sendable {
    case stateChanged(WatchConnectionState)
    case sessionReactivated
    case receivedApplicationContext(WatchWireDictionary)
    case receivedMessage(WatchWireDictionary)
    case receivedUserInfo(WatchWireDictionary)
    case userInfoTransferFailed(operationID: UUID?, errorMessage: String)
}

/// Platform-neutral abstraction over `WCSession`.
/// Strictly separates the three WatchConnectivity channels:
/// 1. `sendMessage` / `sendOneWayMessage`: low-latency fast path when reachable.
/// 2. `transferUserInfo`: guaranteed background event queue (operations & acks).
/// 3. `updateApplicationContext`: latest complete state snapshot with `revision`.
protocol WatchConnectivityTransport: AnyObject, Sendable {
    var connectionState: WatchConnectionState { get }
    var receivedApplicationContext: WatchWireDictionary? { get }

    func setEventHandler(_ handler: @escaping @Sendable (WatchTransportEvent) -> Void)
    func setRequestHandler(
        _ handler: @escaping @Sendable (WatchWireDictionary) async -> WatchWireDictionary?
    )
    func setUserInfoHandler(_ handler: @escaping @Sendable (WatchWireDictionary) async -> Void)
    func setApplicationContextHandler(_ handler: @escaping @Sendable (WatchWireDictionary) async -> Void)

    func activate()
    func waitForActivation(timeoutNanoseconds: UInt64) async
    func updateApplicationContext(_ context: WatchWireDictionary) throws
    func sendMessage(_ message: WatchWireDictionary) async throws -> WatchWireDictionary?
    func sendOneWayMessage(_ message: WatchWireDictionary)
    func transferUserInfo(_ userInfo: WatchWireDictionary, deduplicatingOperationID: UUID?) throws
}

extension WatchConnectivityTransport {
    func setUserInfoHandler(_ handler: @escaping @Sendable (WatchWireDictionary) async -> Void) {}
    func setApplicationContextHandler(_ handler: @escaping @Sendable (WatchWireDictionary) async -> Void) {}
    func waitForActivation(timeoutNanoseconds: UInt64) async {}

    func sendOneWayMessage(_ message: WatchWireDictionary) {
        Task {
            _ = try? await sendMessage(message)
        }
    }
}

// MARK: - Event-Driven Sync Triggers & View State

enum WatchSyncTrigger: Equatable, Sendable {
    case appLaunch
    case becameActive
    case returnedFromInactive
    case reachabilityRestored
    case userRefresh
}

enum WatchSyncPhase: Equatable, Sendable {
    case neverSynced
    case syncing
    case synced(Date)
    case offlineCached(Date)
    case pendingUpload(count: Int, lastSyncedAt: Date?)
    case sourceUnavailable
    /// Reserved exclusively for genuine storage/persistence failures requiring user awareness.
    /// Background transport delays NEVER enter `.failed`.
    case failed(message: String, lastSyncedAt: Date?)
}

struct WatchStatusNotice: Equatable, Sendable {
    enum Tone: Equatable, Sendable {
        case info
        case conflict
        case error
    }

    let id: UUID
    let tone: Tone
    let message: String

    init(id: UUID = UUID(), tone: Tone, message: String) {
        self.id = id
        self.tone = tone
        self.message = message
    }
}

struct WatchClientState: Equatable, Sendable {
    let sequence: UInt64
    let connectionState: WatchConnectionState
    let localState: WatchLocalSyncState
    let syncPhase: WatchSyncPhase
    let isRefreshing: Bool
    let notice: WatchStatusNotice?

    var snapshot: WatchSyncSnapshot? {
        localState.remoteSnapshot
    }

    var pendingOperations: [WatchPickupOperation] {
        localState.pendingOperations
    }

    var pendingOperationRecordIDs: Set<UUID> {
        Set(localState.pendingOperations.map(\.recordID))
    }

    func merged(sortedBy order: WatchPickupSortOrder) -> WatchMergedViewState {
        WatchStateMerger.merge(state: localState, sortOrder: order)
    }

    func displayedPendingItems(sortedBy order: WatchPickupSortOrder) -> [WatchPickupItem] {
        merged(sortedBy: order).displayedPendingItems
    }

    var completedCount: Int {
        merged(sortedBy: .newestFirst).completedCount
    }

    var handedOffCount: Int {
        merged(sortedBy: .newestFirst).handedOffCount
    }

    var lastSyncedAt: Date? {
        localState.lastSyncedAt ?? localState.remoteSnapshot?.generatedAt
    }

    var knownRemoteRevision: Int {
        localState.knownRemoteRevision
    }
}

/// Local-first, event-driven Watch synchronization engine with eventual consistency.
/// - Local state (`Remote Snapshot + Pending Operations + Tombstones`) is authoritative for UI rendering.
/// - User operations persist locally FIRST and update UI immediately without awaiting iPhone.
/// - `sendMessage` is an optional fast path; `transferUserInfo` guarantees background delivery.
/// - `updateApplicationContext` delivers state snapshots with `revision` monotonicity.
/// - Background sync latency never shows error banners; transient hints clear automatically on convergence.
actor WatchSyncClientEngine {
    private let localStore: WatchLocalSyncStore
    private let transport: WatchConnectivityTransport
    private let onStateChange: @Sendable (WatchClientState) -> Void
    private let onWidgetStateChange: (@Sendable (WatchLocalSyncState) -> Void)?
    private let fastPullCooldown: TimeInterval

    private var connectionState: WatchConnectionState
    private var localState: WatchLocalSyncState = .empty
    private var isSyncing = false
    private var persistenceError: String?
    private var notice: WatchStatusNotice?
    private var inFlightOperationIDs: Set<UUID> = []
    private var shownConflictOperationIDs: Set<UUID> = []
    private var hasLoadedLocalState = false
    private var isStarted = false
    private var lastFastPullAttemptAt: Date?
    private var stateSequence: UInt64 = 0
    private var lastNotifiedWidgetSnapshot: WatchWidgetSnapshot?

    init(
        localStore: WatchLocalSyncStore = WatchLocalSyncStore(),
        transport: WatchConnectivityTransport,
        fastPullCooldown: TimeInterval = 0.5,
        onStateChange: @escaping @Sendable (WatchClientState) -> Void = { _ in },
        onWidgetStateChange: (@Sendable (WatchLocalSyncState) -> Void)? = nil
    ) {
        self.localStore = localStore
        self.transport = transport
        self.fastPullCooldown = fastPullCooldown
        // Avoid synchronous WCSession XPC during Watch app init; read state asynchronously in start().
        self.connectionState = .inactive
        self.onStateChange = onStateChange
        self.onWidgetStateChange = onWidgetStateChange
    }

    /// Synchronously installs transport callbacks and activates `WCSession` so cold background
    /// launches (`WKWatchConnectivityRefreshBackgroundTask`) never miss incoming payloads.
    nonisolated func activateTransportSynchronously() {
        transport.setEventHandler { [weak self] event in
            guard let self else { return }
            Task {
                await self.handleTransportEvent(event)
            }
        }
        transport.setApplicationContextHandler { [weak self] context in
            guard let self else { return }
            await self.receiveApplicationContext(context)
        }
        transport.setUserInfoHandler { [weak self] userInfo in
            guard let self else { return }
            await self.receiveUserInfo(userInfo)
        }
        transport.activate()
    }

    func currentState() async -> WatchClientState {
        await ensureLocalStateLoaded()
        return buildState()
    }

    func start() async {
        await ensureLocalStateLoaded()
        guard !isStarted else {
            emitState()
            return
        }
        isStarted = true
        emitState()

        connectionState = transport.connectionState
        activateTransportSynchronously()

        if let cachedContext = transport.receivedApplicationContext {
            await applyApplicationContext(cachedContext)
        }

        emitState()
        await handleTrigger(.appLaunch)
    }

    /// Awaited directly by tracked `WCSessionDelegate.didReceiveApplicationContext` deliveries.
    func receiveApplicationContext(_ context: WatchWireDictionary) async {
        await ensureLocalStateLoaded()
        connectionState = transport.connectionState
        await applyApplicationContext(context)
    }

    /// Awaited directly by tracked `WCSessionDelegate.didReceiveUserInfo` deliveries.
    func receiveUserInfo(_ userInfo: WatchWireDictionary) async {
        await ensureLocalStateLoaded()
        connectionState = transport.connectionState
        await processIncomingPayload(userInfo)
    }

    /// Reconciles cached applicationContext and flushes queued Watch operations during a
    /// `WKWatchConnectivityRefreshBackgroundTask`, returning the converged local state for widget publishing.
    @discardableResult
    func syncForBackgroundRefresh() async -> WatchLocalSyncState {
        await ensureLocalStateLoaded()
        connectionState = transport.connectionState
        if let cachedContext = transport.receivedApplicationContext {
            await applyApplicationContext(cachedContext)
        }
        if !localState.pendingOperations.isEmpty, connectionState.isActivated {
            await flushPendingOperations()
        }
        emitState()
        return localState
    }

    private func ensureLocalStateLoaded() async {
        guard !hasLoadedLocalState else { return }
        // The store serializes and caches the initial read. Another caller may
        // finish first and apply a newer snapshot while this actor is suspended.
        let initial = await localStore.load()
        guard !hasLoadedLocalState else { return }
        localState = initial
        hasLoadedLocalState = true
    }

    func handleBecameActive(fromInactive: Bool = false) async {
        await ensureLocalStateLoaded()
        connectionState = transport.connectionState
        if let cachedContext = transport.receivedApplicationContext {
            await applyApplicationContext(cachedContext)
        }
        emitState()
        await handleTrigger(fromInactive ? .returnedFromInactive : .becameActive)
    }

    func requestSyncFromPhone(userInitiated: Bool) async {
        await handleTrigger(userInitiated ? .userRefresh : .becameActive)
    }

    /// Event-driven trigger router: chooses minimal action (ingest context, flush ops, or fast pull)
    /// instead of turning every lifecycle event into an unconditional full sync.
    func handleTrigger(_ trigger: WatchSyncTrigger) async {
        await ensureLocalStateLoaded()
        connectionState = transport.connectionState
        switch trigger {
        case .becameActive, .returnedFromInactive, .userRefresh:
            switch connectionState {
            case .inactive, .error: transport.activate()
            default: break
            }
        default: break
        }

        switch trigger {
        case .appLaunch:
            if !localState.pendingOperations.isEmpty, connectionState.isActivated {
                await flushPendingOperations()
            }
            // Always perform a fast pull on Watch launch when reachable so recent iPhone edits
            // converge in <500ms instead of waiting for deferred applicationContext delivery.
            if connectionState.isReachable, shouldRunFastPull(force: false) {
                await performFastSyncPull(userInitiated: false)
            }

        case .becameActive:
            if !localState.pendingOperations.isEmpty, connectionState.isActivated {
                await flushPendingOperations()
            }
            if connectionState.isReachable, shouldRunFastPull(force: false) {
                await performFastSyncPull(userInitiated: false)
            }

        case .returnedFromInactive:
            if !localState.pendingOperations.isEmpty, connectionState.isActivated {
                await flushPendingOperations()
            }
            // Watch just woke from dimmed/Always-On state: pull immediately without waiting for cooldown.
            if connectionState.isReachable, shouldRunFastPull(force: true) {
                await performFastSyncPull(userInitiated: false)
            }

        case .reachabilityRestored:
            if !localState.pendingOperations.isEmpty {
                await flushPendingOperations()
            }
            if connectionState.isReachable, shouldRunFastPull(force: false) {
                await performFastSyncPull(userInitiated: false)
            }

        case .userRefresh:
            persistenceError = nil
            if notice?.tone == .info {
                notice = nil
            }
            if let cachedContext = transport.receivedApplicationContext {
                await applyApplicationContext(cachedContext)
            }
            if !localState.pendingOperations.isEmpty, connectionState.isActivated {
                await flushPendingOperations()
            }
            if connectionState.isReachable {
                await performFastSyncPull(userInitiated: true)
            } else if connectionState.isActivated {
                // Quietly nudge iPhone in the background; never show a red error banner for offline state.
                isSyncing = true
                emitState()
                let request = WatchWireDictionary(WatchSyncCodec.encodeSyncRequest())
                try? transport.transferUserInfo(request, deduplicatingOperationID: nil)
                isSyncing = false
                emitState()
            } else {
                emitState()
            }
        }
    }

    /// Durable local-first completion:
    /// 1. Persists operation atomically on Watch BEFORE touching WatchConnectivity.
    /// 2. Immediately emits merged UI state so the user never waits on iPhone.
    /// 3. Dispatches via fast path (`sendMessage`) if reachable, falling back seamlessly to `transferUserInfo`.
    @discardableResult
    func markCompleted(_ item: WatchPickupItem, at date: Date = Date()) async -> WatchPickupOperation? {
        await ensureLocalStateLoaded()
        let operation = WatchPickupOperation(
            recordID: item.id,
            action: .markCompleted,
            expectedRevision: localState.knownRemoteRevision,
            expectedRecordVersion: item.recordVersion,
            expectedCode: item.code,
            createdAt: date
        )
        do {
            let result = try await localStore.enqueueOperation(operation)
            localState = result.state
            persistenceError = nil
            // Do not attach a sticky info banner; `WatchSyncPhase.pendingUpload` surfaces a calm,
            // auto-clearing "待同步 N 项" indicator that disappears the instant iPhone confirms.
            if notice?.tone == .info {
                notice = nil
            }
            emitState()
            await dispatchOperation(result.operation)
            return result.operation
        } catch {
            persistenceError = "手表本地保存失败"
            notice = WatchStatusNotice(tone: .error, message: "手表本地保存操作失败，请重试")
            emitState()
            return nil
        }
    }

    func flushPendingOperations() async {
        await ensureLocalStateLoaded()
        localState = await localStore.load()
        guard !localState.pendingOperations.isEmpty else {
            clearTransientNoticesIfConverged()
            emitState()
            return
        }
        guard connectionState.isActivated else {
            emitState()
            return
        }

        let snapshotOfQueue = localState.pendingOperations
        for operation in snapshotOfQueue {
            await dispatchOperation(operation)
        }
        emitState()
    }

    func dismissNotice() async {
        await ensureLocalStateLoaded()
        notice = nil
        emitState()
    }

    // MARK: - Transport Event Handling

    private func handleTransportEvent(_ event: WatchTransportEvent) async {
        await ensureLocalStateLoaded()
        switch event {
        case let .stateChanged(newState):
            let wasReachable = connectionState.isReachable
            let wasActivated = connectionState.isActivated
            connectionState = newState
            emitState()

            if newState.isActivated, let cachedContext = transport.receivedApplicationContext {
                await applyApplicationContext(cachedContext)
            }
            if !wasReachable && newState.isReachable {
                await handleTrigger(.reachabilityRestored)
            } else if !wasActivated && newState.isActivated {
                await flushPendingOperations()
            }

        case .sessionReactivated:
            if let cachedContext = transport.receivedApplicationContext {
                await applyApplicationContext(cachedContext)
            }
            if !localState.pendingOperations.isEmpty, connectionState.isActivated {
                await flushPendingOperations()
            }

        case let .receivedApplicationContext(context):
            await applyApplicationContext(context)

        case let .receivedMessage(message):
            await processIncomingPayload(message)

        case let .receivedUserInfo(userInfo):
            await processIncomingPayload(userInfo)

        case let .userInfoTransferFailed(operationID, errorMessage):
            // Keep operation safely in local queue for retry on next activation/active event;
            // record failure reason for diagnostics without popping an alarming banner.
            if let operationID {
                if let updated = try? await localStore.recordFailure(operationID: operationID, reason: errorMessage) {
                    localState = updated
                }
            }
            emitState()
        }
    }

    private func shouldRunFastPull(force: Bool) -> Bool {
        if force { return true }
        guard let last = lastFastPullAttemptAt else { return true }
        return Date().timeIntervalSince(last) >= fastPullCooldown
    }

    private func performFastSyncPull(userInitiated: Bool) async {
        guard connectionState.isReachable else { return }
        lastFastPullAttemptAt = Date()
        isSyncing = true
        emitState()
        defer {
            isSyncing = false
            emitState()
        }

        do {
            let request = WatchWireDictionary(WatchSyncCodec.encodeSyncRequest())
            if let reply = try await sendMessageWithTransientRetry(request) {
                await processIncomingPayload(reply)
            } else if let cachedContext = transport.receivedApplicationContext {
                await applyApplicationContext(cachedContext)
            }
        } catch {
            // Fast path is strictly optional. Never surface a red error banner for background
            // transport latency: quietly read latest applicationContext and queue a background sync nudge.
            if let cachedContext = transport.receivedApplicationContext {
                await applyApplicationContext(cachedContext)
            }
            if userInitiated {
                let request = WatchWireDictionary(WatchSyncCodec.encodeSyncRequest())
                try? transport.transferUserInfo(request, deduplicatingOperationID: nil)
            }
        }
    }

    private func sendMessageWithTransientRetry(_ message: WatchWireDictionary) async throws -> WatchWireDictionary? {
        do {
            return try await transport.sendMessage(message)
        } catch {
            guard transport.connectionState.isReachable else {
                throw error
            }
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard transport.connectionState.isReachable else {
                throw error
            }
            return try await transport.sendMessage(message)
        }
    }

    private func dispatchOperation(_ operation: WatchPickupOperation) async {
        guard !inFlightOperationIDs.contains(operation.operationID) else { return }
        guard connectionState.isActivated else { return }

        let wirePayload: WatchWireDictionary
        do {
            wirePayload = WatchWireDictionary(try WatchSyncCodec.encodeOperation(operation))
        } catch {
            if let updated = try? await localStore.recordFailure(operationID: operation.operationID, reason: "编码失败") {
                localState = updated
            }
            emitState()
            return
        }

        inFlightOperationIDs.insert(operation.operationID)
        defer { inFlightOperationIDs.remove(operation.operationID) }

        if let updated = try? await localStore.recordAttempt(operationID: operation.operationID) {
            localState = updated
        }

        // Fast path: when reachable, try low-latency sendMessage first.
        if connectionState.isReachable {
            do {
                if let reply = try await transport.sendMessage(wirePayload) {
                    await processIncomingPayload(reply)
                    return
                }
            } catch {
                // Fast path failed: seamlessly fall through to reliable transferUserInfo without error banner.
            }
        }

        // Reliable background channel: guaranteed FIFO queue deduplicated by operationID.
        do {
            try transport.transferUserInfo(wirePayload, deduplicatingOperationID: operation.operationID)
        } catch {
            if let updated = try? await localStore.recordFailure(
                operationID: operation.operationID,
                reason: error.localizedDescription
            ) {
                localState = updated
            }
        }
        emitState()
    }

    private func applyApplicationContext(_ context: WatchWireDictionary) async {
        guard let snapshot = try? WatchSyncCodec.decodeApplicationContext(context.storage) else {
            return
        }
        await applySnapshot(snapshot)
        emitState()
    }

    private func processIncomingPayload(_ dictionary: WatchWireDictionary) async {
        guard let kind = WatchSyncCodec.envelopeKind(in: dictionary.storage) else {
            return
        }
        switch kind {
        case .applicationContext:
            await applyApplicationContext(dictionary)

        case .snapshotMessage:
            if let snapshot = try? WatchSyncCodec.decodeSnapshotMessage(dictionary.storage) {
                await applySnapshot(snapshot)
            }

        case .operationAck:
            if let reply = try? WatchSyncCodec.decodeOperationReply(dictionary.storage) {
                // Order matters: apply ack FIRST (clears queue / sets tombstone), then reconcile snapshot
                // (prunes satisfied tombstones and updates local snapshot if newer).
                await applyAck(reply.ack)
                if let updatedSnapshot = reply.snapshot {
                    await applySnapshot(updatedSnapshot)
                }
            }

        case .operation, .syncRequest:
            break
        }
        emitState()
    }

    private func applySnapshot(_ incoming: WatchSyncSnapshot) async {
        guard incoming.isSupportedVersion else { return }
        if let result = try? await localStore.reconcileSnapshot(incoming) {
            localState = result.state
            if result.accepted {
                persistenceError = nil
                clearTransientNoticesIfConverged()
            }
        }
    }

    private func applyAck(_ ack: WatchOperationAck) async {
        guard let result = try? await localStore.applyAck(ack) else { return }
        localState = result.state

        if !ack.shouldRemoveFromQueue {
            let message = ack.userFacingConflictMessage ?? "iPhone 暂未保存成功，将在下次连接时重试"
            persistenceError = message
            notice = WatchStatusNotice(tone: .error, message: message)
            return
        }

        persistenceError = nil
        if ack.isConflict,
           let conflictMessage = ack.userFacingConflictMessage,
           shownConflictOperationIDs.insert(ack.operationID).inserted {
            notice = WatchStatusNotice(tone: .conflict, message: conflictMessage)
        } else {
            clearTransientNoticesIfConverged()
        }
    }

    private func clearTransientNoticesIfConverged() {
        if localState.pendingOperations.isEmpty {
            if notice?.tone == .info || notice?.tone == .error {
                notice = nil
            }
        } else if notice?.tone == .error, persistenceError == nil {
            notice = nil
        }
    }

    private func buildState() -> WatchClientState {
        let phase: WatchSyncPhase
        if let snapshot = localState.remoteSnapshot, !snapshot.isAvailable {
            phase = .sourceUnavailable
        } else if let persistenceError {
            phase = .failed(message: persistenceError, lastSyncedAt: localState.lastSyncedAt)
        } else if !localState.pendingOperations.isEmpty {
            phase = .pendingUpload(
                count: localState.pendingOperations.count,
                lastSyncedAt: localState.lastSyncedAt
            )
        } else if isSyncing && localState.remoteSnapshot == nil {
            phase = .syncing
        } else if let lastSyncedAt = localState.lastSyncedAt ?? localState.remoteSnapshot?.generatedAt {
            if connectionState.isReachable {
                phase = .synced(lastSyncedAt)
            } else {
                phase = .offlineCached(lastSyncedAt)
            }
        } else {
            phase = .neverSynced
        }

        return WatchClientState(
            sequence: stateSequence,
            connectionState: connectionState,
            localState: localState,
            syncPhase: phase,
            isRefreshing: isSyncing,
            notice: notice
        )
    }

    private func emitState() {
        stateSequence &+= 1
        if let onWidgetStateChange {
            let widgetSnapshot = WatchWidgetSnapshot.make(from: localState)
            if lastNotifiedWidgetSnapshot?.hasSameContent(as: widgetSnapshot) != true {
                lastNotifiedWidgetSnapshot = widgetSnapshot
                onWidgetStateChange(localState)
            }
        }
        onStateChange(buildState())
    }
}
