// 로그인 화면 — 카카오 / Google / 접속코드 (v1.0.26: 게스트 둘러보기 제거)
import SwiftUI

struct LoginView: View {
    @EnvironmentObject private var model: AppModel
    @State private var code = ""
    @State private var showCode = false

    var body: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "airplayvideo")
                .font(.system(size: 46, weight: .semibold))
                .foregroundColor(Theme.green)
                .padding(.bottom, 4)
            Text("라이브픽")
                .font(.system(size: 30, weight: .bold))
                .foregroundColor(Theme.ink)
            Text("폰 화면을 다른 기기 화면으로 바로")
                .font(.system(size: 15))
                .foregroundColor(Theme.mute)

            Spacer()

            if model.busy {
                ProgressView().tint(Theme.green).padding()
            } else {
                if model.providers.kakao {
                    BigButton(title: "카카오로 시작하기", background: Theme.kakao, foreground: Color(red: 0.098, green: 0.098, blue: 0.098)) {
                        model.beginKakao()
                    }
                }
                if model.providers.google {
                    BigButton(title: "Google로 로그인", background: .white, foreground: Color(red: 0.098, green: 0.098, blue: 0.098)) {
                        model.beginGoogle()
                    }
                }
                if model.providers.code {
                    Button {
                        showCode = true
                    } label: {
                        Text("접속코드로 로그인")
                            .font(.system(size: 14))
                            .foregroundColor(Theme.mute)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.plain)
                }
            }

            if showCode {
                VStack(spacing: 8) {
                    TextField("접속코드", text: $code)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
                        .foregroundColor(Theme.ink)
                    BigButton(title: "로그인", background: Theme.card, foreground: Theme.ink) {
                        Task { await model.loginWithCode(code) }
                    }
                }
                .padding(.top, 4)
            }

            Text("앱 접속코드는 관리자 화면에서 확인할 수 있어요. 같은 계정으로 로그인하면 기기 목록과 한도가 함께 따라갑니다.")
                .font(.system(size: 11))
                .foregroundColor(Theme.dim)
                .multilineTextAlignment(.center)
                .padding(.top, 6)

            Spacer().frame(height: 8)
            LegalFooter()
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
    }
}
