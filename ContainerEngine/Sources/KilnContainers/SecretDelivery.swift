import Containerization
import Foundation
import Security

struct SecretInput: ReaderStream {
    let data: Data
    func stream() -> AsyncStream<Data> {
        AsyncStream { sink in
            sink.yield(data)
            sink.finish()
        }
    }
}

struct SecretDelivery: Sendable {
    let entries: [(SecretBinding, String)]
    init(spec: ContainerSpec, paths: ContainerPaths) throws {
        guard let bindings = spec.secretBindings, !bindings.isEmpty else {
            entries = []
            return
        }
        let identity = try spec.secretIdentity(paths: paths)
        // No authorization dialogues in the unattended CI process.
        if spec.secretContext != nil {
            guard SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else {
                throw ContainerIssue("Could not open Keychain without interaction.")
            }
        }
        let vault = SecretVault()
        entries = try bindings.map { ($0, try vault.resolve($0.reference, for: identity)) }
    }

    func apply(to config: inout LinuxContainer.Configuration) {
        var script = "(\nset -eu\numask 077\n"
        var input = Data()
        for (binding, value) in entries {
            let target = "/run/secrets/" + binding.key
            let key = binding.destination + "="
            config.process.environmentVariables.removeAll { $0.hasPrefix(key) || $0.hasPrefix(binding.key + "=") }
            config.process.environmentVariables.append(key + (binding.file ? target : value))
            if binding.file {
                // The shell receives only fixed paths in argv. The value travels through stdin.
                input.append(Data(value.utf8).base64EncodedData())
                input.append(10)
                script += """
                    IFS= read -r studio_line
                    printf '%s' "$studio_line" | base64 -d > \(target)
                    chmod 400 \(target)
                    unset studio_line

                    """
            }
        }
        if !input.isEmpty {
            config.mounts.append(
                .any(
                    type: "tmpfs", source: "tmpfs", destination: "/run/secrets",
                    options: ["nosuid", "noexec", "nodev", "mode=1777", "size=512k"]))
            script += ")\nexec \"$@\"\n"
            config.process.arguments = ["/bin/sh", "-ec", script, "studio-secrets"] + config.process.arguments
            config.process.stdin = SecretInput(data: input)
        }
    }
}
