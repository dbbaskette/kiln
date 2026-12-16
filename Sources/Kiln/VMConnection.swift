import AppKit
import ApplicationServices
import Darwin
import Foundation
import OSLog

enum VMConnection {
    enum ConnectionError: LocalizedError {
        case stopped, invalidAddress, invalidUsername, noAddress, noApplication, activationDenied, screenSharingOff
        var errorDescription: String? {
            switch self {
            case .screenSharingOff: return "Screen Sharing is turned off inside this VM, so the Screen Sharing app can't connect. Turn it on in the guest under System Settings → General → Sharing. The “Open in Screen Sharing” launch option doesn't turn it on. If the VM has no Tart window, start it again with that option off."
            case .stopped: return "This VM is no longer running. Refresh the library and start it before connecting."
            case .invalidAddress: return "Enter the VM's IPv4 or IPv6 address."
            case .invalidUsername: return "Enter a guest username using letters, numbers, underscores, dots, or hyphens."
            case .noAddress: return "Tart couldn't find an IP address. Try another resolver or enter the guest's address."
            case .noApplication: return "macOS couldn't open the connection. Check that Screen Sharing or an SSH application is installed."
            case .activationDenied: return "macOS couldn't bring the Tart window forward. Try again with Kiln in the foreground. You can also choose the VM's window in the Tart app."
            }
        }
    }

    /// Activate the process that owns this VM, never an arbitrary Tart window.
    /// Headless Tart uses a prohibited activation policy and needs network access.
    @MainActor static func openDisplay(name: String) throws -> Bool {
        guard let pid = try VMInventory.runningPID(at: CloneInference.vmRoot.appendingPathComponent(name)) else {
            throw ConnectionError.stopped
        }
        let candidate = NSRunningApplication(processIdentifier: pid)
        Logger(subsystem: "dev.local.tartlibrary", category: "connection").debug("Connect target pid=\(pid) policy=\(candidate?.activationPolicy.rawValue ?? -1) sourceActive=\(NSApplication.shared.isActive)")
        guard let app = candidate,
              app.bundleIdentifier == "com.github.cirruslabs.tart",
              app.activationPolicy == .regular else { return false }
        app.unhide()
        let activated: Bool
        if #available(macOS 14, *) {
            NSApplication.shared.yieldActivation(to: app)
            activated = app.activate(from: .current, options: [.activateAllWindows])
        } else {
            activated = app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        }
        if !activated {
            guard AXIsProcessTrusted() else { throw ConnectionError.activationDenied }
            try focusDisplay(name: name, pid: pid)
        }
        return true
    }

    /// With the user's Accessibility permission, focus only the window belonging
    /// to this VM. Never use a bundle-wide AppleScript target or global keystroke.
    @discardableResult @MainActor static func focusDisplay(name: String, pid: pid_t) throws -> AXUIElement {
        guard AXIsProcessTrusted() else { throw GuestSignIn.error("Enable keyboard access in Guest login, then reopen Kiln if macOS requests it.") }
        guard try VMInventory.runningPID(at: CloneInference.vmRoot.appendingPathComponent(name)) == pid else { throw ConnectionError.stopped }
        let app = AXUIElementCreateApplication(pid)
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &result) == .success,
              let windows = result as? [AXUIElement] else { throw GuestSignIn.error("macOS could not read this Tart process's windows.") }
        let matches = windows.filter { window in
            var title: CFTypeRef?
            return AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title) == .success
                && title as? String == name
        }
        guard matches.count == 1, let window = matches.first else { throw GuestSignIn.error("No unique Tart window matches this VM's name.") }
        guard AXUIElementPerformAction(window, kAXRaiseAction as CFString) == .success else { throw GuestSignIn.error("macOS could not raise this VM's Tart window.") }
        guard AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue) == .success else { throw ConnectionError.activationDenied }
        return window
    }

    static func address(name: String, resolver: String, run: VMInventory.Runner = { TartProcess.run($0) }) throws -> String {
        let result = run(["ip", name, "--resolver", resolver, "--wait", "5"])
        let address = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.succeeded, isIPAddress(address) else { throw ConnectionError.noAddress }
        return address
    }

    enum ScreenSharingStatus: Equatable { case on, off, unknown }

    /// Ask the guest, through the Tart guest agent, whether anything listens on
    /// the Screen Sharing port. `unknown` means the agent couldn't answer (Linux,
    /// no agent, still booting), so callers should open Screen Sharing anyway.
    static func guestScreenSharing(name: String, run: VMInventory.Runner = { TartProcess.run($0, timeout: 8) }) -> ScreenSharingStatus {
        let result = run(["exec", name, "/usr/sbin/netstat", "-an", "-p", "tcp"])
        guard result.succeeded else { return .unknown }
        let listening = result.output.split(whereSeparator: \.isNewline).contains { line in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 6, fields.last == "LISTEN" else { return false }
            let local = fields[3]
            // macOS prints "*.5900", Linux "0.0.0.0:5900". A loopback-only server isn't reachable from the host.
            return (local.hasSuffix(".5900") || local.hasSuffix(":5900"))
                && !local.hasPrefix("127.") && !local.hasPrefix("::1")
        }
        return listening ? .on : .off
    }

    static func isIPAddress(_ value: String) -> Bool {
        guard !value.contains("\0") else { return false }
        var ipv4 = in_addr()
        var ipv6 = in6_addr()
        return value.withCString { inet_pton(AF_INET, $0, &ipv4) == 1 || inet_pton(AF_INET6, $0, &ipv6) == 1 }
    }

    static func url(address: String, username: String? = nil) throws -> URL {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isIPAddress(address) else { throw ConnectionError.invalidAddress }
        var parts = URLComponents()
        parts.scheme = username == nil ? "vnc" : "ssh"
        parts.host = address.contains(":") ? "[\(address)]" : address
        if let username {
            guard username.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_.-]*$"#, options: .regularExpression) != nil else {
                throw ConnectionError.invalidUsername
            }
            parts.user = username
        }
        guard let url = parts.url else { throw ConnectionError.invalidAddress }
        return url
    }
}
