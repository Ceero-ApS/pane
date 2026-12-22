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
        let line = String(format: "[%@ +%.2fs] %@\n", ISO8601DateFormatter().string(from: Date()), Date().timeIntervalSince(t0), s)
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
    var url: URL?
    var ready = false
    var quitting = false
    var statusItem: NSStatusItem!
    var splashLoaded = false
    var pendingSplash: String?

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
        switch cmd {
        case "ready": PLog.log("page ready, reveal"); reveal()
        case "splashAction":
            switch d["id"] as? String {
            case "settings": NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!)
            case "retry": restartServer()
            default: break
            }
        case "close": NSApp.terminate(nil)
        case "minimize": window.miniaturize(nil)
        case "pin": window.level = (d["on"] as? Bool ?? false) ? .floating : .normal
        case "size": (d["to"] as? String) == "actual" ? sizeActual() : sizeFit()
        case "drag": if let e = NSApp.currentEvent { window.performDrag(with: e) }
        case "resize": trackResize(edge: d["edge"] as? String ?? "se")
        case "shot": saveShot(d["data"] as? String)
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

    func saveShot(_ b64: String?) {
        guard let b64 = b64, let data = Data(base64Encoded: b64) else { return }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let url = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("iPhone Screenshot \(f.string(from: Date())).png")
        try? data.write(to: url)
        NSSound(named: "Grab")?.play()
    }

    // MARK: skin
    func resource(_ name: String, _ ext: String) -> String {
        guard let u = Bundle.main.url(forResource: name, withExtension: ext),
              let t = try? String(contentsOf: u, encoding: .utf8) else { return "" }
        return t
    }
    func installSkin(_ ucc: WKUserContentController) {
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
    func js(_ code: String) { web.evaluateJavaScript("window.__mirror && __mirror.\(code)", completionHandler: nil) }
    @objc func goHome() { js("home()") }
    @objc func goSwitcher() { js("switcher()") }
    @objc func goSpotlight() { js("spotlight()") }
    @objc func takeShot() { js("shot()") }
    @objc func wakeUnlock() { js("unlock()") }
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
    func restartServer() {
        quitting = true; server?.terminate(); server = nil; quitting = false
        ready = false; stdoutBuf = Data(); logTail = []
        showSplash("Starting Pane", ""); startServer()
    }
    func startServer() {
        guard let uv = uvPath() else {
            status("uv not found", detail: "Install uv (https://docs.astral.sh/uv/) and relaunch."); return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: uv)
        p.arguments = ["run", "--python", "3.12", "--directory", projectRoot(), "iphone-mirror"]
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        var env = ProcessInfo.processInfo.environment
        env["PANE_PARENT_PID"] = String(ProcessInfo.processInfo.processIdentifier)   // the server exits if Pane is killed
        p.environment = env
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData; if d.isEmpty { return }
            DispatchQueue.main.async { self?.onStdout(d) }
        }
        err.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData; if d.isEmpty { return }
            DispatchQueue.main.async { self?.onLog(d) }
        }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                guard let self = self, !self.quitting else { return }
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
            if line.hasPrefix("MIRROR_URL="), let u = URL(string: String(line.dropFirst(11))) {
                PLog.log("MIRROR_URL \(u)"); url = u; waitUntilServing(u, attempts: 40)
            }
        }
    }
    func onState(_ s: String) {
        PLog.log("state \(s)")
        if ready { return }
        let parts = s.split(separator: " ", maxSplits: 1).map(String.init)
        switch parts[0] {
        case "looking": showSplash("Looking for your iPhone", "")
        case "connecting": showSplash(parts.count > 1 && parts[1] == "usb" ? "Connecting over USB" : "Connecting over Wi-Fi", "")
        case "local-network-blocked":
            showSplash("Allow Pane on your network",
                       "macOS has to let Pane find your iPhone over Wi-Fi.\nTurn Pane on under Local Network.",
                       action: ("settings", "Open Privacy Settings"))
        case "no-device":
            showSplash("iPhone not found", "Unlock it and join the same Wi-Fi, or plug it in by USB.\nPane keeps looking.")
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
                guard let self = self else { return }
                if (resp as? HTTPURLResponse)?.statusCode == 200 {
                    PLog.log("viewer serving, loading page"); self.ready = true
                    NSAnimationContext.runAnimationGroup({ $0.duration = 0.18; self.window.animator().alphaValue = 0 }) { self.web.load(URLRequest(url: u)) }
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
    func showSplash(_ title: String, _ detail: String, error: Bool = false, action: (id: String, label: String)? = nil) {
        func q(_ s: String) -> String { // JS string literal
            let d = try? JSONSerialization.data(withJSONObject: [s]); return String(decoding: d ?? Data("[\"\"]".utf8), as: UTF8.self).dropFirst().dropLast().description
        }
        let act = action.map { "{id:\(q($0.id)),label:\(q($0.label))}" } ?? "null"
        let call = "setState(\(q(title)),\(q(detail)),{error:\(error),action:\(act)})"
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
        let app = NSMenuItem(); main.addItem(app)
        let m = NSMenu(); app.submenu = m
        m.addItem(withTitle: "Reload Viewer", action: #selector(reload), keyEquivalent: "r").target = self
        m.addItem(.separator())
        m.addItem(withTitle: "Quit Pane", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let view = NSMenuItem(); main.addItem(view)
        let vm = NSMenu(title: "View"); view.submenu = vm
        for (title, sel, key) in [("Home Screen", #selector(goHome), "1"), ("App Switcher", #selector(goSwitcher), "2"),
                                  ("Spotlight", #selector(goSpotlight), "3")] {
            vm.addItem(withTitle: title, action: sel, keyEquivalent: key).target = self
        }
        vm.addItem(.separator())
        for (title, sel, key) in [("Smaller", #selector(sizeSmaller), "-"), ("Actual Size", #selector(sizeActual), "0"),
                                  ("Larger", #selector(sizeLarger), "=")] {
            vm.addItem(withTitle: title, action: sel, keyEquivalent: key).target = self
        }
        vm.addItem(.separator())
        vm.addItem(withTitle: "Wake & Unlock iPhone", action: #selector(wakeUnlock), keyEquivalent: "u").target = self
        vm.addItem(withTitle: "Lock iPhone", action: #selector(lockPhone), keyEquivalent: "l").target = self
        vm.addItem(.separator())
        let shot = vm.addItem(withTitle: "Take Screenshot", action: #selector(takeShot), keyEquivalent: "s")
        shot.keyEquivalentModifierMask = [.command, .shift]; shot.target = self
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
        let menu = NSMenu()
        for (title, sel) in [("Show Pane", #selector(showWindow)), ("Wake & Unlock iPhone", #selector(wakeUnlock)),
                             ("Lock iPhone", #selector(lockPhone)), ("Home Screen", #selector(goHome)),
                             ("Take Screenshot", #selector(takeShot))] {
            menu.addItem(withTitle: title, action: sel, keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Pane", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        statusItem.menu = menu
    }
    @objc func showWindow() { window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) }
    @objc func reload() { if let u = url, ready { web.load(URLRequest(url: u)) } }
    func windowWillClose(_ n: Notification) { NSApp.terminate(nil) }
    func applicationWillTerminate(_ n: Notification) {
        quitting = true
        if let p = server, p.isRunning { p.terminate(); p.waitUntilExit() }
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
