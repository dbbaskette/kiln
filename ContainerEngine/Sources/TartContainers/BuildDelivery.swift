import Containerization
import CryptoKit
import Foundation
import Security

// The signed helper is the only reader of Keychain values. An approval belongs
// to a project and purpose, never to a repository-supplied profile name.
func deliverBuildSecrets(run: String, vm: String) throws {
  struct Request: Decodable {
    let id, project, path, status, mode: String
    let buildSecrets: [SecretBinding]
  }
  let home = FileManager.default.homeDirectoryForCurrentUser
  let support = home.appendingPathComponent("Library/Application Support/Tart Library")
  let denied = ContainerIssue("Build secrets require a live local build with an authorized clone.")
  guard run.range(of: #"\A[a-f0-9]{32}\z"#, options: .regularExpression) != nil,
    vm.hasPrefix("tart-ci-" + run.prefix(10) + "-test-"),
    vm.range(
      of: #"\Atart-ci-[a-f0-9]{10}-test-[0-9]+-[0-9]+-[a-f0-9]{8}\z"#, options: .regularExpression)
      != nil,
    ProcessInfo.processInfo.environment["TART_HOME"] == nil,
    paths.root.path == support.appendingPathComponent("Containers").path
  else { throw denied }
  let folder = support.appendingPathComponent("CI/runs/" + run)
  let job = try JSONDecoder().decode(
    Request.self, from: Data(contentsOf: folder.appendingPathComponent("run.json")))
  guard job.id == run, job.mode == "build", job.status == "Running",
    SHA256.hash(data: Data(job.path.utf8)).prefix(16).map({ String(format: "%02x", $0) }).joined()
      == job.project,
    ContainerSpec.hasActiveLease(folder.appendingPathComponent("lease")),
    FileManager.default.fileExists(
      atPath: folder.appendingPathComponent("source/exchange/" + vm + "/run.txt").path),
    !job.buildSecrets.isEmpty, job.buildSecrets.allSatisfy(\.file),
    SecretBinding.problem(job.buildSecrets, existing: []) == nil,
    SecKeychainSetUserInteractionAllowed(false) == errSecSuccess
  else { throw denied }
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/tart")
  var script = "set -eu; umask 077; mkdir /dev/shm/kiln-secrets\n"
  var bytes = Data()
  for binding in job.buildSecrets {
    let value = try SecretVault().resolve(binding.reference, for: "build:" + job.project)
    bytes.append(Data(value.utf8).base64EncodedData())
    bytes.append(10)
    script +=
      "IFS= read -r line; printf '%s' \"$line\" | base64 -d > /dev/shm/kiln-secrets/\(binding.key)\n"
  }
  process.arguments = ["exec", "-i", vm, "/bin/bash", "-c", script]
  let input = Pipe()
  process.standardInput = input
  process.standardOutput = FileHandle.nullDevice
  process.standardError = FileHandle.nullDevice
  try process.run()
  let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
  DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: timer)
  defer {
    timer.cancel()
    try? input.fileHandleForWriting.close()
  }
  try input.fileHandleForWriting.write(contentsOf: bytes)
  try input.fileHandleForWriting.close()
  process.waitUntilExit()
  guard process.terminationStatus == 0 else {
    throw ContainerIssue("Guest secret delivery failed.")
  }
}

// An isolated temporary store prevents tag collisions with the user's local images.
func publishBuild(_ target: String, architecture: ContainerArchitecture, layout: URL) async throws {
  let scratch = paths.root.appendingPathComponent("publish-" + UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let store = try ImageStore(path: scratch)
  _ = try await store.load(from: layout, as: target, platform: architecture.platform)
  try await store.push(
    reference: target, platform: architecture.platform, insecure: localRegistry(target))
}
