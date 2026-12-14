import Foundation

struct PickupRecord: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let rawText: String
    var code: String
    var location: String?
    let platform: String?
    let createdAt: Date
    let source: PickupSource
    let fingerprint: String
    var importBatchID: UUID?
    var locationSource: PickupLocationSource?
    var handedOffAt: Date?
    var completedAt: Date?
    var archivedAt: Date?

    init(
        id: UUID,
        rawText: String,
        code: String,
        location: String?,
        platform: String?,
        createdAt: Date,
        source: PickupSource,
        fingerprint: String,
        importBatchID: UUID? = nil,
        locationSource: PickupLocationSource? = nil,
        handedOffAt: Date? = nil,
        completedAt: Date?,
        archivedAt: Date?
    ) {
        self.id = id
        self.rawText = rawText
        self.code = code
        self.location = location
        self.platform = platform
        self.createdAt = createdAt
        self.source = source
        self.fingerprint = fingerprint
        self.importBatchID = importBatchID
        self.locationSource = locationSource
        self.handedOffAt = handedOffAt
        self.completedAt = completedAt
        self.archivedAt = archivedAt
    }

    var isCompleted: Bool {
        completedAt != nil
    }

    var isHandedOff: Bool {
        handedOffAt != nil
    }

    var isArchived: Bool {
        archivedAt != nil
    }

    var normalizedLocation: String? {
        guard let location else { return nil }
        let normalized = location
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return normalized.isEmpty ? nil : normalized
    }

    func sharesPickupLocation(with other: PickupRecord) -> Bool {
        guard let normalizedLocation else { return false }
        return normalizedLocation == other.normalizedLocation
    }

    func sharesPickupGroup(with other: PickupRecord) -> Bool {
        if let importBatchID, importBatchID == other.importBatchID {
            return true
        }
        return sharesPickupLocation(with: other)
    }

    static func hasConfirmedSharedLocation(_ records: [PickupRecord]) -> Bool {
        guard let location = records.first?.normalizedLocation else { return false }
        return records.allSatisfy {
            ($0.locationSource == .recognized || $0.locationSource == .userEdited)
                && $0.normalizedLocation == location
        }
    }

    static func completionScope(_ records: [PickupRecord]) -> String {
        let locations = Set(records.compactMap(\.normalizedLocation))
        let unknown = records.filter { $0.normalizedLocation == nil }.count
        var parts: [String] = []
        if locations.count > 1 { parts.append("\(locations.count) 个地点") }
        if unknown > 0 { parts.append("\(unknown) 件地点待确认") }
        return parts.joined(separator: " · ")
    }

    static func groupDescription(for records: [PickupRecord]) -> String {
        guard let first = records.first, records.count > 1 else {
            return "把取件码给工作人员看"
        }
        if let batchID = first.importBatchID, records.allSatisfy({ $0.importBatchID == batchID }) {
            return "同批导入有 \(records.count) 个包裹"
        }
        if hasConfirmedSharedLocation(records) {
            return "同一地点有 \(records.count) 个包裹"
        }
        return "这一组有 \(records.count) 个包裹"
    }

    var locationDisplayName: String {
        if let location, !location.isEmpty {
            return location
        }
        return importBatchID == nil ? "地点待确认" : "同批导入 · 地点待确认"
    }
}

enum PickupLocationSource: String, Codable, Sendable {
    case recognized
    case commonDefault
    case userEdited
}

enum PickupRecordEditError: LocalizedError, Equatable {
    case missingRecord
    case emptyCode
    case invalidCode
    case locationTooLong

    var errorDescription: String? {
        switch self {
        case .missingRecord:
            "这条取件信息已经不存在了"
        case .emptyCode:
            "请填写取件码"
        case .invalidCode:
            "取件码请使用字母、数字和短横线，长度不超过 40 个字符"
        case .locationTooLong:
            "取件地点请控制在 80 个字符以内"
        }
    }
}

enum PickupSource: String, Codable, Sendable {
    case paste
    case smsAutomation
    case imageRecognition
    case sharedText
    case handoff

    var displayName: String {
        switch self {
        case .paste:
            "剪贴板"
        case .smsAutomation:
            "短信自动化"
        case .imageRecognition:
            "图片识别"
        case .sharedText:
            "文字分享"
        case .handoff:
            "他人托取"
        }
    }

    init(from decoder: Decoder) throws {
        let rawValue = try decoder.singleValueContainer().decode(String.self)
        if rawValue == "notificationAutomation" {
            self = .smsAutomation
            return
        }
        guard let source = Self(rawValue: rawValue) else {
            throw DecodingError.dataCorrupted(
                .init(
                    codingPath: decoder.codingPath,
                    debugDescription: "Unknown pickup source: \(rawValue)"
                )
            )
        }
        self = source
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

struct ParsedPickup: Equatable, Sendable {
    let rawText: String
    let code: String
    let location: String?
    let platform: String?
    let fingerprint: String
    var unresolvedNotificationCount = 0
    var locationRequiresConfirmation = false
}

enum PickupImportResult: Equatable, Sendable {
    case added(PickupRecord)
    case duplicate(PickupRecord)
    case batch(added: [PickupRecord], duplicateCount: Int, unresolvedCount: Int = 0)

    var addedRecords: [PickupRecord] {
        switch self {
        case let .added(record): [record]
        case .duplicate: []
        case let .batch(added, _, _): added
        }
    }

    var unresolvedCount: Int {
        if case let .batch(_, _, count) = self { return count }
        return 0
    }

    var partialMessage: String? {
        guard case let .batch(added, duplicates, unresolved) = self, unresolved > 0 else { return nil }
        var parts: [String] = []
        if !added.isEmpty { parts.append("已添加 \(added.count) 个取件码") }
        if duplicates > 0 { parts.append("\(duplicates) 个取件码已存在") }
        parts.append("另有 \(unresolved) 条通知未找到明确取件码，请单独核对")
        return parts.joined(separator: "；")
    }

}

enum PickupImportError: LocalizedError, Equatable {
    case emptyText
    case missingCode
    case tooLong
    case ambiguousCode

    var errorDescription: String? {
        switch self {
        case .ambiguousCode:
            "取件码需要核对或更正，请粘贴单独的完整取件码"
        case .tooLong:
            "文字太长，请只选择取件通知再试"
        case .emptyText:
            "剪贴板里没有可用文字"
        case .missingCode:
            "没有识别到取件码；可粘贴 4 至 8 位数字，或包含取件码的完整通知"
        }
    }
}

/// Presentation-only history filtering; legacy archive fields remain untouched.
enum PickupHistoryRange: String, CaseIterable, Identifiable {
    case recent = "最近 30 天"
    case all = "全部"
    var id: Self { self }

    func records(from records: [PickupRecord], now: Date = Date(), calendar: Calendar = .current) -> [PickupRecord] {
        // Today and the preceding 29 calendar days, including DST transitions.
        let start = calendar.date(byAdding: .day, value: -29, to: calendar.startOfDay(for: now))!
        return records.filter {
            ($0.isCompleted || $0.isArchived) && (self == .all || $0.historyDate >= start)
        }.sorted {
            if $0.historyDate == $1.historyDate { return $0.id.uuidString < $1.id.uuidString }
            return $0.historyDate > $1.historyDate
        }
    }
}

extension PickupRecord {
    var historyDate: Date { completedAt ?? handedOffAt ?? archivedAt ?? createdAt }
}
