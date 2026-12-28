import SwiftUI

struct ImportPreferencesView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("automaticClipboardImportEnabled") private var storedAutomaticClipboardImportEnabled = false
    @AppStorage("commonPickupLocation") private var storedCommonPickupLocation = ""

    @State private var automaticClipboardImportEnabled: Bool
    @State private var commonPickupLocation: String
    @AppStorage("automationSetupCardHidden") private var automationSetupCardHidden = false
    @AppStorage("automationSetupAutoHideHandled") private var automationSetupAutoHideHandled = false
    private let automationEntry = AutomationSetupEntry.resolve()
    @State private var showsAutomationSetup = false
    @State private var validationMessage: String?

    init() {
        let defaults = UserDefaults.standard
        _automaticClipboardImportEnabled = State(
            initialValue: defaults.bool(forKey: "automaticClipboardImportEnabled")
        )
        _commonPickupLocation = State(
            initialValue: defaults.string(forKey: "commonPickupLocation") ?? ""
        )
    }

    var body: some View {
        Form {
            Section {
                TextField("例如 小区北门驿站", text: $commonPickupLocation)
                    .textInputAutocapitalization(.never)
                    .accessibilityLabel("常用取件点")

                if let validationMessage {
                    Label(validationMessage, systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(ShouxiaPalette.warningInk)
                        .accessibilityLabel("保存失败，\(validationMessage)")
                }
            } header: {
                Text("常用取件点")
            } footer: {
                Text("仅用于新记录缺少地点时；地点有歧义则需先更正。")
            }

            Section {
                Toggle(
                    "打开时识别剪贴板",
                    isOn: $automaticClipboardImportEnabled
                )
            } footer: {
                Text("复制取件信息后，打开 App 自动添加。无关文字不保存；系统可能询问粘贴权限。")
            }
            Section {
                if automationEntry == .chooseSource {
                    Button { showsAutomationSetup = true } label: {
                        Label("短信自动收码", systemImage: "message.badge")
                    }
                    NavigationLink {
                        NotificationSetupView()
                    } label: {
                        Label("通知自动收码", systemImage: "bell.badge")
                    }
                } else {
                    Button("设置短信自动收码") { showsAutomationSetup = true }
                }
                if automationSetupCardHidden {
                    Button("重新显示首页设置入口") {
                        automationSetupAutoHideHandled = true
                        automationSetupCardHidden = false
                    }
                } else {
                    Label("首页设置入口已显示", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text(automationEntry.title)
            } footer: {
                if automationEntry == .chooseSource {
                    Text("通知自动收码正在测试中。多个 App 可共用一条快捷指令。隐藏首页入口不影响自动收码。")
                } else {
                    Text("隐藏首页入口不影响已配置的自动收码。")
                }
            }
        }
        .sheet(isPresented: $showsAutomationSetup) {
            AutomationSetupView()
        }
        .scrollContentBackground(.hidden)
        .background(ShouxiaBackground())
        .transientError($validationMessage)
        .navigationTitle("导入设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { save() }
            }
        }
    }

    private func save() {
        let normalizedLocation = commonPickupLocation
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedLocation.count <= 80 else {
            validationMessage = "常用取件点请控制在 80 个字符以内"
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            return
        }

        storedCommonPickupLocation = normalizedLocation
        storedAutomaticClipboardImportEnabled = automaticClipboardImportEnabled
        dismiss()
    }
}
