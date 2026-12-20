// 라이브픽 iOS — 앱과 방송 확장이 함께 쓰는 상수·모델
import Foundation
import CoreGraphics

/// 서버·프로토콜 상수 (Android 앱 `Store.kt`, `MirrorService.kt`와 같은 값)
enum LP {
    static let host = "live.withpic.app"
    static let baseURL = URL(string: "https://live.withpic.app")!
    static let wsBase = "wss://live.withpic.app/ws/"

    /// 앱 ↔ 방송 확장이 파일을 주고받는 App Group
    static let appGroup = "group.app.withpic.livepic"
    static let appBundleID = "app.withpic.livepic"
    static let broadcastBundleID = "app.withpic.livepic.broadcast"

    /// 화질 프리셋 — Android `Preset(maxSide, fps, hevcMax, avcMax, jpegQ)`의 H.264·JPEG 값
    struct Preset {
        let maxSide: Int
        let fps: Int
        let bitrate: Int
        let jpegQuality: CGFloat
    }
    static let presets: [Preset] = [
        Preset(maxSide: 960, fps: 24, bitrate: 2_200_000, jpegQuality: 0.50),   // 절약
        Preset(maxSide: 1280, fps: 30, bitrate: 6_000_000, jpegQuality: 0.65),  // 자동
        Preset(maxSide: 1600, fps: 45, bitrate: 12_000_000, jpegQuality: 0.80), // 고화질
    ]
    static let qualityNames = ["절약", "자동", "고화질"]

    static let frameHeaderSize = 10
    static let chunkSize = 60_000                 // DataChannel 한 메시지 크기 상한 안쪽
    static let maxFrameBytes = 2 * 1024 * 1024 - 64

    /// iPhone이 차량에 알리는 코덱 (선호 순서). HEVC는 iOS에서 AVCC→hvc1 변환이 필요해 아직 보내지 않는다.
    static let caps = ["h264", "jpeg"]
}

/// 차량 세션 한 건 (QR 한 장 = 한 세션)
/// - key: 처음엔 QR 키 K, 확인코드 승인 뒤엔 폰이 만든 K2
/// - cid: 승인한 차량 화면 표시. 이후 다른 화면은 거부된다
struct CarSession: Codable, Equatable {
    var channel: String
    var key: String
    var cid: String?

    var isPaired: Bool { cid != nil }
}

/// QR(또는 App Link) 문자열에서 세션 추출 — 우리 서버 주소의 QR만 허용
enum QRCode {
    // https://live.withpic.app/j#<채널22자>.<키43자>
    private static let hashPattern = try! NSRegularExpression(
        pattern: "^https://([A-Za-z0-9.-]+)/j#([A-Za-z0-9_-]{22})\\.([A-Za-z0-9_-]{43})$")
    // https://live.withpic.app/j?q=<채널>.<키>  (설치 안내 페이지의 '앱에서 열기')
    private static let queryPattern = try! NSRegularExpression(
        pattern: "^https://([A-Za-z0-9.-]+)/j\\?q=([A-Za-z0-9_-]{22})\\.([A-Za-z0-9_-]{43})$")
    // 앱에 붙여넣은 "<채널>.<키>" 그대로
    private static let barePattern = try! NSRegularExpression(
        pattern: "^([A-Za-z0-9_-]{22})\\.([A-Za-z0-9_-]{43})$")

    static func parse(_ raw: String) -> CarSession? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let full = NSRange(text.startIndex..<text.endIndex, in: text)
        for (re, channelGroup) in [(hashPattern, 2), (queryPattern, 2)] {
            if let m = re.firstMatch(in: text, range: full),
               let hostRange = Range(m.range(at: 1), in: text),
               let chRange = Range(m.range(at: channelGroup), in: text),
               let keyRange = Range(m.range(at: channelGroup + 1), in: text) {
                guard String(text[hostRange]) == LP.host else { continue }
                let channel = String(text[chRange])
                let key = String(text[keyRange])
                guard let bytes = Base64URL.decode(key), bytes.count == 32 else { return nil }
                return CarSession(channel: channel, key: key)
            }
        }
        if let m = barePattern.firstMatch(in: text, range: full),
           let chRange = Range(m.range(at: 1), in: text),
           let keyRange = Range(m.range(at: 2), in: text) {
            let key = String(text[keyRange])
            guard let bytes = Base64URL.decode(key), bytes.count == 32 else { return nil }
            return CarSession(channel: String(text[chRange]), key: key)
        }
        return nil
    }
}

/// base64url (패딩 없음) — 서버·안드로이드와 같은 표기
enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ text: String) -> Data? {
        var s = text.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let pad = (4 - s.count % 4) % 4
        if pad > 0 { s += String(repeating: "=", count: pad) }
        return Data(base64Encoded: s)
    }
}
