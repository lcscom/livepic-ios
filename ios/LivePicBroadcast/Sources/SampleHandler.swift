// ReplayKit 방송 확장 — 시스템이 화면 프레임을 넘겨 주면 세션이 인코딩·암호화해 차량으로 보낸다
import ReplayKit
import CoreMedia
import Foundation

final class SampleHandler: RPBroadcastSampleHandler {

    private var session: LPSession?

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        let store = LPStore.shared
        guard let target = store.last ?? store.pending, let token = store.token else {
            finish("앱에서 기기 연결을 먼저 준비해 주세요")
            return
        }
        let config = LPSession.Config(session: target, token: token,
                                      quality: store.quality, p2p: store.p2p)
        let session = LPSession(config: config)
        self.session = session
        session.onStatus = { status in
            if status.phase == .failed { LPShare.writeStatus(status) }
        }
        session.onFinishRequest = { [weak self] message in
            self?.session = nil
            self?.finishBroadcastWithError(NSError(
                domain: "app.withpic.livepic.broadcast", code: 0,
                userInfo: [NSLocalizedDescriptionKey: message]))
        }
        session.start()
    }

    override func broadcastPaused() {}

    override func broadcastResumed() {}

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video, let session else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        session.push(pixelBuffer: pixelBuffer, pts: pts)
    }

    override func broadcastFinished() {
        session?.stopAndWait(reason: "사용자가 방송을 끝냈어요")
        session = nil
    }

    private func finish(_ message: String) {
        var status = LiveStatus()
        status.phase = .failed
        status.text = message
        status.error = message
        LPShare.writeStatus(status)
        let error = NSError(domain: "app.withpic.livepic.broadcast", code: 1,
                            userInfo: [NSLocalizedDescriptionKey: message])
        finishBroadcastWithError(error)
    }
}
