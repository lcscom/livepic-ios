// 라이브픽 iOS 저장소 — 앱과 방송 확장이 App Group 한 곳을 함께 읽고 쓴다
import Foundation

/// 로그인 토큰·세션·설정. App Group 컨테이너의 UserDefaults(데이터 보호 적용)에 둔다.
final class LPStore {
    static let shared = LPStore()

    private let defaults: UserDefaults
    private let queue = DispatchQueue(label: "app.withpic.livepic.store")

    init() {
        defaults = UserDefaults(suiteName: LP.appGroup) ?? .standard
    }

    private func read(_ key: String) -> String? { queue.sync { defaults.string(forKey: key) } }
    private func write(_ key: String, _ value: String?) {
        queue.sync {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
    }

    // ───────── 로그인 ─────────
    var token: String? { get { read("token") } set { write("token", newValue) } }
    var nick: String? { get { read("nick") } set { write("nick", newValue) } }
    /// 카카오 로그인 PKCE verifier (진행 중에만)
    var verifier: String? { get { read("verifier") } set { write("verifier", newValue) } }

    // ───────── 차량 세션 ─────────
    /// 로그인 전에 찍은 QR — 로그인하면 바로 연결
    var pending: CarSession? {
        get { session("pending") }
        set { putSession("pending", newValue) }
    }
    /// 마지막 차량 (다시 연결)
    var last: CarSession? {
        get { session("last") }
        set { putSession("last", newValue) }
    }

    private func session(_ key: String) -> CarSession? {
        guard let raw = read(key), let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(CarSession.self, from: data)
    }
    private func putSession(_ key: String, _ value: CarSession?) {
        guard let value, let data = try? JSONEncoder().encode(value) else { return write(key, nil) }
        write(key, String(data: data, encoding: .utf8))
    }

    // ───────── 설정 ─────────
    /// 0 절약 · 1 자동 · 2 고화질
    var quality: Int {
        get { queue.sync { defaults.object(forKey: "quality") as? Int ?? 1 } }
        set { queue.sync { defaults.set(newValue, forKey: "quality") } }
    }
    /// 같은 와이파이·핫스팟이면 서버를 거치지 않고 차량에 직접 연결 (기본 켬)
    var p2p: Bool {
        get { queue.sync { defaults.object(forKey: "p2p") as? Bool ?? true } }
        set { queue.sync { defaults.set(newValue, forKey: "p2p") } }
    }
    /// 마지막 종료 사유 (앱 화면 안내용)
    var lastError: String? { get { read("lastError") } set { write("lastError", newValue) } }

    func logout() {
        token = nil
        nick = nil
        verifier = nil
    }
}
