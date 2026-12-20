# 라이브픽 iOS (livepic-ios)

`lcscom/live` 저장소의 `ios/` 디렉토리만 분리한 공개 저장소입니다 — 라이브픽(LivePic) iPhone 앱과 ReplayKit 방송 확장.

| 타깃 | 번들 ID | 역할 |
|---|---|---|
| `LivePic` | `app.withpic.livepic` | 로그인(카카오·접속코드) · QR · 연결 확인 · 방송 시작/중지 · 설정 |
| `LivePicBroadcast` | `app.withpic.livepic.broadcast` | ReplayKit 화면 캡처 → H.264/JPEG → E2EE 송출 |
| `Shared` | — | HKDF·AES-GCM·ECDH, 프로토콜, App Group(`group.app.withpic.livepic`) 저장소 |

## 빌드 / TestFlight

- GitHub Actions `.github/workflows/ios.yml` — `macos-latest`에서 `xcodegen generate` → 시뮬레이터 컴파일 → (시크릿 4종이 있으면) 서명 아카이브 → App Store Connect(TestFlight) 업로드.
- 시크릿: `APPLE_TEAM_ID`, `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8_B64` (App Store Connect API 키 `.p8`의 base64).
- 로컬: `brew install xcodegen && cd ios && xcodegen generate && open LivePic.xcodeproj`
- 자세한 구조·프로토콜은 [`ios/README.md`](ios/README.md).
