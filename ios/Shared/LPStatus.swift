// 앱 ↔ 방송 확장 다리 — App Group 안의 두 파일(status.json / command.json)로 상태와 명령을 주고받는다
//  iOS는 앱과 확장이 서로 다른 프로세스라, 안드로이드의 '서비스 상태 읽기 / 알림 버튼'을 이 파일 교환으로 대신한다.
import Foundation

/// 방송 확장이 계속 덮어쓰는 현재 상태
struct LiveStatus: Codable, Equatable {
    enum Phase: String, Codable {
        case idle          // 아직 시작 안 함
        case connecting    // 서버 연결 중
        case waitingCar    // 차량 화면이 열리기를 기다리는 중
        case pairing       // 확인코드 대조 중
        case awaitingCar   // 폰은 확인함, 차량의 '맞아요' 대기
        case streaming     // 송출 중
        case stopped
        case failed
    }

    var phase: Phase = .idle
    var text: String = ""
    var sas: String = ""
    var codec: String = ""
    var width: Int = 0
    var height: Int = 0
    var kbps: Int = 0
    var fps: Int = 0
    var rtt: Int = 0
    var link: String = "relay"      // relay | p2p
    var p2pWhy: String = ""
    var error: String = ""
    var updated: Double = 0

    var isStreaming: Bool { phase == .streaming }

    static let stopped = LiveStatus(phase: .stopped)

    func isFresh(_ maxAge: Double = 20) -> Bool {
        Date().timeIntervalSince1970 - updated < maxAge
    }
}

/// 앱 → 확장 명령
struct LPCommand: Codable {
    enum Kind: String, Codable {
        case confirm      // 확인코드 '맞아요'
        case stop         // 송출 중지
        case quality      // 화질 변경 (value = 0/1/2)
        case p2p          // 같은 망 직접 연결 켜기/끄기 (value = 0/1)
        case keyframe     // 키프레임 요청
    }
    var kind: Kind
    var value: Int = 0
    var at: Double = 0
}

/// App Group 공유 파일
enum LPShare {
    private static var container: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: LP.appGroup)
    }
    private static var statusURL: URL? { container?.appendingPathComponent("status.json") }
    private static var commandURL: URL? { container?.appendingPathComponent("command.json") }

    // ───────── 상태 ─────────
    static func writeStatus(_ status: LiveStatus) {
        guard let url = statusURL else { return }
        var s = status
        s.updated = Date().timeIntervalSince1970
        guard let data = try? JSONEncoder().encode(s) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func readStatus() -> LiveStatus {
        guard let url = statusURL, let data = try? Data(contentsOf: url),
              let s = try? JSONDecoder().decode(LiveStatus.self, from: data) else { return LiveStatus() }
        return s
    }

    static func clearStatus() {
        if let url = statusURL { try? FileManager.default.removeItem(at: url) }
    }

    // ───────── 명령 ─────────
    static func send(_ command: LPCommand) {
        guard let url = commandURL else { return }
        var c = command
        c.at = Date().timeIntervalSince1970
        guard let data = try? JSONEncoder().encode(c) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// 확장이 명령을 가져가며 파일을 지운다 (한 번만 실행)
    static func takeCommand(notBefore lastSeen: Double) -> LPCommand? {
        guard let url = commandURL, let data = try? Data(contentsOf: url),
              let c = try? JSONDecoder().decode(LPCommand.self, from: data) else { return nil }
        guard c.at > lastSeen else { return nil }
        try? FileManager.default.removeItem(at: url)
        return c
    }
}
