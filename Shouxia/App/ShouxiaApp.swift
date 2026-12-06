import SwiftUI
#if os(iOS)
import UIKit

final class ShouxiaAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        PhoneWatchSyncController.shared.activate()
        return true
    }
}
#endif

@main
struct ShouxiaApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(ShouxiaAppDelegate.self) private var appDelegate
    #endif

    init() {
        ShouxiaShortcuts.updateAppShortcutParameters()
        PhoneWatchSyncController.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            InboxView()
        }
    }
}
