// 라이브픽 송출 세션 — 안드로이드 `MirrorService`의 iOS 판
//  · 중계 서버(wss) 등록 → 차량 hello → (첫 연결) 확인코드 대조 → K2 확정 → 화면 송출
//  · 영상은 AES-256-GCM으로 암호화하고, 같은 망이면 WebRTC DataChannel로, 아니면 서버 중계로 보낸다
//  · 차량의 ack로 왕복지연·미확인 바이트를 재고, 밀리면 델타를 버리고 키프레임으로 점프한다
//  · 앱과는 App Group 파일(status.json / command.json)로 상태·명령을 주고받는다
import Foundation
import CoreMedia
import CoreVideo
import CryptoKit
import UIKit

final class LPSession {

    struct Config {
        let session: CarSession
        let token: String
        var quality: Int
        var p2p: Bool
    }

    // ───────── 콜백 ─────────
    var onStatus: ((LiveStatus) -> Void)?
    /// 세션이 끝났을 때 시스템 방송도 마무리해 달라는 요청 (ReplayKit 확장이 처리)
    var onFinishRequest: ((String) -> Void)?

    // ───────── 내부 ─────────
    private let queue = DispatchQueue(label: "app.withpic.livepic.session")
    private var relay: Relay?
    private var peer: PeerLink?
    private var encoder: FrameEncoder?
    private var ticker: DispatchSourceTimer?
    private var cmdPoll: DispatchSourceTimer?

    private let config: Config
    private var preset: LP.Preset
    private var qualityValue: Int

    private var stopping = false
    private var paired: Bool
    private var relayOpen = false
    private var carOn = false
    private var ready = false
    private var carP2p = false
    private var p2pEnabled: Bool

    private var kFrame: SymmetricKey
    private var kCtl: SymmetricKey
    private var authV = Data()
    private var qrKey: Data?

    private var phoneKey: P256.KeyAgreement.PrivateKey?
    private var phonePub = Data()
    private var carPub = Data()
    private var np: Data?
    private var pendingK2: Data?
    private var rekeyDeadline = Date.distantFuture
    private var pairStartAt: Date?
    private var peerOffAt: Date?
    private var helloNonce = ""

    private var sid = LPCrypto.random(4)
    private var ps = ""
    private var seq: UInt32 = 0
    private var ctlN = 0
    private var lastCarN = Int.max
    private var curtainOn = false       // v1.0.21: 차량 화면 프라이버시 커튼 상태
    private var vehicleName = ""         // v1.0.21: 차량 화면이 알려 준 차량 이름
    private var carCaps = ["jpeg"]
    private var carDev = ""               // v1.0.25: 접속한 수신 화면 기기 종류 — hello 의 dev (car/tablet/pc/phone)
    /// 접속한 수신 화면 기기 종류 표시 이름 — 웹·Android 와 같은 4종 (차량/PC/태블릿/휴대폰)
    static func devLabel(_ dev: String) -> String {
        switch dev {
        case "car": return "차량"
        case "pc": return "PC"
        case "tablet": return "태블릿"
        case "phone": return "휴대폰"
        default: return ""
        }
    }
    /// 지금 접속한 기기 이름 (없으면 빈 문자열)
    var deviceLabel: String { Self.devLabel(carDev) }
    private var carMax = 0
    private var mode = ""

    // 흐름 제어
    private var sent: [UInt32: (at: Date, size: Int)] = [:]
    private var inflight = 0
    private var rtt = 120.0
    private var rttWindow: [(at: Date, ms: Double)] = []
    private var minRtt = 80.0
    private var bitrate = 0
    private var maxBitrate = 0
    /// 여러 화면(바둑판)에서 차량이 칸 크기에 맞춰 정한 비트레이트 상한(kbps, 0 = 없음)
    private var carCap = 0
    private var lastAdjust = Date.distantPast
    private var lastDecrease = Date.distantPast
    private var congested = false
    private var waitKey = true
    private var keyWanted = false
    private var syncAt = Date.distantPast
    private var sentBytes = 0
    private var sentFrames = 0
    private var kbps = 0
    private var fpsOut = 0
    private var statTick = 0
    private var lastSampleAt = Date.distantPast
    private var frameW = 0
    private var frameH = 0
    private var p2pTries = 0
    private var reconnectCount = 0

    // 앱에 보여 줄 상태
    private var status = LiveStatus()
    private var lastStatusAt = Date.distantPast
    private var lastCmdAt = Date().timeIntervalSince1970   // 시작 전에 남아 있던 명령은 무시
    private var sasCode = ""
    private var awaitingCar = false

    // MARK: - 시작

    init(config: Config) {
        self.config = config
        self.p2pEnabled = config.p2p
        self.paired = config.session.cid != nil
        let q = min(max(config.quality, 0), LP.presets.count - 1)
        self.preset = LP.presets[q]
        self.qualityValue = q
        let key = Base64URL.decode(config.session.key) ?? LPCrypto.random(32)
        let keys = LPCrypto.deriveKeys(key)
        self.kFrame = keys.frame
        self.kCtl = keys.ctl
        self.authV = keys.auth
        self.qrKey = self.paired ? nil : key
    }

    func start() {
        queue.async {
            self.stopping = false
            self.lastCmdAt = Date().timeIntervalSince1970
            self.publish(phase: .connecting, text: "서버 연결 중…")
            self.startTicker()
            self.connectRelay()
        }
    }

    func stop(reason: String) {
        queue.async { self.stopAll(reason: reason) }
    }

    /// 방송이 끝날 때처럼 프로세스가 곧 정리되는 자리에서 확실히 마무리한다
    func stopAndWait(reason: String) {
        queue.sync { self.stopAll(reason: reason) }
    }

    /// 화면 프레임 (방송 확장이 넘겨 줌)
    func push(pixelBuffer: CVPixelBuffer, pts: CMTime) {
        queue.async {
            guard !self.stopping else { return }
            self.frameW = CVPixelBufferGetWidth(pixelBuffer)
            self.frameH = CVPixelBufferGetHeight(pixelBuffer)
            guard self.ready, self.carOn else { return }
            // 프리셋 fps 상한 (정지 화면은 어차피 키프레임만)
            let now = Date()
            let interval = 1.0 / Double(max(self.preset.fps, 5))
            if now.timeIntervalSince(self.lastSampleAt) < interval { return }
            self.lastSampleAt = now
            if self.inflight > self.budget() * 3 / 2 { self.congested = true; return }
            self.ensureEncoder(for: pixelBuffer)
            self.encoder?.encode(pixelBuffer, pts: pts)
        }
    }

    // MARK: - 중계 연결

    private func connectRelay() {
        guard !stopping else { return }
        let r = Relay(queue: queue)
        relay = r
        r.onOpen = { [weak self] in self?.relayDidOpen() }
        r.onText = { [weak self] text in self?.relayDidReceive(text) }
        r.onClose = { [weak self] code, reason in self?.relayDidClose(code: code, reason: reason) }
        r.connect(channel: config.session.channel, token: config.token)
    }

    private var appVer: String { (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "" }

    private func relayDidOpen() {
        relayOpen = true
        sendRaw(["type": "reg", "v": LPCrypto.hex(authV), "ver": appVer, "model": deviceName()])
        publish(phase: .waitingCar, text: "받는 화면 연결 중…")
    }

    private func relayDidReceive(_ text: String) {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: []),
              let m = obj as? [String: Any] else { return }
        switch m["type"] as? String ?? "" {
        case "peer":
            let on = (m["on"] as? Bool) == true
            if !on && peerIsOpen { return }          // 직접 연결 중: 차량의 서버 소켓만 끊긴 것 (영상은 계속)
            carOn = on
            if on {
                peerOffAt = nil
                publish(phase: paired ? .waitingCar : .pairing, text: paired ? "받는 화면 연결 중…" : "")
            } else {
                ready = false
                ps = ""
                if !paired { cancelPairing() }
                peerOffAt = Date()
                publish(phase: .waitingCar, text: "받는 화면이 닫혔어요 · 다시 열면 자동 연결")
            }
        case "kf":
            requestKeyframe()
        case "upd":
            publish(phase: .failed, text: "앱 업데이트가 필요해요 — 최소 v\(m["min"] as? String ?? "")")
        case "restart":
            reconnectCount = 0
            publish(phase: .connecting, text: "서버 업데이트 중… 곧 다시 연결합니다")
        case "ctl":
            if let c = m["c"] as? String { onCtl(c) }
        default:
            break
        }
    }

    private func relayDidClose(code: Int, reason: String) {
        relayOpen = false
        guard !stopping else { return }
        let keepPeer = peerIsOpen && ![401, 4003, 4403, 4000, 4409, 4400, 4429, 4410, 4413].contains(code)
        if !keepPeer {
            ready = false
            carOn = false
            ps = ""
            closePeer()
        }
        let fatal: [Int: String] = [
            401: "로그인이 만료됐어요 — 앱에서 다시 로그인하세요",
            4003: "로그아웃되었거나 사용이 중지됐어요",
            4403: "이 기기 연결이 해제됐어요 — 받는 화면에서 새 QR을 찍어 주세요",
            4000: "다른 폰이 이 화면으로 송출을 시작했어요",
            4409: "이 QR은 이미 다른 폰과 연결됐어요 — 받는 화면에서 '새 QR'을 눌러 주세요",
            4400: "앱 업데이트가 필요해요",
            4429: "동시에 송출할 수 있는 개수를 넘었어요",
            4410: "관리자가 이 송출을 끊었어요 — 잠시 후 다시 연결해 주세요",
            4413: "이번 달 데이터 한도를 다 썼어요",
        ]
        if let message = fatal[code] {
            if code == 401 { LPStore.shared.token = nil }
            if code == 4403 { LPStore.shared.last = nil }
            stopAll(reason: message)
            return
        }
        if code == 1012 { reconnectCount = 0 }      // 서버 재시작(업데이트) → 곧바로 재연결
        let delay: Double
        if code == 429 || code == 4503 { delay = 15 }
        else if code == 1012 { delay = 0.3 }
        else { delay = min(10, 0.5 * pow(2, Double(min(reconnectCount, 5)))); reconnectCount += 1 }
        publish(phase: keepPeer ? .streaming : .connecting,
                text: keepPeer ? "서버 연결 끊김 · 같은 망으로 계속 송출 중" : "재연결 중 (\(Int(delay))초)")
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.stopping else { return }
            self.connectRelay()
        }
    }

    private func sendRaw(_ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: []),
              let text = String(data: data, encoding: .utf8) else { return }
        _ = relay?.send(text: text)
    }

    // MARK: - 제어 메시지

    private func sendCtl(_ payload: [String: Any]) {
        ctlN += 1
        var body = payload
        body["n"] = ctlN
        guard let message = LPCtl.seal(body, key: kCtl) else { return }
        if peerIsOpen, peer?.sendText(message) == true { return }
        _ = relay?.send(text: message)
    }

    private func onCtl(_ base64: String) {
        // 확정 대기 중: K2로 풀리는 rekeyed만 확정으로 인정
        if let k2 = pendingK2 {
            let kc2 = SymmetricKey(data: LPCrypto.hkdf(k2, "mirror-ctl"))
            if let r = LPCtl.open(base64, key: kc2),
               (r["k"] as? String) == "rekeyed", (r["nonce"] as? String) == helloNonce {
                commitPairing(k2)
                return
            }
        }
        guard let o = LPCtl.open(base64, key: kCtl) else { return }
        let n = (o["n"] as? Int) ?? -1
        let k = o["k"] as? String ?? ""
        if k == "hello" {
            onHello(o, n: n)
            return
        }
        if !paired {
            if k == "nc", n > lastCarN, (o["nonce"] as? String) == helloNonce {
                lastCarN = n
                onCarNonce(o)
            }
            return
        }
        // ps(현재 폰 세션)와 순번이 맞아야 수락 — 재생 차단
        guard !ps.isEmpty, (o["ps"] as? String) == ps, n > lastCarN else { return }
        lastCarN = n
        switch k {
        case "ack":
            onAck(UInt32(max((o["seq"] as? Int) ?? 0, 0)))
        case "rtc":
            switch o["t"] as? String ?? "" {
            case "answer":
                if let sdp = o["sdp"] as? String, sdp.count > 20, sdp.count < 8_000 { peer?.onAnswer(sdp) }
            case "no":
                closePeer()
                carP2p = false
            default:
                break
            }
        case "kf":
            requestKeyframe()
        case "tp":
            // 차량이 시계를 맞추려고 보내는 왕복 측정 — 받은 값을 그대로 돌려준다
            if let t = o["t"] as? Double { sendCtl(["k": "tq", "ps": ps, "t": t, "p": ProcessInfo.processInfo.systemUptime * 1000]) }
        case "cap":
            // 여러 화면: 차량이 정한 상한(kbps)을 넘지 않게 인코더 비트레이트를 조인다
            let kb = max(0, min(50_000, (o["kbps"] as? Int) ?? 0))
            carCap = kb
            maxBitrate = capBitrate()
            if bitrate > maxBitrate { bitrate = maxBitrate; encoder?.setBitrate(bitrate) }
        case "g2g":
            // 차량이 잰 실제 지연 — iOS는 화면 시각을 싣지 않는다 (동작 없음)
            break
        case "quality":
            let v = (o["v"] as? Int) ?? -1
            guard (0...2).contains(v) else { return }
            LPStore.shared.quality = v
            preset = LP.presets[v]
            qualityValue = v
            restartEncoder()
            sendInfo()
            requestKeyframe()
            queue.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.sendStats() }
        case "curtain":
            // 원터치 프라이버시 커튼 — 차량 화면이 스스로 가리므로 iOS는 상태만 받아 둔다 (알림 액션은 Android 카메라/알림 기능)
            curtainOn = (o["on"] as? Bool) == true
        case "veh":
            // 차량 화면이 알려 준 차량 이름·ID — 표시용 (v1.0.21 프로토콜 정합성)
            vehicleName = (o["name"] as? String) ?? vehicleName
        case "wide", "touch", "text", "media", "launch", "eco", "secure", "datareset":
            // iOS는 화면 주입·앱 실행을 지원하지 않는다 (차량은 info의 false 값으로 버튼을 숨긴다)
            break
        default:
            break
        }
    }

    // MARK: - 차량 hello

    private func onHello(_ o: [String: Any], n: Int) {
        guard n >= 0 else { return }
        lastCarN = n
        helloNonce = o["nonce"] as? String ?? ""
        let dv = o["dev"] as? String ?? ""
        carDev = ["car", "tablet", "pc", "phone"].contains(dv) ? dv : ""
        if let w = o["w"] as? Int, let h = o["h"] as? Int, (160...10_000).contains(w), (160...10_000).contains(h) {
            carMax = max(w, h)
        }
        if !paired {
            startPairing(o)
            return
        }
        carCaps = (o["caps"] as? [Any])?.compactMap { $0 as? String }
            .filter { ["hevc", "h264", "jpeg"].contains($0) } ?? ["jpeg"]
        if carCaps.isEmpty { carCaps = ["jpeg"] }
        sid = LPCrypto.random(4)
        ps = Base64URL.encode(LPCrypto.random(9))
        sent.removeAll()
        inflight = 0
        seq = 0
        waitKey = true
        ready = true
        carP2p = ((o["p2p"] as? Bool) == true) && p2pEnabled
        // iOS는 링크로컬 후보(169.254)가 없어 차량 수신기와는 12초 시도·재시도를 생략하고 바로 서버 중계로 연결
        let carDevice = (o["car"] as? Int) == 1 || (o["car"] as? Bool) == true || carDev == "car"
        var carSkip = false
        if carP2p && carDevice {
            carP2p = false; carSkip = true
            sendRaw(["type": "p2p", "on": false, "why": "받는 기기 수신 · 링크로컬 후보 없음 (iOS)", "reason": "ll_missing"])
        }
        maxBitrate = capBitrate()
        if bitrate == 0 || bitrate > maxBitrate { bitrate = maxBitrate * 6 / 10 }
        // 첫 프레임이 오기 전에도 차량이 코덱·해상도를 알고 디코더를 준비하도록, 예상 크기로 info를 먼저 보낸다
        mode = chooseMode()
        let (iw, ih) = targetSize(frameW > 0 ? frameW : 1170, frameH > 0 ? frameH : 2532)
        encodedW = iw
        encodedH = ih
        if frameW > 0 { restartEncoder() }
        sendInfo()
        requestKeyframe()
        let keepPeer = carP2p && ((o["keep"] as? Bool) == true) && peerIsOpen
        if !keepPeer {
            closePeer()
            p2pTries = 0
            if carP2p {
                queue.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.startPeerIfPossible() }
            }
        }
        let devName = Self.devLabel(carDev) // 접속 기기(차량/PC/태블릿/휴대폰)를 상태 줄에도 표시
        publish(phase: .streaming, text: (carSkip ? "서버 중계로 연결" : "송출 중") + (devName.isEmpty ? "" : " · \(devName)"))
    }

    // MARK: - 첫 페어링 (블루투스 '숫자 비교'와 같은 구조)

    private func startPairing(_ o: [String: Any]) {
        guard let qk = qrKey, let pubText = o["pub"] as? String, let cp = Base64URL.decode(pubText), cp.count == 65 else {
            publish(phase: .failed, text: "받는 기기 공개키를 읽지 못했어요")
            return
        }
        cancelPairing()
        carPub = cp
        let key = LPCrypto.newKeyPair()
        phoneKey = key
        phonePub = LPCrypto.rawPublicKey(key)
        let nonce = LPCrypto.random(16)
        np = nonce
        if pairStartAt == nil { pairStartAt = Date() }   // 3분 제한은 처음 시작 기준
        let cm = LPCrypto.commit(phonePub: phonePub, carPub: carPub, np: nonce)
        sendCtl(["k": "pair", "nonce": helloNonce,
                 "pub": Base64URL.encode(phonePub), "cm": Base64URL.encode(cm)])
        _ = qk   // 키는 확인코드·K2 계산에 계속 쓰인다
        ps = ""
        ready = false
        publish(phase: .pairing, text: "받는 화면과 연결 확인 중…")
    }

    private func onCarNonce(_ o: [String: Any]) {
        guard sasCode.isEmpty, let qk = qrKey, phoneKey != nil, let n0 = np,
              let nc = Base64URL.decode(o["nc"] as? String ?? ""), nc.count == 16 else { return }
        sendCtl(["k": "reveal", "nonce": helloNonce, "np": Base64URL.encode(n0)])
        sasCode = LPCrypto.sas(qrKey: qk, carPub: carPub, phonePub: phonePub, np: n0, nc: nc)
        publish(phase: .pairing, text: "받는 화면의 숫자와 같은지 확인해 주세요", sas: sasCode)
    }

    private func confirmPairing() {
        guard !stopping, !sasCode.isEmpty, pairStartAt != nil, awaitingCar == false, pendingK2 == nil else { return }
        guard let qk = qrKey, let key = phoneKey else { return }
        guard let shared = LPCrypto.sharedSecret(key, peerRaw: carPub) else {
            cancelPairing()
            return
        }
        pendingK2 = LPCrypto.k2(shared: shared, qrKey: qk)
        awaitingCar = true
        rekeyDeadline = Date().addingTimeInterval(90)   // 차량 화면에서도 '맞아요'를 누를 시간
        sendCtl(["k": "confirm", "nonce": helloNonce])
        publish(phase: .awaitingCar, text: "받는 화면에서도 '맞아요'를 눌러 주세요", sas: sasCode)
    }

    private func commitPairing(_ k2: Data) {
        let keys = LPCrypto.deriveKeys(k2)
        kFrame = keys.frame
        kCtl = keys.ctl
        authV = keys.auth
        sendRaw(["type": "rekey", "v": LPCrypto.hex(authV)])
        let saved = CarSession(channel: config.session.channel, key: Base64URL.encode(k2), cid: "p")
        LPStore.shared.last = saved
        paired = true
        pendingK2 = nil
        qrKey = nil
        phoneKey = nil
        np = nil
        sasCode = ""
        awaitingCar = false
        rekeyDeadline = .distantFuture
        ready = false
        ps = ""
        publish(phase: .waitingCar, text: "연결을 확인했어요 · 화면 보내는 중")
    }

    private func cancelPairing() {
        sasCode = ""
        awaitingCar = false
        pendingK2 = nil
        rekeyDeadline = .distantFuture
    }

    // MARK: - 인코더

    private var h264Failed = false

    private func chooseMode() -> String {
        if h264Failed { return "jpeg" }
        for cap in carCaps where cap == "h264" { return "h264" }
        return "jpeg"
    }

    private func capBitrate() -> Int {
        let base = preset.bitrate
        let capped = peerIsOpen ? base * 3 / 2 : base    // 직접 연결은 셀룰러를 쓰지 않으므로 1.5배
        return carCap > 0 ? min(capped, carCap * 1000) : capped
    }

    private func targetSize(_ srcW: Int, _ srcH: Int) -> (Int, Int) {
        let cap = carMax > 0 ? min(preset.maxSide, max(640, carMax)) : preset.maxSide
        let long = max(srcW, srcH)
        guard long > 0 else { return (16, 16) }
        let scale = min(1.0, Double(cap) / Double(long))
        let w = max(16, (Int(Double(srcW) * scale) / 16) * 16)
        let h = max(16, (Int(Double(srcH) * scale) / 16) * 16)
        return (w, h)
    }

    private func ensureEncoder(for pixelBuffer: CVPixelBuffer) {
        let (w, h) = targetSize(CVPixelBufferGetWidth(pixelBuffer), CVPixelBufferGetHeight(pixelBuffer))
        if encoder != nil, mode == chooseMode(), encodedW == w, encodedH == h { return }
        buildEncoder(mode: chooseMode(), width: w, height: h)
    }

    private var encodedW = 0
    private var encodedH = 0

    private func restartEncoder() {
        guard frameW > 0, frameH > 0 else { return }
        let (w, h) = targetSize(frameW, frameH)
        buildEncoder(mode: chooseMode(), width: w, height: h)
    }

    private func buildEncoder(mode want: String, width: Int, height: Int) {
        encoder?.stop()
        encoder = nil
        var chosen = want
        if chosen == "h264" {
            let enc = H264Encoder()
            enc.onOutput = { [weak self] data, key in
                self?.queue.async { self?.sendVideo(data, key: key) }
            }
            if enc.start(width: width, height: height, fps: preset.fps, bitrate: max(bitrate, floorBitrate())) {
                encoder = enc
                chosen = "h264"
            } else {
                h264Failed = true
                chosen = "jpeg"
            }
        }
        if chosen == "jpeg" {
            let enc = JpegEncoder()
            enc.onOutput = { [weak self] data, key in
                self?.queue.async { self?.sendVideo(data, key: key) }
            }
            enc.start(width: width, height: height, fps: preset.fps, quality: preset.jpegQuality)
            encoder = enc
            chosen = "jpeg"
        }
        mode = chosen
        encodedW = width
        encodedH = height
        status.codec = chosen.uppercased()
        status.width = width
        status.height = height
        waitKey = true
        publishStatus(force: true)
    }

    private func requestKeyframe() {
        waitKey = true
        let now = Date()
        guard now.timeIntervalSince(syncAt) > 0.3 else { return }
        syncAt = now
        encoder?.requestKeyframe()
    }

    // MARK: - 송출

    private func sendVideo(_ data: Data, key: Bool) {
        guard !stopping, ready, carOn else { waitKey = true; return }
        if waitKey && !key { return } // 프레임을 버리면 반드시 키프레임부터 (모자이크 0%)
        guard peerIsOpen || relayOpen else { return }
        if key && queued() > keyLimit() { wantKey(); return }
        if !key && (queued() > queueLimit() || inflight > budget()) {
            congested = true
            cutBitrate()
            wantKey()
            return
        }
        if sendFrame(data, key: key), key { waitKey = false }
    }

    private func sendFrame(_ payload: Data, key: Bool) -> Bool {
        let n = seq &+ 1
        let header = FrameHeader.make(sid: sid, seq: n, key: key)
        guard let ct = LPCrypto.seal(kFrame, payload, aad: header) else { return false }
        var buf = header
        buf.append(ct)
        guard buf.count <= LP.maxFrameBytes else { requestKeyframe(); return false }
        if peerIsOpen {
            guard peer?.send(buf) == true else { return false }
        } else {
            guard relay?.send(binary: buf) == true else { return false }
        }
        seq = n
        sent[n] = (Date(), buf.count)
        inflight += buf.count
        if sent.count > 120, let oldest = sent.keys.min() { inflight -= sent.removeValue(forKey: oldest)?.size ?? 0 }
        sentBytes += buf.count
        sentFrames += 1
        return true
    }

    private func queued() -> Int {
        if peerIsOpen { return Int(peer?.bufferedAmount() ?? 0) }
        return 0
    }

    private func budget() -> Int { peerIsOpen ? 320 * 1024 : 450 * 1024 } // 미확인(ack 전) 허용량 — 1.0.24: 적체 방지
    private func queueLimit() -> Int { peerIsOpen ? 160 * 1024 : 200 * 1024 } // P-프레임 적체 방지
    private func keyLimit() -> Int { peerIsOpen ? 640 * 1024 : 800 * 1024 } // 키프레임 한 장은 통과
    /// 혼잡 시 비트레이트 하한 — Android 1.0.24 와 같은 값 (직접 연결 1.5Mbps·중계 800kbps)
    private func floorBitrate() -> Int {
        let f = peerIsOpen ? 1_500_000 : 800_000
        return maxBitrate > 0 ? min(f, maxBitrate) : f
    }

    private func onAck(_ s: UInt32) {
        let acked = sent[s]
        for k in sent.keys.filter({ $0 <= s }) {
            if let entry = sent.removeValue(forKey: k) { inflight -= entry.size }
        }
        if inflight < 0 { inflight = 0 }
        if let entry = acked {   // 방금 ack된 프레임의 왕복 시간
            let ms = Date().timeIntervalSince(entry.at) * 1000
            rtt = rtt * 0.8 + ms * 0.2
            rttWindow.append((Date(), ms))
            let cutoff = Date().addingTimeInterval(-10)
            rttWindow.removeAll { $0.at < cutoff }
            minRtt = rttWindow.map { $0.ms }.min() ?? ms
        }
    }

    private func wantKey() {
        waitKey = true
        keyWanted = true
    }

    private func cutBitrate() {
        guard mode == "h264", Date().timeIntervalSince(lastDecrease) > 0.5 else { return }
        lastDecrease = Date()
        bitrate = max(floorBitrate(), bitrate * 7 / 10)
        encoder?.setBitrate(bitrate)
    }

    // MARK: - 주기 작업 (100ms)

    private func startTicker() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.1, repeating: 0.1)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        ticker = t

        let c = DispatchSource.makeTimerSource(queue: queue)
        c.schedule(deadline: .now() + 0.25, repeating: 0.25)
        c.setEventHandler { [weak self] in self?.pollCommand() }
        c.resume()
        cmdPoll = c
    }

    private func tick() {
        guard !stopping else { return }
        let now = Date()
        // ack가 1.5초 넘게 없으면 회계를 비우고 키프레임부터
        if let first = sent.values.min(by: { $0.at < $1.at }), now.timeIntervalSince(first.at) > 1.5 {
            sent.removeAll()
            inflight = 0
            congested = true
            wantKey()
        }
        if keyWanted, ready, carOn, inflight < budget() / 3, queued() < max(96_000, queueLimit() / 2), now.timeIntervalSince(syncAt) > 0.45 {
            keyWanted = false
            requestKeyframe()
        }
        adjust(now)
        // 차량 화면이 10분 넘게 닫혀 있으면 자동 종료
        if !carOn, let off = peerOffAt, now.timeIntervalSince(off) > 600 {
            stopAll(reason: "받는 화면이 오래 닫혀 있어 종료했어요")
            return
        }
        if !paired, let start = pairStartAt, now.timeIntervalSince(start) > 180 {
            stopAll(reason: "3분 안에 확인하지 않아 종료했어요")
            return
        }
        if pendingK2 != nil, now > rekeyDeadline {
            cancelPairing()
            publish(phase: .pairing, text: "받는 화면에서 확인하지 않았어요 — 다시 시도해 주세요", sas: sasCode)
        }
        publishStatus(force: false)
    }

    private func adjust(_ now: Date) {
        guard now.timeIntervalSince(lastAdjust) >= 1 else { return }
        lastAdjust = now
        kbps = sentBytes * 8 / 1000
        sentBytes = 0
        fpsOut = sentFrames
        sentFrames = 0
        if mode == "h264", encoder != nil {
            if congested || rtt > minRtt + 200 {
                if now.timeIntervalSince(lastDecrease) > 0.5 {
                    bitrate = max(floorBitrate(), bitrate * 8 / 10)
                    lastDecrease = now
                }
            } else if rtt < minRtt + 60, now.timeIntervalSince(lastDecrease) > 3 {
                bitrate = min(maxBitrate, bitrate * 108 / 100)
            }
            encoder?.setBitrate(bitrate)
        }
        congested = false
        status.kbps = kbps
        status.fps = fpsOut
        status.rtt = Int(rtt)
        statTick += 1
        if statTick % 2 == 0 { sendStats() }
    }

    // MARK: - 차량에 보내는 정보

    private func sendInfo() {
        guard ready else { return }
        sendCtl([
            "k": "info", "ps": ps, "seq": Int(seq), "codec": mode,
            "sid": Base64URL.encode(sid), "nonce": helloNonce,
            "name": deviceName(), "ver": appVer,
            "touch": false, "text": false, "wideOk": false, "wide": false,
            "media": false, "apps": 0, "scr": true,
            "qualityOk": true, "quality": qualityValue,
            "hidden": false, "hideWhy": "manual",
            "ir": false,          // iOS는 intra-refresh 없음
            "curtain": curtainOn, // v1.0.21: 차량 화면 커튼 상태
        ])
    }

    private func sendStats() {
        guard ready, carOn, !ps.isEmpty else { return }
        sendCtl([
            "k": "stats", "fps": fpsOut, "kbps": kbps, "br": mode == "jpeg" ? 0 : bitrate,
            "rtt": Int(rtt), "w": encodedW, "h": encodedH, "wide": false, "heat": heatLevel(),
            "bat": batteryPercent(), "chg": batteryCharging(), "q": qualityValue,
            "ir": false,
        ])
    }

    private func deviceName() -> String {
        var system = utsname()
        uname(&system)
        let machine = withUnsafePointer(to: &system.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
        return String(machine.prefix(24))
    }

    private func heatLevel() -> Int {
        switch ProcessInfo.processInfo.thermalState {
        case .serious, .critical: return 2
        case .fair: return 1
        default: return 0
        }
    }

    private func batteryPercent() -> Int {
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        let level = device.batteryLevel
        return level < 0 ? -1 : Int(level * 100)
    }

    private func batteryCharging() -> Bool {
        UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full
    }

    // MARK: - 같은 망 직접 연결

    private var peerIsOpen: Bool { peer?.open == true }

    private var peerGen = 0

    private func startPeerIfPossible() {
        guard peer == nil, ready, !ps.isEmpty, carP2p, p2pEnabled, !stopping else { return }
        let myPs = ps
        peerGen += 1
        let gen = peerGen
        let link = PeerLink(queue: queue, handlers: PeerLink.Handlers(
            onOffer: { [weak self] sdp in
                guard let self, self.peerGen == gen, self.ps == myPs else { return }
                self.sendCtl(["k": "rtc", "ps": myPs, "t": "offer", "sdp": sdp])
            },
            onOpen: { [weak self] in
                guard let self, self.peerGen == gen, self.peer != nil else { return }
                self.p2pTries = 0
                self.status.link = "p2p"
                self.status.p2pWhy = ""
                self.sendRaw(["type": "p2p", "on": true])
                self.reportP2P(ok: true, why: "", candidates: self.peer?.hostCandidates ?? 0)
                self.sent.removeAll()
                self.inflight = 0
                self.maxBitrate = self.capBitrate()
                self.requestKeyframe()
                self.publish(phase: .streaming, text: "송출 중 · 같은 망 직접 연결")
            },
            onClosed: { [weak self] why, wasOpen in
                guard let self, self.peerGen == gen else { return }
                let candidates = self.peer?.hostCandidates ?? 0
                self.peer = nil
                self.status.link = "relay"
                self.status.p2pWhy = why
                if !wasOpen { self.reportP2P(ok: false, why: why, candidates: candidates) }
                if wasOpen {
                    self.sendRaw(["type": "p2p", "on": false])
                    self.sent.removeAll()
                    self.inflight = 0
                    self.maxBitrate = self.capBitrate()
                    if self.bitrate > self.maxBitrate { self.bitrate = self.maxBitrate }
                    self.requestKeyframe()
                    self.publish(phase: .streaming, text: "직접 연결이 끊겨 서버로 송출 중")
                }
                // 다시 시도: 20초 → 40초 → … 최대 5분 (차가 나중에 핫스팟에 붙는 경우 등)
                guard self.carP2p, !self.stopping else { return }
                let delay = min(300.0, 20.0 * pow(2.0, Double(min(self.p2pTries, 4))))
                self.p2pTries += 1
                self.queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.startPeerIfPossible() }
            },
            onText: { [weak self] text in
                guard let self, self.peerGen == gen else { return }
                guard let data = text.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data, options: []),
                      let m = obj as? [String: Any], (m["type"] as? String) == "ctl",
                      let c = m["c"] as? String else { return }
                self.onCtl(c)
            }))
        peer = link
        link.start()
    }

    /// 직접 연결 결과를 차량(암호화 제어)과 서버(이유만)에 알린다 — 차량 정보 패널·관리자 표시용
    private func reportP2P(ok: Bool, why: String, candidates: Int) {
        guard ready, !ps.isEmpty else { return }
        let reason = String(why.prefix(60))
        sendCtl(["k": "p2pst", "ps": ps, "ok": ok, "why": reason, "cand": candidates, "ap": false])
        if !ok { sendRaw(["type": "p2p", "on": false, "why": reason]) }
    }

    private func closePeer() {
        let wasOpen = peer?.open == true
        peer?.close()
        peer = nil
        status.link = "relay"
        if wasOpen { sendRaw(["type": "p2p", "on": false]) }
    }

    // MARK: - 앱 명령

    private func pollCommand() {
        guard let cmd = LPShare.takeCommand(notBefore: lastCmdAt) else { return }
        lastCmdAt = cmd.at
        switch cmd.kind {
        case .confirm:
            confirmPairing()
        case .stop:
            stopAll(reason: "사용자가 중지했어요")
        case .quality:
            let v = min(max(cmd.value, 0), 2)
            LPStore.shared.quality = v
            preset = LP.presets[v]
            qualityValue = v
            restartEncoder()
            sendInfo()
            requestKeyframe()
        case .p2p:
            p2pEnabled = cmd.value == 1
            LPStore.shared.p2p = p2pEnabled
            if !p2pEnabled {
                carP2p = false
                closePeer()
            } else if ready { startPeerIfPossible() }
        case .keyframe:
            requestKeyframe()
        }
    }

    // MARK: - 상태 공유

    private func publish(phase: LiveStatus.Phase, text: String, sas: String = "") {
        status.phase = phase
        status.text = text
        status.sas = sas
        if phase == .failed || phase == .stopped { status.error = text }
        publishStatus(force: true)
    }

    private func publishStatus(force: Bool) {
        let now = Date()
        guard force || now.timeIntervalSince(lastStatusAt) > 0.5 else { return }
        lastStatusAt = now
        status.codec = mode.isEmpty ? status.codec : mode.uppercased()
        var snapshot = status
        snapshot.updated = now.timeIntervalSince1970
        LPShare.writeStatus(snapshot)
        onStatus?(snapshot)
    }

    // MARK: - 종료

    private func stopAll(reason: String) {
        guard !stopping else { return }
        stopping = true
        ticker?.cancel(); ticker = nil
        cmdPoll?.cancel(); cmdPoll = nil
        closePeer()
        encoder?.stop()
        encoder = nil
        if !reason.isEmpty, !reason.hasPrefix("사용자가") { LPStore.shared.lastError = reason }
        sendRaw(["type": "p2p", "on": false])
        relay?.close()
        relay = nil
        relayOpen = false
        ready = false
        carOn = false
        seq = 0
        sent.removeAll()
        inflight = 0
        cancelPairing()
        mode = ""
        status.phase = .stopped
        status.text = reason.isEmpty ? "중지됨" : reason
        status.error = reason
        status.sas = ""
        publishStatus(force: true)

        // 시스템 방송(Control Center의 녹화 표시)도 함께 끝낸다 — 세션이 죽은 채로 남지 않도록
        if let finish = onFinishRequest {
            let message = reason.isEmpty ? "보내기를 끝냈어요" : reason
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.2) { finish(message) }
        }
    }
}
