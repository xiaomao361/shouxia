import Foundation

struct CompleteAllDrag {
    static let diameter: CGFloat = 46
    let translation: CGSize
    let travel: CGFloat

    var offset: CGFloat { min(travel, max(0, translation.width)) }
    var ready: Bool {
        travel > 0 && offset >= travel * 0.84 && abs(translation.height) < Self.diameter * 1.5
    }
}

#if os(iOS)
import SwiftUI

/// A distinct drag target keeps scrolling and individual card swipes independent.
struct CompleteAllSlider: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var drag = CGSize.zero
    let records: [PickupRecord]
    let onComplete: ([PickupRecord]) -> Void

    private let diameter = CompleteAllDrag.diameter
    private var scope: String { PickupRecord.completionScope(records) }

    var body: some View {
        VStack(spacing: 2) {
            Text("右滑全部取到 · \(records.count) 件")
                .font(.headline)
                .foregroundStyle(ShouxiaPalette.ink)
            if !scope.isEmpty {
                Text(scope)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(ShouxiaPalette.supportingInk)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, diameter + 6)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: diameter + 10)
        .opacity(max(0, 1 - max(0, drag.width) / 100))
        .overlay {
            GeometryReader { proxy in
                let travel = max(1, proxy.size.width - diameter - 10)
                let progress = CompleteAllDrag(translation: drag, travel: travel)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(ShouxiaPalette.breeze.opacity(0.38))
                        .frame(width: diameter + progress.offset, height: diameter)
                    Image(systemName: progress.ready ? "checkmark" : "arrow.right")
                        .font(.title3.bold())
                        .foregroundStyle(ShouxiaPalette.actionInk)
                        .frame(width: diameter, height: diameter)
                        .background(ShouxiaPalette.breeze, in: Circle())
                        .contentShape(Circle())
                        .gesture(
                            DragGesture(minimumDistance: 8, coordinateSpace: .global)
                                .updating($drag) { value, state, _ in
                                    state = value.translation
                                }
                                .onEnded { value in
                                    guard CompleteAllDrag(translation: value.translation, travel: travel).ready else { return }
                                    onComplete(records)
                                }
                        )
                        .offset(x: progress.offset)
                }
                .frame(maxHeight: .infinity)
                .padding(.horizontal, 5)
                .animation(reduceMotion || drag != .zero ? nil : ShouxiaMotion.settle, value: drag)
            }
        }
        .background(ShouxiaPalette.paper, in: Capsule())
        .overlay(Capsule().stroke(ShouxiaPalette.line, lineWidth: 1))
        .shadow(color: ShouxiaPalette.shadow.opacity(0.10), radius: 14, y: 5)
        .padding(.horizontal, 18)
        .padding(.bottom, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("全部 \(records.count) 件标记为已取到")
        .accessibilityValue(scope)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onComplete(records) }
    }
}
#endif

#if DEBUG && os(iOS)
#Preview {
    let examples = ["东门驿站", "西门驿站", "东门驿站"].enumerated().map { i, place in
        PickupRecord(id: UUID(), rawText: "", code: "8-302\(i)", location: place,
                     platform: nil, createdAt: Date(), source: .paste, fingerprint: "sample-\(i)",
                     locationSource: .recognized, completedAt: nil, archivedAt: nil)
    }
    VStack(spacing: 16) {
        CompleteAllSlider(records: examples) { _ in }
        CompleteAllSlider(records: examples) { _ in }
            .environment(\.dynamicTypeSize, .accessibility1)
    }
    .background(ShouxiaBackground())
}
#endif
