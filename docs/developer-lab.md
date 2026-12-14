# Developer lab and MCP tools

Open **Develop** or use **⌘K** and type the task you want. Searches such as `trace`, `bisect`, `mock` and `https` open specific tools. Choosing a destination never starts a job.

## Follow a request through your app

1. Pick a trusted repository in **Projects**. Add a Git folder if needed. Kiln saves its pipeline on this Mac.
2. In **Develop → Environments**, copy the template and adapt the command, runtime, port and services in `.kiln.yml`. The application should bind to `0.0.0.0` inside its guest. [See a complete project example](studio-verify.md#development-environments).
3. In **Develop → Mock**, add `POST /api/payment`. Choose **Unavailable**, set a 2,000 ms delay and save. Use fake data. Configure your app's test client to send this call to `$STUDIO_MOCK_URL/api/payment`.
4. In **Gateway**, set an alias like `storefront`. Choose port 8180 for a predictable address, or 0 for an available port. Save. To collect spans, enable the OpenTelemetry option before launching.
5. Launch the environment. Open the address under **Observe** and exercise checkout. Click a trace ID to see related events. Change the mock to **Success**, save and try again. The new response applies to subsequent calls.
6. Choose **Manage environment → Stop and clean up** when finished. The idle timer also stops the stack. The last events and run logs remain available.

![Observe in a sample environment](images/lab-dark.png)

### What Kiln records

Gateway defaults to IPv4 loopback. To test from another device, choose **Network access** in **Environments** before launch and use the [shared IP link or QR code](network-ports.md). Only the app gateway is shared for that launch. The next launch defaults to **This Mac only**. It provides HTTP/1.1 routing and passes through WebSocket upgrades. HTTPS uses a temporary self-signed certificate. Kiln never changes system trust. If your browser cannot resolve `storefront.localhost`, use the displayed 127.0.0.1 address. Choose a different port if another service has claimed yours. Changes to routing and telemetry take effect on the next launch.

Gateway adds a fresh W3C `traceparent` to each request. Propagate it on calls to Mock and use a compatible instrumented app for nested spans. When tracing is on, Kiln supplies `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` and sets `OTEL_EXPORTER_OTLP_TRACES_PROTOCOL=http/json`. The receiver accepts OTLP HTTP/JSON trace batches up to 256 KiB and 100 spans. It does not collect OTLP metrics, gRPC or protobuf. Request counts, time to first byte and HTTP errors are calculated from Gateway events in the latest 100 entries. Guest memory sums the latest usage samples for the stack.

The timeline keeps timings, IDs, methods or span kinds and status. It omits URLs, payloads, attribute values and span names. The separate console preview reads the last 8 KiB of the application's run log. Keep secrets out of application logs.

Mock matches HTTP method and path exactly and ignores query parameters. It supports GET, POST, PUT, PATCH and DELETE, 24 routes per project, JSON replies up to 8 KiB, status 200–599 and delays up to five seconds. Unmatched requests return 404. It serves fixtures only, with no upstream interception or recording. Save a first route or enable telemetry before launch to provision the mock endpoint. The host and the application use different addresses. Use the injected variable inside the guest.

## Trace a regression

Open a failed Quick, Full or Release run in **Projects** and choose **Investigate failure**. Detective compares it with the previous passing run of the same type. It highlights changes in revisions, saved fingerprints, dependency lockfiles, images, platforms and caches where recorded.

- **View run** returns to the log.
- **Reproduce** uses retained working files and the saved pipeline. It can run trusted code with granted credentials. A passing replay suggests a possible intermittent or external cause. Check the logs.
- **Bisect** tests committed files from a first-parent range of up to 64 commits. It requires a saved failure and an earlier pass. It verifies both endpoints, narrows the range and repeats the candidate failure. A result needs a matching failed step and exit code. A different failure or a passing retry is inconclusive.

Bisection runs up to nine disposable Linux tests with a five-minute limit per probe. It supports ordinary tracked files, up to 512 MiB of blobs. Pipelines needing macOS, secrets, services, active scanning, symlinks or submodules need a manual investigation. It disables the shared cache and leaves your checkout alone. Uncommitted changes cannot be attributed to a commit. Review the evidence before acting on a candidate.

## Give a workload a small set of tools

Open **Agents → MCP tools → New profile**. Name it, pick the project that owns the data and choose individual tools. **Assign access** selects recipients. Save before connecting. Start newly assigned guests from Kiln or open a fresh chat. A profile by itself grants no access until you select a recipient.

![MCP profile editor with individual tool switches](images/mcp.png)

| Built-in tool | Read-only result |
| --- | --- |
| `studio_checks` | Recent check outcomes |
| `studio_observe` | Bounded timings and memory, without console text |
| `studio_detective` | Failure comparison and replay outcomes |
| `studio_mock` | Methods, paths, status and delays, without response bodies |
| `studio_gateway` | Local application addresses and availability |

**Agents.** Connect [Claude Code or Codex](agent-workspaces.md#set-up-once). The ordinary connected chat can discover all profiles assigned to that client, across projects. Tools carry a profile prefix. A managed Local, Hybrid or Isolated worker gets only the matching client and project assignment in addition to its normal mode tools. A changed profile invalidates old grants. Review the profile shown in the plan before starting.

**Containers.** Select a specific container or use **Load local images** to grant access by platform-specific image digest. A direct container assignment wins. A digest grant covers manually launched containers using that exact manifest. Treat every eligible image and workload as trusted. CI containers and the managed registry are excluded. The adapter requires the standard container store.

**Tart VMs.** Choose a local VM and start it normally in Kiln. Keep Kiln open during the session. The binding uses the VM directory identity. Renaming, replacing or cloning a VM may require a new assignment. Use a normal non-suspendable boot and keep the share name `StudioMCP` free. Recovery, provisioning, external CLI starts and QEMU PCs do not attach this adapter.

### Connect inside a guest

**Profiles → Connect → Test access** checks the saved recipient and the approved server definitions on your Mac. It does not run a tool or contact the guest. To check the actual guest path, copy **List available tools** from the same tab and run it inside the guest.

Run the setup command once inside a trusted guest to register `kiln-guest` with the installed Codex and Claude Code CLIs. It keeps existing entries. Open a new chat in the guest when setup finishes. This only configures the tool connection. It does not install the CLIs, sign you in, or start a worker.

| Guest | Setup command |
| --- | --- |
| Kiln container | `sh /studio-mcp/connect.sh` |
| macOS Tart VM | `sh '/Volumes/My Shared Files/StudioMCP/connect.sh'` |
| Linux Tart VM | Mount the Tart share, change to the StudioMCP directory, then run `sh "$PWD/connect.sh"` |

**Default transport.** The adapter uses the writable share and Python 3.9 or newer. Any stdio client can run `python3 -I -B /studio-mcp/studio.py`. Substitute the corresponding VM path when needed.

**Optional HTTP.** Turn on **Also offer Streamable HTTP**, save and restart the guest with shared networking. A guest with curl can use `sh /studio-mcp/relay.sh` without Python. Setup prefers Python if both are present. For a native [Streamable HTTP client](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports), read the URL from `endpoint` and the bearer value from `token` in the same folder. Both change each boot. Kiln accepts authenticated JSON POSTs from the assigned guest IP on the private bridge. Browser origins, LAN forwarding and long-lived event streams are unsupported. If no endpoint appears, check shared networking or use stdio.

All processes with access to the share can call the approved tools. Keep these files private. The host rechecks the assignment on each request. Edits to the same profile’s tool list take effect on the next request. A client that caches discovery may need a new chat. Removing access blocks new calls. An in-flight call may finish. Restart the guest to attach a new profile or project, or enable the additional transport.

### External servers and trust

In **Servers → Add server**, select a trusted local executable or a public HTTPS endpoint. Adding a server does not assign any permissions. **Test connection** lists live tools and compares them with the saved definitions. Changed definitions require review. Detach the server’s tools from profiles, remove the server and add it again to approve new definitions.

- **Local stdio** runs with your Mac user’s permissions, a temporary home and a minimal environment. Inspection starts the executable. Give an absolute path and one argument per line. Arguments are saved as plain text. Keep credentials out of them.
- **Remote HTTPS** supports public IPv4 destinations on port 443 without redirects, embedded credentials, query strings or fragments. Calls may send data to the service. Only connect endpoints you trust. Use anonymous access, a bearer token or a pre-registered public [OAuth client](https://modelcontextprotocol.io/specification/2025-11-25/basic/authorization). Kiln stores access tokens in the Mac Keychain. Use **Reconnect** to replace an expired token.
- **OAuth** requires an issuer with authorization server metadata, S256 PKCE, same-origin authorization and token endpoints and a dynamic loopback redirect at `http://127.0.0.1:<port>/callback`. Enter the issuer URL if it differs from the server origin. Kiln does not dynamically register clients or renew tokens in the background.

Each call opens a short session, checks the advertised tool definition and returns text content. Discovery supports up to 100 tools across ten pages. External tools can change data outside a guest or worker. Treat tool responses as untrusted. **Activity** shows the last 100 approved calls with time, recipient, profile, tool, duration and outcome. Arguments and results are omitted.
