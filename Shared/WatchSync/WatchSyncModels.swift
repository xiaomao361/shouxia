import CryptoKit
import Foundation

enum WatchPickupStatus: String, Codable, Equatable, Hashable, Sendable {
    case pending
    case completed
    case handedOff
    case archived

    var displayName: String {
        switch self {
        case .pending: "待取"
        case .completed: "已取"
        case .handedOff: "已交接"
        case .archived: "已归档"
        }
    }
}

enum WatchPickupSortOrder: String, Codable, CaseIterable, Equatable, Sendable {
    case newestFirst
    case byLocation

    var displayName: String {
        switch self {
        case .newestFirst: "按入库时间"
        case .byLocation: "按取件点"
        }
    }

    var shortLabel: String {
        switch self {
        case .newestFirst: "时间"
        case .byLocation: "地点"
        }
    }

    var next: WatchPickupSortOrder {
        switch self {
        case .newestFirst: .byLocation
        case .byLocation: .newestFirst
        }
    }
}

/// Minimal Watch-facing DTO. Never carries raw SMS bodies, fingerprints, or full history.
struct WatchPickupItem: Codable, Equatable, Hashable, Identifiable, Sendable {
    let id: UUID
    let code: String
    let location: String
    let locationKey: String
    let usesCommonLocation: Bool
    let brandLabel: String?
    let platformKey: String?
    let createdAt: Date
    let status: WatchPickupStatus
    let recordVersion: String

    /// Deterministic version token computed from observable record fields so conflict detection
    /// works without mutating or migrating `PickupRecord`'s on-disk JSON schema.
    static func computeRecordVersion(
        id: UUID,
        code: String,
        location: String?,
        platform: String?,
        status: WatchPickupStatus,
        createdAt: Date,
        completedAt: Date?,
        handedOffAt: Date?,
        archivedAt: Date?
    ) -> String {
        func stamp(_ date: Date?) -> String {
            guard let date else { return "-" }
            return String(Int64((date.timeIntervalSince1970 * 1_000).rounded()))
        }
        let parts = [
            id.uuidString,
            code,
            location ?? "",
            platform ?? "",
            status.rawValue,
            stamp(createdAt),
            stamp(completedAt),
            stamp(handedOffAt),
            stamp(archivedAt),
        ]
        let canonical = parts.map { "\($0.utf8.count):\($0)" }.joined(separator: "|")
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}

/// Formatting helpers for readable code display on small Apple Watch screens.
enum WatchCodeFormatter {
    static func isLongCode(_ code: String) -> Bool {
        code.count > 8
    }

    /// Splits long pickup codes cleanly for Watch screens:
    /// - Short codes (<= 8 chars) stay on one line.
    /// - Hyphenated codes wrap along hyphen boundaries, keeping `-` visible at line ends.
    /// - Long unhyphenated codes group into 4-character chunks (at most 2 chunks per line).
    static func displayLines(for rawCode: String, maxCharactersPerLine: Int = 9) -> [String] {
        let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return [""] }
        guard code.count > maxCharactersPerLine else { return [code] }

        if code.contains("-") {
            let segments = code.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            var lines: [String] = []
            var current = ""

            for (index, segment) in segments.enumerated() {
                let isLast = index == segments.count - 1
                let piece = isLast ? segment : "\(segment)-"

                if current.isEmpty {
                    if piece.count > maxCharactersPerLine {
                        lines.append(contentsOf: chunkPlainString(piece, chunkSize: 4, chunksPerLine: 2))
                    } else {
                        current = piece
                    }
                } else if current.count + piece.count <= maxCharactersPerLine {
                    current += piece
                } else {
                    lines.append(current)
                    if piece.count > maxCharactersPerLine {
                        lines.append(contentsOf: chunkPlainString(piece, chunkSize: 4, chunksPerLine: 2))
                        current = ""
                    } else {
                        current = piece
                    }
                }
            }
            if !current.isEmpty {
                lines.append(current)
            }
            return lines.isEmpty ? [code] : lines
        }

        return chunkPlainString(code, chunkSize: 4, chunksPerLine: 2)
    }

    private static func chunkPlainString(_ value: String, chunkSize: Int, chunksPerLine: Int) -> [String] {
        var chunks: [String] = []
        var cursor = value.startIndex
        while cursor < value.endIndex {
            let next = value.index(cursor, offsetBy: chunkSize, limitedBy: value.endIndex) ?? value.endIndex
            chunks.append(String(value[cursor..<next]))
            cursor = next
        }

        var lines: [String] = []
        var idx = 0
        while idx < chunks.count {
            let end = min(idx + chunksPerLine, chunks.count)
            lines.append(chunks[idx..<end].joined(separator: " "))
            idx = end
        }
        return lines
    }
}

/// Authoritative complete state snapshot published by iPhone via `updateApplicationContext`
/// (and opportunistically via `sendMessage` when reachable).
/// Carries `revision` for monotonicity and `acknowledgedOperationIDs` as a compact state watermark
/// so Watch can reconcile its pending queue even if discrete acks arrive out of order.
struct WatchSyncSnapshot: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 2
    static let supportedSchemaVersions: Set<Int> = [1, 2]

    struct StatusCounts: Codable, Equatable, Sendable {
        let completedCount: Int
        let handedOffCount: Int
        let archivedCount: Int

        static let zero = StatusCounts(completedCount: 0, handedOffCount: 0, archivedCount: 0)
    }

    let schemaVersion: Int
    let sourceEpoch: UUID?
    let revision: Int
    let generatedAt: Date
    let isAvailable: Bool
    let items: [WatchPickupItem]
    let statusCounts: StatusCounts
    let acknowledgedOperationIDs: [UUID]
    let contentDigest: String

    var snapshotVersion: Int { revision }

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case sourceEpoch
        case revision
        case snapshotVersion
        case generatedAt
        case isAvailable
        case items
        case statusCounts
        case acknowledgedOperationIDs
        case contentDigest
    }

    init(
        schemaVersion: Int = WatchSyncSnapshot.currentSchemaVersion,
        sourceEpoch: UUID? = nil,
        revision: Int,
        generatedAt: Date = Date(),
        isAvailable: Bool,
        items: [WatchPickupItem],
        statusCounts: StatusCounts = .zero,
        acknowledgedOperationIDs: [UUID] = [],
        contentDigest: String? = nil
    ) {
        let sortedPending = Self.sortPending(items.filter { $0.status == .pending })
        self.schemaVersion = schemaVersion
        self.sourceEpoch = sourceEpoch
        self.revision = revision
        self.generatedAt = generatedAt
        self.isAvailable = isAvailable
        self.items = isAvailable ? sortedPending : []
        self.statusCounts = isAvailable ? statusCounts : .zero
        self.acknowledgedOperationIDs = acknowledgedOperationIDs
        self.contentDigest = contentDigest ?? Self.computeContentDigest(
            isAvailable: isAvailable,
            items: self.items,
            statusCounts: self.statusCounts,
            acknowledgedOperationIDs: acknowledgedOperationIDs
        )
    }

    init(
        schemaVersion: Int = WatchSyncSnapshot.currentSchemaVersion,
        sourceEpoch: UUID? = nil,
        snapshotVersion: Int,
        generatedAt: Date = Date(),
        isAvailable: Bool,
        items: [WatchPickupItem],
        statusCounts: StatusCounts = .zero,
        acknowledgedOperationIDs: [UUID] = [],
        contentDigest: String? = nil
    ) {
        self.init(
            schemaVersion: schemaVersion,
            sourceEpoch: sourceEpoch,
            revision: snapshotVersion,
            generatedAt: generatedAt,
            isAvailable: isAvailable,
            items: items,
            statusCounts: statusCounts,
            acknowledgedOperationIDs: acknowledgedOperationIDs,
            contentDigest: contentDigest
        )
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        let sourceEpoch = try container.decodeIfPresent(UUID.self, forKey: .sourceEpoch)
        let revision = try container.decodeIfPresent(Int.self, forKey: .revision)
            ?? container.decode(Int.self, forKey: .snapshotVersion)
        let generatedAt = try container.decode(Date.self, forKey: .generatedAt)
        let isAvailable = try container.decode(Bool.self, forKey: .isAvailable)
        let items = try container.decode([WatchPickupItem].self, forKey: .items)
        let statusCounts = try container.decodeIfPresent(StatusCounts.self, forKey: .statusCounts) ?? .zero
        let ackIDs = try container.decodeIfPresent([UUID].self, forKey: .acknowledgedOperationIDs) ?? []
        let digest = try container.decodeIfPresent(String.self, forKey: .contentDigest)

        self.init(
            schemaVersion: schemaVersion,
            sourceEpoch: sourceEpoch,
            revision: revision,
            generatedAt: generatedAt,
            isAvailable: isAvailable,
            items: items,
            statusCounts: statusCounts,
            acknowledgedOperationIDs: ackIDs,
            contentDigest: digest
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encodeIfPresent(sourceEpoch, forKey: .sourceEpoch)
        try container.encode(revision, forKey: .revision)
        try container.encode(generatedAt, forKey: .generatedAt)
        try container.encode(isAvailable, forKey: .isAvailable)
        try container.encode(items, forKey: .items)
        try container.encode(statusCounts, forKey: .statusCounts)
        try container.encode(acknowledgedOperationIDs, forKey: .acknowledgedOperationIDs)
        try container.encode(contentDigest, forKey: .contentDigest)
    }

    static func unavailable(
        sourceEpoch: UUID? = nil,
        revision: Int,
        acknowledgedOperationIDs: [UUID] = [],
        at date: Date = Date()
    ) -> WatchSyncSnapshot {
        WatchSyncSnapshot(
            sourceEpoch: sourceEpoch,
            revision: revision,
            generatedAt: date,
            isAvailable: false,
            items: [],
            statusCounts: .zero,
            acknowledgedOperationIDs: acknowledgedOperationIDs
        )
    }

    var isSupportedVersion: Bool {
        Self.supportedSchemaVersions.contains(schemaVersion)
    }

    func pendingItems(
        sortedBy order: WatchPickupSortOrder = .newestFirst,
        excludingRecordIDs excludedIDs: Set<UUID> = []
    ) -> [WatchPickupItem] {
        let filtered = items.filter { $0.status == .pending && !excludedIDs.contains($0.id) }
        switch order {
        case .newestFirst:
            return Self.sortPending(filtered)
        case .byLocation:
            let newestFirst = Self.sortPending(filtered)
            var locationOrder: [String] = []
            for item in newestFirst where !locationOrder.contains(item.locationKey) {
                locationOrder.append(item.locationKey)
            }
            return locationOrder.flatMap { key in
                newestFirst.filter { $0.locationKey == key }
            }
        }
    }

    static func sortPending(_ items: [WatchPickupItem]) -> [WatchPickupItem] {
        items.sorted { lhs, rhs in
            if lhs.createdAt == rhs.createdAt {
                return lhs.id.uuidString < rhs.id.uuidString
            }
            return lhs.createdAt > rhs.createdAt
        }
    }

    static func computeContentDigest(
        isAvailable: Bool,
        items: [WatchPickupItem],
        statusCounts: StatusCounts,
        acknowledgedOperationIDs: [UUID] = []
    ) -> String {
        var parts: [String] = [
            isAvailable ? "1" : "0",
            "\(statusCounts.completedCount)",
            "\(statusCounts.handedOffCount)",
            "\(statusCounts.archivedCount)",
        ]
        for item in items {
            parts.append(item.id.uuidString)
            parts.append(item.recordVersion)
            parts.append(item.location)
            parts.append(item.brandLabel ?? "")
            parts.append(item.usesCommonLocation ? "1" : "0")
        }
        for opID in acknowledgedOperationIDs {
            parts.append("ack:" + opID.uuidString)
        }
        let canonical = parts.map { "\($0.utf8.count):\($0)" }.joined(separator: "|")
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// Durable Watch-to-iPhone intent operation. Identified by `operationID` for end-to-end idempotency.
struct WatchPickupOperation: Codable, Equatable, Identifiable, Sendable {
    enum Action: String, Codable, Equatable, Sendable {
        case markCompleted
    }

    typealias Kind = Action

    let operationID: UUID
    let recordID: UUID
    let action: Action
    let expectedRevision: Int
    let expectedRecordVersion: String
    let expectedCode: String
    let createdAt: Date
    var attemptCount: Int
    var lastAttemptAt: Date?
    var lastFailureReason: String?

    var id: UUID { operationID }
    var kind: Action { action }

    enum CodingKeys: String, CodingKey {
        case operationID
        case recordID
        case action
        case kind
        case expectedRevision
        case expectedRecordVersion
        case expectedCode
        case createdAt
        case attemptCount
        case lastAttemptAt
        case lastFailureReason
    }

    init(
        operationID: UUID = UUID(),
        recordID: UUID,
        action: Action = .markCompleted,
        expectedRevision: Int = 0,
        expectedRecordVersion: String,
        expectedCode: String,
        createdAt: Date = Date(),
        attemptCount: Int = 0,
        lastAttemptAt: Date? = nil,
        lastFailureReason: String? = nil
    ) {
        self.operationID = operationID
        self.recordID = recordID
        self.action = action
        self.expectedRevision = expectedRevision
        self.expectedRecordVersion = expectedRecordVersion
        self.expectedCode = expectedCode
        self.createdAt = createdAt
        self.attemptCount = attemptCount
        self.lastAttemptAt = lastAttemptAt
        self.lastFailureReason = lastFailureReason
    }

    init(
        operationID: UUID = UUID(),
        recordID: UUID,
        kind: Action,
        expectedRecordVersion: String,
        expectedCode: String,
        createdAt: Date = Date(),
        attemptCount: Int = 0,
        lastAttemptAt: Date? = nil
    ) {
        self.init(
            operationID: operationID,
            recordID: recordID,
            action: kind,
            expectedRevision: 0,
            expectedRecordVersion: expectedRecordVersion,
            expectedCode: expectedCode,
            createdAt: createdAt,
            attemptCount: attemptCount,
            lastAttemptAt: lastAttemptAt,
            lastFailureReason: nil
        )
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        operationID = try container.decode(UUID.self, forKey: .operationID)
        recordID = try container.decode(UUID.self, forKey: .recordID)
        action = try container.decodeIfPresent(Action.self, forKey: .action)
            ?? container.decode(Action.self, forKey: .kind)
        expectedRevision = try container.decodeIfPresent(Int.self, forKey: .expectedRevision) ?? 0
        expectedRecordVersion = try container.decode(String.self, forKey: .expectedRecordVersion)
        expectedCode = try container.decode(String.self, forKey: .expectedCode)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        attemptCount = try container.decodeIfPresent(Int.self, forKey: .attemptCount) ?? 0
        lastAttemptAt = try container.decodeIfPresent(Date.self, forKey: .lastAttemptAt)
        lastFailureReason = try container.decodeIfPresent(String.self, forKey: .lastFailureReason)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(operationID, forKey: .operationID)
        try container.encode(recordID, forKey: .recordID)
        try container.encode(action, forKey: .action)
        try container.encode(expectedRevision, forKey: .expectedRevision)
        try container.encode(expectedRecordVersion, forKey: .expectedRecordVersion)
        try container.encode(expectedCode, forKey: .expectedCode)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(attemptCount, forKey: .attemptCount)
        try container.encodeIfPresent(lastAttemptAt, forKey: .lastAttemptAt)
        try container.encodeIfPresent(lastFailureReason, forKey: .lastFailureReason)
    }
}

/// Authoritative acknowledgement produced by iPhone ONLY after validation and repository persistence.
struct WatchOperationAck: Codable, Equatable, Sendable {
    enum Outcome: String, Codable, Equatable, Sendable {
        case applied
        case duplicateIgnored
        case alreadyCompleted
        case alreadyHandedOff
        case alreadyArchived
        case recordDeleted
        case recordModified
        case persistenceFailed
    }

    let operationID: UUID
    let recordID: UUID
    let outcome: Outcome
    let processedAt: Date
    let snapshotRevision: Int?

    var snapshotVersion: Int? { snapshotRevision }

    enum CodingKeys: String, CodingKey {
        case operationID
        case recordID
        case outcome
        case processedAt
        case snapshotRevision
        case snapshotVersion
    }

    init(
        operationID: UUID,
        recordID: UUID,
        outcome: Outcome,
        processedAt: Date,
        snapshotRevision: Int?
    ) {
        self.operationID = operationID
        self.recordID = recordID
        self.outcome = outcome
        self.processedAt = processedAt
        self.snapshotRevision = snapshotRevision
    }

    init(
        operationID: UUID,
        recordID: UUID,
        outcome: Outcome,
        processedAt: Date,
        snapshotVersion: Int?
    ) {
        self.init(
            operationID: operationID,
            recordID: recordID,
            outcome: outcome,
            processedAt: processedAt,
            snapshotRevision: snapshotVersion
        )
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        operationID = try container.decode(UUID.self, forKey: .operationID)
        recordID = try container.decode(UUID.self, forKey: .recordID)
        outcome = try container.decode(Outcome.self, forKey: .outcome)
        processedAt = try container.decode(Date.self, forKey: .processedAt)
        snapshotRevision = try container.decodeIfPresent(Int.self, forKey: .snapshotRevision)
            ?? container.decodeIfPresent(Int.self, forKey: .snapshotVersion)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(operationID, forKey: .operationID)
        try container.encode(recordID, forKey: .recordID)
        try container.encode(outcome, forKey: .outcome)
        try container.encode(processedAt, forKey: .processedAt)
        try container.encodeIfPresent(snapshotRevision, forKey: .snapshotRevision)
    }

    /// Only terminal outcomes remove an operation from Watch's durable queue.
    /// Persistence failures keep the operation queued for retry.
    var shouldRemoveFromQueue: Bool {
        outcome != .persistenceFailed
    }

    /// True if iPhone's persisted state reflects this record as no longer pending,
    /// so Watch should keep suppressing it until a snapshot >= `snapshotRevision` arrives.
    var suppressesRecordUntilSnapshot: Bool {
        switch outcome {
        case .applied, .alreadyCompleted, .alreadyHandedOff, .alreadyArchived, .recordDeleted:
            true
        case .duplicateIgnored, .recordModified, .persistenceFailed:
            false
        }
    }

    var isConflict: Bool {
        switch outcome {
        case .alreadyHandedOff, .alreadyArchived, .recordDeleted, .recordModified:
            true
        case .applied, .duplicateIgnored, .alreadyCompleted, .persistenceFailed:
            false
        }
    }

    var userFacingConflictMessage: String? {
        switch outcome {
        case .alreadyHandedOff:
            "该包裹已在 iPhone 交接给他人"
        case .alreadyArchived:
            "该包裹已在 iPhone 归档"
        case .recordDeleted:
            "该包裹已在 iPhone 删除"
        case .recordModified:
            "该包裹取件码已在 iPhone 更新，请确认后再标记"
        case .persistenceFailed:
            "iPhone 暂未保存成功，将在下次连接时重试"
        case .applied, .duplicateIgnored, .alreadyCompleted:
            nil
        }
    }
}

// MARK: - Wire Codec for WatchConnectivity Property-List Dictionaries

enum WatchSyncEnvelopeKind: String, Sendable {
    case applicationContext
    case snapshotMessage
    case operation
    case operationAck
    case syncRequest
}

/// Legacy v1 envelope kept purely for decoding in-flight payloads across upgrades.
private struct LegacyWatchApplicationContextPayload: Codable {
    let snapshot: WatchSyncSnapshot
    let recentAcks: [WatchOperationAck]
}

struct WatchOperationReplyPayload: Codable, Equatable, Sendable {
    let ack: WatchOperationAck
    let snapshot: WatchSyncSnapshot?
}

enum WatchSyncCodecError: Error, Equatable {
    case unsupportedProtocolVersion
    case unexpectedKind
    case missingPayload
}

enum WatchSyncCodec {
    static let protocolVersion = 2
    static let supportedProtocolVersions: Set<Int> = [1, 2]

    private enum Key {
        static let version = "v"
        static let kind = "k"
        static let payload = "p"
        static let operationID = "op"
    }

    static func envelopeKind(in dictionary: [String: Any]) -> WatchSyncEnvelopeKind? {
        guard let version = dictionary[Key.version] as? Int,
              supportedProtocolVersions.contains(version),
              let rawKind = dictionary[Key.kind] as? String
        else {
            return nil
        }
        return WatchSyncEnvelopeKind(rawValue: rawKind)
    }

    static func operationID(in dictionary: [String: Any]) -> UUID? {
        guard let raw = dictionary[Key.operationID] as? String else { return nil }
        return UUID(uuidString: raw)
    }

    /// `updateApplicationContext` carries ONLY the latest complete state snapshot.
    static func encodeApplicationContext(snapshot: WatchSyncSnapshot) throws -> [String: Any] {
        [
            Key.version: protocolVersion,
            Key.kind: WatchSyncEnvelopeKind.applicationContext.rawValue,
            Key.payload: try JSONEncoder().encode(snapshot),
        ]
    }

    static func decodeApplicationContext(_ dictionary: [String: Any]) throws -> WatchSyncSnapshot {
        try validate(dictionary, expectedKind: .applicationContext)
        guard let data = dictionary[Key.payload] as? Data else {
            throw WatchSyncCodecError.missingPayload
        }
        if let snapshot = try? JSONDecoder().decode(WatchSyncSnapshot.self, from: data) {
            return snapshot
        }
        // Backward compatibility for v1 payloads still buffered in WCSession during app upgrade.
        let legacy = try JSONDecoder().decode(LegacyWatchApplicationContextPayload.self, from: data)
        let mergedAckIDs = Array(Set(legacy.snapshot.acknowledgedOperationIDs + legacy.recentAcks.filter(\.shouldRemoveFromQueue).map(\.operationID)))
        return WatchSyncSnapshot(
            schemaVersion: legacy.snapshot.schemaVersion,
            sourceEpoch: legacy.snapshot.sourceEpoch,
            revision: legacy.snapshot.revision,
            generatedAt: legacy.snapshot.generatedAt,
            isAvailable: legacy.snapshot.isAvailable,
            items: legacy.snapshot.items,
            statusCounts: legacy.snapshot.statusCounts,
            acknowledgedOperationIDs: mergedAckIDs
        )
    }

    static func encodeSnapshotMessage(snapshot: WatchSyncSnapshot) throws -> [String: Any] {
        [
            Key.version: protocolVersion,
            Key.kind: WatchSyncEnvelopeKind.snapshotMessage.rawValue,
            Key.payload: try JSONEncoder().encode(snapshot),
        ]
    }

    static func decodeSnapshotMessage(_ dictionary: [String: Any]) throws -> WatchSyncSnapshot {
        try validate(dictionary, expectedKind: .snapshotMessage)
        guard let data = dictionary[Key.payload] as? Data else {
            throw WatchSyncCodecError.missingPayload
        }
        if let snapshot = try? JSONDecoder().decode(WatchSyncSnapshot.self, from: data) {
            return snapshot
        }
        let legacy = try JSONDecoder().decode(LegacyWatchApplicationContextPayload.self, from: data)
        return legacy.snapshot
    }

    static func encodeOperation(_ operation: WatchPickupOperation) throws -> [String: Any] {
        [
            Key.version: protocolVersion,
            Key.kind: WatchSyncEnvelopeKind.operation.rawValue,
            Key.operationID: operation.operationID.uuidString,
            Key.payload: try JSONEncoder().encode(operation),
        ]
    }

    static func decodeOperation(_ dictionary: [String: Any]) throws -> WatchPickupOperation {
        try validate(dictionary, expectedKind: .operation)
        guard let data = dictionary[Key.payload] as? Data else {
            throw WatchSyncCodecError.missingPayload
        }
        return try JSONDecoder().decode(WatchPickupOperation.self, from: data)
    }

    static func encodeOperationReply(
        ack: WatchOperationAck,
        snapshot: WatchSyncSnapshot?
    ) throws -> [String: Any] {
        let body = WatchOperationReplyPayload(ack: ack, snapshot: snapshot)
        return [
            Key.version: protocolVersion,
            Key.kind: WatchSyncEnvelopeKind.operationAck.rawValue,
            Key.operationID: ack.operationID.uuidString,
            Key.payload: try JSONEncoder().encode(body),
        ]
    }

    static func decodeOperationReply(_ dictionary: [String: Any]) throws -> WatchOperationReplyPayload {
        try validate(dictionary, expectedKind: .operationAck)
        guard let data = dictionary[Key.payload] as? Data else {
            throw WatchSyncCodecError.missingPayload
        }
        return try JSONDecoder().decode(WatchOperationReplyPayload.self, from: data)
    }

    static func encodeSyncRequest() -> [String: Any] {
        [
            Key.version: protocolVersion,
            Key.kind: WatchSyncEnvelopeKind.syncRequest.rawValue,
        ]
    }

    private static func validate(
        _ dictionary: [String: Any],
        expectedKind: WatchSyncEnvelopeKind
    ) throws {
        guard let version = dictionary[Key.version] as? Int,
              supportedProtocolVersions.contains(version)
        else {
            throw WatchSyncCodecError.unsupportedProtocolVersion
        }
        guard let rawKind = dictionary[Key.kind] as? String,
              rawKind == expectedKind.rawValue
        else {
            throw WatchSyncCodecError.unexpectedKind
        }
    }
}
