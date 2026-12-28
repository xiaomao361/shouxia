import Foundation

/// Resolve once per view; every instruction and hint uses the same capability.
enum SMSAutomationFlow: Equatable {
    case confirmationRequired, personalAutomation, inlineAutomation

    static func resolve(majorVersion: Int) -> Self {
        if majorVersion >= 27 { return .inlineAutomation }
        if majorVersion >= 17 { return .personalAutomation }
        return .confirmationRequired
    }

    static var current: Self {
        resolve(majorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
    }

    var requiresConfirmation: Bool { self == .confirmationRequired }

    var templateName: String {
        self == .inlineAutomation ? "收下短信自动收码（多关键词）" : "收下自动收码"
    }

    var templateURL: URL? {
        let id = self == .inlineAutomation
            ? "da183f4b6c9d478fa4523d09412639ed"
            : "cd785f47a8244d32b1cf3c7c6f4dad8a"
        return URL(string: "https://www.icloud.com/shortcuts/\(id)")
    }

    func templateFile(in bundle: Bundle = .main) -> URL? {
        bundle.url(forResource: templateName, withExtension: "shortcut", subdirectory: "Shortcuts")
    }

    var keywords: [String] {
        self == .inlineAutomation
            ? ["取件", "包裹", "快件", "取货", "提货", "自提", "开柜", "驿站"]
            : ["取件"]
    }

    var setupInstruction: String {
        switch self {
        case .inlineAutomation:
            "点“取件”“包裹”等所需关键词旁的蓝色圆圈箭头，打开“自动化”。"
        case .personalAutomation:
            "点“自动化” → “+” → “信息”，在“信息包含”填“取件”。选“立即运行”，再选“收下自动收码”。"
        case .confirmationRequired:
            "点“自动化” → “+” → “信息”，在“信息包含”填“取件”。选“收下自动收码”，收到短信后确认运行。"
        }
    }

    var settingsURL: URL? {
        self == .inlineAutomation ? ShortcutEditor.url(named: templateName) : URL(string: "shortcuts://")
    }
}

enum AutomationSetupEntry: Equatable {
    case smsOnly(SMSAutomationFlow)
    case chooseSource

    static func resolve(majorVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion) -> Self {
        NotificationShortcut.isAvailable(majorVersion: majorVersion)
            ? .chooseSource : .smsOnly(.resolve(majorVersion: majorVersion))
    }

    var title: String {
        self == .chooseSource ? "自动收码" : "短信自动收码"
    }

    var inboxDescription: String {
        switch self {
        case .chooseSource:
            "从短信或 App 通知中提取取件码。"
        case .smsOnly(let flow):
            flow.requiresConfirmation ? "设置后，收到取件短信时确认添加。" : "设置后，取件短信自动加入待取。"
        }
    }
}

enum ShortcutEditor {
    // Open the editor by name. This never runs the shortcut.
    static func url(named input: String) -> URL? {
        let title = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        var url = URLComponents()
        url.scheme = "shortcuts"
        url.host = "open-shortcut"
        url.queryItems = [URLQueryItem(name: "name", value: title)]
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return url.url
    }
}

/// Notification sources are chosen in Shortcuts, independently of the installed apps here.
enum NotificationShortcut {
    static let name = "收下通知收码"

    enum ImportError: LocalizedError {
        case missing, empty, invalid, tooLong

        var errorDescription: String? {
            switch self {
            case .missing: return "未找到内置通知模板，请更新收下后再试。"
            case .empty: return "请输入快捷指令名称。"
            case .invalid: return "请去掉首尾的点、斜杠、反斜杠、冒号或换行，不需要填写 .shortcut 后缀。"
            case .tooLong: return "名称过长，请缩短后再试。"
            }
        }
    }

    static func importName(_ input: String) throws -> String {
        let title = input.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        guard !title.isEmpty else { throw ImportError.empty }
        let forbidden = CharacterSet(charactersIn: "/:\\").union(.controlCharacters)
        guard !title.hasPrefix("."), !title.hasSuffix("."),
              !title.lowercased().hasSuffix(".shortcut"),
              title.rangeOfCharacter(from: forbidden) == nil else { throw ImportError.invalid }
        guard (title + ".shortcut").utf8.count <= 255 else { throw ImportError.tooLong }
        return title
    }

    /// Preserve the signed payload. Isolate each handoff, even if two names match.
    static func makeImportFile(
        named input: String, in bundle: Bundle = .main,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) throws -> URL {
        let title = try importName(input)
        guard let source = file(in: bundle) else { throw ImportError.missing }
        let directory = temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let destination = directory.appendingPathComponent(title).appendingPathExtension("shortcut")
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        // The receiving app may still need this temporary URL after open() returns.
        try manager.copyItem(at: source, to: destination)
        return destination
    }

    static func isAvailable(
        majorVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    ) -> Bool {
        majorVersion >= 27
    }

    static func file(in bundle: Bundle = .main) -> URL? {
        bundle.url(forResource: name, withExtension: "shortcut", subdirectory: "Shortcuts")
    }
}
