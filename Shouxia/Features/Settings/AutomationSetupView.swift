import SwiftUI
import UIKit

struct AutomationSetupView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("automationSetupCardHidden") private var automationSetupCardHidden = false
    @State private var selectedPlayback: AutomationTutorialPlayback?
    @StateObject private var triggerPlayback = AutomationTutorialPlayback(tutorial: .smsTrigger)
    @StateObject private var manualPlayback = AutomationTutorialPlayback(tutorial: .manualCreation)
    @StateObject private var keywordsPlayback = AutomationTutorialPlayback(tutorial: .smsKeywords)

    private let flow = SMSAutomationFlow.current
    private var usesInlineAutomation: Bool { flow == .inlineAutomation }
    private var showsVideoTutorials: Bool {
        AutomationTutorial.isAvailableOnCurrentSystem
    }
    private var installHeadingLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 8))
    }
    private var troubleshooting: String {
        if usesInlineAutomation {
            return "检查短信里有没有已开启的关键词。多个词同时命中时，快捷指令可能运行多次。"
        }
        return "检查短信里有没有“取件”，以及自动化是否运行了“收下自动收码”。"
    }

    var body: some View {
        NavigationStack {
            ZStack {
                ShouxiaBackground()

                ScrollView {
                    VStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 12) {
                            installHeadingLayout {
                                Text("1. 添加快捷指令")
                                    .font(.headline)
                                if showsVideoTutorials && usesInlineAutomation {
                                    if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                                    AutomationTutorialButton(tutorial: .smsKeywords) {
                                        selectedPlayback = keywordsPlayback
                                    }
                                    .layoutPriority(1)
                                }
                            }
                            ShortcutInstallOptions(flow: flow)
                            Text("已能收码就不用重设。更换前请停用旧自动化。")
                                .font(.caption)
                                .foregroundStyle(ShouxiaPalette.mutedInk)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(18)
                        .background(ShouxiaPalette.paper, in: RoundedRectangle(cornerRadius: 22))

                        VStack(alignment: .leading, spacing: 12) {
                            Text(usesInlineAutomation ? "2. 开启关键词" : "2. 新建短信自动化")
                                .font(.headline)
                            if usesInlineAutomation {
                                ShortcutActivationGuide(triggerInstruction: flow.setupInstruction)
                            } else {
                                Text(flow.setupInstruction)
                                    .font(.subheadline)
                                    .foregroundStyle(ShouxiaPalette.mutedInk)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Button {
                                if let url = flow.settingsURL { openURL(url) }
                            } label: {
                                Label(usesInlineAutomation ? "去设置关键词" : "打开快捷指令",
                                      systemImage: "arrow.up.forward.app")
                            }
                            .buttonStyle(ShouxiaSecondaryButtonStyle())
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(18)
                        .background(ShouxiaPalette.paper, in: RoundedRectangle(cornerRadius: 22))
                        .foregroundStyle(ShouxiaPalette.ink)

                        DisclosureGroup(flow.requiresConfirmation ? "确认后没有添加？" : "没有自动收码？") {
                            Text(troubleshooting)
                                .font(.subheadline)
                                .foregroundStyle(ShouxiaPalette.mutedInk)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 8)
                        }
                        .padding(.horizontal, 4)

                        DisclosureGroup("手动创建快捷指令") {
                            if showsVideoTutorials {
                                AutomationTutorialCard(tutorial: .manualCreation) {
                                    selectedPlayback = manualPlayback
                                }
                                .padding(.top, 12)
                                .padding(.bottom, 8)
                            }
                            AutomationSetupSection(
                                eyebrow: "手动设置",
                                title: "先创建两个操作",
                                steps: [
                                    AutomationSetupStepContent(
                                        title: "新建“收下自动收码”",
                                        detail: "新建快捷指令，命名为“收下自动收码”。"
                                    ),
                                    AutomationSetupStepContent(
                                        title: "获取短信文字",
                                        detail: "添加“获取文本”，输入选“快捷指令输入”。"
                                    ),
                                    AutomationSetupStepContent(
                                        title: "保存到收下",
                                        detail: "添加“保存取件短信”，“短信内容”选上一步的“文本”，然后保存。"
                                    ),
                                ]
                            )
                            if usesInlineAutomation {
                                AutomationSetupSection(
                                    eyebrow: "手动设置",
                                    title: "再添加短信条件",
                                    tutorial: showsVideoTutorials ? .smsTrigger : nil,
                                    playTutorial: { selectedPlayback = triggerPlayback },
                                    startingNumber: 4,
                                    steps: [AutomationSetupStepContent(
                                        title: "在“自动化”中选“信息”",
                                        detail: "将条件设为“信息包含取件”，发件人不限，确认启用。要增加“包裹”等词，每个词单独添加一个触发器。"
                                    )]
                                )
                            } else {
                                Text("保存后，按上面的第 2 步新建短信自动化。")
                            }
                        }
                        .font(.subheadline)
                        .padding(.horizontal, 4)

                        Text("支持短信和 iMessage，不读取历史消息。")
                            .font(.caption)
                            .foregroundStyle(ShouxiaPalette.softInk)
                            .multilineTextAlignment(.center)

                        Button {
                            automationSetupCardHidden = true
                            dismiss()
                        } label: {
                            Text("隐藏首页入口")
                        }
                        .font(.subheadline)
                        .frame(minHeight: 44)
                    }
                    .frame(maxWidth: 560)
                    .padding(.top, 12)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 30)
                }
                .scrollIndicators(.hidden)
            }
            .navigationTitle("短信自动收码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
        }
        .tint(ShouxiaPalette.mutedInk)
        .shouxiaRoundedFont()
        .fullScreenCover(item: $selectedPlayback) { playback in
            AutomationTutorialPlayerView(
                tutorial: playback.tutorial,
                playback: playback
            )
        }
    }
}

private struct AutomationSetupStepContent {
    let title: String
    let detail: String
}

private struct AutomationSetupSection: View {
    let eyebrow: String
    let title: String
    var tutorial: AutomationTutorial? = nil
    var playTutorial: () -> Void = {}
    var startingNumber = 1
    let steps: [AutomationSetupStepContent]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(eyebrow)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ShouxiaPalette.accentInk)
                Text(title)
                    .font(.headline)
                    .foregroundStyle(ShouxiaPalette.ink)
            }
            .padding(.horizontal, 16)
            .padding(.top, 17)
            .padding(.bottom, 8)

            if let tutorial {
                AutomationTutorialCard(tutorial: tutorial, play: playTutorial)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }

            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                if index > 0 {
                    AutomationSetupDivider()
                }
                AutomationSetupStep(
                    number: startingNumber + index,
                    title: step.title,
                    detail: step.detail
                )
            }
        }
        .background(
            ShouxiaPalette.paper.opacity(0.94),
            in: RoundedRectangle(cornerRadius: 26, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .stroke(ShouxiaPalette.cardHighlight, lineWidth: 1)
        }
    }
}

private struct AutomationSetupStep: View {
    let number: Int
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .foregroundStyle(ShouxiaPalette.ink)
                .frame(width: 30, height: 30)
                .background(ShouxiaPalette.breeze.opacity(0.76), in: Circle())

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ShouxiaPalette.ink)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(ShouxiaPalette.mutedInk)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 17)
        .accessibilityElement(children: .combine)
    }
}

private struct AutomationSetupDivider: View {
    var body: some View {
        Rectangle()
            .fill(ShouxiaPalette.line)
            .frame(height: 1)
            .padding(.leading, 60)
    }
}

private struct ShortcutInstallOptions: View {
    let flow: SMSAutomationFlow
    @State private var showBackup = false
    @State private var exporting = false
    @Environment(\.openURL) private var openURL
    @State private var failedToOpen = false

    var body: some View {
        if let link = flow.templateURL {
            Button {
                openURL(link) { accepted in
                    failedToOpen = !accepted
                    if !accepted { showBackup = true }
                }
            } label: {
                Label("从 iCloud 添加", systemImage: "icloud.and.arrow.down")
            }
            .buttonStyle(ShouxiaPrimaryButtonStyle())
            .accessibilityHint("在系统中确认添加快捷指令")
        }
        if let file = flow.templateFile() {
            DisclosureGroup("打不开？用备用文件", isExpanded: $showBackup) {
                VStack(alignment: .leading, spacing: 6) {
                    Button { exporting = true } label: {
                        Label("存到“文件”", systemImage: "folder")
                            .frame(minHeight: 44)
                    }
                    Text("保存后，在“文件”里点开模板并确认添加。")
                        .foregroundStyle(ShouxiaPalette.mutedInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.subheadline)
            .sheet(isPresented: $exporting) { ShortcutFileExporter(file: file) }
        } else if failedToOpen || flow.templateURL == nil {
            Text("模板暂不可用，请按下方说明手动创建。")
                .foregroundStyle(ShouxiaPalette.warningInk)
                .font(.caption)
        }
    }
}

private struct ShortcutFileExporter: UIViewControllerRepresentable {
    let file: URL

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: [file], asCopy: true)
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}

/// Illustrate the controls in Shortcuts without implying we know their state.
private struct ShortcutActivationGuide: View {
    let triggerInstruction: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            instruction("chevron.right.circle", triggerInstruction)
            instruction("hand.tap", "如有“运行前确认”，关闭后就不用每次点确认。")
            instruction("info.circle", "要在锁屏时收码，点底部的信息按钮 → “隐私”，开启“锁定时允许运行”。")
        }
    }

    private func instruction(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(Color.blue)
                .frame(width: 24)
                .accessibilityHidden(true)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(ShouxiaPalette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct NotificationShortcutNameSheet: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var input = ""
    @State private var opening = false
    @State private var feedback: String?

    private var title: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("快捷指令名称").font(.headline)
                        HStack {
                            TextField("例如：我的取件提醒", text: $input)
                                .focused($focused)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .accessibilityLabel("快捷指令名称")
                                .submitLabel(.done)
                                .onSubmit { focused = false }
                            if !input.isEmpty {
                                Button { input = ""; focused = true } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                }
                                .accessibilityLabel("清空名称")
                            }
                        }
                        .disabled(opening)
                        .padding(16)
                        .background(ShouxiaPalette.paper, in: RoundedRectangle(cornerRadius: 16))
                        .onChange(of: input) { _ in feedback = nil }

                        Text("下一步选择 App。若提示替换已有指令，请取消并换名。")
                            .font(.subheadline)
                            .foregroundStyle(ShouxiaPalette.mutedInk)
                    }

                    Button(action: open) {
                        Label("继续添加", systemImage: "arrow.up.forward.app")
                    }
                    .buttonStyle(ShouxiaPrimaryButtonStyle())
                    .disabled(title.isEmpty || opening)
                    .accessibilityHint("在系统导入页选择通知来源")

                    Label {
                        Text("添加后，点“通知时”旁的蓝色圆圈箭头，打开“自动化”。")
                    } icon: {
                        Image(systemName: "chevron.right.circle").foregroundStyle(Color.blue)
                    }
                        .font(.subheadline)
                        .foregroundStyle(ShouxiaPalette.ink)
                        .fixedSize(horizontal: false, vertical: true)

                    if let feedback {
                        Text(feedback)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(ShouxiaPalette.accentInk)
                    }
                }
                .frame(maxWidth: 560, alignment: .leading)
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(ShouxiaBackground())
            .navigationTitle("添加通知自动收码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .shouxiaRoundedFont()
        .onAppear { focused = true }
    }

    private func open() {
        guard !opening, !title.isEmpty else { return }
        focused = false
        feedback = nil
        let url: URL
        do {
            url = try NotificationShortcut.makeImportFile(named: title)
        } catch let error as NotificationShortcut.ImportError {
            feedback = error.errorDescription
            return
        } catch {
            feedback = "无法准备快捷指令，请检查可用空间或换个名字再试。"
            return
        }

        opening = true
        UIApplication.shared.open(url, options: [:]) { accepted in
            opening = false
            if accepted {
                dismiss()
            } else {
                feedback = "无法打开导入页。请确认已安装“快捷指令”，然后重试。"
            }
        }
    }
}

struct NotificationSetupView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showingNameSheet = false
    @State private var showingTutorial = false
    @StateObject private var tutorialPlayback = AutomationTutorialPlayback(tutorial: .notificationApps)
    private var keywords: [String] { SMSAutomationFlow.inlineAutomation.keywords }
    private var addActionsLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 12))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("取个名字，选择要接收通知的 App。添加后还要手动开启自动化。")
                    .fixedSize(horizontal: false, vertical: true)

                addActionsLayout {
                    Button { showingNameSheet = true } label: {
                        Label("添加快捷指令", systemImage: "plus")
                    }
                    .buttonStyle(ShouxiaPrimaryButtonStyle())
                    .accessibilityHint("输入名称后打开系统导入页")

                    if AutomationTutorial.isAvailableOnCurrentSystem {
                        AutomationTutorialButton(tutorial: .notificationApps) {
                            showingTutorial = true
                        }
                        .layoutPriority(1)
                    }
                }

                VStack(alignment: .leading, spacing: 14) {
                    Text("添加后，在“快捷指令”中设置")
                        .font(.headline)
                    Text("长按刚添加的指令，点“编辑”，找到顶部的通知条件。")
                        .font(.subheadline)
                        .foregroundStyle(ShouxiaPalette.mutedInk)
                    HStack(spacing: 6) {
                        Image(systemName: "bell.fill")
                            .foregroundStyle(ShouxiaPalette.mutedInk)
                        Text("我收到来自 App 的通知时")
                            .fixedSize(horizontal: false, vertical: true)
                        Image(systemName: "chevron.right.circle")
                            .font(.title2.weight(.medium))
                            .foregroundStyle(Color.blue)
                    }
                    .font(.subheadline.weight(.medium))
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ShouxiaPalette.warmPaper, in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityHidden(true)
                    ShortcutActivationGuide(triggerInstruction: "点“通知时”旁的蓝色圆圈箭头，打开“自动化”。")
                }
                .padding(16)
                .background(ShouxiaPalette.paper, in: RoundedRectangle(cornerRadius: 22))

                DisclosureGroup("如何添加更多 App？") {
                    Text("在系统“快捷指令”里编辑这条指令，点 App 名旁的“＋”选择其他 App。请允许各 App 发送通知，同一个 App 只需配置一次。")
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 8)
                }
                .padding(.horizontal, 4)

                Text("快捷指令在本机检查所选 App 的通知。命中任一关键词时，才把标题、副标题和正文交给收下识别。")
                    .font(.subheadline)
                Text(keywords.joined(separator: "、"))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(ShouxiaPalette.accentInk)
                Text("收下不能主动读取通知或查看自动化状态。无须开启此功能，也可以粘贴、分享或添加截图。")
                    .font(.caption)
                    .foregroundStyle(ShouxiaPalette.mutedInk)
            }
            .foregroundStyle(ShouxiaPalette.ink)
            .frame(maxWidth: 560, alignment: .leading)
            .padding(20)
        }
        .background(ShouxiaBackground())
        .navigationTitle("通知自动收码")
        .navigationBarTitleDisplayMode(.inline)
        .shouxiaRoundedFont()
        .sheet(isPresented: $showingNameSheet) {
            NotificationShortcutNameSheet()
        }
        .fullScreenCover(isPresented: $showingTutorial) {
            AutomationTutorialPlayerView(tutorial: .notificationApps, playback: tutorialPlayback)
        }
    }
}
