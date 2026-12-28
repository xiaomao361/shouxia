import SwiftUI

struct PickupBatchView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: PickupStore
    private let initialIDs: Set<UUID>
    private let fromPickupMode: Bool
    @State private var selectedIDs: Set<UUID>
    @State private var sharing = false
    @State private var failure: String?

    init(records: [PickupRecord], store: PickupStore, fromPickupMode: Bool = false) {
        self.initialIDs = Set(records.map(\.id))
        self.store = store
        self.fromPickupMode = fromPickupMode
        let preselect = fromPickupMode && PickupRecord.hasConfirmedSharedLocation(records)
        _selectedIDs = State(initialValue: preselect ? Set(records.map(\.id)) : [])
    }

    private var records: [PickupRecord] {
        store.pendingRecords.filter { initialIDs.contains($0.id) }
    }

    var body: some View {
        let items = records
        let selected = items.filter { selectedIDs.contains($0.id) }
        let allSelected = selected.count == items.count
        let sharedLocation = PickupRecord.hasConfirmedSharedLocation(items) ? items.first?.location : nil
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 6) {
                    if let sharedLocation {
                        Text(sharedLocation)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(ShouxiaPalette.supportingInk)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, 4)
                    }
                    ForEach(items) { record in
                        Button {
                            if !selectedIDs.insert(record.id).inserted { selectedIDs.remove(record.id) }
                        } label: {
                            PickupSelectionRow(record: record, selected: selectedIDs.contains(record.id),
                                               showLocation: sharedLocation == nil)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
            .background(ShouxiaBackground())
            .transientError($failure)
            .navigationTitle(fromPickupMode ? "取件码 · \(items.count) 件" : "选择包裹")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(allSelected ? "取消全选" : "全选") {
                        selectedIDs = allSelected ? [] : Set(items.map(\.id))
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 6) {
                    if store.loadFailed {
                        Button("读取失败，点此重试") { Task { await store.load() } }
                            .frame(minHeight: 44)
                    } else if let failure {
                        Text(failure).font(.subheadline).foregroundStyle(ShouxiaPalette.warningInk)
                    }
                    Button {
                        Task {
                            failure = nil
                            if await store.completeSelection(selected) {
                                UINotificationFeedbackGenerator().notificationOccurred(.success)
                                dismiss()
                            } else {
                                failure = store.notice?.message ?? "请重新核对待取包裹"
                            }
                        }
                    } label: {
                        Text(selected.isEmpty ? "已取到" : "已取到 \(selected.count) 件")
                    }
                    .buttonStyle(ShouxiaPrimaryButtonStyle())
                    .disabled(selected.isEmpty || store.loadState != .loaded)

                    if !fromPickupMode {
                        if selected.count > PickupHandoffPackage.maximumItemCount {
                            Text("每次最多可请人帮取 \(PickupHandoffPackage.maximumItemCount) 件")
                                .font(.footnote)
                        } else {
                            Button(selected.isEmpty ? "请人帮取" : "请人帮取（\(selected.count) 件）") {
                                sharing = true
                            }
                            .frame(minHeight: 44)
                            .disabled(selected.isEmpty || store.loadState != .loaded)
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(.regularMaterial)
            }
        }
        .disabled(store.savingCompletion)
        .interactiveDismissDisabled(store.savingCompletion)
        .sheet(isPresented: $sharing, onDismiss: {
            if records.isEmpty || selectedIDs.isDisjoint(with: records.map(\.id)) { dismiss() }
        }) {
            PickupHandoffComposeView(records: selected, store: store)
        }
        .onChange(of: items) { updated in
            if updated.isEmpty && !sharing && !store.savingCompletion { dismiss() }
        }
        .presentationDetents(fromPickupMode ? [.medium, .large] : [.large])
    }
}

private struct PickupSelectionRow: View {
    let record: PickupRecord
    let selected: Bool
    let showLocation: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(selected ? ShouxiaPalette.accentInk : ShouxiaPalette.softInk)
            VStack(alignment: .leading, spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        code.fixedSize()
                        Spacer(minLength: 4)
                        brand.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 4) { code; brand }
                }
                if let summary = record.details?.summary {
                    Text(summary).font(.caption.monospacedDigit()).foregroundStyle(ShouxiaPalette.mutedInk)
                }
                if showLocation {
                    Text(record.locationDisplayName)
                        .font(.caption)
                        .foregroundStyle(ShouxiaPalette.supportingInk)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 50)
        .background(ShouxiaPalette.paper, in: RoundedRectangle(cornerRadius: 16))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var code: some View {
        Text(record.code)
            .font(.title2.weight(.bold).monospacedDigit())
            .foregroundStyle(ShouxiaPalette.ink)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel("取件码 \(record.code)")
    }

    @ViewBuilder private var brand: some View {
        if let brand = record.brandText {
            ShouxiaBrandBadge(brand: brand)
        }
    }
}
