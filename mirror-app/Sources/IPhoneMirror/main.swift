import AppKit
import WebKit

// Native shell for the iPhone mirror: a transparent, borderless window hosting the viewer page, which
// the injected skin turns into "toolbar / iPhone / toolbar". Launches `iphone-mirror` (Python) and
// waits for its MIRROR_URL line. The server dies with the app.

let designW: CGFloat = 491, designH: CGFloat = 1127   // keep in sync with skin.js

final class MirrorWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Timestamped log at ~/Library/Logs/Pane/pane.log (the first thing to attach to a bug report).
enum PLog {
    static let t0 = Date()
    static let stamp = ISO8601DateFormatter()   // building one per line costs more than the write
    static let url: URL = {
        let d = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Pane")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let u = d.appendingPathComponent("pane.log")
        if let sz = (try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? Int, sz > 512_000 {
            try? FileManager.default.removeItem(at: d.appendingPathComponent("pane.1.log"))
            try? FileManager.default.moveItem(at: u, to: d.appendingPathComponent("pane.1.log"))
        }
        return u
    }()
    static func log(_ s: String) {
        let line = String(format: "[%@ +%.2fs] %@\n", stamp.string(from: Date()), Date().timeIntervalSince(t0), s)
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
        else { try? Data(line.utf8).write(to: url) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate, WKScriptMessageHandler {
    var window: NSWindow!
    var web: WKWebView!
    var server: Process?
    var logTail = [String]()
    var stdoutBuf = Data()
    var locked = false
    /// Tell the page whether the phone is locked and whether a passcode is saved, so it can offer Touch ID unlock.
    func pushLock() { web.evaluateJavaScript("window.__lock && window.__lock(\(locked), \(Passcode.isSaved))", completionHandler: nil) }
    var url: URL?
    var ready = false
    var quitting = false
    var statusItem: NSStatusItem!
    var splashLoaded = false
    var pendingSplash: String?
    var apiURL: URL?, apiToken: String?
    var onTop = UserDefaults.standard.bool(forKey: "pane.onTop")
    var pauseOnMinimize = UserDefaults.standard.object(forKey: "pane.pause") as? Bool ?? true
    var recording = false, paused = false, crashRestarts = 0
    var missing = false         // "iPhone not found" is up: keep it still while discovery retries behind it
    var onTopItem: NSMenuItem?, pauseItem: NSMenuItem?
    var hiddenPause: DispatchWorkItem?
    var pendingJS: String?      // menu action asked for while paused: run it once the viewer is back
    var userPaused = false      // Pause Mirroring: no server at all, so the phone's camera and microphone are free
    var mirrorItem: NSMenuItem?
    var wifiOnly = UserDefaults.standard.bool(forKey: "pane.wifiOnly")   // never mirror over the cable
    var wifiItem: NSMenuItem?
    var mirrorTitle: String { userPaused ? "Resume Mirroring" : "Pause Mirroring" }
    let defaults = UserDefaults.standard

    func applicationDidFinishLaunching(_ n: Notification) {
        PLog.log("launch")
        if let id = Bundle.main.bundleIdentifier,
           let other = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { $0 != NSRunningApplication.current }) {
            PLog.log("already running (pid \(other.processIdentifier)), handing over"); other.activate(); NSApp.terminate(nil); return
        }
        buildMenu()
        buildStatusItem()
        let cfg = WKWebViewConfiguration()
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.userContentController.add(self, name: "win")
        installSkin(cfg.userContentController)
        web = WKWebView(frame: .zero, configuration: cfg)
        web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")

        let size = fitSize()
        window = MirrorWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Pane"
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false          // the page draws its own shadows
        window.contentView = web
        window.contentAspectRatio = NSSize(width: designW, height: designH)
        window.contentMinSize = NSSize(width: designW * 0.4, height: designH * 0.4)
        window.delegate = self
        window.center()
        if onTop { window.level = .floating }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            // The tunnel does not survive sleep: start clean instead of waiting on a dead stream.
            guard let self = self, self.ready, !self.quitting, !self.userPaused else { return }
            PLog.log("system woke, restarting the mirror")
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if !self.userPaused { self.restartServer() } }
        }
        window.alphaValue = 0   // revealed once the page reports a drawn, scaled frame (or on an error page)
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.reveal() }
        NSApp.activate(ignoringOtherApps: true)

        showSplash("Starting Pane", "")
        startServer()
    }

    // MARK: sizing
    /// Real size is 1 design point per screen point (the phone is its true 440 pt wide); open smaller if that would not fit.
    func fitSize() -> NSSize {
        let vis = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
        let s = min(1, vis.height * 0.94 / designH, vis.width * 0.9 / designW)
        return NSSize(width: designW * s, height: designH * s)
    }
    func setContentWidth(_ w: CGFloat) {
        let w = max(designW * 0.4, w), h = w * designH / designW
        var f = window.frame
        let top = f.maxY
        f.size = NSSize(width: w, height: h); f.origin.y = top - h
        window.setFrame(f, display: true, animate: false)
    }
    @objc func sizeSmaller() { setContentWidth(window.frame.width * 0.85) }
    @objc func sizeLarger() { setContentWidth(window.frame.width * 1.18) }
    @objc func sizeActual() { setContentWidth(designW) }
    @objc func sizeFit() { setContentWidth(fitSize().width) }

    // MARK: messages from the page
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let d = m.body as? [String: Any], let cmd = d["cmd"] as? String else { return }
        // Only our own pages may drive the shell: the loopback viewer, or the built-in splash (no host).
        guard m.frameInfo.isMainFrame, Self.isOwnPage(m.frameInfo.request.url) else { PLog.log("blocked message from \(m.frameInfo.request.url?.host ?? "?")"); return }
        switch cmd {
        case "ready": PLog.log("page ready, reveal"); crashRestarts = 0; reveal(); pushLock()
            if let code = pendingJS { pendingJS = nil; js(code) }
            if let t = pendingUnlockUntil { pendingUnlockUntil = nil
                if t > Date() { DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.wakeUnlock() } } }
        case "splashAction":
            switch d["id"] as? String {
            case "unpause": resume()
            case "settings": NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_LocalNetwork")!)
            case "retry", "resume": restartServer()
            default: break
            }
        case "unlock": wakeUnlock()
        case "pauseMirror": pauseMirroring()
        case "setpass": setPasscode()
        case "close": NSApp.terminate(nil)
        case "minimize": window.miniaturize(nil)
        case "pin": setOnTop(d["on"] as? Bool ?? false)
        case "pref": if let k = d["key"] as? String { defaults.set(d["value"], forKey: "pane." + k); if k == "pins" { buildStatusMenu() } }
        case "recState": recording = d["on"] as? Bool ?? false
        case "stopRecording": stopRecording()
        case "apps": fetchApps()
        case "launch": if let b = d["bundle_id"] as? String { launchApp(b) }
        case "size": (d["to"] as? String) == "actual" ? sizeActual() : sizeFit()
        case "drag": if let e = NSApp.currentEvent { window.performDrag(with: e) }
        case "resize": trackResize(edge: d["edge"] as? String ?? "se")
        case "shot": saveShot(d["data"] as? String, copy: d["copy"] as? Bool ?? false)
        default: break
        }
    }

    /// Aspect-locked resize from any edge or corner; the opposite side stays put.
    func trackResize(edge: String) {
        let f0 = window.frame, m0 = NSEvent.mouseLocation, aspect = designH / designW
        let maxW = (NSScreen.main?.frame.height ?? 1600) * 1.2 / aspect
        while let ev = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture,
                                       inMode: .eventTracking, dequeue: true) {
            if ev.type == .leftMouseUp { break }
            let m = NSEvent.mouseLocation, dx = m.x - m0.x, dy = m.y - m0.y
            var w = f0.width
            if edge.contains("e") { w = f0.width + dx }
            else if edge.contains("w") { w = f0.width - dx }
            else if edge == "n" { w = (f0.height + dy) / aspect }
            else if edge == "s" { w = (f0.height - dy) / aspect }
            if edge.count == 2 {            // corner: follow whichever axis moved further
                let wx = edge.contains("e") ? f0.width + dx : f0.width - dx
                let wy = (edge.contains("n") ? f0.height + dy : f0.height - dy) / aspect
                w = abs(wx - f0.width) >= abs(wy - f0.width) ? wx : wy
            }
            w = min(maxW, max(designW * 0.4, w))
            let h = w * aspect
            var f = NSRect(x: f0.minX, y: f0.maxY - h, width: w, height: h)      // anchor top-left
            if edge.contains("w") { f.origin.x = f0.maxX - w }                    // anchor right
            if edge.contains("n") || edge == "n" { f.origin.y = f0.minY }         // anchor bottom
            if edge == "n" || edge == "s" { f.origin.x = f0.midX - w / 2 }        // pure vertical: centred
            window.setFrame(f, display: true, animate: false)
        }
    }

    func saveShot(_ b64: String?, copy: Bool = false) {
        guard let b64 = b64, let data = Data(base64Encoded: b64) else { return }
        if copy, let img = NSImage(data: data) {
            NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([img]); NSSound(named: "Grab")?.play(); return
        }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let url = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("iPhone Screenshot \(f.string(from: Date())).png")
        try? data.write(to: url)
        NSSound(named: "Grab")?.play()
    }

    // MARK: window options, recording, apps
    func setOnTop(_ on: Bool) {
        onTop = on; window.level = on ? .floating : .normal; defaults.set(on, forKey: "pane.onTop")
        onTopItem?.state = on ? .on : .off; js("setPinned(\(on))")
    }
    @objc func toggleOnTop() { setOnTop(!onTop) }
    @objc func togglePause() { pauseOnMinimize.toggle(); defaults.set(pauseOnMinimize, forKey: "pane.pause"); pauseItem?.state = pauseOnMinimize ? .on : .off; if !pauseOnMinimize { resume() } }
    @objc func hidePreview() { window.orderOut(nil); pause() }
    /// Pausing stops the server: left running it keeps receiving the phone's video and audio with nobody watching.
    func pause() {
        guard pauseOnMinimize, ready, !paused, !recording else { return }
        PLog.log("pause"); stopServer(); paused = true
        // A visible placeholder: a fully transparent window could not be found again, let alone clicked.
        showSplash("Paused while hidden", "", action: ("unpause", "Resume"), still: true)
    }
    func resume() {
        guard paused else { return }
        paused = false; PLog.log("resume"); showSplash("Starting Pane", ""); startServer()
    }
    func windowDidMiniaturize(_ n: Notification) { pause() }
    func windowDidDeminiaturize(_ n: Notification) { resume() }
    func windowDidBecomeKey(_ n: Notification) { resume() }
    /// Covered, on another Space, or the display is off: nobody sees the frames, so stop decoding them.
    /// The delay keeps a quick app switch from dropping the stream.
    func windowDidChangeOcclusionState(_ n: Notification) {
        hiddenPause?.cancel(); hiddenPause = nil
        if window.occlusionState.contains(.visible) { resume(); return }
        let work = DispatchWorkItem { [weak self] in self?.pauseIfSilent() }
        hiddenPause = work; DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
    }
    /// Someone may be listening to the phone while the window is covered: leave the stream up then.
    func pauseIfSilent() {
        web.evaluateJavaScript("typeof audioCtx !== 'undefined' && !!audioCtx && audioCtx.state === 'running'") { [weak self] on, _ in
            guard let self = self, !self.window.occlusionState.contains(.visible), on as? Bool != true else { return }
            self.pause()
        }
    }

    func stopRecording() {
        guard let u = url else { return }
        var req = URLRequest(url: u.appendingPathComponent("record/stop")); req.httpMethod = "POST"; req.timeoutInterval = 300
        URLSession.shared.dataTask(with: req) { data, resp, err in
            DispatchQueue.main.async {
                guard let data = data, !data.isEmpty, (resp as? HTTPURLResponse)?.statusCode == 200 else {
                    PLog.log("recording failed: \(String(describing: err)) status \((resp as? HTTPURLResponse)?.statusCode ?? -1)"); NSSound.beep(); return }
                let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/Pane")
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
                let file = dir.appendingPathComponent("Pane Recording \(f.string(from: Date())).mp4")
                do { try data.write(to: file); PLog.log("recording saved \(file.path) (\(data.count) bytes)")
                    NSSound(named: "Glass")?.play(); NSWorkspace.shared.activateFileViewerSelecting([file])
                } catch { PLog.log("recording write failed: \(error)"); NSSound.beep() }
            }
        }.resume()
    }
    @objc func revealRecordings() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/Pane")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); NSWorkspace.shared.open(dir)
    }

    func apiCall(_ path: String, method: String = "GET", body: [String: String]? = nil, done: @escaping (Data?, Int) -> Void) {
        guard let base = apiURL, let tok = apiToken else { done(nil, 0); return }
        var req = URLRequest(url: base.appendingPathComponent(path)); req.httpMethod = method; req.timeoutInterval = 20
        req.setValue(tok, forHTTPHeaderField: "X-Pane-Token")
        if let b = body { req.httpBody = try? JSONSerialization.data(withJSONObject: b); req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        URLSession.shared.dataTask(with: req) { d, r, _ in DispatchQueue.main.async { done(d, (r as? HTTPURLResponse)?.statusCode ?? 0) } }.resume()
    }
    func fetchApps() {
        apiCall("apps") { [weak self] d, code in
            guard let self = self else { return }
            if code == 200, let d = d, let json = String(data: d, encoding: .utf8) { self.js("setApps(\(json))") }
            else { self.js("appsError('Could not load the app list (\(code == 0 ? "not connected" : "HTTP \(code)")). Try again in a moment.')") }
        }
    }
    func launchApp(_ bundleID: String) {
        apiCall("launch", method: "POST", body: ["bundle_id": bundleID]) { _, code in if code != 200 { PLog.log("launch \(bundleID) failed: \(code)"); NSSound.beep() } }
    }
    @objc func launchPinned(_ s: NSMenuItem) {
        if let b = s.representedObject as? String { launchApp(b) }
    }

    // MARK: skin
    func resource(_ name: String, _ ext: String) -> String {
        guard let u = Bundle.main.url(forResource: name, withExtension: ext),
              let t = try? String(contentsOf: u, encoding: .utf8) else { return "" }
        return t
    }
    func prefsScript() -> WKUserScript {
        var o: [String: Any] = ["barHidden": defaults.bool(forKey: "pane.barHidden"), "pinned": onTop]
        if let b = defaults.array(forKey: "pane.bar") { o["bar"] = b }
        if let p = defaults.array(forKey: "pane.pins") { o["pins"] = p }
        let json = (try? JSONSerialization.data(withJSONObject: o)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return WKUserScript(source: "if (location.protocol === 'http:') { window.__panePrefs = \(json); }", injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }
    /// Called before every viewer load so the page starts with the latest preferences.
    func refreshScripts() { let u = web.configuration.userContentController; u.removeAllUserScripts(); installSkin(u) }
    func installSkin(_ ucc: WKUserContentController) {
        ucc.addUserScript(prefsScript())
        let css = resource("skin", "css").replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "`", with: "\\`")
        let js = """
        (function(){ if(document.getElementById('mb-skin')) return;
          var s=document.createElement('style'); s.id='mb-skin'; s.textContent=`\(css)`; document.head.appendChild(s); })();
        """ + "\n" + resource("skin", "js")
        // The skin belongs to the live viewer only, never to the native status pages.
        let guarded = "if (location.protocol === 'http:') {\n" + js + "\n}"
        ucc.addUserScript(WKUserScript(source: guarded, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    }
    func js(_ code: String) {
        if paused || (!ready && server != nil) { pendingJS = code; if paused { showWindow() }; return }   // runs on "ready"
        web.evaluateJavaScript("window.__mirror && __mirror.\(code)", completionHandler: nil)
    }
    @objc func goHome() { js("home()") }
    @objc func goSwitcher() { js("switcher()") }
    @objc func goSpotlight() { js("spotlight()") }
    @objc func takeShot() { js("shot()") }
    @objc func copyShot() { js("copyShot()") }
    @objc func goNotifications() { js("notifications()") }
    @objc func goControl() { js("control()") }
    @objc func goSiri() { js("siri()") }
    @objc func goBack() { js("back()") }
    @objc func goForward() { js("forward()") }
    @objc func volUp() { js("volumeUp()") }
    @objc func volDown() { js("volumeDown()") }
    @objc func muteToggle() { js("mute()") }
    @objc func toggleRecording() { js("record()") }
    @objc func openApps() { showWindow(); js("apps()") }
    @objc func openComposer() { showWindow(); js("composer()") }
    @objc func customizeBar() { js("customize()") }
    // Wake & Unlock: wake the phone and raise the passcode pad; with a saved passcode, ask for Touch ID meanwhile
    // and type it for the user. Without one, the user types it on the Mac keyboard as before.
    /// Wake & Unlock asked for while the phone is not connected (asleep, off Wi-Fi): run it the moment the stream is up.
    var pendingUnlockUntil: Date?
    @objc func wakeUnlock() {
        let reloading = paused
        showWindow()
        if userPaused { restartServer() }
        if reloading { pendingUnlockUntil = Date().addingTimeInterval(120); return }   // runs on "ready"
        if !ready {
            pendingUnlockUntil = Date().addingTimeInterval(120)
            PLog.log("unlock requested while disconnected; will run on connect")
            showSplash("Waiting for your iPhone", "Wake it with its side button or plug it in.\nPane unlocks it the moment it connects.", still: true)
            return
        }
        guard Passcode.isSaved, let viewer = url else { js("unlock()"); return }
        let group = DispatchGroup(); var authed = false
        group.enter(); web.callAsyncJavaScript("await window.__mirror.unlock(); return 1", arguments: [:], in: nil, in: .page) { _ in group.leave() }
        group.enter(); Passcode.authenticate(reason: "Unlock your iPhone") { ok in authed = ok; group.leave() }
        group.notify(queue: .global(qos: .userInitiated)) {
            guard authed, let code = Passcode.read() else { return }
            Thread.sleep(forTimeInterval: 0.5)
            Passcode.type(code, viewer: viewer, submit: !code.allSatisfy { $0.isNumber })
            PLog.log("passcode typed via Touch ID")
        }
    }
    @objc func setPasscode() { if Passcode.promptAndSave() { PLog.log("passcode saved to keychain") }; pushLock() }
    @objc func forgetPasscode() { Passcode.forget(); PLog.log("passcode removed from keychain"); pushLock() }
    @objc func lockPhone() { js("lock()") }

    // MARK: server process
    func projectRoot() -> String {
        if let p = ProcessInfo.processInfo.environment["IPHONE_BRIDGE_ROOT"] { return p }
        if let p = Bundle.main.object(forInfoDictionaryKey: "ProjectRoot") as? String { return p }
        return FileManager.default.currentDirectoryPath
    }
    func uvPath() -> String? {
        let home = NSHomeDirectory()
        return ["\(home)/.local/bin/uv", "/opt/homebrew/bin/uv", "/usr/local/bin/uv"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    /// Ask the server to shut down (it releases the phone's media session) and kill it if it has not within 5 s.
    /// Never blocks unless `wait` (quitting), and then for 5 s at most.
    func stopServer(wait: Bool = false) {
        let old = server
        server = nil; url = nil; ready = false; paused = false; recording = false; pendingJS = nil
        apiURL = nil; apiToken = nil; stdoutBuf = Data(); logTail = []; missing = false
        guard let p = old, p.isRunning else { return }
        p.terminate()
        let killIfStuck = { if p.isRunning { PLog.log("server did not stop, killing it"); kill(p.processIdentifier, SIGKILL) } }
        if !wait { DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: killIfStuck); return }
        let deadline = Date().addingTimeInterval(5)
        while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        killIfStuck()
    }
    func restartServer() {
        stopServer(); setUserPaused(false)
        showSplash("Starting Pane", ""); startServer()
    }
    func setUserPaused(_ on: Bool) { userPaused = on; mirrorItem?.title = mirrorTitle; buildStatusMenu() }
    @objc func pauseMirroring() {
        guard !userPaused else { return }
        if recording { NSSound.beep(); return }   // stopping now would lose the recording
        PLog.log("mirroring paused by user")
        setUserPaused(true); pendingUnlockUntil = nil; stopServer()
        showSplash("Mirroring paused", "Your iPhone's camera and microphone are free to use.", action: ("resume", "Resume"), still: true)
    }
    @objc func toggleWifiOnly() {
        if recording { NSSound.beep(); return }   // reconnecting now would lose the recording
        wifiOnly.toggle(); defaults.set(wifiOnly, forKey: "pane.wifiOnly")
        wifiItem?.state = wifiOnly ? .on : .off; buildStatusMenu()
        PLog.log("wifi only \(wifiOnly)")
        if !userPaused && !paused { restartServer() }   // paused: the next start picks it up
    }
    @objc func toggleMirroring() { if userPaused { showWindow(); restartServer() } else { pauseMirroring() } }
    /// The bundled runtime (Contents/Resources/runtime) when present, else `uv run` in the repo (dev builds).
    func serverCommand() -> (exe: String, args: [String], env: [String: String])? {
        if let res = Bundle.main.resourceURL?.path {
            let py = "\(res)/runtime/python/bin/python3.12"
            if FileManager.default.isExecutableFile(atPath: py) {
                return (py, ["-m", "iphone_mcp.mirror"],
                        ["PYTHONPATH": "\(res)/runtime/site-packages", "PYTHONDONTWRITEBYTECODE": "1",
                         "PYTHONNOUSERSITE": "1", "PYTHONUNBUFFERED": "1"])
            }
        }
        guard let uv = uvPath() else { return nil }
        return (uv, ["run", "--python", "3.12", "--directory", projectRoot(), "iphone-mirror"], [:])
    }
    func startServer() {
        guard let cmd = serverCommand() else {
            status("Pane is incomplete", detail: "The bundled Python runtime is missing. Reinstall Pane."); return
        }
        PLog.log("server command: \(cmd.exe) \(cmd.args.joined(separator: " "))")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cmd.exe)
        p.arguments = cmd.args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        var env = ProcessInfo.processInfo.environment.merging(cmd.env) { _, new in new }
        env["PANE_PARENT_PID"] = String(ProcessInfo.processInfo.processIdentifier)   // the server exits if Pane is killed
        if wifiOnly { env["IPHONE_MIRROR_TRANSPORT"] = "wifi" }
        p.environment = env
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData; if d.isEmpty { h.readabilityHandler = nil; return }   // EOF: left installed it spins a core
            DispatchQueue.main.async { if self?.server === p { self?.onStdout(d) } }
        }
        err.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData; if d.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.onLog(d) }
        }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                guard let self = self, !self.quitting, self.server === proc else { return }   // one we stopped
                if self.crashRestarts < 3 {      // reconnect on its own: 2 s, 4 s, 8 s, then show the error
                    self.crashRestarts += 1; let wait = Double(1 << self.crashRestarts)
                    PLog.log("server exited (\(proc.terminationStatus)), restarting in \(wait)s (attempt \(self.crashRestarts))")
                    DispatchQueue.main.asyncAfter(deadline: .now() + wait) { if self.server === proc { self.restartServer() } }
                    return
                }
                self.status("Mirror server stopped (exit \(proc.terminationStatus))",
                            detail: self.logTail.suffix(6).joined(separator: "\n"))
            }
        }
        do { try p.run(); server = p; PLog.log("server spawned pid \(p.processIdentifier)") } catch { status("Could not start server", detail: "\(error)") }
    }
    func onStdout(_ d: Data) {
        stdoutBuf.append(d)
        while let nl = stdoutBuf.firstIndex(of: 10) {
            let line = String(decoding: stdoutBuf[..<nl], as: UTF8.self)
            stdoutBuf.removeSubrange(...nl)
            if line.hasPrefix("MIRROR_STATE=") { onState(String(line.dropFirst(13))); continue }
            if line.hasPrefix("MIRROR_LOCK=") { let l = line.hasSuffix("1"); DispatchQueue.main.async { self.locked = l; self.pushLock() }; continue }
            if line.hasPrefix("MIRROR_API=") {
                let p = line.dropFirst(11).split(separator: " ")
                if p.count == 2, let u = URL(string: String(p[0])) { apiURL = u; apiToken = String(p[1]) }
                continue
            }
            if line.hasPrefix("MIRROR_URL="), let u = URL(string: String(line.dropFirst(11))) {
                PLog.log("MIRROR_URL \(u)"); url = u; waitUntilServing(u, attempts: 40)
            }
        }
    }
    func onState(_ s: String) {
        PLog.log("state \(s)")
        if ready { return }
        let parts = s.split(separator: " ", maxSplits: 1).map(String.init)
        let usb = parts.count > 1 && parts[1] == "usb"
        switch parts[0] {
        case "looking": if !missing { showSplash("Looking for your iPhone", "") }
        case "connecting": if !missing || usb { showSplash(usb ? "Connecting over USB" : "Connecting over Wi-Fi", "") }
        case "local-network-blocked":
            showSplash("Allow Pane on your network",
                       "macOS has to let Pane find your iPhone over Wi-Fi.\nIn Privacy & Security choose Local Network, then turn Pane on.\nAlready on? Quit Pane and open it again.",
                       action: ("settings", "Open Privacy Settings"), still: true)
        case "no-device":
            missing = true
            showSplash("iPhone not found", "It is asleep or off this Wi-Fi. Press its side button once.\nStill nothing? Plug it in for a moment: that renews its Wi-Fi pairing.", still: true)
        default: break
        }
    }
    func onLog(_ d: Data) {
        for l in String(decoding: d, as: UTF8.self).split(separator: "\n") {
            PLog.log("srv: \(l)"); logTail.append(String(l)); if logTail.count > 60 { logTail.removeFirst() }
        }
    }
    func waitUntilServing(_ u: URL, attempts: Int) {
        var req = URLRequest(url: u); req.timeoutInterval = 1
        URLSession.shared.dataTask(with: req) { [weak self] _, resp, _ in
            DispatchQueue.main.async {
                guard let self = self, self.url == u else { return }
                if (resp as? HTTPURLResponse)?.statusCode == 200 {
                    PLog.log("viewer serving, loading page"); self.ready = true; self.missing = false
                    NSAnimationContext.runAnimationGroup({ $0.duration = 0.18; self.window.animator().alphaValue = 0 }) { self.refreshScripts(); self.web.load(URLRequest(url: u)) }
                } else if attempts > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self.waitUntilServing(u, attempts: attempts - 1) }
                } else { self.status("Viewer did not start", detail: self.logTail.suffix(6).joined(separator: "\n")) }
            }
        }.resume()
    }
    func reveal() {
        guard window.alphaValue < 1 else { return }
        NSAnimationContext.runAnimationGroup { $0.duration = 0.25; window.animator().alphaValue = 1 }
    }
    func status(_ title: String, detail: String) {
        showSplash(title, detail, error: true, action: ("retry", "Try Again"))
    }
    /// The phone-shaped splash: loaded once, then updated in place so state changes never flash.
    func showSplash(_ title: String, _ detail: String, error: Bool = false, action: (id: String, label: String)? = nil, still: Bool = false) {
        func q(_ s: String) -> String { // JS string literal
            let d = try? JSONSerialization.data(withJSONObject: [s]); return String(decoding: d ?? Data("[\"\"]".utf8), as: UTF8.self).dropFirst().dropLast().description
        }
        let act = action.map { "{id:\(q($0.id)),label:\(q($0.label))}" } ?? "null"
        let call = "setState(\(q(title)),\(q(detail)),{error:\(error),action:\(act),still:\(still)})"
        if splashLoaded && web.url?.scheme != "http" { web.evaluateJavaScript(call, completionHandler: nil); reveal(); return }
        pendingSplash = call; splashLoaded = false
        var html = resource("splash", "html")
        if let png = Bundle.main.url(forResource: "splash-icon", withExtension: "png"), let data = try? Data(contentsOf: png) {
            html = html.replacingOccurrences(of: "__ICON__", with: "data:image/png;base64," + data.base64EncodedString())
        }
        web.loadHTMLString(html, baseURL: nil)
    }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        guard w.url?.scheme != "http" else { return }
        splashLoaded = true
        if let c = pendingSplash { w.evaluateJavaScript(c, completionHandler: nil); pendingSplash = nil }
        reveal()
    }

    // MARK: menu / lifecycle
    func buildMenu() {
        let main = NSMenu(); NSApp.mainMenu = main
        func top(_ title: String) -> NSMenu { let i = NSMenuItem(); main.addItem(i); let m = NSMenu(title: title); i.submenu = m; return m }
        @discardableResult
        func add(_ m: NSMenu, _ title: String, _ sel: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
            let it = m.addItem(withTitle: title, action: sel, keyEquivalent: key)
            it.keyEquivalentModifierMask = mods; it.target = self; return it
        }
        let up = String(UnicodeScalar(NSUpArrowFunctionKey)!), down = String(UnicodeScalar(NSDownArrowFunctionKey)!)

        let app = top("Pane")
        add(app, "Reload Viewer", #selector(reload), "r")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Pane", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let phone = top("Phone")
        add(phone, "Home Screen", #selector(goHome), "1"); add(phone, "App Switcher", #selector(goSwitcher), "2")
        add(phone, "Spotlight", #selector(goSpotlight), "3"); add(phone, "Notifications", #selector(goNotifications), "4")
        add(phone, "Control Center", #selector(goControl), "5"); add(phone, "Siri", #selector(goSiri), "6")
        phone.addItem(.separator())
        add(phone, "Back", #selector(goBack), "["); add(phone, "Forward", #selector(goForward), "]")
        phone.addItem(.separator())
        add(phone, "Volume Up", #selector(volUp), up, [.command, .option]); add(phone, "Volume Down", #selector(volDown), down, [.command, .option])
        add(phone, "Mute", #selector(muteToggle), "m", [.command, .option])
        phone.addItem(.separator())
        add(phone, "Wake & Unlock iPhone", #selector(wakeUnlock), "u"); add(phone, "Lock iPhone", #selector(lockPhone), "l")
        add(phone, "Set iPhone Passcode for Touch ID…", #selector(setPasscode), ""); add(phone, "Forget Saved Passcode", #selector(forgetPasscode), "")
        phone.addItem(.separator())
        mirrorItem = add(phone, mirrorTitle, #selector(toggleMirroring), "p")
        wifiItem = add(phone, "Connect over Wi-Fi Only", #selector(toggleWifiOnly)); wifiItem?.state = wifiOnly ? .on : .off
        add(phone, "Apps…", #selector(openApps), "k"); add(phone, "Type Text…", #selector(openComposer), "t", [.command, .option])

        let cap = top("Capture")
        add(cap, "Take Screenshot", #selector(takeShot), "s", [.command, .shift])
        add(cap, "Copy Screenshot", #selector(copyShot), "c", [.command, .shift])
        cap.addItem(.separator())
        add(cap, "Start / Stop Recording", #selector(toggleRecording), "r", [.command, .shift])
        add(cap, "Show Recordings in Finder", #selector(revealRecordings))

        let view = top("View")
        add(view, "Smaller", #selector(sizeSmaller), "-"); add(view, "Actual Size", #selector(sizeActual), "0"); add(view, "Larger", #selector(sizeLarger), "=")
        view.addItem(.separator())
        onTopItem = add(view, "Keep on Top", #selector(toggleOnTop), "p", [.command, .shift]); onTopItem?.state = onTop ? .on : .off
        pauseItem = add(view, "Pause When Not Visible", #selector(togglePause)); pauseItem?.state = pauseOnMinimize ? .on : .off
        add(view, "Hide Preview", #selector(hidePreview), "h", [.command, .option])
        view.addItem(.separator())
        add(view, "Customize Bottom Bar…", #selector(customizeBar))
    }
    /// Menu-bar item: a template glyph (macOS tints it for light/dark) with the actions you want without raising the window.
    func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let u = Bundle.main.url(forResource: "MenuBarIcon", withExtension: "png"), let img = NSImage(contentsOf: u) {
            img.size = NSSize(width: 18, height: 18)   // the file is 36 px: crisp on Retina
            img.isTemplate = true
            statusItem.button?.image = img
        } else {
            statusItem.button?.title = "Pane"
        }
        statusItem.button?.toolTip = "Pane"
        buildStatusMenu()
    }
    func buildStatusMenu() {
        let menu = NSMenu()
        for (title, sel) in [("Show Pane", #selector(showWindow)), (mirrorTitle, #selector(toggleMirroring)),
                             ("Wake & Unlock iPhone", #selector(wakeUnlock)),
                             ("Lock iPhone", #selector(lockPhone)), ("Home Screen", #selector(goHome)),
                             ("Take Screenshot", #selector(takeShot)), ("Start / Stop Recording", #selector(toggleRecording))] {
            menu.addItem(withTitle: title, action: sel, keyEquivalent: "").target = self
        }
        let wifi = menu.addItem(withTitle: "Connect over Wi-Fi Only", action: #selector(toggleWifiOnly), keyEquivalent: "")
        wifi.target = self; wifi.state = wifiOnly ? .on : .off
        let pins = defaults.array(forKey: "pane.pins") as? [[String: String]] ?? []
        menu.addItem(.separator())
        let apps = NSMenuItem(title: "Open App", action: nil, keyEquivalent: ""); let sub = NSMenu()
        for p in pins { if let n = p["name"], let id = p["id"] { let it = sub.addItem(withTitle: n, action: #selector(launchPinned(_:)), keyEquivalent: ""); it.target = self; it.representedObject = id } }
        if pins.isEmpty { sub.addItem(withTitle: "Pin apps from Phone ▸ Apps…", action: nil, keyEquivalent: "") }
        else { sub.addItem(.separator()) }
        sub.addItem(withTitle: "All Apps…", action: #selector(openApps), keyEquivalent: "").target = self
        apps.submenu = sub; menu.addItem(apps)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Pane", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        statusItem.menu = menu
    }
    @objc func showWindow() { if window.isMiniaturized { window.deminiaturize(nil) }; window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); resume() }
    @objc func reload() { if let u = url, ready { refreshScripts(); web.load(URLRequest(url: u)) } }
    func windowWillClose(_ n: Notification) { NSApp.terminate(nil) }
    func applicationWillTerminate(_ n: Notification) {
        quitting = true
        stopServer(wait: true)
    }
    static func isOwnPage(_ u: URL?) -> Bool {
        guard let u = u else { return true }
        if u.scheme == "http" || u.scheme == "https" { return u.host == "127.0.0.1" || u.host == "localhost" }
        return u.scheme == "about" || u.scheme == "applewebdata"
    }
    /// The window only ever shows the loopback viewer and the splash; anything else (a stray link, a redirect) is dropped.
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if Self.isOwnPage(a.request.url) { decisionHandler(.allow) } else { PLog.log("blocked navigation to \(a.request.url?.host ?? "?")"); decisionHandler(.cancel) }
    }
    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { onLog(Data("web: \(e)\n".utf8)) }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
// A plain `kill` should still take the Python server down with the window.
signal(SIGTERM, SIG_IGN)
let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
term.setEventHandler { NSApp.terminate(nil) }
term.resume()
app.run()
