# TigerReconnect

Menu bar supervisor for [TigerVNC](https://tigervnc.org/) on macOS. It launches TigerVNC as an external process and reconnects automatically when the network returns — without modifying TigerVNC itself.

**Requires:** macOS 14+, Apple Silicon (Intel should work), TigerVNC installed at `/Applications/TigerVNC.app`.

## Build & run

1. Open `TigerReconnect.xcodeproj` in Xcode 15+.
2. Select the **TigerReconnect** scheme and your Mac as the run destination.
3. Set your **Signing Team** under the target’s Signing & Capabilities if needed.
4. Build and run (⌘R).

The app is a menu-bar agent (`LSUIElement`): no Dock icon. A Preferences window also opens on launch so setup is visible.

```bash
# Optional CLI build (requires full Xcode, not just Command Line Tools)
xcodebuild -scheme TigerReconnect -configuration Debug build
```

## First-time setup

1. Open **Preferences…** (or use the window shown on launch).
2. Set **host**, **port** (absolute TCP port, e.g. `6101`), and **password file** (e.g. `~/.vnc/passwd`).
3. Choose **Connect** from the menu bar (or **Reconnect Now** after a session).

Config is stored at:

`~/Library/Application Support/TigerReconnect/config.json`

Example:

```json
{
  "servers": [
    {
      "name": "saturn",
      "host": "saturn",
      "port": 6101,
      "passwordFile": "~/.vnc/passwd"
    }
  ],
  "retryInterval": 15,
  "useBackoff": true,
  "maxRetryInterval": 60,
  "activeServerIndex": 0
}
```

## Menu bar status

| Icon | State |
|------|--------|
| 🟢 | Connected |
| 🟡 | Connecting / Waiting to reconnect |
| 🔴 | Stopped (no auto-reconnect) |

## Reconnect behavior

When the network drops, TigerVNC often shows an error alert and keeps running until the user dismisses it. TigerReconnect:

1. Detects path loss via `NWPathMonitor`
2. Terminates the stuck viewer
3. Waits, then relaunches TigerVNC once the path is up again

**Important:** the app does **not** open TCP connections to the VNC port for health checks. Bare connect-and-drop probes look like failed handshakes and can trigger the server’s *“Too many security failures”* lockout.

### How often it retries

| Situation | Interval |
|-----------|----------|
| First retry after network loss | **15s** (Preferences → Retry interval, default) |
| Still down / failed again | Doubles: **15 → 30 → 60s** (max) |
| Viewer exits within ~8s (auth / lockout) | Cool-down starting at **20s+**, then backoff |

While waiting, there is **no** VNC-port polling — only a timer plus path-change events. Preferences can change the base and max intervals.

### Stop vs auto-reconnect

| Action | Result |
|--------|--------|
| Menu **Disconnect** / **Quit TigerReconnect** | Stopped — never relaunch |
| Network path lost / sleep-wake recovery | Waiting → auto-reconnect |
| TigerVNC closed by user while path is healthy | Treated as intentional stop |

## Architecture

```
MenuBarExtra + Preferences (App.swift)
        │
        ▼
  VNCSupervisor          ← state machine + retry/backoff
     │         │
     ▼         ▼
TigerLauncher  NetworkMonitor
     │              │
  Process()    NWPathMonitor only (no VNC TCP probes)
     │
TigerVNC.app ──TCP──► VNC server (host:port)
```

| Module | Role |
|--------|------|
| `App.swift` | `MenuBarExtra` UI, preferences window |
| `VNCSupervisor.swift` | Lifecycle: stopped → connecting → connected → waiting |
| `TigerLauncher.swift` | Starts/stops `/Applications/TigerVNC.app` via `Process` |
| `NetworkMonitor.swift` | `NWPathMonitor` path availability only |
| `Configuration.swift` | Multi-server JSON config (host + port) |
| `PreferencesView.swift` | Server list, retry interval, backoff |
| `AppLogger.swift` | `os.Logger` categories |

### State machine

```
STOPPED ──Connect──► CONNECTING ──success──► CONNECTED
                          │                      │
                          │ fail / quick exit    │ path lost / unexpected exit
                          ▼                      ▼
                       WAITING ◄─────────────────┘
                          │
              path up + backoff timer fires
                          │
                          ▼
                     CONNECTING → CONNECTED

User Disconnect / Quit → STOPPED (no reconnect)
```

Sleep/wake uses `NSWorkspace` notifications. After wake, the viewer is restarted through the same waiting/backoff path.

## Design notes

- Not a VNC client — only supervises the official viewer.
- Sandbox is **off** so the app can launch TigerVNC and read the password file.
- Event-driven except the reconnect timer; idle CPU should stay near zero.
- Multi-server config is ready; one active server is used at a time.
- Legacy `display` values in old configs are migrated to `port = 5900 + display`.

## Logging

Use Console.app and filter by subsystem `com.tigervnc.TigerReconnect` (categories: App, Supervisor, Launcher, Network, Config).

## Share with colleagues (test build)

A Release `.app` can be packaged into `dist/`:

```bash
xcodebuild -scheme TigerReconnect -configuration Release \
  -derivedDataPath ./build/DerivedData \
  -destination 'platform=macOS,arch=arm64' ONLY_ACTIVE_ARCH=YES build

mkdir -p dist
ditto ./build/DerivedData/Build/Products/Release/TigerReconnect.app ./dist/TigerReconnect.app
ditto -c -k --keepParent ./dist/TigerReconnect.app ./dist/TigerReconnect.zip
```

Send `dist/TigerReconnect.zip`. On the other Mac: unzip, then **right-click → Open** the first time (ad-hoc signed). They also need TigerVNC in `/Applications` and a password file.

For smoother installs later: sign with a **Developer ID** certificate and notarize. See `dist/README-TEST.md`.
