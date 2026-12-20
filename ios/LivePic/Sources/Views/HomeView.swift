// 홈 — 연결(QR·붙여넣기) · 확인코드 · 송출 상태 · 설정
import SwiftUI
import UIKit

struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showPaste = false
    @State private var paste = ""
    @State private var hostCopied = false

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                header
                if model.isPairing {
                    pairingCard
                } else if model.isStreaming {
                    streamingCard
                } else {
                    connectCard
                    if model.last != nil { resumeButton }
                    quickCard
                }
                if model.broadcastRunning, !model.isPairing {
                    footerRunning
                }
                if !model.updateVersion.isEmpty, model.updateVersion != shortVersion {
                    updateRow
                }
                LegalFooter().padding(.top, 6)
                Text("앱 \(model.appVersion)" + (model.serverLabel.isEmpty ? "" : " · 서버 \(model.serverLabel)"))
                    .font(.system(size: 10))
                    .foregroundColor(Theme.dim)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 28)
        }
        .scrollIndicators(.hidden)
        .onAppear { if model.p2p { LocalNetworkPrompt.shared.promptIfNeeded() } }
        .sheet(isPresented: $showPaste) {
            pasteSheet
        }
    }

    private var shortVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? ""
    }

    // ───────── 머리 ─────────
    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "airplayvideo")
                .font(.system(size: 22, weight: .semibold))
                .foregroundColor(Theme.green)
            VStack(alignment: .leading, spacing: 2) {
                Text("라이브픽").font(.system(size: 20, weight: .bold)).foregroundColor(Theme.ink)
                Text(model.broadcastRunning ? (model.status.text.isEmpty ? "보내는 중" : model.status.text) : "받는 기기 브라우저에서 열고 QR을 찍으세요")
                    .font(.system(size: 12))
                    .foregroundColor(Theme.mute)
                    .lineLimit(2)
            }
            Spacer()
            Button {
                model.showSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 18))
                    .foregroundColor(Theme.mute)
                    .padding(8)
            }
            .buttonStyle(.plain)
        }
        .padding(.bottom, 6)
    }

    // ───────── 확인코드 ─────────
    private var pairingCard: some View {
        Card {
            VStack(spacing: 10) {
                Text("받는 화면의 숫자와 같나요?")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(Theme.ink)
                Text(model.status.sas)
                    .font(.system(size: 44, weight: .bold, design: .monospaced))
                    .foregroundColor(Theme.ink)
                    .tracking(4)
                Text("같을 때만 누르세요. 다르면 다른 화면(가짜 QR·링크)으로 연결된 거예요.")
                    .font(.system(size: 12))
                    .foregroundColor(Theme.mute)
                    .multilineTextAlignment(.center)
                if model.status.phase == .awaitingCar {
                    Text("이제 받는 화면에서도 '맞아요'를 눌러 주세요")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Theme.green)
                        .padding(.top, 4)
                } else {
                    BigButton(title: "맞아요") { model.confirm() }
                        .padding(.top, 6)
                }
                Button {
                    model.stopBroadcast()
                } label: {
                    Text("아니요, 취소")
                        .font(.system(size: 14))
                        .foregroundColor(Theme.mute)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // ───────── 송출 중 ─────────
    private var streamingCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Circle().fill(Theme.green).frame(width: 9, height: 9)
                    Text(model.status.text.isEmpty ? "송출 중" : model.status.text)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Theme.ink)
                }
                let link = model.status.link == "p2p" ? "같은 망 직접 연결 · 서버 안 거침" : "서버 중계"
                Text([model.status.codec, "\(model.status.width)×\(model.status.height)", link]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 12))
                    .foregroundColor(Theme.mute)
                HStack(spacing: 18) {
                    metric("\(model.status.kbps)", "kbps")
                    metric("\(model.status.fps)", "fps")
                    metric("\(model.status.rtt)", "ms")
                }
                .padding(.top, 2)
                BigButton(title: "보내기 중지", background: Theme.card, foreground: Theme.ink) {
                    model.stopBroadcast()
                }
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.dim, lineWidth: 1))
                .padding(.top, 4)
            }
        }
    }

    private func metric(_ value: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.system(size: 18, weight: .semibold, design: .rounded)).foregroundColor(Theme.ink)
            Text(unit).font(.system(size: 10)).foregroundColor(Theme.dim)
        }
    }

    // ───────── 연결하기 (메인 CTA 1개 + 보조 링크) ─────────
    private var connectCard: some View {
        VStack(spacing: 10) {
            hostChip
            Text("받는 기기 브라우저에서 위 주소를 열고 QR을 찍으세요")
                .font(.system(size: 12))
                .foregroundColor(Theme.mute)
                .multilineTextAlignment(.center)
            BigButton(title: "QR 찍고 연결") { model.showScanner = true }
            Button {
                showPaste = true
            } label: {
                Text("링크·코드 붙여넣기")
                    .font(.system(size: 13))
                    .foregroundColor(Theme.mute)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
        }
    }

    // ───────── 차량 브라우저 주소 — 틸 배지로 강조하고, 탭하면 복사 ─────────
    private var hostChip: some View {
        Button {
            UIPasteboard.general.string = "https://\(LPConfig.host)"
            withAnimation(.easeOut(duration: 0.15)) { hostCopied = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                withAnimation(.easeOut(duration: 0.2)) { hostCopied = false }
            }
        } label: {
            HStack(spacing: 9) {
                Circle().fill(Theme.green).frame(width: 7, height: 7)
                Text(LPConfig.host)
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .foregroundColor(Theme.green)
                    .tracking(0.2)
                Text(hostCopied ? "복사했어요" : "복사")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Theme.green.opacity(0.85))
                Image(systemName: hostCopied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Theme.green.opacity(0.85))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Capsule().fill(Theme.green.opacity(0.13)))
            .overlay(Capsule().stroke(Theme.green.opacity(0.45), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("받는 기기 브라우저 주소 \(LPConfig.host), 탭하면 복사")
    }

    // ───────── 보조 CTA: 최근 차량에 다시 연결 ─────────
    private var resumeButton: some View {
        Button {
            model.resumeLast()
        } label: {
            Text((model.last?.isPaired ?? true) ? "방금 연결한 화면에 다시 연결" : "방금 연결한 화면에 다시 연결 (확인 필요)")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(Theme.ink)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // ───────── 퀵 상태 카드: 자주 건드리는 2가지만 (탭 = 순환·토글) ─────────
    private var quickCard: some View {
        HStack(spacing: 0) {
            quickItem(caption: "화질", value: LP.qualityNames[min(max(model.quality, 0), 2)], on: false) {
                model.setQuality((model.quality + 1) % 3)
            }
            Rectangle().fill(Theme.line).frame(width: 1, height: 26)
            quickItem(caption: "직결", value: model.p2p ? "켜짐" : "꺼짐", on: model.p2p) {
                model.setP2P(!model.p2p)
            }
        }
        .padding(4)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }

    private func quickItem(caption: String, value: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text(caption).font(.system(size: 11)).foregroundColor(Theme.dim)
                Text(value).font(.system(size: 14, weight: .bold)).foregroundColor(on ? Theme.green : Theme.ink)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
        }
        .buttonStyle(.plain)
    }

    private var footerRunning: some View {
        HStack {
            Text("화면을 보내는 중이에요 · 다른 앱을 써도 계속돼요")
                .font(.system(size: 12))
                .foregroundColor(Theme.mute)
            Spacer()
        }
    }

    private var updateRow: some View {
        Button {
            if let url = URL(string: "https://apps.apple.com/app/id0000000000") { UIApplication.shared.open(url) }
        } label: {
            Text("새 버전 \(model.updateVersion) 이 있어요 · App Store")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Theme.warn)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
    }

    // ───────── 링크 붙여넣기 ─────────
    private var pasteSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("받는 화면 QR의 링크·코드").font(.system(size: 17, weight: .bold)).foregroundColor(Theme.ink)
            Text("받는 화면 아래 '복사'를 눌러 보낸 링크를 그대로 붙여넣어도 연결돼요.")
                .font(.system(size: 12))
                .foregroundColor(Theme.mute)
            TextField("https://live.withpic.app/j#…", text: $paste)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
                .foregroundColor(Theme.ink)
            BigButton(title: "연결") {
                if let session = QRCode.parse(paste) {
                    showPaste = false
                    model.connect(session)
                } else {
                    model.message = "라이브픽 연결 링크가 아니에요"
                }
            }
            Button {
                showPaste = false
            } label: {
                Text("닫기").font(.system(size: 14)).foregroundColor(Theme.mute)
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .padding(22)
        .presentationDetents([.height(320)])
        .background(Theme.bg)
    }
}
