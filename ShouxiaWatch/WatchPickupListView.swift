import SwiftUI

struct WatchPickupListView: View {
    @ObservedObject var store: WatchPickupStore
    @Binding var deepLinkRequest: WatchDeepLinkRequest?
    @State private var navigationPath: [WatchPickupItem] = []
    @State private var itemPendingConfirmation: WatchPickupItem?

    var body: some View {
        NavigationStack(path: $navigationPath) {
            Group {
                if store.pendingItems.isEmpty {
                    emptyContent
                } else {
                    pickupList
                }
            }
            .navigationTitle(navigationTitle)
            .navigationDestination(for: WatchPickupItem.self) { item in
                WatchPickupDetailView(item: item, store: store)
            }
            .onAppear {
                handleDeepLink(deepLinkRequest)
            }
            .onChange(of: deepLinkRequest) { request in
                handleDeepLink(request)
            }
            .confirmationDialog(
                "确认已取到？",
                isPresented: Binding(
                    get: { itemPendingConfirmation != nil },
                    set: { if !$0 { itemPendingConfirmation = nil } }
                ),
                titleVisibility: .visible,
                presenting: itemPendingConfirmation
            ) { item in
                Button("确认已取") {
                    store.markCompleted(item)
                    itemPendingConfirmation = nil
                }
                Button("取消", role: .cancel) {
                    itemPendingConfirmation = nil
                }
            } message: { item in
                Text("\(item.code)\n\(item.location)")
            }
        }
    }

    private var navigationTitle: String {
        store.pendingItems.isEmpty ? "收下" : "待取 \(store.pendingItems.count)"
    }

    private func handleDeepLink(_ request: WatchDeepLinkRequest?) {
        guard let request else { return }
        if let recordID = request.recordID,
           let target = store.pendingItems.first(where: { $0.id == recordID }) {
            navigationPath = [target]
        } else {
            navigationPath = []
        }
        deepLinkRequest = nil
    }

    private var pickupList: some View {
        List {
            if let notice = store.notice {
                noticeRow(notice)
            } else if shouldShowTopStatusBanner {
                syncBannerRow
            }

            Section {
                ForEach(store.pendingItems) { item in
                    NavigationLink(value: item) {
                        WatchPickupRow(item: item)
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10))
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button {
                            itemPendingConfirmation = item
                        } label: {
                            Label("已取", systemImage: "checkmark.circle.fill")
                        }
                        .tint(WatchTheme.breeze)
                    }
                }
            }

            Section {
                footerControls
            }
        }
        .listStyle(.carousel)
    }

    private var emptyContent: some View {
        ScrollView {
            VStack(spacing: 10) {
                if let notice = store.notice {
                    noticeCard(notice)
                }

                switch store.syncPhase {
                case .neverSynced:
                    if store.connectionState == .connecting {
                        ProgressView()
                        Text("正在连接 iPhone…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Image(systemName: "iphone.and.arrow.forward")
                            .font(.title2)
                            .foregroundStyle(WatchTheme.accentInk)
                            .accessibilityHidden(true)
                        Text("等待同步")
                            .font(.headline)
                        Text("打开 iPhone 上的「收下」即可同步待取包裹")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("立即同步") {
                            store.refresh()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(WatchTheme.breeze)
                    }

                case .syncing:
                    ProgressView()
                    Text("正在同步…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                case .sourceUnavailable:
                    Image(systemName: "exclamationmark.triangle")
                        .font(.title2)
                        .foregroundStyle(WatchTheme.warning)
                        .accessibilityHidden(true)
                    Text("暂无法读取")
                        .font(.headline)
                    Text("请在 iPhone 上打开「收下」检查本地数据")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("重新同步") {
                        store.refresh()
                    }
                    .buttonStyle(.bordered)

                case .synced, .offlineCached, .pendingUpload, .failed:
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(WatchTheme.accentInk)
                        .accessibilityHidden(true)
                    Text("暂无待取包裹")
                        .font(.headline)

                    if store.showsPendingSyncIndicator && store.pendingOperationCount > 0 {
                        Text("待同步 \(store.pendingOperationCount) 项 · 稍后自动同步")
                            .font(.caption2)
                            .foregroundStyle(WatchTheme.warning)
                            .multilineTextAlignment(.center)
                    } else if store.completedCount > 0 || store.handedOffCount > 0 {
                        Text(statusSummaryText)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }

                    syncFooterLine

                    HStack(spacing: 8) {
                        Button {
                            if store.pendingOperationCount > 0 {
                                store.retryPendingOperations()
                            } else {
                                store.refresh()
                            }
                        } label: {
                            if store.isRefreshing {
                                HStack(spacing: 6) {
                                    ProgressView()
                                    Text("同步中…")
                                }
                            } else {
                                Text(store.showsPendingSyncIndicator && store.pendingOperationCount > 0 ? "重试同步" : "刷新")
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(store.isRefreshing)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
        }
    }

    private var statusSummaryText: String {
        var parts: [String] = []
        if store.completedCount > 0 {
            parts.append("已取 \(store.completedCount)")
        }
        if store.handedOffCount > 0 {
            parts.append("已交接 \(store.handedOffCount)")
        }
        return parts.joined(separator: " · ")
    }

    private var shouldShowTopStatusBanner: Bool {
        switch store.syncPhase {
        case .failed:
            true
        case .neverSynced, .syncing, .synced, .offlineCached, .pendingUpload, .sourceUnavailable:
            false
        }
    }

    @ViewBuilder
    private var syncBannerRow: some View {
        switch store.syncPhase {
        case let .failed(message, _):
            Button {
                if store.pendingOperationCount > 0 {
                    store.retryPendingOperations()
                } else {
                    store.refresh()
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Label("保存未完成", systemImage: "exclamationmark.circle")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(WatchTheme.warning)
                    Text("\(message) · 点按重试")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .listRowBackground(WatchTheme.warning.opacity(0.14))

        default:
            EmptyView()
        }
    }

    private func noticeRow(_ notice: WatchStatusNotice) -> some View {
        Button {
            store.dismissNotice()
        } label: {
            noticeLabel(notice)
        }
        .listRowBackground(noticeBackground(notice))
    }

    private func noticeCard(_ notice: WatchStatusNotice) -> some View {
        Button {
            store.dismissNotice()
        } label: {
            noticeLabel(notice)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(noticeBackground(notice), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func noticeLabel(_ notice: WatchStatusNotice) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: noticeIcon(notice.tone))
                .font(.caption2)
                .foregroundStyle(noticeColor(notice.tone))
            Text(notice.message)
                .font(.caption2)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func noticeIcon(_ tone: WatchStatusNotice.Tone) -> String {
        switch tone {
        case .info: "info.circle"
        case .conflict: "exclamationmark.triangle"
        case .error: "exclamationmark.circle"
        }
    }

    private func noticeColor(_ tone: WatchStatusNotice.Tone) -> Color {
        switch tone {
        case .info: WatchTheme.accentInk
        case .conflict, .error: WatchTheme.warning
        }
    }

    private func noticeBackground(_ notice: WatchStatusNotice) -> Color {
        switch notice.tone {
        case .info: WatchTheme.breeze.opacity(0.16)
        case .conflict, .error: WatchTheme.warning.opacity(0.16)
        }
    }

    private var footerControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            syncFooterLine

            HStack(spacing: 6) {
                Button {
                    store.toggleSortOrder()
                } label: {
                    Label(store.sortOrder.shortLabel, systemImage: "arrow.up.arrow.down")
                        .font(.caption2)
                }
                .buttonStyle(.bordered)

                Button {
                    if store.pendingOperationCount > 0 {
                        store.retryPendingOperations()
                    } else {
                        store.refresh()
                    }
                } label: {
                    if store.isRefreshing {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption2)
                    }
                }
                .buttonStyle(.bordered)
                .disabled(store.isRefreshing)
                .accessibilityLabel("刷新同步")
            }
        }
        .listRowBackground(Color.clear)
    }

    @ViewBuilder
    private var syncFooterLine: some View {
        if store.showsPendingSyncIndicator && store.pendingOperationCount > 0 {
            Button {
                store.retryPendingOperations()
            } label: {
                HStack(spacing: 4) {
                    Circle()
                        .fill(WatchTheme.warning)
                        .frame(width: 5, height: 5)
                    Text("待同步 \(store.pendingOperationCount) 项")
                    Text("·")
                    Text(store.connectionState.isReachable ? "点按重试" : "离线排队")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        } else if let lastSyncedAt = store.lastSyncedAt {
            HStack(spacing: 4) {
                Circle()
                    .fill(store.connectionState.isReachable ? WatchTheme.accentInk : Color.secondary)
                    .frame(width: 5, height: 5)
                Text(store.connectionState.isReachable ? "已同步" : "离线缓存")
                Text("·")
                Text(lastSyncedAt, style: .time)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }
}

private struct WatchPickupRow: View {
    let item: WatchPickupItem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Circle()
                    .fill(WatchTheme.accent(for: item.platformKey))
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)

                Text(item.code)
                    .font(.system(.title3, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .lineLimit(WatchCodeFormatter.isLongCode(item.code) ? 2 : 1)
                    .minimumScaleFactor(0.75)
                    .foregroundStyle(.primary)
            }

            Text(item.location)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)

            HStack(spacing: 4) {
                if let brand = item.brandLabel {
                    Text(brand)
                        .lineLimit(1)
                    Text("·")
                }
                Text(item.createdAt, style: .relative)
                    .lineLimit(1)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("取件码 \(item.code)，\(item.location)")
    }
}
