// 중계 서버 웹소켓 — 안드로이드 `OkHttp WebSocket` 자리를 `URLSessionWebSocketTask`가 맡는다
//  · wss://live.withpic.app/ws/{채널}?role=phone  + Authorization: Bearer {토큰}
//  · 첫 메시지로 세션 등록 {"type":"reg","v":검증값} 을 보낸다
//  · 영상은 바이너리, 제어는 텍스트(JSON) — 서버는 암호문을 그대로 전달만 한다
import Foundation

final class Relay: NSObject {
    private let queue: DispatchQueue
    private var session: URLSession!
    private var task: URLSessionWebSocketTask?
    private var closing = false
    private var cleaned = false

    var onOpen: (() -> Void)?
    var onText: ((String) -> Void)?
    /// (닫힘 코드, 사유) — HTTP 거절(401·429 등)은 code 0으로 온다
    var onClose: ((Int, String) -> Void)?

    init(queue: DispatchQueue) {
        self.queue = queue
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 15
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func connect(channel: String, token: String) {
        guard let url = URL(string: LP.wsBase + channel + "?role=phone") else { return }
        var request = URLRequest(url: url)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 15
        closing = false
        cleaned = false
        let t = session.webSocketTask(with: request)
        task = t
        t.resume()
        receive(t)
    }

    /// 큐에 넣기만 하고 바로 돌아온다 (영상 프레임마다 2초를 기다리지 않도록). 실패는 onClose로 온다.
    func send(text: String) -> Bool {
        guard let task else { return false }
        task.send(.string(text)) { [weak self] error in
            guard let self, error != nil else { return }
            self.queue.async { self.finish(code: 0, reason: error?.localizedDescription ?? "") }
        }
        return true
    }

    func send(binary: Data) -> Bool {
        guard let task else { return false }
        task.send(.data(binary)) { [weak self] error in
            guard let self, error != nil else { return }
            self.queue.async { self.finish(code: 0, reason: error?.localizedDescription ?? "") }
        }
        return true
    }

    func close() {
        closing = true
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        cleaned = true
        session.invalidateAndCancel()
    }

    private func receive(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard !self.closing, task === self.task else { return }
                switch result {
                case .success(let message):
                    if case .string(let text) = message { self.onText?(text) }
                    self.receive(task)
                case .failure:
                    self.finish(code: task.closeCode.rawValue, reason: "")
                }
            }
        }
    }

    private func finish(code: Int, reason: String) {
        guard !cleaned else { return }
        cleaned = true
        task = nil
        onClose?(code, reason)
    }
}

extension Relay: URLSessionWebSocketDelegate {
    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didOpenWithProtocol protocol: String?) {
        queue.async { if webSocketTask === self.task { self.onOpen?() } }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        let text = reason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let code = Relay.serverCode(closeCode: closeCode.rawValue, reason: text)
        queue.async { if webSocketTask === self.task { self.finish(code: code, reason: text) } }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard error != nil else { return }
        // 핸드셰이크 거절(401·429 등)은 HTTP 응답 코드로 온다
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        queue.async { if task === self.task { self.finish(code: status, reason: error?.localizedDescription ?? "") } }
    }

    /// 서버가 보내는 닫힘 코드·사유를 앱 안내 문구로 이어지는 코드로 맞춘다
    static func serverCode(closeCode: Int, reason: String) -> Int {
        if closeCode >= 3000 { return closeCode }
        switch reason {
        case "auth": return 4401
        case "unpaired": return 4403
        case "busy": return 4409
        case "taken": return 4409
        case "maintenance": return 4503
        case "quota": return 4413
        case "ended-by-admin": return 4410
        case "too-many-streams", "too-many-sessions": return 4429
        case "replaced": return 4000
        case "logout": return 4003
        case "restart": return 1012
        case "rekey": return 4010
        default: return closeCode
        }
    }
}
