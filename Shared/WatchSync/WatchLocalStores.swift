import Foundation

/// Default local storage roots. Watch and iPhone maintain strictly separate on-device containers;
/// cross-device synchronization flows exclusively through WatchConnectivity.
enum WatchLocalStoragePaths {
    static func watchSupportDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("com.zhouwei.shouxia.watch", isDirectory: true)
    }

    static func phoneSupportDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("com.zhouwei.shouxia", isDirectory: true)
    }
}

// MARK: - Watch Local-First Unified State & Pure Merger

/// Tracks an operation that iPhone has already confirmed as persisted, while Watch is still waiting
/// for a snapshot at or above `targetRevision`. Prevents ghost items from flashing back into the UI
/// when an ack arrives ahead of its corresponding snapshot.
struct WatchAcknowledgedTombstone: Codable, Equatable, Sendable {
    let recordID: UUID
    let operationID: UUID
    let targetRevision: Int
    let acknowledgedAt: Date
}

/// Complete persisted Watch-side sync state (stored atomically in a single file to prevent
/// torn state between snapshot and pending operations if watchOS terminates the app).
struct WatchLocalSyncState: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 2

    var schemaVersion: Int
    var remoteSnapshot: WatchSyncSnapshot?
    var pendingOperations: [WatchPickupOperation]
    var acknowledgedTombstones: [WatchAcknowledgedTombstone]
    var lastSyncedAt: Date?
    var knownRemoteRevision: Int
    var knownSourceEpoch: UUID?

    static let empty = WatchLocalSyncState(
        schemaVersion: currentSchemaVersion,
        remoteSnapshot: nil,
        pendingOperations: [],
        acknowledgedTombstones: [],
        lastSyncedAt: nil,
        knownRemoteRevision: 0,
        knownSourceEpoch: nil
    )
}

/// Pure UI state projected from `Remote Snapshot + Pending Operations + Tombstones`.
struct WatchMergedViewState: Equatable, Sendable {
    let displayedPendingItems: [WatchPickupItem]
    let pendingSyncCount: Int
    let completedCount: Int
    let handedOffCount: Int
    let lastSyncedAt: Date?
    let knownRemoteRevision: Int
    let isSourceAvailable: Bool
}

enum WatchStateMerger {
    static func merge(
        state: WatchLocalSyncState,
        sortOrder: WatchPickupSortOrder
    ) -> WatchMergedViewState {
        guard let snapshot = state.remoteSnapshot else {
            return WatchMergedViewState(
                displayedPendingItems: [],
                pendingSyncCount: state.pendingOperations.count,
                completedCount: state.pendingOperations.count,
                handedOffCount: 0,
                lastSyncedAt: state.lastSyncedAt,
                knownRemoteRevision: state.knownRemoteRevision,
                isSourceAvailable: true
            )
        }

        guard snapshot.isAvailable else {
            return WatchMergedViewState(
                displayedPendingItems: [],
                pendingSyncCount: state.pendingOperations.count,
                completedCount: 0,
                handedOffCount: 0,
                lastSyncedAt: state.lastSyncedAt ?? snapshot.generatedAt,
                knownRemoteRevision: state.knownRemoteRevision,
                isSourceAvailable: false
            )
        }

        var suppressedRecordIDs = Set(state.pendingOperations.map(\.recordID))
        var activeTombstoneCount = 0
        for tombstone in state.acknowledgedTombstones where snapshot.revision < tombstone.targetRevision {
            if suppressedRecordIDs.insert(tombstone.recordID).inserted {
                activeTombstoneCount += 1
            }
        }

        let visibleItems = snapshot.pendingItems(
            sortedBy: sortOrder,
            excludingRecordIDs: suppressedRecordIDs
        )

        return WatchMergedViewState(
            displayedPendingItems: visibleItems,
            pendingSyncCount: state.pendingOperations.count,
            completedCount: snapshot.statusCounts.completedCount + state.pendingOperations.count + activeTombstoneCount,
            handedOffCount: snapshot.statusCounts.handedOffCount,
            lastSyncedAt: state.lastSyncedAt ?? snapshot.generatedAt,
            knownRemoteRevision: max(state.knownRemoteRevision, snapshot.revision),
            isSourceAvailable: true
        )
    }
}

/// Unified atomic local store for Apple Watch.
/// Automatically migrates legacy v1 (`watch-snapshot-v1.json` + `watch-pending-operations-v1.json`)
/// into `watch-sync-state-v2.json` without losing cached data or queued offline operations.
actor WatchLocalSyncStore {
    let stateFileURL: URL
    private let legacySnapshotURL: URL
    private let legacyOperationsURL: URL
    private var cachedState: WatchLocalSyncState?

    init(directoryURL: URL? = nil) {
        let dir = directoryURL ?? WatchLocalStoragePaths.watchSupportDirectory()
        self.stateFileURL = dir.appendingPathComponent("watch-sync-state-v2.json", isDirectory: false)
        self.legacySnapshotURL = dir.appendingPathComponent("watch-snapshot-v1.json", isDirectory: false)
        self.legacyOperationsURL = dir.appendingPathComponent("watch-pending-operations-v1.json", isDirectory: false)
    }

    /// Synchronous read for Watch app launch so the very first SwiftUI frame renders cached data
    /// immediately without waiting for async actor hops or WatchConnectivity activation.
    static func loadBootstrapState(directoryURL: URL? = nil) -> WatchLocalSyncState {
        let dir = directoryURL ?? WatchLocalStoragePaths.watchSupportDirectory()
        let stateURL = dir.appendingPathComponent("watch-sync-state-v2.json", isDirectory: false)
        if let data = try? Data(contentsOf: stateURL),
           let decoded = try? JSONDecoder().decode(WatchLocalSyncState.self, from: data) {
            return decoded
        }
        let legacySnapshotURL = dir.appendingPathComponent("watch-snapshot-v1.json", isDirectory: false)
        let legacyOperationsURL = dir.appendingPathComponent("watch-pending-operations-v1.json", isDirectory: false)
        return migrateLegacyIfPresent(snapshotURL: legacySnapshotURL, operationsURL: legacyOperationsURL)
    }

    func load() -> WatchLocalSyncState {
        if let cachedState {
            return cachedState
        }
        if let data = try? Data(contentsOf: stateFileURL),
           let decoded = try? JSONDecoder().decode(WatchLocalSyncState.self, from: data) {
            cachedState = decoded
            return decoded
        }
        let migrated = Self.migrateLegacyIfPresent(
            snapshotURL: legacySnapshotURL,
            operationsURL: legacyOperationsURL
        )
        cachedState = migrated
        if migrated.remoteSnapshot != nil || !migrated.pendingOperations.isEmpty {
            try? writeAtomically(migrated)
        }
        return migrated
    }

    /// Persists a user operation locally BEFORE any network/WatchConnectivity call.
    @discardableResult
    func enqueueOperation(
        _ operation: WatchPickupOperation
    ) throws -> (state: WatchLocalSyncState, operation: WatchPickupOperation, inserted: Bool) {
        var state = load()
        if let existing = state.pendingOperations.first(where: {
            $0.operationID == operation.operationID
                || ($0.recordID == operation.recordID && $0.action == operation.action)
        }) {
            return (state, existing, false)
        }
        state.pendingOperations.append(operation)
        try persist(state)
        return (state, operation, true)
    }

    @discardableResult
    func recordAttempt(
        operationID: UUID,
        at date: Date = Date()
    ) throws -> WatchLocalSyncState {
        var state = load()
        guard let index = state.pendingOperations.firstIndex(where: { $0.operationID == operationID }) else {
            return state
        }
        state.pendingOperations[index].attemptCount += 1
        state.pendingOperations[index].lastAttemptAt = date
        try persist(state)
        return state
    }

    @discardableResult
    func recordFailure(
        operationID: UUID,
        reason: String
    ) throws -> WatchLocalSyncState {
        var state = load()
        guard let index = state.pendingOperations.firstIndex(where: { $0.operationID == operationID }) else {
            return state
        }
        state.pendingOperations[index].lastFailureReason = reason
        try persist(state)
        return state
    }

    /// Applies an incoming snapshot with strict revision & epoch monotonicity, cleans any pending
    /// operations already acknowledged by this snapshot, prunes satisfied tombstones, and persists atomically.
    @discardableResult
    func reconcileSnapshot(
        _ incoming: WatchSyncSnapshot,
        receivedAt: Date = Date()
    ) throws -> (state: WatchLocalSyncState, accepted: Bool, clearedOperationIDs: Set<UUID>) {
        var state = load()
        guard incoming.isSupportedVersion else {
            return (state, false, [])
        }

        let isNewEpoch: Bool = {
            guard let incomingEpoch = incoming.sourceEpoch else { return false }
            guard let knownEpoch = state.knownSourceEpoch else { return false }
            return incomingEpoch != knownEpoch
        }()

        if !isNewEpoch, state.remoteSnapshot != nil, incoming.revision < state.knownRemoteRevision {
            return (state, false, [])
        }

        let ackedSet = Set(incoming.acknowledgedOperationIDs)
        var clearedIDs: Set<UUID> = []
        state.pendingOperations.removeAll { op in
            if ackedSet.contains(op.operationID) {
                clearedIDs.insert(op.operationID)
                return true
            }
            return false
        }

        if isNewEpoch {
            state.acknowledgedTombstones.removeAll()
        } else {
            state.acknowledgedTombstones.removeAll { tombstone in
                incoming.revision >= tombstone.targetRevision
            }
        }

        state.remoteSnapshot = incoming
        state.knownRemoteRevision = incoming.revision
        if let incomingEpoch = incoming.sourceEpoch {
            state.knownSourceEpoch = incomingEpoch
        }
        state.lastSyncedAt = receivedAt

        try persist(state)
        return (state, true, clearedIDs)
    }

    /// Applies a discrete iPhone operation acknowledgement (from `sendMessage` reply or `transferUserInfo`).
    /// Handles out-of-order races cleanly:
    /// - If the ack is for an already-cleared operation, returns `wasQueued == false` without corrupting newer state.
    /// - If the ack confirms completion ahead of its snapshot, records a tombstone until `snapshot.revision >= targetRevision`.
    /// - If iPhone persistence failed, preserves the operation in queue and records the failure reason.
    @discardableResult
    func applyAck(
        _ ack: WatchOperationAck
    ) throws -> (state: WatchLocalSyncState, wasQueued: Bool) {
        var state = load()
        guard let index = state.pendingOperations.firstIndex(where: { $0.operationID == ack.operationID }) else {
            return (state, false)
        }

        if !ack.shouldRemoveFromQueue {
            state.pendingOperations[index].lastFailureReason = ack.userFacingConflictMessage ?? "iPhone 端保存失败"
            try persist(state)
            return (state, true)
        }

        state.pendingOperations.remove(at: index)

        if ack.suppressesRecordUntilSnapshot {
            let targetRevision = ack.snapshotRevision ?? (state.knownRemoteRevision + 1)
            let currentRevision = state.remoteSnapshot?.revision ?? 0
            if currentRevision < targetRevision {
                state.acknowledgedTombstones.removeAll { $0.recordID == ack.recordID }
                state.acknowledgedTombstones.append(
                    WatchAcknowledgedTombstone(
                        recordID: ack.recordID,
                        operationID: ack.operationID,
                        targetRevision: targetRevision,
                        acknowledgedAt: ack.processedAt
                    )
                )
            }
        }

        try persist(state)
        return (state, true)
    }

    private func persist(_ state: WatchLocalSyncState) throws {
        try writeAtomically(state)
        cachedState = state
    }

    private func writeAtomically(_ state: WatchLocalSyncState) throws {
        try FileManager.default.createDirectory(
            at: stateFileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try JSONEncoder().encode(state)
        try data.write(to: stateFileURL, options: .atomic)
    }

    private static func migrateLegacyIfPresent(
        snapshotURL: URL,
        operationsURL: URL
    ) -> WatchLocalSyncState {
        let snapshot: WatchSyncSnapshot? = {
            guard let data = try? Data(contentsOf: snapshotURL),
                  let decoded = try? JSONDecoder().decode(WatchSyncSnapshot.self, from: data),
                  decoded.isSupportedVersion
            else {
                return nil
            }
            return decoded
        }()

        let operations: [WatchPickupOperation] = {
            guard let data = try? Data(contentsOf: operationsURL),
                  let decoded = try? JSONDecoder().decode([WatchPickupOperation].self, from: data)
            else {
                return []
            }
            return decoded
        }()

        return WatchLocalSyncState(
            schemaVersion: WatchLocalSyncState.currentSchemaVersion,
            remoteSnapshot: snapshot,
            pendingOperations: operations,
            acknowledgedTombstones: [],
            lastSyncedAt: snapshot?.generatedAt,
            knownRemoteRevision: snapshot?.revision ?? 0,
            knownSourceEpoch: snapshot?.sourceEpoch
        )
    }
}

// MARK: - iPhone-Side Durable Stores

/// Persists processed Watch operation IDs on iPhone to guarantee idempotency across retries,
/// duplicate `sendMessage` + `transferUserInfo` deliveries, and app restarts.
actor WatchProcessedOperationStore {
    private let fileURL: URL
    private let maxRetainedCount: Int

    init(fileURL: URL? = nil, maxRetainedCount: Int = 200) {
        self.fileURL = fileURL ?? WatchLocalStoragePaths.phoneSupportDirectory()
            .appendingPathComponent("watch-processed-operations-v1.json", isDirectory: false)
        self.maxRetainedCount = maxRetainedCount
    }

    func existingAck(for operationID: UUID) -> WatchOperationAck? {
        load().first { $0.operationID == operationID }
    }

    func recentAcks(limit: Int = 40) -> [WatchOperationAck] {
        let all = load()
        if all.count <= limit {
            return all
        }
        return Array(all.suffix(limit))
    }

    func recentAcknowledgedOperationIDs(limit: Int = 40) -> [UUID] {
        recentAcks(limit: limit)
            .filter(\.shouldRemoveFromQueue)
            .map(\.operationID)
    }

    func record(_ ack: WatchOperationAck) throws {
        guard ack.shouldRemoveFromQueue else { return }
        var acks = load()
        if acks.contains(where: { $0.operationID == ack.operationID }) {
            return
        }
        acks.append(ack)
        if acks.count > maxRetainedCount {
            acks = Array(acks.suffix(maxRetainedCount))
        }
        try writeAtomically(acks)
    }

    private func load() -> [WatchOperationAck] {
        guard let data = try? Data(contentsOf: fileURL),
              let acks = try? JSONDecoder().decode([WatchOperationAck].self, from: data)
        else {
            return []
        }
        return acks
    }

    private func writeAtomically(_ acks: [WatchOperationAck]) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try JSONEncoder().encode(acks)
        try data.write(to: fileURL, options: .atomic)
    }
}

/// Persists iPhone's monotonically increasing snapshot revision and last pushed digest
/// so unchanged repository reads do not trigger unnecessary WatchConnectivity pushes.
actor WatchSyncMetadataStore {
    struct Metadata: Codable, Equatable, Sendable {
        var sourceEpoch: UUID
        var revision: Int
        var lastRevisionContentDigest: String?
        var lastRevisionAckIDs: [UUID]
        var lastPushedContentDigest: String?
        var lastPushedAckIDs: [UUID]

        var snapshotVersion: Int {
            get { revision }
            set { revision = newValue }
        }

        init(
            sourceEpoch: UUID = UUID(),
            revision: Int = 0,
            lastRevisionContentDigest: String? = nil,
            lastRevisionAckIDs: [UUID] = [],
            lastPushedContentDigest: String? = nil,
            lastPushedAckIDs: [UUID] = []
        ) {
            self.sourceEpoch = sourceEpoch
            self.revision = revision
            self.lastRevisionContentDigest = lastRevisionContentDigest
            self.lastRevisionAckIDs = lastRevisionAckIDs
            self.lastPushedContentDigest = lastPushedContentDigest
            self.lastPushedAckIDs = lastPushedAckIDs
        }

        enum CodingKeys: String, CodingKey {
            case sourceEpoch
            case revision
            case snapshotVersion
            case lastRevisionContentDigest
            case lastRevisionAckIDs
            case lastPushedContentDigest
            case lastPushedAckIDs
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            sourceEpoch = try container.decodeIfPresent(UUID.self, forKey: .sourceEpoch) ?? UUID()
            revision = try container.decodeIfPresent(Int.self, forKey: .revision)
                ?? container.decodeIfPresent(Int.self, forKey: .snapshotVersion)
                ?? 0
            lastPushedContentDigest = try container.decodeIfPresent(String.self, forKey: .lastPushedContentDigest)
            lastPushedAckIDs = try container.decodeIfPresent([UUID].self, forKey: .lastPushedAckIDs) ?? []
            lastRevisionContentDigest = try container.decodeIfPresent(String.self, forKey: .lastRevisionContentDigest)
                ?? lastPushedContentDigest
            lastRevisionAckIDs = try container.decodeIfPresent([UUID].self, forKey: .lastRevisionAckIDs)
                ?? lastPushedAckIDs
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(sourceEpoch, forKey: .sourceEpoch)
            try container.encode(revision, forKey: .revision)
            try container.encodeIfPresent(lastRevisionContentDigest, forKey: .lastRevisionContentDigest)
            try container.encode(lastRevisionAckIDs, forKey: .lastRevisionAckIDs)
            try container.encodeIfPresent(lastPushedContentDigest, forKey: .lastPushedContentDigest)
            try container.encode(lastPushedAckIDs, forKey: .lastPushedAckIDs)
        }
    }

    private let fileURL: URL
    private var cachedMetadata: Metadata?

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? WatchLocalStoragePaths.phoneSupportDirectory()
            .appendingPathComponent("watch-sync-metadata-v1.json", isDirectory: false)
    }

    func load() -> Metadata {
        if let cachedMetadata {
            return cachedMetadata
        }
        if let data = try? Data(contentsOf: fileURL),
           let metadata = try? JSONDecoder().decode(Metadata.self, from: data) {
            cachedMetadata = metadata
            return metadata
        }
        let fresh = Metadata()
        cachedMetadata = fresh
        try? writeAtomically(fresh)
        return fresh
    }

    func nextRevision() throws -> Int {
        var metadata = load()
        metadata.revision += 1
        cachedMetadata = metadata
        try writeAtomically(metadata)
        return metadata.revision
    }

    /// Returns the authoritative revision for `(contentDigest, acknowledgedOperationIDs)`.
    /// Only advances `revision` when content or ack watermark actually changed (or `forceIncrement` is true),
    /// preventing repeated `syncRequest` replies or failed `updateApplicationContext` retries from inflating revision.
    func revisionForState(
        contentDigest: String,
        acknowledgedOperationIDs: [UUID],
        forceIncrement: Bool = false
    ) throws -> (sourceEpoch: UUID, revision: Int) {
        var metadata = load()
        let stateChanged = metadata.revision == 0
            || metadata.lastRevisionContentDigest != contentDigest
            || metadata.lastRevisionAckIDs != acknowledgedOperationIDs
        if stateChanged || forceIncrement {
            metadata.revision += 1
            metadata.lastRevisionContentDigest = contentDigest
            metadata.lastRevisionAckIDs = acknowledgedOperationIDs
            cachedMetadata = metadata
            try writeAtomically(metadata)
        }
        return (metadata.sourceEpoch, metadata.revision)
    }

    func shouldPush(contentDigest: String, acknowledgedOperationIDs: [UUID], force: Bool) -> Bool {
        if force { return true }
        let metadata = load()
        return metadata.lastPushedContentDigest != contentDigest
            || metadata.lastPushedAckIDs != acknowledgedOperationIDs
    }

    func markPushed(revision: Int, contentDigest: String, acknowledgedOperationIDs: [UUID]) throws {
        var metadata = load()
        metadata.revision = max(metadata.revision, revision)
        metadata.lastRevisionContentDigest = contentDigest
        metadata.lastRevisionAckIDs = acknowledgedOperationIDs
        metadata.lastPushedContentDigest = contentDigest
        metadata.lastPushedAckIDs = acknowledgedOperationIDs
        cachedMetadata = metadata
        try writeAtomically(metadata)
    }

    private func writeAtomically(_ metadata: Metadata) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try JSONEncoder().encode(metadata)
        try data.write(to: fileURL, options: .atomic)
    }
}
