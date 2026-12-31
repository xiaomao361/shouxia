import Foundation
import OSLog

extension Notification.Name {
    static let shouxiaPickupsDidChangeFromWatch = Notification.Name("com.zhouwei.shouxia.pickupsDidChangeFromWatch")
}

extension PickupRecord {
    var watchPickupStatus: WatchPickupStatus {
        if isHandedOff {
            return .handedOff
        }
        if isCompleted {
            return .completed
        }
        if isArchived {
            return .archived
        }
        return .pending
    }

    var watchRecordVersion: String {
        WatchPickupItem.computeRecordVersion(
            id: id,
            code: code,
            location: location,
            platform: platform,
            status: watchPickupStatus,
            createdAt: createdAt,
            completedAt: completedAt,
            handedOffAt: handedOffAt,
            archivedAt: archivedAt
        )
    }

    func toWatchPickupItem() -> WatchPickupItem {
        WatchPickupItem(
            id: id,
            code: code,
            location: locationDisplayName,
            locationKey: normalizedLocation ?? "",
            usesCommonLocation: locationSource == .commonDefault,
            brandLabel: platform.map { PickupDirectory.displayLabel(for: $0) },
            platformKey: platform,
            createdAt: createdAt,
            status: watchPickupStatus,
            recordVersion: watchRecordVersion
        )
    }
}

enum WatchPickupSnapshotMapper {
    static func makeSnapshot(
        records: [PickupRecord],
        sourceEpoch: UUID? = nil,
        revision: Int,
        acknowledgedOperationIDs: [UUID] = [],
        at date: Date = Date()
    ) -> WatchSyncSnapshot {
        var pendingItems: [WatchPickupItem] = []
        var completedCount = 0
        var handedOffCount = 0
        var archivedCount = 0

        for record in records {
            switch record.watchPickupStatus {
            case .pending:
                pendingItems.append(record.toWatchPickupItem())
            case .completed:
                completedCount += 1
            case .handedOff:
                handedOffCount += 1
            case .archived:
                archivedCount += 1
            }
        }

        return WatchSyncSnapshot(
            sourceEpoch: sourceEpoch,
            revision: revision,
            generatedAt: date,
            isAvailable: true,
            items: pendingItems,
            statusCounts: WatchSyncSnapshot.StatusCounts(
                completedCount: completedCount,
                handedOffCount: handedOffCount,
                archivedCount: archivedCount
            ),
            acknowledgedOperationIDs: acknowledgedOperationIDs
        )
    }
}

/// iPhone-side authoritative Watch sync engine.
/// Enforces strict 3-channel WatchConnectivity responsibilities:
/// - `updateApplicationContext`: latest complete `WatchSyncSnapshot` only (with `revision` & ack watermark).
/// - `transferUserInfo`: guaranteed background delivery of discrete `WatchOperationAck` events.
/// - `sendMessage` / `sendOneWayMessage`: opportunistic low-latency channel when Watch is reachable.
actor PhoneWatchSyncEngine {
    private let repository: PickupRepository
    private let processedStore: WatchProcessedOperationStore
    private let metadataStore: WatchSyncMetadataStore
    private let transport: WatchConnectivityTransport
    private let onRepositoryMutated: @Sendable () -> Void
    private let logger = Logger(subsystem: "com.zhouwei.shouxia", category: "watch-sync")

    private var isStarted = false
    private var wasReachable = false
    private var wasTransportable = false
    private var isPublishing = false
    private var needsAnotherPublish = false
    private var pendingForcePublish = false
    private var pendingUserInfoFallback = false
    private var publishWaiters: [CheckedContinuation<WatchSyncSnapshot?, Never>] = []
    private(set) var lastPushCount = 0

    init(
        repository: PickupRepository = .shared,
        processedStore: WatchProcessedOperationStore = WatchProcessedOperationStore(),
        metadataStore: WatchSyncMetadataStore = WatchSyncMetadataStore(),
        transport: WatchConnectivityTransport,
        onRepositoryMutated: @escaping @Sendable () -> Void = {
            Task { @MainActor in
                NotificationCenter.default.post(name: .shouxiaPickupsDidChangeFromWatch, object: nil)
            }
        }
    ) {
        self.repository = repository
        self.processedStore = processedStore
        self.metadataStore = metadataStore
        self.transport = transport
        self.onRepositoryMutated = onRepositoryMutated
    }

    /// Synchronously installs transport callbacks and activates `WCSession` so background launches
    /// never miss an incoming `didReceiveMessage` or `didReceiveUserInfo` before async tasks start.
    nonisolated func activateTransportSynchronously() {
        transport.setEventHandler { [weak self] event in
            guard let self else { return }
            Task {
                await self.handleTransportEvent(event)
            }
        }
        transport.setRequestHandler { [weak self] request in
            guard let self else { return nil }
            return await self.handleInteractiveRequest(request)
        }
        transport.setUserInfoHandler { [weak self] userInfo in
            guard let self else { return }
            await self.handleOneWayPayload(userInfo, fromBackgroundUserInfo: true)
        }
        transport.activate()
    }

    func start() async {
        guard !isStarted else { return }
        isStarted = true
        activateTransportSynchronously()
    }

    /// Publishes the authoritative iPhone snapshot to Watch via `updateApplicationContext`
    /// (plus non-blocking one-way `sendMessage` when reachable, and optional `transferUserInfo`
    /// fallback when answering a background Watch refresh request).
    /// Coalesces concurrent calls with a dirty-flag loop so updates arriving mid-publish are never dropped.
    @discardableResult
    func publishCurrentState(
        force: Bool = false,
        deliverViaUserInfoFallback: Bool = false
    ) async -> WatchSyncSnapshot? {
        if isPublishing {
            needsAnotherPublish = true
            pendingForcePublish = pendingForcePublish || force
            pendingUserInfoFallback = pendingUserInfoFallback || deliverViaUserInfoFallback
            return await withCheckedContinuation { continuation in
                publishWaiters.append(continuation)
            }
        }

        isPublishing = true
        var nextForce = force
        var nextUserInfoFallback = deliverViaUserInfoFallback
        var latestResult: WatchSyncSnapshot?

        while true {
            needsAnotherPublish = false
            pendingForcePublish = false
            pendingUserInfoFallback = false

            latestResult = await performPublishCurrentState(
                force: nextForce,
                deliverViaUserInfoFallback: nextUserInfoFallback
            )

            if needsAnotherPublish {
                nextForce = pendingForcePublish
                nextUserInfoFallback = pendingUserInfoFallback
                continue
            }
            break
        }

        isPublishing = false
        let waiters = publishWaiters
        publishWaiters.removeAll()
        for waiter in waiters {
            waiter.resume(returning: latestResult)
        }
        return latestResult
    }

    private func performPublishCurrentState(
        force: Bool,
        deliverViaUserInfoFallback: Bool
    ) async -> WatchSyncSnapshot? {
        guard transport.connectionState.canAttemptTransport else {
            return nil
        }

        let ackIDs = await processedStore.recentAcknowledgedOperationIDs()
        let currentMetadata = await metadataStore.load()

        let candidateSnapshot = await buildSnapshot(
            sourceEpoch: currentMetadata.sourceEpoch,
            revision: max(currentMetadata.revision, 1),
            acknowledgedOperationIDs: ackIDs
        )
        let shouldPush = await metadataStore.shouldPush(
            contentDigest: candidateSnapshot.contentDigest,
            acknowledgedOperationIDs: ackIDs,
            force: force
        )
        guard shouldPush || deliverViaUserInfoFallback else {
            return candidateSnapshot
        }

        let targetEpoch: UUID
        let targetRevision: Int
        do {
            let allocated = try await metadataStore.revisionForState(
                contentDigest: candidateSnapshot.contentDigest,
                acknowledgedOperationIDs: ackIDs
            )
            targetEpoch = allocated.sourceEpoch
            targetRevision = allocated.revision
        } catch {
            logger.error("Failed to advance Watch snapshot revision: \(error.localizedDescription, privacy: .public)")
            return nil
        }

        let snapshot = await buildSnapshot(
            sourceEpoch: targetEpoch,
            revision: targetRevision,
            acknowledgedOperationIDs: ackIDs
        )

        // Send over the low-latency fast path FIRST when Watch is actively reachable so
        // foreground Watch UI updates immediately without waiting for applicationContext IPC.
        let encodedMessage = try? WatchSyncCodec.encodeSnapshotMessage(snapshot: snapshot)
        let isReachable = transport.connectionState.isReachable
        if isReachable, let encodedMessage {
            transport.sendOneWayMessage(WatchWireDictionary(encodedMessage))
        }

        var contextPushSucceeded = false
        do {
            let context = WatchWireDictionary(
                try WatchSyncCodec.encodeApplicationContext(snapshot: snapshot)
            )
            try transport.updateApplicationContext(context)
            try? await metadataStore.markPushed(
                revision: snapshot.revision,
                contentDigest: snapshot.contentDigest,
                acknowledgedOperationIDs: ackIDs
            )
            lastPushCount += 1
            contextPushSucceeded = true
        } catch {
            logger.error("Failed to push Watch application context: \(error.localizedDescription, privacy: .public)")
        }

        if deliverViaUserInfoFallback,
           (!contextPushSucceeded || !isReachable),
           let encodedMessage {
            do {
                try transport.transferUserInfo(
                    WatchWireDictionary(encodedMessage),
                    deduplicatingOperationID: nil
                )
            } catch {
                logger.error("Failed fallback transferUserInfo snapshot push: \(error.localizedDescription, privacy: .public)")
            }
        }

        return (contextPushSucceeded || isReachable || deliverViaUserInfoFallback) ? snapshot : nil
    }

    /// Validates, deduplicates, and commits an incoming Watch operation to `PickupRepository`.
    func handleIncomingOperation(
        _ operation: WatchPickupOperation,
        sendUserInfoAckIfNeeded: Bool = false
    ) async -> WatchOperationReplyPayload {
        if let existing = await processedStore.existingAck(for: operation.operationID) {
            let duplicateAck = WatchOperationAck(
                operationID: existing.operationID,
                recordID: existing.recordID,
                outcome: .duplicateIgnored,
                processedAt: existing.processedAt,
                snapshotRevision: existing.snapshotRevision
            )
            let snapshot = await currentOrUpdatedSnapshot(forcePush: false)
            let reply = WatchOperationReplyPayload(ack: duplicateAck, snapshot: snapshot)
            if sendUserInfoAckIfNeeded {
                await sendReplyViaUserInfo(reply)
            }
            return reply
        }

        let outcome: WatchOperationAck.Outcome
        do {
            switch operation.action {
            case .markCompleted:
                outcome = try await repository.applyWatchCompletion(
                    id: operation.recordID,
                    expectedCode: operation.expectedCode,
                    expectedRecordVersion: operation.expectedRecordVersion,
                    completedAt: operation.createdAt
                )
            }
        } catch {
            logger.error("Repository failed applying Watch operation \(operation.operationID, privacy: .public): \(error.localizedDescription, privacy: .public)")
            let failedAck = WatchOperationAck(
                operationID: operation.operationID,
                recordID: operation.recordID,
                outcome: .persistenceFailed,
                processedAt: Date(),
                snapshotRevision: nil
            )
            let reply = WatchOperationReplyPayload(ack: failedAck, snapshot: nil)
            if sendUserInfoAckIfNeeded {
                await sendReplyViaUserInfo(reply)
            }
            return reply
        }

        let currentMetadata = await metadataStore.load()
        var projectedAckIDs = await processedStore.recentAcknowledgedOperationIDs()
        if outcome != .persistenceFailed, !projectedAckIDs.contains(operation.operationID) {
            projectedAckIDs.append(operation.operationID)
        }
        let candidateSnapshot = await buildSnapshot(
            sourceEpoch: currentMetadata.sourceEpoch,
            revision: max(currentMetadata.revision, 1),
            acknowledgedOperationIDs: projectedAckIDs
        )
        let targetEpoch: UUID
        let nextRevision: Int
        if let allocated = try? await metadataStore.revisionForState(
            contentDigest: candidateSnapshot.contentDigest,
            acknowledgedOperationIDs: projectedAckIDs,
            forceIncrement: true
        ) {
            targetEpoch = allocated.sourceEpoch
            nextRevision = allocated.revision
        } else {
            targetEpoch = currentMetadata.sourceEpoch
            nextRevision = currentMetadata.revision + 1
        }

        let ack = WatchOperationAck(
            operationID: operation.operationID,
            recordID: operation.recordID,
            outcome: outcome,
            processedAt: Date(),
            snapshotRevision: nextRevision
        )

        do {
            try await processedStore.record(ack)
        } catch {
            logger.error("Failed to persist Watch operation ack: \(error.localizedDescription, privacy: .public)")
        }

        let ackIDs = await processedStore.recentAcknowledgedOperationIDs()
        let snapshot = await buildSnapshot(
            sourceEpoch: targetEpoch,
            revision: nextRevision,
            acknowledgedOperationIDs: ackIDs
        )

        if outcome == .applied {
            onRepositoryMutated()
        }

        // Update applicationContext with the latest complete state snapshot.
        if transport.connectionState.canAttemptTransport,
           let context = try? WatchSyncCodec.encodeApplicationContext(snapshot: snapshot) {
            do {
                try transport.updateApplicationContext(WatchWireDictionary(context))
                try? await metadataStore.markPushed(
                    revision: snapshot.revision,
                    contentDigest: snapshot.contentDigest,
                    acknowledgedOperationIDs: ackIDs
                )
                lastPushCount += 1
            } catch {
                logger.error("Failed updating application context after Watch operation: \(error.localizedDescription, privacy: .public)")
            }
        }

        let reply = WatchOperationReplyPayload(ack: ack, snapshot: snapshot)
        if sendUserInfoAckIfNeeded {
            // Discrete ack event travels over reliable transferUserInfo so conflict outcomes
            // are never overwritten by subsequent snapshots.
            await sendReplyViaUserInfo(reply)
            if transport.connectionState.isReachable,
               let encodedAck = try? WatchSyncCodec.encodeOperationReply(ack: ack, snapshot: snapshot) {
                transport.sendOneWayMessage(WatchWireDictionary(encodedAck))
            }
        }
        return reply
    }

    // MARK: - Transport Handlers

    private func handleTransportEvent(_ event: WatchTransportEvent) async {
        switch event {
        case let .stateChanged(state):
            let becameReachable = !wasReachable && state.isReachable
            let becameTransportable = !wasTransportable && state.canAttemptTransport
            wasReachable = state.isReachable
            wasTransportable = state.canAttemptTransport
            if state.canAttemptTransport {
                let snapshot = await publishCurrentState(force: becameTransportable)
                // Watch just woke up and became reachable: push the current snapshot via non-blocking
                // fast path without bumping revision so Watch doesn't wait for deferred applicationContext.
                if becameReachable, let snapshot,
                   let encoded = try? WatchSyncCodec.encodeSnapshotMessage(snapshot: snapshot) {
                    transport.sendOneWayMessage(WatchWireDictionary(encoded))
                }
            }

        case .sessionReactivated:
            _ = await publishCurrentState(force: true)

        case let .receivedMessage(dictionary):
            await handleOneWayPayload(dictionary, fromBackgroundUserInfo: false)

        case let .receivedUserInfo(dictionary):
            await handleOneWayPayload(dictionary, fromBackgroundUserInfo: true)

        case .receivedApplicationContext, .userInfoTransferFailed:
            break
        }
    }

    private func handleInteractiveRequest(_ request: WatchWireDictionary) async -> WatchWireDictionary? {
        guard let kind = WatchSyncCodec.envelopeKind(in: request.storage) else {
            return nil
        }
        switch kind {
        case .operation:
            guard let operation = try? WatchSyncCodec.decodeOperation(request.storage) else {
                return nil
            }
            let reply = await handleIncomingOperation(operation, sendUserInfoAckIfNeeded: false)
            guard let encoded = try? WatchSyncCodec.encodeOperationReply(ack: reply.ack, snapshot: reply.snapshot) else {
                return nil
            }
            return WatchWireDictionary(encoded)

        case .syncRequest:
            // Fast path: read PickupRepository directly and reply immediately without waiting on
            // updateApplicationContext IPC, and reuse the state's revision so repeated pulls never
            // inflate revision numbers.
            let metadata = await metadataStore.load()
            let ackIDs = await processedStore.recentAcknowledgedOperationIDs()
            let candidate = await buildSnapshot(
                sourceEpoch: metadata.sourceEpoch,
                revision: max(metadata.revision, 1),
                acknowledgedOperationIDs: ackIDs
            )
            let replySnapshot: WatchSyncSnapshot
            if let allocated = try? await metadataStore.revisionForState(
                contentDigest: candidate.contentDigest,
                acknowledgedOperationIDs: ackIDs
            ) {
                replySnapshot = await buildSnapshot(
                    sourceEpoch: allocated.sourceEpoch,
                    revision: allocated.revision,
                    acknowledgedOperationIDs: ackIDs
                )
            } else {
                replySnapshot = candidate
            }

            Task {
                await self.publishCurrentState(force: false)
            }

            guard let encoded = try? WatchSyncCodec.encodeSnapshotMessage(snapshot: replySnapshot) else {
                return nil
            }
            return WatchWireDictionary(encoded)

        case .applicationContext, .snapshotMessage, .operationAck:
            return nil
        }
    }

    private func handleOneWayPayload(_ dictionary: WatchWireDictionary, fromBackgroundUserInfo: Bool) async {
        guard let kind = WatchSyncCodec.envelopeKind(in: dictionary.storage) else {
            return
        }
        switch kind {
        case .operation:
            guard let operation = try? WatchSyncCodec.decodeOperation(dictionary.storage) else {
                return
            }
            _ = await handleIncomingOperation(operation, sendUserInfoAckIfNeeded: fromBackgroundUserInfo)

        case .syncRequest:
            _ = await publishCurrentState(
                force: true,
                deliverViaUserInfoFallback: fromBackgroundUserInfo
            )

        case .applicationContext, .snapshotMessage, .operationAck:
            break
        }
    }

    private func sendReplyViaUserInfo(_ reply: WatchOperationReplyPayload) async {
        guard transport.connectionState.canAttemptTransport,
              let encoded = try? WatchSyncCodec.encodeOperationReply(ack: reply.ack, snapshot: reply.snapshot)
        else {
            return
        }
        try? transport.transferUserInfo(
            WatchWireDictionary(encoded),
            deduplicatingOperationID: reply.ack.operationID
        )
    }

    private func currentOrUpdatedSnapshot(forcePush: Bool) async -> WatchSyncSnapshot? {
        if let pushed = await publishCurrentState(force: forcePush) {
            return pushed
        }
        let metadata = await metadataStore.load()
        let ackIDs = await processedStore.recentAcknowledgedOperationIDs()
        return await buildSnapshot(
            sourceEpoch: metadata.sourceEpoch,
            revision: max(metadata.revision, 1),
            acknowledgedOperationIDs: ackIDs
        )
    }

    private func buildSnapshot(
        sourceEpoch: UUID,
        revision: Int,
        acknowledgedOperationIDs: [UUID]
    ) async -> WatchSyncSnapshot {
        do {
            let records = try await repository.records()
            return WatchPickupSnapshotMapper.makeSnapshot(
                records: records,
                sourceEpoch: sourceEpoch,
                revision: revision,
                acknowledgedOperationIDs: acknowledgedOperationIDs
            )
        } catch {
            return WatchSyncSnapshot.unavailable(
                sourceEpoch: sourceEpoch,
                revision: revision,
                acknowledgedOperationIDs: acknowledgedOperationIDs
            )
        }
    }
}

#if os(iOS)
@MainActor
final class PhoneWatchSyncController {
    static let shared = PhoneWatchSyncController()

    private let transport: WCSessionTransport
    private let engine: PhoneWatchSyncEngine
    private var started = false

    private init() {
        let transport = WCSessionTransport()
        self.transport = transport
        self.engine = PhoneWatchSyncEngine(repository: .shared, transport: transport)
    }

    func activate() {
        guard !started else {
            scheduleSync()
            return
        }
        started = true
        engine.activateTransportSynchronously()
        Task {
            await engine.start()
        }
    }

    func scheduleSync(force: Bool = false) {
        if !started {
            activate()
            return
        }
        transport.retryActivationIfNeeded()
        Task {
            await engine.publishCurrentState(force: force)
        }
    }

    func syncNow(force: Bool = false) async {
        if !started {
            started = true
            engine.activateTransportSynchronously()
            await engine.start()
        }
        await transport.waitForActivation(timeoutNanoseconds: 2_000_000_000)
        _ = await engine.publishCurrentState(force: force)
    }
}
#endif
