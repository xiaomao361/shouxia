import Foundation

enum WatchWidgetKind {
    static let pickup = "WatchPickupWidget"
}

/// Display-only contract shared between `ShouxiaWatch` and `ShouxiaWatchWidgets`.
/// Never contains raw SMS text, fingerprints, history, or write commands.
struct WatchWidgetSnapshot: Codable, Equatable, Sendable {
    static let schemaVersion = 1
    static let maxItems = 3

    struct Item: Codable, Equatable, Identifiable, Sendable {
        let id: UUID
        let code: String
        let location: String
        let platformKey: String?
        let usesCommonLocation: Bool
    }

    let version: Int
    let updatedAt: Date
    let hasSynced: Bool
    let isAvailable: Bool
    let pendingCount: Int
    let pendingSyncCount: Int
    let items: [Item]

    var isSupportedVersion: Bool {
        version == Self.schemaVersion
    }

    var primaryItem: Item? {
        items.first
    }

    static func make(
        from localState: WatchLocalSyncState,
        sortOrder: WatchPickupSortOrder = .newestFirst,
        at date: Date = Date()
    ) -> Self {
        let merged = WatchStateMerger.merge(state: localState, sortOrder: sortOrder)
        let hasSynced = localState.remoteSnapshot != nil || localState.lastSyncedAt != nil
        let pendingItems = merged.displayedPendingItems
        return Self(
            version: schemaVersion,
            updatedAt: date,
            hasSynced: hasSynced,
            isAvailable: merged.isSourceAvailable,
            pendingCount: pendingItems.count,
            pendingSyncCount: merged.pendingSyncCount,
            items: pendingItems.prefix(maxItems).map { item in
                Item(
                    id: item.id,
                    code: item.code,
                    location: item.location,
                    platformKey: item.platformKey,
                    usesCommonLocation: item.usesCommonLocation
                )
            }
        )
    }

    static func waitingForSync(at date: Date = Date()) -> Self {
        Self(
            version: schemaVersion,
            updatedAt: date,
            hasSynced: false,
            isAvailable: true,
            pendingCount: 0,
            pendingSyncCount: 0,
            items: []
        )
    }

    static func unavailable(at date: Date = Date()) -> Self {
        Self(
            version: schemaVersion,
            updatedAt: date,
            hasSynced: true,
            isAvailable: false,
            pendingCount: 0,
            pendingSyncCount: 0,
            items: []
        )
    }

    /// Compare user-visible content ignoring `updatedAt` so identical refreshes avoid redundant widget reloads.
    func hasSameContent(as other: Self) -> Bool {
        version == other.version
            && hasSynced == other.hasSynced
            && isAvailable == other.isAvailable
            && pendingCount == other.pendingCount
            && pendingSyncCount == other.pendingSyncCount
            && items == other.items
    }
}

enum WatchWidgetLink {
    static func url(id: UUID? = nil) -> URL {
        var components = URLComponents()
        components.scheme = "shouxia"
        components.host = "pickup"
        if let id {
            components.queryItems = [URLQueryItem(name: "id", value: id.uuidString)]
        }
        return components.url!
    }

    static func isPickupURL(_ url: URL) -> Bool {
        url.scheme == "shouxia" && url.host == "pickup"
    }

    static func recordID(in url: URL) -> UUID? {
        guard isPickupURL(url) else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "id" }?.value.flatMap(UUID.init(uuidString:))
    }
}

enum WatchWidgetSnapshotFile {
    static let appGroup = "group.com.zhouwei.shouxia"
    static let filename = "watch-widget-v1.json"

    enum SnapshotError: Error {
        case unavailable
        case missingAppGroup
    }

    static func sharedFileURL(appGroup: String = Self.appGroup) -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent(filename, isDirectory: false)
    }

    static func read(from url: URL) throws -> WatchWidgetSnapshot {
        let data = try Data(contentsOf: url)
        let snapshot = try JSONDecoder().decode(WatchWidgetSnapshot.self, from: data)
        guard snapshot.isSupportedVersion else {
            throw SnapshotError.unavailable
        }
        return snapshot
    }

    static func write(_ snapshot: WatchWidgetSnapshot, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try JSONEncoder().encode(snapshot)
        #if os(watchOS) || os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }
}
