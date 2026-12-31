import Accelerate
import CryptoKit
import Foundation

/// One Unicode scalar per time step, including CR and LF.
struct EmbeddedPickupModel {
    static let limit = 512

    enum Asset: String, Sendable {
        case standard = "0.2.0"
        case forwarded = "0.2.1"

        var digest: String {
            switch self {
            case .standard: "a1848f882bf21b2e72e32ac5509173c464869f78d42fec102a97cd2cb9eaaa28"
            case .forwarded: "1cdd364f02f61ccb9c9802a72063206bf1bf3f7534d9ec4f7a291674d3b3d979"
            }
        }
    }

    enum Failure: LocalizedError {
        case asset, length, empty, numerical
        var errorDescription: String? {
            switch self {
            case .asset: "模型缺失或校验失败，请重新构建应用。"
            case .length: "一次最多对比 512 个字符，请分段输入。"
            case .empty: "请输入取件通知。"
            case .numerical: "模型计算异常，未生成结果。"
            }
        }
    }

    struct Span: Codable, Equatable, Sendable {
        let label: String
        let start: Int
        let end: Int
        let value: String
    }

    struct Prediction: Codable, Sendable {
        var entities: [Span]
        var parcels: [[String: Span]]
    }

    private struct Header: Decodable {
        let version, architecture: String
        let vocab: [String: Int]
        let tags: [String]
    }

    private struct Direction {
        let input, recurrent, inputBias, recurrentBias: [Float]
    }

    private let header: Header
    private let embedding, shape, position, length, head, bias, link: [Float]
    private let forward, backward: Direction

    static func bundledURL(_ asset: Asset = .standard) throws -> URL {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let url = bundle.url(forResource: "Pickup-" + asset.rawValue, withExtension: "sxmodel")
        else { throw Failure.asset }
        return url
    }

    init(url: URL, asset: Asset = .standard) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        // Pin the full artifact before using the fixed dimension offsets below.
        guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == asset.digest,
              data.prefix(4) == Data("SX01".utf8) else { throw Failure.asset }
        let start = 8 + data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self))) }
        guard data.count == start + 56344 * 4 else { throw Failure.asset }
        let h = try JSONDecoder().decode(Header.self, from: data[8..<start])
        guard h.version == asset.rawValue, h.architecture == "pickup-gru-v2",
              h.vocab.count == 692, h.tags.count == 35 else { throw Failure.asset }
        header = h
        var offset = start
        func read(_ count: Int) -> [Float] {
            var values = [Float](repeating: 0, count: count)
            let end = offset + count * 4
            _ = values.withUnsafeMutableBytes { data.copyBytes(to: $0, from: offset..<end) }
            offset = end
            return values
        }
        func matrix(_ rows: Int, _ cols: Int) -> [Float] {
            let values = read(rows * cols)
            var transposed = [Float](repeating: 0, count: values.count)
            vDSP_mtrans(values, 1, &transposed, 1, vDSP_Length(cols), vDSP_Length(rows))
            return transposed
        }
        func direction() -> Direction {
            Direction(input: matrix(144, 56), recurrent: matrix(144, 48),
                      inputBias: read(144), recurrentBias: read(144))
        }
        embedding = read(694 * 32)
        shape = read(8 * 8)
        position = read(5 * 8)
        length = read(11 * 8)
        forward = direction()
        backward = direction()
        head = matrix(35, 96)
        bias = read(35)
        link = read(21)
    }

    func predict(_ text: String) throws -> Prediction {
        guard text.unicodeScalars.prefix(Self.limit + 1).count <= Self.limit else { throw Failure.length }
        let chars = Array(text.unicodeScalars)
        guard !chars.allSatisfy({ $0.properties.isWhitespace }) else { throw Failure.empty }
        let input = encode(chars)
        var hidden = [Float](repeating: 0, count: chars.count * 96)
        run(forward, input, reverse: false, hidden: &hidden)
        run(backward, input, reverse: true, hidden: &hidden)
        let logits = project(hidden, head, width: 96, outputs: 35)
        guard logits.allSatisfy(\.isFinite) else { throw Failure.numerical }
        let spans = decode(chars, logits)
        return Prediction(entities: spans, parcels: pair(chars, spans))
    }

    private func encode(_ chars: [Unicode.Scalar]) -> [Float] {
        // Use width folding only for shape. Vocab lookup uses per-scalar NFKC.
        let folded = chars.map { (0xFF01...0xFF5E).contains($0.value) ? Unicode.Scalar($0.value - 65248)! : $0 }
        func digit(_ v: UInt32) -> Bool { (48...57).contains(v) }
        func latin(_ v: UInt32) -> Bool { (65...90).contains(v) || (97...122).contains(v) }
        func token(_ c: Unicode.Scalar) -> Bool { digit(c.value) || latin(c.value) || c == "*" || c == "×" }
        var result = [Float]()
        result.reserveCapacity(chars.count * 56)
        func embed(_ i: Int, _ kind: Int, _ pos: Int, _ size: Int) {
            let c = chars[i]
            var s = c.isASCII ? String(c) : String(c).precomposedStringWithCompatibilityMapping
            if s.unicodeScalars.allSatisfy({ $0.properties.numericType == .decimal }) { s = "<digit>" }
            else if s.unicodeScalars.allSatisfy({ latin($0.value) }) { s = "<latin>" }
            let row = (header.vocab[s] ?? 1) * 32
            result.append(contentsOf: embedding[row..<(row + 32)])
            result.append(contentsOf: shape[(kind * 8)..<(kind * 8 + 8)])
            result.append(contentsOf: position[(pos * 8)..<(pos * 8 + 8)])
            result.append(contentsOf: length[(size * 8)..<(size * 8 + 8)])
        }
        var i = 0
        while i < chars.count {
            let c = folded[i]
            guard token(c) else {
                let isLetter: Bool
                switch c.properties.generalCategory {
                case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: isLetter = true
                default: isLetter = false
                }
                embed(i, isLetter ? 1 : c.properties.isWhitespace ? 2 : 3, 0, 0)
                i += 1
                continue
            }
            var end = i + 1
            while end < folded.count {
                if token(folded[end]) { end += 1 }
                else if folded[end] == "-", end + 1 < folded.count, token(folded[end + 1]) { end += 2 }
                else { break }
            }
            let run = folded[i..<end]
            let kind = run.allSatisfy { digit($0.value) } ? 4 : run.allSatisfy { latin($0.value) } ? 5 :
                run.contains("*") || run.contains("×") ? 6 : 7
            for j in i..<end {
                embed(j, kind, 1 + (j == i ? 1 : 0) + (j == end - 1 ? 2 : 0), min(end - i, 10))
            }
            i = end
        }
        return result
    }

    private func project(_ x: [Float], _ w: [Float], width: Int, outputs: Int) -> [Float] {
        let rows = x.count / width
        var y = [Float](repeating: 0, count: rows * outputs)
        vDSP_mmul(x, 1, w, 1, &y, 1, vDSP_Length(rows), vDSP_Length(outputs), vDSP_Length(width))
        return y
    }

    private func run(_ d: Direction, _ input: [Float], reverse: Bool, hidden: inout [Float]) {
        let x = project(input, d.input, width: 56, outputs: 144)
        let n = input.count / 56
        var h = [Float](repeating: 0, count: 48)
        var recurrent = [Float](repeating: 0, count: 144)
        for step in 0..<n {
            let i = reverse ? n - 1 - step : step
            vDSP_mmul(h, 1, d.recurrent, 1, &recurrent, 1, 1, 144, 48)
            // PyTorch r,z,n order. Apply reset after projecting the previous state, including its bias.
            for j in 0..<48 {
                let k = 144 * i + j
                let r = 1 / (1 + expf(-(x[k] + d.inputBias[j] + (recurrent[j] + d.recurrentBias[j]))))
                let z = 1 / (1 + expf(-(x[k+48] + d.inputBias[j+48] + (recurrent[j+48] + d.recurrentBias[j+48]))))
                let v = tanhf(x[k+96] + d.inputBias[j+96] + r * (recurrent[j+96] + d.recurrentBias[j+96]))
                h[j] = v + z * (h[j] - v)
                hidden[i * 96 + (reverse ? 48 : 0) + j] = h[j]
            }
        }
    }

    // Viterbi over legal BIO transitions. Keep the first candidate on ties.
    private func decode(_ text: [Unicode.Scalar], _ logits: [Float]) -> [Span] {
        var parents = [Int](repeating: 0, count: logits.count)
        var scores = [Float](repeating: -.infinity, count: 35)
        var best = 0
        for i in text.indices {
            let base = i * 35
            for j in 0..<35 {
                if j != 0 && j.isMultiple(of: 2) {
                    parents[base+j] = scores[j] > scores[j-1] ? j : j-1
                } else { parents[base+j] = best }
            }
            var next = [Float](repeating: 0, count: 35)
            best = 0
            for j in 0..<35 {
                let previous: Float = i > 0 ? scores[parents[base+j]] : (j > 0 && j % 2 == 0 ? -.infinity : 0)
                next[j] = previous + (logits[base+j] + bias[j])
                if next[j] > next[best] { best = j }
            }
            scores = next
        }
        var spans: [Span] = []
        var end = text.count
        for i in text.indices.reversed() {
            if best == 0 { end = i }
            else if best % 2 == 1 {
                spans.append(Span(label: String(header.tags[best].dropFirst(2)), start: i, end: end,
                                  value: String(String.UnicodeScalarView(text[i..<end]))))
                end = i
            }
            best = parents[i * 35 + best]
        }
        return spans.reversed()
    }

    private func pair(_ text: [Unicode.Scalar], _ spans: [Span]) -> [[String: Span]] {
        let codes = spans.filter { $0.label == "CODE" }
        let fields = ["PLACE", "CARRIER", "SERVICE"].map { kind in spans.filter { $0.label == kind } }
        var lines = [0]
        for c in text { lines.append(lines.last! + (c == "\n" ? 1 : 0)) }
        func line(_ s: Span) -> Int { lines[s.start] }
        func flag(_ x: Bool) -> Float { x ? 1 : 0 }
        let codeLines = Set(codes.map(line))
        let stops = Set("。！？；!?;".unicodeScalars)
        return codes.enumerated().map { ci, code in
            var parcel = ["CODE": code]
            for options in fields where !options.isEmpty {
                var best: Float = 0  // a field may be absent
                let aligned = codes.count == options.count && codes.count > 1
                let hasField = options.contains { line($0) == line(code) }
                for (fi, f) in options.enumerated() {
                    let first = code.start < f.start
                    let a = first ? code.end : f.end
                    let b = first ? f.start : code.start
                    let gap = text[a..<b]
                    let middle = spans.lazy.filter { $0.start >= a && $0.start < b }
                    let boundary = gap.contains { stops.contains($0) }
                    let different = line(code) != line(f)
                    let features: [Float] = [
                        flag(first), Float(log1p(Double(b-a))), Float(lines[b]-lines[a]), flag(boundary),
                        flag(gap.contains("【") || gap.contains("】")), flag(gap.contains("另")),
                        flag(middle.contains { $0.label == "CODE" }), flag(middle.contains { $0.label == f.label }),
                        flag(middle.contains { $0.label == "CARRIER" || $0.label == "SERVICE" }),
                        flag(middle.contains { $0.label == "PARTIAL" }),
                        flag(aligned && ci == fi), flag(aligned && ci != fi),
                        flag(options.count == 1), flag(codes.count > 1), flag(!different),
                        flag(different && codeLines.contains(line(f))), flag(different && hasField),
                        flag(gap.contains("【")), flag(options.count > 1 && lines[b] > lines[a]),
                        flag(codes.count > 1 && boundary)
                    ]
                    var score = link[20]
                    for j in features.indices { score += features[j] * link[j] }
                    if score > best { best = score; parcel[f.label] = f }
                }
            }
            return parcel
        }
    }
}
