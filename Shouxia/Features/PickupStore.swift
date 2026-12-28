import Foundation
import Combine
#if os(iOS)
import UIKit
#endif

@MainActor
final class PickupStore: ObservableObject {
    @Published private(set) var records: [PickupRecord] = []
    @Published private(set) var notice: Notice? {
        didSet { scheduleNoticeDismissal() }
    }
    private var noticeDismissal: Task<Void, Never>?
    @Published private(set) var lastCompletion: [PickupRecord] = []
    @Published private(set) var savingCompletion = false

    var lastCompleted: PickupRecord? { lastCompletion.first }
    var completionLabel: String {
        if lastCompletion.count == 1, let first = lastCompleted { return "已取到 \(first.code)" }
        return "已取到 \(lastCompletion.count) 件"
    }

    enum LoadState: Equatable {
        case loading, loaded, failed
    }

    @Published private(set) var loadState: LoadState = .loading

    var loadFailed: Bool { loadState == .failed }

    nonisolated static let readFailureNotice = Notice.error("暂时无法读取本地取件信息")

    private let repository: PickupRepository
    private nonisolated(unsafe) var watchSyncObserver: NSObjectProtocol?

    init(repository: PickupRepository = .shared) {
        self.repository = repository
        self.watchSyncObserver = NotificationCenter.default.addObserver(
            forName: .shouxiaPickupsDidChangeFromWatch,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.load()
            }
        }
    }

    deinit {
        noticeDismissal?.cancel()
        if let watchSyncObserver {
            NotificationCenter.default.removeObserver(watchSyncObserver)
        }
    }

    var pendingRecords: [PickupRecord] {
        records
            .filter { !$0.isCompleted && !$0.isArchived }
            .sorted { $0.createdAt > $1.createdAt }
    }

    var historyRecords: [PickupRecord] {
        PickupHistoryRange.all.records(from: records)
    }

    var archivedRecords: [PickupRecord] {
        records
            .filter(\.isArchived)
            .sorted { ($0.archivedAt ?? .distantPast) > ($1.archivedAt ?? .distantPast) }
    }

    private func reloadRecords() async throws {
        records = try await repository.records()
        if !lastCompletion.isEmpty && !lastCompletion.allSatisfy(records.contains) {
            lastCompletion = []
        }
        loadState = .loaded
        if notice == Self.readFailureNotice { notice = nil }
    }

    func load() async {
        if loadFailed { loadState = .loading }
        do {
            try await reloadRecords()
            #if os(iOS)
            PickupLiveActivityController.shared.refresh()
            PhoneWatchSyncController.shared.scheduleSync()
            #endif
            if await repository.surfaceRefreshFailed {
                notice = .error("取件信息已保存，小组件暂时无法更新")
            }
        } catch {
            loadState = .failed
            #if os(iOS)
            PickupLiveActivityController.shared.refresh()
            PhoneWatchSyncController.shared.scheduleSync()
            #endif
            notice = Self.readFailureNotice
        }
    }

    @discardableResult
    func importText(
        _ text: String,
        source: PickupSource,
        defaultLocation: String? = nil
    ) async -> [ImagePickupCandidate]? {
        do {
            let result = try await repository.importText(
                text,
                source: source,
                defaultLocation: defaultLocation
            )
            try await reloadRecords()
            switch result {
            case let .added(record):
                notice = .success("已添加取件码 \(record.code)")
            case .duplicate:
                notice = .neutral("这条取件信息已添加")
            case let .batch(added, duplicateCount, _):
                notice = added.isEmpty ? .neutral("这些取件码已添加")
                    : .success((duplicateCount > 0
                        ? "已添加 \(added.count) 个取件码，\(duplicateCount) 个已存在"
                        : "已添加 \(added.count) 个取件码"))
            }
            if let message = result.partialMessage { notice = .error(message) }
        } catch let review as PickupRepository.PasteReview {
            return review.candidates
        } catch let error as PickupImportError {
            notice = .error(error.localizedDescription)
        } catch {
            notice = .error("添加失败，请重试")
        }
        return nil
    }

    func receiveSharedImages(defaultLocation: String? = nil) async {
        #if os(iOS)
        guard !loadFailed else { return }
        do {
            let receipt = try await repository.receiveSharedImages(
                from: PickupImageShareQueue.shared(), defaultLocation: defaultLocation
            )
            try await reloadRecords()
            let refreshFailed = await repository.surfaceRefreshFailed
            if let message = receipt.message(surfaceRefreshFailed: refreshFailed) {
                if receipt.failedBatchCount > 0 || refreshFailed {
                    notice = .error(message)
                } else {
                    notice = receipt.addedCount > 0 ? .success(message) : .neutral(message)
                }
            }
        } catch {
            notice = .error("暂时无法接收分享的取件码，请稍后重新打开收下")
        }
        #endif
    }

    func importClipboardAutomatically(
        _ text: String,
        defaultLocation: String? = nil
    ) async {
        do {
            guard let result = try await repository.importAutomaticClipboardText(
                text,
                defaultLocation: defaultLocation
            ) else { return }
            let added = result.addedRecords
            guard !added.isEmpty || result.unresolvedCount > 0 else { return }
            try await reloadRecords()
            if let message = result.partialMessage { notice = .error(message); return }
            notice = .success(added.count == 1
                ? "已添加取件码 \(added[0].code)"
                : "已添加 \(added.count) 个取件码")
        } catch let error as PickupImportError where error == .ambiguousCode || error == .modelUnavailable {
            notice = .error(error.localizedDescription)
        } catch PickupImportError.modelLength {
            if PickupRecognitionCore.hasPickupContext(in: String(text.prefix(512))) {
                notice = .error(PickupImportError.modelLength.localizedDescription)
            }
        } catch is PickupImportError {
            // Automatic checks stay quiet when the clipboard is unrelated.
        } catch {
            notice = .error("剪贴板导入失败，请重试")
        }
    }

    @discardableResult
    func importImageCandidates(
        _ candidates: [ImagePickupCandidate],
        source: PickupSource = .imageRecognition,
        defaultLocation: String? = nil
    ) async -> Bool {
        guard !candidates.isEmpty else { return false }

        do {
            let result = try await repository.importImageCandidates(candidates, source: source, defaultLocation: defaultLocation)
            let addedCodes = result.addedRecords.map(\.code)
            let duplicateCount: Int
            switch result {
            case .added: duplicateCount = 0
            case .duplicate: duplicateCount = 1
            case let .batch(_, count, _): duplicateCount = count
            }

            try await reloadRecords()
            switch (addedCodes.count, duplicateCount) {
            case (1, _):
                notice = .success("已添加取件码 \(addedCodes[0])")
            case let (count, _) where count > 1:
                notice = .success("已添加 \(count) 个取件码")
            case (0, _):
                notice = .neutral("这些取件码已添加")
            default:
                notice = .error("添加失败，请重试")
            }
            let unresolved = candidates.map(\.unresolvedNotificationCount).max() ?? 0
            if unresolved > 0 {
                let saved = addedCodes.isEmpty ? "\(duplicateCount) 个取件码已存在"
                    : "已添加 \(addedCodes.count) 个取件码"
                notice = .error("\(saved)；另有 \(unresolved) 条通知未找到明确取件码，请单独核对")
            }
            return true
        } catch let error as PickupCandidateReviewError {
            notice = .error(error.localizedDescription)
            return false
        } catch let error as PickupImportError {
            notice = .error(error.localizedDescription)
            return false
        } catch {
            notice = .error("导入失败，请重试")
            return false
        }
    }

    func importHandoffPackage(_ package: PickupHandoffPackage) async -> Bool {
        do {
            let summary = try await repository.importHandoffPackage(package)
            try await reloadRecords()
            switch (summary.addedCount, summary.duplicateCount) {
            case let (added, _) where added > 0:
                notice = .success("已添加 \(added) 件代取包裹")
            case (0, _):
                notice = .neutral("这些代取包裹已添加")
            default:
                notice = .error("交接包没有导入成功")
            }
            return true
        } catch let error as PickupHandoffError {
            notice = .error(error.localizedDescription)
        } catch {
            notice = .error("交接包没有导入成功，请重新打开")
        }
        return false
    }

    func showNotice(_ notice: Notice) {
        self.notice = notice
    }

    func beginCompletion(_ record: PickupRecord) {
        savingCompletion = true
        records.removeAll { $0.id == record.id }
        notice = nil
    }

    func persistCompletion(_ record: PickupRecord) async {
        _ = await changeCompletion(.complete, expected: [record])
    }

    @discardableResult
    func completeSelection(_ selection: [PickupRecord]) async -> Bool {
        guard !savingCompletion, loadState == .loaded, !selection.isEmpty else { return false }
        savingCompletion = true
        return await changeCompletion(.complete, expected: selection)
    }

    func undoLastCompletion() async {
        guard !savingCompletion, !lastCompletion.isEmpty else { return }
        savingCompletion = true
        _ = await changeCompletion(.undo, expected: lastCompletion)
    }

    private func changeCompletion(_ change: PickupRepository.CompletionChange,
                                  expected: [PickupRecord]) async -> Bool {
        defer { savingCompletion = false }
        do {
            let result = try await repository.changeCompletion(change, expected: expected)
            records = result.records
            loadState = .loaded
            lastCompletion = change == .complete ? result.changed : []
            notice = change == .undo ? .neutral("已设为待取") : nil
            if result.surfaceFailed { notice = .error("取件信息已保存，小组件暂时无法更新") }
            return true
        } catch {
            if error is PickupRepository.CompletionError {
                if change == .undo { lastCompletion = [] }
                notice = .error(change == .undo
                    ? "记录已变化，请到收下记录中恢复"
                    : "待取包裹已变化，请重新核对")
            } else {
                notice = .error(change == .undo ? "暂时无法撤销，请重试" : "未能标记为已取到，请重试")
            }
            await load()
            return false
        }
    }

    func handOff(_ selectedRecords: [PickupRecord]) async -> Bool {
        do {
            let handedOff = try await repository.handOff(ids: selectedRecords.map(\.id))
            guard handedOff.count == selectedRecords.count else {
                notice = .error("这些包裹没有成功完成交接")
                return false
            }
            try await reloadRecords()
            notice = .success("已交给别人，完成 \(handedOff.count) 件交接")
            return true
        } catch {
            try? await reloadRecords()
            notice = .error("这些包裹没有成功完成交接")
            return false
        }
    }

    func update(_ record: PickupRecord, code: String, location: String?) async throws -> PickupRecord {
        guard let updated = try await repository.update(
            id: record.id,
            code: code,
            location: location
        ) else {
            throw PickupRecordEditError.missingRecord
        }
        try await reloadRecords()
        notice = .success("取件信息已更正")
        return updated
    }

    func restoreToPending(_ record: PickupRecord) async {
        do {
            _ = try await repository.undoCompletion(id: record.id)
            try await reloadRecords()
            notice = .neutral("已设为待取")
        } catch {
            notice = .error("暂时无法恢复这条记录")
        }
    }

    func archive(_ record: PickupRecord) async {
        do {
            _ = try await repository.archive(id: record.id)
            try await reloadRecords()
        } catch {
            notice = .error("暂时无法归档这条记录")
        }
    }

    func restoreFromArchive(_ record: PickupRecord) async {
        do {
            _ = try await repository.restoreFromArchive(id: record.id)
            try await reloadRecords()
        } catch {
            notice = .error("暂时无法恢复这条记录")
        }
    }

    func permanentlyDelete(_ record: PickupRecord) async {
        do {
            guard try await repository.permanentlyDelete(id: record.id) else {
                notice = .error("这条记录已不在收下记录中")
                return
            }
            try await reloadRecords()
        } catch {
            notice = .error("暂时无法删除这条记录")
        }
    }

    // One task per presentation, even when two consecutive messages have identical text.
    private func scheduleNoticeDismissal() {
        noticeDismissal?.cancel()
        noticeDismissal = nil
        guard let notice, let delay = notice.dismissalDelay else { return }
        #if os(iOS)
        let duration = UIAccessibility.isVoiceOverRunning ? max(delay, .seconds(10)) : delay
        #else
        let duration = delay
        #endif
        noticeDismissal = Task { [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            guard !Task.isCancelled else { return }
            self?.dismissNotice()
        }
    }

    func dismissNotice() {
        notice = nil
    }

    func dismissUndo(for id: UUID) {
        guard lastCompleted?.id == id else { return }
        lastCompletion = []
    }

    enum Notice: Equatable, Sendable {
        case success(String)
        case neutral(String)
        case error(String)

        var dismissalDelay: Duration? {
            guard self != PickupStore.readFailureNotice else { return nil }
            switch self {
            case .success, .neutral: return .seconds(3)
            case .error: return .seconds(6)
            }
        }

        var message: String {
            switch self {
            case let .success(message), let .neutral(message), let .error(message):
                message
            }
        }
    }
}
