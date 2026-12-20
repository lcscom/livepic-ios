// 같은 망 직접 연결에 필요한 '로컬 네트워크' 권한을 미리 묻는다
//  · iOS는 첫 로컬망 접근 때 권한 창을 띄우는데, 방송 확장(별도 프로세스)에서는 창이 뜨지 않아
//    그대로면 WebRTC가 로컬 주소를 못 찾는다. 앱에서 한 번 접근을 시도해 권한을 받아 둔다.
import Foundation
import Network

final class LocalNetworkPrompt {
    static let shared = LocalNetworkPrompt()

    private var browser: NWBrowser?
    private var asked = false

    func promptIfNeeded() {
        guard !asked else { return }
        asked = true
        let params = NWParameters()
        params.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: "_livepic._tcp", domain: nil), using: params)
        browser.stateUpdateHandler = { _ in }
        browser.start(queue: .global(qos: .utility))
        self.browser = browser
        // 권한 창이 뜨고 결과가 정해질 시간만 잠깐 돌린다 (검색 결과는 쓰지 않는다)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 4) { [weak self] in
            browser.cancel()
            self?.browser = nil
        }
    }
}
