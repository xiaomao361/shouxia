import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Publishes Watch local-first state to the shared App Group for `ShouxiaWatchWidgets`.
/// Compares against the persisted on-disk snapshot (rather than an in-memory cache alone)
/// and supports explicit `forceReload` on foreground/background-refresh transitions so
/// any previously dropped watchOS widget reload self-heals automatically.
enum WatchWidgetPublisher {
    private static let sortOrderDefaultsKey = "watchPickupSortOrder"

    static func publish(
        localState: WatchLocalSyncState,
        sortOrder: WatchPickupSortOrder? = nil,
        forceReload: Bool = false,
        at date: Date = Date()
    ) {
        guard let url = WatchWidgetSnapshotFile.sharedFileURL() else {
            return
        }
        let resolvedOrder = sortOrder ?? savedSortOrder()
        let snapshot = WatchWidgetSnapshot.make(from: localState, sortOrder: resolvedOrder, at: date)

        let diskSnapshot = try? WatchWidgetSnapshotFile.read(from: url)
        let diskMatches = diskSnapshot?.hasSameContent(as: snapshot) == true

        if !diskMatches {
            do {
                try WatchWidgetSnapshotFile.write(snapshot, to: url)
            } catch {
                // Keep Watch app behavior resilient if the App Group container is temporarily unwritable.
                return
            }
        }

        if !diskMatches || forceReload {
            #if canImport(WidgetKit)
            WidgetCenter.shared.reloadTimelines(ofKind: WatchWidgetKind.pickup)
            #endif
        }
    }

    private static func savedSortOrder() -> WatchPickupSortOrder {
        guard let raw = UserDefaults.standard.string(forKey: sortOrderDefaultsKey),
              let order = WatchPickupSortOrder(rawValue: raw) else {
            return .newestFirst
        }
        return order
    }
}
