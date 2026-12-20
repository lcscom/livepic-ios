# 라이브픽 iOS (LivePic)

폰 화면을 차량(테슬라 등) 브라우저로 실시간 송출하는 **iOS 앱 + ReplayKit 방송 확장**.
서버(`live.withpic.app`, `server.js`)·차량 웹(`public/car.js`)·안드로이드 앱(`android/`)과 **같은 프로토콜**로 동작하며, 서버·웹 코드는 바꾸지 않는다.

```
iPhone 화면 ─ ReplayKit ─ VideoToolbox(H.264) / JPEG ─ AES-256-GCM ─┬─ wss://live.withpic.app/ws/{채널}  (서버 중계)
                                                                   └─ WebRTC DataChannel                (같은 와이파이·핫스팟 직결)
                                                       차량 브라우저 ← WebCodecs 디코드 ← AES-GCM 복호
```

## 타깃

| 타깃 | 번들 ID | 역할 |
|---|---|---|
| `LivePic` | `app.withpic.livepic` | 로그인(카카오·접속코드), QR 스캔·링크 붙여넣기, 확인코드(6자리) 승인, 방송 시작/중지, 화질·직결 설정, 업데이트 안내 |
| `LivePicBroadcast` | `app.withpic.livepic.broadcast` | `RPBroadcastSampleHandler` — 화면 프레임 인코딩·암호화·송출, 차량의 ack·화질·키프레임 요청 처리 |
| `Shared` (양쪽 컴파일) | — | HKDF·AES-GCM·ECDH, 프레임 헤더, ctl 메시지, App Group 저장소·상태 파일 |

## 파일 구조

```
ios/
├── project.yml                     XcodeGen 정의 (패키지·타깃·entitlements)
├── LivePic/
│   ├── Info.plist  LivePic.entitlements  Assets.xcassets/
│   └── Sources/
│       ├── LivePicApp.swift        진입점 · 색/공통 뷰
│       ├── AppModel.swift          로그인·세션·상태·설정
│       ├── Services/API.swift      /api/auth/code · /api/auth/exchange · /api/version · App Store 버전
│       └── Views/                  RootView · LoginView · HomeView · BroadcastStartView
│                                   · QRScannerView · KakaoLoginView · SettingsView
├── LivePicBroadcast/
│   ├── Info.plist  LivePicBroadcast.entitlements
│   └── Sources/
│       ├── SampleHandler.swift     RPBroadcastSampleHandler
│       ├── LPSession.swift         프로토콜 상태기계 (등록·hello·페어링·송출·흐름제어)
│       ├── VideoEncoder.swift      H.264(VideoToolbox→Annex-B) · JPEG
│       ├── PeerLink.swift          WebRTC DataChannel 직결 (로컬 주소만, STUN/TURN 없음)
│       └── Relay.swift             URLSessionWebSocketTask 중계
└── Shared/
    ├── LPConfig.swift              서버·프리셋·QR 파싱·base64url
    ├── LPCrypto.swift              HKDF / AES-256-GCM / P-256 ECDH / SAS(6자리)
    ├── LPStore.swift               App Group UserDefaults (토큰·세션·설정)
    ├── LPProtocol.swift            프레임 헤더 · {"type":"ctl"} 봉인/개봉
    └── LPStatus.swift              status.json / command.json (앱 ↔ 확장)
```

## 프로토콜 호환 (안드로이드·서버와 동일)

| 항목 | 구현 |
|---|---|
| 등록 | `wss://live.withpic.app/ws/{c}?role=phone`, `Authorization: Bearer lp_…`, 첫 메시지 `{"type":"reg","v":hex(HKDF(K,"mirror-auth"))}` |
| 키 유도 | HKDF-SHA256(salt=32×0x00, info=`"livepic/"+용도`) → `mirror-frame` · `mirror-ctl` · `mirror-auth` |
| 차량 hello | `{k:"hello", nonce, caps, ep, pub, w, h, p2p, keep}` 수신 → `info` 회신(`ps`·`sid`·`seq`·`codec`·`quality`) |
| 첫 페어링 | 폰 `pair`(P‖cm) → 차량 `nc` → 폰 `reveal`(np) → 6자리 = `HMAC(HKDF(K,"sas"), C‖P‖np‖nc) % 1e6` → 양쪽 `맞아요` → 차량 `rekeyed`(K2) → 폰 `rekey`(서버 등록) |
| K2 | `HKDF(ECDH(P-256)‖K, "k2")` — QR 사진·중계 서버가 알아도 K2를 만들 수 없음 |
| 영상 프레임 | `[0xB2][sid 4][seq u32][flags]` + `AES-256-GCM(헤더=AAD)` — 10바이트 헤더가 위조 방지 |
| H.264 형식 | **Annex-B**(`00 00 00 01`) + 키프레임 앞 SPS/PPS — `car.toCodec()`가 `avc1.PPCCLL`을 읽는 형식 |
| 제어 | `{"type":"ctl","c":base64(IV‖암호문)}`, AAD `ctl:p2c`(폰→차량) / `ctl:c2p`(차량→폰), `n` 단조 증가, 세션 메시지는 `ps` 일치까지 확인 |
| 직결 | 폰이 offer(`{k:"rtc",t:"offer",sdp}`) → 차량이 answer → DataChannel `lp`(ordered). 60KB 넘는 키프레임은 첫 바이트 0/1/2로 조각 전송 |
| 서버 상태 | `{"type":"p2p","on":true/false}` 로 서버·관리자에 경로만 알림 (영상은 서버를 지나지 않음) |
| 흐름 제어 | 차량 ack(100ms) → 왕복지연·미확인 바이트 → 비트레이트 AIMD, 밀리면 델타 버리고 키프레임 요청 |
| 오류 코드 | 401·4003·4400·4403·4409·4410·4413·4429·4503·1012 를 앱 안내 문구로 매핑 |

### 안드로이드와 다른 점 (iOS 제약)

| 항목 | iOS |
|---|---|
| 화면 캡처 | ReplayKit 방송 확장. **사용자가 시스템 방송 버튼을 눌러야 시작**된다(프로그램 시작 불가) |
| 원격 터치·키보드·앱 실행 | 불가 → `info`에 `touch:false text:false media:false apps:0 wideOk:false`로 알려 차량이 해당 버튼을 숨긴다 |
| 화면 가리기 | 앞 화면 앱을 알 수 없어 미지원(항상 보냄) |
| 와이드(가로 고정) | 미지원 |
| 코덱 | H.264 + JPEG (HEVC는 AVCC→hvc1 변환이 필요해 아직 협상에서 제외) |
| 직결 메모리 | 방송 확장 메모리 한도가 작아 `os_proc_available_memory()`가 24MB 미만이면 직결을 건너뛰고 중계로 계속 |

## 빌드

```bash
brew install xcodegen
cd ios && xcodegen generate        # LivePic.xcodeproj 생성
open LivePic.xcodeproj             # Xcode 15.4+ / iOS 16+
```

서명 전에 정해야 하는 값:

1. **팀/번들 ID** — `project.yml`의 `DEVELOPMENT_TEAM`, 필요하면 `PRODUCT_BUNDLE_IDENTIFIER`.
2. **App Group** — 두 타깃 entitlements의 `group.app.withpic.livepic` 을 자기 팀 App Group으로 등록(같은 이름 권장). 확장이 세션·토큰을 이 컨테이너에서 읽는다.
3. **WebRTC 패키지** — `stasel/WebRTC` `129.0.0`(SPM). Xcode가 툴체인 불일치를 경고하면 `project.yml`의 `exactVersion`만 올리면 된다.
4. **카메라/로컬 네트워크** — 첫 실행 때 권한을 묻는다. 로컬 네트워크는 같은 망 직결을 쓸 때 필요.

GitHub Actions(`.github/workflows/ios.yml`)는 **서명 없이 컴파일·아카이브 검증**까지만 한다(시크릿 없이도 통과). TestFlight 업로드는 `APPSTORE_*` 시크릿을 넣으면 켜진다.

## 쓰는 순서

1. 차량에서 `live.withpic.app` → QR.
2. 앱에서 `QR 찍고 연결`(또는 링크 붙여넣기) → 로그인은 최초 1회.
3. `화면 보내기 시작` → 시스템 방송 버튼 → **방송 시작** 확인.
4. 처음 연결이면 폰과 차량 화면에 같은 6자리 → **양쪽에서 `맞아요`**.
5. 다른 앱(내비 등)을 써도 계속 송출된다. 끝낼 때는 앱의 `보내기 중지` 또는 시스템 방송 중지.

## 남은 것 (App Store)

- Apple Developer Program 가입·App ID(`app.withpic.livepic`, `.broadcast`)·App Group 등록 → 자동 서명.
- `iosUrl`(서버 관리자 '앱 설치' 메뉴)에 App Store 주소를 넣으면 차량 QR의 아이폰 안내가 스토어 버튼으로 바뀐다.
- 스크린샷·심사 메모: "화면 공유는 사용자가 시스템 방송 버튼으로 직접 시작" / "계정은 서버 접속코드 또는 카카오".
- 카카오 로그인: iOS는 앱 안 웹뷰에서 서버의 `intent://auth?code=…` 콜백을 가로채 코드만 사용한다(서버 수정 불필요). 카카오 디벨로퍼스에 iOS 플랫폼을 추가할 필요도 없다.
