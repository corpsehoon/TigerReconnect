# TigerReconnect

macOS용 [TigerVNC](https://tigervnc.org/) 메뉴 바 감시자입니다. TigerVNC를 외부 프로세스로 실행하고, 네트워크가 복구되면 자동으로 다시 연결합니다. TigerVNC 자체는 수정하지 않습니다.

**요구 사항:** macOS 26+, Apple Silicon, `/Applications/TigerVNC.app` 설치

## 빌드 & 실행

1. Xcode 15+에서 `TigerReconnect.xcodeproj`를 엽니다.
2. 스킴 **TigerReconnect**, 실행 대상은 **My Mac**으로 설정합니다.
3. 필요하면 Signing & Capabilities에서 **Signing Team**을 지정합니다.
4. ⌘R로 빌드 및 실행합니다.

메뉴 바 전용 앱(`LSUIElement`)이라 Dock 아이콘은 없습니다. 실행 시 Preferences 창이 함께 열려 설정을 바로 할 수 있습니다.

```bash
# CLI 빌드 (Command Line Tools만으로는 불가, 전체 Xcode 필요)
xcodebuild -scheme TigerReconnect -configuration Debug build
```

## 최초 설정

1. **Preferences…**를 엽니다 (또는 실행 시 뜨는 창 사용).
2. **host**, **port**(절대 TCP 포트, 예: `6101`), **password file**(예: `~/.vnc/passwd`)을 입력합니다.
3. 메뉴 바에서 **Connect**를 선택합니다 (이후에는 **Reconnect Now**).

설정 파일 위치:

`~/Library/Application Support/TigerReconnect/config.json`

예시:

```json
{
  "servers": [
    {
      "name": "host",
      "host": "192.168.xx.xx",
      "port": 1111,
      "passwordFile": "~/.vnc/passwd"
    }
  ],
  "retryInterval": 15,
  "useBackoff": true,
  "maxRetryInterval": 60,
  "activeServerIndex": 0
}
```

## 메뉴 바 상태

| 아이콘 | 상태 |
|------|--------|
| 🟢 | 연결됨 |
| 🟡 | 연결 중 / 재연결 대기 |
| 🔴 | 중지 (자동 재연결 안 함) |

## 재연결 동작

네트워크가 끊기면 TigerVNC는 오류 창을 띄운 채 종료되지 않는 경우가 많습니다. TigerReconnect는 다음을 수행합니다.

1. `NWPathMonitor`로 경로 끊김 감지
2. 멈춰 있는 Viewer 종료
3. 경로가 다시 살아나면 TigerVNC 재실행

**중요:** VNC 포트에 TCP로 헬스체크하지 않습니다. 연결만 맺고 끊는 방식은 서버에 실패한 핸드셰이크로 보여 *“Too many security failures”* 잠금을 유발할 수 있습니다.

### 재시도 간격

| 상황 | 간격 |
|-----------|----------|
| 네트워크 끊김 후 첫 재시도 | **15초** (Preferences → Retry interval 기본값) |
| 계속 실패 | 2배: **15 → 30 → 60초** (상한) |
| Viewer가 약 8초 안에 종료 (인증/잠금) | **20초+** 쿨다운 후 백오프 |

대기 중에는 VNC 포트를 폴링하지 않습니다. 타이머와 경로 변경 이벤트만 사용합니다. Preferences에서 기본/최대 간격을 바꿀 수 있습니다.

### 중지 vs 자동 재연결

| 동작 | 결과 |
|--------|--------|
| 메뉴 **Disconnect** / **Quit TigerReconnect** | 중지 — 다시 실행하지 않음 |
| 네트워크 경로 끊김 / 절전 후 복귀 | Waiting → 자동 재연결 |
| 경로가 정상인 상태에서 사용자가 TigerVNC만 닫음 | 의도적 종료로 간주 |

## 아키텍처

```
MenuBarExtra + Preferences (App.swift)
        │
        ▼
  VNCSupervisor          ← 상태 머신 + retry/backoff
     │         │
     ▼         ▼
TigerLauncher  NetworkMonitor
     │              │
  Process()    NWPathMonitor only (VNC TCP 프로브 없음)
     │
TigerVNC.app ──TCP──► VNC 서버 (host:port)
```

| 모듈 | 역할 |
|--------|------|
| `App.swift` | `MenuBarExtra` UI, Preferences 창 |
| `VNCSupervisor.swift` | 생명주기: stopped → connecting → connected → waiting |
| `TigerLauncher.swift` | `Process`로 `/Applications/TigerVNC.app` 시작/종료 |
| `NetworkMonitor.swift` | `NWPathMonitor` 경로 가용성만 감시 |
| `Configuration.swift` | 멀티 서버 JSON 설정 (host + port) |
| `PreferencesView.swift` | 서버 목록, 재시도 간격, 백오프 |
| `AppLogger.swift` | `os.Logger` 카테고리 |

### 상태 머신

```
STOPPED ──Connect──► CONNECTING ──성공──► CONNECTED
                          │                      │
                          │ 실패 / 즉시 종료      │ 경로 끊김 / 비정상 종료
                          ▼                      ▼
                       WAITING ◄─────────────────┘
                          │
              경로 복구 + 백오프 타이머
                          │
                          ▼
                     CONNECTING → CONNECTED

사용자 Disconnect / Quit → STOPPED (재연결 없음)
```

절전/깨우기는 `NSWorkspace` 알림을 사용합니다. 깨어난 뒤에는 동일한 Waiting/백오프 경로로 Viewer를 다시 띄웁니다.

## 설계 메모

- VNC 클라이언트가 아님 — 공식 Viewer만 감시합니다.
- Sandbox는 **끔** 상태입니다 (TigerVNC 실행 및 password 파일 읽기 위해).
- 재연결 타이머를 제외하면 이벤트 드리븐이며, 유휴 시 CPU는 거의 0에 가깝습니다.
- 멀티 서버 설정은 준비되어 있고, 한 번에 하나의 활성 서버만 사용합니다.

## 로그

Console.app에서 subsystem `com.tigervnc.TigerReconnect`로 필터하세요 (카테고리: App, Supervisor, Launcher, Network, Config).
