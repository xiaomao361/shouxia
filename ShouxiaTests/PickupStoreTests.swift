import Combine
import XCTest
#if os(iOS)
import UIKit
#endif
@testable import Shouxia

final class PickupStoreTests: XCTestCase {
    @MainActor
    func testHandoffImportFailureKeepsRecordsAndProvidesVisibleRecoveryMessage() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let blocker = root.appendingPathComponent("blocker")
        let original = Data("keep this file".utf8)
        try original.write(to: blocker)
        let store = PickupStore(repository: PickupRepository(fileURL: blocker.appendingPathComponent("records.json")))
        let record = PickupRecord(id: UUID(), rawText: "取件码1234", code: "1234", location: "北门驿站",
                                  platform: nil, createdAt: Date(), source: .paste, fingerprint: "test-handoff",
                                  completedAt: nil, archivedAt: nil)
        let imported = await store.importHandoffPackage(PickupHandoffPackage(records: [record]))
        XCTAssertFalse(imported)
        XCTAssertTrue(store.records.isEmpty)
        guard case let .error(message)? = store.notice else { return XCTFail("Failed import needs an error for the review sheet") }
        XCTAssertFalse(message.isEmpty)
        XCTAssertEqual(try Data(contentsOf: blocker), original)
    }

    @MainActor
    func testReviewGateRejectsWholeUnconfirmedSelectionBeforeAnyWrite() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("records.json")
        let store = PickupStore(repository: PickupRepository(fileURL: file))
        let valid = ImagePickupCandidate(code: "1234", location: "北门驿站", platform: nil, confidence: 0.95, isLabelled: true)
        let truncated = ImagePickupCandidate(code: "5678", location: "南门驿站", platform: nil, confidence: 0.95,
                                              isLabelled: true, reviewIssue: .truncated)
        let saved = await store.importImageCandidates([valid, truncated])
        XCTAssertFalse(saved)
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        guard case .error = store.notice else { return XCTFail("Rejected review must stay an error") }
    }

    @MainActor
    func testReviewedFieldsAreSavedWithoutReparsingAndWriteFailureKeepsReview() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let candidate = ImagePickupCandidate(code: "1234", location: "幸福里[A区]快递柜", platform: "中通", confidence: 0.95, isLabelled: true)
        let store = PickupStore(repository: PickupRepository(fileURL: root.appendingPathComponent("records.json")))
        let saved = await store.importImageCandidates([candidate])
        XCTAssertTrue(saved)
        XCTAssertEqual(store.records.first?.location, "幸福里[A区]快递柜")
        let blocker = root.appendingPathComponent("blocker")
        try Data("do not overwrite".utf8).write(to: blocker)
        let failing = PickupStore(repository: PickupRepository(fileURL: blocker.appendingPathComponent("records.json")))
        let review = PickupCandidateReview(candidates: [candidate])
        let failed = await failing.importImageCandidates(try review.validatedSelection().map(\.candidate))
        XCTAssertFalse(failed)
        XCTAssertEqual(review.selectedCount, 1)
        XCTAssertEqual(try Data(contentsOf: blocker), Data("do not overwrite".utf8))
    }

    @MainActor
    func testPartialRecognitionSavesValidNoticeAndReportsMissingOneAcrossSources() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let text = "【中通】已到北门驿站，取件码1234\n【丰巢】取件码****，已到南门快递柜"
        let store = PickupStore(repository: PickupRepository(fileURL: root.appendingPathComponent("manual.json")))
        await store.importText(text, source: .paste)
        XCTAssertEqual(store.records.count, 1)
        guard case let .error(message)? = store.notice else { return XCTFail("Partial import must remain visible") }
        XCTAssertTrue(message.contains("已添加 1 个"))
        XCTAssertTrue(message.contains("另有 1 条"))
        await store.importText(text, source: .paste)
        guard case let .error(retry)? = store.notice else { return XCTFail("Partial duplicate retry must remain visible") }
        XCTAssertTrue(retry.contains("已存在"))
        XCTAssertFalse(retry.contains("已添加 0"))

        let images = PickupStore(repository: PickupRepository(fileURL: root.appendingPathComponent("images.json")))
        let candidates = try ImagePickupExtractor().candidates(from: text.components(separatedBy: .newlines).map {
            RecognizedTextLine(text: $0, confidence: 0.95, minX: 0, midY: 0)
        })
        XCTAssertEqual(candidates.first?.unresolvedNotificationCount, 1)
        XCTAssertEqual(try PickupSharedTextParser().candidates(from: text).first?.unresolvedNotificationCount, 1)
        await images.importImageCandidates(candidates)
        guard case let .error(imageMessage)? = images.notice else { return XCTFail("Image omission must remain visible") }
        XCTAssertTrue(imageMessage.contains("另有 1 条"))

        let automatic = PickupStore(repository: PickupRepository(fileURL: root.appendingPathComponent("automatic.json")))
        await automatic.importClipboardAutomatically(text)
        XCTAssertEqual(automatic.records.count, 1)
        guard case .error = automatic.notice else { return XCTFail("Automatic partial import cannot be plain success") }
    }

    @MainActor
    func testImageSaveKeepsSameCodeAtTwoPlacesAndExactRetryDeduplicates() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PickupStore(repository: PickupRepository(fileURL: root.appendingPathComponent("records.json")))
        let candidates = [
            ImagePickupCandidate(code: "1234", location: "北门驿站", platform: "中通", confidence: 0.95, isLabelled: true),
            ImagePickupCandidate(code: "1234", location: "南门便利店", platform: "圆通", confidence: 0.95, isLabelled: true),
        ]
        await store.importImageCandidates(candidates)
        XCTAssertEqual(store.records.map(\.location), ["北门驿站", "南门便利店"])
        await store.importImageCandidates(candidates)
        XCTAssertEqual(store.records.count, 2)
        XCTAssertEqual(store.notice, .neutral("这些取件码已添加"))
    }

    @MainActor
    func testImportCompletionAndUndoPublishPendingRecords() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = PickupRepository(fileURL: root.appendingPathComponent("records.json"))
        let store = PickupStore(repository: repository)
        var pendingCounts: [Int] = []
        let subscription = store.$records.sink { records in
            pendingCounts.append(records.filter { !$0.isCompleted && !$0.isArchived }.count)
        }
        await store.load()
        await store.importText("取件码1234，北门驿站", source: .paste)
        let record = try XCTUnwrap(store.pendingRecords.first)
        XCTAssertEqual(pendingCounts.last, 1)
        store.beginCompletion(record)
        XCTAssertEqual(pendingCounts.last, 0)
        await store.persistCompletion(record)
        XCTAssertEqual(store.historyRecords.count, 1)
        await store.undoLastCompletion()
        XCTAssertEqual(pendingCounts.last, 1)
        XCTAssertTrue(store.historyRecords.isEmpty)
        withExtendedLifetime(subscription) {}
    }

    @MainActor
    func testReadFailurePublishesErrorAndRecoveryClearsFailure() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("records.json")
        try Data("invalid-json".utf8).write(to: file)
        let store = PickupStore(repository: PickupRepository(fileURL: file))
        var states: [PickupStore.LoadState] = []
        let subscription = store.$loadState.sink { states.append($0) }
        XCTAssertEqual(states, [.loading])

        await store.load()
        XCTAssertEqual(states.last, .failed)
        XCTAssertEqual(store.notice, PickupStore.readFailureNotice)
        try Data("[]".utf8).write(to: file)
        await store.load()
        XCTAssertEqual(states, [.loading, .failed, .loading, .loaded])
        XCTAssertNil(store.notice)
        XCTAssertTrue(store.records.isEmpty)
        withExtendedLifetime(subscription) {}
    }

    @MainActor
    func testFailedRefreshKeepsLastReadRecordsAndRetryPreservesUnrelatedNotice() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("records.json")
        let store = PickupStore(repository: PickupRepository(fileURL: file))
        await store.importText("取件码1234，北门驿站", source: .paste)
        let original = try Data(contentsOf: file)
        XCTAssertEqual(store.loadState, .loaded)

        try Data("invalid-json".utf8).write(to: file)
        await store.load()
        XCTAssertEqual(store.loadState, .failed)
        XCTAssertEqual(store.pendingRecords.map(\.code), ["1234"])

        try original.write(to: file)
        let unrelatedNotice = PickupStore.Notice.error("交接包无法读取")
        store.showNotice(unrelatedNotice)
        await store.load()
        XCTAssertEqual(store.loadState, .loaded)
        XCTAssertEqual(store.pendingRecords.map(\.code), ["1234"])
        XCTAssertEqual(store.notice, unrelatedNotice)
    }
}

extension PickupStoreTests {
    func testCompleteAllDragRequiresDeliberateRightwardRelease() {
        func drag(_ x: CGFloat, _ y: CGFloat = 0) -> CompleteAllDrag {
            CompleteAllDrag(translation: CGSize(width: x, height: y), travel: 250)
        }
        XCTAssertFalse(drag(0).ready)
        XCTAssertFalse(drag(-250).ready)
        XCTAssertFalse(drag(209).ready)
        XCTAssertFalse(drag(250, 100).ready)
        XCTAssertTrue(drag(210, -15).ready)
        XCTAssertTrue(drag(275).ready)
        XCTAssertEqual(drag(275).offset, 250)
        XCTAssertEqual(drag(-12).offset, 0)
    }

    @MainActor
    func testCompleteAllUsesSwipeSnapshotAndUndoLeavesOtherHistoryAlone() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = PickupRepository(fileURL: root.appendingPathComponent("records.json"))
        let store = PickupStore(repository: repo)
        await store.importText("取件码 1001", source: .paste)
        let previous = try XCTUnwrap(store.pendingRecords.first)
        _ = try await repo.complete(id: previous.id)
        await store.importText("取件码 2002", source: .paste)
        await store.importText("取件码 3003", source: .paste)
        let swipe = store.pendingRecords
        XCTAssertEqual(swipe.count, 2)
        _ = try await repo.importText("取件码 4004", source: .smsAutomation)
        let success = await store.completeSelection(swipe)
        XCTAssertTrue(success)
        XCTAssertEqual(store.pendingRecords.map(\.code), ["4004"])
        XCTAssertEqual(store.completionLabel, "已取到 2 件")
        XCTAssertEqual(Set(store.lastCompletion.compactMap(\.completedAt)).count, 1)
        let persisted = try await repo.records()
        XCTAssertEqual(persisted, store.records)
        XCTAssertEqual(store.historyRecords.count, 3)
        await store.undoLastCompletion()
        XCTAssertEqual(Set(store.pendingRecords.map(\.code)), ["2002", "3003", "4004"])
        XCTAssertEqual(store.historyRecords.map(\.id), [previous.id])
        XCTAssertNil(store.lastCompleted)
        let restored = try await repo.records()
        XCTAssertEqual(restored, store.records)
    }

    @MainActor
    func testStaleSelectionCannotPartiallyCompleteOrUndo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = PickupRepository(fileURL: root.appendingPathComponent("records.json"))
        let store = PickupStore(repository: repo)
        for code in ["1001", "2002", "3003"] {
            await store.importText("取件码 \(code)", source: .paste)
        }
        let list = store.pendingRecords
        let first = try XCTUnwrap(list.first)
        _ = try await repo.complete(id: first.id)
        let stale = await store.completeSelection(list)
        XCTAssertFalse(stale)
        XCTAssertEqual(store.pendingRecords.count, 2)
        XCTAssertEqual(store.historyRecords.map(\.id), [first.id])
        XCTAssertNil(store.lastCompleted)
        XCTAssertEqual(store.notice, .error("待取包裹已变化，请重新核对"))
        let remaining = store.pendingRecords
        let success = await store.completeSelection(remaining)
        XCTAssertTrue(success)
        let changed = try XCTUnwrap(remaining.first)
        _ = try await repo.undoCompletion(id: changed.id)
        _ = try await repo.handOff(ids: [changed.id])
        await store.undoLastCompletion()
        XCTAssertTrue(store.pendingRecords.isEmpty)
        XCTAssertEqual(store.historyRecords.filter(\.isHandedOff).map(\.id), [changed.id])
        XCTAssertEqual(store.notice, .error("记录已变化，请到收下记录中恢复"))
        XCTAssertNil(store.lastCompleted)
    }

    @MainActor
    func testSelectionRejectsDuplicateEditedAndUnavailableInputs() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("records.json")
        let repo = PickupRepository(fileURL: file)
        let store = PickupStore(repository: repo)
        await store.importText("取件码 1001", source: .paste)
        await store.importText("取件码 2002", source: .paste)
        let items = store.pendingRecords
        let first = try XCTUnwrap(items.first)
        let duplicate = await store.completeSelection([first, first])
        XCTAssertFalse(duplicate)
        _ = try await repo.update(id: first.id, code: "9009", location: "东门")
        let edited = await store.completeSelection(items)
        XCTAssertFalse(edited)
        XCTAssertEqual(store.pendingRecords.count, 2)
        let data = Data("corrupt".utf8)
        try data.write(to: file)
        let unreadable = await store.completeSelection(store.pendingRecords)
        XCTAssertFalse(unreadable)
        XCTAssertTrue(store.loadFailed)
        XCTAssertNil(store.lastCompleted)
        XCTAssertFalse(store.savingCompletion)
        XCTAssertEqual(try Data(contentsOf: file), data)
    }

    @MainActor
    func testExplicitSubsetAndWidgetFailureAreIndependent() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = PickupRepository(fileURL: root.appendingPathComponent("records.json"),
                                    surfacePublisher: { _ in throw CocoaError(.fileWriteUnknown) })
        let store = PickupStore(repository: repo)
        for code in ["1001", "2002", "3003"] {
            await store.importText("取件码 \(code)", source: .paste)
        }
        let selected = store.pendingRecords.filter { $0.code != "2002" }
        let result = await store.completeSelection(selected)
        XCTAssertTrue(result)
        XCTAssertEqual(store.notice, .error("取件信息已保存，小组件暂时无法更新"))
        XCTAssertEqual(store.pendingRecords.map(\.code), ["2002"])
        XCTAssertEqual(store.lastCompletion.count, 2)
        await store.undoLastCompletion()
        XCTAssertEqual(store.pendingRecords.count, 3)
    }

    @MainActor
    func testOnlyExplicitlySharedLocationPreselectsBatch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = PickupRepository(fileURL: root.appendingPathComponent("records.json"))
        let batch = UUID()
        let a = try await repo.importText("取件码 1001", source: .paste, importBatchID: batch)
        let b = try await repo.importText("取件码 2002", source: .paste, importBatchID: batch)
        var first = try XCTUnwrap(a.addedRecords.first)
        var second = try XCTUnwrap(b.addedRecords.first)
        XCTAssertTrue(first.sharesPickupGroup(with: second))
        XCTAssertFalse(PickupRecord.hasConfirmedSharedLocation([first, second]))
        first.location = "北门"
        first.locationSource = .recognized
        XCTAssertEqual(PickupRecord.completionScope([first, second]), "1 件地点待确认")
        second.location = "南门"
        second.locationSource = .userEdited
        XCTAssertFalse(PickupRecord.hasConfirmedSharedLocation([first, second]))
        XCTAssertEqual(PickupRecord.completionScope([first, second]), "2 个地点")
        second.location = " 北门 "
        XCTAssertTrue(PickupRecord.hasConfirmedSharedLocation([first, second]))
        second.locationSource = .commonDefault
        XCTAssertFalse(PickupRecord.hasConfirmedSharedLocation([first, second]))
    }
}

extension PickupStoreTests {
    @MainActor
    func testTransientNoticesExpireAndIdenticalMessagesRestartTheirTimer() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = PickupRepository(fileURL: root.appendingPathComponent("records.json"))
        let success = PickupStore(repository: repo)
        let repeated = PickupStore(repository: repo)
        let error = PickupStore(repository: repo)
        let readFailure = PickupStore(repository: repo)
        XCTAssertEqual(PickupStore.Notice.success("完成").dismissalDelay, .seconds(3))
        XCTAssertEqual(PickupStore.Notice.neutral("重复").dismissalDelay, .seconds(3))
        XCTAssertEqual(PickupStore.Notice.error("失败").dismissalDelay, .seconds(6))
        XCTAssertNil(PickupStore.readFailureNotice.dismissalDelay)
        #if os(iOS)
        let voiceOver = UIAccessibility.isVoiceOverRunning
        #else
        let voiceOver = false
        #endif
        success.showNotice(.success("完成"))
        repeated.showNotice(.neutral("重复"))
        error.showNotice(.error("失败"))
        readFailure.showNotice(PickupStore.readFailureNotice)
        try await Task.sleep(for: .seconds(2))
        repeated.showNotice(.neutral("重复"))
        try await Task.sleep(for: .seconds(voiceOver ? 8.5 : 1.5))
        XCTAssertNil(success.notice)
        XCTAssertEqual(repeated.notice, .neutral("重复"))
        XCTAssertEqual(error.notice, voiceOver ? nil : .error("失败"))
        success.showNotice(.error("可关闭"))
        success.dismissNotice()
        XCTAssertNil(success.notice)
        try await Task.sleep(for: .seconds(3))
        XCTAssertNil(repeated.notice)
        XCTAssertNil(error.notice)
        XCTAssertEqual(readFailure.notice, PickupStore.readFailureNotice)
    }
}
