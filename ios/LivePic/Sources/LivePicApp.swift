// 라이브픽 iOS — 앱 진입점
import SwiftUI

@main
struct LivePicApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .onOpenURL { url in model.handleOpenURL(url) }
        }
    }
}

/// 화면 색 (안드로이드 앱과 같은 톤)
enum Theme {
    static let bg = Color(red: 0.043, green: 0.051, blue: 0.063)
    static let card = Color(red: 0.075, green: 0.086, blue: 0.102)
    static let ink = Color(red: 0.949, green: 0.957, blue: 0.969)
    static let mute = Color(red: 0.545, green: 0.584, blue: 0.631)
    static let dim = Color(red: 0.247, green: 0.275, blue: 0.310)
    static let green = Color(red: 0.212, green: 0.886, blue: 0.627)
    static let line = Color(red: 0.145, green: 0.173, blue: 0.220)   // #252C38
    static let warn = Color(red: 1.0, green: 0.835, blue: 0.541)
    static let kakao = Color(red: 0.996, green: 0.898, blue: 0.0)
}

struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.card))
    }
}

struct BigButton: View {
    let title: LocalizedStringKey
    var background: Color = .white
    var foreground: Color = .black
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 18, weight: .bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(background))
                .foregroundColor(foreground)
        }
        .buttonStyle(.plain)
    }
}

/// 약관·개인정보 링크 + 안전 안내 (모든 화면 아래 공통)
struct LegalFooter: View {
    var body: some View {
        VStack(spacing: 6) {
            Text("운전 중 등 화면을 보면 안 되는 상황에서는 사용하지 마세요")
                .font(.system(size: 11))
                .foregroundColor(Theme.dim)
                .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                Link("개인정보 처리방침", destination: URL(string: LP.baseURL.absoluteString + "/privacy")!)
                Text("·").foregroundColor(Theme.dim)
                Link("이용약관", destination: URL(string: LP.baseURL.absoluteString + "/terms")!)
            }
            .font(.system(size: 11))
            .foregroundColor(Theme.mute)
        }
        .frame(maxWidth: .infinity)
    }
}
