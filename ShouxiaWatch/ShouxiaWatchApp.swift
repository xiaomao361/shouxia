import SwiftUI
import WatchKit

struct WatchDeepLinkRequest: Equatable {
    let token: UUID
    let recordID: UUID?
}

final class ShouxiaWatchAppDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() {
        WatchSyncRuntime.shared.activateSynchronously()
    }

    func handle(_ backgroundTasks: Set<WKRefreshBackgroundTask>) {
        for task in backgroundTasks {
            switch task {
            case let connectivityTask as WKWatchConnectivityRefreshBackgroundTask:
                WatchSyncRuntime.shared.handleWatchConnectivityBackgroundTask(connectivityTask)
            case let snapshotTask as WKSnapshotRefreshBackgroundTask:
                snapshotTask.setTaskCompleted(
                    restoredDefaultState: true,
                    estimatedSnapshotExpiration: Date.distantFuture,
                    userInfo: nil
                )
            default:
                task.setTaskCompletedWithSnapshot(false)
            }
        }
    }
}

@main
struct ShouxiaWatchApp: App {
    @WKApplicationDelegateAdaptor(ShouxiaWatchAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var store = WatchPickupStore()
    @State private var previousPhase: ScenePhase = .inactive
    @State private var deepLinkRequest: WatchDeepLinkRequest?

    var body: some Scene {
        WindowGroup {
            WatchPickupListView(store: store, deepLinkRequest: $deepLinkRequest)
                .onAppear {
                    store.start()
                }
                .onOpenURL { url in
                    guard WatchWidgetLink.isPickupURL(url) else { return }
                    deepLinkRequest = WatchDeepLinkRequest(
                        token: UUID(),
                        recordID: WatchWidgetLink.recordID(in: url)
                    )
                }
                .onChange(of: scenePhase) { phase in
                    if phase == .active {
                        store.handleBecameActive(fromInactive: previousPhase == .inactive)
                    }
                    previousPhase = phase
                }
        }
    }
}
