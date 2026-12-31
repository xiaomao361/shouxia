import XCTest
@testable import Shouxia

final class PickupImageShareTests: XCTestCase {
    func testSharedTextKeepsCodesAndPlaceWithoutPrivateRawText() throws {
        let candidates = try PickupSharedTextParser().candidates(
            from: "【菜鸟】包裹已到北门驿站，取件码 3-2-4012、829146，电话13812345678，运单98765432109876"
        )
        XCTAssertEqual(candidates.map(\.code), ["3-2-4012", "829146"])
        XCTAssertEqual(candidates.map(\.location), ["北门驿站", "北门驿站"])
        for candidate in candidates {
            XCTAssertFalse(candidate.sanitizedImportText.contains("13812345678"))
            XCTAssertFalse(candidate.sanitizedImportText.contains("98765432109876"))
        }
    }

    func testSharedTextNotificationsDoNotBorrowEachOthersPlace() throws {
        let candidates = try PickupSharedTextParser().candidates(
            from: "【菜鸟】包裹已到北门驿站，取件码 829146\n【丰巢】快递已到南门快递柜，取件码 654321\n取件码 123456"
        )
        XCTAssertEqual(candidates.map(\.location), ["北门驿站", "南门快递柜", nil])
        XCTAssertEqual(candidates.map(\.platform), ["菜鸟", "丰巢", nil])
    }

    func testMultilineSingleNotificationKeepsPlace() throws {
        let candidates = try PickupSharedTextParser().candidates(from: "包裹已到北门驿站\n取件码：AB1234")
        XCTAssertEqual(candidates.first?.code, "AB1234")
        XCTAssertEqual(candidates.first?.location, "北门驿站")
    }

    func testExplicitBareCodeAcceptedWithoutIncidentalNumberFallback() throws {
        let parser = PickupSharedTextParser()
        XCTAssertEqual(try parser.candidates(from: "AB1234").first?.code, "AB1234")
        XCTAssertEqual(try parser.candidates(from: "3-2-4012").first?.code, "3-2-4012")
        XCTAssertThrowsError(try parser.candidates(from: "会议室 829146，下周见"))
        XCTAssertThrowsError(try parser.candidates(from: "13812345678"))
        XCTAssertThrowsError(try parser.candidates(from: "hello"))
        XCTAssertThrowsError(try parser.candidates(from: String(repeating: "a", count: 65537)))
    }

    func testSharedTextSourceAndMixedBatchRoundTripWithMinimumFields() async throws {
        let root = try workspace()
        let queue = PickupImageShareQueue(directory: root.appendingPathComponent("queue"))
        let repository = PickupRepository(fileURL: root.appendingPathComponent("pickups.json"))
        let textItem = PickupImageShareBatch.Item(code: "829146", location: "北门驿站", platform: "菜鸟", source: .sharedText)
        let imageItem = PickupImageShareBatch.Item(code: "654321", location: nil, platform: nil)
        try queue.enqueue(.init(items: [textItem, imageItem]))
        _ = try await repository.receiveSharedImages(from: queue)
        let records = try await repository.records()
        XCTAssertEqual(records.first { $0.code == "829146" }?.source, .sharedText)
        XCTAssertEqual(records.first { $0.code == "654321" }?.source, .imageRecognition)
        XCTAssertEqual(PickupSource.sharedText.displayName, "文字分享")
        let decoded = try JSONDecoder().decode([PickupRecord].self, from: Data(contentsOf: root.appendingPathComponent("pickups.json")))
        XCTAssertEqual(decoded, records)
        XCTAssertTrue(try queue.pendingFiles().isEmpty)
    }

    func testLegacyQueueWithoutSourceStillImportsAsImage() throws {
        let legacy = batch()
        let data = try JSONEncoder().encode(legacy)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("source"))
        let decoded = try JSONDecoder().decode(PickupImageShareBatch.self, from: data).validated()
        XCTAssertEqual(decoded.items.first?.effectiveSource, .imageRecognition)
        let spoofed = PickupImageShareBatch.Item(code: "829146", location: nil, platform: nil, source: .smsAutomation)
        XCTAssertThrowsError(try PickupImageShareBatch(items: [spoofed]).validated())
    }

    func testMissingContextDoesNotSilentlyMergeWithKnownLocation() throws {
        let text = try PickupSharedTextParser().candidates(from: "取件码829146")
        let image = ImagePickupCandidate(code: "829146", location: "北门驿站", platform: "菜鸟", confidence: 0.8, isLabelled: true)
        let merged = ImagePickupBatchMerger().merge([text, [image]])
        XCTAssertEqual(merged.count, 2)
        XCTAssertNil(merged.first?.location)
        XCTAssertEqual(merged.last?.location, "北门驿站")
    }

    func testPartialImportFailureRemainsVisibleWhenWidgetRefreshAlsoFails() async throws {
        let root = try workspace()
        let queue = PickupImageShareQueue(directory: root.appendingPathComponent("queue"))
        try queue.enqueue(batch())
        try Data("bad batch".utf8).write(to: queue.directory.appendingPathComponent("bad.json"))
        let repository = PickupRepository(fileURL: root.appendingPathComponent("pickups.json"))
        let receipt = try await repository.receiveSharedImages(from: queue)
        let message = try XCTUnwrap(receipt.message(surfaceRefreshFailed: true))
        XCTAssertTrue(message.contains("已从分享添加 1 个"))
        XCTAssertTrue(message.contains("1 批分享未处理完成"))
        XCTAssertTrue(message.contains("已保留"))
        XCTAssertTrue(message.contains("小组件暂时无法更新"))
        XCTAssertEqual(try queue.pendingFiles().count, 1)
    }

    func testAllFailedReceiptDoesNotClaimZeroItemsWereAdded() {
        let receipt = PickupImageShareReceipt(failedBatchCount: 2)
        let message = receipt.message(surfaceRefreshFailed: false)
        XCTAssertFalse(message?.contains("已添加") ?? true)
        XCTAssertTrue(message?.contains("2 批分享未处理完成") ?? false)
        XCTAssertNil(PickupImageShareReceipt().message(surfaceRefreshFailed: false))
        XCTAssertEqual(PickupImageShareReceipt(duplicateCount: 1).message(surfaceRefreshFailed: false),
                       "分享的取件码已在收下中")
    }

    func testRecognitionFailuresDistinguishRecoveryAndHideProviderDetails() {
        let oversized = PickupShareFeedback.recognitionFailure(PickupImageShareError.oversizedImage, isImage: true)
        let longText = PickupShareFeedback.recognitionFailure(PickupSharedTextParser.SharedTextError.tooLong, isImage: false)
        let noCode = PickupShareFeedback.recognitionFailure(ImagePickupRecognitionError.noPickupCode, isImage: true)
        XCTAssertTrue(oversized.contains("图片过大"))
        XCTAssertTrue(longText.contains("文字太长"))
        XCTAssertTrue(noCode.contains("没有找到明确的取件码"))
        let providerError = NSError(domain: "private-provider-path", code: 99,
                                    userInfo: [NSLocalizedDescriptionKey: "/private/source/message"])
        let failure = PickupShareFeedback.recognitionFailure(providerError, isImage: false)
        XCTAssertTrue(failure.contains("重新分享"))
        XCTAssertFalse(failure.contains("/private/"))
        let grouped = PickupShareFeedback.groupedFailures([oversized, longText, oversized])
        XCTAssertEqual(grouped, ["2 项：\(oversized)", "1 项：\(longText)"])
    }

    func testQueueFailureGivesRecoveryWithoutExposingSystemError() throws {
        let root = try workspace()
        let blocked = root.appendingPathComponent("blocked")
        try Data("existing file".utf8).write(to: blocked)
        let queue = PickupImageShareQueue(directory: blocked)
        do {
            try queue.enqueue(batch())
            XCTFail("Saving into a file must fail")
        } catch {
            let message = PickupShareFeedback.saveFailure(error)
            XCTAssertTrue(message.contains("已保留当前勾选"))
            XCTAssertFalse(message.contains(root.path))
        }
        XCTAssertEqual(try Data(contentsOf: blocked), Data("existing file".utf8))
        XCTAssertTrue(PickupShareFeedback.saveFailure(CocoaError(.fileWriteOutOfSpace)).contains("存储空间不足"))
        XCTAssertTrue(PickupShareFeedback.saveFailure(PickupImageShareError.queueFull).contains("先打开收下"))
    }

    func testSameCodeDifferentPlacesSurvivesQueueCommitReopenAndRetry() async throws {
        let root = try workspace()
        let queue = PickupImageShareQueue(directory: root.appendingPathComponent("queue"))
        let file = root.appendingPathComponent("records.json")
        let items = [
            PickupImageShareBatch.Item(code: "1234", location: "北门驿站", platform: "中通"),
            PickupImageShareBatch.Item(code: "1234", location: "南门便利店", platform: "圆通"),
        ]
        XCTAssertEqual(Set(items.map(\.id)).count, 2)
        let batch = PickupImageShareBatch(items: items)
        try queue.enqueue(batch)
        let repository = PickupRepository(fileURL: file)
        let first = try await repository.receiveSharedImages(from: queue)
        XCTAssertEqual(first.addedCount, 2)
        let saved = try await PickupRepository(fileURL: file).records()
        XCTAssertEqual(saved.map(\.location), ["北门驿站", "南门便利店"])
        for record in saved { _ = try await repository.complete(id: record.id) }
        try queue.enqueue(batch)
        let retry = try await repository.receiveSharedImages(from: queue)
        XCTAssertEqual(retry.duplicateCount, 2)
        XCTAssertEqual(retry.addedCount, 0)
        XCTAssertTrue(try queue.pendingFiles().isEmpty)
    }

    func testLegacyCompletedQueueRetryKeepsOldFingerprint() async throws {
        let root = try workspace()
        let file = root.appendingPathComponent("records.json")
        let queue = PickupImageShareQueue(directory: root.appendingPathComponent("queue"))
        let package = batch()
        let legacyFingerprint = try PickupParser().parse("取件码 3-2-4012\n分享批次 \(package.id.uuidString)").fingerprint
        let legacy = PickupRecord(id: UUID(), rawText: "取件码 3-2-4012", code: "3-2-4012",
                                  location: "已更正地点", platform: "菜鸟", createdAt: Date(),
                                  source: .imageRecognition, fingerprint: legacyFingerprint,
                                  importBatchID: package.id, completedAt: Date(), archivedAt: nil)
        let original = try JSONEncoder().encode([legacy])
        try original.write(to: file)
        try queue.enqueue(package)
        let receipt = try await PickupRepository(fileURL: file).receiveSharedImages(from: queue)
        XCTAssertEqual(receipt.addedCount, 0)
        XCTAssertEqual(receipt.duplicateCount, 1)
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testReviewDefaultsAndAlternativeSelectionAreSharedPolicy() throws {
        let candidates = try PickupSharedTextParser().candidates(from: "取件码1234或取件码5678，已到北门驿站")
        var review = PickupCandidateReview(candidates: candidates)
        XCTAssertEqual(review.selectedCount, 0)
        let first = review.items[0].id, second = review.items[1].id
        review.setSelected(true, id: first)
        XCTAssertEqual(try review.validatedSelection().map { $0.candidate.code }, ["1234"])
        review.setSelected(true, id: second)
        XCTAssertEqual(try review.validatedSelection().map { $0.candidate.code }, ["5678"])
        var forged = candidates
        for index in forged.indices { forged[index].userConfirmed = true }
        XCTAssertThrowsError(try PickupCandidateReview.validate(forged))

        let strong = ImagePickupCandidate(code: "1111", location: "北门驿站", platform: "中通", confidence: 0.95, isLabelled: true)
        let weak = ImagePickupCandidate(code: "2222", location: "南门驿站", platform: "中通", confidence: 0.4, isLabelled: true)
        let implicit = ImagePickupCandidate(code: "3333", location: "南门驿站", platform: nil, confidence: 0.95, isLabelled: false)
        let mixed = PickupCandidateReview(candidates: [strong, weak, implicit])
        XCTAssertEqual(try mixed.validatedSelection().map { $0.candidate.code }, ["1111", "2222", "3333"])
    }

    func testBatchDefaultsSelectFiveIncludingLowConfidenceAndMissingLocation() throws {
        let candidates = (1...5).map { i in
            ImagePickupCandidate(code: "5-5-123" + String(i), location: i == 5 ? nil : "北门驿站",
                                 platform: "圆通", confidence: 0.3, isLabelled: true)
        }
        var review = PickupCandidateReview(candidates: candidates)
        XCTAssertEqual(review.selectedCount, 5)
        XCTAssertEqual(try review.validatedSelection().count, 5)
        XCTAssertTrue(review.items.allSatisfy { $0.candidate.confirmationHint != nil })
        let id = review.items[2].id
        review.setSelected(false, id: id)
        XCTAssertEqual(review.selectedCount, 4)
        XCTAssertFalse(try review.validatedSelection().contains { $0.id == id })
        try review.update(id: review.items[0].id, code: "5-5-4321", location: "南门驿站")
        XCTAssertFalse(review.items.first { $0.id == id }!.selected)
    }

    func testRiskyCandidatesRemainUnselectedBesideDefaultSelectedParcels() throws {
        let normal = ImagePickupCandidate(code: "1234", location: nil, platform: nil, confidence: 0.2, isLabelled: true)
        var truncated = normal
        truncated.reviewIssue = .truncated
        truncated.userConfirmed = true // A flag alone must not bypass an unresolved risk.
        var conflict = normal
        conflict.locationRequiresConfirmation = true
        let alternatives = try PickupSharedTextParser().candidates(from: "取件码5678或829146")
        var review = PickupCandidateReview(candidates: [normal, truncated, conflict] + alternatives)
        XCTAssertEqual(review.selectedCount, 1)
        XCTAssertEqual(try review.validatedSelection().map { $0.candidate.code }, ["1234"])
        for item in review.items where item.candidate.reviewIssue == .truncated || item.candidate.locationRequiresConfirmation {
            review.setSelected(true, id: item.id)
        }
        XCTAssertEqual(review.selectedCount, 3)
        XCTAssertThrowsError(try review.validatedSelection()) // Same identity is still a duplicate.
        XCTAssertThrowsError(try PickupCandidateReview.validate([truncated]))
        XCTAssertThrowsError(try PickupCandidateReview.validate([conflict]))
        XCTAssertThrowsError(try PickupCandidateReview.validate([normal, truncated]))
    }

    func testCheckedConflictSkipsCommonLocationInAppAndShareQueue() async throws {
        let root = try workspace()
        let conflict = ImagePickupCandidate(code: "7-3-9012", location: nil, platform: "中通", confidence: 0.99,
                                            isLabelled: true, locationRequiresConfirmation: true)
        let ordinary = ImagePickupCandidate(code: "8912", location: nil, platform: nil, confidence: 0.9, isLabelled: true)
        var review = PickupCandidateReview(candidates: [conflict, ordinary], sources: [conflict.id: .sharedText])
        XCTAssertFalse(conflict.isHighConfidence)
        XCTAssertEqual(review.selectedCount, 1)
        let id = review.items[0].id
        review.setSelected(true, id: id)
        let checked = try review.validatedSelection()
        XCTAssertEqual(checked.count, 2)
        let app = PickupRepository(fileURL: root.appendingPathComponent("app.json"))
        _ = try await app.importImageCandidates(checked.map(\.candidate), defaultLocation: "常用驿站")
        let queue = PickupImageShareQueue(directory: root.appendingPathComponent("queue"))
        let receiver = PickupRepository(fileURL: root.appendingPathComponent("received.json"))
        try queue.enqueue(.init(items: checked.map(\.shareItem)))
        _ = try await receiver.receiveSharedImages(from: queue, defaultLocation: "常用驿站")
        for repository in [app, receiver] {
            let records = try await repository.records()
            XCTAssertEqual(records.count, 2)
            let record = try XCTUnwrap(records.first { $0.code == conflict.code })
            XCTAssertNil(record.location)
            XCTAssertNil(record.locationSource)
            XCTAssertEqual(records.first { $0.code == ordinary.code }?.location, "常用驿站")
        }
        let received = try await receiver.records()
        XCTAssertEqual(received.first { $0.code == conflict.code }?.source, .sharedText)
        try review.update(id: id, code: conflict.code, location: "西门驿站")
        XCTAssertNil(try review.validatedSelection().first?.shareItem.keepLocationEmpty)
    }

    func testQuickConfirmationUsesSameValidationAsEditing() throws {
        for (code, location) in [("123", ""), ("ABCDEF", ""), ("13812345678", ""), ("5678", "快递员")] {
            let item = ImagePickupCandidate(code: code, location: location.isEmpty ? nil : location, platform: nil,
                                            confidence: 0.99, isLabelled: true, reviewIssue: .truncated)
            var review = PickupCandidateReview(candidates: [item])
            let id = review.items[0].id
            review.setSelected(true, id: id)
            XCTAssertThrowsError(try review.validatedSelection())
            XCTAssertThrowsError(try review.update(id: id, code: code, location: location))
            XCTAssertEqual(review.items.first?.candidate, item)
        }
    }

    func testReviewEditsPreserveIdentitySourceAndAreAtomicOnValidationFailure() throws {
        let candidate = ImagePickupCandidate(code: "1234", location: "北门驿站", platform: "中通", confidence: 0.95, isLabelled: true)
        var review = PickupCandidateReview(candidates: [candidate], sources: [candidate.id: .sharedText])
        let original = review.items
        let id = original[0].id
        for invalid in ["", "123", "13812345678", "错误码", "12/34"] {
            XCTAssertThrowsError(try review.update(id: id, code: invalid, location: "南门便利店"))
            XCTAssertEqual(review.items, original)
        }
        XCTAssertThrowsError(try review.update(id: id, code: "5678", location: "电话13812345678"))
        XCTAssertEqual(review.items, original)
        try review.update(id: id, code: " ａｂ－１２３４ ", location: " 南门便利店 ")
        XCTAssertEqual(review.items[0].id, id)
        XCTAssertEqual(review.items[0].source, .sharedText)
        XCTAssertEqual(review.items[0].candidate.code, "AB-1234")
        XCTAssertEqual(review.items[0].candidate.location, "南门便利店")
        XCTAssertEqual(review.selectedCount, 1)
        XCTAssertEqual(original[0].candidate.code, "1234")
    }

    func testReviewDuplicateEditRejectedButSameCodeDifferentLocationRemains() throws {
        let first = ImagePickupCandidate(code: "1234", location: "北门驿站", platform: "中通", confidence: 0.95, isLabelled: true)
        let second = ImagePickupCandidate(code: "1234", location: "南门驿站", platform: "中通", confidence: 0.95, isLabelled: true)
        var review = PickupCandidateReview(candidates: [first, second])
        XCTAssertEqual(try review.validatedSelection().count, 2)
        let before = review.items
        XCTAssertThrowsError(try review.update(id: review.items[1].id, code: "1234", location: "北门驿站"))
        XCTAssertEqual(review.items, before)
    }

    func testReviewedTextEditSavesMinimumFieldsAndOriginalSourceThroughQueue() async throws {
        let root = try workspace()
        let input = "【菜鸟】取件码1234或5678，已到北门驿站，电话13812345678"
        let candidates = try PickupSharedTextParser().candidates(from: input)
        let sources = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, PickupSource.sharedText) })
        var review = PickupCandidateReview(candidates: candidates, sources: sources)
        let id = review.items[1].id
        try review.update(id: id, code: "7890", location: "南门便利店")
        let selected = try review.validatedSelection()
        let queue = PickupImageShareQueue(directory: root.appendingPathComponent("queue"))
        try queue.enqueue(.init(items: selected.map {
            .init(code: $0.candidate.code, location: $0.candidate.location,
                  platform: $0.candidate.platform, source: $0.source)
        }))
        let data = try Data(contentsOf: XCTUnwrap(queue.pendingFiles().first))
        let payload = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(payload.contains("13812345678"))
        XCTAssertFalse(payload.contains("alternativeGroup"))
        XCTAssertFalse(payload.contains("reviewIssue"))
        let repository = PickupRepository(fileURL: root.appendingPathComponent("records.json"))
        let receipt = try await repository.receiveSharedImages(from: queue)
        XCTAssertEqual(receipt.addedCount, 1)
        let records = try await repository.records()
        XCTAssertEqual(records.first?.code, "7890")
        XCTAssertEqual(records.first?.location, "南门便利店")
        XCTAssertEqual(records.first?.source, .sharedText)
    }

    private func workspace() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    private func batch(id: UUID = UUID(), code: String = "3-2-4012", location: String? = "北门驿站") -> PickupImageShareBatch {
        PickupImageShareBatch(id: id, items: [.init(code: code, location: location, platform: "菜鸟")])
    }

    func testQueueContainsOnlySelectedMinimumFields() throws {
        let root = try workspace()
        let queue = PickupImageShareQueue(directory: root.appendingPathComponent("queue"))
        let expected = batch()
        try queue.enqueue(expected)
        let file = try XCTUnwrap(queue.pendingFiles().first)
        XCTAssertEqual(try queue.read(file), expected)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["version", "id", "items"])
        let items = try XCTUnwrap(json["items"] as? [[String: Any]])
        XCTAssertEqual(Set(items[0].keys), ["code", "location", "platform"])
    }

    func testInvalidAndEmptyBatchesCannotEnterQueue() throws {
        let queue = PickupImageShareQueue(directory: try workspace().appendingPathComponent("queue"))
        XCTAssertThrowsError(try queue.enqueue(.init(items: [])))
        XCTAssertThrowsError(try queue.enqueue(batch(code: "13812345678")))
        XCTAssertThrowsError(try queue.enqueue(batch(location: "联系电话13812345678")))
        XCTAssertThrowsError(try queue.enqueue(batch(location: "北门\n取件码 9999")))
        let item = batch().items[0]
        XCTAssertThrowsError(try queue.enqueue(.init(items: [item, item])))
        XCTAssertEqual(try queue.pendingFiles().count, 0)
    }

    func testReceiveSavesSourceFieldsAndAcknowledgesAfterCommit() async throws {
        let root = try workspace()
        let queue = PickupImageShareQueue(directory: root.appendingPathComponent("queue"))
        let repository = PickupRepository(fileURL: root.appendingPathComponent("pickups.json"))
        let expected = batch(location: "一号柜")
        try queue.enqueue(expected)
        let receipt = try await repository.receiveSharedImages(from: queue)
        XCTAssertEqual(receipt.addedCount, 1)
        XCTAssertEqual(receipt.failedBatchCount, 0)
        XCTAssertTrue(try queue.pendingFiles().isEmpty)
        let records = try await repository.records()
        let record = try XCTUnwrap(records.first)
        XCTAssertEqual(record.location, "一号柜")
        XCTAssertEqual(record.locationSource, .recognized)
        XCTAssertEqual(record.source, .imageRecognition)
        XCTAssertEqual(record.importBatchID, expected.id)
        let reopened = PickupRepository(fileURL: root.appendingPathComponent("pickups.json"))
        let persisted = try await reopened.records()
        XCTAssertEqual(persisted.count, 1)
        XCTAssertEqual(persisted.first?.code, expected.items.first?.code)
    }

    func testRetryAfterCompletionDoesNotRestoreConsumedPackage() async throws {
        let root = try workspace()
        let queue = PickupImageShareQueue(directory: root.appendingPathComponent("queue"))
        let repository = PickupRepository(fileURL: root.appendingPathComponent("pickups.json"))
        let package = batch()
        try queue.enqueue(package)
        _ = try await repository.receiveSharedImages(from: queue)
        let records = try await repository.records()
        _ = try await repository.complete(id: XCTUnwrap(records.first).id)
        // Models a crash after database commit and before queue acknowledgement.
        try queue.enqueue(package)
        let retried = try await repository.receiveSharedImages(from: queue)
        XCTAssertEqual(retried.addedCount, 0)
        XCTAssertEqual(retried.duplicateCount, 1)
        let after = try await repository.records()
        XCTAssertEqual(after.count, 1)
        XCTAssertTrue(try XCTUnwrap(after.first).isCompleted)
    }

    func testFuturePackageMayReuseCompletedCodeAndDefaultLocation() async throws {
        let root = try workspace()
        let queue = PickupImageShareQueue(directory: root.appendingPathComponent("queue"))
        let repository = PickupRepository(fileURL: root.appendingPathComponent("pickups.json"))
        try queue.enqueue(batch())
        _ = try await repository.receiveSharedImages(from: queue)
        let first = try await repository.records()
        _ = try await repository.complete(id: XCTUnwrap(first.first).id)
        try queue.enqueue(batch(location: nil))
        let next = try await repository.receiveSharedImages(from: queue, defaultLocation: "南门驿站")
        XCTAssertEqual(next.addedCount, 1)
        let records = try await repository.records()
        let pending = try XCTUnwrap(records.first { !$0.isCompleted })
        XCTAssertEqual(pending.location, "南门驿站")
        XCTAssertEqual(pending.locationSource, .commonDefault)
    }

    func testBrokenPackageRetainedWhileValidPackageContinues() async throws {
        let root = try workspace()
        let queue = PickupImageShareQueue(directory: root.appendingPathComponent("queue"))
        try queue.enqueue(batch())
        let corrupt = queue.directory.appendingPathComponent("bad.json")
        try Data("invalid json".utf8).write(to: corrupt)
        let repository = PickupRepository(fileURL: root.appendingPathComponent("pickups.json"))
        let receipt = try await repository.receiveSharedImages(from: queue)
        XCTAssertEqual(receipt.addedCount, 1)
        XCTAssertEqual(receipt.failedBatchCount, 1)
        XCTAssertEqual(try queue.pendingFiles().map { $0.resolvingSymlinksInPath() }, [corrupt.resolvingSymlinksInPath()])
    }

    func testDatabaseFailureDoesNotAcknowledgeOrOverwriteOldData() async throws {
        let root = try workspace()
        let file = root.appendingPathComponent("pickups.json")
        let original = Data("broken existing records".utf8)
        try original.write(to: file)
        let queue = PickupImageShareQueue(directory: root.appendingPathComponent("queue"))
        try queue.enqueue(batch())
        let repository = PickupRepository(fileURL: file)
        let receipt = try await repository.receiveSharedImages(from: queue)
        XCTAssertEqual(receipt.addedCount, 0)
        XCTAssertEqual(receipt.failedBatchCount, 1)
        XCTAssertEqual(try queue.pendingFiles().count, 1)
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testSameCodeWithNewContextIsNotDiscarded() async throws {
        let root = try workspace()
        let repository = PickupRepository(fileURL: root.appendingPathComponent("pickups.json"))
        _ = try await repository.importText("取件码 3-2-4012", source: .smsAutomation)
        let queue = PickupImageShareQueue(directory: root.appendingPathComponent("queue"))
        try queue.enqueue(batch())
        let receipt = try await repository.receiveSharedImages(from: queue)
        XCTAssertEqual(receipt.addedCount, 1)
        XCTAssertEqual(receipt.duplicateCount, 0)
        let records = try await repository.records()
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records.first?.source, .smsAutomation)
    }
}

// Synthetic OCR rows only. No customer screenshots or OCR transcripts are fixtures.
final class PickupScreenshotTests: XCTestCase {
    private let live = HybridPickupRecognizer()
    private let missing = HybridPickupRecognizer(load: { _ in throw EmbeddedPickupModel.Failure.asset })
    private let failing = HybridPickupRecognizer(load: { _ in { _ in throw EmbeddedPickupModel.Failure.numerical } })

    private func rows(_ text: String) -> [RecognizedTextLine] {
        text.components(separatedBy: .newlines).enumerated().map { i, row in
            RecognizedTextLine(text: row, confidence: 0.95, minX: 0.04, midY: 0.96 - Double(i) * 0.036,
                               width: 0.60, height: 0.021)
        }
    }

    func testLogisticsPanelPreselectsForReviewWithoutAutomaticImport() async throws {
        var lines = rows("物流服务\n已签收\n东海\n西城\n南城\n北城\n取件码 479215\n丰巢快递柜｜星湖小区北门2号柜\n圆通快递\n快递员\n订单编号 0721\n收货地址 云山苑南门3柜\n联系电话 037221\n2026-01-22 12:40:53")
        lines.insert(.init(text: "复制", confidence: 1, minX: 0.84, midY: lines[6].midY, width: 0.1, height: 0.02), at: 7)
        for engine in [live, missing, failing] {
            let items = try await engine.imageCandidates(lines)
            XCTAssertEqual(items.map(\.code), ["479215"])
            let item = try XCTUnwrap(items.first)
            XCTAssertEqual(item.location, "星湖小区北门2号柜")
            XCTAssertEqual(item.platform, "圆通")
            XCTAssertEqual(item.details?.service, "丰巢")
            XCTAssertEqual(item.reviewIssue, .deliveryStatus)
            XCTAssertFalse(item.isHighConfidence)
            XCTAssertFalse(item.sanitizedImportText.contains("云山苑"))
            let review = PickupCandidateReview(candidates: items)
            XCTAssertEqual(review.selectedCount, 1)
            XCTAssertTrue(item.requiresReview)
            XCTAssertThrowsError(try PickupCandidateReview.validate(items))
            XCTAssertEqual(try review.validatedSelection().map(\.candidate.code), ["479215"])
            XCTAssertFalse(review.items[0].candidate.userConfirmed)
        }
    }

    func testTwoLogisticsImagesDefaultToBothAndSaveOnlyCheckedItems() async throws {
        let first = try await live.imageCandidates(stationRows(header: "申通快递000000987654321复制"))
        let second = try await live.imageCandidates(rows("物流详情\n取件码 479215\n丰巢快递柜｜星湖小区北门2号柜\n圆通快递"))
        let candidates = ImagePickupBatchMerger().merge([first, second])
        XCTAssertEqual(candidates.map(\.code), ["7-2-4861", "479215"])
        XCTAssertTrue(candidates.allSatisfy { $0.reviewIssue == .deliveryStatus && !$0.isHighConfidence })
        var review = PickupCandidateReview(candidates: candidates)
        XCTAssertEqual(review.selectedCount, 2)
        XCTAssertEqual(try review.validatedSelection().count, 2)
        let firstID = try XCTUnwrap(review.items.first?.id)
        review.setSelected(false, id: firstID)
        let checked = try review.validatedSelection().map(\.candidate)
        XCTAssertEqual(checked.map(\.code), ["479215"])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = PickupRepository(fileURL: root.appendingPathComponent("records.json"))
        let result = try await repository.importImageCandidates(checked)
        XCTAssertEqual(result.addedRecords.map(\.code), ["479215"])
    }

    func testSplitLabelAndServiceCellsAndSameCodeAtTwoLockers() throws {
        var lines = rows("取件码\n欢猫智柜快递柜\n中通快递\n取件码 548706\n菜鸟驿站 | 云水苑西门店\n韵达快递")
        lines.insert(.init(text: "｜ 云水苑东门3柜", confidence: 0.95, minX: 0.44, midY: lines[1].midY, width: 0.5, height: 0.02), at: 2)
        lines.insert(.init(text: "５４８７０６", confidence: 0.95, minX: 0.25, midY: lines[0].midY, width: 0.25, height: 0.02), at: 1)
        let result = try live.recognize(lines: lines)
        XCTAssertEqual(result.candidates.map(\.code), ["548706", "548706"])
        XCTAssertEqual(result.candidates.map(\.location), ["云水苑东门3柜", "云水苑西门店"])
        XCTAssertEqual(result.candidates.map(\.platform), ["中通", "韵达"])
        XCTAssertEqual(result.candidates.map(\.details?.service), ["欢猫智柜", "菜鸟"])
        XCTAssertEqual(ImagePickupBatchMerger().merge([result.candidates, result.candidates]).count, 2)
    }

    func testNonPickupScreensAndHistoricalNumbersHaveNoCandidatesEvenForReview() throws {
        for text in [
            "核对取件信息\n核对无误可直接勾选，需要修改时再点“更正”。\n取件码 3291\n更正",
            "12:34\n阅读清单 第0368话\n手机 256G\nVision 8512\n7-01-2345\n2025-02-01 12:59",
            "核对取件码\n核对取件信息\n默认选中\n3157\n取件码可能被截断，请更正后保存\n更正\n8345",
            "物流详情\n快递已送达\n门卫室\n物流电话\n654321\n订单编号\n392457\n收货地址\n商品 6162",
            "已签收\n订单编号 0721\n收货地址 云山苑北门3柜\n圆通快递\n运单尾号 3965\n客服 017321",
            "我的订单\n查看取件码\n复制\n2362\n社区论坛\n设备 6583",
            "中通快递 1592\n手机型号\n原文\n7789\n中通客服电话 9501",
            "已签收\n取件码 578216\n复制\n丰巢快递柜 | 云水苑东门3柜",
            "取件码 365092\n复制\n欢猫智柜快递柜｜示例花园南区3柜\n韵达快递\n已取件",
            "取件码 365092\n复制\n丰巢快递柜｜示例花园南区3柜\n已失效"
        ] {
            for engine in [live, missing, failing] {
                XCTAssertTrue(try engine.recognize(lines: rows(text)).candidates.isEmpty, text)
            }
        }
    }

    func testListAndLabelledRowsDoNotCollectContactNumbers() throws {
        let list = rows("待取件 2\n圆通 2137 甲门便民店\n申通 3217 乙门商店\n物流电话 668877\n137923")
        XCTAssertEqual(try live.recognize(lines: list).candidates.map(\.code), ["2137", "3217"])
        let card = rows("待取件 1\n联系方式\n456789\n取件码 512374\n取件地点：云杉驿站\n订单编号\n483269")
        XCTAssertEqual(try live.recognize(lines: card).candidates.map(\.code), ["512374"])
        let caption = rows("07-3-0728\n点击复制取件码\n取件点 如意里南门超市\n韵达 运单尾号 7516")
        XCTAssertEqual(try live.recognize(lines: caption).candidates.map(\.code), ["07-3-0728"])
    }

    func testPanelCannotSupplyAMissingModelCodeOrTruncateInput() throws {
        let empty = HybridPickupRecognizer(load: { _ in { _ in .init(entities: [], parcels: []) } })
        let text = "取件码 479215\n复制\n丰巢快递柜｜星湖小区北门2号柜"
        let result = try empty.recognize(lines: rows(text))
        XCTAssertTrue(result.candidates.isEmpty)
        XCTAssertFalse(result.fallback)
        XCTAssertThrowsError(try live.recognize(lines: rows(text + "\n" + String(repeating: "长", count: 513)))) {
            XCTAssertEqual($0 as? PickupImportError, .modelLength)
        }
    }

    // Synthetic station detail page. The map and collapsed event describe the same parcel.
    private func stationRows(header: String, logo: String? = nil, preview: String = "山茶苑南门店",
                             extra: String = "", service: String = "兔喜快递超市") -> [RecognizedTextLine] {
        func row(_ value: String, _ y: Double, x: Double = 0.14) -> RecognizedTextLine {
            .init(text: value, confidence: 0.95, minX: x, midY: y, width: 0.55, height: 0.022)
        }
        var result = [row("距离收货地260米", 0.92), row("已放至代收点", 0.88), row("导航", 0.88, x: 0.65)]
        if let logo { result.append(row(logo, 0.72, x: 0.04)) }
        result += [row(header, 0.72), row("物流电话", 0.72, x: 0.8), row("待取件 昨天 14:17", 0.68),
                   row("山茶苑南门店", 0.64), row("山茶苑7号楼3单元201", 0.61),
                   row("取件码：7-2-4861｜复制", 0.56), row("联系驿站", 0.52, x: 0.70),
                   row(preview + "7号楼…展开" + extra, 0.385),
                   row("【驿站】您的包裹已存放至【" + service + "】，取件地址【", 0.40),
                   row("查看更多物流信息", 0.35), row("收 北区另一幢楼2单元902", 0.21), row("号码保护中", 0.18)]
        return result
    }

    func testStationTimelineDoesNotCountTheMapAndRepeatedAddressAsMissingParcels() throws {
        let lines = stationRows(header: "申通快递000000987654321复制")
        for engine in [live, missing, failing] {
            let result = try engine.recognize(lines: lines)
            XCTAssertEqual(result.unresolved, 0)
            XCTAssertEqual(result.candidates.map(\.code), ["7-2-4861"])
            let item = try XCTUnwrap(result.candidates.first)
            XCTAssertEqual(item.location, "山茶苑南门店")
            XCTAssertEqual(item.platform, "申通")
            XCTAssertEqual(item.details?.service, "兔喜")
            XCTAssertTrue(item.shouldSelectByDefault)
            XCTAssertEqual(result.status, .review)
            XCTAssertFalse(item.sanitizedImportText.contains("987654321"))
        }
    }

    func testStationHeaderRequiresIndependentEvidenceForNoisyText() throws {
        let noisy = "甲通快递 000000987654321复制"
        let item = try XCTUnwrap(live.recognize(lines: stationRows(
            header: noisy, logo: "Sto", service: "免喜快递超市")).candidates.first)
        XCTAssertEqual(item.platform, "申通")
        XCTAssertNil(item.details?.service)
        for lines in [stationRows(header: noisy), stationRows(header: "甲通快递", logo: "STO"),
                      stationRows(header: "快递超市", logo: "STO")] {
            XCTAssertNil(try live.recognize(lines: lines).candidates.first?.details?.carrier)
        }
    }

    func testSeparateStationOrMissingCodeMustNotBeAbsorbedByTheFirstCard() throws {
        let header = "中通快递 000000987654321"
        for lines in [stationRows(header: header, preview: "山茶苑北门店"),
                      stationRows(header: header, extra: "另有取件码****")] {
            let result = try live.recognize(lines: lines)
            XCTAssertEqual(result.candidates.map(\.code), ["7-2-4861"])
            XCTAssertEqual(result.candidates.first?.location, "山茶苑南门店")
            XCTAssertGreaterThan(result.unresolved, 0)
            XCTAssertNil(result.candidates.first?.details?.service)
        }
    }
}
