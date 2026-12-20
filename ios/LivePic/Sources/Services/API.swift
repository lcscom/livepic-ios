// 서버 API — 로그인(접속코드·카카오 교환), 로그아웃, 버전, 앱 업데이트 확인
import Foundation

enum APIError: LocalizedError {
    case http(Int, String)
    case network(String)
    case decoding

    var errorDescription: String? {
        switch self {
        case .http(let code, let body):
            switch code {
            case 401: return "접속코드가 맞지 않아요"
            case 403: return "이 계정은 사용할 수 없어요"
            case 404: return "이 서버에서는 꺼져 있는 기능이에요"
            case 429: return "시도가 너무 많아요 — 잠시 후 다시"
            case 503: return "서버 설정이 필요해요"
            default: return "로그인 실패 (\(code)) \(body)"
            }
        case .network(let message): return "연결 실패 — \(message)"
        case .decoding: return "응답을 읽지 못했어요"
        }
    }
}

enum API {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    static func get(_ path: String, token: String? = nil) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: LP.baseURL.absoluteString + path)!)
        request.httpMethod = "GET"
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        return try await run(request)
    }

    static func post(_ path: String, body: [String: Any], token: String? = nil) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: LP.baseURL.absoluteString + path)!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [])
        return try await run(request)
    }

    private static func run(_ request: URLRequest) async throws -> [String: Any] {
        do {
            let (data, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let text = String(data: data, encoding: .utf8) ?? ""
            guard (200..<300).contains(code) else { throw APIError.http(code, String(text.prefix(120))) }
            guard let obj = try? JSONSerialization.jsonObject(with: data, options: []),
                  let dict = obj as? [String: Any] else { throw APIError.decoding }
            return dict
        } catch let error as APIError {
            throw error
        } catch {
            throw APIError.network(error.localizedDescription)
        }
    }

    // ───────── 로그인 ─────────
    static func deviceName() -> String {
        var system = utsname()
        uname(&system)
        let machine = withUnsafePointer(to: &system.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
        return "iPhone " + String(machine.prefix(12))
    }

    static func loginWithCode(_ code: String) async throws -> (token: String, nick: String) {
        let r = try await post("/api/auth/code", body: ["code": code, "device": deviceName()])
        guard let token = r["token"] as? String, token.hasPrefix("lp_") else { throw APIError.decoding }
        return (token, (r["nick"] as? String) ?? "접속코드 사용자")
    }

    static func exchangeKakao(code: String, verifier: String) async throws -> (token: String, nick: String) {
        let r = try await post("/api/auth/exchange", body: [
            "code": code, "verifier": verifier, "device": deviceName(),
        ])
        guard let token = r["token"] as? String, token.hasPrefix("lp_") else { throw APIError.decoding }
        return (token, (r["nick"] as? String) ?? "카카오 사용자")
    }

    /// 서버가 지원하는 로그인 수단 (버튼 숨김 판단) — v1.0.26: 게스트 로그인 제거
    struct Providers { var kakao = true; var google = false; var code = true }

    static func providers() async -> Providers {
        var p = Providers()
        if let r = try? await get("/api/auth/providers") {
            p.kakao = (r["kakao"] as? Bool) ?? true
            p.google = (r["google"] as? Bool) ?? false
            p.code = (r["code"] as? Bool) ?? true
        }
        return p
    }

    static func logout(token: String) async {
        _ = try? await post("/api/auth/logout", body: [:], token: token)
    }

    // ───────── 버전 ─────────
    static func serverVersion() async -> String {
        if let r = try? await get("/api/version"), let label = r["label"] as? String, !label.isEmpty {
            return label
        }
        return ""
    }

    /// App Store 최신 버전과 비교 (스토어에 없으면 빈 문자열)
    static func latestStoreVersion() async -> String {
        guard let url = URL(string: "https://itunes.apple.com/lookup?bundleId=" + LP.appBundleID),
              let (data, _) = try? await session.data(from: url),
              let obj = try? JSONSerialization.jsonObject(with: data, options: []),
              let root = obj as? [String: Any],
              let results = root["results"] as? [[String: Any]],
              let first = results.first,
              let version = first["version"] as? String else { return "" }
        return version
    }
}
