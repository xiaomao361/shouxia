import Foundation
#if canImport(Shouxia)
@testable import Shouxia
#endif

/// Offline benchmark and test support. All paths operate on the same text.
enum PickupComparison {
    enum Channel: String, CaseIterable, Codable, Sendable {
        case sms, list, manual
        var title: String {
            switch self {
            case .sms: "短信"
            case .list: "列表文字"
            case .manual: "手动粘贴"
            }
        }
    }
    struct Item: Codable, Equatable, Sendable {
        let code: String
        let location: String?
        let platform: String?
        var review = false
        var details: PickupDetails?
    }
    struct Result: Codable, Sendable {
        let items: [Item]
        var status: String?
        var fallback = false
        var needsReview = false
    }
    struct Entity: Sendable {
        let title: String
        let displayValue: String

        init(_ span: EmbeddedPickupModel.Span) {
            title = Self.titles[span.label] ?? "其他"
            switch span.label {
            case "CODE", "PLACE", "CARRIER", "SERVICE", "COMPARTMENT", "DATE", "TIME", "COUNT":
                displayValue = span.value
            default:
                displayValue = "已隐藏"
            }
        }

        private static let titles = [
            "CODE": "取件码", "PLACE": "取件地点", "CARRIER": "承运商", "SERVICE": "取件服务",
            "COMPARTMENT": "格口", "DATE": "日期", "TIME": "时间", "COUNT": "件数",
            "OLD": "旧码", "OLD_PLACE": "旧地点", "PARTIAL": "不完整的码", "TAIL": "手机尾号",
            "PHONE": "电话", "WAYBILL": "运单号或尾号", "ADDRESS": "非取件地址",
            "OTP": "身份验证码", "OTHER_CODE": "其他编号"
        ]
    }

    struct Trial: Sendable {
        let entities: [Entity]
        let rules: Result
        let model: Result
        let ruleMS: Double
        let loadMS: Double
        let modelMS: Double
        let hybrid: Result
        let hybridMS: Double
    }

    static func rules(_ text: String, channel: Channel) throws -> Result {
        do {
            if channel == .list {
                let strings = text.components(separatedBy: .newlines)
                let lines = strings.enumerated().map { i, s in
                    RecognizedTextLine(text: s, confidence: 0.92, minX: 0, midY: Double(strings.count - i) * 0.04)
                }
                let candidates = try ImagePickupExtractor().candidates(from: lines)
                return Result(items: candidates.map {
                    Item(code: $0.code, location: $0.location, platform: $0.platform, review: $0.requiresReview)
                })
            }
            let parsed = try PickupParser().parseAll(text, requiresLabel: channel == .sms)
            return Result(items: parsed.map {
                Item(code: $0.code, location: $0.location, platform: $0.platform)
            }, status: parsed.contains { $0.unresolvedNotificationCount > 0 } ? "部分内容待核对" : nil)
        } catch PickupImportError.missingCode {
            return Result(items: [], status: "没有匹配的取件码")
        } catch PickupImportError.ambiguousCode {
            return Result(items: [], status: "取件码有歧义，需核对")
        } catch ImagePickupRecognitionError.noPickupCode {
            return Result(items: [], status: "没有匹配的取件码")
        }
    }

    static func predicted(_ model: EmbeddedPickupModel, _ text: String) throws -> Result {
        try projected(model.predict(text))
    }

    private static func projected(_ prediction: EmbeddedPickupModel.Prediction) -> Result {
        let items = prediction.parcels.map { parcel in
            Item(code: parcel["CODE"]!.value, location: parcel["PLACE"]?.value,
                 platform: (parcel["CARRIER"] ?? parcel["SERVICE"])?.value)
        }
        return Result(items: items, status: items.isEmpty ? "没有匹配的取件码" : nil)
    }

    static func hybrid(_ text: String, channel: Channel, recognizer: HybridPickupRecognizer) throws -> Result {
        let output: HybridPickupRecognizer.Result
        if channel == .list {
            let strings = text.components(separatedBy: .newlines)
            output = try recognizer.recognize(lines: strings.enumerated().map { i, s in
                RecognizedTextLine(text: s, confidence: 0.92, minX: 0, midY: Double(strings.count - i) * 0.04)
            })
        } else {
            output = try recognizer.recognize(text, channel: channel == .sms ? .automatic : .manual)
            if output.status == .accepted || output.status == .partial { _ = try output.parsed(text, parser: PickupParser()) }
        }
        let status: String? = switch output.status {
        case .empty: "没有匹配的取件码"
        case .rejected: "候选未通过校验"
        case .review: "需核对，未自动添加"
        case .partial: "部分通知缺码，请单独核对"
        case .accepted: nil
        }
        let items = output.candidates.map {
            Item(code: $0.code, location: $0.location, platform: $0.platform,
                 review: $0.requiresReview || (channel != .list && output.status == .review),
                 details: $0.details)
        }
        return Result(items: items, status: status, fallback: output.fallback, needsReview: output.status == .review || output.status == .partial)
    }

    static func measured<T>(_ operation: () throws -> T) rethrows -> (T, Double) {
        let start = DispatchTime.now().uptimeNanoseconds
        let value = try operation()
        return (value, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
    }

    /// Only the current request owns the weights. No persistent cache.
    actor Runner {
        func compare(_ text: String, channel: Channel) throws -> Trial {
            try Task.checkCancellation()
            guard text.unicodeScalars.prefix(EmbeddedPickupModel.limit + 1).count <= EmbeddedPickupModel.limit
            else { throw EmbeddedPickupModel.Failure.length }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw EmbeddedPickupModel.Failure.empty }
            let (r, tr) = try measured { try rules(text, channel: channel) }
            try Task.checkCancellation()
            let (model, tl) = try measured { try EmbeddedPickupModel(url: EmbeddedPickupModel.bundledURL()) }
            let ((m, entities), tm) = try measured {
                let prediction = try model.predict(text)
                return (projected(prediction), prediction.entities.map(Entity.init))
            }
            try Task.checkCancellation()
            let (h, th) = try measured { try hybrid(text, channel: channel, recognizer: HybridPickupRecognizer()) }
            return Trial(entities: entities, rules: r, model: m, ruleMS: tr, loadMS: tl, modelMS: tm, hybrid: h, hybridMS: th)
        }
    }
}
