#if STUDIO_SECRET_SMOKE
    import Foundation
    import CryptoKit

    // Only compiled for an opt-in local integration test. No real account or network required.
    func testSecretDelivery() async throws {
        guard paths.root.path.hasPrefix("/private/tmp/tart-") else {
            throw ContainerIssue("Use a disposable container store.")
        }
        let id = UUID()
        let ref = "probe/" + UUID().uuidString
        let project = "6746d59d741e4d0ebf4a537e28d75b72"
        let run = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        let folder = paths.root.deletingLastPathComponent().appendingPathComponent("CI/runs/" + run)
        try ContainerPaths.makeFolder(folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let lease = try ContainerLock(folder.appendingPathComponent("lease"))
        defer { lease.unlock() }
        let record: [String: Any] = [
            "id": run, "mode": "quick", "project": project, "owned": [id.uuidString], "path": "/tmp/fixture",
        ]
        try JSONSerialization.data(withJSONObject: record).write(to: folder.appendingPathComponent("run.json"))
        let grant = SecretGrant(scope: "ci", target: project, label: "Fixture")
        let info = SecretInfo(reference: ref, grants: [grant])
        let value = try SecretVault.generate()
        try SecretVault().add(info, value: value)
        defer { do { try SecretVault().delete(info) } catch { print("Remove the temporary test item", ref) } }
        let digest = SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
        let command = """
            set -eu
            test -z "\u{24}{FIRST:-}"
            echo files
            test "$(stat -fc %T "$FIRST_FILE")" = tmpfs
            test "$(stat -c %a "$FIRST_FILE")" = 400
            echo mode
            test "$(cat "$FIRST_FILE")" = "$SECOND"
            test "$(sha256sum "$FIRST_FILE" | cut -d' ' -f1)" = "\(digest)"
            printf 'approved delivery '
            cat "$FIRST_FILE"
            echo "$SECOND"
            """
        let spec = ContainerSpec(
            id: id, name: "probe", image: "python:3.13-bookworm", command: ["/bin/sh", "-ec", command],
            secretBindings: [.init(key: "FIRST", reference: ref), .init(key: "SECOND", reference: ref, file: false)],
            secretContext: .init(project: project, run: run, purpose: "ci"), network: false)
        try paths.save(spec)
        try Data(run.utf8).write(to: paths.folder(id).appendingPathComponent("ci-owner"))
        print("Fixture container", id)
        defer {
            let cleanup = Process()
            cleanup.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            cleanup.arguments = ["remove", id.uuidString]
            do {
                try cleanup.run()
                cleanup.waitUntilExit()
                print("Cleanup", cleanup.terminationStatus)
            } catch { print("Cleanup failed for", id) }
        }
        try await runContainer(id)
        let log = paths.tail(id)
        let status = paths.status(id)
        guard !log.contains(value),
            !String(decoding: try Data(contentsOf: paths.config(id)), as: UTF8.self).contains(value)
        else { throw ContainerIssue("Unexpected unmasked output.") }
        guard status.exit == 0, log.contains("approved delivery [hidden][hidden]") else {
            print("File check", log.contains("files"), "Mode check", log.contains("mode"), "Exit", status.exit ?? -1)
            throw ContainerIssue("Check delivery.")
        }
        print("File permissions, tmpfs, hash, environment and redaction confirmed.")
    }
#endif
