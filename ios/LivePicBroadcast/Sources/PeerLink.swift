// 같은 와이파이·핫스팟에서 폰 → 차량 직접 연결 (WebRTC DataChannel) — 안드로이드 `PeerLink.kt`의 iOS 판
//  · 외부 STUN·TURN 없이 로컬 주소만 사용 → 같은 망이 아니면 연결되지 않고 서버 중계로 계속
//  · 협상(SDP)은 기존 E2E 암호화 제어 채널로 주고받음 → DTLS 지문을 서버가 바꿔치기할 수 없음
//  · 프레임은 원래처럼 AES-GCM 암호문 그대로 보냄 (DTLS 위에 한 겹 더)
//  · 방송 확장의 메모리 한도(iOS 정책) 때문에, 남은 메모리가 적으면 시작하지 않고 중계로 계속한다
import Foundation
import WebRTC
import os

final class PeerLink: NSObject {

    struct Handlers {
        var onOffer: (String) -> Void
        var onOpen: () -> Void
        var onClosed: (String, Bool) -> Void
        var onText: (String) -> Void
    }

    private static let gatherMs = 2_500
    private static let openMs = 12_000
    private static var factory: RTCPeerConnectionFactory?

    private let handlers: Handlers
    private let queue: DispatchQueue
    private var pc: RTCPeerConnection?
    private var dc: RTCDataChannel?
    private(set) var open = false
    /// offer에 담긴 로컬(host) 후보 수 — 직접 연결 실패 안내에 쓴다
    private(set) var hostCandidates = 0
    private var done = false
    private var offerSent = false
    private var timer: DispatchWorkItem?

    init(queue: DispatchQueue, handlers: Handlers) {
        self.queue = queue
        self.handlers = handlers
        super.init()
    }

    /// 확장에서 WebRTC를 쓸 만큼 메모리가 남았는지 (아니면 중계만 쓴다)
    static func hasMemory() -> Bool {
        let available = os_proc_available_memory()
        return available == 0 || available > 24 * 1024 * 1024
    }

    private static func sharedFactory() -> RTCPeerConnectionFactory {
        if let factory { return factory }
        RTCInitializeSSL()
        let encoder = RTCDefaultVideoEncoderFactory()
        let decoder = RTCDefaultVideoDecoderFactory()
        let f = RTCPeerConnectionFactory(encoderFactory: encoder, decoderFactory: decoder)
        factory = f
        return f
    }

    func start() {
        guard PeerLink.hasMemory() else { finish("확장 메모리 부족"); return }
        let config = RTCConfiguration()
        config.iceServers = []
        config.sdpSemantics = .unifiedPlan
        config.tcpCandidatePolicy = .disabled
        config.continualGatheringPolicy = .gatherOnce
        config.bundlePolicy = .maxBundle
        config.rtcpMuxPolicy = .require
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let connection = PeerLink.sharedFactory().peerConnection(with: config, constraints: constraints, delegate: self) else {
            finish("WebRTC 초기화 실패")
            return
        }
        pc = connection
        let dcConfig = RTCDataChannelConfiguration()
        dcConfig.isOrdered = true
        dcConfig.isNegotiated = false
        guard let channel = connection.dataChannel(forLabel: "lp", configuration: dcConfig) else {
            finish("채널 생성 실패")
            return
        }
        channel.delegate = self
        dc = channel

        connection.offer(for: constraints) { [weak self] sdp, error in
            guard let self else { return }
            self.queue.async {
                if let error { self.finish("offer 실패: \(error.localizedDescription)"); return }
                guard let sdp else { self.finish("offer 실패"); return }
                connection.setLocalDescription(sdp) { [weak self] error in
                    guard let self else { return }
                    self.queue.async {
                        if let error { self.finish("offer 적용 실패: \(error.localizedDescription)"); return }
                        // 주소 수집이 늦어도 이 시점엔 보낸다 (수집 완료 시 한 번 더 시도)
                        let work = DispatchWorkItem { [weak self] in self?.sendOffer() }
                        self.timer = work
                        self.queue.asyncAfter(deadline: .now() + .milliseconds(PeerLink.gatherMs), execute: work)
                        self.queue.asyncAfter(deadline: .now() + .milliseconds(PeerLink.openMs)) { [weak self] in
                            guard let self, !self.open else { return }
                            self.finish("같은 망에서 연결되지 않음")
                        }
                    }
                }
            }
        }
    }

    private func sendOffer() {
        guard !done, !offerSent, let pc, let local = pc.localDescription else { return }
        let sdp = local.sdp
        hostCandidates = sdp.split(separator: "\n").filter { $0.hasPrefix("a=candidate") && $0.contains(" typ host") }.count
        guard hostCandidates > 0 else { finish("이 기기의 로컬 주소를 찾지 못함"); return }
        offerSent = true
        handlers.onOffer(sdp)
    }

    func onAnswer(_ sdp: String) {
        guard !done, let pc else { return }
        pc.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: sdp)) { [weak self] error in
            guard let self, let error else { return }
            self.queue.async { self.finish("응답 적용 실패: \(error.localizedDescription)") }
        }
    }

    /// 프레임 전송: 첫 바이트 0 = 한 조각, 1 = 이어짐, 2 = 마지막 조각 (차량 `car.js`와 같은 규칙)
    func send(_ data: Data) -> Bool {
        guard open, let dc else { return false }
        if data.count <= LP.chunkSize {
            var one = Data([0])
            one.append(data)
            return dc.sendData(RTCDataBuffer(data: one, isBinary: true))
        }
        var offset = 0
        var ok = true
        while offset < data.count && ok {
            let n = min(LP.chunkSize, data.count - offset)
            let last = offset + n >= data.count
            var piece = Data([last ? 2 : 1])
            piece.append(data.subdata(in: offset..<(offset + n)))
            ok = dc.sendData(RTCDataBuffer(data: piece, isBinary: true))
            offset += n
        }
        return ok
    }

    func sendText(_ text: String) -> Bool {
        guard open, let dc, let data = text.data(using: .utf8) else { return false }
        return dc.sendData(RTCDataBuffer(data: data, isBinary: false))
    }

    func bufferedAmount() -> Int64 {
        guard let dc else { return 0 }
        return Int64(dc.bufferedAmount)
    }

    func close() {
        done = true
        release()
    }

    private func finish(_ why: String) {
        guard !done else { return }
        let was = open
        done = true
        open = false
        release()
        handlers.onClosed(why, was)
    }

    private func release() {
        open = false
        timer?.cancel(); timer = nil
        dc?.delegate = nil
        dc?.close()
        pc?.delegate = nil
        pc?.close()
        dc = nil
        pc = nil
    }
}

extension PeerLink: RTCPeerConnectionDelegate {
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        if newState == .failed { queue.async { self.finish("같은 망 경로 끊김") } }
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {
        if newState == .complete { queue.async { self.sendOffer() } }
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
        dataChannel.delegate = self
        dc = dataChannel
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        if newState == .failed || newState == .closed { queue.async { self.finish("같은 망 경로 끊김") } }
    }
}

extension PeerLink: RTCDataChannelDelegate {
    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        queue.async {
            switch dataChannel.readyState {
            case .open:
                if !self.open { self.open = true; self.handlers.onOpen() }
            case .closing, .closed:
                self.finish("직접 연결 끊김")
            default:
                break
            }
        }
    }

    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard !buffer.isBinary else { return }   // 차량 → 폰은 제어(텍스트)만
        guard buffer.data.count <= 16_000, let text = String(data: buffer.data, encoding: .utf8) else { return }
        queue.async { if !self.done { self.handlers.onText(text) } }
    }
}
