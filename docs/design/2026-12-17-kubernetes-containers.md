# Kubernetes in Kiln · Mac access and container inspection

[Open the interactive prototype](2026-12-17-kubernetes-containers.html). It uses sample data. Switching contexts changes only the preview, and the Terminal tab provides example commands. The design extends the Kubernetes workspace in Kiln 3.0.2.

## Where things live

A developer should be able to tell which cluster a command will reach and which container failed without leaving Kubernetes.

- Keep **Workloads** as the landing page. Expand a controller to see pods and a pod to see its containers. Selecting one opens the same inspector used by **Containers**.
- Put **Containers** immediately after Workloads in the Kubernetes sidebar, followed by Network, Volumes, Helm, Events and Topology. Include the new destination in search, the Navigate menu, Help and the compact page picker. The prototype narrows the view to the two affected destinations.
- Keep the top-level **Containers** workspace for standalone containers, images and builds. In **Manage → What’s Running**, show the cluster once with a link to its container list. Count the VM reservation once.
- Replace repeated cluster cards and node version labels with a compact header. Keep cluster selection, readiness, engine/version, kubectl access and existing lifecycle actions within reach. Show allocated VM resources and idle policy in cluster details. An application failure can coexist with a Ready cluster.

## One explicit switch

When an interactive K3s or kind cluster first becomes ready, automatically add a named context such as `kiln-dev` to the Mac’s kubeconfig. Reconcile existing interactive clusters on their next ready connection. Exclude disposable CI guests and Docker Engine machines. Show the registration behavior and an opt-out in New Cluster → Advanced.

| Trigger | Result |
| --- | --- |
| Create, start, restore, or select a cluster | Reconcile only Kiln-owned entries. Preserve the current context, including an unset value. |
| Open kubectl access | Show context, actual config path, tested API reachability and a copyable command using an explicit context. Offer Repair when disconnected. |
| Click **Make Current** | Re-read the target file and confirm the selected cluster identity. If the displayed default has changed, refresh before writing. Save the previous name, switch, read back, then offer **Restore previous**. Explain that the change applies to other clients using that config. |
| Switch outside Kiln | Reflect the new default when the file changes or Kiln regains focus. Cancel any stale restore action. Never automatically switch back. |
| Stop or idle timeout | Close the relay, keep the registered entry and label it Offline. Offer Start. If it is current, show Restore previous when available. |
| Delete or disconnect | Remove only unchanged owned records and credentials. If current, let the user restore the previous context or clear the selection. Never choose a different cluster silently. |

Default to `~/.kube/config`. Show which file Kiln manages because a terminal can use a different [kubeconfig or merged list](https://kubernetes.io/docs/concepts/configuration/organize-cluster-access-kubeconfig/). Provide a target-file preference and an explicit `--kubeconfig` example when needed. Do not edit shell profiles. Preserve unrelated YAML, comments and permissions. Use a lock, compare the original bytes before atomic replacement, keep a private recovery copy, and fail closed on unsafe paths, parse errors or concurrent changes. Never execute unrelated credential plugins while reading configuration. Use the machine UUID for ownership and a stable suffix on name collisions. An edited entry needs review.

**Connectivity is a separate feature.** Today kubectl runs in the guest. Registering a context alone cannot expose its API. Provide a supervised, per-cluster loopback TCP relay that forwards TLS to the guest API for K3s or the actual kind endpoint. Verify the server name and cluster CA. Bind only to loopback and track port ownership across restarts. Keep the relay available while the cluster runs, even when the window closes. Fail closed on a port conflict. Keep long-lived admin keys in the guest. Use a signed Kiln credential helper for short-lived, cluster-bound client credentials. Start with read access for discovery, workloads, events, metrics and logs. Make elevated access for exec or deployment explicit. Respect the idle policy during real client activity. Passive monitoring must not keep the cluster awake.

## Find a single failing container

Open **All namespaces** with separate **Applications** and **System** groups. Start with kube-system as System, support additional explicitly marked namespaces and retain the actual namespace in every detail view. This grouping is a display choice, never an authorization decision. Keep **Apps**, **System**, **Issues** and search available together. Remember scope per cluster. Require a concrete namespace for deployment.

Use a native sortable table and a trailing inspector. Keep name, status and restarts visible at the narrowest window. Move the inspector below the list or into a detail view with Back when space is tight. Preserve selection by cluster ID, namespace, pod UID, container type and name. VoiceOver should announce state, readiness and restarts together. Avoid resorting rows while a user navigates.

- **Details** connects image and digest, owner, pod, node, role, readiness, age, ports, CPU, memory, limits, restarts and last exit. Include sidecars, init and ephemeral containers. Put completed init steps under a disclosure. Label missing samples and gaps instead of plotting zero. The [Metrics API](https://kubernetes.io/docs/tasks/debug/debug-cluster/resource-metrics-pipeline/) is optional. Graph only locally observed samples with timestamps.
- **Logs** targets the selected container and offers Previous after a restart. Open Previous first when the container is in back-off. **Events** shows pod events with a separate, clearly labeled termination record. **Terminal** provides commands scoped to the exact context, namespace, pod and container. Disable shell access while stopped, waiting or unauthorized.
- **Issues** surfaces failed starts, image pulls, back-off and failed readiness. Explain each reason in context. For a restart, prioritize the last termination reason over speculative diagnoses from a chart. Route changes such as rollout restart to the owning controller. Preserve the last good snapshot with a timestamp on disconnect and disable stale actions.

## Implementation and acceptance

1. Extend the guest bridge and infrastructure lifecycle for both drivers. Test registration against a disposable kubeconfig, including collisions, a missing file, a merged configuration and a concurrent edit. With a second context active, prove that explicit access works before switching. Verify switch, external change, restore, stop, restart, checkpoint recovery and removal. Confirm no CI context leaks.
2. Add a separate container snapshot to the cluster CLI. Match pod specs to regular, init and ephemeral statuses by name. Limit data to fields used on screen. Keep logs on demand. Test a two-container pod, a failing worker, a system pod, missing metrics and limited permissions. Confirm previous logs come from the selected container.
3. Wire the native views, search, keyboard navigation and contextual help. Check 960 × 640 and wide layouts in light and dark mode. Exercise both K3s and kind on disposable machines. Verify relay and guest cleanup. Keep the existing guest CLI usable if Mac access fails.
