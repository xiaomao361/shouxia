import SwiftUI

@main
struct ShouxiaWatchApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var store = WatchPickupStore()
    @State private var previousPhase: ScenePhase = .inactive

    var body: some Scene {
        WindowGroup {
            WatchPickupListView(store: store)
                .onAppear {
                    store.start()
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
