import Foundation

/// A request owns its model. A successful empty prediction never enters the failure branch.
struct HybridPickupRecognizer: Sendable {
    typealias Core = PickupRecognitionCore
    typealias Model = EmbeddedPickupModel
    typealias Predict = @Sendable (String) throws -> Model.Prediction
    var load: @Sendable (Model.Asset) throws -> Predict = { asset in
        let model = try Model(url: Model.bundledURL(asset), asset: asset)
        return { try model.predict($0) }
    }

    enum Channel { case automatic, manual, shared, image }
    enum Route: String { case model, bare, loadFailure, inferenceFailure }
    enum Status: String { case empty, rejected, review, partial, accepted }

    struct Result: Sendable {
        let route: Route
        let candidates: [ImagePickupCandidate]
        let unresolved: Int
        let rejected: Int
        let origins: [String: String]
        var fallback: Bool { route == .loadFailure || route == .inferenceFailure }
        var status: Status {
            if candidates.isEmpty { return rejected > 0 ? .rejected : .empty }
            if candidates.contains(where: { $0.requiresReview }) { return .review }
            return unresolved == 0 ? .accepted : .partial
        }

        func parsed(_ input: String, parser: PickupParser) throws -> [ParsedPickup] {
            guard !candidates.isEmpty else {
                if fallback { throw PickupImportError.modelUnavailable }
                throw rejected > 0 ? PickupImportError.rejectedCode : PickupImportError.missingCode
            }
            guard status == .accepted || status == .partial else { throw PickupImportError.ambiguousCode }
            let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
            var seen = Set<String>()
            var messages = Set<String>()
            return candidates.map { item in
                let message = origins[item.id] ?? raw
                var identity = messages.insert(message).inserted ? message : message + "\n取件码:" + item.code
                if !seen.insert(identity).inserted { identity += "\n" + item.id }
                return ParsedPickup(rawText: message, code: item.code, location: item.location, platform: item.platform,
                                    fingerprint: parser.fingerprint(for: identity), unresolvedNotificationCount: unresolved, details: item.details)
            }
        }
    }

    private struct Card {
        let text: String
        let confidence: Float
        var panel: PickupPanel?
        var checkDelivery = false
    }

    // Select once before splitting sender signatures. A sender-only section
    // must use the same weights as the forwarded body and its metadata.
    static func asset(for text: String) -> Model.Asset {
        guard Core.matches(#"(?im)^[ \t]*SIM[ \t]*[0-9]+[_:：][^\r\n]*\r?\n[ \t]*SubId[ \t]*[:：][ \t]*[0-9]+[ \t]*\r?$"#, in: text)
        else { return .standard }
        // 0.2.1 can suppress a still-valid locker code with a future deadline.
        if Core.matches(#"将于[^。；\r\n]{1,24}失效"#, in: text) { return .standard }
        return .forwarded
    }

    func recognize(_ input: String, channel: Channel) throws -> Result {
        try checkLength(input)
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { throw PickupImportError.emptyText }
        let text = Core.normalize(raw)
        if Core.validCode(text), !Core.matches(#"^\d{4}-\d{1,2}-\d{1,2}$"#, in: text) {
            // Explicit paste of a complete code is data, not extraction from an SMS.
            guard channel == .manual || channel == .shared else {
                return Result(route: .bare, candidates: [], unresolved: 0, rejected: 0, origins: [:])
            }
            guard Core().classificationContext(in: text).phones.isEmpty,
                  !Core.matches(#"\d{10,}|[xX]{2,}"#, in: text) else {
                return Result(route: .bare, candidates: [], unresolved: 0, rejected: 1, origins: [:])
            }
            let item = ImagePickupCandidate(code: text.uppercased(), location: nil, platform: nil,
                                            confidence: 1, isLabelled: false)
            return Result(route: .bare, candidates: [item], unresolved: 0, rejected: 0, origins: [:])
        }
        let sections = Core().signedSections(in: text)
        return try run(sections.map { Card(text: $0, confidence: 1) }, channel: channel, asset: Self.asset(for: text))
    }

    func recognize(lines: [RecognizedTextLine]) throws -> Result {
        guard !lines.isEmpty else { throw ImagePickupRecognitionError.noText }
        let cards = try imageCards(lines)
        guard !cards.isEmpty else { return Batch().result(.model) }
        return try run(cards, channel: .image, asset: .standard)
    }

    private func checkLength(_ text: String) throws {
        guard text.unicodeScalars.prefix(Model.limit + 1).count <= Model.limit else {
            throw PickupImportError.modelLength
        }
    }

    private func run(_ cards: [Card], channel: Channel, asset: Model.Asset) throws -> Result {
        try Task.checkCancellation()
        let predict: Predict?
        do { predict = try load(asset) }
        catch is CancellationError { throw CancellationError() }
        catch { predict = nil }

        var output = Batch()
        var route: Route = predict == nil ? .loadFailure : .model
        for card in cards {
            try Task.checkCancellation()
            let first = output.items.count
            if let predict {
                do {
                    let prediction = try predict(card.text)
                    validate(prediction, card: card, channel: channel, into: &output)
                } catch is CancellationError { throw CancellationError() }
                catch Model.Failure.length { throw PickupImportError.modelLength }
                catch Model.Failure.empty { throw PickupImportError.emptyText }
                catch {
                    // Never replay successful cards, including cards with no code.
                    route = .inferenceFailure
                    fallback(card, into: &output)
                }
            } else {
                fallback(card, into: &output)
            }
            if channel == .image {
                let items = output.items[first...].compactMap { Self.checkedImageCandidate($0, card: card) }
                output.rejected += output.items.count - first - items.count
                output.items.replaceSubrange(first..., with: items)
            }
            if cards.count > 1 {
                for item in output.items.dropFirst(first) { output.origins[item.id] = card.text }
            }
        }
        return output.result(route)
    }

    private struct Batch {
        var items = [ImagePickupCandidate]()
        var unresolved = 0
        var rejected = 0
        var origins = [String: String]()

        func result(_ route: Route) -> Result {
            let candidates = ImagePickupBatchMerger().merge([items]).map {
                var item = $0
                item.unresolvedNotificationCount = unresolved
                return item
            }
            return Result(route: route, candidates: candidates, unresolved: unresolved, rejected: rejected, origins: origins)
        }
    }

    private static let label = "(?:" + Core.label + "|开柜码|开箱码|自提码)"
    private static let direct = label + #"[\s:：]*(?:分别|仍)?[为是]?[「『“"'〖【\[(（\s]*$"#
    private static let closed = #"已(?:经)?(?:于[\d:：年月日时分 -]+)?(?:取出|取走|取件|取货|领取|签收|退回|退件|退货|被取|完成取件|被领取|完成领取)|已于[\d:：年月日时分 -]+失效"#

    private static func isClosed(_ text: String) -> Bool {
        if Core.matches(closed, in: text) { return true }
        // A newly issued code may share a notification with an expired old one.
        return Core.matches(#"(?:已|已经|现已)(?:过期|作废|失效|停用)|不再有效"#, in: text)
            && !Core.matches(#"新(?:取件|取货|开柜|开箱)?码|现凭|本次|更正为|更新为|改为|换为"#, in: text)
    }

    private static func unsafe(_ value: String, before: String, after: String) -> Bool {
        Core.matches(#"[A-Za-z0-9*×-]\z|(?:柜格|格口|柜号|柜门|货架|验证[码号]|动态码|安全码|单号|尾号|校验码|手机号|电话|取件人|取件日期|地址)(?:号|码)?[\s:：为是]*$"#, in: before)
            || Core.matches(#"^[A-Za-z0-9*×-]|^[\s，,（(]*(?:已|已经|现已)?(?:失效|过期|作废|停用|不再有效|不可用|无效|关闭|号柜|号楼|单元|室|元|月(?:底|前|内)|日前|年前)|^[ \t（(]*(?:格口|柜格)|^\s*(?:为|是|系)?(?:手机|电话|运单|包裹|快件|订单)?(?:尾号|验证码|校验码)"#, in: after)
            || Core.matches(#"^[，,\s]*(?:用于|仅用于)?(?:注册|登录|验证身份|身份验证|支付)|^[，,\s]*(?:是|为)?(?:您的)?(?:动态密码|登录验证码|手机验证码)"#, in: after)
            || Core.matches(#"^(?:\s*(?:前台|号柜|柜$)|请丢弃|请忽略)"#, in: after)
            || Core.matches(#"^\d{4}-\d{1,2}-\d{1,2}$|[Xx]{2,}|\d{10,}"#, in: value)
            || Core.matches(#"(?:原|旧)(?:开柜码|开箱码|自提码)[\s:：为是]*$"#, in: before)
            || Core.matches(#"(?:忽略|上一条|旧码|原码|上条短信)[^，。；\n]{0,16}$"#, in: before)
    }

    private static func safePlace(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let place = raw.replacingOccurrences(of: "\n", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...80).contains(place.count), place.rangeOfCharacter(from: .controlCharacters) == nil,
              !Core.matches(#"电话|手机|收件人|收货地址|快递员|验证码|尾号|运单|取件码|https?://|"# + Core.bareURL + #"|[＊*×…]|\.{3}|(?:\d[ -]*){10}|格口"#, in: place)
        else { return nil }
        return place
    }

    private static func brand(_ value: String?, directory: [PickupDirectory.Entry]) -> String? {
        guard let value else { return nil }
        return directory.first { ($0.aliases + [$0.name]).contains(value) }?.name
    }

    // Expand a clipped place only by a contiguous, literal suffix in the same field.
    private static func place(_ field: Model.Span, code: Model.Span, parcels: [[String: Model.Span]],
                              ns: NSString, offsets: [Int]) -> String? {
        let lo = min(code.end, field.end), hi = max(code.start, field.start)
        let gap = ns.substring(with: NSRange(location: offsets[lo], length: offsets[hi] - offsets[lo]))
        guard !Core.matches(#"收货地址|收件地址|收件人"#, in: gap) else { return nil }
        if field.start > code.end, gap.contains("\n"), Core.matches(label, in: gap),
           parcels.contains(where: { parcel in
               guard let other = parcel["CODE"] else { return false }
               return other.start >= code.end && other.end <= field.start
           }) { return nil }
        let tail = ns.substring(from: offsets[field.end])
        var value = field.value
        if let suffix = Core.capture(#"^(营业厅|营业部|服务中心|快递柜|驿站|便利店|代收点|[ \t]+[A-Za-z0-9]+[ \t]*[座区])(?=[，。；,\n]|领取|取件|取货|$)"#, in: tail) {
            value += suffix
        } else if value.hasSuffix("驿") && tail.hasPrefix("站") {
            value += "站"
        }
        return safePlace(value)
    }

    private func validate(_ prediction: Model.Prediction, card: Card, channel: Channel, into batch: inout Batch) {
        let text = card.text
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        let labels = Core.regex(Self.label).matches(in: text, range: full)
        let closed = Self.isClosed(text)
        guard !prediction.parcels.isEmpty else {
            if !closed && (!labels.isEmpty || Core.hasArrivalContext(in: text)) { batch.unresolved += 1 }
            return
        }
        let core = Core()
        let context = core.classificationContext(in: text)
        // Only inspect relations where a replacement or choice can invalidate a model span.
        let relation = Core.matches(#"更正为|更新为|改为|换为|或|/\s*[A-Za-z0-9]|[0-9][ \t]+[0-9]|[、，,][ \t]*[A-Za-z0-9*×-]+(?:…|[、，,][A-Za-z0-9*×-])|[、，,][ \t]*[A-Za-z0-9-]*[*×]"#, in: text)
            ? core.analyzeCodes(in: text, allowBareCode: false) : nil
        var offsets = [0]
        for scalar in text.unicodeScalars { offsets.append(offsets.last! + scalar.utf16.count) }
        let placeCues = Core.regex(#"已到|已送至|取件地址[:：]|取件地点[:：]"#).numberOfMatches(in: text, range: full)
        let addressDetail = Core.matches(#"取件地址[:：][^，,。；;\n]*[ \t]+[A-Za-z0-9]+[ \t]*[座区]"#, in: text)
        let multiplePlaces = Set(prediction.entities.filter { $0.label == "PLACE" }.map(\.value)).count > 1
        let checkPlace = prediction.parcels.count == 1 && (addressDetail || placeCues > 1 || multiplePlaces || Core.matches(#"或到|也可到|改到|地址更正"#, in: text))
        let resolution = checkPlace ? core.resolveLocation(in: text) : nil
        let conflict = placeCues > 1 && prediction.parcels.count == 1 || resolution?.ambiguous == true
            || (checkPlace && multiplePlaces && resolution?.value == nil)
        let choice = (text.contains("或") || text.contains("/")) && Core.matches(Self.label + #"[\s:：为是]*[A-Za-z0-9*×-]+[\s，,]*(?:或(?:者)?|/)\s*(?:使用|凭)?(?:"# + Self.label + #")?[\s:：为是]*[A-Za-z0-9*×-]+"#, in: text)
        let listContext = Core.matches(#"待取|待领|自提|包裹列表|包裹取件|取件网点|取件地点|复制取件码|取件点"#, in: text)
        let printedList = listContext && text.contains("\n") && channel != .automatic
        let extras = Self.notificationDetails(prediction, text: ns, offsets: offsets, labelCount: labels.count)
        var accepted = [Core.Code]()
        var pending = false
        for parcel in prediction.parcels {
            guard let span = parcel["CODE"] else { continue }
            let value = span.value.uppercased()
            let start = offsets[span.start], end = offsets[span.end]
            let range = NSRange(location: start, length: end - start)
            let before = ns.substring(to: start), after = ns.substring(from: end)
            let labelled = Core.matches(Self.direct, in: before)
            let instruction = Core.matches(#"凭[\s:：“「]*$"#, in: before)
                && Core.matches(#"^[”」\s]*(?:及时|尽快|来|到|至|前往|取|领|提货|开柜)"#, in: after)
                && (Core.hasPickupContext(in: text) || text.contains("邮件"))
            let prior = accepted.last
            let connector = prior.map { ns.substring(with: NSRange(location: NSMaxRange($0.range),
                length: start - NSMaxRange($0.range))).trimmingCharacters(in: .whitespaces) }
            let listed = prior?.explicit == true && ["、","和","及","，",","].contains(connector ?? "")
            let linked = relation?.observations.first { $0.range == range }
            let replacement = linked?.rule == "label.replacement"
            if Core.matches(#"(?:时间|日期|地址|地点)(?:更正为|更新为|改为|换为)\s*$"#, in: before) {
                batch.rejected += 1
                continue
            }
            let explicit = labelled || listed || replacement || linked?.rule == "label.list"
            var code = Core.Code(value: value, explicit: explicit,
                                 rule: labelled ? "label.direct" : printedList ? "list.row" : "context.candidate", range: range)
            code = core.classify(code, in: text, context: context)
            if printedList && code.reviewIssue == .truncated,
               Core.matches(#"^\s*\n[ \t]*[A-Za-z0-9-]+[ \t]*(?:\n|$)"#, in: after),
               prediction.parcels.contains(where: { ($0["CODE"]?.start ?? 0) > span.end }) {
                code.reviewIssue = nil
            }
            let renewed = Core.matches(#"原"# + Self.direct, in: before)
                && Core.matches(#"^(?:仍可使用|继续有效|仍有效)"#, in: after)
            if renewed && code.exclusion == .notPickup { code.exclusion = nil }
            if let linked {
                code.reviewIssue = linked.reviewIssue ?? code.reviewIssue
                code.alternativeGroup = linked.alternativeGroup
            }
            if choice && code.alternativeGroup == nil && code.reviewIssue != .truncated {
                code.reviewIssue = .alternatives
                code.alternativeGroup = PickupParser().fingerprint(for: text)
            }
            let splitFragment = relation?.observations.contains {
                $0.reviewIssue == .splitCode && NSIntersectionRange($0.range, range).length > 0
            } == true
            if splitFragment { code.reviewIssue = .truncated }
            if closed || code.reviewIssue == .phoneLike || Self.unsafe(value, before: before, after: after)
                || !Core.validCode(value) || code.exclusion != nil || linked?.exclusion == .superseded {
                batch.rejected += 1
                if labelled && !closed && linked?.exclusion != .superseded && !Core.matches(#"(?:旧|原)"# + Self.direct, in: before) {
                    pending = true
                }
                continue
            }
            if listed, connector == "，" || connector == ",", let prior, Core.shape(prior.value) != Core.shape(value) {
                code.reviewIssue = .uncertainNumbers
            }
            if !code.explicit && !instruction && code.reviewIssue == nil {
                guard listContext || Core.hasPickupContext(in: text) || (channel != .automatic && parcel["PLACE"] != nil) else { batch.rejected += 1; continue }
                let arrival = Core.hasArrivalContext(in: text) && labels.isEmpty && prediction.parcels.count == 1
                    && Core.matches(#"[，,\s]$"#, in: before)
                    && Core.matches(#"^[，,\s]*请(?:您)?(?:及时|尽快)?取件"#, in: after)
                    && !Core.matches(#"验证码|校验码|登录|单号|电话|尾号|柜格|格口"#, in: text)
                if (!printedList || channel == .manual) && !arrival { code.reviewIssue = .uncertainNumbers }
            }
            let place = Self.safePlace(resolution?.value) ?? parcel["PLACE"].flatMap {
                Self.place($0, code: span, parcels: prediction.parcels, ns: ns, offsets: offsets)
            }
            let roles = PickupDirectory.Roles(
                courier: Self.brand(parcel["CARRIER"]?.value, directory: PickupDirectory.couriers),
                service: Self.brand(parcel["SERVICE"]?.value, directory: PickupDirectory.services)
                    ?? (parcel["SERVICE"]?.value == "速递易" ? "速递易" : nil))
            let service = roles.service.flatMap { _ in parcel["SERVICE"]?.value }
            var details = PickupDetails(carrier: roles.courier, service: service)
            if !conflict && code.reviewIssue == nil {
                details.compartment = extras.compartment
                details.schedule = extras.schedule
                details.notificationCount = extras.notificationCount
            }
            batch.items.append(ImagePickupCandidate(code: value, location: conflict ? nil : place,
                platform: roles.displayName, confidence: card.confidence, isLabelled: code.explicit,
                reviewIssue: code.reviewIssue, alternativeGroup: code.alternativeGroup,
                locationRequiresConfirmation: conflict,
                details: details.brandText == nil && details.summary == nil ? nil : details))
            accepted.append(code)
        }
        if labels.contains(where: { label in
            let tail = ns.substring(from: NSMaxRange(label.range))
            let prefix = ns.substring(to: label.range.location)
            guard !Core.matches(#"(?:原|旧|忽略.{0,12}|上一条.{0,8})$"#, in: prefix),
                  !Core.matches(#"^(?:已更新|变更|领取|取件|取货|到|至|前往)"#, in: tail) else { return false }
            return Core.matches(#"^[\s:：为是]*(?:[*×•□…]|将|待|另行|暂|未|$)"#, in: tail)
                || (Core.matches(#"^[\s:：为是]*[a-zA-Z0-9]"#, in: tail)
                    && !accepted.contains { $0.range.location >= NSMaxRange(label.range) }
                    && relation?.observations.contains(where: { $0.exclusion == .superseded }) != true)
        }) { pending = true }
        if pending || relation?.hasUnresolved == true { batch.unresolved += 1 }
    }

    private func fallback(_ card: Card, into output: inout Batch) {
        for block in Core().notifications(in: card.text) {
            if block.unresolved { output.unresolved += 1 }
            let ns = block.text as NSString
            for code in block.codes {
                let before = ns.substring(to: code.range.location)
                let after = ns.substring(from: NSMaxRange(code.range))
                guard code.reviewIssue != .phoneLike, !Self.isClosed(card.text),
                      !Self.unsafe(code.value, before: before, after: after) else {
                    output.rejected += 1
                    continue
                }
                let issue = code.reviewIssue ?? (!code.explicit && code.rule != "instruction.pickup" ? .uncertainNumbers : nil)
                let candidate = ImagePickupCandidate(code: code.value, location: Self.safePlace(block.location),
                    platform: block.roles.displayName, confidence: card.confidence, isLabelled: code.explicit,
                    reviewIssue: issue, alternativeGroup: code.alternativeGroup,
                    locationRequiresConfirmation: block.locationRequiresConfirmation)
                output.items.append(candidate)
            }
        }
    }
}

extension HybridPickupRecognizer {
    func imageCandidates(_ lines: [RecognizedTextLine]) async throws -> [ImagePickupCandidate] {
        try Task.checkCancellation()
        let result = try recognize(lines: lines)
        guard !result.candidates.isEmpty else {
            if result.fallback { throw PickupImportError.modelUnavailable }
            if result.status == .rejected { throw PickupImportError.rejectedCode }
            throw ImagePickupRecognitionError.noPickupCode
        }
        return result.candidates
    }

    func sharedCandidates(_ text: String) async throws -> [ImagePickupCandidate] {
        try Task.checkCancellation()
        let result = try recognize(text, channel: .shared)
        guard !result.candidates.isEmpty else {
            if result.fallback { throw PickupImportError.modelUnavailable }
            if result.status == .rejected { throw PickupImportError.rejectedCode }
            throw PickupSharedTextParser.SharedTextError.noCode
        }
        _ = try PickupImageShareBatch(items: result.candidates.map {
            .init(code: $0.code, location: $0.location, platform: $0.platform, source: .sharedText, details: $0.details)
        }).validated()
        return result.candidates
    }
}

extension HybridPickupRecognizer {
    /// TIME, COUNT and COMPARTMENT do not have learned parcel links. Restrict them
    /// to one signed notification or OCR card and require explicit local evidence.
    private static func notificationDetails(_ prediction: Model.Prediction, text: NSString,
                                            offsets: [Int], labelCount: Int) -> PickupDetails {
        var result = PickupDetails(carrier: nil, service: nil)
        func unique(_ label: String) -> Model.Span? {
            let spans = prediction.entities.filter { $0.label == label }
            return spans.count == 1 ? spans[0] : nil
        }
        func prefix(_ span: Model.Span) -> String { text.substring(to: offsets[span.start]) }
        func suffix(_ span: Model.Span) -> String { text.substring(from: offsets[span.end]) }

        if let count = unique("COUNT"), let number = Int(count.value),
           (2...100).contains(number), number == prediction.parcels.count,
           Core.matches(#"^\s*(?:个\s*)?件|^\s*个\s*(?:包裹|快递|快件)"#, in: suffix(count))
            || Core.matches(#"(?:待取件|待领取|待取包裹)[（( \t]*$"#, in: prefix(count)) {
            result.notificationCount = number
        }
        guard prediction.parcels.count == 1, labelCount <= 1,
              !prediction.entities.contains(where: { ["PARTIAL", "OLD", "OLD_PLACE"].contains($0.label) }) else {
            return result
        }
        if let slot = unique("COMPARTMENT"), PickupDetails.validCompartment(slot.value),
           Core.matches(#"(?:格口|柜格|箱格|格子)(?:号|编号)?[ \t:：为是]*$"#, in: prefix(slot))
            || Core.matches(#"^[ \t]*(?:号格口|格口|号柜格|号箱格)"#, in: suffix(slot)) {
            result.compartment = slot.value
        }
        guard let time = unique("TIME") else { return result }
        let before = prefix(time)
        let kind: PickupDetails.TimeKind
        if Core.matches(#"(?:取件|取货|领取|提货)(?:时间)?(?:截止|截至)(?:时间|至)?[ \t:：为]*$"#, in: before) {
            kind = .deadline
        } else if Core.matches(#"营业(?:时间|时段)?[ \t:：为]*$"#, in: before) {
            kind = .opening
        } else if Core.matches(#"(?:取件|取货|自提|领取)(?:时间|时段)[ \t:：为]*$"#, in: before) {
            kind = .collection
        } else { return result }
        let schedule = PickupDetails.Schedule(kind: kind, value: time.value.replacingOccurrences(of: " ", with: ""))
        if schedule.isValid && !Core.matches(#"^[ \t]*[-至~～:：0-9]"#, in: suffix(time)) {
            result.schedule = schedule
        }
        return result
    }
}

private extension HybridPickupRecognizer {
    /// In logistics detail views a copyable code and its service/site line form
    /// one field. Never use map text, recipient fields or the timeline as its value.
    struct PickupPanel {
        let code: String
        let location: String
        let service: String?
        let courier: String?
    }

    static let listCue = #"待取(?!消)|待领|待自提|包裹列表|自提凭证|自取密钥|提取号|已入柜|取件门店|取件网点|取件点|取件地点|快递自提"#
    static let unrelatedNumber = #"订单|单号|尾号|电话|联系方式|客服|快递员|验证码|序列号|寄件|收货地址|收件人|https?://|"# + Core.bareURL + #"|[0-9][:：][0-9]"#
    static let logistics = #"物流详情|物流服务|物流轨迹|订单编号|收货地址|快递员|拨打电话|签收时间|已签收"#
    static let courierNames = PickupDirectory.couriers.flatMap { [$0.name] + $0.aliases }
        .sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")

    private func imageCards(_ lines: [RecognizedTextLine]) throws -> [Card] {
        try Task.checkCancellation()
        let extractor = ImagePickupExtractor()
        let page = lines.map(\.text).joined(separator: "\n")
        // Screenshots of a review sheet contain proposed numbers and instructions.
        if Core.matches(#"核对取件(?:码|信息)"#, in: page),
           Core.matches(#"默认选中|核对无误可直接勾选|可能被截断|请更正后保存|核对后选择"#, in: page) { return [] }

        let isDetail = Core.matches(Self.logistics, in: page) || Self.isClosed(page)
        var cards = [Card]()
        let groups = extractor.cardGroups(from: lines)
        var repeatedPreview: Int?
        for (index, group) in groups.enumerated() where index != repeatedPreview {
            try Task.checkCancellation()
            // A navigation button is not a label for the number on the next row.
            let text = Core.normalize(extractor.cardText(group))
                .replacingOccurrences(of: #"(?m)^[ \t]*(?:点击|点此|去)?查看"# + Self.label + #"[ \t>＞]*$"#,
                                      with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, !Self.isMapPin(text) else { continue }
            let hasLabel = Core.matches(Self.label, in: text)
            let list = Core.matches(Self.listCue, in: text)
            guard hasLabel || list || Core.hasArrivalContext(in: text)
                    || Core.matches(#"凭.{0,24}(?:领取|取件|取货|开柜)|请到.{1,48}领取"#, in: text)
                    || Self.hasCourierRows(text) else { continue }
            try checkLength(text)
            if hasLabel, let panels = Self.pickupPanels(group, detail: isDetail) {
                cards.append(contentsOf: panels)
                continue
            }
            let confidence = group.map(\.confidence).min() ?? 0
            let sections = Core().signedSections(in: text)
            let next = index + 1 < groups.count ? groups[index + 1] : []
            if hasLabel, sections.count == 1, !Self.isClosed(text),
               let shop = Self.shopPanel(group, next: next, extractor: extractor) {
                if shop.repeated { repeatedPreview = index + 1 }
                cards.append(Card(text: text, confidence: confidence, panel: shop.panel, checkDelivery: true))
                continue
            }
            for part in sections {
                cards.append(Card(text: part, confidence: confidence, checkDelivery: isDetail))
            }
        }
        return cards
    }

    // A map pin describes where the parcel was left. It doesn't announce another parcel.
    private static func isMapPin(_ text: String) -> Bool {
        Core.matches(#"距(?:离)?收货地\s*\d+(?:\.\d+)?\s*(?:米|公里)"#, in: text)
            && text.contains("导航")
            && Core.matches(#"已(?:放至|放入|存放至|送至)(?:代收点|驿站|快递柜|自提柜)"#, in: text)
            && !Core.matches(label + #"|包裹|快件|待取|凭|取件地址|取件地点"#, in: text)
    }

    /// Match a single pending shop card, preserving the original model input.
    /// The adjacent collapsed tracking event must repeat the complete shop title.
    private static func shopPanel(_ group: [RecognizedTextLine], next: [RecognizedTextLine],
                                  extractor: ImagePickupExtractor) -> (panel: PickupPanel, repeated: Bool)? {
        let anchors = group.indices.filter { Core.matches(label, in: group[$0].text) }
        guard anchors.count == 1, let i = anchors.first,
              let title = extractor.alignedShopTitle(in: group, at: i),
              let site = safePlace(title), group[..<i].contains(where: { $0.text.contains("待取件") }),
              let code = Core.capture("^" + label + #"[\s:：]*("# + Core.token + #")\s*(?:[|｜丨]?\s*复制)?$"#,
                                      in: Core.normalize(group[i].text)), Core.validCode(code) else { return nil }

        // Vision can reverse two closely spaced lines when their left edges differ.
        let preview = next.sorted { $0.midY > $1.midY }.map(\.text).joined()
            .replacingOccurrences(of: #"\s"#, with: "", options: .regularExpression)
        let repeated = preview.unicodeScalars.count <= Model.limit && preview.contains("展开") && preview.contains("查看更多物流")
            && preview.contains("取件地址") && preview.contains(site)
            && Core.matches(#"包裹已(?:存放至|放至|放入|送至)"#, in: preview)
            && !Core.matches(label + #"|另一|另有|待取|更正|改为|[0-9]+件|[0-9]+-[0-9]+-[0-9]+"#, in: preview)
            && !isClosed(preview)
        let service = repeated ? PickupDirectory.roles(in: preview).service : nil
        let panel = PickupPanel(code: code.uppercased(), location: site, service: service,
                                courier: trackingCourier(in: group[..<(i - 2)]))
        return (panel, repeated)
    }

    private static func trackingCourier(in rows: ArraySlice<RecognizedTextLine>) -> String? {
        let tracking = #"\s*[A-Z]{0,6}\d{8,24}(?:[\s|｜丨]*(?:复制|物流电话))*$"#
        let names = PickupDirectory.couriers.flatMap(\.aliases).filter { $0.count >= 3 }
            .map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        let values = rows.compactMap { row -> String? in
            if let name = Core.capture(#"^[^\p{Han}\d]{0,8}("# + names + ")" + tracking, in: row.text) {
                return brand(name, directory: PickupDirectory.couriers)
            }
            // A compressed image may lose the small stroke distinguishing 申 from 甲.
            // Only the independent STO logo on this tracking row supports correction.
            guard row.height > 0, Core.matches("^甲通快递" + tracking, in: row.text),
                  rows.contains(where: {
                      $0.text.uppercased() == "STO" && $0.minX < row.minX && $0.height > 0
                          && abs($0.midY - row.midY) < row.height * 0.55
                  }) else { return nil }
            return "申通"
        }
        return values.count == 1 ? values.first : nil
    }

    /// A list can have no title at all. Require repeated parcel rows, not a
    /// single courier or an isolated number in a tracking history.
    static func hasCourierRows(_ text: String) -> Bool {
        let rows = text.components(separatedBy: .newlines)
        guard rows.count > 1 else { return false }
        let courier = Core.regex("(?:" + courierNames + ")")
        return rows.lazy.filter { row in
            guard let match = courier.firstMatch(in: row, range: NSRange(row.startIndex..., in: row)),
                  !Core.matches(unrelatedNumber, in: row) else { return false }
            return match.range.length == row.utf16.count
                || Core.matches(#"(?<![A-Za-z0-9-])[A-Z]?\d{1,8}(?:-\d{1,5})*(?![A-Za-z0-9-])"#, in: row)
        }.prefix(2).count == 2
    }

    private static func pickupPanels(_ group: [RecognizedTextLine], detail: Bool) -> [Card]? {
        // Vision may return a single line, or separate label, number and button.
        var rows = [[RecognizedTextLine]]()
        for line in group {
            if let first = rows.last?.first, first.height > 0, line.height > 0,
               abs(line.midY - first.midY) < max(line.height, first.height) * 0.55 {
                rows[rows.count - 1].append(line)
            } else { rows.append([line]) }
        }
        let text = rows.map { row in
            Core.normalize(row.sorted { $0.minX < $1.minX }.map(\.text).joined(separator: " "))
                .trimmingCharacters(in: .whitespaces)
        }
        let anchors = text.indices.filter { Core.matches(label, in: text[$0]) }
        guard !anchors.isEmpty else { return nil }
        let all = text.joined(separator: "\n")
        // Never discard a correction, local terminal state, or competing field
        // when narrowing the view. A distant map badge is checked separately.
        guard !Core.matches(#"更正|改为|更新为|旧码|原码|已取|已领|过期|失效|作废|退回|取件地址|取件地点|柜机地址"#, in: all) else { return nil }
        let closed = isClosed(all)
        var cards = [Card]()
        for i in anchors {
            guard let code = Core.capture("^" + label + #"[\s:：]*("# + Core.token + #")\s*(?:复制)?$"#, in: text[i]),
                  Core.validCode(code) else { return nil }
            let next = i + 1
            let j = next < rows.count && text[next] == "复制" ? next + 1 : next
            guard j < rows.count else { return nil }
            let parts = text[j].components(separatedBy: CharacterSet(charactersIn: "|｜丨"))
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2,
                  Core.matches(#"^[\p{Han}A-Za-z]{2,18}(?:快递柜|智能柜|自提柜|驿站|代收点|快递超市|智柜)$"#, in: parts[0]),
                  let site = safePlace(parts[1]), Core.matches(#"^[\p{Han}A-Za-z0-9()（）· -]{2,60}(?:柜|店|站|门|点|室|超市|前台)$"#, in: site),
                  !Core.matches(#"订单|物流|收货|收件|复制|号码保护"#, in: site) else { return nil }
            let top = rows[i][0], place = rows[j][0]
            if top.height > 0 && place.height > 0 {
                guard top.midY > place.midY, top.midY - place.midY <= max(top.height, place.height) * 3,
                      abs(top.minX - place.minX) <= 0.12 else { return nil }
            }
            if closed {
                guard detail, i > 1, top.height > 0,
                      text.indices.filter({ isClosed(text[$0]) }).allSatisfy({ index in
                          index < i && text[index].contains("已签收")
                              && rows[index][0].midY - top.midY > top.height * 5
                      }) else { return nil }
            }
            let service = brand(parts[0], directory: PickupDirectory.services)
            let courier = j + 1 < text.count && !anchors.contains(j + 1)
                ? Core.capture(#"^[^\p{Han}\d]{0,5}("# + courierNames + #")(?=$|[\s，,|｜0-9])"#, in: text[j + 1])
                : nil
            let panel = PickupPanel(code: code.uppercased(), location: site, service: service,
                                    courier: brand(courier, directory: PickupDirectory.couriers))
            let confidence = rows[i...j].joined().map(\.confidence).min() ?? 0
            cards.append(Card(text: "取件码 \(code)\n取件地点：\(site)", confidence: confidence,
                              panel: panel, checkDelivery: detail))
        }
        return cards
    }

    private static func checkedImageCandidate(_ item: ImagePickupCandidate, card: Card) -> ImagePickupCandidate? {
        var candidate = item
        if let panel = card.panel {
            // A panel can validate a model span, never originate a code.
            guard item.isLabelled, item.code == panel.code else { return nil }
            guard !item.locationRequiresConfirmation else { return item }
            let details = PickupDetails(carrier: panel.courier, service: panel.service)
            candidate = ImagePickupCandidate(code: item.code, location: panel.location,
                platform: panel.courier ?? panel.service, confidence: item.confidence,
                isLabelled: true, reviewIssue: item.reviewIssue, alternativeGroup: item.alternativeGroup,
                details: details.brandText == nil ? nil : details)
        } else if !item.isLabelled && !supportsUnlabelled(item.code, in: card.text) {
            return nil
        }
        if card.checkDelivery && candidate.reviewIssue == nil { candidate.reviewIssue = .deliveryStatus }
        return candidate
    }

    // An inferred place or a review flag alone is not evidence for a number.
    // Accept table rows, captions under a code and actual pickup instructions.
    private static func supportsUnlabelled(_ code: String, in text: String) -> Bool {
        let token = NSRegularExpression.escapedPattern(for: code)
        let rows = text.components(separatedBy: .newlines)
        let list = Core.matches(listCue, in: text) || hasCourierRows(text)
        let stacked = Core.matches(#"待取|待领|待自提|包裹列表|自提清单"#, in: text)
            && !Core.matches(label + #"[\s:：]*[A-Za-z0-9]"#, in: text)
        for i in rows.indices where Core.matches("(?<![A-Z0-9-])" + token + "(?![A-Z0-9-])", in: rows[i]) {
            let row = rows[i]
            if Core.matches(unrelatedNumber, in: row) {
                continue
            }
            if Core.matches(#"(?:凭|领取|取件|取货|开柜)[\s:：“「]*"# + token, in: row)
                || Core.matches(#"自提凭证|提取号|自取密钥|已入柜"#, in: row) { return true }
            let bare = Core.matches(#"^\s*"# + token + #"\s*(?:复制)?$"#, in: row)
            if bare, i > 0, Core.matches(unrelatedNumber, in: rows[i - 1]) { continue }
            if bare, i + 1 < rows.count,
               Core.matches(#"(?:上方|以上为|复制)"# + label, in: rows[i + 1]) { return true }
            if i > 0, Core.matches(label + #"明细"#, in: rows[i - 1]) { return true }
            if list && bare && (stacked || (i + 1 < rows.count &&
                Core.matches("^(?:" + courierNames + ")$", in: rows[i + 1]))) { return true }
            if list && Core.matches(courierNames + "|" + Core.placeSuffix + "|前台|店|岗亭", in: row) {
                return true
            }
        }
        return false
    }
}
