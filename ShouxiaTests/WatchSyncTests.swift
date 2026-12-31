import XCTest
@testable import Shouxia

final class WatchSyncTests: XCTestCase {
    // MARK: - 1. Empty List & Initial Sync

    func testFirstSyncWithEmptyRepositoryProducesEmptySyncedSnapshot() async throws {
        let env = try TestSyncEnvironment()
        defer { env.cleanup() }

        await env.startBoth(reachable: true)
        await env.pump()

        let watchState = await env.watchEngine.currentState()
        XCTAssertEqual(watchState.snapshot?.items, [])
        XCTAssertTrue(watchState.displayedPendingItems(sortedBy: .newestFirst).isEmpty)
        XCTAssertEqual(watchState.pendingOperations, [])
        if case .synced = watchState.syncPhase {
            // expected
        } else {
            XCTFail("Expected synced phase, got \(watchState.syncPhase)")
        }
    }

    // MARK: - 2. Multiple Pending Records, Sorting, Status Separation & Privacy

    func testReviewedConflictAndPhoneOnlyDetailsKeepWatchSnapshotCompatible() async throws {
        let env = try TestSyncEnvironment()
        defer { env.cleanup() }

        let candidate = ImagePickupCandidate(code: "7-3-9012", location: nil, platform: "中通",
                                             confidence: 0.96, isLabelled: true, locationRequiresConfirmation: true)
        var review = PickupCandidateReview(candidates: [candidate])
        XCTAssertEqual(review.selectedCount, 0)
        review.setSelected(true, id: review.items[0].id)
        _ = try await env.repository.importImageCandidates(
            review.validatedSelection().map(\.candidate), defaultLocation: "常用驿站"
        )
        let imported = try await env.repository.records()
        var record = try XCTUnwrap(imported.first)
        let original = record.toWatchPickupItem()
        record.details = PickupDetails(carrier: "中通", service: "菜鸟驿站", compartment: "0512",
                                       schedule: .init(kind: .deadline, value: "18:30"), notificationCount: 2)
        XCTAssertEqual(record.toWatchPickupItem(), original)
        try env.seedRecords([record])
        await env.startBoth(reachable: true)
        await env.pump()

        let state = await env.watchEngine.currentState()
        let snapshot = try XCTUnwrap(state.snapshot)
        XCTAssertEqual(snapshot.items, [original])
        XCTAssertEqual(snapshot.statusCounts, .zero)
        XCTAssertEqual(original.code, candidate.code)
        XCTAssertEqual(original.brandLabel, "中通")
        XCTAssertEqual(original.locationKey, "")
        XCTAssertFalse(original.usesCommonLocation)
        XCTAssertTrue(original.location.contains("地点待确认"))
        let encoded = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        for field in ["details", "compartment", "notificationCount", "schedule", "菜鸟驿站", "常用驿站"] {
            XCTAssertFalse(encoded.contains(field), field)
        }
    }

    func testMultiplePendingRecordsSortFilterStatusesAndExcludePrivateFields() async throws {
        let env = try TestSyncEnvironment()
        defer { env.cleanup() }

        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let pendingOld = makeRecord(code: "1001", location: "北门驿站", platform: "中通", createdAt: now.addingTimeInterval(-300))
        let pendingMid = makeRecord(code: "1002", location: "南门快递柜", platform: "丰巢", createdAt: now.addingTimeInterval(-120))
        let pendingNew = makeRecord(code: "1003", location: "北门驿站", platform: "菜鸟", createdAt: now)
        var completed = makeRecord(code: "2001", location: "北门驿站", platform: "顺丰", createdAt: now.addingTimeInterval(-600))
        completed.completedAt = now.addingTimeInterval(-100)
        var handedOff = makeRecord(code: "2002", location: "西门驿站", platform: "京东", createdAt: now.addingTimeInterval(-500))
        handedOff.handedOffAt = now.addingTimeInterval(-50)
        handedOff.completedAt = now.addingTimeInterval(-50)
        var archived = makeRecord(code: "2003", location: "东门驿站", platform: nil, createdAt: now.addingTimeInterval(-900))
        archived.archivedAt = now.addingTimeInterval(-200)

        try env.seedRecords([pendingOld, completed, pendingNew, handedOff, pendingMid, archived])

        await env.startBoth(reachable: true)
        await env.pump()

        let watchState = await env.watchEngine.currentState()
        let snapshot = try XCTUnwrap(watchState.snapshot)

        XCTAssertEqual(watchState.displayedPendingItems(sortedBy: .newestFirst).map(\.code), ["1003", "1002", "1001"])
        XCTAssertEqual(watchState.displayedPendingItems(sortedBy: .byLocation).map(\.code), ["1003", "1001", "1002"])
        XCTAssertEqual(snapshot.statusCounts.completedCount, 1)
        XCTAssertEqual(snapshot.statusCounts.handedOffCount, 1)
        XCTAssertEqual(snapshot.statusCounts.archivedCount, 1)

        let byCode = Dictionary(uniqueKeysWithValues: snapshot.items.map { ($0.code, $0) })
        XCTAssertEqual(byCode["1001"]?.brandLabel, "中通")
        XCTAssertEqual(byCode["1002"]?.brandLabel, "取件服务 · 丰巢")
        XCTAssertEqual(byCode["1003"]?.brandLabel, "取件服务 · 菜鸟")

        let encoded = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        XCTAssertFalse(encoded.contains("secret-raw-sms"))
        XCTAssertFalse(encoded.contains("fp-"))
    }

    // MARK: - 3. Long Pickup Code Formatting

    func testLongPickupCodeFormattingHandlesShortHyphenatedAndLongAlphanumericCodes() {
        XCTAssertFalse(WatchCodeFormatter.isLongCode("829146"))
        XCTAssertEqual(WatchCodeFormatter.displayLines(for: "829146"), ["829146"])
        XCTAssertEqual(WatchCodeFormatter.displayLines(for: "3-2-4012"), ["3-2-4012"])

        XCTAssertTrue(WatchCodeFormatter.isLongCode("12-3456-789012"))
        let hyphenWrapped = WatchCodeFormatter.displayLines(for: "12-3456-789012")
        XCTAssertEqual(hyphenWrapped, ["12-3456-", "789012"])
        XCTAssertEqual(hyphenWrapped.joined(), "12-3456-789012")

        let alphaWrapped = WatchCodeFormatter.displayLines(for: "SF20260412008819")
        XCTAssertEqual(alphaWrapped, ["SF20 2604", "1200 8819"])
        XCTAssertEqual(alphaWrapped.joined().replacingOccurrences(of: " ", with: ""), "SF20260412008819")
    }

    // MARK: - 4. Normal Sync & Avoiding Meaningless Redundant Full Syncs

    func testNormalSyncAndDeduplicationOfUnchangedState() async throws {
        let env = try TestSyncEnvironment()
        defer { env.cleanup() }

        _ = try await env.repository.importText("【丰巢】已到1号柜，取件码829146", source: .paste)

        await env.startBoth(reachable: true)
        await env.pump()

        let pushesAfterInitial = await env.phoneEngine.lastPushCount
        XCTAssertEqual(pushesAfterInitial, 1)

        _ = await env.phoneEngine.publishCurrentState(force: false)
        let pushesAfterNoop = await env.phoneEngine.lastPushCount
        XCTAssertEqual(pushesAfterNoop, 1)

        _ = try await env.repository.importText("【中通】已到北门驿站，取件码3-2-4012", source: .paste)
        _ = await env.phoneEngine.publishCurrentState(force: false)
        await env.pump()

        let pushesAfterChange = await env.phoneEngine.lastPushCount
        XCTAssertEqual(pushesAfterChange, 2)
        let watchItems = await env.watchEngine.currentState().displayedPendingItems(sortedBy: .newestFirst)
        XCTAssertEqual(Set(watchItems.map(\.code)), Set(["829146", "3-2-4012"]))
    }

    // MARK: - 5. Acceptance #1 & #6: Offline Mark Completed, App Termination, Reconnect Compensation & Auto-Clearing Banner

    func testWatchOfflineCompletionSurvivesTerminationCompensatesOnReconnectAndAutoClearsPendingIndicator() async throws {
        let env = try TestSyncEnvironment()
        defer { env.cleanup() }

        _ = try await env.repository.importText("【中通】已到北门驿站，取件码4589", source: .paste)
        await env.startBoth(reachable: true)
        await env.pump()

        let offlineItems = await env.watchEngine.currentState().displayedPendingItems(sortedBy: .newestFirst)
        let item = try XCTUnwrap(offlineItems.first)

        // Disconnect Watch completely (airplane mode).
        env.transportPair.setLinkState(watchActivated: false, watchReachable: false, phoneActivated: true, phoneReachable: false)
        await env.pump()

        // Mark completed offline: UI updates immediately without waiting for iPhone, and no error banner appears.
        let op = await env.watchEngine.markCompleted(item)
        XCTAssertNotNil(op)
        await env.pump()

        let offlineWatchState = await env.watchEngine.currentState()
        XCTAssertTrue(offlineWatchState.displayedPendingItems(sortedBy: .newestFirst).isEmpty)
        XCTAssertEqual(offlineWatchState.pendingOperations.count, 1)
        XCTAssertNil(offlineWatchState.notice)
        if case let .pendingUpload(count, _) = offlineWatchState.syncPhase {
            XCTAssertEqual(count, 1)
        } else {
            XCTFail("Expected pendingUpload phase, got \(offlineWatchState.syncPhase)")
        }

        // iPhone has NOT received it yet.
        let repoWhileOffline = try await env.repository.records()
        XCTAssertFalse(repoWhileOffline[0].isCompleted)

        // Simulate Watch App terminated by watchOS & cold-restarted from disk!
        let bootstrapState = WatchLocalSyncStore.loadBootstrapState(directoryURL: env.watchDir)
        XCTAssertEqual(bootstrapState.pendingOperations.count, 1)
        XCTAssertTrue(WatchStateMerger.merge(state: bootstrapState, sortOrder: .newestFirst).displayedPendingItems.isEmpty)

        let restartedStore = WatchLocalSyncStore(directoryURL: env.watchDir)
        let restartedWatch = WatchSyncClientEngine(
            localStore: restartedStore,
            transport: env.transportPair.watchTransport
        )
        await restartedWatch.start()
        let restartedState = await restartedWatch.currentState()
        XCTAssertEqual(restartedState.pendingOperations.count, 1)
        XCTAssertTrue(restartedState.displayedPendingItems(sortedBy: .newestFirst).isEmpty)

        // Reconnect minutes later: pending op flushes automatically, commits on iPhone, clears pendingUpload & notice.
        env.transportPair.setLinkState(watchActivated: true, watchReachable: true, phoneActivated: true, phoneReachable: true)
        await env.pump()

        let repoAfterReconnect = try await env.repository.records()
        XCTAssertTrue(repoAfterReconnect[0].isCompleted)

        let syncedWatchState = await restartedWatch.currentState()
        XCTAssertTrue(syncedWatchState.pendingOperations.isEmpty)
        XCTAssertTrue(syncedWatchState.displayedPendingItems(sortedBy: .newestFirst).isEmpty)
        XCTAssertNil(syncedWatchState.notice)
        if case .synced = syncedWatchState.syncPhase {
            // expected: "待同步" automatically disappeared!
        } else {
            XCTFail("Expected synced phase after convergence, got \(syncedWatchState.syncPhase)")
        }
    }

    // MARK: - 6. Acceptance #2: Watch Submits Operation While iPhone Is in Background (Not Reachable)

    func testWatchOperationWhenPhoneIsInBackgroundConvergesWithoutErrorBanner() async throws {
        let env = try TestSyncEnvironment()
        defer { env.cleanup() }

        _ = try await env.repository.importText("【丰巢】已到1号柜，取件码829146", source: .paste)
        await env.startBoth(reachable: true)
        await env.pump()

        let items = await env.watchEngine.currentState().displayedPendingItems(sortedBy: .newestFirst)
        let item = try XCTUnwrap(items.first)

        // iPhone moves to background (WCSession activated, NOT reachable -> transferUserInfo channel only).
        env.transportPair.setLinkState(watchActivated: true, watchReachable: false, phoneActivated: true, phoneReachable: false)
        await env.pump()

        let op = await env.watchEngine.markCompleted(item)
        XCTAssertNotNil(op)
        await env.pump()

        // Committed on iPhone via background transferUserInfo.
        let repoRecords = try await env.repository.records()
        XCTAssertTrue(repoRecords[0].isCompleted)

        // Watch received ack + updated snapshot via background channels with ZERO error banners.
        let watchState = await env.watchEngine.currentState()
        XCTAssertTrue(watchState.pendingOperations.isEmpty)
        XCTAssertTrue(watchState.displayedPendingItems(sortedBy: .newestFirst).isEmpty)
        XCTAssertNil(watchState.notice)
    }

    // MARK: - 7. Acceptance #3: Same Operation Delivered via Both sendMessage & transferUserInfo

    func testDuplicateOperationViaInstantAndBackgroundChannelsIsIdempotent() async throws {
        let env = try TestSyncEnvironment()
        defer { env.cleanup() }

        let imported = try await env.repository.importText("【丰巢】已到2号柜，取件码901234", source: .paste)
        let record = try XCTUnwrap(imported.addedRecords.first)
        await env.startBoth(reachable: true)
        await env.pump()

        let operation = WatchPickupOperation(
            operationID: UUID(),
            recordID: record.id,
            action: .markCompleted,
            expectedRevision: 1,
            expectedRecordVersion: record.watchRecordVersion,
            expectedCode: record.code,
            createdAt: record.createdAt.addingTimeInterval(60)
        )

        // 1. Delivered via fast path (sendMessage).
        let firstReply = await env.phoneEngine.handleIncomingOperation(operation, sendUserInfoAckIfNeeded: false)
        XCTAssertEqual(firstReply.ack.outcome, .applied)

        let recordsAfterFirst = try await env.repository.records()
        let completedAfterFirst = try XCTUnwrap(recordsAfterFirst.first?.completedAt)

        // 2. Exact same operation arrives again via background queue (transferUserInfo).
        let duplicateReply = await env.phoneEngine.handleIncomingOperation(operation, sendUserInfoAckIfNeeded: true)
        XCTAssertEqual(duplicateReply.ack.outcome, .duplicateIgnored)
        XCTAssertTrue(duplicateReply.ack.shouldRemoveFromQueue)

        let recordsAfterSecond = try await env.repository.records()
        let completedAfterSecond = try XCTUnwrap(recordsAfterSecond.first?.completedAt)
        XCTAssertEqual(completedAfterFirst, completedAfterSecond)
    }

    // MARK: - 8. Acceptance #4 & #8: New Snapshot Before Old Ack, Ack Before Snapshot, and Out-of-Order Snapshots

    func testNewSnapshotBeforeOldAckAndOutOfOrderSnapshotsNeverRegressState() async throws {
        let env = try TestSyncEnvironment()
        defer { env.cleanup() }

        let epoch = UUID()
        let item1 = WatchPickupItem(
            id: UUID(), code: "1111", location: "北门驿站", locationKey: "北门驿站",
            usesCommonLocation: false, brandLabel: "中通", platformKey: "中通",
            createdAt: Date(timeIntervalSince1970: 1_750_000_100), status: .pending, recordVersion: "v1"
        )
        let item2 = WatchPickupItem(
            id: UUID(), code: "2222", location: "南门驿站", locationKey: "南门驿站",
            usesCommonLocation: false, brandLabel: "顺丰", platformKey: "顺丰",
            createdAt: Date(timeIntervalSince1970: 1_750_000_200), status: .pending, recordVersion: "v2"
        )

        // Start Watch with rev=2 containing [item1, item2].
        let rev2 = WatchSyncSnapshot(sourceEpoch: epoch, revision: 2, isAvailable: true, items: [item1, item2])
        _ = try await env.watchLocalStore.reconcileSnapshot(rev2)
        await env.watchEngine.start()

        // Watch marks item1 completed offline (creates op1).
        env.transportPair.setLinkState(watchActivated: false, watchReachable: false, phoneActivated: false, phoneReachable: false)
        let markedOp = await env.watchEngine.markCompleted(item1)
        let op1 = try XCTUnwrap(markedOp)
        let queuedCount = await env.watchEngine.currentState().pendingOperations.count
        XCTAssertEqual(queuedCount, 1)

        // Case A: Newer snapshot rev=5 (acknowledging op1 and containing only [item2]) arrives FIRST!
        let rev5 = WatchSyncSnapshot(
            sourceEpoch: epoch,
            revision: 5,
            isAvailable: true,
            items: [item2],
            statusCounts: .init(completedCount: 1, handedOffCount: 0, archivedCount: 0),
            acknowledgedOperationIDs: [op1.operationID]
        )
        let rev5Wire = WatchWireDictionary(try WatchSyncCodec.encodeApplicationContext(snapshot: rev5))
        env.transportPair.watchTransport.injectIncoming(.receivedApplicationContext(rev5Wire))
        await env.pump()

        let stateAfterRev5 = await env.watchEngine.currentState()
        XCTAssertTrue(stateAfterRev5.pendingOperations.isEmpty)
        XCTAssertEqual(stateAfterRev5.knownRemoteRevision, 5)
        XCTAssertEqual(stateAfterRev5.displayedPendingItems(sortedBy: .newestFirst).map(\.code), ["2222"])

        // Delayed old ack (pointing to rev=4) with stale snapshot rev=4 arrives AFTER rev=5!
        let oldAck = WatchOperationAck(
            operationID: op1.operationID,
            recordID: item1.id,
            outcome: .applied,
            processedAt: Date(),
            snapshotRevision: 4
        )
        let staleRev4 = WatchSyncSnapshot(sourceEpoch: epoch, revision: 4, isAvailable: true, items: [item1, item2])
        let oldAckWire = WatchWireDictionary(try WatchSyncCodec.encodeOperationReply(ack: oldAck, snapshot: staleRev4))
        env.transportPair.watchTransport.injectIncoming(.receivedUserInfo(oldAckWire))
        await env.pump()

        // State MUST remain at rev=5 with only [item2]; stale rev=4 MUST be rejected!
        let stateAfterOldAck = await env.watchEngine.currentState()
        XCTAssertEqual(stateAfterOldAck.knownRemoteRevision, 5)
        XCTAssertEqual(stateAfterOldAck.displayedPendingItems(sortedBy: .newestFirst).map(\.code), ["2222"])

        // Case B: Out-of-order snapshot rev=3 arrives later -> rejected; rev=6 arrives -> accepted.
        let staleRev3 = WatchSyncSnapshot(sourceEpoch: epoch, revision: 3, isAvailable: true, items: [item1, item2])
        env.transportPair.watchTransport.injectIncoming(
            .receivedApplicationContext(WatchWireDictionary(try WatchSyncCodec.encodeApplicationContext(snapshot: staleRev3)))
        )
        await env.pump()
        let revAfterStale3 = await env.watchEngine.currentState().knownRemoteRevision
        XCTAssertEqual(revAfterStale3, 5)

        let rev6 = WatchSyncSnapshot(sourceEpoch: epoch, revision: 6, isAvailable: true, items: [])
        env.transportPair.watchTransport.injectIncoming(
            .receivedApplicationContext(WatchWireDictionary(try WatchSyncCodec.encodeApplicationContext(snapshot: rev6)))
        )
        await env.pump()
        let stateAfterRev6 = await env.watchEngine.currentState()
        XCTAssertEqual(stateAfterRev6.knownRemoteRevision, 6)
        XCTAssertTrue(stateAfterRev6.displayedPendingItems(sortedBy: .newestFirst).isEmpty)
    }

    func testAckArrivingBeforeNewSnapshotUsesTombstoneToPreventGhostItemFlash() async throws {
        let env = try TestSyncEnvironment()
        defer { env.cleanup() }

        let epoch = UUID()
        let item = WatchPickupItem(
            id: UUID(), code: "3333", location: "东门驿站", locationKey: "东门驿站",
            usesCommonLocation: false, brandLabel: nil, platformKey: nil,
            createdAt: Date(), status: .pending, recordVersion: "v1"
        )
        let rev2 = WatchSyncSnapshot(sourceEpoch: epoch, revision: 2, isAvailable: true, items: [item])
        _ = try await env.watchLocalStore.reconcileSnapshot(rev2)
        await env.watchEngine.start()

        env.transportPair.setLinkState(watchActivated: false, watchReachable: false, phoneActivated: false, phoneReachable: false)
        let queuedOp = await env.watchEngine.markCompleted(item)
        let op = try XCTUnwrap(queuedOp)

        // Ack arrives WITHOUT snapshot (rev=3 snapshot still buffered in watchOS applicationContext).
        let earlyAck = WatchOperationAck(
            operationID: op.operationID,
            recordID: item.id,
            outcome: .applied,
            processedAt: Date(),
            snapshotRevision: 3
        )
        let ackWire = WatchWireDictionary(try WatchSyncCodec.encodeOperationReply(ack: earlyAck, snapshot: nil))
        env.transportPair.watchTransport.injectIncoming(.receivedUserInfo(ackWire))
        await env.pump()

        // Pending queue is cleared, AND item does NOT flash back into the list thanks to tombstone!
        let stateBeforeSnapshot = await env.watchEngine.currentState()
        XCTAssertTrue(stateBeforeSnapshot.pendingOperations.isEmpty)
        XCTAssertTrue(stateBeforeSnapshot.displayedPendingItems(sortedBy: .newestFirst).isEmpty)
        XCTAssertEqual(stateBeforeSnapshot.localState.acknowledgedTombstones.count, 1)

        // When rev=3 arrives, tombstone is pruned cleanly.
        let rev3 = WatchSyncSnapshot(sourceEpoch: epoch, revision: 3, isAvailable: true, items: [], acknowledgedOperationIDs: [op.operationID])
        env.transportPair.watchTransport.injectIncoming(
            .receivedApplicationContext(WatchWireDictionary(try WatchSyncCodec.encodeApplicationContext(snapshot: rev3)))
        )
        await env.pump()

        let stateAfterSnapshot = await env.watchEngine.currentState()
        XCTAssertTrue(stateAfterSnapshot.localState.acknowledgedTombstones.isEmpty)
        XCTAssertTrue(stateAfterSnapshot.displayedPendingItems(sortedBy: .newestFirst).isEmpty)
    }

    // MARK: - 9. Acceptance #5 & Conflicts (Deleted, Handed Off, Already Completed, Code Modified)

    func testConflictWhenRecordAlreadyHandedOffDoesNotOverwriteHandoff() async throws {
        let env = try TestSyncEnvironment()
        defer { env.cleanup() }

        let imported = try await env.repository.importText("【中通】已到北门驿站，取件码6677", source: .paste)
        let record = try XCTUnwrap(imported.addedRecords.first)
        await env.startBoth(reachable: true)
        await env.pump()

        let items = await env.watchEngine.currentState().displayedPendingItems(sortedBy: .newestFirst)
        let watchItem = try XCTUnwrap(items.first)

        env.transportPair.setLinkState(watchActivated: false, watchReachable: false, phoneActivated: true, phoneReachable: false)
        _ = try await env.repository.handOff(ids: [record.id])
        _ = await env.watchEngine.markCompleted(watchItem)

        env.transportPair.setLinkState(watchActivated: true, watchReachable: true, phoneActivated: true, phoneReachable: true)
        await env.pump()

        let persistedRecords = try await env.repository.records()
        let persisted = try XCTUnwrap(persistedRecords.first)
        XCTAssertTrue(persisted.isHandedOff)
        XCTAssertTrue(persisted.isCompleted)

        let watchState = await env.watchEngine.currentState()
        XCTAssertTrue(watchState.pendingOperations.isEmpty)
        XCTAssertEqual(watchState.notice?.tone, .conflict)
        XCTAssertTrue(watchState.notice?.message.contains("交接") == true)
    }

    func testConflictWhenRecordCodeModifiedOnPhoneRestoresUpdatedItemOnWatch() async throws {
        let env = try TestSyncEnvironment()
        defer { env.cleanup() }

        let imported = try await env.repository.importText("【中通】已到北门驿站，取件码1122", source: .paste)
        let record = try XCTUnwrap(imported.addedRecords.first)
        await env.startBoth(reachable: true)
        await env.pump()

        let staleItems = await env.watchEngine.currentState().displayedPendingItems(sortedBy: .newestFirst)
        let staleWatchItem = try XCTUnwrap(staleItems.first)
        env.transportPair.setLinkState(watchActivated: false, watchReachable: false, phoneActivated: true, phoneReachable: false)

        _ = try await env.repository.update(id: record.id, code: "9988", location: "北门驿站")
        _ = await env.watchEngine.markCompleted(staleWatchItem)

        env.transportPair.setLinkState(watchActivated: true, watchReachable: true, phoneActivated: true, phoneReachable: true)
        await env.pump()

        let persistedRecords = try await env.repository.records()
        let persisted = try XCTUnwrap(persistedRecords.first)
        XCTAssertFalse(persisted.isCompleted)
        XCTAssertEqual(persisted.code, "9988")

        let watchState = await env.watchEngine.currentState()
        XCTAssertTrue(watchState.pendingOperations.isEmpty)
        XCTAssertEqual(watchState.displayedPendingItems(sortedBy: .newestFirst).map(\.code), ["9988"])
        XCTAssertEqual(watchState.notice?.tone, .conflict)
    }

    func testPhoneDeletionRemovesItemFromWatchAndHandlesOfflineDeleteConflict() async throws {
        let env = try TestSyncEnvironment()
        defer { env.cleanup() }

        let import1 = try await env.repository.importText("【丰巢】已到1号柜，取件码3344", source: .paste)
        let r1 = try XCTUnwrap(import1.addedRecords.first)
        let import2 = try await env.repository.importText("【丰巢】已到2号柜，取件码5566", source: .paste)
        let r2 = try XCTUnwrap(import2.addedRecords.first)
        await env.startBoth(reachable: true)
        await env.pump()

        _ = try await env.repository.complete(id: r1.id)
        let deleted1 = try await env.repository.permanentlyDelete(id: r1.id)
        XCTAssertTrue(deleted1)
        _ = await env.phoneEngine.publishCurrentState(force: false)
        await env.pump()

        let remaining = await env.watchEngine.currentState().displayedPendingItems(sortedBy: .newestFirst)
        XCTAssertEqual(remaining.map(\.id), [r2.id])

        let item2 = try XCTUnwrap(remaining.first)
        env.transportPair.setLinkState(watchActivated: false, watchReachable: false, phoneActivated: true, phoneReachable: false)
        _ = try await env.repository.complete(id: r2.id)
        let deleted2 = try await env.repository.permanentlyDelete(id: r2.id)
        XCTAssertTrue(deleted2)
        _ = await env.watchEngine.markCompleted(item2)

        env.transportPair.setLinkState(watchActivated: true, watchReachable: true, phoneActivated: true, phoneReachable: true)
        await env.pump()

        let finalState = await env.watchEngine.currentState()
        XCTAssertTrue(finalState.pendingOperations.isEmpty)
        XCTAssertTrue(finalState.displayedPendingItems(sortedBy: .newestFirst).isEmpty)
        XCTAssertEqual(finalState.notice?.tone, .conflict)
        XCTAssertTrue(finalState.notice?.message.contains("删除") == true)
    }

    // MARK: - 10. Acceptance #7: Interleaved Multi-Step Mutations on Both iPhone and Watch

    func testInterleavedMutationsOnPhoneAndWatchConvergeConsistently() async throws {
        let env = try TestSyncEnvironment()
        defer { env.cleanup() }

        let imp1 = try await env.repository.importText("【丰巢】已到1号柜，取件码100001", source: .paste)
        let imp2 = try await env.repository.importText("【中通】已到北门驿站，取件码100002", source: .paste)
        let imp3 = try await env.repository.importText("【顺丰】已到南门快递柜，取件码100003", source: .paste)
        let r1 = try XCTUnwrap(imp1.addedRecords.first)
        let r2 = try XCTUnwrap(imp2.addedRecords.first)
        let r3 = try XCTUnwrap(imp3.addedRecords.first)

        await env.startBoth(reachable: true)
        await env.pump()

        let watchItems = await env.watchEngine.currentState().displayedPendingItems(sortedBy: .newestFirst)
        let watchR1 = try XCTUnwrap(watchItems.first { $0.id == r1.id })
        let watchR2 = try XCTUnwrap(watchItems.first { $0.id == r2.id })

        // Go offline: both devices mutate independently!
        env.transportPair.setLinkState(watchActivated: false, watchReachable: false, phoneActivated: true, phoneReachable: false)

        // Watch completes r1 and r2 offline.
        _ = await env.watchEngine.markCompleted(watchR1)
        _ = await env.watchEngine.markCompleted(watchR2)

        // iPhone adds r4, edits r3's location, and hands off r2!
        _ = try await env.repository.importText("【菜鸟】已到西门驿站，取件码100004", source: .paste)
        _ = try await env.repository.update(id: r3.id, code: "100003", location: "南门2号柜")
        _ = try await env.repository.handOff(ids: [r2.id])

        // Reconnect: both sides converge!
        env.transportPair.setLinkState(watchActivated: true, watchReachable: true, phoneActivated: true, phoneReachable: true)
        await env.pump()

        let phoneRecords = try await env.repository.records()
        let phoneByID = Dictionary(uniqueKeysWithValues: phoneRecords.map { ($0.id, $0) })
        XCTAssertTrue(phoneByID[r1.id]?.isCompleted == true)
        XCTAssertFalse(phoneByID[r1.id]?.isHandedOff == true)
        XCTAssertTrue(phoneByID[r2.id]?.isHandedOff == true) // handoff preserved!
        XCTAssertFalse(phoneByID[r3.id]?.isCompleted == true)
        XCTAssertEqual(phoneByID[r3.id]?.location, "南门2号柜")

        let finalWatchState = await env.watchEngine.currentState()
        XCTAssertTrue(finalWatchState.pendingOperations.isEmpty)
        let finalWatchCodes = finalWatchState.displayedPendingItems(sortedBy: .newestFirst).map(\.code)
        XCTAssertEqual(Set(finalWatchCodes), Set(["100003", "100004"]))
    }

    // MARK: - 11. Persistence Failure, Legacy v1->v2 Migration, New Epoch, & Restore From History

    func testPersistenceFailureRecordsReasonKeepsQueueAndNewEpochResetsSafely() async throws {
        let env = try TestSyncEnvironment()
        defer { env.cleanup() }

        _ = try await env.repository.importText("【中通】已到北门驿站，取件码4455", source: .paste)
        await env.startBoth(reachable: true)
        await env.pump()

        let items = await env.watchEngine.currentState().displayedPendingItems(sortedBy: .newestFirst)
        let watchItem = try XCTUnwrap(items.first)

        try Data("corrupt-json".utf8).write(to: env.recordsFileURL)
        _ = await env.watchEngine.markCompleted(watchItem)
        await env.pump()

        let failedState = await env.watchEngine.currentState()
        XCTAssertEqual(failedState.pendingOperations.count, 1)
        XCTAssertNotNil(failedState.pendingOperations.first?.lastFailureReason)
        XCTAssertEqual(failedState.notice?.tone, .error)

        // New sourceEpoch (reinstall) must reset revision cleanly.
        let epochB = UUID()
        let reinstalled = WatchSyncSnapshot(sourceEpoch: epochB, revision: 1, isAvailable: true, items: [])
        let result = try await env.watchLocalStore.reconcileSnapshot(reinstalled)
        XCTAssertTrue(result.accepted)
        XCTAssertEqual(result.state.knownSourceEpoch, epochB)
        XCTAssertEqual(result.state.knownRemoteRevision, 1)
    }

    func testLegacyV1WatchStorageMigratesCleanlyToV2() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("shouxia-v1-migrate-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let item = WatchPickupItem(
            id: UUID(), code: "7890", location: "北门驿站", locationKey: "北门驿站",
            usesCommonLocation: false, brandLabel: "中通", platformKey: "中通",
            createdAt: Date(timeIntervalSince1970: 1_750_000_000), status: .pending, recordVersion: "rv1"
        )
        let legacySnapshot = WatchSyncSnapshot(schemaVersion: 1, revision: 7, isAvailable: true, items: [item])
        let legacyOp = WatchPickupOperation(
            recordID: item.id, kind: .markCompleted, expectedRecordVersion: "rv1", expectedCode: "7890"
        )
        try JSONEncoder().encode(legacySnapshot).write(to: dir.appendingPathComponent("watch-snapshot-v1.json"))
        try JSONEncoder().encode([legacyOp]).write(to: dir.appendingPathComponent("watch-pending-operations-v1.json"))

        let store = WatchLocalSyncStore(directoryURL: dir)
        let migrated = await store.load()
        XCTAssertEqual(migrated.knownRemoteRevision, 7)
        XCTAssertEqual(migrated.remoteSnapshot?.items.map(\.code), ["7890"])
        XCTAssertEqual(migrated.pendingOperations.map(\.operationID), [legacyOp.operationID])
        XCTAssertTrue(WatchStateMerger.merge(state: migrated, sortOrder: .newestFirst).displayedPendingItems.isEmpty)
    }

    func testRestoreFromHistoryToPendingSyncsBackToWatchAndCanBeCompletedAgain() async throws {
        let env = try TestSyncEnvironment()
        defer { env.cleanup() }

        let imported = try await env.repository.importText("【丰巢】已到1号柜，取件码829146", source: .paste)
        let record = try XCTUnwrap(imported.addedRecords.first)
        await env.startBoth(reachable: true)
        await env.pump()

        let initialItems = await env.watchEngine.currentState().displayedPendingItems(sortedBy: .newestFirst)
        let firstWatchItem = try XCTUnwrap(initialItems.first)
        env.transportPair.setLinkState(watchActivated: false, watchReachable: false, phoneActivated: true, phoneReachable: false)
        _ = await env.watchEngine.markCompleted(firstWatchItem)
        env.transportPair.setLinkState(watchActivated: true, watchReachable: true, phoneActivated: true, phoneReachable: true)
        await env.pump()

        let recordsAfterFirst = try await env.repository.records()
        XCTAssertTrue(recordsAfterFirst[0].isCompleted)

        // Restore from History -> reappears on Watch.
        _ = try await env.repository.undoCompletion(id: record.id)
        _ = await env.phoneEngine.publishCurrentState(force: false)
        await env.pump()

        let restoredWatchItems = await env.watchEngine.currentState().displayedPendingItems(sortedBy: .newestFirst)
        XCTAssertEqual(restoredWatchItems.map(\.id), [record.id])

        // Mark completed a second time -> new operationID commits cleanly.
        let restoredItem = try XCTUnwrap(restoredWatchItems.first)
        _ = await env.watchEngine.markCompleted(restoredItem)
        await env.pump()

        let finalRecords = try await env.repository.records()
        XCTAssertTrue(finalRecords[0].isCompleted)
        let finalWatchState = await env.watchEngine.currentState()
        XCTAssertTrue(finalWatchState.pendingOperations.isEmpty)
        XCTAssertTrue(finalWatchState.displayedPendingItems(sortedBy: .newestFirst).isEmpty)
    }

    // MARK: - 13. Regression: Multi-Watch / Post-Airplane-Mode Stale `watchAppNotInstalled`, Revision Stability & Fallback Delivery

    func testStaleWatchAppNotInstalledDoesNotBlockPhonePushAfterHistoryRestoreAndAdd() async throws {
        let env = try TestSyncEnvironment()
        defer { env.cleanup() }

        let imported = try await env.repository.importText("【丰巢】已到1号柜，取件码749300", source: .paste)
        let record = try XCTUnwrap(imported.addedRecords.first)
        await env.startBoth(reachable: true)
        await env.pump()

        // 1. Watch goes offline; iPhone marks completed.
        env.transportPair.setLinkState(watchActivated: false, watchReachable: false, phoneActivated: true, phoneReachable: false)
        _ = try await env.repository.complete(id: record.id)
        _ = await env.phoneEngine.publishCurrentState(force: false)
        await env.pump()

        // 2. Watch reconnects and receives completed (0 pending) state.
        env.transportPair.setLinkState(watchActivated: true, watchReachable: false, phoneActivated: true, phoneReachable: false)
        await env.pump()
        let emptyAfterReconnect = await env.watchEngine.currentState().displayedPendingItems(sortedBy: .newestFirst)
        XCTAssertTrue(emptyAfterReconnect.isEmpty)

        // 3. Simulate iOS WCSession reporting stale `.watchAppNotInstalled` (multi-Watch / post-Airplane-Mode quirk).
        env.transportPair.phoneTransport.setState(.watchAppNotInstalled, emitEvent: true)
        await env.pump()

        // 4. User restores item from history AND adds a new item on iPhone.
        _ = try await env.repository.undoCompletion(id: record.id)
        _ = try await env.repository.importText("【丰巢】已到2号柜，取件码19624018", source: .paste)
        _ = await env.phoneEngine.publishCurrentState(force: false)
        await env.pump()

        let watchItems = await env.watchEngine.currentState().displayedPendingItems(sortedBy: .newestFirst)
        XCTAssertEqual(Set(watchItems.map(\.code)), Set(["749300", "19624018"]))
    }

    func testSyncRequestDoesNotInflateRevisionWhenContextFailsAndBackgroundRefreshFallsBackToUserInfo() async throws {
        let env = try TestSyncEnvironment()
        defer { env.cleanup() }

        let imported = try await env.repository.importText("【丰巢】已到1号柜，取件码749300", source: .paste)
        let record = try XCTUnwrap(imported.addedRecords.first)
        await env.startBoth(reachable: true)
        await env.pump()

        let initialRevision = await env.phoneMetadataStore.load().revision
        XCTAssertGreaterThanOrEqual(initialRevision, 1)

        // Persist a repository change while updateApplicationContext fails repeatedly.
        _ = try await env.repository.complete(id: record.id)
        _ = try await env.repository.undoCompletion(id: record.id)
        _ = try await env.repository.importText("【中通】已到北门驿站，取件码45311095", source: .paste)

        env.transportPair.phoneTransport.alwaysFailContextUpdate = true
        defer { env.transportPair.phoneTransport.alwaysFailContextUpdate = false }

        // Multiple interactive syncRequests while reachable MUST NOT inflate revision beyond +1 for the same state.
        await env.watchEngine.handleTrigger(.userRefresh)
        await env.pump()
        let revAfterFirstPull = await env.phoneMetadataStore.load().revision
        XCTAssertEqual(revAfterFirstPull, initialRevision + 1)

        await env.watchEngine.handleTrigger(.userRefresh)
        await env.pump()
        let revAfterSecondPull = await env.phoneMetadataStore.load().revision
        XCTAssertEqual(revAfterSecondPull, revAfterFirstPull)

        // Now switch to background (not reachable) and add another item; manual Refresh on Watch
        // sends transferUserInfo(syncRequest) and receives the snapshot via transferUserInfo fallback!
        env.transportPair.setLinkState(watchActivated: true, watchReachable: false, phoneActivated: true, phoneReachable: false)
        _ = try await env.repository.importText("【顺丰】已到南门柜，取件码22128774", source: .paste)
        await env.watchEngine.handleTrigger(.userRefresh)
        await env.pump()

        let codesAfterBgRefresh = await env.watchEngine.currentState().displayedPendingItems(sortedBy: .newestFirst).map(\.code)
        XCTAssertEqual(Set(codesAfterBgRefresh), Set(["749300", "45311095", "22128774"]))
    }

    func testSessionReactivationForcePushesSnapshotWithoutDigestChange() async throws {
        let env = try TestSyncEnvironment()
        defer { env.cleanup() }

        _ = try await env.repository.importText("【丰巢】已到1号柜，取件码829146", source: .paste)
        await env.startBoth(reachable: true)
        await env.pump()

        let pushesBefore = await env.phoneEngine.lastPushCount
        env.transportPair.phoneTransport.injectIncoming(.sessionReactivated)
        await env.pump()

        let pushesAfter = await env.phoneEngine.lastPushCount
        XCTAssertEqual(pushesAfter, pushesBefore + 1)
    }

    func testBackgroundUserInfoDeduplicatesSyncRequestsAndSupersedesStaleSnapshots() async throws {
        let env = try TestSyncEnvironment()
        defer { env.cleanup() }

        _ = try await env.repository.importText("【丰巢】已到1号柜，取件码111111", source: .paste)
        await env.startBoth(reachable: false)
        await env.pump()

        // Put iPhone inactive so Watch's transferUserInfo queues up instead of delivering immediately.
        env.transportPair.setLinkState(watchActivated: true, watchReachable: false, phoneActivated: false, phoneReachable: false)

        // Repeated manual refreshes while offline must deduplicate to a single queued syncRequest.
        await env.watchEngine.handleTrigger(.userRefresh)
        await env.watchEngine.handleTrigger(.userRefresh)
        await env.watchEngine.handleTrigger(.userRefresh)
        XCTAssertEqual(env.transportPair.watchTransport.queuedUserInfoCount, 1)

        // Now reverse: Watch inactive, iPhone queues two fallback snapshots -> only latest remains queued.
        env.transportPair.setLinkState(watchActivated: false, watchReachable: false, phoneActivated: true, phoneReachable: false)
        env.transportPair.phoneTransport.alwaysFailContextUpdate = true
        defer { env.transportPair.phoneTransport.alwaysFailContextUpdate = false }

        _ = try await env.repository.importText("【中通】已到北门驿站，取件码222222", source: .paste)
        _ = await env.phoneEngine.publishCurrentState(force: true, deliverViaUserInfoFallback: true)
        _ = try await env.repository.importText("【顺丰】已到南门柜，取件码333333", source: .paste)
        _ = await env.phoneEngine.publishCurrentState(force: true, deliverViaUserInfoFallback: true)
        XCTAssertEqual(env.transportPair.phoneTransport.queuedUserInfoCount, 1)

        // Watch comes back online and receives the latest snapshot directly via transferUserInfo.
        env.transportPair.setLinkState(watchActivated: true, watchReachable: false, phoneActivated: true, phoneReachable: false)
        await env.pump()

        let codes = await env.watchEngine.currentState().displayedPendingItems(sortedBy: .newestFirst).map(\.code)
        XCTAssertEqual(Set(codes), Set(["111111", "222222", "333333"]))
    }

    func testWatchWidgetSnapshotProjectionPersistenceAndDeepLinks() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shouxia-watch-widget-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let beforeSync = WatchWidgetSnapshot.make(from: .empty)
        XCTAssertFalse(beforeSync.hasSynced)
        XCTAssertTrue(beforeSync.isAvailable)
        XCTAssertEqual(beforeSync.pendingCount, 0)
        XCTAssertTrue(beforeSync.items.isEmpty)

        let base = Date(timeIntervalSince1970: 1_735_000_000)
        let items = (0..<4).map { idx in
            let id = UUID()
            let code = "10000\(idx)"
            let location = idx == 0 ? "东门快递柜" : "北门菜鸟驿站"
            let created = base.addingTimeInterval(TimeInterval(idx * 60))
            return WatchPickupItem(
                id: id,
                code: code,
                location: location,
                locationKey: location,
                usesCommonLocation: false,
                brandLabel: "丰巢",
                platformKey: "丰巢",
                createdAt: created,
                status: .pending,
                recordVersion: WatchPickupItem.computeRecordVersion(
                    id: id, code: code, location: location, platform: "丰巢",
                    status: .pending, createdAt: created,
                    completedAt: nil, handedOffAt: nil, archivedAt: nil
                )
            )
        }
        let remoteSnapshot = WatchSyncSnapshot(
            schemaVersion: WatchSyncSnapshot.currentSchemaVersion,
            sourceEpoch: UUID(),
            revision: 3,
            generatedAt: base,
            isAvailable: true,
            items: items,
            statusCounts: .zero
        )
        let syncedState = WatchLocalSyncState(
            schemaVersion: WatchLocalSyncState.currentSchemaVersion,
            remoteSnapshot: remoteSnapshot,
            pendingOperations: [],
            acknowledgedTombstones: [],
            lastSyncedAt: base,
            knownRemoteRevision: 3,
            knownSourceEpoch: remoteSnapshot.sourceEpoch
        )
        let projectedNewest = WatchWidgetSnapshot.make(from: syncedState, sortOrder: .newestFirst, at: base)
        XCTAssertTrue(projectedNewest.hasSynced)
        XCTAssertTrue(projectedNewest.isAvailable)
        XCTAssertEqual(projectedNewest.pendingCount, 4)
        XCTAssertEqual(projectedNewest.items.count, WatchWidgetSnapshot.maxItems)
        XCTAssertEqual(projectedNewest.primaryItem?.code, "100003")

        let projectedSameLater = WatchWidgetSnapshot.make(
            from: syncedState, sortOrder: .newestFirst, at: base.addingTimeInterval(300)
        )
        XCTAssertTrue(projectedNewest.hasSameContent(as: projectedSameLater))

        let offlineOp = WatchPickupOperation(
            recordID: items[3].id,
            expectedRecordVersion: items[3].recordVersion,
            expectedCode: items[3].code,
            createdAt: base.addingTimeInterval(10)
        )
        var afterOfflineComplete = syncedState
        afterOfflineComplete.pendingOperations = [offlineOp]
        let projectedOffline = WatchWidgetSnapshot.make(from: afterOfflineComplete, sortOrder: .newestFirst, at: base)
        XCTAssertEqual(projectedOffline.pendingCount, 3)
        XCTAssertEqual(projectedOffline.pendingSyncCount, 1)
        XCTAssertEqual(projectedOffline.primaryItem?.code, "100002")
        XCTAssertFalse(projectedNewest.hasSameContent(as: projectedOffline))

        let unavailableRemote = WatchSyncSnapshot.unavailable(sourceEpoch: remoteSnapshot.sourceEpoch, revision: 4, at: base)
        var unavailableState = syncedState
        unavailableState.remoteSnapshot = unavailableRemote
        let projectedUnavailable = WatchWidgetSnapshot.make(from: unavailableState, at: base)
        XCTAssertFalse(projectedUnavailable.isAvailable)
        XCTAssertEqual(projectedUnavailable.pendingCount, 0)

        let fileURL = root.appendingPathComponent(WatchWidgetSnapshotFile.filename)
        try WatchWidgetSnapshotFile.write(projectedOffline, to: fileURL)
        let reloaded = try WatchWidgetSnapshotFile.read(from: fileURL)
        XCTAssertEqual(reloaded, projectedOffline)
        let raw = try String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertFalse(raw.contains("secret-raw-sms"))

        let badVersion = WatchWidgetSnapshot(
            version: 999, updatedAt: base, hasSynced: true, isAvailable: true,
            pendingCount: 0, pendingSyncCount: 0, items: []
        )
        let badURL = root.appendingPathComponent("bad.json")
        try JSONEncoder().encode(badVersion).write(to: badURL)
        XCTAssertThrowsError(try WatchWidgetSnapshotFile.read(from: badURL))

        let listURL = WatchWidgetLink.url()
        XCTAssertTrue(WatchWidgetLink.isPickupURL(listURL))
        XCTAssertNil(WatchWidgetLink.recordID(in: listURL))
        let itemURL = WatchWidgetLink.url(id: items[2].id)
        XCTAssertTrue(WatchWidgetLink.isPickupURL(itemURL))
        XCTAssertEqual(WatchWidgetLink.recordID(in: itemURL), items[2].id)
        XCTAssertFalse(WatchWidgetLink.isPickupURL(URL(string: "https://example.invalid")!))
    }

    func testWatchSyncEnginePublishesWidgetStateOnlyWhenLocalStateChanges() async throws {
        final class SnapshotCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var snapshots: [WatchWidgetSnapshot] = []
            func append(_ snapshot: WatchWidgetSnapshot) { lock.withLock { snapshots.append(snapshot) } }
            var count: Int { lock.withLock { snapshots.count } }
            var last: WatchWidgetSnapshot? { lock.withLock { snapshots.last } }
        }

        let env = try TestSyncEnvironment()
        defer { env.cleanup() }

        let collector = SnapshotCollector()
        let watchEngine = WatchSyncClientEngine(
            localStore: env.watchLocalStore,
            transport: env.transportPair.watchTransport,
            fastPullCooldown: 0,
            onWidgetStateChange: { localState in
                collector.append(WatchWidgetSnapshot.make(from: localState))
            }
        )

        _ = try await env.repository.importText("【丰巢】已到1号柜，取件码111111", source: .paste)
        _ = try await env.repository.importText("【中通】已到北门驿站，取件码222222", source: .paste)

        env.transportPair.setLinkState(
            watchActivated: true, watchReachable: true,
            phoneActivated: true, phoneReachable: true, emitEvents: false
        )
        await env.phoneEngine.start()
        await watchEngine.start()
        await env.pump()

        let afterSyncCount = collector.count
        let syncedSnapshot = try XCTUnwrap(collector.last)
        XCTAssertTrue(syncedSnapshot.hasSynced)
        XCTAssertEqual(syncedSnapshot.pendingCount, 2)

        // Connection flicker without local state mutation must not republish widget state.
        env.transportPair.setLinkState(
            watchActivated: true, watchReachable: false,
            phoneActivated: false, phoneReachable: false
        )
        await env.pump()
        XCTAssertEqual(collector.count, afterSyncCount)

        // Offline completion on Watch updates widget snapshot immediately before iPhone reconnects.
        let firstItem = await watchEngine.currentState().displayedPendingItems(sortedBy: .newestFirst).first
        let target = try XCTUnwrap(firstItem)
        _ = await watchEngine.markCompleted(target)
        let afterComplete = try XCTUnwrap(collector.last)
        XCTAssertEqual(afterComplete.pendingCount, 1)
        XCTAssertEqual(afterComplete.pendingSyncCount, 1)
        XCTAssertFalse(afterComplete.items.contains(where: { $0.id == target.id }))
    }

    func testActivationCanRetryAfterFailureAndCoalescesConcurrentAttempts() {
        var gate = WatchActivationGate()
        XCTAssertEqual(gate.begin(isActive: false), .start)
        XCTAssertEqual(gate.begin(isActive: false), .wait)
        gate.complete() // activationDidCompleteWith .notActivated
        XCTAssertEqual(gate.begin(isActive: false), .start)
        XCTAssertEqual(gate.begin(isActive: false), .wait)
        gate.complete()
        XCTAssertEqual(gate.begin(isActive: true), .alreadyActive)
        XCTAssertFalse(gate.inFlight)
    }

    func testFailedActivationRetriesOnRefreshAndStopsWhenConnected() async throws {
        let env = try TestSyncEnvironment()
        defer { env.cleanup() }
        let transport = env.transportPair.watchTransport
        transport.setState(.error("activation failed"), emitEvent: false)
        await env.watchEngine.start()
        XCTAssertEqual(transport.activationCount, 1)
        transport.setState(.inactive, emitEvent: false)
        await env.watchEngine.requestSyncFromPhone(userInitiated: true)
        XCTAssertEqual(transport.activationCount, 2)
        transport.setState(.connectedBackground, emitEvent: true)
        await env.watchEngine.handleBecameActive()
        XCTAssertEqual(transport.activationCount, 2)
    }

    func testColdConnectionPublishesOnlyPersistedItemsBeforeUIStarts() async throws {
        let env = try TestSyncEnvironment()
        defer { env.cleanup() }
        let result = try await env.repository.importText("【丰巢】已到1号柜，取件码111111", source: .paste)
        let item = try XCTUnwrap(result.addedRecords.first).toWatchPickupItem()
        _ = try await env.watchLocalStore.reconcileSnapshot(WatchSyncSnapshot(
            sourceEpoch: UUID(), revision: 1, generatedAt: Date(),
            isAvailable: true, items: [item], statusCounts: .zero
        ))

        let published = expectation(description: "first widget publication before UI start")
        let transport = env.transportPair.watchTransport
        transport.setState(.connecting, emitEvent: false)
        let engine = WatchSyncClientEngine(
            localStore: WatchLocalSyncStore(directoryURL: env.watchDir),
            transport: transport,
            onWidgetStateChange: { state in
                let snapshot = WatchWidgetSnapshot.make(from: state)
                XCTAssertTrue(snapshot.hasSynced)
                XCTAssertEqual(snapshot.pendingCount, 1)
                XCTAssertEqual(snapshot.primaryItem?.id, item.id)
                published.fulfill()
            }
        )
        engine.activateTransportSynchronously()
        transport.injectIncoming(.stateChanged(.connecting))
        await fulfillment(of: [published], timeout: 2)
        await engine.start()
        let state = await engine.currentState()
        XCTAssertEqual(state.snapshot?.items, [item])
    }

    func testColdBackgroundApplicationContextUpdatesPersistedStateAndWidgetBeforeStart() async throws {
        final class SnapshotCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var snapshots: [WatchWidgetSnapshot] = []
            func append(_ snapshot: WatchWidgetSnapshot) { lock.withLock { snapshots.append(snapshot) } }
            var last: WatchWidgetSnapshot? { lock.withLock { snapshots.last } }
        }

        let env = try TestSyncEnvironment()
        defer { env.cleanup() }

        // Seed Watch with an already-queued offline completion from a prior session before termination.
        let existing = try await env.repository.importText("【丰巢】已到1号柜，取件码111111", source: .paste)
        let existingRecord = try XCTUnwrap(existing.addedRecords.first)
        let existingItem = existingRecord.toWatchPickupItem()
        let initialSnapshot = WatchSyncSnapshot(
            sourceEpoch: UUID(),
            revision: 1,
            generatedAt: Date(),
            isAvailable: true,
            items: [existingItem],
            statusCounts: .zero
        )
        _ = try await env.watchLocalStore.reconcileSnapshot(initialSnapshot)
        _ = try await env.watchLocalStore.enqueueOperation(
            WatchPickupOperation(
                recordID: existingItem.id,
                expectedRecordVersion: existingItem.recordVersion,
                expectedCode: existingItem.code
            )
        )

        // Simulate cold background launch: activateTransportSynchronously() ONLY (UI start() never runs).
        let collector = SnapshotCollector()
        let coldWatchEngine = WatchSyncClientEngine(
            localStore: WatchLocalSyncStore(directoryURL: env.watchDir),
            transport: env.transportPair.watchTransport,
            fastPullCooldown: 0,
            onWidgetStateChange: { localState in
                collector.append(WatchWidgetSnapshot.make(from: localState))
            }
        )
        coldWatchEngine.activateTransportSynchronously()

        // iPhone adds a second parcel and pushes applicationContext while Watch is closed in background.
        let added = try await env.repository.importText("【中通】已到北门驿站，取件码222222", source: .paste)
        let addedItem = try XCTUnwrap(added.addedRecords.first).toWatchPickupItem()
        let incomingSnapshot = WatchSyncSnapshot(
            sourceEpoch: initialSnapshot.sourceEpoch,
            revision: 2,
            generatedAt: Date(),
            isAvailable: true,
            items: [existingItem, addedItem],
            statusCounts: .zero
        )
        let encodedContext = WatchWireDictionary(try WatchSyncCodec.encodeApplicationContext(snapshot: incomingSnapshot))
        await coldWatchEngine.receiveApplicationContext(encodedContext)

        // Offline completion on existingItem must remain preserved while addedItem appears immediately.
        let converged = await coldWatchEngine.syncForBackgroundRefresh()
        let widgetSnapshot = WatchWidgetSnapshot.make(from: converged)
        XCTAssertTrue(widgetSnapshot.hasSynced)
        XCTAssertEqual(widgetSnapshot.pendingCount, 1)
        XCTAssertEqual(widgetSnapshot.pendingSyncCount, 1)
        XCTAssertEqual(widgetSnapshot.primaryItem?.code, "222222")
        XCTAssertEqual(collector.last?.primaryItem?.code, "222222")
    }

    // MARK: - Helpers

    private func makeRecord(
        code: String,
        location: String?,
        platform: String?,
        createdAt: Date
    ) -> PickupRecord {
        PickupRecord(
            id: UUID(),
            rawText: "secret-raw-sms \(code)",
            code: code,
            location: location,
            platform: platform,
            createdAt: createdAt,
            source: .paste,
            fingerprint: "fp-\(code)-\(UUID().uuidString)",
            completedAt: nil,
            archivedAt: nil
        )
    }
}

// MARK: - Deterministic In-Memory Paired Transport for End-to-End Tests

private final class TestSyncEnvironment {
    let rootDir: URL
    let watchDir: URL
    let recordsFileURL: URL
    let repository: PickupRepository
    let watchLocalStore: WatchLocalSyncStore
    let phoneProcessedStore: WatchProcessedOperationStore
    let phoneMetadataStore: WatchSyncMetadataStore
    let transportPair: InMemoryWatchTransportPair
    let phoneEngine: PhoneWatchSyncEngine
    let watchEngine: WatchSyncClientEngine

    init() throws {
        rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("shouxia-watch-tests-\(UUID().uuidString)", isDirectory: true)
        watchDir = rootDir.appendingPathComponent("watch", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
        recordsFileURL = rootDir.appendingPathComponent("pickups.json")
        repository = PickupRepository(fileURL: recordsFileURL)
        watchLocalStore = WatchLocalSyncStore(directoryURL: watchDir)
        phoneProcessedStore = WatchProcessedOperationStore(fileURL: rootDir.appendingPathComponent("phone-processed.json"))
        phoneMetadataStore = WatchSyncMetadataStore(fileURL: rootDir.appendingPathComponent("phone-meta.json"))
        transportPair = InMemoryWatchTransportPair()
        phoneEngine = PhoneWatchSyncEngine(
            repository: repository,
            processedStore: phoneProcessedStore,
            metadataStore: phoneMetadataStore,
            transport: transportPair.phoneTransport,
            onRepositoryMutated: {}
        )
        watchEngine = WatchSyncClientEngine(
            localStore: watchLocalStore,
            transport: transportPair.watchTransport,
            fastPullCooldown: 0
        )
    }

    func seedRecords(_ records: [PickupRecord]) throws {
        let data = try JSONEncoder().encode(records)
        try data.write(to: recordsFileURL, options: .atomic)
    }

    func startBoth(reachable: Bool) async {
        transportPair.setLinkState(
            watchActivated: true,
            watchReachable: reachable,
            phoneActivated: true,
            phoneReachable: reachable,
            emitEvents: false
        )
        await phoneEngine.start()
        await watchEngine.start()
    }

    func pump() async {
        for _ in 0..<8 {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: rootDir)
    }
}

private final class InMemoryWatchTransportPair: @unchecked Sendable {
    let phoneTransport: Endpoint
    let watchTransport: Endpoint

    init() {
        phoneTransport = Endpoint()
        watchTransport = Endpoint()
        phoneTransport.peer = watchTransport
        watchTransport.peer = phoneTransport
    }

    func setLinkState(
        watchActivated: Bool,
        watchReachable: Bool,
        phoneActivated: Bool,
        phoneReachable: Bool,
        emitEvents: Bool = true
    ) {
        let phoneState: WatchConnectionState = !phoneActivated ? .inactive : (phoneReachable ? .connectedReachable : .connectedBackground)
        let watchState: WatchConnectionState = !watchActivated ? .inactive : (watchReachable ? .connectedReachable : .connectedBackground)
        phoneTransport.setState(phoneState, emitEvent: emitEvents)
        watchTransport.setState(watchState, emitEvent: emitEvents)
        if watchActivated, phoneActivated {
            watchTransport.deliverPendingUserInfos()
            phoneTransport.deliverPendingUserInfos()
            watchTransport.deliverPendingContext()
            phoneTransport.deliverPendingContext()
        }
    }

    final class Endpoint: WatchConnectivityTransport, @unchecked Sendable {
        private let lock = NSLock()
        weak var peer: Endpoint?
        var failNextContextUpdate = false
        var alwaysFailContextUpdate = false

        private var _state: WatchConnectionState = .inactive
        private var _receivedContext: WatchWireDictionary?
        private var pendingContextToPeer: WatchWireDictionary?
        private var pendingUserInfosToPeer: [(UUID?, WatchWireDictionary)] = []
        private var eventHandler: (@Sendable (WatchTransportEvent) -> Void)?
        private var requestHandler: (@Sendable (WatchWireDictionary) async -> WatchWireDictionary?)?
        private var userInfoHandler: (@Sendable (WatchWireDictionary) async -> Void)?

        var queuedUserInfoCount: Int {
            lock.withLock { pendingUserInfosToPeer.count }
        }

        var connectionState: WatchConnectionState {
            lock.withLock { _state }
        }

        var receivedApplicationContext: WatchWireDictionary? {
            lock.withLock { _receivedContext }
        }

        func setEventHandler(_ handler: @escaping @Sendable (WatchTransportEvent) -> Void) {
            lock.withLock { eventHandler = handler }
        }

        func setRequestHandler(
            _ handler: @escaping @Sendable (WatchWireDictionary) async -> WatchWireDictionary?
        ) {
            lock.withLock { requestHandler = handler }
        }

        func setUserInfoHandler(_ handler: @escaping @Sendable (WatchWireDictionary) async -> Void) {
            lock.withLock { userInfoHandler = handler }
        }

        private var activationAttempts = 0
        var activationCount: Int { lock.withLock { activationAttempts } }

        func activate() {
            let state = lock.withLock {
                activationAttempts += 1
                return _state
            }
            emit(.stateChanged(state))
        }

        func setState(_ state: WatchConnectionState, emitEvent: Bool) {
            lock.withLock { _state = state }
            if emitEvent {
                emit(.stateChanged(state))
            }
        }

        func injectIncoming(_ event: WatchTransportEvent) {
            if case let .receivedApplicationContext(ctx) = event {
                lock.withLock { _receivedContext = ctx }
            }
            emit(event)
        }

        func updateApplicationContext(_ context: WatchWireDictionary) throws {
            let state = lock.withLock { _state }
            guard state.canAttemptTransport else { throw WatchTransportError.sessionNotActivated }
            let shouldFail = lock.withLock { () -> Bool in
                if alwaysFailContextUpdate {
                    return true
                }
                if failNextContextUpdate {
                    failNextContextUpdate = false
                    return true
                }
                return false
            }
            if shouldFail {
                throw WatchTransportError.sendFailed("simulated transient context failure")
            }
            guard let peer else { return }
            peer.lock.withLock { peer._receivedContext = context }
            if peer.connectionState.canAttemptTransport {
                peer.emit(.receivedApplicationContext(context))
            } else {
                lock.withLock { pendingContextToPeer = context }
            }
        }

        func sendMessage(_ message: WatchWireDictionary) async throws -> WatchWireDictionary? {
            let state = lock.withLock { _state }
            guard state.isActivated else { throw WatchTransportError.sessionNotActivated }
            guard state.isReachable, let peer, peer.connectionState.isReachable else {
                throw WatchTransportError.notReachable
            }
            if let handler = peer.lock.withLock({ peer.requestHandler }) {
                return await handler(message)
            }
            peer.emit(.receivedMessage(message))
            return nil
        }

        func sendOneWayMessage(_ message: WatchWireDictionary) {
            let state = lock.withLock { _state }
            guard state.isActivated, state.isReachable, let peer, peer.connectionState.isReachable else {
                return
            }
            peer.emit(.receivedMessage(message))
        }

        func transferUserInfo(_ userInfo: WatchWireDictionary, deduplicatingOperationID: UUID?) throws {
            let state = lock.withLock { _state }
            guard state.canAttemptTransport else { throw WatchTransportError.sessionNotActivated }
            guard let peer else { return }

            if peer.connectionState.canAttemptTransport {
                peer.deliverUserInfo(userInfo)
            } else {
                lock.withLock {
                    if let opID = deduplicatingOperationID {
                        if pendingUserInfosToPeer.contains(where: { $0.0 == opID }) {
                            return
                        }
                    } else if let kind = WatchSyncCodec.envelopeKind(in: userInfo.storage) {
                        switch kind {
                        case .syncRequest:
                            if pendingUserInfosToPeer.contains(where: { WatchSyncCodec.envelopeKind(in: $0.1.storage) == .syncRequest }) {
                                return
                            }
                        case .snapshotMessage:
                            pendingUserInfosToPeer.removeAll { WatchSyncCodec.envelopeKind(in: $0.1.storage) == .snapshotMessage }
                        case .operation, .operationAck, .applicationContext:
                            break
                        }
                    }
                    pendingUserInfosToPeer.append((deduplicatingOperationID, userInfo))
                }
            }
        }

        func deliverPendingUserInfos() {
            guard let peer, peer.connectionState.canAttemptTransport else { return }
            let queued = lock.withLock { () -> [(UUID?, WatchWireDictionary)] in
                let items = pendingUserInfosToPeer
                pendingUserInfosToPeer.removeAll()
                return items
            }
            for (_, payload) in queued {
                peer.deliverUserInfo(payload)
            }
        }

        private func deliverUserInfo(_ payload: WatchWireDictionary) {
            if let handler = lock.withLock({ userInfoHandler }) {
                Task {
                    await handler(payload)
                }
            } else {
                emit(.receivedUserInfo(payload))
            }
        }

        func deliverPendingContext() {
            guard let peer, peer.connectionState.canAttemptTransport else { return }
            let ctx = lock.withLock { () -> WatchWireDictionary? in
                let value = pendingContextToPeer
                pendingContextToPeer = nil
                return value
            }
            if let ctx {
                peer.emit(.receivedApplicationContext(ctx))
            }
        }

        private func emit(_ event: WatchTransportEvent) {
            let handler = lock.withLock { eventHandler }
            handler?(event)
        }
    }
}
