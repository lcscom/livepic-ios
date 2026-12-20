// 앱 상태 — 로그인·세션·방송 상태·설정을 한 곳에서 들고 화면에 전달한다
import Foundation
import SwiftUI
import Combine

@MainActor
final class AppModel: ObservableObject {
    @Published var token: String?
    @Published var nick: String = ""
    @Published var last: CarSession?
    @Published var pending: CarSession?
    @Published var quality: Int = 1
    @Published var p2p: Bool = true
    @Published var status = LiveStatus()
    @Published var busy = false
    @Published var message: String = ""
    @Published var serverLabel = ""
    @Published var updateVersion = ""
    @Published var showScanner = false
    @Published var showWebAuth = false
    @Published var webAuthURL: URL?
    @Published var providers = API.Providers()
    @Published var showBroadcastPicker = false
    @Published var showSettings = false

    private var ticker: Timer?
    private let store = LPStore.shared

    var isStreaming: Bool { status.isFresh(25) && status.phase == .streaming }
    var isPairing: Bool { status.isFresh(25) && (status.phase == .pairing || status.phase == .awaitingCar) }
    var broadcastRunning: Bool {
        status.isFresh(25) && [.connecting, .waitingCar, .pairing, .awaitingCar, .streaming].contains(status.phase)
    }

    init() {
        reload()
        startTicker()
        Task {
            serverLabel = await API.serverVersion()
            updateVersion = await API.latestStoreVersion()
            providers = await API.providers()
        }
    }

    func reload() {
        token = store.token
        nick = store.nick ?? ""
        last = store.last
        pending = store.pending
        quality = store.quality
        p2p = store.p2p
        status = LPShare.readStatus()
    }

    private func startTicker() {
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshStatus() }
        }
    }

    private func refreshStatus() {
        let s = LPShare.readStatus()
        if s != status { status = s }
        if let error = store.lastError, !error.isEmpty, !broadcastRunning {
            message = error
            store.lastError = nil
        }
    }

    // ───────── 로그인 ─────────
    func loginWithCode(_ code: String) async {
        let text = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 128 else { return }
        busy = true
        defer { busy = false }
        do {
            let r = try await API.loginWithCode(text)
            store.token = r.token
            store.nick = r.nick
            reload()
            message = "\(r.nick)님, 환영해요"
            resumePendingIfAny()
        } catch {
            message = error.localizedDescription
        }
    }

    /// 로그인 전에 찍어 둔 QR이 있으면 바로 연결 준비
    private func resumePendingIfAny() {
        guard let session = pending else { return }
        connect(session)
    }

    /// 소셜 로그인 시작 — PKCE verifier는 폰에만 두고, 서버엔 해시(cc)만 보낸다
    func beginKakao() { beginWebAuth(path: "/auth/kakao") }
    func beginGoogle() { beginWebAuth(path: "/auth/google") }

    private func beginWebAuth(path: String) {
        let verifier = Base64URL.encode(LPCrypto.random(32))
        store.verifier = verifier
        let cc = Base64URL.encode(LPCrypto.sha256(Data(verifier.utf8)))
        // plat=ios → 서버가 livepic://auth?code=… 로 돌려준다 (안드로이드는 intent://)
        let suffix = path.hasPrefix("/auth/google") ? "&plat=ios" : ""
        webAuthURL = URL(string: LP.baseURL.absoluteString + path + "?cc=" + cc + suffix)
        showWebAuth = webAuthURL != nil
    }

    /// 카카오 콜백(intent://auth?code=… 또는 livepic://auth?code=…)에서 코드를 받아 토큰으로 교환
    func finishKakao(code: String) async {
        guard let verifier = store.verifier, !code.isEmpty else { return }
        busy = true
        defer { busy = false }
        do {
            let r = try await API.exchangeKakao(code: code, verifier: verifier)
            store.token = r.token
            store.nick = r.nick
            store.verifier = nil
            reload()
            message = "\(r.nick)님, 환영해요"
            resumePendingIfAny()
        } catch {
            message = error.localizedDescription
        }
    }

    func handleOpenURL(_ url: URL) {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        if let code = comps.queryItems?.first(where: { $0.name == "code" })?.value, !code.isEmpty {
            Task { await finishKakao(code: code) }
            return
        }
        // 앱 링크로 QR이 열린 경우 (https://live.withpic.app/j#…)
        if url.scheme == "https", let session = QRCode.parse(url.absoluteString) {
            connect(session)
        }
    }

    func logout() {
        let t = token
        store.logout()
        store.last = nil
        reload()
        if let t { Task { await API.logout(token: t) } }
    }

    // ───────── 연결 ─────────
    /// QR/붙여넣기에서 읽은 세션으로 송출을 준비한다 (실제 방송 시작은 사용자가 시스템 버튼으로)
    func connect(_ session: CarSession) {
        guard token != nil else {
            pending = session
            store.pending = session
            message = "로그인하면 바로 연결돼요"
            return
        }
        guard !broadcastRunning else {
            message = "이미 보내는 중이에요. 먼저 중지해 주세요"
            return
        }
        pending = nil
        store.pending = nil
        last = session
        store.last = session
        showBroadcastPicker = true
    }

    func resumeLast() {
        guard let session = last else { return }
        connect(session)
    }

    // ───────── 방송 제어 (확장에 명령 전달) ─────────
    func confirm() { LPShare.send(LPCommand(kind: .confirm)) }
    func stopBroadcast() { LPShare.send(LPCommand(kind: .stop)) }
    func requestKeyframe() { LPShare.send(LPCommand(kind: .keyframe)) }

    func setQuality(_ value: Int) {
        quality = min(max(value, 0), 2)
        store.quality = quality
        LPShare.send(LPCommand(kind: .quality, value: quality))
    }

    func setP2P(_ on: Bool) {
        p2p = on
        store.p2p = on
        LPShare.send(LPCommand(kind: .p2p, value: on ? 1 : 0))
    }

    var appVersion: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(v) (\(b))"
    }
}
