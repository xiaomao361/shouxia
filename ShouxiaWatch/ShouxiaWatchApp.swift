import SwiftUI

struct WatchDeepLinkRequest: Equatable {
    let token: UUID
    let recordID: UUID?
}

@main
struct ShouxiaWatchApp: App {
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
