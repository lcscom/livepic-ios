// 설정 — 화질 · 같은 망 직접 연결 · 계정 · 버전
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationStack {
            List {
                Section("화질") {
                    Picker(selection: Binding(
                        get: { model.quality },
                        set: { model.setQuality($0) })) {
                        ForEach(0..<3, id: \.self) { index in
                            Text(LP.qualityNames[index]).tag(index)
                        }
                    } label: { Text("프리셋") }
                    .pickerStyle(.segmented)
                    Text(qualityNote)
                        .font(.system(size: 12))
                        .foregroundColor(Theme.mute)
                }

                Section("연결") {
                    Toggle(isOn: Binding(
                        get: { model.p2p },
                        set: { model.setP2P($0) })) { Text("같은 망 직접 연결") }
                    Text("받는 기기가 폰 핫스팟이나 같은 와이파이에 있으면 서버를 거치지 않고 바로 보내요. 지연이 줄고 모바일 데이터를 거의 쓰지 않아요. 첫 사용 때 '로컬 네트워크' 접근 허용을 한 번 물어봅니다.")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.mute)
                }

                if let last = model.last {
                    Section("마지막 기기") {
                        Text("채널 \(last.channel.prefix(6))…" + (last.isPaired ? " · 확인됨" : " · 확인 필요"))
                            .font(.system(size: 13))
                            .foregroundColor(Theme.ink)
                        Button("이 기기 연결 정보 지우기") {
                            LPStore.shared.last = nil
                            model.reload()
                        }
                        .foregroundColor(.red)
                    }
                }

                Section("계정") {
                    if !model.nick.isEmpty {
                        Text(model.nick).foregroundColor(Theme.ink)
                    }
                    Button("로그아웃") { model.logout() }
                        .foregroundColor(.red)
                }

                Section("약관·안전") {
                    Link("개인정보 처리방침", destination: URL(string: LP.baseURL.absoluteString + "/privacy")!)
                    Link("이용약관", destination: URL(string: LP.baseURL.absoluteString + "/terms")!)
                    Text("알림을 포함한 화면 전체가 받는 화면에 보입니다. 운전 중 등 화면을 보거나 조작하면 위험하거나 법으로 금지된 상황에서는 사용하지 마세요.")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.mute)
                }

                Section("정보") {
                    LabeledContent("앱", value: model.appVersion)
                    LabeledContent("서버", value: model.serverLabel.isEmpty ? "확인 중" : model.serverLabel)
                    Link("live.withpic.app 열기", destination: LP.baseURL)
                    Text("화면·제어는 폰과 받는 화면 사이에서만 풀 수 있는 종단간 암호화입니다. 중계 서버와 Cloudflare는 암호문만 봅니다.")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.mute)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle("설정")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("닫기") { model.showSettings = false }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var qualityNote: String {
        switch model.quality {
        case 0: return "절약 · 긴 변 960px · 24fps · H.264 약 2.2Mbps"
        case 2: return "고화질 · 긴 변 1600px · 45fps · H.264 약 12Mbps"
        default: return "자동 · 긴 변 1280px · 30fps · H.264 약 6Mbps"
        }
    }
}
