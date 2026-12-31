import Combine
import Foundation
import WatchKit

@MainActor
final class WatchPickupStore: ObservableObject {
    @Published private(set) var pendingItems: [WatchPickupItem] = []
    @Published private(set) var connectionState: WatchConnectionState = .inactive
    @Published private(set) var syncPhase: WatchSyncPhase = .neverSynced
    @Published private(set) var isRefreshing = false
    @Published private(set) var pendingOperationCount = 0
    @Published private(set) var showsPendingSyncIndicator = false
    @Published private(set) var completedCount = 0
    @Published private(set) var handedOffCount = 0
    @Published private(set) var lastSyncedAt: Date?
    @Published private(set) var notice: WatchStatusNotice?
    @Published var sortOrder: WatchPickupSortOrder = .newestFirst {
        didSet {
            UserDefaults.standard.set(sortOrder.rawValue, forKey: Self.sortOrderDefaultsKey)
            if let latestState {
                applyMerged(from: latestState.localState)
                WatchWidgetPublisher.publish(localState: latestState.localState, sortOrder: sortOrder)
            }
        }
    }

    private static let sortOrderDefaultsKey = "watchPickupSortOrder"
    private static let pendingIndicatorGraceNanoseconds: UInt64 = 1_200_000_000

    private let engine: WatchSyncClientEngine
    private var latestState: WatchClientState?
    private var lastAppliedSequence: UInt64 = 0
    private var pendingIndicatorTask: Task<Void, Never>?
    private var started = false

    init() {
        let initialSortOrder: WatchPickupSortOrder
        if let saved = UserDefaults.standard.string(forKey: Self.sortOrderDefaultsKey),
           let order = WatchPickupSortOrder(rawValue: saved) {
            initialSortOrder = order
        } else {
            initialSortOrder = .newestFirst
        }
        self.sortOrder = initialSortOrder

        // Local-first bootstrap: hydrate persisted snapshot & pending operations synchronously
        // so the very first SwiftUI frame renders local data with zero flicker or sync blocking.
        let bootstrapLocalState = WatchLocalSyncStore.loadBootstrapState()
        let bootstrapMerged = WatchStateMerger.merge(state: bootstrapLocalState, sortOrder: initialSortOrder)
        self.pendingItems = bootstrapMerged.displayedPendingItems
        self.pendingOperationCount = bootstrapMerged.pendingSyncCount
        self.showsPendingSyncIndicator = bootstrapMerged.pendingSyncCount > 0
        self.completedCount = bootstrapMerged.completedCount
        self.handedOffCount = bootstrapMerged.handedOffCount
        self.lastSyncedAt = bootstrapMerged.lastSyncedAt
        if !bootstrapMerged.isSourceAvailable {
            self.syncPhase = .sourceUnavailable
        } else if bootstrapMerged.pendingSyncCount > 0 {
            self.syncPhase = .pendingUpload(
                count: bootstrapMerged.pendingSyncCount,
                lastSyncedAt: bootstrapMerged.lastSyncedAt
            )
        } else if let syncedAt = bootstrapMerged.lastSyncedAt {
            self.syncPhase = .offlineCached(syncedAt)
        } else {
            self.syncPhase = .neverSynced
        }

        WatchWidgetPublisher.publish(localState: bootstrapLocalState, sortOrder: initialSortOrder)

        let runtime = WatchSyncRuntime.shared
        self.engine = runtime.engine
        let box = WeakStoreBox()
        box.store = self
        runtime.setStateObserver { state in
            Task { @MainActor in
                box.store?.apply(state)
            }
        }
        runtime.activateSynchronously()
    }

    func start() {
        guard !started else { return }
        started = true
        let currentOrder = sortOrder
        Task { [engine] in
            await engine.start()
            let state = await engine.currentState()
            WatchWidgetPublisher.publish(localState: state.localState, sortOrder: currentOrder, forceReload: true)
        }
    }

    func handleBecameActive(fromInactive: Bool = false) {
        if !started {
            start()
            return
        }
        let currentOrder = sortOrder
        Task { [engine] in
            await engine.handleBecameActive(fromInactive: fromInactive)
            let state = await engine.currentState()
            WatchWidgetPublisher.publish(localState: state.localState, sortOrder: currentOrder, forceReload: true)
        }
    }

    func refresh() {
        let currentOrder = sortOrder
        Task { [engine] in
            await engine.requestSyncFromPhone(userInitiated: true)
            let state = await engine.currentState()
            WatchWidgetPublisher.publish(localState: state.localState, sortOrder: currentOrder, forceReload: true)
        }
    }

    func retryPendingOperations() {
        Task {
            await engine.flushPendingOperations()
        }
    }

    func toggleSortOrder() {
        sortOrder = sortOrder.next
    }

    func markCompleted(_ item: WatchPickupItem) {
        WKInterfaceDevice.current().play(.success)
        // Immediate local UI feedback: remove from current list without waiting for actor roundtrip;
        // `WatchSyncClientEngine.markCompleted` immediately persists and publishes authoritative merged state.
        pendingItems.removeAll { $0.id == item.id }
        Task {
            _ = await engine.markCompleted(item)
        }
    }

    func dismissNotice() {
        Task {
            await engine.dismissNotice()
        }
    }

    func containsPendingItem(id: UUID) -> Bool {
        pendingItems.contains { $0.id == id }
    }

    private func apply(_ state: WatchClientState) {
        // Guard against out-of-order unstructured MainActor task delivery.
        guard state.sequence >= lastAppliedSequence else { return }
        lastAppliedSequence = state.sequence
        latestState = state
        connectionState = state.connectionState
        syncPhase = state.syncPhase
        isRefreshing = state.isRefreshing
        notice = state.notice
        applyMerged(from: state.localState)
        updatePendingSyncIndicatorVisibility()
    }

    private func applyMerged(from localState: WatchLocalSyncState) {
        let merged = WatchStateMerger.merge(state: localState, sortOrder: sortOrder)
        pendingItems = merged.displayedPendingItems
        pendingOperationCount = merged.pendingSyncCount
        completedCount = merged.completedCount
        handedOffCount = merged.handedOffCount
        lastSyncedAt = merged.lastSyncedAt
    }

    private func updatePendingSyncIndicatorVisibility() {
        guard pendingOperationCount > 0 else {
            pendingIndicatorTask?.cancel()
            pendingIndicatorTask = nil
            showsPendingSyncIndicator = false
            return
        }

        if !connectionState.isReachable {
            pendingIndicatorTask?.cancel()
            pendingIndicatorTask = nil
            showsPendingSyncIndicator = true
            return
        }

        guard !showsPendingSyncIndicator, pendingIndicatorTask == nil else {
            return
        }

        let grace = Self.pendingIndicatorGraceNanoseconds
        pendingIndicatorTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: grace)
            guard !Task.isCancelled, let self else { return }
            self.pendingIndicatorTask = nil
            if self.pendingOperationCount > 0 {
                self.showsPendingSyncIndicator = true
            }
        }
    }
}

private final class WeakStoreBox: @unchecked Sendable {
    weak var store: WatchPickupStore?
}
