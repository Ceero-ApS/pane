# Pane by Ceero

<p align="center"><img src="brand/pane-wordmark.png" alt="Pane — your iPhone, on your Mac" width="560"></p>

**Pane** puts your iPhone on your Mac in a native window and lets Claude drive it: a live mirror with touch, keyboard, wake/unlock and Wi-Fi, plus an MCP server (`iphone-mcp`). The project folder is still `ceero-iphone-bridge`.

Brand assets (icon SVG, 1024 px PNG, `.icns`, wordmark, menu-bar template glyph) are in `brand/`. Pane also adds a menu-bar item (Show, Wake & Unlock, Lock, Home, Screenshot, Quit).


MCP server that lets Claude see and drive a real iPhone (USB or Wi-Fi, iOS 27) through Apple's CoreDevice services,
via pymobiledevice3. No app on the phone, no root (userspace tunnel), no WebDriverAgent.

## Prerequisites
- Apple-silicon Mac with Xcode 27.3+, `uv`
- iPhone: Developer Mode on, unlocked, trusted. An iPhone on the cable is used first, else Wi-Fi (see *Wi-Fi mirroring* for pairing); an iPad is never used
- Once: mount the developer disk image (needs the cable):
  `uvx --from "pymobiledevice3>=11.81" pymobiledevice3 mounter auto-mount --replace`

## Run / register with Claude Code
Needs to run outside any sandbox (talks to the usbmuxd socket).
```
claude mcp add iphone -- uv run --python 3.12 --directory /path/to/pane iphone-mcp
```
Env: `IPHONE_MCP_UDID` pick a device; `IPHONE_MCP_READONLY=1` screenshots only; `IPHONE_MCP_SHOT_WIDTH` (default 660).

## Tools
`screenshot`, `tap(x,y,hold_seconds)`, `swipe(x1,y1,x2,y2,duration_seconds)`, `press_button(home|lock|volume-up|volume-down|mute|siri)`,
`type_text(text)`, `launch_app(bundle_id)`, `list_apps()`.
Coordinates are pixels of the last screenshot image (portrait).

## Measured (iPhone 17 Pro Max, iOS 27.2, USB, held session)
screenshot ~450 ms warm (790 ms cold incl. tunnel) | tap/home/launch ~50 ms | swipe ~320 ms | type 4 chars ~2.4 s.

## Known gaps
Portrait only (HID coordinates are in the panel's native orientation; landscape untested). Typing = printable ASCII.
Mcp pinned <2 (FastMCP API). Anything the phone shows is visible to the model: use a test device/account.
Tests: `tests/smoke.py` (engine, latency), `tests/mcp_e2e.py` (stdio protocol + Spotlight typing).

## Live mirror window (Phase 2)

```bash
mirror-app/build.sh                      # builds mirror-app/build/Pane.app (ad-hoc signed)
open "mirror-app/build/Pane.app"
```

- The app starts `iphone-mirror` (a pymobiledevice3 `ScreenStreamServer` on loopback, with edge-gesture touch support in `src/iphone_mcp/mirror.py`) and shows its viewer in a borderless, transparent window skinned as an iPhone with floating toolbars (`mirror-app/Resources/skin.{css,js}`).
- Startup: transparent window, then a "Starting mirror…" card, then the phone fades in once the first frame is drawn and scaled. The skin only loads on the live viewer, never on the status card.
- Stream frames are encoder-aligned (1328×2896 for a 1320×2868 display) and carry ~25 black rows at the bottom; `skin.js` measures and crops them, and corrects tap y to match.
- Phone geometry (skin.js `G`): body 471 x 987 pt (78.0 x 163.4 mm), screen 440 x 956 pt inset 15.5, 3.5 pt metal rail + 12 pt black glass, outlines drawn as continuous-curvature (squircle) paths, screen corner radius 62. Resize from any edge or corner; aspect stays locked (⌘0 actual size, ⌘-/⌘= step).
- Stream padding: the encoder aligns frames to 16 px, so a 1320x2868 display arrives as 1328x2896 with black right columns and bottom rows, squeezed into the viewer canvas. The skin stretches the canvas by coded/display per axis (exact, no sampling) and maps taps back.
- Toolbar: back/forward (edge swipes), home, notifications, control centre, Siri, Spotlight, wake & unlock (⌘U), lock (⌘L), screenshot (⇧⌘S), record, keep on top, rotate.
- Running from an external drive triggers a one-time macOS "removable volume" prompt; click Allow.
- Not yet verified: wake/unlock on a locked phone, Wi-Fi-only mirroring (`lockdown wifi-connections on` is already set), landscape, running mirror and MCP server together.

## Wi-Fi mirroring

`iphone-mirror` (and Pane) pick the transport themselves: USB when an iPhone is on the cable, otherwise Wi-Fi
through a RemotePairing tunnel found over bonjour. An iPad on USB is ignored. To never mirror over the cable, tick
**Phone ▸ Connect over Wi-Fi Only** (also in the menu-bar menu), or use `--transport usb|wifi` /
`IPHONE_MIRROR_TRANSPORT`. The log line `tunnel up over usb|wifi` says which one is in use.

Pairing: plug the iPhone in once, unlocked, with Pane open. Pane makes or renews the Wi-Fi pairing by itself
(no Trust dialog, `~/.pymobiledevice3/remote_<UDID>.plist`), also in Wi-Fi Only mode. The record stores this Mac's
identity (`host_identifier`): pymobiledevice3 otherwise derives it from the hostname, which macOS changes with the
network, and the phone then rejects the pairing. Mac and phone must be on the same Wi-Fi network.

Wake & Unlock swipes up twice: the stream shows no frame when the display turns off, so a sleeping phone looks lit
and the first swipe only wakes it.

## Picture pulsing (motion IDR)

`iphone-mirror` starts the stream with `motion_idr=False`. With it on, the server forces a keyframe about once a second whenever it thinks the screen is moving, and an animated Clock icon counts as motion. Each keyframe re-encodes the whole picture and shows as a once-a-second pulse in text edges and photos. Measured on the raw stream (changed frames out of ~36 in the text region): 26 with it on, 2 with it off. Pass `--motion-idr` (or `IPHONE_MIRROR_MOTION_IDR=1`) to bring it back; it recovers faster from the encoder's resolution collapse during fast scrolling, at the cost of the pulse.

## Touch indicator

Over the phone screen the Mac cursor is hidden and replaced by a translucent fingertip dot. It shrinks and brightens while the mouse button is down, and a fading trail follows the drag, so it is clear when the phone is being touched. It lives in `mirror-app/Resources/skin.js` / `skin.css` (`#mb-touch`, `#mb-trail`), listens passively on the window, and never sends or blocks input itself.

## Startup, logs and permissions

- **Startup:** about 5 s warm, 8 s on the first launch after a reboot (a cold T9 disk cache). Pane shows a phone-shaped splash
  that says what it is doing ("Looking for your iPhone", "Connecting over Wi-Fi", "iPhone not found"), then fades into the live phone.
- **Local Network:** Wi-Fi discovery needs macOS Local Network access for Pane. Pane detects a missing grant in milliseconds (one mDNS
  probe), shows "Allow Pane on your network" with an *Open Privacy Settings* button, and keeps retrying until it works.
  Before this check it waited out an 8 s bonjour timeout and a 3 s retry on every launch.
- **Stable signing matters:** `mirror-app/build.sh` signs with your `Apple Development` identity when the keychain has one. An ad hoc
  signature changes on every build, so macOS forgets Pane's Local Network and removable-volume (T9) grants each time.
- **Log:** `~/Library/Logs/Pane/pane.log` (timestamped, rotates at 500 KB) has every launch phase and the server's output. Attach it to bug reports.
- **One instance:** launching Pane again brings the running window forward. If Pane is force-quit, the mirror server notices within
  2 s and exits (it is given Pane's pid in `PANE_PARENT_PID`).
- **Server states** (`MIRROR_STATE=` lines on stdout): `looking`, `connecting usb|wifi`, `local-network-blocked`, `no-device`, `streaming`.
- **Tests (no iPhone needed):** `PYTHONPATH=src .venv/bin/python -m unittest tests.test_mirror_state -v`

## Distribution (not done)

Pane runs from this checkout: it launches `uv run … iphone-mirror` in the project folder (`ProjectRoot` in its Info.plist), so it needs
`uv` and the repo on the machine. To hand it to someone else you would still need to bundle a Python runtime and the venv inside the app,
sign with `Developer ID Application` (`SIGN_IDENTITY=… DIST=1 ./build.sh` turns on the hardened runtime), notarize with `notarytool`,
and ship a DMG. None of that has been done or tested.


## Features (Pane 0.2)

- **Input:** click/drag = touch; the mouse wheel and trackpad scroll the phone (natural direction, inertia kept); Mac shortcuts forward as Cmd+key.
- **Phone menu:** Home, App Switcher, Spotlight, Notifications, Control Center, Siri, Back/Forward, Volume, Mute, Wake & Unlock, Lock. Menu shortcuts: Cmd+1..6, Cmd+[ and ], Opt+Cmd+Up/Down/M, Cmd+U, Cmd+L.
- **Apps (Cmd+K):** search every installed app, Enter launches, the star pins it (pins come first and appear in the menu-bar item's *Open App* submenu). Backed by a loopback API with a per-session token; see `PaneApi` in `mirror.py`.
- **Type Text (Opt+Cmd+T):** a native Mac text box (accents, emoji, input methods). Send pastes into the phone via its clipboard, so it replaces the phone's clipboard.
- **Capture:** screenshot to Desktop (Shift+Cmd+S) or clipboard (Shift+Cmd+C); MP4 recording (Shift+Cmd+R) saved to `~/Movies/Pane` and revealed in Finder.
- **Pause Mirroring (⌘P):** toolbar, Phone menu or menu-bar item. Stops the server so the phone's camera and microphone are free; Resume reconnects.
- **Window:** Keep on Top, Pause When Not Visible (stops the server while minimized or covered, restarts when visible), Hide Preview, customizable bottom bar (View > Customize Bottom Bar).
- **Reconnect:** the server restarts itself (2 s, 4 s, 8 s) after a crash and after the Mac wakes from sleep.
- **Not possible:** a bandwidth or recording-quality setting. The phone's encoder has no such knob in the screen-stream service.

## Letting Claude use Pane

The `iphone` MCP server carries instructions telling Claude when to prefer the real phone, and the user skill `~/.claude/skills/test-on-iphone` describes the live-test workflow. Register once: `claude mcp add --scope user iphone -- uv run --directory <repo> iphone-mcp`.

## Touch ID unlock

Phone → **Set iPhone Passcode for Touch ID…** saves your passcode once (typed into a native secure field) in
the Mac login keychain. After that, **Wake & Unlock** (⌘U, the lock button or the menu-bar item) wakes the
phone, asks for Touch ID (or Apple Watch / Mac password) and types the passcode on the phone's key pad.
**Forget Saved Passcode** removes it.

- The passcode never touches the web page, the logs or the MCP server; Pane types it as keyboard presses.
- macOS only lets a biometric keychain ACL work for apps with a provisioning profile, so Pane enforces Touch ID
  itself, on top of the keychain's per-app access control. Re-signing with another identity makes macOS ask once
  for your Mac password to let Pane read the item again.
- If the phone is already unlocked, Wake & Unlock swipes home and the digits land on the home screen: use it on a
  locked phone. Digits and letters only (alphanumeric codes are submitted with Return).
- Claude never gets the passcode: the `iphone` MCP tools can't read it, and the skill still says to ask you to unlock.

## License
GPL-3.0-or-later, because it builds on pymobiledevice3 (GPL). See `LICENSE` and `NOTICE.md`.
