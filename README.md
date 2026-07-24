# TigerReconnect

macOS용 [TigerVNC](https://tigervnc.org/) 메뉴 바 감시자입니다. TigerVNC를 외부 프로세스로 실행하고, 네트워크·VPN·서버 상태에 따라 자동으로 다시 연결합니다. TigerVNC 자체는 수정하지 않습니다.

**요구 사항:** macOS 26+, Apple Silicon, `/Applications/TigerVNC.app` 설치

## 빌드 & 실행

1. Xcode 15+에서 `TigerReconnect.xcodeproj`를 엽니다.
2. 스킴 **TigerReconnect**, 실행 대상은 **My Mac**으로 설정합니다.
3. 필요하면 Signing & Capabilities에서 **Signing Team**을 지정합니다.
4. ⌘R로 빌드 및 실행합니다.

메뉴 바 앱이며, 실행 시 Preferences 창이 함께 열립니다.

## 최초 설정

1. Preferences에서 host / port / password file (예: '~/.vnc/passwd') 설정
2. (집 등) VPN이 필요하면 **Enable VPN Check**와 VPN host/port 설정
3. 메뉴 바 **Connect**

설정: `~/Library/Application Support/TigerReconnect/config.json`

## 메뉴 바

| 아이콘 | 상태 |
|------|------|
| 🟢 | Connected |
| 🟡 | Connecting / Waiting Network / Waiting VPN / Waiting Server |
| 🔴 | Stopped |

메뉴: Reconnect Now, Disconnect, **Auto Reconnect**, **Enable VPN Check**, Preferences, Quit

## 연결 전략

```
네트워크? → 서버 TCP? → (실패 시, VPN 체크 on이면) VPN TCP? → Waiting Server → Launch
```

- 사내 LAN만으로 서버가 되면 VPN을 요구하지 않음
- VPN 체크는 메뉴/Preferences에서 즉시 on/off
- 이미 실행 중인 TigerVNC가 있으면 중복 실행하지 않고 감시(adopt)

### TCP 프로브

재연결 평가 시에만 VNC/VPN 포트에 TCP 연결을 시도합니다. 연결 중 heartbeat는 하지 않습니다 (VNC *Too many security failures* 방지).

### 재시도

기본 **15 → 30 → 60초** 백오프. Auto Reconnect가 꺼져 있으면 자동 재시도하지 않고 **Reconnect Now**만 사용합니다.

## 설계 메모

- VNC 클라이언트가 아님 — 공식 Viewer만 감시합니다.
- Sandbox는 **끔** 상태입니다 (TigerVNC 실행 및 password 파일 읽기 위해).
- 재연결 타이머를 제외하면 이벤트 드리븐이며, 유휴 시 CPU는 거의 0에 가깝습니다.
- 멀티 서버 설정은 준비되어 있고, 한 번에 하나의 활성 서버만 사용합니다.

## 로그

Console.app → subsystem `com.tigervnc.TigerReconnect` (App, Supervisor, Launcher, Network, VPN, Config)
