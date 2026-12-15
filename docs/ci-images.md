# CI-ready Golden Images

[Illustrated manual](guide.md) · [Pipeline reference](local-ci.md) · [Golden Images](golden-images.md)

A Golden Image is a protected, stopped template. Create a **Clone** to use it as a regular desktop. For automated work, Kiln creates and removes a clone per VM step. A successful readiness check covers the guest tools listed below. Your project may need other SDKs or packages.

![Image Library with a readiness button under each protected version](images/image-library.png)

## Choose an environment

| Environment | Good starting point | What gets discarded |
| --- | --- | --- |
| Linux ARM64 container | Fast tests, disposable dependencies and services | Container filesystem |
| Linux AMD64 container | Intel-only Linux tools on a compatible Rosetta host | Container filesystem |
| Linux VM | Ubuntu Server for systemd, packaging or OS integration. Ubuntu Desktop when the graphical environment matters | Local Tart clone |
| macOS VM | Swift, Xcode, installers and macOS-specific behavior | Local Tart clone |

Use a clean VM with no personal accounts, tokens or sensitive files. A job can read everything inside its clone. Never sign a CI template into iCloud, GitHub or your coding assistant. Make a separate long-lived clone for personal work.

## Prepare Ubuntu

1. Open **VMs → Discover VMs**, download the verified ARM64 Ubuntu ISO and choose **Quick Install**. Select Desktop or Server.
2. Choose **CI Runner**. Use a dedicated user and a unique password. Leave SSH off unless you need it. Automatic desktop login is optional.
3. The profile installs development tools, Ruby, Maven, jq and a SHA-256 checked ARM64 [Tart guest agent](https://github.com/openai/tart-guest-agent/releases/tag/v0.16.0). The agent runs as the guest user at boot. One sudo rule lets it mount the Tart share at `/mnt/kiln`. The job does not get general passwordless sudo.
4. Finish the install and shut down. Promote the stopped VM in **Image Library**. Check readiness before assigning it to projects.

For an existing Ubuntu image, make a maintenance clone. Install the tools and agent as a non-root systemd service, ensure the user can mount `com.apple.virtio-fs.automount` at `/mnt/kiln` with the exact non-interactive mount command in [the profile](../CI/ubuntu_quick.py), then promote a new version. The automated profile handles these steps for fresh installs.

## Prepare macOS

1. Create a VM from a supported IPSW. On macOS 27 use the first-boot option to create an administrator and enable automatic login for this dedicated account. Keep external login and personal cloud services off.
2. Install Xcode in Applications. Open it inside the guest, review the license and finish first launch. Confirm `xcodebuild -version`, `swift --version` and `git --version` work.
3. Install [Tart Guest Agent](https://github.com/openai/tart-guest-agent#installation) as a login agent for the dedicated user with RPC enabled. Restart and check it starts without interaction. The host needs Tart and Node.js.
4. Remove installer media and extra disks. Shut down and promote the VM. Use **Check CI readiness → Test clone**.

## What the check proves

Kiln verifies the Golden version's disk stamps. The local job queue boots a temporary clone with a tiny read-only source and a separate results share. The test checks non-root execution, modifies a guest copy and verifies that the original is unchanged. macOS compiles and runs Swift. Linux checks Python, Git and systemd. Kiln requires a passing result and verified cleanup before marking **CI Ready**. Recheck after changing tools or restoring the library. A result belongs to a specific Golden version.

A job can use an explicitly selected stopped test base even without a badge. CI readiness does not enable GitHub, register a runner, or authorize a repository. The [optional GitHub service](runner.md) has separate admission limits of 4 CPUs and 4 GiB. Local CI accounts for the selected VM's actual memory.

## One pipeline, three environments

![Pipeline with separate macOS and Linux base pickers](images/pipeline.png)

Save this as `.tart-ci.yml` at the root of a trusted Git project, then review the detected plan in Kiln. Replace names with exact local names. Spaces are supported. Quick runs only the container. Full adds Linux and macOS. Release needs an explicit release step.

```yaml
base: Golden Gate
linuxBase: Ubuntu Server
steps:
  - name: Python smoke test
    image: python:3.13-bookworm
    run: python -c 'print(2 + 2)'
  - name: Service manager
    platform: linux-vm
    when: full
    run: |
      systemctl is-active multi-user.target
      uname -mrs > linux.txt
  - name: Swift toolchain
    platform: macos
    when: full
    run: swift --version > swift.txt
artifacts:
  - linux.txt
  - swift.txt
```

Set `linuxBase: Ubuntu Desktop` to test that desktop instead. Both VM types inherit CPU and RAM. Omit `image`, `memory`, `cpus` and container secret bindings on VM steps. Use `run` for normal commands. An advanced `guest` script runs directly from the read-only share and must write PASS to `$CI_RESULTS/result.txt` itself. The default runner is bundled with Kiln. A custom `TART_CI_SUITE` needs to honor the same contract including Linux mounts, exact names and cleanup.

## If a check stops

| Symptom | What to inspect |
| --- | --- |
| Missing base | In the pipeline editor, choose the stopped VM by its exact local name. Existing saved configurations keep their previous names. |
| Agent timeout | Boot a normal clone. Confirm the agent starts, including automatic login for a macOS login agent. Use `tart exec "your clone" /usr/bin/true` from Terminal. |
| Mount failed | Check the agent user and the fixed virtiofs mount permission. Inspect the runner and guest logs in Results. |
| License or missing SDK | Open Xcode in a maintenance clone, complete setup, run the compiler, then promote and retest. |
| Waiting for a Mac slot | Stop an unneeded macOS guest or wait. A queued job still has a time limit. |
| Cleanup failed | Check **Manage → What’s Running** and the exact job name before retrying cleanup. Protect unrelated guests. |
