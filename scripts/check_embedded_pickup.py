"""Parity and negative tests for the exact FP32 model bundled in the iPhone target."""
import json
import subprocess
import sys
import tempfile
from pathlib import Path

from pickup_entities import DATA, ROOT, load_samples, parse

SWIFT = r'''
import Foundation
let asset = EmbeddedPickupModel.Asset(rawValue: CommandLine.arguments[3])!
let model = try EmbeddedPickupModel(url: URL(fileURLWithPath: CommandLine.arguments[1]), asset: asset)
do {
    _ = try EmbeddedPickupModel(url: URL(fileURLWithPath: CommandLine.arguments[2]), asset: asset)
    fatalError("bad asset accepted")
} catch EmbeddedPickupModel.Failure.asset {}
for text in ["", " \n\t"] {
    do {
        _ = try model.predict(text)
        fatalError("empty input accepted")
    } catch EmbeddedPickupModel.Failure.empty {}
}
_ = try model.predict(String(repeating: "件", count: 512))
do {
    _ = try model.predict(String(repeating: "件", count: 513))
    fatalError("truncated without warning")
} catch EmbeddedPickupModel.Failure.length {}
let decoder = JSONDecoder()
let encoder = JSONEncoder()
while let line = readLine() {
    let text = try decoder.decode(String.self, from: Data(line.utf8))
    let result = try model.predict(text)
    print(String(decoding: try encoder.encode(result), as: UTF8.self))
}
'''


def check(checkpoint, asset):
    import hashlib
    import torch
    from pickup_model import load
    torch.set_num_threads(1)
    versions = {
        "0ee58670f3a3232c14c13f03a4292b5a3955bc64e9d8b3a970c6a90d37f61743": "0.2.0",
        "365de5a8d67ae047b81eb80261196e3f891c5f1e4af376e67af0aff8046963d2": "0.2.1",
    }
    version = versions.get(hashlib.sha256(checkpoint.read_bytes()).hexdigest())
    if not version:
        raise ValueError('wrong reference checkpoint')
    asset = asset or ROOT/f'Shouxia/Resources/Pickup-{version}.sxmodel'
    reference = load(checkpoint)
    fixtures = load_samples(round6=True)
    fixtures += [parse(line.split('\t'), 'preview') for line in (DATA/'embedded/preview.tsv').read_text().splitlines()[1:]]
    texts = [x['text'] for x in fixtures] + [
        '📦【丰巢】开柜码０８１７５３。\r\n取件地址：新桥西门', '取件码０５－３－１８４６',
        '取件码 ８－＊＊＊、００３４', '收件人 A\u0301 取件码 0712',
        '【丰巢】验证码是461710。', '【丰巢】取件码是461710。', '取件码8'
    ]
    with tempfile.TemporaryDirectory() as temp:
        tmp = Path(temp)
        (tmp/'main.swift').write_text(SWIFT)
        bad = bytearray(asset.read_bytes())
        bad[-1] ^= 1
        (tmp/'bad').write_bytes(bad)
        subprocess.run(['xcrun','swiftc','-O','-swift-version','6',ROOT/'Shouxia/Services/EmbeddedPickupModel.swift',
                        tmp/'main.swift','-o',tmp/'test'],check=True)
        output = subprocess.check_output([tmp/'test',asset,tmp/'bad',version],input=''.join(json.dumps(t)+'\n' for t in texts),text=True)
    actual = output.splitlines()
    if len(actual)!=len(texts):
        raise AssertionError('missing prediction')
    for i,(line,text) in enumerate(zip(actual,texts)):
        if json.loads(line)!=reference.predict(text):
            raise AssertionError(f'prediction differs at row {i}')
    print(f'{len(actual)} complete span and parcel results match, including training fixtures for parity only')


if __name__ == '__main__':
    check(Path(sys.argv[1]), Path(sys.argv[2]) if len(sys.argv)>2 else None)
