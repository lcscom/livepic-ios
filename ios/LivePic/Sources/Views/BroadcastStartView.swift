// 방송 시작 — iOS는 시스템 방송 버튼(RPSystemBroadcastPickerView)을 사용자가 직접 눌러야 시작된다
//  (안드로이드의 '화면 공유 허용'과 같은 성격의 시스템 확인 단계)
import SwiftUI
import ReplayKit

struct BroadcastStartView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 12) {
            Text("화면 보내기 시작").font(.system(size: 18, weight: .bold)).foregroundColor(Theme.ink)
            Text("아래 버튼을 누르고 '방송 시작'을 확인하면 폰 화면이 받는 화면으로 전송돼요. 다른 앱을 써도 계속됩니다.")
                .font(.system(size: 12))
                .foregroundColor(Theme.mute)
                .multilineTextAlignment(.center)
            BroadcastPicker()
                .frame(width: 72, height: 72)
                .padding(.top, 4)
            Text(model.last?.isPaired == true ? "이미 확인한 기기면 숫자 확인 없이 바로 이어져요." : "처음 연결이면 폰과 받는 화면에 같은 숫자가 뜹니다. 양쪽에서 '맞아요'를 눌러 주세요.")
                .font(.system(size: 11))
                .foregroundColor(Theme.dim)
                .multilineTextAlignment(.center)
            Button {
                model.showBroadcastPicker = false
            } label: {
                Text("닫기").font(.system(size: 14)).foregroundColor(Theme.mute).padding(.top, 4)
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .padding(22)
        .background(Theme.bg)
        .onChange(of: model.broadcastRunning) { running in
            if running { model.showBroadcastPicker = false }   // 방송이 시작되면 시트를 닫고 상태를 보여 준다
        }
    }
}

/// 시스템 방송 선택 버튼 — preferredExtension으로 우리 확장만 지정한다
struct BroadcastPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let view = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 72, height: 72))
        view.preferredExtension = LP.broadcastBundleID
        view.showsMicrophoneButton = false
        view.backgroundColor = .clear
        for sub in view.subviews {
            if let button = sub as? UIButton {
                button.tintColor = .white
                button.backgroundColor = UIColor(white: 0.12, alpha: 1)
                button.layer.cornerRadius = 36
            }
        }
        return view
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
}
