// 라이브픽 iOS 암호 모듈 — 웹(WebCrypto)·서버·안드로이드(`MirrorCrypto.java`)와 같은 규칙
//  · 키 유도: HKDF-SHA256(salt = 32바이트 0, info = "livepic/" + 용도) → 32바이트
//  · 메시지: IV(12) ‖ AES-256-GCM(평문) ‖ 태그(16), AAD 지원
//  · 페어링: ECDH P-256 (공개키 = 0x04‖X‖Y 65바이트, 공유비밀 = X좌표 32바이트)
import Foundation
import CryptoKit
import Security

enum LPCrypto {

    // ───────── 키 유도 ─────────
    static func hkdf(_ ikm: Data, _ info: String) -> Data {
        let key = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: ikm),
            salt: Data(repeating: 0, count: 32),
            info: Data("livepic/".utf8) + Data(info.utf8),
            outputByteCount: 32)
        return key.withUnsafeBytes { Data($0) }
    }

    /// 세션 키 한 벌: 영상 복호 키(kFrame) · 제어 키(kCtl) · 차량 인증값(authV)
    struct Keys {
        var frame: SymmetricKey
        var ctl: SymmetricKey
        var auth: Data
    }

    static func deriveKeys(_ baseKey: Data) -> Keys {
        Keys(frame: SymmetricKey(data: hkdf(baseKey, "mirror-frame")),
             ctl: SymmetricKey(data: hkdf(baseKey, "mirror-ctl")),
             auth: hkdf(baseKey, "mirror-auth"))
    }

    // ───────── AES-256-GCM ─────────
    static func seal(_ key: SymmetricKey, _ plain: Data, aad: Data) -> Data? {
        do {
            let box = try AES.GCM.seal(plain, using: key,
                                       nonce: AES.GCM.Nonce(),
                                       authenticating: aad)
            return box.combined   // nonce(12) + 암호문 + 태그(16)
        } catch { return nil }
    }

    static func open(_ key: SymmetricKey, _ buf: Data, aad: Data) -> Data? {
        guard buf.count >= 28 else { return nil }
        do {
            let box = try AES.GCM.SealedBox(combined: buf)
            return try AES.GCM.open(box, using: key, authenticating: aad)
        } catch { return nil }
    }

    // ───────── 페어링 (ECDH P-256) ─────────
    static func newKeyPair() -> P256.KeyAgreement.PrivateKey { P256.KeyAgreement.PrivateKey() }

    static func rawPublicKey(_ key: P256.KeyAgreement.PrivateKey) -> Data {
        key.publicKey.x963Representation   // 0x04 ‖ X(32) ‖ Y(32)
    }

    /// 상대 공개키(65바이트)와 ECDH → 공유 비밀 X좌표 32바이트 (WebCrypto deriveBits 256과 동일)
    static func sharedSecret(_ mine: P256.KeyAgreement.PrivateKey, peerRaw: Data) -> Data? {
        guard peerRaw.count == 65, peerRaw.first == 0x04 else { return nil }
        guard let peer = try? P256.KeyAgreement.PublicKey(x963Representation: peerRaw) else { return nil }
        guard let secret = try? mine.sharedSecretFromKeyAgreement(with: peer) else { return nil }
        return secret.withUnsafeBytes { Data($0) }
    }

    /// 약속값 cm = SHA-256("livepic/commit" ‖ P ‖ C ‖ np) — 차량이 대조한다
    static func commit(phonePub: Data, carPub: Data, np: Data) -> Data {
        var d = Data("livepic/commit".utf8)
        d.append(phonePub); d.append(carPub); d.append(np)
        return Data(SHA256.hash(data: d))
    }

    /// 확인코드 6자리 = HMAC-SHA256(HKDF(K,"sas"), C‖P‖np‖nc) 앞 4바이트 % 1,000,000
    static func sas(qrKey: Data, carPub: Data, phonePub: Data, np: Data, nc: Data) -> String {
        let sk = SymmetricKey(data: hkdf(qrKey, "sas"))
        var msg = Data()
        msg.append(carPub); msg.append(phonePub); msg.append(np); msg.append(nc)
        let mac = HMAC<SHA256>.authenticationCode(for: msg, using: sk)
        let bytes = Array(mac.prefix(4))
        let value = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
        let n = String(format: "%06u", value % 1_000_000)
        let mid = n.index(n.startIndex, offsetBy: 3)
        return n[..<mid] + " " + n[mid...]
    }

    /// K2 = HKDF(ECDH 공유비밀 ‖ QR 키, "k2")
    static func k2(shared: Data, qrKey: Data) -> Data {
        var ikm = Data()
        ikm.append(shared); ikm.append(qrKey)
        return hkdf(ikm, "k2")
    }

    // ───────── 기타 ─────────
    static func random(_ n: Int) -> Data {
        var data = Data(count: n)
        _ = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, n, $0.baseAddress!) }
        return data
    }

    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    static func sha256(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
}
