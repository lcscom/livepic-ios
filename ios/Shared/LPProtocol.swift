// 라이브픽 프로토콜 패킷 — 영상 프레임 헤더와 제어(ctl) 메시지
//  프레임: [0xB2][sid 4][seq u32][flags 1] ‖ AES-GCM(영상)   ← 헤더 10바이트가 AAD (위조 불가)
//  제어   : {"type":"ctl","c":base64(IV‖암호문)}             ← AAD "ctl:p2c" / "ctl:c2p"
import Foundation
import CryptoKit

/// 영상 프레임 헤더 (서버·차량이 그대로 읽는다)
struct FrameHeader {
    static let magic: UInt8 = 0xB2

    /// [0xB2][sid 4][순번 4][키프레임 여부 1]
    static func make(sid: Data, seq: UInt32, key: Bool) -> Data {
        var h = Data(capacity: LP.frameHeaderSize)
        h.append(magic)
        h.append(sid)
        h.append(UInt8((seq >> 24) & 0xff))
        h.append(UInt8((seq >> 16) & 0xff))
        h.append(UInt8((seq >> 8) & 0xff))
        h.append(UInt8(seq & 0xff))
        h.append(key ? 1 : 0)
        return h
    }
}

/// 제어 채널 직렬화 — 차량(`car.js`)과 같은 형식
enum LPCtl {
    static let aadPhoneToCar = Data("ctl:p2c".utf8)
    static let aadCarToPhone = Data("ctl:c2p".utf8)

    /// 폰 → 차량: {"type":"ctl","c":"…"}
    static func seal(_ payload: [String: Any], key: SymmetricKey) -> String? {
        guard let json = try? JSONSerialization.data(withJSONObject: payload, options: []),
              let sealed = LPCrypto.seal(key, json, aad: aadPhoneToCar) else { return nil }
        let msg: [String: Any] = ["type": "ctl", "c": sealed.base64EncodedString()]
        guard let out = try? JSONSerialization.data(withJSONObject: msg, options: []),
              let text = String(data: out, encoding: .utf8) else { return nil }
        return text
    }

    /// 차량 → 폰: 암호문에서 JSON 꺼내기
    static func open(_ base64: String, key: SymmetricKey) -> [String: Any]? {
        guard let raw = Data(base64Encoded: base64),
              let plain = LPCrypto.open(key, raw, aad: aadCarToPhone),
              let obj = try? JSONSerialization.jsonObject(with: plain, options: []),
              let dict = obj as? [String: Any] else { return nil }
        return dict
    }
}
