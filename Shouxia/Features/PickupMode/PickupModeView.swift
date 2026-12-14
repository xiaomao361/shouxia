import SwiftUI
import UIKit

struct PickupModeView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    @ObservedObject var store: PickupStore
    let onComplete: (PickupRecord) -> Void
    let groupRecordIDs: [UUID]
    @State private var selectedRecordID: UUID
    @State private var editTarget: EditTarget?
    @State private var showingBatch = false

    private struct EditTarget: Identifiable {
        let record: PickupRecord
        let initialField: PickupRecordEditView.Field
        var id: UUID { record.id }
    }

    init(
        store: PickupStore,
        records: [PickupRecord],
        initialRecordID: UUID,
        onComplete: @escaping (PickupRecord) -> Void
    ) {
        self.store = store
        self.onComplete = onComplete
        groupRecordIDs = records.map(\.id)
        _selectedRecordID = State(initialValue: initialRecordID)
    }

    private var records: [PickupRecord] {
        groupRecordIDs.compactMap { id in
            store.pendingRecords.first { $0.id == id }
        }
    }

    private var selectedRecord: PickupRecord? {
        records.first { $0.id == selectedRecordID } ?? records.first
    }

    private var selectedIndex: Int {
        records.firstIndex { $0.id == selectedRecordID } ?? 0
    }

    var body: some View {
        ZStack {
            ShouxiaBackground()

            VStack(spacing: 0) {
                topBar

                TabView(selection: $selectedRecordID) {
                    ForEach(records) { record in
                        PickupCodePage(
                            record: record,
                            onEditLocation: { editTarget = EditTarget(record: record, initialField: .location) }
                        )
                            .tag(record.id)
                            .padding(.horizontal, 20)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .animation(
                    reduceMotion ? nil : ShouxiaMotion.settle,
                    value: selectedRecordID
                )

                bottomControls
            }
            .padding(.bottom, 18)
        }
        .tint(ShouxiaPalette.ink)
        .disabled(store.savingCompletion)
        .sheet(isPresented: $showingBatch, onDismiss: {
            if records.isEmpty {
                dismiss()
            } else if let current = selectedRecord {
                selectedRecordID = current.id
            }
        }) {
            PickupBatchView(records: records, store: store, fromPickupMode: true)
        }
        .sheet(item: $editTarget) { target in
            PickupRecordEditView(record: target.record, store: store, initialField: target.initialField)
                .presentationDetents([.medium, .large])
        }
    }

    private var topBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("取件台")
                    .font(.title3.weight(.semibold))
                    .shouxiaRoundedFont()
                    .foregroundStyle(ShouxiaPalette.ink)

                Text(PickupRecord.groupDescription(for: records))
                    .font(.caption)
                    .foregroundStyle(ShouxiaPalette.supportingInk)
            }

            Spacer()

            if let selectedRecord {
                Button {
                    editTarget = EditTarget(record: selectedRecord, initialField: .code)
                } label: {
                    Image(systemName: "pencil")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(ShouxiaPalette.ink)
                        .frame(width: 44, height: 44)
                        .background(ShouxiaPalette.paper.opacity(0.94), in: Circle())
                        .overlay {
                            Circle()
                                .stroke(ShouxiaPalette.cardHighlight, lineWidth: 1)
                        }
                }
                .accessibilityLabel("更正取件信息")
                .accessibilityHint("修改当前包裹的取件码或地点")
            }

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(ShouxiaPalette.ink)
                    .frame(width: 44, height: 44)
                    .background(ShouxiaPalette.paper.opacity(0.94), in: Circle())
                    .overlay {
                        Circle()
                            .stroke(ShouxiaPalette.cardHighlight, lineWidth: 1)
                    }
            }
            .accessibilityLabel("关闭大字取件模式")
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
    }

    private var bottomControls: some View {
        VStack(spacing: 12) {
            pageStatus

            Button {
                completeSelectedRecord()
            } label: {
                Label("已取到", systemImage: "shippingbox.fill")
            }
            .buttonStyle(ShouxiaPrimaryButtonStyle())
            .disabled(selectedRecord == nil)
            .accessibilityHint(
                records.count > 1
                    ? "完成当前包裹并显示这一组的下一件"
                    : "完成当前包裹并返回待取列表"
            )

            if records.count > 1 {
                Button("查看全部 \(records.count) 件") { showingBatch = true }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
            }

            completionFeedback
        }
        .padding(.horizontal, 20)
    }

    @ViewBuilder
    private var completionFeedback: some View {
        if let lastCompleted = store.lastCompleted {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(ShouxiaPalette.accentInk)
                Text(store.completionLabel)
                    .font(.subheadline.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("撤销") {
                    undoLastCompletion(lastCompleted)
                }
                .font(.subheadline.weight(.bold))
                .foregroundStyle(ShouxiaPalette.ink)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(ShouxiaPalette.paper, in: Capsule())
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .foregroundStyle(ShouxiaPalette.ink)
            .background(
                ShouxiaPalette.skyWash,
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
            .accessibilityElement(children: .contain)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
        } else if records.count <= 1 {
            Color.clear
                .frame(height: 44)
                .accessibilityHidden(true)
        }
    }

    private var pageStatus: some View {
        VStack(spacing: 9) {
            if records.count > 1 {
                if records.count <= 7 {
                    HStack(spacing: 7) {
                        ForEach(records) { record in
                            Capsule()
                                .fill(
                                    record.id == selectedRecordID
                                        ? ShouxiaPalette.apricot
                                        : ShouxiaPalette.softInk.opacity(0.22)
                                )
                                .frame(
                                    width: record.id == selectedRecordID ? 22 : 7,
                                    height: 7
                                )
                        }
                    }
                    .animation(
                        reduceMotion ? nil : ShouxiaMotion.threshold,
                        value: selectedRecordID
                    )
                }

                Text("第 \(selectedIndex + 1) 个，共 \(records.count) 个 · 左右滑动切换")
                    .font(.caption)
                    .foregroundStyle(ShouxiaPalette.supportingInk)
            } else {
                Text("长按取件码可以复制")
                    .font(.caption)
                    .foregroundStyle(ShouxiaPalette.supportingInk)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(minHeight: 46)
    }

    private func completeSelectedRecord() {
        guard let record = selectedRecord else { return }
        let currentRecords = records
        let currentIndex = currentRecords.firstIndex { $0.id == record.id } ?? 0
        let remaining = currentRecords.filter { $0.id != record.id }
        let nextRecord = currentRecords.count > 1
            ? currentRecords[(currentIndex + 1) % currentRecords.count]
            : nil

        if let nextRecord {
            withAnimation(reduceMotion ? nil : ShouxiaMotion.settle) {
                selectedRecordID = nextRecord.id
            }
        }

        UINotificationFeedbackGenerator().notificationOccurred(.success)
        onComplete(record)

        if remaining.isEmpty {
            if reduceMotion {
                dismiss()
            } else {
                Task {
                    try? await Task.sleep(for: .milliseconds(260))
                    dismiss()
                }
            }
        }
    }

    private func undoLastCompletion(_ record: PickupRecord) {
        Task {
            await store.undoLastCompletion()
            guard store.pendingRecords.contains(where: { $0.id == record.id }) else {
                return
            }
            withAnimation(reduceMotion ? nil : ShouxiaMotion.settle) {
                selectedRecordID = record.id
            }
            UISelectionFeedbackGenerator().selectionChanged()
        }
    }
}
