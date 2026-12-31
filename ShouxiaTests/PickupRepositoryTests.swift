import XCTest
@testable import Shouxia

final class PickupRepositoryTests: XCTestCase {
    func testNotificationShortcutTextUsesAutomaticRecognitionAndDeduplication() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = PickupRepository(fileURL: root.appendingPathComponent("records.json"))
        let input = "京东物流\n包裹待取\n您的快件已到北门驿站，取件码 3-2-4012"
        let first = try await repository.importText(input, source: .smsAutomation)
        XCTAssertEqual(first.addedRecords.map(\.code), ["3-2-4012"])
        let repeated = try await repository.importText(input, source: .smsAutomation)
        XCTAssertTrue(repeated.addedRecords.isEmpty)
        do {
            _ = try await repository.importText("京东\n\n包裹已发货，请关注物流进度", source: .smsAutomation)
            XCTFail("No pickup code in shipping update")
        } catch let error as PickupImportError { XCTAssertEqual(error, .missingCode) }
        let records = try await repository.records()
        XCTAssertEqual(records.count, 1)
    }

    func testAutomationMatchesDifferentWordingButKeepsSameCodeAtAnotherLocation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = PickupRepository(fileURL: root.appendingPathComponent("records.json"))
        let first = try await repository.importText(
            "丰巢 待取件\n柜机 1号柜\n取件码 829146", source: .smsAutomation
        )
        let record = try XCTUnwrap(first.addedRecords.first)
        XCTAssertEqual(record.location, "1号柜")
        let repeated = try await repository.importText(
            "【丰巢】\n柜机 1号柜\n取件码 829146，请及时领取。", source: .smsAutomation
        )
        XCTAssertEqual(repeated, .duplicate(record))
        let another = try await repository.importText(
            "丰巢 待取件\n柜机 2号柜\n取件码 829146", source: .smsAutomation
        )
        XCTAssertEqual(another.addedRecords.first?.location, "2号柜")
        XCTAssertEqual(another.addedRecords.first?.code, record.code)
    }

    func testAutomationDoesNotMergeSameCodeWhenOneLocationIsMissing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = PickupRepository(fileURL: root.appendingPathComponent("records.json"))
        let first = try await repository.importText(
            "【丰巢】取件码829146，请及时领取。", source: .smsAutomation
        )
        let sms = try XCTUnwrap(first.addedRecords.first)
        XCTAssertNil(sms.location)
        let second = try await repository.importText(
            "丰巢 待取件\n柜机 1号柜\n取件码 829146", source: .smsAutomation
        )
        let notification = try XCTUnwrap(second.addedRecords.first)
        XCTAssertEqual(notification.code, sms.code)
        XCTAssertEqual(notification.platform, sms.platform)
        XCTAssertEqual(notification.location, "1号柜")
    }

    func testLocationConflictDoesNotBecomeAnAutomaticCommonDefault() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = PickupRepository(fileURL: root.appendingPathComponent("records.json"))
        let result = try await repository.importText("已到北门驿站，已到南门便利店，取件码1234", source: .smsAutomation,
                                                     defaultLocation: "常用驿站")
        XCTAssertNil(result.addedRecords.first?.location)
        XCTAssertNil(result.addedRecords.first?.locationSource)
    }

    func testSMSAutomationDoesNotTreatBareLoginDigitsAsPickupCode() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = PickupRepository(fileURL: root.appendingPathComponent("records.json"))
        do {
            _ = try await repository.importText("829146", source: .smsAutomation)
            XCTFail("Automatic SMS requires pickup context")
        } catch let error as PickupImportError { XCTAssertEqual(error, .missingCode) }
        let records = try await repository.records()
        XCTAssertTrue(records.isEmpty)
    }

    func testPickupLocationMatchingTrimsWhitespaceAndRejectsMissingLocation() {
        let first = makeRecord(location: " 北门驿站 ")
        let sameLocation = makeRecord(location: "北门驿站")
        let otherLocation = makeRecord(location: "南门驿站")
        let missingLocation = makeRecord(location: nil)

        XCTAssertTrue(first.sharesPickupLocation(with: sameLocation))
        XCTAssertFalse(first.sharesPickupLocation(with: otherLocation))
        XCTAssertFalse(first.sharesPickupLocation(with: missingLocation))
        XCTAssertFalse(missingLocation.sharesPickupLocation(with: missingLocation))
    }

    func testPickupGroupUsesImportBatchWhenLocationIsMissing() {
        let batchID = UUID()
        let first = makeRecord(location: nil, importBatchID: batchID)
        let sameBatch = makeRecord(location: "北门驿站", importBatchID: batchID)
        let otherBatch = makeRecord(location: nil, importBatchID: UUID())

        XCTAssertTrue(first.sharesPickupGroup(with: sameBatch))
        XCTAssertFalse(first.sharesPickupGroup(with: otherBatch))
        XCTAssertEqual(first.locationDisplayName, "同批导入 · 地点待确认")
    }

    func testPickupGroupDescriptionUsesOnlyFactsSharedAcrossTheGroup() {
        let batchID = UUID()
        let north = makeRecord(location: " 北门A柜 ", importBatchID: batchID, locationSource: .recognized)
        let south = makeRecord(location: "南门驿站", importBatchID: batchID, locationSource: .recognized)
        let anotherNorth = makeRecord(location: "北门a柜", importBatchID: UUID(), locationSource: .userEdited)

        XCTAssertEqual(PickupRecord.groupDescription(for: [north]), "把取件码给工作人员看")
        XCTAssertEqual(PickupRecord.groupDescription(for: [north, south]), "同批导入有 2 个包裹")
        XCTAssertEqual(PickupRecord.groupDescription(for: [north, anotherNorth]), "同一地点有 2 个包裹")
        XCTAssertEqual(PickupRecord.groupDescription(for: [north, south, anotherNorth]), "这一组有 3 个包裹")
    }

    func testPickupGroupDescriptionDoesNotPresentUnconfirmedLocationsAsShared() {
        let recognized = makeRecord(location: "北门驿站", locationSource: .recognized)
        let fallback = makeRecord(location: "北门驿站", locationSource: .commonDefault)
        let legacy = makeRecord(location: "北门驿站")
        let unknown = makeRecord(location: nil)

        XCTAssertEqual(PickupRecord.groupDescription(for: [recognized, fallback]), "这一组有 2 个包裹")
        XCTAssertEqual(PickupRecord.groupDescription(for: [legacy, recognized]), "这一组有 2 个包裹")
        XCTAssertEqual(PickupRecord.groupDescription(for: [unknown, recognized]), "这一组有 2 个包裹")
    }

    func testLegacyRecordWithoutBatchAndLocationSourceStillDecodes() throws {
        let record = makeRecord(location: "北门驿站")
        let encoded = try JSONEncoder().encode(record)
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        object.removeValue(forKey: "importBatchID")
        object.removeValue(forKey: "locationSource")
        object.removeValue(forKey: "handedOffAt")

        let legacyData = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(PickupRecord.self, from: legacyData)

        XCTAssertNil(decoded.importBatchID)
        XCTAssertNil(decoded.locationSource)
        XCTAssertNil(decoded.handedOffAt)
        XCTAssertEqual(decoded.location, "北门驿站")
    }

    func testLegacyNotificationAutomationSourceMigratesToSMSAutomation() throws {
        let legacy = Data(#""notificationAutomation""#.utf8)
        let source = try JSONDecoder().decode(PickupSource.self, from: legacy)
        XCTAssertEqual(source, .smsAutomation)

        let encoded = try JSONEncoder().encode(source)
        XCTAssertEqual(String(decoding: encoded, as: UTF8.self), #""smsAutomation""#)
    }

    func testImageRecognitionSourceRoundTrips() throws {
        let encoded = try JSONEncoder().encode(PickupSource.imageRecognition)
        let decoded = try JSONDecoder().decode(PickupSource.self, from: encoded)

        XCTAssertEqual(decoded, .imageRecognition)
        XCTAssertEqual(decoded.displayName, "图片识别")
    }

    func testHandoffSourceRoundTrips() throws {
        let encoded = try JSONEncoder().encode(PickupSource.handoff)
        let decoded = try JSONDecoder().decode(PickupSource.self, from: encoded)

        XCTAssertEqual(decoded, .handoff)
        XCTAssertEqual(decoded.displayName, "他人托取")
    }

    func testHandoffPackageContainsOnlyMinimumPickupFieldsAndDecodes() throws {
        let record = makeRecord(location: "北门驿站")
        let package = PickupHandoffPackage(records: [record], now: Date(timeIntervalSince1970: 1_700_000_000))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("test.shouxia")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(package).write(to: url)

        let decoded = try PickupHandoffPackage.decode(contentsOf: url)

        XCTAssertEqual(decoded, package)
        XCTAssertEqual(decoded.items.first?.code, record.code)
        XCTAssertEqual(decoded.items.first?.location, record.location)
        let payload = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(payload.contains(record.rawText))
        XCTAssertFalse(payload.contains("rawText"))
        XCTAssertFalse(payload.contains("fingerprint"))
    }

    func testHandoffImportAddsItemsAndDeduplicatesSamePackage() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = PickupRepository(fileURL: directory.appendingPathComponent("pickups.json"))
        let records = [
            makeRecord(code: "3-2-4012", location: "北门驿站"),
            makeRecord(code: "829146", location: "1号柜"),
        ]
        let package = PickupHandoffPackage(records: records)

        let first = try await repository.importHandoffPackage(package)
        let second = try await repository.importHandoffPackage(package)
        let imported = try await repository.records()

        XCTAssertEqual(first, PickupHandoffImportSummary(addedCount: 2, duplicateCount: 0))
        XCTAssertEqual(second, PickupHandoffImportSummary(addedCount: 0, duplicateCount: 2))
        XCTAssertEqual(imported.map(\.source), [.handoff, .handoff])
        XCTAssertEqual(Set(imported.map(\.code)), Set(["3-2-4012", "829146"]))
    }

    func testImportDeduplicatesAndSupportsCompletionUndo() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fileURL = directory.appendingPathComponent("pickups.json")
        let repository = PickupRepository(fileURL: fileURL)
        let text = "【丰巢】快件已存入1号柜，取件码829146，请及时领取。"

        let first = try await repository.importText(text, source: .paste)
        let second = try await repository.importText(text, source: .smsAutomation)

        guard case let .added(record) = first else {
            return XCTFail("First import should add a record")
        }
        guard case let .duplicate(duplicate) = second else {
            return XCTFail("Second import should be a duplicate")
        }
        XCTAssertEqual(record.id, duplicate.id)

        let completed = try await repository.complete(id: record.id)
        XCTAssertNotNil(completed?.completedAt)

        let restored = try await repository.undoCompletion(id: record.id)
        XCTAssertNil(restored?.completedAt)
        XCTAssertNil(restored?.archivedAt)
    }

    func testMissingContextDoesNotDiscardAnotherObservation() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = PickupRepository(fileURL: directory.appendingPathComponent("pickups.json"))

        let first = try await repository.importText(
            "【丰巢】快件已存入1号柜，取件码829146，请及时领取。",
            source: .paste
        )
        let second = try await repository.importText("829146", source: .paste)

        guard case .added = first, case .added = second else {
            return XCTFail("Missing context must not silently discard an observation")
        }
        let activeRecords = try await repository.records()
        XCTAssertEqual(activeRecords.count, 2)
    }

    func testCompletedPickupCodeCanBeReusedByANewNotification() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = PickupRepository(fileURL: directory.appendingPathComponent("pickups.json"))

        let first = try await repository.importText(
            "【丰巢】取件码829146，请及时领取。",
            source: .paste
        )
        guard case let .added(record) = first else {
            return XCTFail("First import should add a record")
        }
        _ = try await repository.complete(id: record.id)

        let reused = try await repository.importText(
            "【菜鸟】新的包裹已到，取件码829146。",
            source: .paste
        )
        guard case .added = reused else {
            return XCTFail("A completed short code must remain reusable for a future package")
        }
        let reusedRecords = try await repository.records()
        XCTAssertEqual(reusedRecords.count, 2)
    }

    func testHandoffCompletesSenderFlowAndUndoRestoresPendingState() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = PickupRepository(fileURL: directory.appendingPathComponent("pickups.json"))
        let result = try await repository.importText(
            "【丰巢】快件已存入1号柜，取件码829146，请及时领取。",
            source: .paste
        )
        guard case let .added(record) = result else {
            return XCTFail("Import should add a record")
        }
        let handoffDate = Date(timeIntervalSince1970: 1_700_000_000)

        let handedOff = try await repository.handOff(ids: [record.id], at: handoffDate)

        XCTAssertEqual(handedOff.count, 1)
        XCTAssertEqual(handedOff.first?.handedOffAt, handoffDate)
        XCTAssertEqual(handedOff.first?.completedAt, handoffDate)
        let persistedAfterHandoff = try await repository.records()
        XCTAssertTrue(persistedAfterHandoff.first?.isHandedOff == true)

        let restored = try await repository.undoCompletion(id: record.id)
        XCTAssertNil(restored?.handedOffAt)
        XCTAssertNil(restored?.completedAt)
        XCTAssertNil(restored?.archivedAt)
    }

    func testHandoffIsAtomicWhenAnyRecordIsNotPending() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = PickupRepository(fileURL: directory.appendingPathComponent("pickups.json"))
        let first = try await repository.importText("取件码 123456", source: .paste)
        let second = try await repository.importText("取件码 654321", source: .paste)
        guard case let .added(firstRecord) = first,
              case let .added(secondRecord) = second else {
            return XCTFail("Both imports should add records")
        }
        _ = try await repository.complete(id: secondRecord.id)

        let handedOff = try await repository.handOff(ids: [firstRecord.id, secondRecord.id])
        let persisted = try await repository.records()

        XCTAssertTrue(handedOff.isEmpty)
        XCTAssertNil(persisted.first(where: { $0.id == firstRecord.id })?.completedAt)
        XCTAssertNil(persisted.first(where: { $0.id == firstRecord.id })?.handedOffAt)
    }

    func testImportAppliesCommonLocationOnlyWhenLocationIsMissing() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = PickupRepository(fileURL: directory.appendingPathComponent("pickups.json"))
        let batchID = UUID()

        let fallbackResult = try await repository.importText(
            "包裹已到，请使用领取码 P668899 完成取件。",
            source: .imageRecognition,
            importBatchID: batchID,
            defaultLocation: " 小区北门驿站 "
        )
        let recognizedResult = try await repository.importText(
            "包裹已到南门快递柜，取件码 829146。",
            source: .paste,
            defaultLocation: "小区北门驿站"
        )

        guard case let .added(fallback) = fallbackResult,
              case let .added(recognized) = recognizedResult else {
            return XCTFail("Both imports should add records")
        }
        XCTAssertEqual(fallback.location, "小区北门驿站")
        XCTAssertEqual(fallback.locationSource, .commonDefault)
        XCTAssertEqual(fallback.importBatchID, batchID)
        XCTAssertEqual(recognized.location, "南门快递柜")
        XCTAssertEqual(recognized.locationSource, .recognized)
    }

    func testUpdateNormalizesAndPersistsPickupCodeAndLocation() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = PickupRepository(fileURL: directory.appendingPathComponent("pickups.json"))
        let result = try await repository.importText(
            "【丰巢】快件已存入1号柜，取件码829146，请及时领取。",
            source: .paste
        )
        guard case let .added(record) = result else {
            return XCTFail("Import should add a record")
        }

        let updated = try await repository.update(
            id: record.id,
            code: " ab-123 ",
            location: " 北门驿站 "
        )
        let persisted = try await repository.records().first

        XCTAssertEqual(updated?.code, "AB-123")
        XCTAssertEqual(updated?.location, "北门驿站")
        XCTAssertEqual(updated?.locationSource, .userEdited)
        XCTAssertEqual(persisted?.code, "AB-123")
        XCTAssertEqual(persisted?.location, "北门驿站")

        let cleared = try await repository.update(
            id: record.id,
            code: "AB-123",
            location: "   "
        )
        XCTAssertNil(cleared?.location)
        XCTAssertNil(cleared?.locationSource)
    }

    func testUpdateRejectsInvalidPickupCode() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = PickupRepository(fileURL: directory.appendingPathComponent("pickups.json"))
        let result = try await repository.importText(
            "【丰巢】快件已存入1号柜，取件码829146，请及时领取。",
            source: .paste
        )
        guard case let .added(record) = result else {
            return XCTFail("Import should add a record")
        }

        do {
            _ = try await repository.update(id: record.id, code: "错误 码", location: nil)
            XCTFail("Invalid code should be rejected")
        } catch let error as PickupRecordEditError {
            XCTAssertEqual(error, .invalidCode)
        }
    }

    func testArchiveRestoreAndPermanentDeleteLifecycle() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = PickupRepository(fileURL: directory.appendingPathComponent("pickups.json"))
        let result = try await repository.importText(
            "【菜鸟】凭取件码 3-2-4012 到北门菜鸟驿站领取。",
            source: .paste
        )
        guard case let .added(record) = result else {
            return XCTFail("Import should add a record")
        }

        _ = try await repository.complete(id: record.id)
        let archived = try await repository.archive(id: record.id)
        XCTAssertNotNil(archived?.completedAt)
        XCTAssertNotNil(archived?.archivedAt)

        let restored = try await repository.restoreFromArchive(id: record.id)
        XCTAssertNotNil(restored?.completedAt)
        XCTAssertNil(restored?.archivedAt)

        _ = try await repository.archive(id: record.id)
        let deleted = try await repository.permanentlyDelete(id: record.id)
        let remainingRecords = try await repository.records()
        XCTAssertTrue(deleted)
        XCTAssertTrue(remainingRecords.isEmpty)
    }

    func testPermanentDeleteRejectsPendingRecord() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = PickupRepository(fileURL: directory.appendingPathComponent("pickups.json"))
        let result = try await repository.importText(
            "【丰巢】快件已存入1号柜，取件码829146，请及时领取。",
            source: .paste
        )
        guard case let .added(record) = result else {
            return XCTFail("Import should add a record")
        }

        let deleted = try await repository.permanentlyDelete(id: record.id)
        let remainingRecords = try await repository.records()
        XCTAssertFalse(deleted)
        XCTAssertEqual(remainingRecords.count, 1)
    }

    func testAutomaticClipboardDoesNotRestorePermanentlyDeletedRecord() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = PickupRepository(fileURL: directory.appendingPathComponent("pickups.json"))
        let text = "【丰巢】快件已存入1号柜，取件码829146，请及时领取。"

        let first = try await repository.importAutomaticClipboardText(text)
        guard case let .added(record)? = first else {
            return XCTFail("Automatic clipboard import should add the record")
        }
        _ = try await repository.complete(id: record.id)
        _ = try await repository.archive(id: record.id)
        let deleted = try await repository.permanentlyDelete(id: record.id)
        XCTAssertTrue(deleted)

        let automaticRetry = try await repository.importAutomaticClipboardText(text)
        let remainingRecords = try await repository.records()
        XCTAssertNil(automaticRetry)
        XCTAssertTrue(remainingRecords.isEmpty)

        let manualRetry = try await repository.importText(text, source: .paste)
        guard case .added = manualRetry else {
            return XCTFail("An explicit manual paste should still be allowed")
        }
    }

    func testAutomaticClipboardSuppressionsDoNotDiscardOlderDeletions() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fileURL = directory.appendingPathComponent("pickups.json")
        let suppressionURL = directory.appendingPathComponent(
            "automatic-clipboard-suppressions.json"
        )
        let repository = PickupRepository(fileURL: fileURL)
        let firstText = "【丰巢】取件码829146，请及时领取。"
        let secondText = "【菜鸟】取件码729915，请及时领取。"

        let first = try await repository.importAutomaticClipboardText(firstText)
        guard case let .added(firstRecord)? = first else {
            return XCTFail("First automatic import should add a record")
        }
        _ = try await repository.complete(id: firstRecord.id)
        _ = try await repository.archive(id: firstRecord.id)
        let firstDeleted = try await repository.permanentlyDelete(id: firstRecord.id)
        XCTAssertTrue(firstDeleted)

        let firstFingerprint = try PickupParser()
            .parseAutomaticClipboard(firstText)
            .fingerprint
        let seededSuppressions = [firstFingerprint]
            + (0..<511).map { "placeholder-\($0)" }
        try JSONEncoder().encode(seededSuppressions).write(to: suppressionURL, options: .atomic)

        let second = try await repository.importAutomaticClipboardText(secondText)
        guard case let .added(secondRecord)? = second else {
            return XCTFail("Second automatic import should add a record")
        }
        _ = try await repository.complete(id: secondRecord.id)
        _ = try await repository.archive(id: secondRecord.id)
        let secondDeleted = try await repository.permanentlyDelete(id: secondRecord.id)
        XCTAssertTrue(secondDeleted)

        let firstRetry = try await repository.importAutomaticClipboardText(firstText)
        XCTAssertNil(firstRetry)
    }

    private var multiCodeText: String {
        "【中通快递】您有2个包裹在老六号楼（新4号楼）二单元106妈妈驿站，取货码9-4-0178、5-1-2889"
    }

    func testMultiCodeImportPersistsBothAndDeduplicatesWholeMessage() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("pickups.json")
        let repository = PickupRepository(fileURL: fileURL)
        let first = try await repository.importText(multiCodeText, source: .smsAutomation)
        XCTAssertEqual(first.addedRecords.map(\.code), ["9-4-0178", "5-1-2889"])
        XCTAssertNotNil(first.addedRecords.first?.importBatchID)
        XCTAssertEqual(Set(first.addedRecords.compactMap(\.importBatchID)).count, 1)
        XCTAssertTrue(first.addedRecords.allSatisfy { $0.source == .smsAutomation && $0.locationSource == .recognized })
        let second = try await repository.importText(multiCodeText, source: .paste)
        XCTAssertEqual(second, .batch(added: [], duplicateCount: 2))
        let reloaded = try await PickupRepository(fileURL: fileURL).records()
        XCTAssertEqual(reloaded.count, 2)
    }

    func testLegacyCompletedFirstCodeDoesNotBlockMissingSecondCode() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent("pickups.json")
        // Old releases stored the whole-message fingerprint for the first code.
        let parsed = try PickupParser().parse(multiCodeText)
        let legacy = PickupRecord(id: UUID(), rawText: "", code: parsed.code,
                                  location: nil, platform: "中通", createdAt: Date(),
                                  source: .paste, fingerprint: parsed.fingerprint,
                                  completedAt: Date(), archivedAt: nil)
        try JSONEncoder().encode([legacy]).write(to: fileURL)
        let repository = PickupRepository(fileURL: fileURL)
        let result = try await repository.importText(multiCodeText, source: .paste)
        guard case let .batch(added, duplicates, _) = result else { return XCTFail("Expected a batch") }
        XCTAssertEqual(added.map(\.code), ["5-1-2889"])
        XCTAssertEqual(duplicates, 1)
        let records = try await repository.records()
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records.first?.id, legacy.id)
        XCTAssertNotNil(records.first?.completedAt)
    }

    func testMultiCodeAutomaticClipboardHonorsIndividualDeletionSuppression() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = PickupRepository(fileURL: directory.appendingPathComponent("pickups.json"))
        let result = try await repository.importAutomaticClipboardText(multiCodeText)
        let added = try XCTUnwrap(result).addedRecords
        XCTAssertEqual(added.count, 2)
        for record in added {
            _ = try await repository.complete(id: record.id)
            _ = try await repository.archive(id: record.id)
            _ = try await repository.permanentlyDelete(id: record.id)
            _ = try await repository.importAutomaticClipboardText(multiCodeText)
            let records = try await repository.records()
            XCTAssertFalse(records.contains { $0.id == record.id || $0.code == record.code })
        }
        let retry = try await repository.importAutomaticClipboardText(multiCodeText)
        XCTAssertNil(retry)
        let explicit = try await repository.importText(multiCodeText, source: .paste)
        XCTAssertEqual(explicit.addedRecords.count, 2)
    }

    func testMultiCodeWriteFailureThrowsWithoutPartialSuccess() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let blocker = directory.appendingPathComponent("not-a-directory")
        try Data("blocker".utf8).write(to: blocker)
        let repository = PickupRepository(fileURL: blocker.appendingPathComponent("pickups.json"))
        do {
            _ = try await repository.importText(multiCodeText, source: .paste)
            XCTFail("An unwritable batch must throw")
        } catch {
            XCTAssertEqual(try Data(contentsOf: blocker), Data("blocker".utf8))
        }
    }

    @MainActor
    func testStoreReportsBatchCountsForManualAutomaticAndImageImports() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = PickupRepository(fileURL: directory.appendingPathComponent("manual.json"))
        let store = PickupStore(repository: repository)
        await store.importText("【中通】已到老六号楼（新4号楼）二单元106妈妈驿站，取货码9-4-0178", source: .paste)
        await store.importText(multiCodeText, source: .paste)
        XCTAssertEqual(store.records.count, 2)
        XCTAssertEqual(store.notice, .success("已添加 1 个取件码，1 个已存在"))
        await store.importText(multiCodeText, source: .paste)
        XCTAssertEqual(store.notice, .neutral("这些取件码已添加"))

        let automatic = PickupStore(repository: PickupRepository(fileURL: directory.appendingPathComponent("automatic.json")))
        await automatic.importClipboardAutomatically(multiCodeText)
        XCTAssertEqual(automatic.records.count, 2)
        XCTAssertEqual(automatic.notice, .success("已添加 2 个取件码"))

        let images = PickupStore(repository: PickupRepository(fileURL: directory.appendingPathComponent("images.json")))
        let candidates = try ImagePickupExtractor().candidates(from: [
            RecognizedTextLine(text: multiCodeText, confidence: 0.95, minX: 0, midY: 0)
        ])
        await images.importImageCandidates(candidates)
        XCTAssertEqual(Set(images.records.map(\.code)), Set(["9-4-0178", "5-1-2889"]))
        XCTAssertEqual(images.notice, .success("已添加 2 个取件码"))
    }

    @MainActor
    func testStoreReportsBatchWriteFailureAsError() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let blocker = directory.appendingPathComponent("not-a-directory")
        try Data("blocker".utf8).write(to: blocker)
        let store = PickupStore(repository: PickupRepository(fileURL: blocker.appendingPathComponent("pickups.json")))
        await store.importText(multiCodeText, source: .paste)
        XCTAssertEqual(store.notice, .error("添加失败，请重试"))
        XCTAssertTrue(store.records.isEmpty)
    }

    private func makeRecord(
        code: String = "123456",
        location: String?,
        importBatchID: UUID? = nil,
        locationSource: PickupLocationSource? = nil
    ) -> PickupRecord {
        PickupRecord(
            id: UUID(),
            rawText: "取件码 \(code)",
            code: code,
            location: location,
            platform: nil,
            createdAt: Date(),
            source: .paste,
            fingerprint: UUID().uuidString,
            importBatchID: importBatchID,
            locationSource: locationSource,
            completedAt: nil,
            archivedAt: nil
        )
    }
}

final class HybridPickupRecognitionTests: XCTestCase {
    private let live = HybridPickupRecognizer()
    private let missing = HybridPickupRecognizer(load: { _ in throw EmbeddedPickupModel.Failure.asset })
    private let broken = HybridPickupRecognizer(load: { _ in { _ in throw EmbeddedPickupModel.Failure.numerical } })
    private let empty = HybridPickupRecognizer(load: { _ in { _ in .init(entities: [], parcels: []) } })

    func testForwardingMetadataRequiresBothAdjacentLines() throws {
        let asset = HybridPickupRecognizer.asset(for:)
        XCTAssertEqual(asset("SIM1_移动\nSubId： 1\n机型"), .forwarded)
        XCTAssertEqual(asset("正文\r\nsim 2:电信\r\n SubID: 2\r\n机型"), .forwarded)
        XCTAssertEqual(asset("取件码 1234\nSIM1_移动"), .standard)
        XCTAssertEqual(asset("SIM1_移动\n其他内容\nSubId: 1"), .standard)
        XCTAssertEqual(asset("取件码 1234\nSubId: 1"), .standard)
        XCTAssertThrowsError(try EmbeddedPickupModel(url: EmbeddedPickupModel.bundledURL(.forwarded),
                                                    asset: .standard))
    }

    func testForwardedLockerLocationAndUpcomingExpiry() throws {
        let sender = "1060000000000234\n\n1060000000000234\n"
        let footer = "\nSIM2_电信_+8600000000000\nSubId: 2\n2026-08-18 11:46:01\nXiaomi 2402XYZ"
        let locker = sender + "【丰巢】凭取件码50678423至平湖路七号院西门取件。快递员 a.example/813470" + footer
        let deadline = sender + "【速递易】开柜码024391将于17:20失效，请尽快至彩虹小区快递柜取件。" + footer
        for channel in [HybridPickupRecognizer.Channel.automatic, .manual, .shared] {
            let result = try live.recognize(locker, channel: channel)
            XCTAssertEqual(result.route, .model)
            XCTAssertEqual(result.status, .accepted)
            XCTAssertEqual(result.candidates.map(\.code), ["50678423"])
            XCTAssertEqual(result.candidates.first?.location, "平湖路七号院西门")
            let valid = try live.recognize(deadline, channel: channel)
            XCTAssertEqual(valid.route, .model)
            XCTAssertEqual(valid.status, .accepted)
            XCTAssertEqual(valid.candidates.map(\.code), ["024391"])
        }
    }

    func testNormalEmptyDoesNotResurrectRuleMatches() throws {
        let valid = "取件码1234"
        XCTAssertEqual(try PickupParser().parse(valid).code, "1234")
        let result = try empty.recognize(valid, channel: .automatic)
        XCTAssertEqual(result.route, .model)
        XCTAssertEqual(result.status, .empty)
        XCTAssertFalse(result.fallback)
        for text in [
            "【丰巢】取件码195072对应的快件已于18:32取出，感谢使用。",
            "【速递易】取件码508612对应的快件已于09:01取出，感谢使用。",
            "包裹详情\n已取件\n取件码 7-8001（已失效）\n圆通",
            "包裹详情\n已取件\n取件码 0418（已失效）\n极兔"
        ] {
            XCTAssertNoThrow(try PickupParser().parse(text))
            let output = try live.recognize(text, channel: .automatic)
            XCTAssertEqual(output.route, .model)
            XCTAssertTrue(output.candidates.isEmpty)
            XCTAssertTrue(try broken.recognize(text, channel: .automatic).candidates.isEmpty)
        }
    }

    func testOnlyTechnicalFailuresUseRules() throws {
        let text = "【中通】您的包裹已到北门驿站，取件码1234"
        for engine in [missing, broken] {
            let output = try engine.recognize(text, channel: .automatic)
            XCTAssertTrue(output.fallback)
            XCTAssertEqual(output.status, .accepted)
            XCTAssertEqual(output.candidates.first?.code, "1234")
            XCTAssertEqual(output.candidates.first?.location, "北门驿站")
            XCTAssertThrowsError(try engine.recognize(String(repeating: "件", count: 513) + text, channel: .manual)) {
                XCTAssertEqual($0 as? PickupImportError, .modelLength)
            }
        }
        XCTAssertEqual(try missing.recognize(text, channel: .automatic).route, .loadFailure)
        XCTAssertEqual(try broken.recognize(text, channel: .automatic).route, .inferenceFailure)
        let cancelled = HybridPickupRecognizer(load: { _ in { _ in throw CancellationError() } })
        XCTAssertThrowsError(try cancelled.recognize(text, channel: .automatic)) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(try live.recognize("【中通】包裹已到北门驿站，取件码13800138000", channel: .automatic).status, .rejected)
    }

    func testAutomaticPathsDoNotCommitUncertainOrUnrelatedNumbers() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for engine in [live, missing, broken] {
            let file = root.appendingPathComponent("records.json")
            let repo = PickupRepository(fileURL: file, recognizer: engine)
            for text in ["829146", "取件码1234或5678", "取件码1234，更正为56****",
                         "已到北门驿站，已到南门便利店，取件码1234", "【菜鸟】登录验证码583920，客服电话951966。",
                         "取件码 010-12345678", "【丰巢】已取件，取件码1234", "取件码1234已过期",
                         "包裹已到北门驿站，https://example.invalid/829146", "取件码12****",
                         "包裹已到北门驿站，柜格号0812，请及时取件", "快递已到，运单尾号1234",
                         "取件码1234" + String(repeating: "件", count: 513)] {
                do { _ = try await repo.importText(text, source: .smsAutomation) } catch is PickupImportError {}
                do { _ = try await repo.importAutomaticClipboardText(text) } catch is PickupImportError {}
                XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), text)
            }
        }
    }

    func testModelPairingAndBarePaste() async throws {
        let result = try live.recognize("【菜鸟驿站】请凭3-11-7632到滨江城北区西门店取中通包裹，取件截止21:30。", channel: .automatic)
        XCTAssertEqual(result.route, .model)
        XCTAssertEqual(result.candidates.first?.platform, "中通")
        XCTAssertEqual(result.candidates.first?.location, "滨江城北区西门店")
        let shared = try await live.sharedCandidates("待领取（2）\n申通 取件码 9038\n顺丰 取件码 528476\n柜机地址 南城公寓大堂自提柜")
        XCTAssertEqual(shared.map(\.location), [nil, "南城公寓大堂自提柜"])
        let list = "包裹列表\n新苑二期物业前台　8517\n南山街福兴超市　8517"
        let lines = list.components(separatedBy: "\n").map {
            RecognizedTextLine(text: $0, confidence: 0.72, minX: 0, midY: 0)
        }
        let image = try await live.imageCandidates(lines)
        XCTAssertEqual(image.map(\.code), ["8517", "8517"])
        XCTAssertEqual(image.map(\.location), ["新苑二期物业前台", "南山街福兴超市"])
        XCTAssertFalse(image.contains(where: \.isHighConfidence))
        let bare = try empty.recognize("０５－３－１８４６", channel: .manual)
        XCTAssertEqual(bare.route, .bare)
        XCTAssertEqual(bare.candidates.first?.code, "05-3-1846")
    }

    @MainActor
    func testPasteNeedsReviewBeforeWritingAndKeepsSource() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("records.json")
        let store = PickupStore(repository: PickupRepository(fileURL: file))
        let items = await store.importText("取件码1234或5678", source: .paste)
        var review = PickupCandidateReview(candidates: try XCTUnwrap(items))
        XCTAssertEqual(review.selectedCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        for item in review.items { review.setSelected(true, id: item.id) }
        XCTAssertEqual(review.selectedCount, 1)
        let saved = await store.importImageCandidates(try review.validatedSelection().map(\.candidate), source: .paste)
        XCTAssertTrue(saved)
        XCTAssertEqual(store.records.map(\.source), [.paste])
        XCTAssertFalse(try XCTUnwrap(store.records.first).rawText.contains("或"))
    }
}

extension HybridPickupRecognitionTests {
    func testFailureOnOneMessageDoesNotReplayEmptySibling() throws {
        let engine = HybridPickupRecognizer(load: { _ in { text in
            if text.contains("圆通") { throw EmbeddedPickupModel.Failure.numerical }
            return .init(entities: [], parcels: [])
        } })
        let text = "【中通】取件码1234\n【圆通】取件码5678"
        let output = try engine.recognize(text, channel: .automatic)
        XCTAssertEqual(output.route, .inferenceFailure)
        XCTAssertEqual(output.candidates.map(\.code), ["5678"])
        XCTAssertEqual(output.unresolved, 1)
        let records = try output.parsed(text, parser: PickupParser())
        XCTAssertEqual(records.map(\.rawText), ["【圆通】取件码5678"])
    }

    func testClippedAndMissingPlacesDoNotCrossMessages() throws {
        let text = "【中通快递】您有2个包裹在老六号楼（新4号楼）二单元106妈妈驿站，取货码9-4-0178、5-1-2889\n【申通】您的取件码为0394。"
        let result = try live.recognize(text, channel: .automatic)
        let location = "老六号楼（新4号楼）二单元106妈妈驿站"
        XCTAssertEqual(result.candidates.map(\.location), [location, location, nil])
        XCTAssertEqual(result.candidates.map(\.platform), ["中通", "中通", "申通"])
    }

    func testSchemeLessShortURLsDoNotTriggerUncertainCodeReviewOrFalsePositives() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for slug in ["rzlaP", "r2laP", "3zlaP", "a1b2c", "123456"] {
            let text = "【丰巢】凭取件码 73800340 至东宝花园北门 2 号楼东侧取件。快递员 p.fcbox.com/\(slug)"
            for channel in [HybridPickupRecognizer.Channel.automatic, .manual] {
                let result = try live.recognize(text, channel: channel)
                XCTAssertEqual(result.status, .accepted, "\(slug) [\(channel)]")
                XCTAssertEqual(result.candidates.map(\.code), ["73800340"], "\(slug) [\(channel)]")
            }
        }
        let repo = PickupRepository(fileURL: root.appendingPathComponent("records.json"), recognizer: live)
        let imported = try await repo.importText(
            "【丰巢】凭取件码 73800340 至东宝花园北门 2 号楼东侧取件。快递员 p.fcbox.com/r2laP",
            source: .smsAutomation
        )
        XCTAssertEqual(imported.addedRecords.map(\.code), ["73800340"])

        for negative in ["包裹已到北门驿站，p.fcbox.com/829146", "【丰巢】已到柜，详情 t.cn/A6x123"] {
            let result = try live.recognize(negative, channel: .automatic)
            XCTAssertTrue(result.candidates.isEmpty, negative)
        }
        XCTAssertEqual(try live.recognize("取件码1234/5678", channel: .automatic).status, .review)
    }

    func testForwardedSMSMetadataAndDeviceModelsDoNotTriggerReview() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = PickupRepository(fileURL: root.appendingPathComponent("records.json"), recognizer: live)

        let forwarderSamples = [
            """
            1068000000001234

            1068000000001234
            【丰巢】凭取件码73800340至东宝花园北门2号楼东侧取件。快递员p.fcbox.com/r2laP
            SIM1_中国联通_+8613800138000
            SubId：1
            2026-12-30 19:42:12
            samsung SM-F9560
            """,
            """
            【丰巢】凭取件码73800340至东宝花园北门2号楼东侧取件。快递员p.fcbox.com/rzlaP
            SIM2_中国移动_13800138000
            SubId: 2
            2026-12-30 20:05:00
            备用机 F9560
            """,
            """
            【丰巢】凭取件码73800340至东宝花园北门2号楼东侧取件。
            HUAWEI ALN-AL00
            """,
            """
            【丰巢】凭取件码73800340至东宝花园北门2号楼东侧取件。
            Xiaomi 24031PN0DC
            """,
        ]

        for sample in forwarderSamples {
            let result = try live.recognize(sample, channel: .automatic)
            XCTAssertEqual(result.status, .accepted, sample)
            XCTAssertEqual(result.candidates.map(\.code), ["73800340"], sample)
        }

        let imported = try await repo.importText(forwarderSamples[0], source: .smsAutomation)
        XCTAssertEqual(imported.addedRecords.map(\.code), ["73800340"])
        XCTAssertNil(imported.partialMessage)

        let twoMessages = """
        【丰巢】凭取件码73800340至东宝花园北门2号楼东侧取件。
        SIM1_中国联通_+8613800138000
        SubId：1
        2026-12-30 19:42:12
        samsung SM-F9560
        【菜鸟驿站】您的包裹已到北门菜鸟驿站，取件码3-2-4012。
        """
        let batch = try live.recognize(twoMessages, channel: .automatic)
        XCTAssertEqual(batch.status, .accepted)
        XCTAssertEqual(batch.candidates.map(\.code), ["73800340", "3-2-4012"])
    }
}

final class PickupDetailTests: XCTestCase {
    private let engine = HybridPickupRecognizer()
    private let message = "【菜鸟驿站】请凭3-11-7632到滨江城北区西门店取中通包裹，取件截止21:30。"
    private let locker = "丰巢 待取件\n柜机 湖滨苑东门自提柜\n格口号 0512\n取件码 395780"

    func testDetailsSurviveReloadWithoutChangingDuplicateIdentity() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("records.json")
        let repo = PickupRepository(fileURL: file)
        let first = try await repo.importText(message, source: .smsAutomation)
        let record = try XCTUnwrap(first.addedRecords.first)
        XCTAssertEqual(record.platform, "中通")
        XCTAssertEqual(record.brandText, "菜鸟驿站 · 中通")
        XCTAssertEqual(record.details?.summary, "取件截止 21:30")
        let reloaded = try await PickupRepository(fileURL: file).records()
        XCTAssertEqual(reloaded, [record])
        let duplicate = try await repo.importAutomaticClipboardText(message)
        XCTAssertEqual(duplicate, .duplicate(record))
        let updated = try await repo.update(id: record.id, code: "4567", location: "新取件点")
        XCTAssertNil(updated?.details?.schedule)
        XCTAssertEqual(updated?.platform, record.platform)
    }

    func testExplicitHoursAreNotDeadlinesAndMixedCodesDoNotBorrowFields() throws {
        let opening = try engine.recognize("【中通】您的包裹已到北门驿站，取件码1234，营业时间09:00-18:00。", channel: .automatic)
        XCTAssertEqual(opening.candidates.first?.details?.summary, "营业时间 09:00-18:00")
        let collection = try engine.recognize("【邮政】请凭取件码0632至长海路邮政营业厅领取邮件。取件时间9:00-18:00。", channel: .automatic)
        XCTAssertEqual(collection.candidates.first?.details?.summary, "取件时间 9:00-18:00")
        let mixed = try engine.recognize("【丰巢】取件码1234、5678，格口号0512，取件截止21:30。", channel: .manual)
        XCTAssertEqual(mixed.candidates.count, 2)
        XCTAssertTrue(mixed.candidates.allSatisfy { $0.details?.summary == nil })
        let batch = try engine.recognize("【菜鸟驿站】2件快递待领取，地址新江小区东门店，取件码4-5028、1-2687。点击查看详情。", channel: .automatic)
        XCTAssertEqual(batch.candidates.map { $0.details?.notificationCount }, [2, 2])
        let separate = try engine.recognize(message + "\n【申通】您的取件码为0394。", channel: .automatic)
        XCTAssertEqual(separate.candidates.map { $0.details?.schedule?.value }, ["21:30", nil])
        XCTAssertFalse(PickupDetails.Schedule(kind: .deadline, value: "26:80").isValid)
        XCTAssertFalse(PickupDetails.Schedule(kind: .opening, value: "08:30").isValid)
    }

    func testReissuedCodeBeforeSeparateSlotStillRequiresReview() throws {
        let text = "上条短信开柜码626105请丢弃。去蓝鲸湾南门柜机取包裹时只认611231，格口2-11。"
        let result = try engine.recognize(text, channel: .automatic)
        XCTAssertEqual(result.status, .review)
        XCTAssertEqual(result.candidates.map(\.code), ["611231"])
        XCTAssertNil(result.candidates.first?.details?.compartment)
        XCTAssertThrowsError(try result.parsed(text, parser: PickupParser())) { error in
            XCTAssertEqual(error as? PickupImportError, .ambiguousCode)
        }
    }

    func testLockerSurvivesImageReviewAndSharedQueueButNotEditing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = PickupRepository(fileURL: root.appendingPathComponent("records.json"))
        let lines = locker.components(separatedBy: "\n").map {
            RecognizedTextLine(text: $0, confidence: 0.9, minX: 0, midY: 0)
        }
        let items = try await engine.imageCandidates(lines)
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.details?.compartment, "0512")
        let queue = PickupImageShareQueue(directory: root.appendingPathComponent("queue"))
        try queue.enqueue(.init(items: [.init(code: item.code, location: item.location,
                                               platform: item.platform, source: .imageRecognition, details: item.details)]))
        _ = try await repo.receiveSharedImages(from: queue)
        let loaded = try await repo.records()
        XCTAssertEqual(loaded.first?.details?.summary, "格口 0512")
        XCTAssertFalse(try XCTUnwrap(loaded.first).rawText.contains("0512"))
        var review = PickupCandidateReview(candidates: items)
        let id = try XCTUnwrap(review.items.first?.id)
        try review.update(id: id, code: item.code, location: "新地点")
        XCTAssertNil(review.items.first?.candidate.details?.compartment)
        let unsafe = PickupDetails(carrier: "联系电话", service: nil, compartment: "13800138000")
        XCTAssertThrowsError(try PickupImageShareBatch(items: [
            .init(code: item.code, location: nil, platform: nil, details: unsafe)
        ]).validated())
    }

    func testComparisonShowsRawEntityTypesEvenWithoutParcels() async throws {
        let trial = try await PickupComparison.Runner().compare("已签收包裹\n圆通 尾号 1841\n签收时间 14:37", channel: .list)
        XCTAssertTrue(trial.hybrid.items.isEmpty)
        XCTAssertEqual(trial.entities.map(\.title), ["承运商", "运单号或尾号", "时间"])
        XCTAssertEqual(trial.entities.map(\.displayValue), ["圆通", "已隐藏", "14:37"])
        for label in ["PHONE", "OTP", "OLD", "OTHER_CODE", "PARTIAL", "ADDRESS", "TAIL"] {
            let entity = PickupComparison.Entity(.init(label: label, start: 0, end: 4, value: "1234"))
            XCTAssertEqual(entity.displayValue, "已隐藏")
        }
    }
}
