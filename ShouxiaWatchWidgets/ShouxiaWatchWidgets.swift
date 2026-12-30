import SwiftUI
import WidgetKit

struct WatchPickupWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WatchWidgetSnapshot
}

private enum WatchPickupWidgetLoader {
    static func currentEntry(at date: Date = Date()) -> WatchPickupWidgetEntry {
        guard let url = WatchWidgetSnapshotFile.sharedFileURL() else {
            return WatchPickupWidgetEntry(date: date, snapshot: .unavailable(at: date))
        }
        do {
            let snapshot = try WatchWidgetSnapshotFile.read(from: url)
            return WatchPickupWidgetEntry(date: date, snapshot: snapshot)
        } catch CocoaError.fileReadNoSuchFile {
            return WatchPickupWidgetEntry(date: date, snapshot: .waitingForSync(at: date))
        } catch {
            return WatchPickupWidgetEntry(date: date, snapshot: .unavailable(at: date))
        }
    }
}

struct WatchPickupWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> WatchPickupWidgetEntry {
        WatchPickupWidgetEntry(date: Date(), snapshot: .preview)
    }

    func getSnapshot(in context: Context, completion: @escaping (WatchPickupWidgetEntry) -> Void) {
        if context.isPreview {
            completion(WatchPickupWidgetEntry(date: Date(), snapshot: .preview))
            return
        }
        completion(WatchPickupWidgetLoader.currentEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WatchPickupWidgetEntry>) -> Void) {
        let entry = WatchPickupWidgetLoader.currentEntry()
        // Active refreshes are triggered immediately by `WatchWidgetPublisher` on local/sync updates;
        // keep a calm passive refresh cadence and avoid aggressive Smart Stack relevance inflation.
        let nextRefresh = Date().addingTimeInterval(60 * 60)
        completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
    }
}

struct WatchPickupWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: WatchPickupWidgetEntry

    private var snapshot: WatchWidgetSnapshot { entry.snapshot }

    private var targetURL: URL {
        if family == .accessoryRectangular,
           snapshot.hasSynced,
           snapshot.isAvailable,
           let primary = snapshot.primaryItem {
            return WatchWidgetLink.url(id: primary.id)
        }
        return WatchWidgetLink.url()
    }

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                circularView
            case .accessoryCorner:
                cornerView
            case .accessoryInline:
                inlineView
            case .accessoryRectangular:
                rectangularView
            default:
                rectangularView
            }
        }
        .widgetURL(targetURL)
        .modifier(WatchWidgetBackground())
    }

    private var statusSymbol: String {
        if !snapshot.isAvailable {
            return "exclamationmark.triangle"
        }
        return snapshot.hasSynced && snapshot.pendingCount > 0 ? "shippingbox.fill" : "shippingbox"
    }

    private var circularText: String {
        if !snapshot.isAvailable { return "!" }
        if !snapshot.hasSynced { return "–" }
        return "\(snapshot.pendingCount)"
    }

    private var cornerLabelText: String {
        if !snapshot.isAvailable { return "待更新" }
        if !snapshot.hasSynced { return "待同步" }
        return snapshot.pendingCount > 0 ? "待取 \(snapshot.pendingCount) 件" : "暂无待取"
    }

    private var inlineText: String {
        if !snapshot.isAvailable { return "收下 · 待更新" }
        if !snapshot.hasSynced { return "收下 · 等待同步" }
        return snapshot.pendingCount > 0 ? "待取 \(snapshot.pendingCount) 件" : "暂无待取"
    }

    private var accessibilitySummary: String {
        if !snapshot.isAvailable { return "收下暂时无法读取，打开检查" }
        if !snapshot.hasSynced { return "收下等待与手机同步" }
        if snapshot.pendingCount == 0 { return "收下暂无待取包裹" }
        if let primary = snapshot.primaryItem, family == .accessoryRectangular {
            return "待取 \(snapshot.pendingCount) 件，取件码 \(primary.code)，\(primary.location)"
        }
        return "待取 \(snapshot.pendingCount) 件"
    }

    private var circularView: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 1) {
                Image(systemName: statusSymbol)
                    .font(.caption2)
                    .foregroundStyle(snapshot.pendingCount > 0 ? WatchTheme.accentInk : .secondary)
                    .widgetAccentable()
                Text(circularText)
                    .font(.system(.headline, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }

    private var cornerView: some View {
        Image(systemName: statusSymbol)
            .font(.title3)
            .foregroundStyle(snapshot.pendingCount > 0 ? WatchTheme.accentInk : .primary)
            .widgetAccentable()
            .widgetLabel {
                Text(cornerLabelText)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilitySummary)
    }

    private var inlineView: some View {
        Label(inlineText, systemImage: statusSymbol)
            .accessibilityLabel(accessibilitySummary)
    }

    private var rectangularView: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: statusSymbol)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(snapshot.isAvailable ? WatchTheme.accentInk : WatchTheme.warning)
                    .widgetAccentable()
                Text(rectangularHeader)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(snapshot.isAvailable ? WatchTheme.accentInk : WatchTheme.warning)
                    .widgetAccentable()
                    .lineLimit(1)
                Spacer(minLength: 2)
                if let badge = rectangularTrailingBadge {
                    Text(badge)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            if !snapshot.isAvailable {
                Text("暂时无法读取")
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                Text("轻点打开收下检查")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if !snapshot.hasSynced {
                Text("等待同步")
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                Text("轻点打开同步待取包裹")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if let primary = snapshot.primaryItem {
                WatchWidgetCodeText(code: primary.code)
                Text(primary.location)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .privacySensitive()
            } else {
                Text("暂无待取包裹")
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                if snapshot.pendingSyncCount > 0 {
                    Text("待同步 \(snapshot.pendingSyncCount) 项")
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.warning)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }

    private var rectangularHeader: String {
        if !snapshot.isAvailable { return "收下" }
        if !snapshot.hasSynced { return "收下" }
        return snapshot.pendingCount > 0 ? "待取 \(snapshot.pendingCount) 件" : "收下"
    }

    private var rectangularTrailingBadge: String? {
        guard snapshot.isAvailable, snapshot.hasSynced, snapshot.pendingCount > 0 else { return nil }
        if snapshot.pendingCount > 1 {
            return "还有 \(snapshot.pendingCount - 1) 件"
        }
        if snapshot.pendingSyncCount > 0 {
            return "待同步"
        }
        return nil
    }
}

/// Never silently truncate pickup code digits on the compact watch card.
private struct WatchWidgetCodeText: View {
    let code: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(code)
                .font(.system(.headline, design: .rounded).weight(.bold))
                .monospacedDigit()
                .fixedSize()
            Text(code)
                .font(.system(.footnote, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .fixedSize()
            Text("轻点查看取件码")
                .font(.caption)
        }
        .privacySensitive()
    }
}

private struct WatchWidgetBackground: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(watchOS 10.0, *) {
            content.containerBackground(.clear, for: .widget)
        } else {
            content
        }
    }
}

struct WatchPickupWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WatchWidgetKind.pickup, provider: WatchPickupWidgetProvider()) { entry in
            WatchPickupWidgetView(entry: entry)
        }
        .configurationDisplayName("待取包裹")
        .description("在表盘或小组件列表中查看待取件数，轻点打开取件码。")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline, .accessoryRectangular])
    }
}

@main
struct ShouxiaWatchWidgets: WidgetBundle {
    var body: some Widget {
        WatchPickupWidget()
    }
}

private extension WatchWidgetSnapshot {
    static var preview: Self {
        Self(
            version: schemaVersion,
            updatedAt: .now,
            hasSynced: true,
            isAvailable: true,
            pendingCount: 2,
            pendingSyncCount: 0,
            items: [
                Item(
                    id: UUID(),
                    code: "3-2-4012",
                    location: "北门菜鸟驿站",
                    platformKey: "菜鸟",
                    usesCommonLocation: false
                ),
                Item(
                    id: UUID(),
                    code: "829146",
                    location: "东门丰巢柜",
                    platformKey: "丰巢",
                    usesCommonLocation: false
                ),
            ]
        )
    }
}

@available(watchOS 10.0, *)
#Preview("圆形计数", as: .accessoryCircular) {
    WatchPickupWidget()
} timeline: {
    WatchPickupWidgetEntry(date: .now, snapshot: .preview)
}

@available(watchOS 10.0, *)
#Preview("表盘边角", as: .accessoryCorner) {
    WatchPickupWidget()
} timeline: {
    WatchPickupWidgetEntry(date: .now, snapshot: .preview)
}

@available(watchOS 10.0, *)
#Preview("智能叠放卡片", as: .accessoryRectangular) {
    WatchPickupWidget()
} timeline: {
    WatchPickupWidgetEntry(date: .now, snapshot: .preview)
}
