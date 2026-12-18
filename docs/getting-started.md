# Getting started with Kiln

Use **Help → Kiln Guide** in the app for the walkthrough that matches the screen you’re on. Search for a task, then use **Open** to jump to that tool. Opening a tool starts no jobs. **⌘K** searches tools and workloads, **⌘F** searches the current view where supported, and **⌘⇧A** opens VM Activity.

[First steps](#first-steps) · [VMs](#vms) · [Containers](#containers) · [Stacks](#stacks) · [Kubernetes](#kubernetes) · [CI](#ci) · [Agents](#agents) · [Develop](#develop) · [Quality](#quality) · [Manage](#manage)

**Shortcuts to common tasks** · [Test my working copy](#runs) · [Build an image](#builds) · [Find a build output](#artifacts) · [Use Codex or Claude](#agent-workspaces) · [Free up memory](#whats-running) · [Start a database](#data-services) · [Deploy locally](#kubernetes)

![Help opens to the current topic. Open CI Runs takes you to the app without submitting a job.](images/studio-guide.png)

## First steps

### Choose a first task

Kiln opens **What’s Running** on first launch and resumes the last workspace afterward. Click the Kiln logo or press **⇧⌘0** to see active work, recent projects and shortcuts. Use **⌘[** to go back. The question mark opens this guide.

Pick the smallest environment that can answer your question. A container runs a process, a VM boots an operating system and a stack connects several workloads.

1. For a first experiment, open **Containers**, select **Web server** and keep its port on this Mac. Start it and open the displayed address.
2. For a desktop, choose **VMs → Discover VMs**. Install a guest, then keep a clean version in **Image Library** if you’ll need fresh copies.
3. To test code you already have, go to **CI → Pipelines**. Add a trusted Git folder, review the checks and run **Quick Test**.
4. To test several services together, try **Stacks → Templates → Integration check** in a scratch folder.
5. To deploy an app, open **Kubernetes** (⌃⌘9), create a cluster and choose **Deploy Image**. Use **Containers → Builds** to build from source.

**Check** Open **Manage → What’s Running** when you finish. Stop the sample web server. Closing a window can leave workloads running.

[Installation and requirements](../README.md#get-started) · [Illustrated manual](guide.md) · [Keyboard shortcuts](workspace.md#find-your-tools)

### Activity

Use Activity when an install, clone or disk operation continues after its setup sheet closes.

1. Press **⌘⇧A** or click the clock in the toolbar. Check the current stage, elapsed time and any guests waiting for a macOS slot.
2. If every slot is busy, leave Kiln open. A queued operation can start when a slot becomes available. Check who owns a running VM before stopping it.
3. Enable **Notify when away** if you want a completion notification. For CI jobs use **CI → Overview** and for image builds use **Containers → Builds**.

**Check** Follow the completed operation back to the VM library. If the job failed, read the last stage and resolve the reported issue before retrying.

### Terminal and automation

Use the CLI to repeat a saved pipeline from a terminal, script or coding assistant.

1. Select a repository under **CI**. In its **… → Copy CLI Command** menu choose **Preview Full CI**. The copied command includes the bundled CLI path.
2. Run the preview at the trusted Git root. Check the platforms, services and access it requests. If the short command is on your PATH, the equivalent is `kiln --json ci plan --mode full`.
3. Run `kiln --json ci run --mode full --detach` when ready. Use the returned ID with `kiln --json run wait ID` and `kiln run logs ID`.

**Check** A run ID only confirms submission. Check the final status and the cleaned flag. For automation, pin the reviewed plan digest with `--expect`.

[CLI setup, commands and exit codes](cli.md)

## VMs

### Local VMs

Use a VM for a desktop, OS integration tests or software that needs its own kernel. Local VMs includes ordinary machines, clones and protected bases.

1. Choose **New VM** for an installer or **Import** for a Tart archive. Use **Virtualize** for macOS or ARM Linux. **Emulate** boots a whole Intel PC with QEMU and is slower.
2. Select a machine to inspect it. Use **Start** for a stopped guest, **Resume** for a suspended one and **Connect** for a running one.
3. For a protected base, choose **Clone** instead. Give the copy a name that describes its purpose, such as “Browser QA”.

**Check** The running badge tells you the machine booted. Wait for the OS to finish starting before connecting to an application in the guest.

![Local VM gallery](images/gallery-light.png)

### Discover VMs

Start here for a macOS restore image, a Linux installer or a prepared Tart image. A Linux container image cannot boot as a VM.

1. Choose a macOS IPSW or an ARM64 Linux ISO that your Mac supports. For Ubuntu choose **Quick Install** and select Desktop for a GUI or Server for a headless guest.
2. Choose **Clean** for a minimal setup, **Developer** for tools or **CI Runner** for automated checks. Review the account, disk, memory, SSH and login choices.
3. Start the installation. Follow **Activity** while Kiln works. Wait for the installed OS to boot from its disk before using Software Updater.

**Check** Reboot once and verify that the guest returns to its login screen or desktop. If it boots the installer again, inspect the attached media under **Devices**.

[Installer sources and compatibility](discover.md) · [Prepare a CI image](ci-images.md)

### VM settings and sharing

Choose a VM to inspect its configuration. Use a test copy when changing hardware, guest access or disks.

1. Check **Overview** for the OS, capacity, guest login and clone origin. Use **General** for identity and **Hardware** for CPU and memory. Shut down before changing settings that require it.
2. Use **Storage** for the virtual disk and **Devices** for installer media. Expanding the disk alone may leave the guest filesystem unchanged.
3. In **Network**, forward only the ports you need. In **Sharing**, choose a narrow folder and start read-only. A writable share changes the real Mac files.
4. Use **Clipboard** to check live integration. Use **Paste as Keystrokes** only after checking the focused window. For a document, use **Paste Files** or **Send File**.

**Check** Open a sample file inside the guest. If a saved setting has no effect, compare the current launch flags and guest support, then restart the guest if prompted.

[Connections, guest sign-in and clipboard](connections-and-guest-login.md)

### Image Library

Protect a known-good VM as a Golden Image. Use it to make repeatable test machines without publishing the disk.

1. Remove personal accounts, secrets and installer media from a dedicated standalone machine. Shut it down and choose **Promote VM**. Review the recovery copy and version.
2. Check the protected version in **Image Library**. Choose **Check CI readiness** before using it as a test base. Readiness covers guest tools, not your project’s SDKs.
3. Choose **Clone** for everyday work. To update the base, create a maintenance clone, update it, test it and promote the result as a new version.
4. Expand the version history before retiring a version. Check dependent clones, recovery copies and project references before confirming any deletion.

**Check** The protected version stays stopped. Start a separate clone to verify it. Publishing is optional for an ordinary APFS clone.

![Protected bases, versions and readiness](images/image-library.png)

[Golden Image maintenance and recovery](golden-images.md)

### Clones

Use an independent clone to try a risky change while sharing unchanged disk blocks on APFS. Use a Linked Clone only when you want a disk that depends on a backing image.

1. In **Image Library**, choose **Clone** on the intended version. Keep the independent default. Review inherited access before creating the copy.
2. Open **Clones** to find the copy under its source. Start the copy and verify its identity before making changes.
3. For a supported Golden clone, shut down and open **Checkpoints & Reset**. Save a named checkpoint before an upgrade. Roll back to it or reset to the recorded base version when appropriate.

**Check** A rollback affects the guest disk. Copies in shared Mac folders stay changed. Keep backing data for Linked Clones until you have converted or removed every dependent disk.

[Clone storage and conversion](storage.md) · [Versions and reset](golden-images.md#checkpoints-and-reset)

### Favorites

Use Favorites to keep daily machines close even when the library fills up with test clones.

1. In **Local VMs**, click the star beside a machine.
2. Open **Favorites** and select it. Use the star again to remove the shortcut.

**Check** The machine still appears in Local VMs after you unstar it. Its disk and running state stay unchanged.

### Running

Find a running desktop or check why a macOS boot is waiting for capacity.

1. Select **Running** and check the machine name and owner. A CI clone may belong to a live job.
2. Choose **Connect** to resume work. Shut down your own idle guest from its OS. Manage automated jobs from their run page.

**Check** A stopped guest leaves this filter. Use **Activity** for macOS slots and **Manage → What’s Running** for containers and jobs too.

### Storage

Use Storage to explain disk growth before removing data. Guest capacity, allocated bytes and space you can actually reclaim differ.

1. Choose **Scan storage**. Compare exclusive and shared space, then check **Dependencies** before touching a base, backing image or cache.
2. On a stopped test VM choose **Review** and **Analyze** when available. Read the scratch-space requirement and protect important data first.
3. Use **Reclaim Space** only for an eligible disk. Review old installers and unused registry data separately. Use **Policies** to reserve free space for CI.

**Check** Rescan and compare host free space. Shared blocks may remain allocated to other disks. A smaller host footprint can leave guest capacity unchanged.

[Disk formats, cleanup and safeguards](storage.md)

## Containers

### Containers

Run one Linux service on this Mac. Use a saved container for a persistent development service and a CI step for a disposable test.

1. Choose **New Container → Use preset → Web server**. Pick ARM64 for native images or AMD64 for a compatible Intel image with Rosetta.
2. In **Ports & folders**, map a free Mac port such as 8080 to guest port 80. Keep it local. To serve your own files, mount a site folder read-only at `/usr/share/nginx/html`.
3. Choose **Create & Start**. Open the address, reload the page and look for a GET request in **Logs**. **Terminal** opens a guest shell.

**Check** Stop the server and reload the address. The private disk remains for the next start. Deleting the container removes that disk and logs, while mounted Mac files stay in place.

![A running container and its logs](images/containers.png)

[Container commands and storage](containers.md)

### Container images

Pull a reusable OCI image from a public registry or inspect a local build. The image supplies the starting filesystem for new containers.

1. Open **Containers → Container images**. Enter a repository such as `alpine` and choose **Browse Tags**, or enter `alpine:3.22` directly.
2. Select the architecture and choose **Pull Image**. Check the local row for its digest and platform.
3. Choose **Run** on that version to configure a new container. For a replacement, review the new configuration and mounts before switching.

**Check** Pulling a newer tag leaves existing container disks on their pinned layers. Create a new container to exercise the new version.

[Browse tags and run an Intel image](containers.md)

### Builds

Turn a Git project into a local Linux image without Docker Desktop. Kiln runs the build in a disposable Linux VM.

1. Choose **Build Image**. Set up the **Docker Buildx** Golden Image on first use. Choose a trusted checkout or clone a public HTTPS repository.
2. Under **Source**, select Buildpacks, a Dockerfile, Compose service, tracked script or Bash recipe. Set a tag and platform. In **Builder**, check memory, disk and cache policy.
3. In **Inputs**, attach only required ignored files or Keychain references. In **Output**, choose a Trivy scan or OCI export as needed. Registry publishing requires a separate decision.
4. Use **Save Profile** to name the configuration. Review the file `kiln.build.yaml` before committing it. Choose **Review Build**, confirm and follow the job in history.
5. Select a successful local build and choose **Deploy** to carry its exact image into Kubernetes. Start or create a compatible cluster, check the namespace and choose **Deploy Image**. Confirm the app’s listening port.

**Check** Look for a local image reference and cleanup status. **Rebuild** reads the current checkout. **Clear Layers** removes reusable project layers while leaving finished images in place.

![The Source tab with a saved dev profile, a local tag and the Review Build action](images/build-profile.png)

For a Node project without a Dockerfile, try **Buildpacks → paketo-node**. Choose Quick or Full CI, then pick a destination in **After build**. Trivy findings can block deployment while keeping the image for inspection.

[Build profiles and automation](image-builder.md) · [Step-by-step deployment](cloud-native.md#first-run)

## Stacks

### Stacks

Launch a group of services from a Compose file. Add a Tart guest when an integration check needs a real operating system alongside its services.

1. Choose **Open project** and select a trusted folder. Pick the Compose file, profiles and branch, then choose **Preview**. Use **Templates** if you have no file.
2. Check workloads, startup dependencies, writable mounts, grants, ports, memory and idle timeout. Review any build request separately. Only enable LAN access for a service you intend to share.
3. Choose **Start stack** and confirm. Inspect service logs, open the published address or connect to the disposable VM.
4. Choose **Stop** after your test. A stack with an exit service can finish automatically. Snapshot named volumes first if you need a recovery point.

**Check** Inspect the exit service and cleanup status. Stopping removes disposable guest disks. Named volumes and changes to writable host folders can survive.

[Compose support, VM extensions and lifecycle](stacks.md)

### Development Kits

Turn an existing project into a reusable stack recipe with the runtime and services it needs.

1. Choose **Analyze project** and point Kiln at a trusted checkout. Confirm the detected runtime, command, port and data services.
2. Select any test VM or skill profile you need. Review mounts, package sharing and MCP access. Leave unnecessary access off.
3. Select **Review recipe**, read the generated YAML and choose **Save new kit & preview**. Review the stack plan before starting guests.

**Check** Look for `kiln-kit.yaml` in the folder. Review its diff for local paths and private details before sharing. Use **Open existing kit** to reuse it.

### Templates

Try a small working Compose recipe before adapting it to a real application.

1. Choose **Integration check → Use** and select a scratch directory without an existing compose.yaml. For a custom layout, choose **Build visually**.
2. Review the web server and test client in the editor. Choose **Save and preview**. Check that the plan stops the guests when the test client finishes.
3. Start the stack and open the check service’s logs. Try **Mac + web server** later if you have a suitable stopped Tart base.

**Check** Look for a successful service exit and cleanup. Keep the generated Compose file if you want to rerun the experiment.

![Stack recipes including the Integration check](images/stack-templates.png)

[Stack examples and supported keys](stacks.md)

### Docker migration

Preview whether a Compose project can use Kiln and identify data that needs a separate transfer.

1. Select **Review Compose Project** and choose a trusted folder. Review ports, mounts, architectures, build steps and any unsupported fields.
2. Rebuild or pull your images, then test on new volumes. Transfer databases with their own backup and restore tools before switching applications.

**Check** Compare app results and database contents before retiring the previous engine.

## Kubernetes

### Workloads

Run Kubernetes on your Mac without changing the default kubectl context. K3s suits ongoing development. kind runs a Kubernetes node in Docker inside the guest.

1. Choose **New Cluster**. Pick a Kubernetes version and enable Intel apps only when needed. The first start downloads verified tools.
2. Select a namespace and choose **Deploy Image** to load a local build. Match the application port and wait for readiness. Kiln creates a Deployment and Service.
3. Expand a workload and a pod to inspect one container. Use the pod menu for logs, YAML or a shell. Choose **Network** to forward a service to a temporary Mac loopback port. Keep the terminal open while testing.
4. Open **kubectl access** to copy a read-only command for this Mac. Kiln registers interactive clusters automatically unless you turn it off in **Advanced**. Choose **Make Current** only to change the default for clients using that file. Use **Restore** to switch back.
5. Check unhealthy pods first in **Workloads** and open **Logs**. Choose **Trace route** from a matching workload or Service to open **Topology**. Follow the **Service map** from an Ingress through a Service to individual pods. Use the connection picker for another rule or port. A dashed line marks an excluded or missing endpoint. Select a pod to see its readiness, latest warning and logs. Click a container to inspect it. Use the namespace shortcut to switch between `kube-system` and the previous application namespace. Refresh to load the latest snapshot.
6. Check workload relationships in **Topology**. Inspect storage in **Volumes**, manage charts in **Helm** and look at **Events** to diagnose failures.

**Check** The workload shows ready replicas. The forwarded address responds until the foreground process ends. [CLI examples, cluster lifecycle and troubleshooting](cloud-native.md#inspect-and-operate-a-cluster).

### Containers

Inspect the individual containers inside Kubernetes pods. The separate Containers workspace manages standalone containers.

1. Select a cluster. Choose **Apps**, **System** or **Issues** and search by pod, image or container name. Use the settings menu to group more namespaces with kube-system.
2. Select a container. Check **Details** for readiness, the last exit and memory usage. An em dash means there is no sample. Turn on **Show completed init containers** for setup steps.
3. Open **Logs** to read the selected container’s output. Choose **Previous instance** after a restart. Check **Events** for pod failures. **Terminal** offers a scoped log command and an interactive guest administrator shell for running containers.

**Check** The selected pod and namespace match your workload. A Ready cluster can still have failing containers. If the snapshot is stale, reconnect before opening a shell.

### Network

Find a cluster service and reach it from your Mac. Use Manage → Network & Ports for VM and container ports.

1. Select your cluster and namespace. Find the Service and confirm its TCP port.
2. Open the Service menu and choose **Open in Browser** for HTTP or **Forward** for a local client. Leave Terminal open during the session.

**Check** Load the page or call its API. Press Control-C in Terminal to close the loopback port.

### Volumes

Check the persistent storage requested by applications in this namespace.

1. Select the cluster and namespace that own the application. Filter by claim name.
2. Check the claim state and inspect its YAML before replacing storage or deleting a cluster.

**Check** A bound claim has storage. Back up needed data before deleting the guest.

### Helm

Review installed releases and install trusted charts.

1. Choose the destination cluster and namespace. Search by release, chart or status.
2. Use **Install Chart** with a release name and trusted OCI chart reference. A chart can change resources outside this namespace.

**Check** Confirm the release status, then check the pods in Workloads.

### Events

Look for scheduling, image pull and startup errors.

1. Select the namespace where the pod is failing and review recent warnings.
2. Search for the affected resource or error, then open Workloads to inspect the pod logs.

**Check** After fixing the cause, refresh with **⌘R** and confirm the workload is ready. Old warnings can remain visible.

### Topology

Trace a request from a Service to the pods behind it.

1. Select the application namespace. Locate the Service and follow its relationships to the pods.
2. Find the ReplicaSet and Deployment for those pods. Clear the search to see neighbors with other names.

**Check** Compare the related pods with the ready replicas in Workloads before forwarding a service.

## CI

### Overview

See jobs from the app, Terminal and coding agents together. Open CI with ⌃⌘3. The badge counts in-progress jobs, including queued requests.

1. Choose a repository or **All projects**. Your selection follows you into Runs, Verify, Develop and Agents. If there is no selected repository, choose one before taking a project action. Search for a checkout, job, branch or commit. Live work appears above completed runs. Kiln gives each local pipeline a queue ticket before preparing its source. The local runner takes tickets in order, even if a later snapshot finishes first. Cancelling a waiting job releases its position. Resource limits and cleanup checks still apply.
2. Select a job to see its checkout, ordered steps, guest details and console. A one-off check uses the name its caller supplied. New local clones can show the source repository alongside the temporary folder. This grouping does not give the clone access to the original pipeline or its grants.
3. Check the Trivy label. **No Kiln scan** means Kiln has no managed scan scheduled for that run. A custom script can invoke additional tools. Open **Run CI** to preview a configured test for a specific repository.

**Check** Compare the path and commit with the work you expected. The recent trend includes up to 30 passed or failed results, with elapsed time from submission through cleanup.

### Affected checks

Run the checks that cover your changes before a full verification.

1. Open **CI → Pipelines → Edit Pipeline**. Set **Affected paths** on independent checks to comma-separated files or directories relative to the repository root. Include every shared dependency. Leave the field empty to always include the check. For example, these checks share a directory of contracts.

```yaml
steps:
  - name: Web
    paths: [web, contracts]
    image: node:22-bookworm
    run: cd web && npm ci && npm test
  - name: API
    paths: [api, contracts]
    image: python:3.13-bookworm
    run: python -m unittest discover -s api
```

2. Choose **CI → Overview → Run CI → Affected checks**. Review included and omitted checks before starting. Kiln compares your checkout to the merge base with local main or master, using the previous commit on that branch itself. It considers committed edits, local changes, deletions and non-ignored new files. Paths match exact files and entire directory trees, without wildcards. Changes to the pipeline, unmapped files, missing baselines or no changes keep all Full CI checks. Configured scans, Kubernetes jobs and stack checks stay in the plan.

3. For automation, preview with `kiln --json ci plan --mode affected` and pass its digest to `kiln --json ci run --mode affected --expect DIGEST`. This is a separate mode for fast feedback. Run Full CI for final verification. Existing Quick, Full, Verify and Release coverage stays unchanged.

**Check** Review any omitted checks. If the selection misses a dependency, choose **Review Full CI** and update the path rules.

### Insights

Compare reliability and time across your projects.

1. Open **CI → Insights** for the last 7, 30 or 90 days across all retained local projects. Compare completed run counts, pass rates, elapsed time and average pre-start wait. The chart shows days with activity. Wait uses only jobs with recorded admission times. Cancelled jobs, live environments and readiness probes are excluded. Package Library reports cumulative download bytes avoided, including repeated hits.

2. Select a project to see its activity. Runs show their source, trigger and branch when available. With `kiln ci run`, pass `--reason edit`, `retry`, `pre-push`, `pre-merge` or `manual` to record the purpose. Kiln recognizes the native app, Codex and Claude environment hints, and managed workspaces. Session tags are short hashes of available session identifiers or a managed run ID prefix. A CLI without a recognizable hint appears as CLI. Labels are informational and grant no privileges. Use `kiln --json run insights --days 7` for a local report.

3. In **CI → Failures**, use **Compare logs** to inspect mixed results when a failed check also passed with matching source, project, mode, step, runtime and recorded plan digest. This is a lead for investigation. Use **Record fix** to remember what worked on this Mac. A new occurrence reopens the group with the saved note. Keep secrets out of notes. To delete one, clear it in **Edit fix** and choose **Remove note**.

**Check** Confirm the date range and the count of timed runs before comparing waits. The Package Library counters cover all time.

### Remote Dashboard

Follow local CI on a phone or another computer. Sharing starts off and ends when Kiln quits. Use a trusted private Wi-Fi or Ethernet network.

1. Click the Wi-Fi icon in **CI → Overview**, or open **Kiln → Settings → Remote Dashboard**. Select the Mac’s IP address on the same network as your phone and click **Start sharing**. Kiln listens on that private IPv4 address only, on TCP port 8484. Allow local network access if macOS asks.
2. Scan the QR code or open the displayed HTTPS address. If the Mac’s `.local` name doesn’t resolve, use the numeric address. Guest Wi-Fi can block connections between devices.
3. Kiln creates a local certificate. If your browser warns that it is self-signed, compare the SHA-256 certificate fingerprint with the one on the Mac before pairing. If you can’t verify the match, stop. Kiln doesn't install a trusted certificate authority.
4. Enter the eight-digit code from the Mac. A code works once and expires after five minutes or six incorrect attempts. Use **New pairing code** for another device. Each browser session lasts up to 12 hours. Use **Add to Home Screen** where available. If that shortcut opens a separate browser session, pair again.
5. Click **Stop sharing** on the Mac to revoke all sessions. Closing Settings leaves sharing active. If the selected address changes, start sharing again.

The view refreshes every five seconds while visible. It shows project and step names, execution environments, service names, scan counts, queue positions, recent results and Mac health. CI guests count the owned VM and container identifiers reported by active jobs. Memory includes active, wired and compressed pages. Leave sharing off if names could reveal private information. The viewer cannot access the console or change jobs.

Queue positions include other projects. Estimated starts use the median of up to five recent successful runs for the same project and mode. Kiln omits estimates when fewer than two comparable runs are available, a preceding job is unpredictable or the current run exceeds its estimate.

### Runs

For Kubernetes tests choose the Kubernetes step, provide a relative manifest or chart path and identify the Job. Start with disposable kind. Use the [working example and access guide](cloud-native.md#a-cluster-per-ci-check) to test multiple versions or enable a trusted project.

Test your working copy before pushing. A local run uses a disposable copy of tracked and non-ignored files. Its commands can reach the network and use explicitly granted credentials. You can leave the GitHub runner off.

1. Choose **CI → Add Project**. Select the root of a trusted Git repository with at least one commit. Check the detected commands, file paths and images. Review the generated proposal and choose **Create .kiln-ci.yml**. VM base choices stay on this Mac.
2. Under **Repositories**, choose the project. Open **Runs → All projects** for history across repositories. Choose **Edit Pipeline** to keep the current checks. For a fresh proposal use **… → Regenerate from project**. Review the changes before replacing a saved pipeline.
3. Use a Linux container for portable unit tests. Use a Linux VM for system services or a macOS VM for Xcode. For a VM step, select a clean, stopped base that passed **Check CI readiness**.
4. Choose **Quick Test**. Check the branch, path, ordered guests, scan policy, services and secret names. Select **Start Quick Test**. Select the run to follow the console and inspect each step.
5. Use **Full CI** before a push. It adds the Full steps. **Release Test** adds configured release commands, which may have side effects. Read them before running. **Scan** runs Trivy separately.

**Check** Look for the test outcome and **Cleaned**. On failure, open **Investigate failure** in the run. Compare it with the previous pass, inspect the log or choose **Retry current checkout**. Use **Replay failed snapshot** for saved source and **Bisect** for eligible revisions. **Back** returns to the filtered list. If cleanup failed, check the workload owner before **Retry cleanup**. A local pass does not change GitHub checks.

![Selected repository, test actions and console](images/local-ci.png)

#### Check service connections

**CI → Overview** shows the test guest, service containers and TCP ports of a running job. When the queue clears, Kiln keeps the last run with services in view. Select a step to see its network or a service to read its log. For any recorded run, use **Runs → Service connections**. Older jobs can lack port numbers or logs.

Add external dependencies through **Pipelines → Edit Pipeline → Add service**. Each gets a disposable container, even if the test runs in a VM. Turn off **Connect disposable services** for steps that do not need them. Kiln starts the services at the first connected step and removes them after the run, including failures and cancellations. Check the cleanup result before retrying.

#### Run tests with a disposable database

Open **CI → Pipelines → Edit Pipeline → Add service → PostgreSQL**. Choose PostgreSQL 16 or 17, with pgvector if needed. The service starts before the first step that uses it. Connect with the supplied `PGHOST`, `PGPORT`, `PGDATABASE`, `PGUSER` and `PGPASSWORD`. Leave the server installation out of the test script. Select the run to see the service image and container ID. Kiln removes the database after the run.

For a one-off check from Terminal or a coding agent, use [ci exec with a service](cli.md).

#### Try a pipeline that produces a report

In a scratch Git repository containing a committed README.md, save this as `.kiln-ci.yml` at the root before adding the folder. Kiln reads this file again for each new run. Keep existing project settings unless you mean to replace them.

```yaml
steps:
  - name: Check the README
    image: alpine:3.22
    run: |
      test -s README.md
      mkdir -p reports
      wc -c README.md > reports/readme-size.txt
artifacts:
  - reports/readme-size.txt
```

Run **Quick Test → Start Quick Test**. Choose **Browse artifacts** on the finished run, then **Reveal** beside `readme-size.txt`. The number is the size of the file in the guest. To try a failure, empty the scratch README locally without committing, rerun and inspect the failed check. Restore its contents before continuing.

[Pipeline file names and upgrades](local-ci.md#pipeline-files-and-upgrades) · [Pipeline syntax and policies](local-ci.md) · [VM prerequisites](ci-images.md) · [Run from a terminal](cli.md)

### Failures

Find recurring problems across all retained runs, including runs older than the current Runs list.

1. Search for a project, step, commit or run ID. Expand a group to compare occurrences. Use **Latest log** or open a specific log tail to check the cause. Categories are clues from run metadata and known log messages.
2. Choose **Copy summary** to collect job details and run IDs without console text. Use **Mark reviewed** to move a group out of Open on this Mac. A new occurrence brings it back. **Reopen** restores it manually.
3. Choose **Delays** for waits of at least five minutes, including queued and successful jobs. Time before start includes source preparation. Older records use the first recorded step start.

**Check** Reviewing preserves logs and results. Deleting run history also removes its occurrences here.

### Pipelines

Review the checks and automatic scan policy saved for each repository.

1. Open **CI → Pipelines** and find the checkout by name or path. Choose **Edit Pipeline** to review the saved commands and guest settings. Counts include earlier stages. The cache status shows whether Mac sharing is available for eligible steps. Configure sharing in **Manage → Package Library**.
2. Use **Run CI** to preview a test. Quick runs quick checks. Full includes quick and full checks. Release adds release checks. A configured Trivy scan runs first for Full and Release.
3. Open **Overview** or **Runs** to follow execution. For a failed saved pipeline, use **Resolve** to investigate or preview a retry on the current checkout. Rerun a one-off script from its original caller.

**Check** The preview shows the intended repository and steps. A one-off check does not overwrite the saved pipeline.

### Checkpoints

Capture project source and its test plan before a dependency update. VM checkpoints save a different thing, the state of a guest disk.

1. Select the repository. Review the files for sensitive material and choose **Save checkpoint**.
2. Choose **Run CI** on the saved entry to test that copy. Use **Export copy** to recover files in a separate folder.
3. Compare the exported folder with your current checkout before copying changes back.

**Check** Your working directory stays in place. For a failing job, automatic replay also requires an available retained snapshot. Review retention under **Manage → Resources**.

### Artifacts

Find a report, screenshot or installer from a past job on this Mac. This is a file browser for run results. Use Package Library for dependency downloads and Container images for runnable images.

1. Select a repository and search for a filename, commit or run ID. To start from a single completed job instead, choose **Browse artifacts** on that job.
2. Sort by size or date. Choose **Reveal** to see a file in Finder or **Run** to return to its job. Clear the run filter to compare builds.
3. For missing output, check the pipeline’s `artifacts` paths relative to the guest working directory. Open **Results** for the complete folder. The browser indexes up to 250 files per run.

**Check** Open the report and verify its source run before sharing. Review logs and exported evidence for sensitive data.

![Artifacts with filename, run and reveal actions](images/artifacts.png)

[What the artifact browser stores](guide.md#find-a-build-output)

### GitHub Runners

Use this optional controller when a GitHub Actions workflow should send a matching job to your Mac. For tests you start yourself, use Local CI.

1. Open **GitHub Runners** and inspect the current status and allowed repositories. Leave it off if all you need is a local test.
2. For an authorized private repository, review the workflow, labels, clean base and concurrency. Save the allowlist and install the controller. Installation and starting the service are separate actions.
3. Only enable monitoring once you intend to accept matching jobs. The controller can continue after Kiln quits. Wait for active work to finish before stopping it.

**Check** An idle controller should have no worker VM. After a job, check its result on GitHub. “Recycled” means Kiln removed the worker.

[Runner configuration and trust boundaries](runner.md)

## Agents

### AI settings

Choose **Kiln → Settings…** (⌘,) or the gear beside the Kiln logo. The **AI** page works even before you add a project.

- **Subscriptions** checks Codex and Claude Code independently. **Signed in** means the CLI reports a subscription login. **Chat connected** means Kiln’s tools and skills are set up. Ask Kiln only needs the login. **Recheck** refreshes status without sending a question. **Connect** and **Update** ask for confirmation before changing chat setup.
- **Ask Kiln and chat commands** sets the provider for new questions and the initial command examples in Agent workspaces. Kiln keeps your previous Ask Kiln choice when available, then uses your previous chat choice, then Codex. A switch inside a question or the chat examples leaves this default unchanged.
- **Kiln Verify reviewer** sets the global review policy independently. Use **Quality → Kiln Verify → Settings** for project overrides and review triggers. Author identifies who wrote the changes.
- **Ask Kiln privacy** lets you turn off sending while keeping local previews. CI and Kubernetes log tails start off and can be enabled separately. Log choices apply to new questions. Every send requires preview and confirmation. These controls apply only to Ask Kiln. They do not stop active requests, agent workspaces or configured verification reviews.

### Ask Kiln

Use the sparkle button beside the information you want to understand. Each question starts with a fresh snapshot.

- **CI → Failures** or a failed run → **Explain failure** compares the failed steps with a previous pass for that project and mode, when available. Select **Include log tail** to add a console excerpt.
- **CI → Pipelines → Optimize pipeline** includes ordered step names, environments, images, service usage, cache and Trivy policy. Kiln leaves out script bodies, secret lists and environment values.
- **Security → Explain finding** shares the Trivy rule, severity, package and versions. It leaves out target paths and risk notes.
- **Kubernetes → Containers → Diagnose container** includes status, restart history and recent pod events. For a failing container with restarts, Kiln offers the previous instance’s logs. Use the Logs tab to choose the current instance or turn off the excerpt before review.
- **What’s Running → Ask Kiln** uses the current list, including search filters. Memory budgets can overlap and differ from actual memory use.

Use the default provider or choose Codex or Claude Code for this question. **Review request** prepares a local preview. Check it carefully for sensitive names, messages and credentials that automatic filtering missed. Use **Back** to revise or **Cancel** to share nothing.

**Send** uses your chosen CLI’s signed-in subscription and its usage limits. If needed, sign in from Terminal with `codex login` or `claude auth login`. Kiln sends the reviewed text in a restricted session outside your project. It does not switch clients, fall back to an API key, or apply suggestions. Verify the answer before acting. Copy it before closing the sheet if you want to keep it.

### Agent workspaces

Connect a signed-in Codex or Claude Code client to Kiln. Start work from your chat and use this screen to follow jobs or review patches.

1. Sign into your chosen CLI on the Mac. Select it here, choose **Connect** and review the integration changes. Start a fresh chat in a trusted Git checkout.
2. Try `$kiln-hybrid add a test for the empty input case` in Codex or `/kiln-hybrid add a test for the empty input case` in Claude Code. A first launch can register a detected pipeline automatically.
3. Choose Hybrid for checkout edits with guest checks. Use Isolated for a disposable workspace and a proposed patch. Local uses host tools and permissions without automatic CI.
4. Look for a run ID. Follow the task and review any proposed changes before applying or discarding them. Inspect your Git diff after work in the checkout.

**Check** A copied prompt or preview alone starts nothing. If you see no ID, use **Recheck**, confirm sign-in and reopen the chat after connecting.

![Client connection and example commands](images/agent-workspaces.png)

[Skill commands and authentication](agent-workspaces.md)

### Skill Library

Give a project a reviewed set of task instructions without installing every skill on every guest.

1. Browse a catalog such as Anthropic, OpenAI or Chainguard, or inspect a local skill folder. Check its source, instructions and scripts.
2. Choose **Save reviewed revision**, create a profile, select the skills and save it. Test the mount before running any scripts.
3. Assign the profile to the intended target or export a copy. Use the connection instructions for the guest and client.

**Check** Verify the skill is discoverable in a fresh client session. Inspect changes before accepting a new revision. Revoke access when the assignment ends.

### MCP tools

Enable **Buildpacks** and **Kubernetes** in the appropriate tool profile for project-scoped build and CI results. The tools expose summaries only.

Offer a small set of callable tools to an agent or guest with a compatible Model Context Protocol client. A skill gives instructions. An MCP profile authorizes operations.

1. Under **Servers**, review the built-in tools or add a trusted server and test the connection.
2. Create a profile, enable only the required tools and choose the recipients under **Assign access**. Review the list and save the profile.
3. Open **Connect**. Test access on this Mac, then follow the guest instructions in the intended VM or container. Keep connection credentials private.

**Check** List the available tools from that client. Confirm the intended tools appear and unrelated ones are absent. Remove the assignment when finished.

[Guest connection, external servers and trust](developer-lab.md#give-a-workload-a-small-set-of-tools)

## Develop

### Environments

Run your application with temporary development services while you exercise a feature in a browser.

1. Select a project. Copy the template into `.kiln.yml` at its root. Set your image, startup command, port and optional services. Bind the server to `0.0.0.0` inside the guest.
2. Keep network access on **This Mac only** for a first run. Choose **Launch environment**. Review the plan and open the generated address when the app is ready.
3. Use **Observe** for traffic or **Data services** for the database. Relaunch to include later checkout edits. Choose **Stop and clean up** when finished.

**Check** Confirm a request reaches your application. If it fails, compare the configured port with the server’s listening port and inspect the startup log.

[Example environment file](studio-verify.md#development-environments)

### Branch environments

Preview two branches side by side without sharing their app or database containers.

1. Save the environment recipe as `.kiln.yml` in a registered project. Check out a named Git branch and choose **Develop → Environments → Launch current branch**. Each launch snapshots the checkout, including non-ignored local edits. The app and its service containers belong to that run. The gateway uses a branch-specific localhost name and a dynamic port. Only enable LAN sharing for a trusted network.

2. Switch branches and launch again to keep both snapshots running. Use the environment picker to target an app, terminal, logs or database. One environment per branch can run in each checkout, alongside the regular project environment. Multiple environments count against the same guest memory budget.

3. Review the cleanup policy. A clean branch ahead of local main or master retires when its launch commit becomes an ancestor of that local branch. Squash merges and remote-only merges may require **Stop and clean up** or idle expiry. Dirty snapshots use idle expiry or manual stop. Kiln leaves Git branches and checkout files untouched.

4. From a registered checkout, run `kiln --json environment up` in the foreground. In another terminal, `kiln --json environment list` shows the URLs and IDs. Stop your own environment with `kiln --json run cancel ID --yes`.

**Check** Confirm that each branch serves its own content on a different local port. After cleanup the retired URL should stop responding.

### Data services

Start in **Service templates**. Select an image, check its platform, and copy the endpoint. Where supported, select a named volume or provide a Keychain reference. Choose **Copy Stack Recipe**, paste it into the Stacks editor and preview it. Valkey is suggested for a new cache. Redis remains available. [Connect from the app or CI](cloud-native.md#data-services).

Inspect a development PostgreSQL database or return it to a known state between tests.

1. Launch a project environment with a postgres service. Check the project and running environment before doing anything to the data. This screen requires libpq on the Mac.
2. Choose **List tables** or run a read-only query such as `SELECT current_database()`. Use **Snapshot** before a destructive experiment.
3. To restore test data, select the snapshot and review the target. Use a fresh PostgreSQL guest for the restore. Conflicts roll back the import.

**Check** Rerun the same query or test and compare the result. Keep any required dump before cleaning up the environment.

### Developer lab

Use the lab to connect a symptom in the browser to a specific request, dependency or failed test.

1. Set up a project under **Environments**. Use **Gateway** for a predictable address and **Mock** for an external API you want to simulate.
2. Launch the environment. In **Observe**, exercise one request and inspect its status and duration.
3. If the problem is a failed pipeline, switch to **Detective** and select that failure. Save or discard draft settings before changing projects.

**Check** Reproduce one problem at a time. When a mock response changes, repeat the same request and compare the resulting events.

[Walk through a simulated payment failure](developer-lab.md)

### Observe

See request timing, errors, guest memory and the latest app output while an environment runs.

1. Open the environment’s gateway address and perform one action, such as loading a product page.
2. Find the corresponding event in the timeline. Select its trace ID to isolate related events. Use **All events** to remove that filter.
3. Compare the HTTP status and duration with the app log. Configure telemetry in Gateway before the next launch if you need application spans.

**Check** Use the gateway address when checking request events. Direct connections to another port can bypass it. Keep secrets out of app logs.

![Observe with a request timeline](images/lab.png)

### Detective

Investigate a failed local check by comparing it with the last passing result.

1. Choose a failed pipeline. Inspect the failing step, exit status, changes and previous good revision. Open **View run** for the console.
2. If a source snapshot is available, choose **Replay failed snapshot** to rerun that saved check in a guest.
3. For an eligible history, review the trusted revisions and command before **Bisect**. The search runs code from earlier commits.

**Check** Verify the candidate change with a fresh run. A changed lockfile or an intermittent failure is a clue, not proof of cause.

### Mock

Simulate an unavailable or slow HTTP dependency without sending requests to the real service.

1. Choose **Add route** and set POST with path `/api/payment`. Use **Unavailable** for a 503 response and set a delay for the timeout case. Save changes.
2. Launch the environment with that route configured. Point the guest’s test client at `$STUDIO_MOCK_URL/api/payment` and use synthetic data.
3. Try the request. Change the response to **Success**, save and repeat the request.

**Check** Compare both requests in Observe. An unexpected 404 usually means the HTTP method or exact path differs from the saved route.

### Gateway

Give your app a stable local address across restarts and optionally receive traces.

1. Choose an alias such as `storefront`. Pick port 0 for an available port or an unused fixed port such as 8180.
2. Enable telemetry only if needed. Save changes and relaunch the environment for routing changes to take effect.
3. Open the displayed address. If the hostname fails, try the numeric loopback address. Configure LAN sharing separately at launch.

**Check** Make one request and confirm it appears in Observe. If the fixed port is occupied, check **Manage → Network & Ports** before changing it.

## Quality

### Kiln Verify

Combine Full CI, Trivy and an optional code review to decide whether a change is ready to merge.

1. Select the project, author and base. Use HEAD for working changes against the current commit. For a branch, choose the revision you want to compare against.
2. Describe the intended result. Choose a reviewer under **Settings**, or use **No agent** for checks without sending a diff to a reviewer.
3. Choose **Verify** for the checks and configured review. **Review only** sends the filtered diff to the selected reviewer without running the full checks. Review can use subscription allowance.
4. Read the verdict, check results and findings. Open **Log** or **Results** to inspect failures. Review evidence before exporting it.

**Check** Confirm the report belongs to the intended revision and that cleanup completed. Rerun after changing the source. Required remote checks still apply.

![Verification results with checks and findings](images/verify.png)

[Review settings, benchmarks and merge policy](studio-verify.md)

### Security

Use Trivy to inspect a checkout or supported package inventory and compare findings with a previous scan.

1. Select the source. Use **Scan now** for the project or choose **Package Library → Scan Cache** for cached packages.
2. Review new, existing, resolved and accepted findings. Open the matching file or package and evaluate the affected version before accepting a risk.
3. Choose **Policy** to inspect pipeline enforcement. Start with Report to see the baseline. Block new and Block all enforce different thresholds.

**Check** Rescan after remediation. A failed or incomplete scan leaves coverage unknown. Check the timestamp before relying on an older comparison.

[Trivy policies and limitations](local-ci.md#trivy)

### Performance

Compare jobs over time and investigate a slowdown before you change application code.

1. Pick a project and locate comparable runs of the same checks. Compare the guest platform, cache state and steps.
2. Open a run to see whether time went into startup, dependencies or the test itself. Set a benchmark command and budget in Verify settings for repeatable checks.
3. Run Verify again and compare the recorded duration against the budget.

**Check** Repeat with the same inputs. A cold pull can make a healthy application look slow.

### Dependencies

Look for version drift, licenses and scan matches across indexed projects. Use Package Library when the question is how much disk the downloads consume.

1. Search for a package. Filter to multiple versions or scan matches and inspect the projects that reference it.
2. Pick the intended project before using **Warm cache** or **Dependency Doctor**. Review the proposed npm or Maven commands. Build plugins can execute code.
3. Inspect trial outputs in **Artifacts**. Use **Export CycloneDX** when you need a software inventory.

**Check** Verify the project’s lockfile and run its tests before adopting a change. A disposable trial leaves your checkout unchanged.

## Manage

### What’s Running

Identify what is occupying VM slots, memory or ports before starting or stopping a workload.

1. Search by name or port. Check VMs, containers, Kubernetes clusters, Docker engines and jobs. One CI job can also appear as a guest VM.
2. Open the owning job to inspect its stage. Stop a service from its own screen or cancel the job you own. Avoid deleting a worker while its controller is running.
3. Follow any cleanup warning back to its run and verify it has stopped before retrying cleanup.

**Check** Wait for the list to refresh. Configured limits and job reservations differ from measured memory. For macOS queue details, open **Activity**.

### Resources

Reserve memory for macOS and control how long temporary environments and replay files survive.

1. Compare Kiln’s own memory footprint, active reservations and the guest budget. Manual desktops and helper processes use additional memory.
2. Adjust the Linux budget and host reserve. Review the battery setting, idle timer and failed-source retention before choosing **Save limits**.
3. Preview the next job. If the estimate exceeds the budget, reduce its request or stop an idle workload you own before raising the limit.

**Check** Confirm the saved budget after reopening Resources. Use **What’s Running** to identify guests that outlive a job.

### Infrastructure

Keep private Linux machines separate from your VM library. Kiln charges running machines against the guest memory budget.

1. Select **New Machine**, choose an engine and set CPU, memory, idle stop and Intel compatibility. Use the protected Docker Buildx Linux base.
2. For a Docker machine, open the socket in Terminal and use its DOCKER_HOST in the client shell. Stop the foreground command to disconnect. A socket grants full control of this guest.
3. Stop a machine before saving or restoring its checkpoint. Restore replaces its current disk. Delete also removes the checkpoint.

**Check** The machine shows its state, allocated memory and disk size. A stopped machine consumes no guest RAM.

### Network & Ports

Find the Mac address for a service or make one endpoint reachable from another device on the same network.

1. Find the owning VM, container or environment. Choose **Details** and review its host and guest TCP ports.
2. For local development keep the listener on this Mac. For a phone test, select LAN access for just the intended port. Check authentication and the guest listener first.
3. Try the displayed address from the intended device. Remove the forward or return to local access after testing.

**Check** With **Shared only** enabled, confirm the service disappears when you stop sharing. Verify the remote device can no longer connect.

[Port forwarding and network access](network-ports.md)

### Kiln Secrets

Store a credential in the Mac Keychain and authorize a particular workload to use it without committing the value to Git.

1. Choose **New secret**, name a reference such as `team/npm` and save the value. Test with a disposable credential first.
2. Under workload access, choose **Manage**, grant the intended target only and save access. Bind the reference to the expected file or variable in the workload.
3. Start a fresh workload. Check its authenticated operation without printing the value. Rotate the credential when needed or revoke the grant.

**Check** Verify the recipient and last use. Revocation cannot erase values already copied into a running guest, image or log. Stop affected guests and rotate exposed credentials.

[Delivery methods, grants and rotation](studio-secrets.md)

### Package Library

Inspect downloaded dependencies, reuse supported caches and scan the inventory before clearing anything.

1. Search for a package and expand its versions. Check the source to distinguish downloads on the Mac from those stored by Kiln.
2. Review **Prefer Mac caches for Local CI**. For a manual VM or container, choose **Connect a guest** and follow the instructions for the package manager.
3. Open **Storage & limits** for each project's use and cache setting. Kiln reads verified Mac files first. The default cleanup settings expire unused downloads and working caches after 30 days and target 2 GiB, oldest first. **Clean now** also verifies and removes redundant npm caches within the same project. The Trivy database is shown separately and stays on disk.
4. Use **Scan Cache** to check supported packages. Review the source and scope under **Manage** before clearing an ecosystem’s downloads.

**Check** Compare a repeat run with the first run. Different lockfiles may require several versions. Installed dependencies and compiled outputs can remain separate per guest.

![Package versions, origin and cache controls](images/packages.png)

[Supported package managers and cache sharing](local-ci.md#package-library)
