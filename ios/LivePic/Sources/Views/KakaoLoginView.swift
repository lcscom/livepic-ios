// 소셜 로그인(카카오·Google) — 서버의 /auth/kakao · /auth/google 로그인 페이지를 앱 안에서 열고,
//  콜백에서 앱으로 돌려주는 코드(intent://auth?code=… 또는 livepic://auth?code=…)를 가로채 토큰으로 교환한다.
//  · 서버는 안드로이드용 intent:// 로 돌려주기 때문에, iOS에서는 그 이동을 취소하고 코드만 꺼내 쓴다 (서버 수정 불필요)
//  · PKCE: verifier는 폰에만, 서버에는 SHA-256 해시(cc)만 전달된다
import SwiftUI
import WebKit

struct WebAuthView: UIViewRepresentable {
    let url: URL
    var onCode: (String) -> Void
    var onClose: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let parent: WebAuthView

        init(_ parent: WebAuthView) { self.parent = parent }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let target = navigationAction.request.url,
               let code = Coordinator.authCode(from: target) {
                decisionHandler(.cancel)
                parent.onCode(code)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            // intent:// 같은 알 수 없는 스킴은 실패로 오지만, 코드는 위 decidePolicyFor에서 이미 처리된다
        }

        /// intent://auth?code=XXXX#Intent;scheme=livepic;…  또는  livepic://auth?code=XXXX
        static func authCode(from url: URL) -> String? {
            let text = url.absoluteString
            guard text.hasPrefix("intent://") || (url.scheme == "livepic" && url.host == "auth") else { return nil }
            guard let range = text.range(of: "code=") else { return nil }
            let rest = text[range.upperBound...]
            let end = rest.firstIndex(where: { $0 == "#" || $0 == "&" }) ?? rest.endIndex
            let code = String(rest[..<end])
            guard code.count >= 20, code.count <= 128 else { return nil }
            return code
        }
    }
}
