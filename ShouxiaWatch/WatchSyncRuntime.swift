import Foundation
import WatchKit

/// Process-wide Watch sync runtime owned outside SwiftUI Views.
/// Activates `WCSession` synchronously during `applicationDidFinishLaunching` and keeps
/// `WKWatchConnectivityRefreshBackgroundTask` alive until all pending WatchConnectivity
/// deliveries, local persistence, and widget timeline reloads complete.
final class WatchSyncRuntime: @unchecked Sendable {
    static let shared = WatchSyncRuntime()

    let transport: WCSessionTransport
    let engine: WatchSyncClientEngine

    private let observerLock = NSLock()
    private var stateObserver: (@Sendable (WatchClientState) -> Void)?

    private init() {
        let transport = WCSessionTransport()
        self.transport = transport

        let forwarder = StateObserverForwarder()
        self.engine = WatchSyncClientEngine(
            transport: transport,
            onStateChange: { state in
                forwarder.forward(state)
            },
            onWidgetStateChange: { localState in
                WatchWidgetPublisher.publish(localState: localState)
            }
        )
        forwarder.owner = self
    }

    func activateSynchronously() {
        engine.activateTransportSynchronously()
    }

    func setStateObserver(_ observer: (@Sendable (WatchClientState) -> Void)?) {
        observerLock.withLock {
            stateObserver = observer
        }
    }

    fileprivate func forwardState(_ state: WatchClientState) {
        let observer = observerLock.withLock { stateObserver }
        observer?(state)
    }

    @MainActor
    func handleWatchConnectivityBackgroundTask(_ task: WKWatchConnectivityRefreshBackgroundTask) {
        activateSynchronously()

        let completionGuard = BackgroundTaskCompletionGuard(task)
        Task { [transport, engine] in
            defer {
                Task { @MainActor in
                    completionGuard.complete()
                }
            }
            await transport.waitUntilBackgroundDeliveriesComplete(timeoutNanoseconds: 10_000_000_000)
            let convergedState = await engine.syncForBackgroundRefresh()
            WatchWidgetPublisher.publish(localState: convergedState, forceReload: true)
        }
    }
}

private final class StateObserverForwarder: @unchecked Sendable {
    weak var owner: WatchSyncRuntime?

    func forward(_ state: WatchClientState) {
        owner?.forwardState(state)
    }
}

@MainActor
private final class BackgroundTaskCompletionGuard {
    private var task: WKWatchConnectivityRefreshBackgroundTask?

    init(_ task: WKWatchConnectivityRefreshBackgroundTask) {
        self.task = task
    }

    func complete() {
        guard let pending = task else { return }
        task = nil
        pending.setTaskCompletedWithSnapshot(false)
    }
}
