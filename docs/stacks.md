# Kiln Stacks

Open **Stacks** with **⌃⌘8**. Select a trusted folder with **Open project** or choose **Templates**. No CI registration is required. Try **Integration check** in an empty folder to see a passing stack stop itself.

## One file, two ways to run

Save this as `compose.yaml`. The web server stays private to the stack. After nginx is healthy, Alpine fetches a page by service name. Kiln uses the check’s result and removes both guests.

```yaml
services:
  web:
    image: nginx:alpine
    healthcheck:
      test: ["CMD", "wget", "-q", "-O", "/dev/null", "http://127.0.0.1"]
      interval: 5s
  check:
    image: alpine:3.22
    command: ["wget", "-T", "5", "-qO-", "http://web/"]
    depends_on:
      web:
        condition: service_healthy
x-kiln:
  lifecycle:
    exitFrom: check
```

Docker Compose can read the standard services and ignores the `x-kiln` extension. Kiln uses Apple Containerization on Apple silicon with macOS 26+. Prebuilt images run without a Docker daemon. The app includes Linux and the controller. Install Xcode Command Line Tools for Python 3.9+ and Tart for VM workloads.

## Give a Mac its own services

Replace the example above with this recipe and enter the name of a stopped local test base. Running a clone copies the base’s disk contents, including any accounts on it. Use a clean base for untrusted work.

```yaml
services:
  web:
    image: nginx:alpine
    expose: [80]
    ports: ["127.0.0.1:8080:80"]
    mem_limit: 512m
    volumes: ["site:/usr/share/nginx/html"]
volumes:
  site: {}
x-kiln:
  machines:
    desktop:
      base: macos-base
      memory: 4096
      cpus: 2
      shares: [".:Project:ro"]
      depends_on: [web]
  lifecycle:
    idleTimeout: 30m
```

Review writable paths, resource requirements, images and permissions. Start the stack. Click **Shell** for web and run `echo 'Hello from Kiln' >/usr/share/nginx/html/index.html`. Open the local port on your Mac. In the guest use **Connect**, then run this in Terminal once the stack is ready.

```sh
cat "/Volumes/My Shared Files/KilnStack/services.json"
```

Use the returned address under `web` and `80` with `curl http://ADDRESS:PORT/`. Kiln forwards each declared TCP port through a relay restricted to the guest’s IP on its virtual bridge. `expose` alone works for this link. Remove `ports` to omit the Mac listener. The Mac listener defaults to loopback. Turn on **Share on LAN** for a specific port at launch to allow access from your local network. Container peers use their service names on one private network, even across a single service restart. The VM uses the address book. Linux VMs may need to mount the shared directory first.

**Stop** removes the stack’s guest disks. The base, project files and named volumes stay on the Mac. Choose **Snapshot volumes** while stopped to save a copy. Restore requires a matching plan, retains the previous data, and does not rewind VM disks, bind mounts or running processes. A named volume starts empty, including when mounted over image contents. To use a Tart stacked disk on a supported Mac, set `clone: stacked` and specify a pinned OCI base such as `localhost:5001/mac@sha256:…` with the full digest. The default creates a disposable standalone clone.

## Visual editing and diagnostics

Choose **Stacks → Templates → Build visually** to add containers or stopped Tart bases, set their memory and ports, and choose a dependency for each. Kiln generates a new editable draft. The YAML editor handles existing recipes. Select a node in the dependency map to focus its details. Branch previews and live status use the same map.

The eight starters include a web server, integration test, Mac client, Spring Boot, Next.js, FastAPI, Kafka and an agent test. Adapt the app commands to your repository. The database starters expect a disposable URL-safe DB_PASSWORD in a local .env. Keep it out of Git. App templates bind the project read-only, including ignored files, and copy it into the guest.

Select **Observe HTTP** on one published service and open its separate loopback HTTP gateway. For a registered project, **Develop → Observe** shows method, response status and latency for requests through that gateway. Configure **Mock** or telemetry before launch. Use the mock URL shown for each guest to reach the fixture server. A Mac guest also gets it in the shared address book. Tracing does not capture arbitrary connections between services.

**Share on LAN** binds a selected TCP mapping to private en interfaces in addition to loopback. Anyone on that network may connect. Only share services with appropriate authentication. A file cannot turn this on. The CLI equivalents are --observe web:80 and --lan web:80. Both use the guest port.

## CLI, local CI and assistants

```sh
export PATH="/Applications/Kiln.app/Contents/Resources/CI:$PATH"
kiln stack plan --path "$PWD"
kiln stack up --path "$PWD" --scan
```

Run `up` in the foreground. Ctrl-C requests teardown. Use a second terminal for a long-lived stack.

```sh
kiln stack list
kiln stack status RUN_ID
kiln stack logs RUN_ID --service web
kiln stack restart RUN_ID --service web
kiln stack extend RUN_ID
kiln stack down RUN_ID
kiln stack snapshot --path "$PWD"
kiln stack restore --path "$PWD" --snapshot SNAPSHOT_ID
```

- Use `-f compose.dev.yaml`, repeat `--profile dev` for additional profiles, or select `--branch topic/one` for a separate run of committed files. Branch previews use disposable tracked files, separate named volumes and dynamic host ports. They accept regular files up to 512 MiB total. Match the same options when restoring.
- For CI, add a container that runs your test command, declare all its dependencies and set `x-kiln.lifecycle.exitFrom` to that service. Exit zero means success. A failed check or cleanup returns a failure. Inspect the run folder for logs. The project can use the same file from Claude Code or Codex.
- With `--scan`, Kiln exports each distinct local image and architecture to a temporary OCI layout and runs Trivy in a separate guest. Review HIGH and CRITICAL findings in the run folder. Findings are advisory. A scanner error or changed image digest stops launch. Scanning needs a vulnerability database download on first use.
- Without Docker Desktop, [build in a disposable Kiln VM](image-builder.md), then use the returned local reference as `image` instead of `build`. Match the service platform and start without `--build`.
- For a reviewed Dockerfile, select **Build tracked files in a disposable Docker Buildx VM** or pass `--build` from a trusted Git root. Set up the Docker Buildx Golden Image once. A guest builds the tracked context, including supported public arguments and a multi-stage target. Review the Dockerfile and .dockerignore first. Use prebuilt images for branch previews and CI Stacks.

### Run from a saved pipeline

Choose **Pipeline → Add step → Compose integration check** or add a step in `.kiln-ci.yml`.

~~~yaml
steps:
  - name: Integration
    platform: stack
    file: compose.yaml
    when: full
~~~

This step runs in Full CI, Release Test, Hybrid checks at the same level, and Kiln Verify. A review-only run skips checks. Use a single guest for an Isolated coding session. Verify can apply the resulting patch to its private test checkout and run this step there.

Use a prebuilt stack with exitFrom. Each attempt uses its own disposable copy of the proposed files, fresh volumes and dynamic local ports. CI stacks reject local builds, MCP, [skill mounts](discover.md), packages and Keychain bindings. Approve specific clean test bases in the saved step with bases: [macos-base]. Never approve a signed-in VM. Add profiles: [test] to enable a test profile. The child stack reserves memory separately when it starts and follows parent cancellation. Its run ID and output appear in the parent log.

## What works in 2.1

| Feature | Kiln behavior |
| --- | --- |
| Files | One root-level Compose YAML or JSON file. Automatic discovery checks compose.yaml, compose.yml, docker-compose.yaml and docker-compose.yml, then existing .kiln.yml and .tart-studio.yml environments. Legacy environments use their existing gateway and Git workflow. |
| Services | OCI image, command, entrypoint, working_dir, whole CPU counts, mem_limit, linux/arm64 or linux/amd64 with Rosetta, profiles, TCP ports, expose and the default network and a local build context with optional dockerfile, args and target. Automatic architecture selection prefers ARM64. |
| Dependencies | Startup order, service_started, service_healthy with explicit CMD or CMD-SHELL checks, service_completed_successfully. Health gates startup. Restart policies apply to exits after startup with three retries. |
| Files and data | Existing relative directories and named volumes. Use :ro for read-only access. No absolute host paths, linked directories or parent traversal. A checkout bind includes ignored files. |
| Environment | Plain NAME=value files, env_file, environment lists and maps, $VAR, ${VAR}, ${VAR:-default}, ${VAR-default} and $$ from project .env. Host shell variables are excluded. Plain values may appear in guest logs and temporary specs. |
| Access | External secret names use existing project environment grants. Kiln delivers files via its KEY_FILE convention. Per-service x-kiln accepts secrets, packages and mcp. Package sharing and secret delivery cannot be combined. MCP requires an existing image digest grant. |
| Resources | Up to 24 workloads. Kiln checks configured guest memory plus 128 MiB per container against the shared guest budget. Sequential scanning reserves at least 2,176 MiB. Running infrastructure and guest image builds count toward the budget. Allow extra room for other Mac apps and manually launched VMs. |
| Lifecycle | Pause and resume are available for container-only stacks. Pausing keeps memory allocated. Idle expiry defaults to 30 minutes. Container network traffic or **Reset idle timer** extends the timer. VM desktop activity alone does not. Stop before quitting for predictable cleanup. |
| Recovery | Review **What’s Running** for interrupted work. Kiln checks run ownership and VM directory identity before removal. Stop an orphaned VM manually before retrying cleanup. |

Kiln supports a subset of Compose. Unsupported settings such as custom networks, host networking, privileged containers, UDP, deploy, include and multiple merged files are rejected. Use plain YAML without aliases. Stacks does not run Swarm. Clients requiring the Docker API can use a [dedicated Docker Engine guest](cloud-native.md#docker-cli-and-testcontainers). Existing Compose files stay unchanged unless you explicitly save an edit.
