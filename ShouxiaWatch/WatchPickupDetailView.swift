import SwiftUI

struct WatchPickupDetailView: View {
    let item: WatchPickupItem
    @ObservedObject var store: WatchPickupStore

    @Environment(\.dismiss) private var dismiss
    @State private var showConfirmComplete = false

    private var codeLines: [String] {
        WatchCodeFormatter.displayLines(for: item.code)
    }

    private var codeFontSize: CGFloat {
        if codeLines.count > 1 {
            return 24
        }
        if item.code.count <= 6 {
            return 34
        }
        return 27
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                codeCard
                completeButton
                detailsCard
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 12)
        }
        .navigationTitle("取件码")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "确认已取到？",
            isPresented: $showConfirmComplete,
            titleVisibility: .visible
        ) {
            Button("确认已取") {
                store.markCompleted(item)
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("\(item.code)\n\(item.location)")
        }
        .onChange(of: store.pendingItems) { _ in
            if !store.containsPendingItem(id: item.id) {
                dismiss()
            }
        }
    }

    private var codeCard: some View {
        VStack(spacing: 6) {
            HStack(spacing: 5) {
                Circle()
                    .fill(WatchTheme.accent(for: item.platformKey))
                    .frame(width: 6, height: 6)
                Text("待取 · 取件码")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 2) {
                ForEach(Array(codeLines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: codeFontSize, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .foregroundStyle(.primary)
                }
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("取件码 \(item.code)")

            Text(item.location)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity)
        .background(WatchTheme.cardSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var detailsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            detailRow(icon: "mappin.and.ellipse", title: "取件点", value: item.location)

            if item.usesCommonLocation {
                Label("来自常用取件点", systemImage: "house")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.accentInk)
            }

            if let brand = item.brandLabel {
                detailRow(icon: "shippingbox", title: "快递 / 服务", value: brand)
            }

            detailRow(
                icon: "clock",
                title: "入库时间",
                value: item.createdAt.formatted(date: .abbreviated, time: .shortened)
            )
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WatchTheme.cardSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func detailRow(icon: String, title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: icon)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var completeButton: some View {
        Button {
            showConfirmComplete = true
        } label: {
            Label("标记已取", systemImage: "checkmark.circle.fill")
                .font(.headline)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(WatchTheme.breeze)
        .accessibilityHint("轻点后需二次确认")
    }
}
