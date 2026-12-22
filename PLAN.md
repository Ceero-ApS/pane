# iPhone mirror for Mac (EU-friendly) + MCP for Claude real-device testing

Date: 2026-12-22. Status: research done, nothing built, nothing tested on hardware.
Confidence tags: [V] seen in a source this session, [I] inference, [?] unknown, must be spiked.

## 1. What Mirro (mirroformac.com) tells us
- Apple-silicon Mac, macOS 14.4+, iPhone on iOS 27. USB first, then Wi-Fi on same LAN. [V vendor pages]
- Needs iPhone **Developer Mode**. No companion iOS app, no Xcode, no paid dev account, no jailbreak. Installs "connection components" and "Apple's iPhone support software". [V]
- Features: tap/swipe/scroll, Mac keyboard typing, Home/Control Center/lock, clipboard sync, screenshot, MP4 record with audio, **MCP server** for Claude/Codex. €9.99 lifetime. [V]
- Mechanism is NOT disclosed. [I] The facts (Developer Mode, component download, no phone app) fit the CoreDevice route in 2.2, not WebDriverAgent (needs signing + phone app) and not Bluetooth HID.

## 2. Technical building blocks
### 2.1 Capture (3 candidates)
| Backend | Transport | Needs | Pros | Cons |
|---|---|---|---|---|
| A. CoreMediaIO/AVFoundation (the QuickTime path) | USB only | Trust prompt. Developer Mode not needed [?] | Mature, low latency H.264 + audio, native AVCaptureSession | USB only. Set `kCMIOHardwarePropertyAllowScreenCaptureDevices` ('yes ', global, master) = 1 on `kCMIOObjectSystemObject`, then AVCaptureDevice shows the phone [V gist, 2020, may be stale]. Black screen on DRM apps |
| B. iOS 27 CoreDevice screen-capture service | USB or Wi-Fi via RemoteXPC tunnel | Developer Mode, mounted DDI (Xcode 27.3 = DDI 27C47) | Wireless, HEVC, same channel as HID | Very new. pymobiledevice3 added `developer core-device screen-capture record` in 11.79.0 (20 Dec 2026), verified iOS 27.2 [V]. Phone stays awake while streaming |
| C. DVT screenshots (iOS 17-26) | Tunnel | Developer Mode | Simple | 1-5 fps, not real mirroring |

Plan: implement B as primary (wireless + control in one stack), A as USB low-latency/audio option, C as fallback for older iOS.

### 2.2 Control (touch, keys, buttons)
- CoreDevice HID ("Indigo") service over the RemoteXPC tunnel. pymobiledevice3 exposes `developer core-device universal-hid-service tap|drag|swipe|move`, coordinates normalised UInt16 0..65535, plus newer `hid tap/drag` [V issue #519 + release notes].
- Known gotcha: on some configs HID is ignored unless a media stream is active [V]. Another reason to pair control with backend B.
- Rejected for control: WebDriverAgent (needs signing, 7-day expiry on free account, phone app), Bluetooth HID (Mac cannot act as a pointing device cleanly), AssistiveTouch hardware dongles (extra hardware).
- Optional later: accessibility tree for the agent via WDA/XCUITest. Screenshot + coordinates is enough for Claude vision to start.

### 2.3 Plumbing
usbmuxd (built into macOS) -> lockdown pairing -> RemoteXPC tunnel (iOS 17+, needs elevated privileges on Mac [?]) -> services. DDI auto-mount: pymobiledevice3 `mounter auto-mount`.
Reference implementations to read first: pymobiledevice3 (doronz88, `serve-web`, `screen-capture`), rchatterjee/phone-view (browser viewer on top of it, iOS 27 path not hardware-tested by author).

## 3. Architecture
```
iPhone (Dev Mode) <-USB/Wi-Fi-> [tunnel daemon, root helper]
                                   |
                         Device engine (Python sidecar first, Swift later)
                          - session/pairing/DDI
                          - video: HEVC/H.264 frames
                          - input: HID tap/drag/key/buttons
                                   |  local unix socket / 127.0.0.1 WS (token auth)
                 +-----------------+------------------+
          SwiftUI/AppKit Mac app                MCP server (stdio)
          VideoToolbox decode -> Metal layer    tools: screenshot, tap, swipe, type,
          mouse/trackpad/keyboard -> input      home, open_app, wait, record
```
Decisions (reversible, my picks): native Swift UI (decode with VideoToolbox/AVSampleBufferDisplayLayer for latency; browser viewer like PhoneView adds a hop). Python sidecar for the engine in v0-v1 because pymobiledevice3 already implements the hard protocols; port to Swift only if packaging or latency demands. Personal use only, so private-API and unsigned-helper risk is acceptable; not App Store.

## 4. Phases
**Phase 0 - feasibility spike (1-2 days). Gate for everything else.**
1. Mac: confirm Xcode 27.3, `xcrun devicectl list devices` sees the phone (it failed inside Claude's sandbox: CoreDeviceService unreachable, so run spikes in your own terminal).
2. iPhone: iOS 27, enable Developer Mode, trust Mac.
3. `pipx install pymobiledevice3` (>=11.79), start tunnel, `mounter auto-mount`.
4. Prove each leg separately: screenshot, `screen-capture record` (measure fps/latency), HID tap/swipe/home, typing. Also test backend A via a 30-line Swift AVCaptureSession.
5. Test: HID without active stream; coexist with Xcode open; Wi-Fi tunnel; screen locked; DRM black screen. Write results to PROJECT.md#Decisions.
Exit criteria: live video >=30 fps, tap lands in correct place, over Wi-Fi.

**Phase 1 - MCP first (2-3 days).** Your actual goal is Claude testing, so ship this before the pretty UI: sidecar + MCP server (`screenshot`, `tap x y`, `swipe`, `type_text`, `press_button`, `open_app`, `describe_screen` via screenshot). Normalised coordinates with the screenshot size returned so Claude maps pixels. Wire into Claude Code and run a real flow on your app.

**Phase 2 - Mac app (1-2 weeks).** Window with live video, correct aspect/rotation, click=tap, drag=swipe, scroll wheel, keyboard composer, Home/lock/volume buttons, menu-bar device picker, reconnect handling, screenshot and record to MP4, PiP.

**Phase 3 - polish.** Wi-Fi pairing UX, helper install (SMAppService privileged helper for tunnel), clipboard sync, audio (backend A), launch-app search, optional accessibility tree, event log for agent runs.

**Phase 4 - harden.** Version-pin pymobiledevice3 (CoreDevice APIs shift between releases per PhoneView), a smoke-test script per iOS point release, secrets/privacy review.

## 5. Risks
- iOS 27 stream/HID paths are weeks old and barely hardware-tested by others. [V] Spike decides feasibility.
- Apple can change CoreDevice per release; pin versions, keep backend A/C fallbacks.
- Tunnel needs elevated privileges on the Mac; keep the helper minimal, bind only to 127.0.0.1/unix socket, token-auth the MCP/WS endpoints. An unauthenticated local control port = anyone on the Mac can drive your phone.
- Screenshots to an AI client expose whatever is on the phone (messages, banking). Add a "pause agent" hotkey and a visible indicator when MCP is controlling.
- Coexistence with Xcode/Device Hub and Apple's own services unverified.

## 6. Cheaper alternative worth knowing
If the goal is only "Claude tests on a real device": buy Mirro (EUR 9.99, 14-day refund) and use its MCP. Build your own if you want control, no vendor dependency, or a different feature set. Mirro's claims here are the vendor's own, not verified.

## Sources
- https://mirroformac.com/ (and /faq, /features, /pricing, /iphone-mirroring-eu)
- https://github.com/doronz88/pymobiledevice3 and /releases (v11.77-11.81)
- https://github.com/rchatterjee/phone-view
- https://github.com/getsentry/MobileBuildMCP/issues/519
- https://gist.github.com/rgov/737a8388747d44f81e5792d89188859f (CoreMediaIO enable snippet)
- https://appium.github.io/appium-xcuitest-driver/10.28/guides/mjpeg (WDA MJPEG), Appium real-device docs (free-account limits)

## Spike log (Phase 0)
- 2026-12-22: Mac Xcode 27.3, macOS 27.3 arm64. pymobiledevice3 11.81.0 in venv at /private/tmp/claude-501/s/569710334742/scratchpad/spike/venv (python 3.9).
- Target phone: iPhone 17 Pro Max, iOS 27.2, Developer Mode Enabled, paired, currently reachable over local network only (devicectl).
- devicectl needs the sandbox off (CoreDeviceService XPC). pymobiledevice3 `usbmux list` = [] (phone not on USB), so lockdown/tunnel path not reachable yet.
- devicectl reports "developer disk image could not be mounted" on 27.2 (Xcode 27.3 ships DDI 27C47). Needs `mounter auto-mount --replace` over USB.
- BLOCKED on: phone plugged in by USB + unlocked, and a root tunnel (`sudo ... remote tunnel`), which needs the user's password in a terminal.

### Spike result (USB, iPhone 17 Pro Max, iOS 27.2, pymobiledevice3 11.81.0) - PASS on all legs
- `mounter auto-mount --replace` mounted the DDI. **No sudo needed**: pymobiledevice3 falls back to a no-root userspace tunnel (this removes the privileged-helper risk from section 5).
- Screenshot: `developer core-device screen-capture screenshot` and `developer dvt screenshot` both work, 1320x2868 PNG.
- Stream: `developer core-device screen-capture record --duration 5` -> HEVC 1320x2868, 208 packets in 4.86 s (~43 fps average, variable rate: frames only on change).
- Input: `developer core-device hid button home` and `hid drag 0.85 0.5 0.15 0.5` both worked, verified by screenshots (home screen -> App Library). `hid tap/drag` need no media stream; coordinates are 0..1 in the panel's native orientation.
- Gap: every CLI call costs ~3.5-4.5 s (process + tunnel setup). A persistent engine must hold one tunnel/session open. Real latency of a held session is NOT measured yet.
- Not yet tested: Wi-Fi only, `hid tap` accuracy on a target, keyboard typing, held live-stream latency, coexistence with Xcode, rotation, locked screen.

### Phase 1 result (MCP server) - PASS
Built this project (`ceero-iphone-bridge`, package `iphone_mcp`) (engine.py = held tunnel + services with reconnect-once; server.py = FastMCP stdio, 7 tools). Held-session latency: screenshot ~450 ms, tap/home/launch ~50 ms, swipe ~320 ms, type ~0.6 s/char incl. startup. Verified over real MCP stdio: list_tools, home, swipe-down (Spotlight), type_text "Calc" -> Calculator top hit, launch_app Settings, list_apps (169 apps).
Fix found: `mcp` 2.x renamed FastMCP -> pinned `mcp<2`. Not yet done: register in Claude Code, landscape, Wi-Fi-only, live video window (Phase 2).

## Phase 2 log (2026-12-22)
Native skinned window built and running at ~43 fps. Fixed: bottom black band (encoder padding), unscaled startup (skin leaking onto status page; window now fades in on a ready signal). Open: Wi-Fi tunnel in mirror.py, unlock test, App Switcher check inside an app.

## Phase 2b log (2026-12-22)
- Wake bug: stale lit frame hides a sleeping display; Wake & Unlock now swipes twice. Verified: one press from asleep reaches the passcode pad.
- Wi-Fi: mirror.py picks USB or RemotePairing (`UserspaceRsdTunnel(remotepairing=True)`); pair record made with `lockdown remotepairing --pair`. Verified with usbmux showing only Network: tunnel up, frames, input.

### Flicker fix (2026-12-22)
Cause: server-side motion IDR (keyframe ~1x/s while the byte rate says "moving"; the Clock icon's second hand keeps it on). Fix: `motion_idr` off by default in `mirror.py`, `--motion-idr` to re-enable. Raw stream: 26/36 → 2/36 changed frames in a text region; in-app burst of 40 captures: 25/40 → 0/39 changed pairs. Untested: fast-scroll resolution collapse without the mid-motion keyframe (the viewer's stretch compensation and the settle keyframe still cover it).
