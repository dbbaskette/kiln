# GitHub Actions on this Mac

Local CI works without this service. Use it when you want a GitHub workflow to dispatch a job to your Mac. Only enable it for repositories you are authorized to run. The controller is separate from the official GitHub runner application that it places inside each guest.

## Existing installation

Open **Projects → GitHub runner**. Check the repository names and workflows. A heartbeat and launch-agent check distinguish listening, unavailable and stopped states. Jobs appear in the worker history. A recovered or recycled worker does not establish a passing workflow. Check the corresponding GitHub run.

The previous standalone service and this app share the same agent label, installed location, ownership records and logs. Opening or updating Kiln leaves monitoring unchanged. To adopt the bundled service code, wait for an idle period, stop monitoring and choose **Update service**. Check the resulting allowlist before starting it. Installing does not start monitoring. Stopping disables login startup and requests cleanup of owned workers.

## New installation

Install a supported Python 3.10+ on the standard Homebrew path, Node.js for the separate manual suite, Tart, and GitHub CLI. Use an existing GitHub identity authorized to manage runners for the approved repository. Create trusted stopped ARM64 test bases with the guest agent and the prerequisites for the official Actions runner. The controller accepts up to four CPUs and 4096 MiB for each base. Keep personal accounts and data off test images.

Prepare `~/.local/share/local-ci-service/config.json` with private permissions. A minimal example for a private, sole-owner repository follows. Replace sample values. Use a dedicated workflow label and a trusted workflow definition.

```json
{
  "version": 1,
  "max_vms": 1,
  "poll_seconds": 30,
  "idle_seconds": 120,
  "job_seconds": 2100,
  "projects": [{
    "id": "my-app",
    "repository": "my-user/my-app",
    "owner": "my-user",
    "workflows": ["ci.yml"],
    "events": ["workflow_dispatch"],
    "platforms": {
      "macos": {
        "base": "my-clean-mac",
        "label": "my-app-mac",
        "profile": "basic",
        "python": "/usr/bin/python3"
      }
    }
  }]
}
```

Set the job to `runs-on: [self-hosted, my-app-mac]`. The service checks owner, workflow, event, fork policy and token permissions. Use read-only default workflow permissions. Existing specially reviewed owner-PR policies require pinned workflow hashes. The app does not automatically authorize new projects or public contributions. Review the [controller](../CI/Runner/controller.py) and [policy](../CI/Runner/public_policy.py) before changing these settings. Never put tokens into this file.

Choose **Install** and review the configured projects before **Start**. During monitoring, the controller polls for eligible jobs, starts one clone on demand by default, registers a one-job worker, and removes it afterward. The GitHub login stays on the host. The short-lived runner registration token reaches the guest through standard input. An idle controller owns no VMs. Local Linux container checks have a separate queue and never register as GitHub workers. GitHub Actions jobs still use full VMs for both platforms.

## Troubleshooting

- Review `~/Library/Logs/Local CI Service` and `~/.local/share/local-ci-service/state` for controller logs and worker records. Worker history is limited to 30 cleaned records per project and platform and 14 days. Local pipeline results have a separate location and retention policy.
- A pending cleanup blocks new allocations until recovery succeeds. Keep the original installed configuration for recovery. Never stop unrelated or interactive machines to clear capacity.
- The packaged controller is maintained in CI/Runner and was adapted from local-ci-service revision `b407f0e`. Its installer reads the machine-local configuration outside the signed bundle and can reuse an installed allowlist. The fixture in the test tree is test data only.
- Read [GitHub’s self-hosted runner overview](https://docs.github.com/en/actions/concepts/runners/self-hosted-runners) for the distinction between hosting and orchestration.
