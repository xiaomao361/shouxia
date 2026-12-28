import PhotosUI
import SwiftUI
import UIKit

struct InboxView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("automationSetupCardHidden") private var automationSetupCardHidden = false
    @AppStorage("automationSetupAutoHideHandled") private var automationSetupAutoHideHandled = false
    @AppStorage("automaticClipboardImportEnabled") private var automaticClipboardImportEnabled = false
    @AppStorage("commonPickupLocation") private var commonPickupLocation = ""
    @AppStorage("lastProcessedPasteboardChangeCount") private var lastProcessedPasteboardChangeCount = -1
    @StateObject private var store = PickupStore()
    @State private var presentedSheet: PresentedSheet?
    @State private var selectedPickup: PickupRecord?
    @State private var completingID: UUID?
    @State private var completingIDs: Set<UUID> = []
    private var completingAll: Bool { !completingIDs.isEmpty }
    @State private var mood = (count: 0, copy: InboxMoodCopy.random(for: 0))
    @State private var selectedPhotos: [PhotosPickerItem] = []
    @State private var imageImportPhase: ImageImportPhase?
    @State private var isCheckingClipboard = false
    @State private var clipboardCheckRequestID = 0

    private let automationEntry = AutomationSetupEntry.resolve()
    private let imageTextRecognizer = ImageTextRecognizer()
    private let recognizer = HybridPickupRecognizer()
    private let imagePickupBatchMerger = ImagePickupBatchMerger()

    var body: some View {
        let pendingRecords = store.pendingRecords
        NavigationStack {
            ZStack {
                ShouxiaBackground()

                List {
                    intro
                        .listRowInsets(
                            EdgeInsets(top: 0, leading: 18, bottom: 7, trailing: 18)
                        )
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)

                    if ProcessInfo.processInfo.arguments.contains("-screenshot-mode")
                        || !automationSetupCardHidden {
                        automationSetupCard
                            .listRowInsets(
                                EdgeInsets(top: 7, leading: 18, bottom: 7, trailing: 18)
                            )
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }

                    if store.loadState != .loaded || pendingRecords.isEmpty {
                        listStatus
                            .listRowInsets(
                                EdgeInsets(top: 7, leading: 18, bottom: pendingRecords.isEmpty ? 120 : 7, trailing: 18)
                            )
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                    if !pendingRecords.isEmpty {
                        ForEach(Array(pendingRecords.enumerated()), id: \.element.id) { index, record in
                            PickupCard(
                                record: record,
                                isCompleting: completingIDs.contains(record.id) || completingID == record.id,
                                onOpen: {
                                    selectedPickup = record
                                },
                                onComplete: { complete(record) }
                            )
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.20)
                                .delay(Double(min(index, 5)) * 0.035), value: completingAll)
                            .listRowInsets(
                                EdgeInsets(top: 7, leading: 18, bottom: 7, trailing: 18)
                            )
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                Button {
                                    complete(record)
                                } label: {
                                    Label("已取到", systemImage: "shippingbox.fill")
                                }
                                .tint(ShouxiaPalette.breezePressed)
                            }
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .asymmetric(
                                        insertion: .opacity.combined(with: .scale(scale: 0.98)),
                                        removal: .opacity.combined(with: .scale(scale: 0.82))
                                    )
                            )
                        }

                        completionHint
                            .listRowInsets(
                                EdgeInsets(top: 7, leading: 18, bottom: 120, trailing: 18)
                            )
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .scrollIndicators(.hidden)
                .environment(\.defaultMinListRowHeight, 1)
            }
            .navigationTitle("收下")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if pendingRecords.count > 1 && store.loadState == .loaded {
                        Button("选择") { presentedSheet = .batch(pendingRecords) }
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !store.pendingRecords.isEmpty {
                        Button {
                            presentedSheet = .handoffCompose
                        } label: {
                            Image(systemName: "person.2")
                        }
                        .accessibilityLabel("请人帮取")
                        .accessibilityHint("选择包裹，分享文件或复制取件文字")
                    }

                    Button {
                        presentedSheet = .settings
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("设置")

                    Button {
                        presentedSheet = .history
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                    .accessibilityLabel(store.loadState == .loaded ? "查看收下记录，共 \(store.historyRecords.count) 条" : "查看收下记录")
                }
            }
            .disabled(completingAll || store.savingCompletion || completingID != nil)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                    bottomMessage
                    if pendingRecords.count > 1 && store.loadState == .loaded {
                        CompleteAllSlider(records: pendingRecords, onComplete: completeAll)
                            .id(pendingRecords.map(\.id))
                    }
                }
                .disabled(completingAll || store.savingCompletion || completingID != nil)
            }
            .sheet(item: $presentedSheet) { sheet in
                switch sheet {
                case .settings:
                    SettingsView()
                case let .batch(records):
                    PickupBatchView(records: records, store: store)
                case .handoffCompose:
                    PickupHandoffComposeView(
                        records: store.pendingRecords,
                        store: store
                    )
                case let .handoffReview(package):
                    PickupHandoffReviewView(package: package, store: store)
                case .history:
                    NavigationStack {
                        HistoryView(store: store)
                    }
                    .tint(ShouxiaPalette.mutedInk)
                case .automationSetup:
                    AutomationSetupView()
                case .notificationSetup:
                    NavigationStack {
                        NotificationSetupView()
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("完成") { presentedSheet = nil }
                                }
                            }
                    }
                case let .imageReview(review):
                    ImageImportReviewView(
                        review: review,
                        store: store
                    )
                }
            }
            .fullScreenCover(item: $selectedPickup) { record in
                PickupModeView(
                    store: store,
                    records: pickupModeRecords(startingAt: record),
                    initialRecordID: record.id,
                    onComplete: completeFromPickupMode
                )
            }
            .task {
                syncActivityAppearance()
                await refreshInbox()
            }
            .task(id: clipboardCheckRequestID) {
                guard clipboardCheckRequestID > 0 else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                await importClipboardIfNeeded()
            }
            .onChange(of: store.pendingRecords.count) { count in
                mood = (count, InboxMoodCopy.random(for: count, excluding: mood.copy))
            }
            .task(id: store.lastCompleted?.completedAt) {
                guard let record = store.lastCompleted else { return }
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-keep-undo-visible") { return }
                #endif
                try? await Task.sleep(for: .seconds(store.lastCompletion.count > 1 ? 10 : 5))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.2)) { store.dismissUndo(for: record.id) }
            }
            .task(id: selectedPhotos) {
                guard !selectedPhotos.isEmpty else {
                    imageImportPhase = nil
                    return
                }
                await recognizeImages(from: selectedPhotos)
            }
            .onChange(of: scenePhase) { phase in
                guard phase == .active else { return }
                syncActivityAppearance()
                Task { await refreshInbox() }
            }
            .onChange(of: colorScheme) { _ in
                guard scenePhase == .active else { return }
                syncActivityAppearance()
            }
            .onOpenURL { url in
                if url.scheme == "shouxia", url.host == "pickup" {
                    Task {
                        await store.load()
                        guard !store.loadFailed else { return }
                        presentedSheet = nil
                        selectedPickup = nil
                        if let id = PickupSurfaceLink.recordID(in: url) {
                            if let record = store.pendingRecords.first(where: { $0.id == id }) {
                                selectedPickup = record
                            } else {
                                store.showNotice(.neutral("这件包裹已不在待取列表，请重新选择"))
                            }
                        }
                    }
                } else {
                    openHandoffPackage(at: url)
                }
            }
        }
        .tint(ShouxiaPalette.mutedInk)
        .shouxiaRoundedFont()
    }

    @MainActor
    private func refreshInbox() async {
        await store.load()
        guard store.loadState == .loaded else { return }
        await store.receiveSharedImages(defaultLocation: commonPickupLocation)
        hideAutomationSetupAfterFirstShortcutImport()
        clipboardCheckRequestID &+= 1
    }

    private func syncActivityAppearance() {
        PickupLiveActivityController.shared.setAppearance(colorScheme == .dark ? .dark : .light)
    }

    private enum PresentedSheet: Identifiable {
        case settings
        case automationSetup
        case notificationSetup
        case handoffCompose
        case batch([PickupRecord])
        case handoffReview(PickupHandoffPackage)
        case history
        case imageReview(ImageImportReview)

        var id: String {
            switch self {
            case .settings:
                "settings"
            case .automationSetup:
                "automationSetup"
            case .notificationSetup:
                "notificationSetup"
            case .batch:
                "batch"
            case .handoffCompose:
                "handoffCompose"
            case let .handoffReview(package):
                "handoffReview-\(package.id)"
            case .history:
                "history"
            case let .imageReview(review):
                "imageReview-\(review.id)"
            }
        }
    }

    private var intro: some View {
        let showMood = store.loadState == .loaded && mood.count == store.pendingRecords.count
        return VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 7) {
                Text(showMood ? mood.copy.title : "待取包裹")
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .foregroundStyle(ShouxiaPalette.ink)

                Text(showMood ? mood.copy.subtitle : "粘贴取件信息，或选择截图。")
                .font(.subheadline)
                .foregroundStyle(ShouxiaPalette.supportingInk)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            importActions
        }
        .padding(.top, 16)
        .padding(.bottom, 6)
    }

    private var importActions: some View {
        let phase = imageImportPhase
        return VStack(alignment: .leading, spacing: 10) {
            Text("添加取件码")
                .font(.caption.weight(.semibold))
                .foregroundStyle(ShouxiaPalette.supportingInk)

            importActionsLayout {
                PasteButton(payloadType: String.self) { strings in
                    Task {
                        if let candidates = await store.importText(
                            strings.joined(separator: "\n"),
                            source: .paste,
                            defaultLocation: normalizedCommonPickupLocation
                        ) {
                            presentedSheet = .imageReview(ImageImportReview(candidates: candidates, imageCount: 0,
                                                                           failedImageCount: 0, source: .paste))
                        }
                    }
                }
                .controlSize(.large)
                .buttonBorderShape(.roundedRectangle(radius: 14))
                .labelStyle(.titleAndIcon)
                .font(.headline)
                .frame(minWidth: 112, minHeight: 50)
                .layoutPriority(1)
                .tint(ShouxiaPalette.breezePressed)
                .accessibilityLabel("粘贴并添加取件码或取件信息")
                .accessibilityHint("可以粘贴单独的四至八位数字取件码，或完整取件通知")

                PhotosPicker(
                    selection: $selectedPhotos,
                    maxSelectionCount: 5,
                    matching: .images,
                    photoLibrary: .shared()
                ) {
                    Group {
                        if let phase {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.small)
                                    .accessibilityHidden(true)
                                Text(phase.label)
                                    .monospacedDigit()
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(phase.accessibilityLabel)
                        } else {
                            Label("从截图添加", systemImage: "photo.on.rectangle")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(ShouxiaImportButtonStyle())
                .disabled(phase != nil)
                .accessibilityHint(phase == nil ? "从相册一次选择最多五张取件截图" : "")
            }
        }
    }

    private var importActionsLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 10))
    }

    private var automationSetupLabel: some View {
        HStack(spacing: 14) {
            Image(systemName: automationEntry == .chooseSource ? "bolt.fill" : "message.badge")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(ShouxiaPalette.ink)
                .frame(width: 42, height: 42)
                .background(ShouxiaPalette.warmPaper, in: Circle())

            VStack(alignment: .leading, spacing: 3) {
                Text(automationEntry.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ShouxiaPalette.ink)

                Text(automationEntry.inboxDescription)
                    .font(.caption)
                    .foregroundStyle(ShouxiaPalette.mutedInk)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Image(systemName: automationEntry == .chooseSource ? "chevron.down" : "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(ShouxiaPalette.softInk)
        }
        .contentShape(Rectangle())
    }

    private var automationSetupCard: some View {
        HStack(spacing: 10) {
            if automationEntry == .chooseSource {
                Menu {
                    Button { presentedSheet = .automationSetup } label: {
                        Label("短信自动收码", systemImage: "message.badge")
                    }
                    Button { presentedSheet = .notificationSetup } label: {
                        Label("通知自动收码", systemImage: "bell.badge")
                    }
                } label: {
                    automationSetupLabel
                }
                .buttonStyle(.plain)
                .accessibilityLabel("自动收码")
                .accessibilityHint("选择设置短信或 App 通知自动收码")
            } else {
                Button { presentedSheet = .automationSetup } label: {
                    automationSetupLabel
                }
                .buttonStyle(.plain)
                .accessibilityLabel("短信自动收码")
                .accessibilityHint("打开适用于当前系统的短信自动收码设置说明")
            }

            Button {
                automationSetupCardHidden = true
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(ShouxiaPalette.softInk)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("隐藏首页自动收码入口")
        }
        .padding(14)
        .background(
            ShouxiaPalette.paper.opacity(0.92),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(ShouxiaPalette.cardHighlight, lineWidth: 1)
        }
    }

    @ViewBuilder
    private var listStatus: some View {
        switch store.loadState {
        case .loading:
            ProgressView("正在读取待取包裹")
                .frame(maxWidth: .infinity)
                .padding()
        case .failed:
            VStack(spacing: 10) {
                Label(PickupStore.readFailureNotice.message, systemImage: "exclamationmark.circle")
                    .font(.headline)
                    .foregroundStyle(ShouxiaPalette.warningInk)
                if !store.pendingRecords.isEmpty {
                    Text("下方显示上次读取的待取包裹。")
                        .font(.subheadline)
                        .foregroundStyle(ShouxiaPalette.mutedInk)
                }
                Button("重试") {
                    Task { await refreshInbox() }
                }
                .buttonStyle(.bordered)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding()
            .background(ShouxiaPalette.paper, in: RoundedRectangle(cornerRadius: 22))
        case .loaded:
            emptyState
        }
    }

    private var emptyState: some View {
        VStack(spacing: 20) {
            ShouxiaMark(showsBackground: true)
                .frame(width: 112, height: 112)

            VStack(spacing: 7) {
                Text("还没有待取包裹")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(ShouxiaPalette.ink)
                Text("粘贴取件信息，或选择截图。")
                    .font(.subheadline)
                    .foregroundStyle(ShouxiaPalette.mutedInk)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 54)
        .background(
            ShouxiaPalette.paper.opacity(0.88),
            in: RoundedRectangle(cornerRadius: 28, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .stroke(ShouxiaPalette.cardHighlight, lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
    }

    private var completionHint: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: reduceMotion ? "figure.roll" : "hand.draw.fill")
                .foregroundStyle(ShouxiaPalette.accentInk)
            Text(
                reduceMotion
                    ? "向右滑动卡片，标记这一件已取到。"
                    : "右滑卡片，标记这一件已取到。"
            )
            .font(.caption)
            .foregroundStyle(ShouxiaPalette.mutedInk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
        .padding(.top, 6)
    }

    @ViewBuilder
    private var bottomMessage: some View {
        if store.lastCompleted != nil {
            HStack(spacing: 12) {
                ShouxiaMark(showsBackground: true)
                .frame(width: 36, height: 36)

                Text(store.completionLabel)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                Spacer()
                Button("撤销") {
                    Task { await store.undoLastCompletion() }
                }
                .font(.subheadline.weight(.bold))
                .buttonStyle(.bordered)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(minHeight: 64)
            .background(
                ShouxiaPalette.warmPaper.opacity(0.96),
                in: RoundedRectangle(cornerRadius: 22, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(ShouxiaPalette.cardHighlight, lineWidth: 1)
            }
            .shadow(color: ShouxiaPalette.shadow.opacity(0.12), radius: 22, y: 8)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        if let notice = store.notice, notice != PickupStore.readFailureNotice {
            HStack(spacing: 10) {
                Image(systemName: iconName(for: notice))
                    .foregroundStyle(noticeColor(for: notice))
                Text(notice.message)
                    .font(.subheadline.weight(.medium))
                Spacer(minLength: 0)
                Button {
                    store.dismissNotice()
                } label: {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("关闭提示")
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 52)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func completeAll(_ snapshot: [PickupRecord]) {
        guard snapshot.count > 1, !completingAll, completingID == nil, !store.savingCompletion else { return }
        completingIDs = Set(snapshot.map(\.id))
        Task {
            if !reduceMotion { try? await Task.sleep(for: .milliseconds(380)) }
            let success = await store.completeSelection(snapshot)
            completingIDs.removeAll()
            if success { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        }
    }

    private func complete(_ record: PickupRecord) {
        guard completingID == nil, !completingAll, !store.savingCompletion else { return }

        if reduceMotion {
            withAnimation(.easeOut(duration: 0.16)) {
                store.beginCompletion(record)
            }
            persistCompletion(record)
            return
        }

        withAnimation(ShouxiaMotion.completion) {
            completingID = record.id
        }

        Task {
            try? await Task.sleep(for: .milliseconds(460))
            withAnimation(ShouxiaMotion.settle) {
                store.beginCompletion(record)
                completingID = nil
            }
            await store.persistCompletion(record)
        }
    }

    private func pickupModeRecords(startingAt record: PickupRecord) -> [PickupRecord] {
        let relatedRecords = store.pendingRecords.filter {
            $0.id == record.id || $0.sharesPickupGroup(with: record)
        }
        return relatedRecords.isEmpty ? [record] : relatedRecords
    }

    private func completeFromPickupMode(_ record: PickupRecord) {
        withAnimation(reduceMotion ? .easeOut(duration: 0.16) : ShouxiaMotion.settle) {
            store.beginCompletion(record)
        }
        persistCompletion(record)
    }

    private func hideAutomationSetupAfterFirstShortcutImport() {
        guard !ProcessInfo.processInfo.arguments.contains("-screenshot-mode"),
              !automationSetupAutoHideHandled,
              store.records.contains(where: { $0.source == .smsAutomation })
        else {
            return
        }
        automationSetupCardHidden = true
        automationSetupAutoHideHandled = true
    }

    private func openHandoffPackage(at url: URL) {
        guard url.pathExtension.lowercased() == "shouxia" else { return }
        do {
            presentedSheet = .handoffReview(
                try PickupHandoffPackage.decode(contentsOf: url)
            )
        } catch let error as PickupHandoffError {
            store.showNotice(.error(error.localizedDescription))
        } catch {
            store.showNotice(.error("这个交接包无法读取，请让对方重新发送"))
        }
    }

    private enum ImageImportPhase {
        case recognizing(current: Int, total: Int)
        case saving

        var label: String {
            switch self {
            case let .recognizing(current, total):
                total == 1 ? "正在识别" : "正在识别 \(current)/\(total)"
            case .saving:
                "正在添加"
            }
        }

        var accessibilityLabel: String {
            if case let .recognizing(current, total) = self {
                return "正在识别第 \(current) 张截图，共 \(total) 张"
            }
            return label
        }
    }

    @MainActor
    private func recognizeImages(from items: [PhotosPickerItem]) async {
        defer {
            if selectedPhotos == items {
                imageImportPhase = nil
                selectedPhotos = []
            }
        }

        var candidateGroups: [[ImagePickupCandidate]] = []
        var failedImageCount = 0
        var lastRecognitionError: String?

        for (index, item) in items.enumerated() {
            guard !Task.isCancelled else { return }
            imageImportPhase = .recognizing(current: index + 1, total: items.count)
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    throw ImagePickupRecognitionError.unreadableImage
                }
                try Task.checkCancellation()
                let lines = try await imageTextRecognizer.recognize(in: data)
                try Task.checkCancellation()
                candidateGroups.append(try await recognizer.imageCandidates(lines))
            } catch is CancellationError {
                return
            } catch let error as ImagePickupRecognitionError {
                failedImageCount += 1
                lastRecognitionError = error.localizedDescription
            } catch let error as PickupImportError {
                failedImageCount += 1
                lastRecognitionError = error.localizedDescription
            } catch {
                failedImageCount += 1
            }
        }

        guard !Task.isCancelled else { return }
        let candidates = imagePickupBatchMerger.merge(candidateGroups)
        guard !candidates.isEmpty else {
            store.showNotice(
                .error(
                    lastRecognitionError
                        ?? "图片没有识别成功，请换一张再试"
                )
            )
            return
        }

        if items.count == 1, candidates.count == 1, candidates[0].isHighConfidence, candidates[0].unresolvedNotificationCount == 0 {
            imageImportPhase = .saving
            await store.importImageCandidates(
                candidates,
                defaultLocation: normalizedCommonPickupLocation
            )
        } else {
            presentedSheet = .imageReview(
                ImageImportReview(
                    candidates: candidates,
                    imageCount: items.count,
                    failedImageCount: failedImageCount
                )
            )
        }
    }

    @MainActor
    private func importClipboardIfNeeded() async {
        guard automaticClipboardImportEnabled, !isCheckingClipboard else { return }

        let pasteboard = UIPasteboard.general
        let changeCount = pasteboard.changeCount
        guard changeCount != lastProcessedPasteboardChangeCount else { return }

        isCheckingClipboard = true
        lastProcessedPasteboardChangeCount = changeCount
        defer { isCheckingClipboard = false }

        guard let text = pasteboard.string else { return }
        await store.importClipboardAutomatically(
            text,
            defaultLocation: normalizedCommonPickupLocation
        )
    }

    private var normalizedCommonPickupLocation: String? {
        let normalized = commonPickupLocation
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.isEmpty ? nil : normalized
    }

    private func persistCompletion(_ record: PickupRecord) {
        Task { await store.persistCompletion(record) }
    }

    private func iconName(for notice: PickupStore.Notice) -> String {
        switch notice {
        case .success:
            "checkmark.circle.fill"
        case .neutral:
            "info.circle.fill"
        case .error:
            "exclamationmark.triangle.fill"
        }
    }

    private func noticeColor(for notice: PickupStore.Notice) -> Color {
        switch notice {
        case .success:
            ShouxiaPalette.accentInk
        case .neutral:
            ShouxiaPalette.mutedInk
        case .error:
            ShouxiaPalette.warningInk
        }
    }
}
