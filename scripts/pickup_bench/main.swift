import Foundation

typealias Compare = PickupComparison
struct Input: Decodable {
    let id: String
    let text: String
    let channel: Compare.Channel
}
struct Run: Encodable {
    let id: String
    let rules: Compare.Result
    let model: Compare.Result
    let hybrid: Compare.Result
    let hybridMS: [Double]
    let rulesMS: [Double]
    let warmMS: [Double]
    let loadMS: [Double]
    let totalMS: [Double]
}

let url = URL(fileURLWithPath: CommandLine.arguments[1])
let recognizer = HybridPickupRecognizer(load: { asset in
    let source = asset == .standard ? url : url.deletingLastPathComponent().appendingPathComponent("Pickup-0.2.1.sxmodel")
    let model = try EmbeddedPickupModel(url: source, asset: asset)
    return { try model.predict($0) }
})
let repeats = Int(CommandLine.arguments[2])!
let decoder = JSONDecoder()
let encoder = JSONEncoder()
let rows = try String(contentsOfFile: CommandLine.arguments[3], encoding: .utf8).split(separator: "\n").map {
    try decoder.decode(Input.self, from: Data($0.utf8))
}
let first = rows[0]
let (resident, firstLoad) = try Compare.measured { try EmbeddedPickupModel(url: url) }
let (_, firstModel) = try Compare.measured { try Compare.predicted(resident, first.text) }
let (_, firstRules) = try Compare.measured { try Compare.rules(first.text, channel: first.channel) }
print(String(decoding: try encoder.encode(["loadMS": firstLoad, "predictMS": firstModel, "rulesMS": firstRules]), as: UTF8.self))
if repeats == 0 { exit(0) }
for (i,row) in rows.enumerated() {
    let rules = try Compare.rules(row.text, channel: row.channel)
    let model = try Compare.predicted(resident, row.text)
    let hybrid = try Compare.hybrid(row.text, channel: row.channel, recognizer: recognizer)
    var ht = [Double]()
    var rt = [Double](), mt = [Double](), lt = [Double](), total = [Double]()
    for j in 0..<repeats {
        // Rotate execution order. Include preprocessing and result construction.
        for k in 0..<4 {
            try autoreleasepool {
                switch (k + i + j) % 4 {
                case 0:
                    let (r, t) = try Compare.measured { try Compare.rules(row.text, channel: row.channel) }
                    precondition(r.items == rules.items && r.status == rules.status)
                    rt.append(t)
                case 1:
                    let (m, t) = try Compare.measured { try Compare.predicted(resident, row.text) }
                    precondition(m.items == model.items)
                    mt.append(t)
                case 2:
                    let (h, t) = try Compare.measured { try Compare.hybrid(row.text, channel: row.channel, recognizer: recognizer) }
                    precondition(h.items == hybrid.items && h.status == hybrid.status && h.fallback == hybrid.fallback)
                    ht.append(t)
                default:
                    let (instance, load) = try Compare.measured { try EmbeddedPickupModel(url: url) }
                    let (m, t) = try Compare.measured { try Compare.predicted(instance, row.text) }
                    precondition(m.items == model.items)
                    lt.append(load)
                    total.append(load+t)
                }
            }
        }
    }
    let run = Run(id: row.id, rules: rules, model: model, hybrid: hybrid, hybridMS: ht, rulesMS: rt, warmMS: mt, loadMS: lt, totalMS: total)
    print(String(decoding: try encoder.encode(run), as: UTF8.self))
}
