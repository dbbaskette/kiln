import Foundation

/// Only forward a VM started by this app, while the launching PID owns its configuration lock.
@MainActor
final class VMPortSession {
    var packages: PackageSession?
    weak var tools: ToolBridge?
    private var task: Task<Void, Never>?
    private var relays = [PortRelay]()
    private(set) var bindings = [PortBinding]()
    var links = [Int: PortLink]()
    private(set) var message = "Waiting for guest IP…"

    func start(
        name: String, pid: pid_t, bridged: Bool, bindings: [PortBinding],
        changed: @escaping (String?) -> Void
    ) {
        task = Task {
            let folder = CloneInference.vmRoot.appendingPathComponent(name)
            for _ in 0..<30 {
                guard !Task.isCancelled else { return }
                let ip = await Task.detached(priority: .utility) { () -> String? in
                    guard (try? VMInventory.runningPID(at: folder)) == pid else { return nil }
                    return try? VMConnection.address(
                        name: name, resolver: bridged ? "arp" : "dhcp",
                        run: { TartProcess.run($0, timeout: 7) })
                }.value
                guard !Task.isCancelled else { return }
                if let ip, (try? VMInventory.runningPID(at: folder)) == pid {
                    do {
                        if let tools {
                            do { try await tools.startHTTP(ip: ip) }
                            catch { changed(error.localizedDescription) }
                        }
                        if let packages {
                            do { try await packages.start(ip: ip) }
                            catch { changed(error.localizedDescription) }
                        }
                        guard !Task.isCancelled else { return }
                        relays = try PortRelay.start(bindings, ip: ip)
                        self.bindings = bindings
                        message = ""
                        changed(nil)
                    } catch {
                        message = error.localizedDescription
                        changed(message)
                    }
                    return
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            if !Task.isCancelled {
                message =
                    "No guest IPv4 address for \(name). Check networking and restart the VM to reconnect services."
                changed(message)
            }
        }
    }

    func stop() {
        task?.cancel()
        packages?.close()
        relays.forEach { $0.stop() }
        relays.removeAll()
        bindings.removeAll()
    }
}
