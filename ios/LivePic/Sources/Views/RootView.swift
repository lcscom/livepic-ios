// 첫 화면 — 로그인 전에는 로그인, 로그인 뒤에는 연결·송출 화면
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            if model.token == nil {
                LoginView()
            } else {
                HomeView()
            }
        }
        .alert("알림", isPresented: Binding(
            get: { !model.message.isEmpty },
            set: { if !$0 { model.message = "" } })) {
            Button("확인", role: .cancel) { model.message = "" }
        } message: {
            Text(model.message)
        }
        .sheet(isPresented: $model.showScanner) {
            QRScannerView(
                onFound: { text in
                    model.showScanner = false
                    if let session = QRCode.parse(text) {
                        model.connect(session)
                    } else {
                        model.message = "라이브픽 연결 QR이 아니에요"
                    }
                },
                onClose: { model.showScanner = false })
        }
        .sheet(isPresented: $model.showBroadcastPicker) {
            BroadcastStartView()
                .environmentObject(model)
                .presentationDetents([.height(430)])
        }
        .sheet(isPresented: $model.showSettings) {
            SettingsView().environmentObject(model)
        }
        .sheet(isPresented: $model.showWebAuth) {
            if let url = model.webAuthURL {
                WebAuthView(url: url, onCode: { code in
                    model.showWebAuth = false
                    Task { await model.finishKakao(code: code) }
                }, onClose: { model.showWebAuth = false })
                    .ignoresSafeArea()
            }
        }
    }
}
