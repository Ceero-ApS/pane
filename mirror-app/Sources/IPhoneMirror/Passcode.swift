import AppKit
import LocalAuthentication
import Security

// Touch ID unlock. The iPhone passcode is typed once into a native secure field, stored in the Mac login
// keychain, and read back only after Touch ID (or the Mac password). It goes straight from the keychain to
// the phone as keyboard key presses: it is never logged, never put in the web page, never sent anywhere else.
//
// Note: macOS only enforces a biometric keychain ACL for apps that carry a provisioning profile. Pane is a
// plain Developer ID app, so the Touch ID check is enforced by Pane itself, on top of the keychain's own
// per-app access control.
enum Passcode {
    static let service = "dk.ceero.pane.iphone-passcode", account = "iphone"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    static var isSaved: Bool {
        var q = query; q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        let s = SecItemCopyMatching(q as CFDictionary, nil)
        return s == errSecSuccess || s == errSecInteractionNotAllowed
    }

    @discardableResult static func save(_ code: String) -> Bool {
        SecItemDelete(query as CFDictionary)
        var q = query; q[kSecValueData as String] = Data(code.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func forget() { SecItemDelete(query as CFDictionary) }

    static func read() -> String? {
        var q = query; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    /// Touch ID, falling back to Apple Watch or the Mac password.
    static func authenticate(reason: String, done: @escaping (Bool) -> Void) {
        let ctx = LAContext(); var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else { PLog.log("auth unavailable: \(err?.code ?? 0)"); done(false); return }
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, e in
            if !ok { PLog.log("auth declined: \((e as NSError?)?.code ?? 0)") }
            DispatchQueue.main.async { done(ok) }
        }
    }

    /// Native secure prompt. The passcode only ever exists in this field and the keychain.
    static func promptAndSave() -> Bool {
        let a = NSAlert(); a.messageText = "Save your iPhone passcode"
        a.informativeText = "Pane keeps it in your Mac keychain and types it for you after Touch ID. It never leaves this Mac."
        let f = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24)); a.accessoryView = f
        a.addButton(withTitle: "Save"); a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = f
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn, !f.stringValue.isEmpty else { return false }
        guard f.stringValue.allSatisfy({ hidKey($0) != nil }) else {
            let e = NSAlert(); e.messageText = "Unsupported character"; e.informativeText = "Pane can type letters and digits."; e.runModal(); return false }
        let ok = save(f.stringValue); f.stringValue = ""; return ok
    }

    /// USB HID keyboard usage for digits and letters (what the phone's passcode pad accepts).
    static func hidKey(_ c: Character) -> (usage: Int, shift: Bool)? {
        guard let a = c.asciiValue else { return nil }
        switch a {
        case 0x31...0x39: return (0x1E + Int(a - 0x31), false)
        case 0x30: return (0x27, false)
        case 0x61...0x7A: return (0x04 + Int(a - 0x61), false)
        case 0x41...0x5A: return (0x04 + Int(a - 0x41), true)
        default: return nil
        }
    }

    /// Types the code on the phone through the viewer's /key endpoint. Runs off the main thread.
    static func type(_ code: String, viewer: URL, submit: Bool) {
        func post(_ usages: [Int]) {
            var r = URLRequest(url: viewer.appendingPathComponent("key")); r.httpMethod = "POST"; r.timeoutInterval = 5
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try? JSONSerialization.data(withJSONObject: ["usages": usages])
            let sem = DispatchSemaphore(value: 0)
            URLSession.shared.dataTask(with: r) { _, _, _ in sem.signal() }.resume(); _ = sem.wait(timeout: .now() + 5)
        }
        for ch in code {
            guard let k = hidKey(ch) else { continue }
            post(k.shift ? [0xE1, k.usage] : [k.usage]); usleep(55_000); post([]); usleep(75_000)
        }
        if submit { post([0x28]); usleep(55_000); post([]) }   // Return, for alphanumeric passcodes
    }
}
