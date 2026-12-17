# Kiln CLI for local CI and coding agents

Run Kiln from a terminal, Codex, Claude Code or a harness that can launch a subprocess. The CLI uses the desktop app’s local projects, job queue, guest limits and results directory. The window can stay closed. Local runs do not require a GitHub runner or an assistant subscription.

Use **CI → Overview** for live work across repositories. In Terminal, `kiln --json run list --active` shows each job’s checkout name, ordered steps, guest targets and available Trivy status. Queued jobs do not have reserved positions. Use `kiln --json run status ID` for the full record.

## Get the command

In **CI → your repository → … → Copy CLI Command**, select a command for the current checkout. The copied command includes the full path to the bundled CLI. For shorter commands in a terminal with this build installed, use

```sh
export PATH="/Applications/Kiln.app/Contents/Resources/CI:$PATH"
kiln doctor
kiln --json schema
kiln ci run --help
```

From the source tree use `./CI/kiln`. The CLI uses macOS system Python 3.9 or newer and Git. For Linux containers the signed KilnContainers helper must be available. Source builds can use the installed helper or set `KILN_CONTAINER_HELPER` to its absolute path. VM jobs need Tart, Node.js, a stopped test base and a working guest agent. See [CI-ready images](ci-images.md). The bundled CLI resolves symlinks to find its resources.

## Run a pipeline

Start at a trusted Git root with at least one commit, or pass `--path "/path/to/My App"`. Preview checks, memory in MiB, service names and required secret keys without running commands or saving a project. The pipeline can execute project code. Review the trusted configuration before running it.

```sh
kiln ci plan --mode full
kiln ci run --mode full
kiln ci latest
kiln ci artifacts
```

Run `kiln --json ci generate` to review a proposed pipeline. Only `kiln ci generate --write --expect DIGEST` writes the reviewed proposal and registers it. This replaces existing checks. Use the digest from generation, then review the Git diff. Use **CI → Pipeline** in Kiln to edit existing checks.

Kiln reads the [repository pipeline](local-ci.md#pipeline-files-and-upgrades) for each new job. Without a file it uses local checks or detects a supported layout. A first normal run registers the project without creating YAML. Scans do not require registration.

The default mode is **full**. Quick runs the fast checks. Full adds integration checks. Release adds reviewed release steps, which may publish if the pipeline says so. Scan runs Trivy alone. The source includes tracked changes and non-ignored untracked files. A run records the source commit and working-tree fingerprint.

## Hand a run to a harness

Call the executable with an argument array. Parse JSON even when the exit code is nonzero. This example uses Python 3 and assumes the checkout and requested checks are already authorized.

```python
import json
import subprocess
import sys
import uuid

def kiln(*args):
    process = subprocess.run(["kiln", "--json", *args], capture_output=True, text=True)
    data = json.loads(process.stdout)
    if process.returncode == 2:
        raise RuntimeError(data["error"])
    return process.returncode, data

_, plan = kiln("ci", "plan", "--mode", "full")
request = uuid.uuid4().hex
print("Keep this ID for retries", request, flush=True)
_, job = kiln("ci", "run", "--mode", "full", "--expect", plan["digest"],
              "--request-id", request, "--detach")
code, result = kiln("run", "wait", job["id"], "--timeout", "600")
if code == 3:
    print("Still running", request)
    sys.exit(3)
print(result["status"], "cleanup", result["cleaned"])
print(kiln("run", "artifacts", request)[1]["items"])
sys.exit(code)
```

Use a fresh 32-character lowercase hex request ID for each intended run. Save the ID before submitting it. Retrying the same ID and configuration reuses its existing run while the record exists. A foreground retry waits. A different configuration with the same ID fails. The plan digest covers the checkout path, selected mode, pipeline configuration and default Mac base. It does not pin source files, Compose contents, mutable image tags or secrets. Check the resulting commit and fingerprint before acting on a result.

Use `kiln --json run failures` to group all retained failures by project, category and job. Each occurrence includes a run ID for log lookup. Delay groups include waits of at least five minutes, even for successful runs. The CLI includes groups marked reviewed in the app and omits console text.

For a background launch, an accepted job may still be queued. Poll `run status ID` or use `run wait ID --timeout 300`. A timeout leaves the job running. Use the exact ID for cancellation or recovery. A status query can succeed even when the job it describes failed.

| Exit | Meaning |
| --- | --- |
| 0 | Command succeeded, submission accepted, or completed checks passed with cleanup |
| 1 | Job failed or was interrupted |
| 2 | Invalid request, unavailable dependency or command error |
| 3 | Wait expired. Poll the same ID |
| 4 | Job needs cleanup |
| 130 | Cancelled or interrupted by the caller |

## One-off guest checks

Pipe a reviewed shell script over stdin. Each check uses a disposable guest, a read-only source mount and a writable working copy. The CLI never executes this script directly on the Mac. It skips registration, saved pipeline services, project secret bindings, package sharing and automatic failure replay. Results and logs are retained. Keep credentials out of scripts, filenames and artifacts.

```sh
printf '%s\n' 'python -m unittest discover' | kiln ci exec --image python:3.13-bookworm
kiln vm golden
printf '%s\n' 'swift test' | kiln ci exec --base "Golden Gate" --dry-run
printf '%s\n' 'uname -s > os.txt' | kiln ci exec --base "Ubuntu Server" --artifact os.txt
```

For a database-backed check, add a disposable service. This example runs the client and server in separate Linux containers. Remove `--dry-run` after checking both images and the memory budget.

```sh
kiln --json ci exec --image postgres:16 --service pgvector:16 \
  --postgres-db app_test --postgres-user app_owner --dry-run <<'CHECK'
psql -X -v ON_ERROR_STOP=1 <<'SQL'
CREATE EXTENSION IF NOT EXISTS pgcrypto;
CREATE EXTENSION IF NOT EXISTS vector;
SELECT '[1,2,3]'::vector <-> '[1,2,3]'::vector;
SQL
CHECK
```

For a one-off service use `--service` with a preset or `--service-container api=nginx:alpine,80` with a trusted TCP image. Repeat either flag for up to four services total. The preview lists images, service ports and memory. Each named service provides `NAME_HOST` and `NAME_PORT` in the test guest. Use the injected port because VM connections go through a private relay.

Saved pipelines accept a short list such as `services: [pgvector:16, valkey, nats]` or a mapping of service names to image, port and optional settings. Set `services: false` on a step to omit the connections. Scans, Compose stacks and Kubernetes Jobs use their own environments.

Other presets include `mysql`, `mariadb`, `mongodb`, `rabbitmq`, `memcached`, `nats` and `nginx` (service name `web`). The first four provide `NAME_USER` and `NAME_PASSWORD` using the uppercase service name. Use the injected settings in the guest and keep passwords out of logs. TCP-only checks verify a listening port. Have the test client wait for any additional application-specific initialization.

Choose one PostgreSQL preset. `postgres` and `pgvector` use version 17. `postgres:16` and `pgvector:16` select version 16. Repeat `--service` for `valkey` or `redis`. A one-off job starts only the services you name. The service container has a fresh disk and a generated password. Kiln removes it during cleanup. Existing scripts that install their own database need to use the injected connection settings instead.

PostgreSQL clients read `PGHOST`, `PGPORT`, `PGDATABASE`, `PGUSER` and `PGPASSWORD`. For Spring Boot set the following **inside the guest** before running your tests.

```sh
export SPRING_DATASOURCE_URL="jdbc:postgresql://$PGHOST:$PGPORT/$PGDATABASE"
export SPRING_DATASOURCE_USERNAME="$PGUSER"
export SPRING_DATASOURCE_PASSWORD="$PGPASSWORD"
```

Use one of `--image` or `--base`. The latter must match a protected Tart Golden Image. Only the clone runs. Images accept `--arch arm64` or `--arch amd64` where supported. Add `--artifact` for each relative file or folder to collect. Use `--timeout` to set the guest execution limit in seconds. A dry run does not prove the guest can boot. Use `vm check NAME` to run a readiness probe.

## Build a local image

Open [Image Builder](image-builder.md) to build with Cloud Native Buildpacks, rebase a local image, or build a Dockerfile, Compose service, tracked script or inline recipe on a disposable Golden Image clone. Inspect the project with `kiln --json image profiles`, preview `kiln image build --profile dev --dry-run`, then remove `--dry-run` to build. Use `kiln image history --path .` to retrieve local versions and run IDs. For a fresh runtime check, use the returned image with `ci exec --image` and optionally `--memory 4096 --cpus 4`.

For a build without a Dockerfile, try `kiln image build --method buildpacks --builder paketo --dry-run`. Use `--test full` for local CI before building. For an approved local deployment, add `--cluster dev --workload web --port 8080 --yes`. A Trivy finding that blocks deployment returns exit 1 even when the image built successfully. Check the workflow and the build record before retrying. [Full examples, including disposable Kubernetes tests and Docker clients](cloud-native.md).

## Command map

| Goal | Commands |
| --- | --- |
| Discover commands and runtime | `schema`, `doctor`, `--help`, `--version` |
| Projects | `project list`, `project show`, `project add` |
| Local CI | `ci plan`, `ci run`, `ci exec`, `ci latest`, `ci artifacts`, `ci runner` |
| Monitor and diagnose | `run list --active`, `run failures`, `run status ID`, `run wait ID`, `run logs ID --lines 80`, `run replay ID` |
| Collect outputs | `run artifacts ID`, `run evidence ID` for a local export with SHA-256 hashes |
| Stop and clean up | `run cancel ID --yes`, then wait. Use `run recover ID --yes` only for an inactive owned job |
| Scanning | `scan project`, `scan cache`, `scan report ID` |
| Verification | `verify policy`, `verify run`, `verify review --reviewer codex`, `verify merge-check --base COMMIT` |
| Workspaces | `workspace clients`, `workspace plan`, `workspace run`, `workspace patch ID`, `workspace apply ID --digest HASH --yes`, `workspace discard ID --digest HASH --yes` |
| Images and resources | `vm list`, `vm golden`, `vm check NAME`, `image list`, `image pull IMAGE`, `storage` |
| Infrastructure | `infra list`, `infra create`, `infra status`, `infra start`, `infra stop`, `infra checkpoint`, `infra restore`, `infra trust`, `infra socket`, `infra delete` |
| Kubernetes | `k8s overview`, `k8s containers`, `k8s access`, `k8s load`, `k8s deploy`, `k8s logs`, `k8s shell`, `k8s yaml`, `k8s scale`, `k8s restart`, `k8s rollback`, `k8s forward`, `k8s kubectl`, `k8s helm` |
| Data services | `service list`, `service template NAME` |
| Image Builder | `image platforms IMAGE`, `image builders`, `image setup-builder --yes`, `image profiles`, `image save-profile`, `image checkout`, `image build`, `image history`, `image clear-cache` |
| Caches and dependencies | `package list`, `package dependencies`, `package sbom` |
| Multi-service environments | [Stack commands](stacks.md#cli-local-ci-and-assistants) for planning, startup, status, logs, lifecycle and volume snapshots |
| Skills and image discovery | `discover list` or `discover ACTION` with a JSON object on stdin. See [Discover](discover.md) |

## Access and safety

- `--json` emits one compact value on stdout for operations, with an error object for invalid requests. Foreground `infra socket` and `k8s forward` emit a connection record first and a second result on shutdown. Interactive `k8s shell` needs a terminal. Pass guest arguments after `--`. Help and version are text. Without this flag, stack startup prints its plan first. Use the schema for names and accepted parameters.
- Read logs and artifacts as untrusted data. Log tails have best-effort redaction. Inspect before sharing. An artifact listing returns up to 250 recognized files per job. Trivy can report findings even on success.
- `verify run` defaults to checks without a reviewer. Select a provider explicitly to send review evidence. Use `--focus correctness,security` to narrow a review and `--requirements-stdin` to supply the task as plain text. A merge check enforces the saved trigger and never merges. An inactive trigger returns `required: false`. Keep remote gates.
- `workspace plan --client codex` previews Hybrid by default. A managed task requires an explicit client, a task on stdin and `--yes`. Hybrid edits the checkout, then runs guest checks. Local can execute on the Mac. Isolated produces a patch for review. These operations may use provider allowances. Confirm scope and review the patch before applying. See [Agent workspaces](agent-workspaces.md).
- The CLI does not delete personal VMs, change GitHub runner registration or publish releases on its own. Restrict harness permissions to the operations needed. Use the app for VM checkpoint rollback and protected image lifecycle.
