import Foundation
import os
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Publishes Watch local-first state to the shared App Group for `ShouxiaWatchWidgets`.
/// Failures (for example, missing App Group during unsigned/personal-team local testing)
/// never disrupt Watch sync or UI rendering.
enum WatchWidgetPublisher {
    private static let sortOrderDefaultsKey = "watchPickupSortOrder"
    private static let lastPublished = OSAllocatedUnfairLock<WatchWidgetSnapshot?>(initialState: nil)

    static func publish(
        localState: WatchLocalSyncState,
        sortOrder: WatchPickupSortOrder? = nil,
        at date: Date = Date()
    ) {
        let resolvedOrder = sortOrder ?? savedSortOrder()
        let snapshot = WatchWidgetSnapshot.make(from: localState, sortOrder: resolvedOrder, at: date)

        let shouldWrite = lastPublished.withLock { previous -> Bool in
            if let previous, previous.hasSameContent(as: snapshot) {
                return false
            }
            return true
        }
        guard shouldWrite, let url = WatchWidgetSnapshotFile.sharedFileURL() else {
            return
        }

        do {
            try WatchWidgetSnapshotFile.write(snapshot, to: url)
            lastPublished.withLock { $0 = snapshot }
            #if canImport(WidgetKit)
            WidgetCenter.shared.reloadTimelines(ofKind: WatchWidgetKind.pickup)
            #endif
        } catch {
            // Keep Watch app behavior resilient if the App Group container is temporarily unwritable.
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
