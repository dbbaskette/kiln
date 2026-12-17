# From a Git checkout to local Kubernetes

A good first project is an HTTP service you already know how to test. The example below uses a Node app with a start command that listens on 0.0.0.0 port 8080. Use your app’s port. No image has to leave your Mac. First use requires network access to fetch tools, dependencies and upstream images.

| Goal | Start here | What survives |
| --- | --- | --- |
| Run a database next to an app | Develop → Data services, then Stacks | Named volumes if selected |
| Build an OCI image | Containers → Builds | Local image, build record and optional cache or archive |
| Try a deployment, inspect logs and roll back | Kubernetes → Workloads | Cluster disk until you delete it |
| Test a manifest or chart against multiple releases | Projects → Local CI | Run results and diagnostics |
| Run Docker API clients or Testcontainers | Manage → Infrastructure | Guest disk, separate from the Kiln container library |
| Check an existing Compose project | Stacks → Docker migration | Read-only preview, no data copied |

## First run

1. In **Containers → Builds** create the **Docker Buildx** Golden Image once. [Setup and prerequisites](image-builder.md#set-up-once) cover the Mac and Linux tools. Kiln uses stopped, protected Linux bases. Keep personal files and credentials out of them.
2. Open **Kubernetes → Workloads → New Cluster**. Name it `dev` and choose K3s with 4 CPUs and 6 GiB. Kiln selects **Docker Buildx** automatically when available. Use **Advanced → Base image** to choose another prepared Linux VM. Kiln copies it and leaves the original unchanged. Choose **Create & Start** and wait for Ready. Select **Manage → Infrastructure** to inspect disk allocation and idle stop.
3. In Builds choose your Git checkout. Select **Buildpacks** and **paketo-node**, or choose the project’s Dockerfile. Review public environment settings and the files Git tracks. Choose **Tests before build** if your checkout has a working pipeline. Enable Trivy to gate deployment on a clean scan.
4. Select **After build → Kubernetes**, pick `dev`, the `default` namespace, a workload name and the listening port. Review and confirm. Kiln imports the image directly and waits for a TCP readiness probe. An existing workload managed outside Kiln blocks replacement.
5. In **Kubernetes → Network** open the Service menu. **Open in Browser** uses a random Mac loopback port and HTTP. Use **Forward** for a different protocol or a command-line client. Keep that terminal open, then press Control-C to disconnect.

The equivalent first run from a trusted project root follows. Run setup only if the base is missing. The installed command is `kiln`. For work on the source tree, use the matching app build and `./CI/kiln` from the Kiln checkout with `--path` for the project.

```sh
kiln image setup-builder --yes
kiln infra create dev --driver k3s --version 1.37 --idle 30
kiln image profiles
kiln ci plan --mode full
kiln image build --method buildpacks --builder paketo-node --tag web:dev \
  --test full --scan --cluster dev --workload web --port 8080 --dry-run
kiln image build --method buildpacks --builder paketo-node --tag web:dev \
  --test full --scan --cluster dev --workload web --port 8080 --yes
kiln k8s overview dev
kiln k8s forward dev web --port 8080 --open
```

Tests run against a CI snapshot. Kiln compares its tracked file content and executable bits to the staged build context before launching the builder. Stop and rerun if files changed. CI can also see untracked, non-ignored files. Track every file required to build. Ignored inputs explicitly added to Docker builds are outside that comparison. Check the application’s actual HTTP response after readiness. A TCP listener alone cannot prove the response is correct.

**Other destinations.** Keep the image in the library, run it as a Kiln container, or select **Stack file** to write a new Compose draft. With `--stack-out preview.yaml`, review `kiln stack plan -f preview.yaml` before starting. Kiln refuses to overwrite a file. A failed deployment can still leave a successful image in Build history. Look there before rebuilding.

## Architecture and local images

```sh
kiln image platforms valkey/valkey:9-alpine
kiln image platforms redis:8-alpine
kiln image builders
```

Automatic prefers ARM64 and can pick AMD64 for an Intel-only container. Inspect the tag you actually use. A name alone says nothing about supported platforms. In Stacks, specify `platform: linux/amd64` for an explicit choice. For Kubernetes, the node remains ARM64. Enable **Intel apps** at machine creation for Rosetta and explicitly load a local Intel build with `--arch amd64`. Upstream pod images still need a matching manifest for an ordinary Kubernetes pull. Rosetta handles user-space executables. Use an emulated x86 VM when you need an Intel kernel or incompatible low-level tooling.

Each platform build has a separate local reference. Use the exact reference from `kiln image history`. The second example creates a Deployment and ClusterIP Service and waits for readiness. Use a different name to keep two versions side by side.

```sh
kiln k8s load dev --image "$IMAGE" --arch arm64
kiln k8s deploy dev --image "$IMAGE" --workload api --port 8080 --yes
```

## Inspect and operate a cluster

K3s is a small persistent single-node cluster. kind runs one Kubernetes node in the guest Docker engine. Both retain the disk when created interactively. For automatic teardown use the CI step below. The guest includes kubectl and Helm.

| View | What to look for |
| --- | --- |
| Workloads | Replica counts, pending or restarting pods, Job completion. Inspect YAML and bounded logs, open a pod shell, or scale, restart and roll back a Deployment. |
| Network | Services, TCP ports and Ingress objects. Install a controller separately if needed. The default K3s setup disables Traefik and ServiceLB. |
| Volumes | Persistent volume claims, status and requested storage class. Cluster deletion also removes its local data. |
| Helm | Releases and status. Install a reviewed OCI chart. Helm and guest kubectl are administrator tools, and a chart can create cluster-wide resources. |
| Events | Recent events in the selected namespace. Check here for scheduling, image or probe failures. |
| Topology | Follow ownership and matching Service selectors. The links come from resource definitions. They do not measure traffic. |

```sh
kiln k8s kubectl -n default dev -- get pods -o wide
kiln k8s helm -n default dev -- list
kiln k8s logs dev "$POD"
kiln k8s yaml dev deployments web
kiln k8s shell -n default dev "$POD"
kiln k8s scale dev --workload web --replicas 2 --yes
kiln k8s restart dev --workload web --yes
kiln k8s rollback dev --workload web --yes
```

Shell requires a terminal and a shell in the selected container. Rollback needs a previous revision. Treat YAML, logs and command output as potentially sensitive.

### Use kubectl on your Mac

Kiln adds a read-only context when an interactive cluster starts or when you open an existing ready cluster. CI guests and Docker engines are excluded. To opt out, uncheck registration under **Advanced** or create with `--no-kubectl`. You can reconnect later.

Open the context button in **Kubernetes** to check the exact file and copy the command. The default is `~/.kube/config`. A single KUBECONFIG path overrides it for that process. For a merged list, choose one file explicitly with **Choose File** or `infra create … --kubeconfig /absolute/path`. A terminal may use a different configuration from the app. Kiln leaves shell profiles alone and keeps a private backup beside an existing file.

```sh
kubectl --context kiln-dev get pods -A
kiln k8s containers dev
kiln k8s logs dev web-abc -n default -c worker --previous
```

The context name includes a suffix on collision. **Make Current** switches the default for clients using the displayed file. **Restore** switches back, or **Clear Current** returns to an unset default. If a different client edits the file, refresh before retrying.

A loopback relay carries TLS to the guest. Kiln issues short-lived credentials for discovery, resource inspection and logs. Use the guest administrator only when needed, for example `kiln k8s shell dev web-abc -n default -c web`. The guest CLI remains available if Mac registration fails.

Stopping closes the relay and keeps the entry for restart. **Disconnect** removes Kiln’s records and disables automatic registration. Deleting the cluster removes those records too. Restore your old default first if you want it active after deletion. Kiln refuses to overwrite manually edited records. Resolve conflicts in the displayed file and use **Repair Connection**.

### Stop and restore

Running machines share Kiln’s memory budget. The idle timer measures Kiln interaction. Background work inside a guest can run without resetting it. Choose `--idle 0` for manual stop when a long-running service must stay online. A stopped machine keeps its disk. The reported allocated bytes may include APFS blocks shared with the base. Use **Infrastructure → …** or the CLI with the exact ID from `infra list`.

```sh
kiln infra list
kiln infra stop dev
kiln infra checkpoint dev --id "$MACHINE_ID" --yes
kiln infra start dev
```

A new checkpoint replaces the previous one. Stop again before `kiln infra restore dev --id "$MACHINE_ID" --yes`. Restore replaces the current disk. To retire a machine, export data you need, stop it and run `kiln infra delete dev --id "$MACHINE_ID" --yes`. Delete removes the checkpoint too. Use the owning CI run to cancel or recover a CI machine.

## Data services

**Develop → Data services → Service templates** provides a private endpoint, platform check, health probe where available and optional named storage. Copy the recipe into Stacks. Other containers in the same stack reach it by service name. Ports stay private by default. The generated JSON is valid Compose input. Use environment grants in Kiln Secrets for any Keychain references.

```sh
kiln service list
kiln service template valkey --persistent
kiln service template postgres
```

The PostgreSQL template defaults to the Keychain reference `dev/postgres`. For a different reference, pass its name using the `--secret` option. Never put a database password on the command line.

Valkey is the suggested cache for new projects. Redis remains selectable. An app can use `redis://valkey:6379` in the same stack. A plain private template does not set up authentication unless the recipe specifies it. Review access before publishing a port. CI uses its own temporary credentials. For example, add this to a Linux-based pipeline.

```yaml
services:
  valkey:
    image: valkey/valkey:9-alpine
    port: 6379
```

Use the provided VALKEY_URL in the test process. Kiln also fills REDIS_URL for compatibility when there is no separate Redis service. Keep URLs containing credentials out of logs. Kubernetes Jobs use their own in-cluster dependencies.

## A cluster per CI check

Save this step in `.kiln-ci.yml`. If Kiln already has a saved plan, update that plan in Local CI as well. Preview it before execution.

```yaml
steps:
  - name: Service discovery
    platform: kubernetes
    when: full
    driver: kind
    versions: ["1.36", "1.37"]
    manifest: k8s/check.yaml
    job: verify
```

Create `k8s/check.yaml` with the following Job. For a local Helm chart, replace `manifest` with `chart: path/to/chart`. Kiln renders the chart inside the guest, creates the namespaced resources and waits for the named Job. Include dependencies as services and deployments in the chart or manifest. Never hardcode a target namespace.

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: verify
spec:
  backoffLimit: 0
  template:
    spec:
      restartPolicy: Never
      automountServiceAccountToken: false
      securityContext:
        runAsNonRoot: true
        runAsUser: 65534
        seccompProfile: {type: RuntimeDefault}
      containers:
        - name: probe
          image: alpine:3.22
          command: ["sh", "-ec", "nslookup kubernetes.default.svc.cluster.local"]
          securityContext:
            allowPrivilegeEscalation: false
            capabilities: {drop: ["ALL"]}
```

Use `kind` or `k3s` to create a fresh machine per version, in sequence. Kiln creates a restricted service account, limits resource types and counts, collects pod, Job and event summaries under the run's results directory and removes the machine even after a failed check. Confirm `cleaned` in the result. Use `kiln run recover RUN_ID --yes` for an interrupted run after inspecting the recorded owner.

**Reuse a running cluster only for code you trust.** In Infrastructure choose **Trust CI Project** and select the exact Git checkout. Set `driver: namespace` and `cluster: dev` in place of the driver and versions above. Omit memory and versions. Kiln creates and removes a temporary namespace, with restricted pod admission. A namespace shares the network and kernel with the cluster. It cannot isolate hostile code. Use **Revoke CI Project** or the matching command to remove future access.

```sh
kiln infra trust dev --path "$PWD" --yes
kiln infra trust dev --path "$PWD" --revoke --yes
```

Hybrid checks in Claude Code and Codex can run the same saved pipeline. Choose a single guest for an Isolated coding session. MCP profiles can opt in to the read-only `studio_buildpacks` and `studio_kubernetes` tools for project-scoped build and check history. Those tools expose neither the Docker socket nor cluster administration.

## Docker CLI and Testcontainers

Start with **Stacks → Docker migration** to review Compose compatibility. [Stacks](stacks.md) supports a subset of Compose. Back up databases with application-native tools, restore into fresh volumes and compare results before switching. The preview never imports Docker Desktop’s disk, volumes or credentials.

For projects that use the Docker API directly, provision a separate **Docker Engine** machine. It has an independent image store. The socket grants full control of that guest. Give access only to trusted clients. Leave it closed during ordinary Kiln work.

```sh
kiln infra create engine --driver docker --idle 30
kiln infra socket engine --yes --testcontainers
```

Keep the command running. Copy the first JSON line’s values into the environment of a second terminal for the test process. Set DOCKER_HOST to the returned Unix socket. For Testcontainers also set TESTCONTAINERS_HOST_OVERRIDE and TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE to the returned values. Run `docker version` with an existing client or launch your tests. The optional `--testcontainers` allows access from this Mac to published guest ports for the session. Omit it for API-only clients.

- The API uses a private local Unix socket. No unauthenticated TCP Docker listener is started. Kiln does not switch your global Docker context.
- Container bind paths refer to the guest filesystem. Mac directories are not transparently shared. Use streamed build contexts and named volumes.
- Press Control-C to close the socket and remove the temporary forwarding rule. Stop the machine after an abrupt session termination. Containers and volumes created through Docker can survive disconnects.
- Import a specific Kiln-built image with `kiln k8s load engine --image "$IMAGE"`. The native container library and guest Docker store remain separate.
