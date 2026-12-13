# Registry strategy and native fallback — implementation spec

> **Historical design notes.** In 0.8, the app runs Distribution through its bundled Apple Containerization helper. The previous CLI setup and experiments below describe earlier builds. See [current registry setup](containers.md#one-registry-for-two-kinds-of-image).

## Original decision to keep the OCI registry container

Use the existing Distribution 3.1.4 registry in Apple container first. It already implements the OCI protocol, persists data in ~/TartRegistry/data, and answers normal requests through the app's loopback relay. The failed base publication has not established that the registry is unsuitable: Tart used its default monolithic uploads with four concurrent transfers against a 1 GiB container limit. Diagnose large transfers with one worker and small resumable chunks before replacing the registry.

The easiest near-term UX is **Create stacked clone** on a stopped local VM. The app starts the managed registry, runs Tart push with chunked uploads and cache population, then invokes stock Tart's stacked clone command from the immutable OCI digest. Show the OCI image in Registry images and the clone's base digest in Clones. The user need not enter commands or manage the container. A standalone clone remains one click.

This path performs a loopback upload when first publishing a VM. Tart's cache population avoids a subsequent full pull for the same image. Repeated clones should reuse an already published, unchanged base. If chunked uploads still fail reliably after fixing the concrete transport or resource fault, pursue the native fallback below. Do not build and maintain an OCI server merely to avoid a local container.

### Debug and acceptance gate for the current registry

1. Verify health through both the Apple-container Unix socket and 127.0.0.1:5001. Log relay errors, upload status codes, request durations, container memory, and Tart stderr during a large push. Reduce Distribution's verbose debug tracing during the test.
2. Retry the stopped base with Tart's chunk-size 4, concurrency 1, and populate-cache options. Increase the container memory limit only if measurements show memory pressure. Do not infer the cause from the 1 GiB limit alone.
3. Confirm a completed tag and manifest digest, independently inspect/pull the image, then create and boot a stacked test clone. Keep the source base unchanged. Reconcile or expire only abandoned upload sessions from the failed attempt; do not delete any completed blobs or the full registry directory.
4. If large transfer fails again, isolate Tart, the TCP-to-Unix relay, Apple-container socket forwarding, and Distribution storage with bounded upload tests before choosing a replacement. Record the failing component and reproducible threshold.

The sections below specify the native registry only as the fallback if this gate fails. The local stacked clone still uses stock Tart and OCI in either design.

### Verified on this Mac

The 4 MB, single-transfer push with cache population completed. The registry returned manifest digest sha256:88ffbaa3ba8206acae5f3ab5662555dbb54b377f52a0ef10e95c0e24e75e6eab for golden-gate:base. Tart created tanzu-brand-golden-gate-test-stacked from that digest; Tart reported an 80 GB guest disk and about 6 MB of local clone storage before boot. A headless boot entered the running state, then the VM was stopped. The original tanzu-brand-golden-gate-base remained stopped; no command wrote to its guest disk. The failure cause of the earlier default push is not proven, but the chunked path passes the end-to-end test.

## Fallback recommendation: built-in server

Keep stock Tart's OCI-backed stacked clone path. In the GUI, **Create stacked clone** on a local VM should be one action: Tart Library snapshots the stopped VM, turns that snapshot into a local OCI image, and invokes Tart's existing stacked clone command. The user sees the clone and its immutable base reference. They do not have to manage a registry or run push manually.

If the current registry cannot be made reliable, build a native OCI Distribution server into Tart Library so Docker and Apple container are unnecessary. For local publication, write encoded OCI blobs straight into the server's on-disk store instead of sending them through an HTTP upload. Keep HTTP push support for Tart and other clients. This achieves **no upload**, but OCI encoding, disk storage, and Tart's subsequent loopback pull/cache work still occur.

A true stacked clone that directly references a local disk without OCI would require a change to Tart. It is a possible later optimization, not part of the first registry implementation.

## Current behavior and feasibility

- Installed Tart 2.37.0 requires a remote image reference for its stacked clone option. Its code rejects a local VM name before cloning. The existing GUI mirrors this restriction.
- A normal local Tart clone already uses APFS copy-on-write, so creating a standalone clone is fast and initially space-efficient. It has its own disk.img and is not a stacked clone.
- A stacked VM uses an immutable base from Tart's OCI cache/content store and a private overlay.asif. Tart expects an OCI manifest for the base.
- OCI manifests refer to digest-addressed blobs, not a local disk path. Tart's disk-v2 encoder produces compressed chunks with exact digests and sizes. A registry can avoid HTTP upload by encoding a local snapshot into its blob store, but it cannot merely register a file URL as a portable OCI image.
- Stock Tart will still retrieve/cache the locally published OCI image when the stacked clone is first created. The direct store import avoids the failed large loopback upload; it does not promise zero-copy disk use.

## User experience

The sidebar keeps **Local VMs**, **Clones**, and **Registry images**. A registry image row has repository, tag, immutable manifest digest, source VM when known, physical storage use, and publication state.

| Action | What happens | User-visible result |
| --- | --- | --- |
| Standalone clone of local VM | Tart performs its existing APFS clone | Independent disk; provenance says Copied from |
| Stacked clone of local VM | Snapshot, local OCI publication, stock Tart stacked clone | Private overlay; parent is the OCI manifest digest |
| Stacked clone of registry image | Stock Tart stacked clone | Private overlay; parent is the selected digest |
| Publish local VM as OCI | Snapshot and local OCI publication | Registry image; no VM clone created |

**Create stacked clone** defaults to a local image name derived from the VM. If an image already exists for the same immutable snapshot, reuse it; if the VM has changed, create a new immutable revision. Present an estimate before expensive encoding and show progress for snapshot, encode, cache, and clone. The source VM remains untouched. A mutable tag may move only after a complete new revision is ready; clone metadata records the digest actually used.

A local VM must be stopped for a consistent snapshot. The UI explains this and offers to stop it only through the existing normal VM action; it does not silently interrupt a running VM. The user may choose Standalone at any time. Registry start is automatic for a stacked clone and can still be controlled from the Registry view.

## Architecture

### 1. Consistent source snapshot

Use Tart's supported local clone command to create a temporary APFS copy-on-write VM from a stopped, unsuspended source. Give it an app-owned job ID and record that ownership durably. Do not edit the source disk or Tart's private cache. Verify the temporary VM's config, NVRAM, disk format, and macOS type before encoding. If the app crashes, reconcile only its own temporary snapshots on restart. Delete a temporary snapshot only after the OCI manifest is committed and verified, or after a known failed job; never delete the original VM.

### 2. In-process OCI exporter

Implement a versioned Tart-compatible encoder that streams the snapshot's config, NVRAM, and disk-v2 chunks into the native registry store. Reuse Tart's format rules and manifest builder, preferably by extracting a shared library or using a versioned export adapter; do not create a new undocumented image format. Each generated blob is hashed and atomically installed by digest. The exporter produces exact descriptor sizes, media types, annotations, and manifest bytes. Its output must be validated by stock Tart pull and stacked clone.

Direct publication is a local filesystem operation, not an HTTP PUT to localhost. It still reads and compresses the disk, and the resulting OCI blobs may require substantial disk space. Bound memory and limit concurrent encoding. Reuse existing blobs for repeated publication of an unchanged snapshot.

### 3. Native OCI server and store

Run an OCI Distribution HTTP server on 127.0.0.1:5001 while Tart Library is running. Store data under ~/Library/Application Support/Tart Library/Registry/, separate from Tart VMs and the existing ~/TartRegistry/data. Use content-addressed blob files and a transactional SQLite index for repositories, tags, manifest digests, blob references, upload sessions, and publication jobs.

A tag is an atomic pointer to a manifest digest. Keep manifest bytes verbatim. A publication job has a stable ID and an input fingerprint covering source snapshot, repository, tag, and encoder version. Retrying the same job resumes or returns its result; reusing its ID with different inputs fails. Persist intent before writing blobs. After interruption, reconcile uncertain results before retrying. Failed jobs cannot replace an existing tag.

Stream HTTP uploads and downloads in bounded buffers. Verify SHA-256, fsync completed files, atomically rename into the blob store, then commit index changes. Expire unfinished uploads and collect only unreferenced blobs. Reject path traversal and symlink escapes; serialize conflicting upload and tag writes. Bind loopback only. A LAN service would need separate TLS/authentication design.

### 4. Stock Tart clone

After publication, call Tart's existing stacked clone command using the digest reference of the local registry image, with the insecure flag for loopback HTTP. A digest is used rather than a mutable tag so the clone's parent is unambiguous. Tart may pull the image into its OCI cache. Record the digest and source VM in GUI metadata, and confirm the resulting VM has Tart's stacked layout. Do not claim the clone exists until Tart completes and the VM is discoverable.

## OCI HTTP contract

Support the Distribution operations Tart uses, including normal Tart push as an interoperability and fallback path. Follow standard status codes, headers, errors, digest verification, and request limits.

| Operation | Endpoint | Behavior |
| --- | --- | --- |
| Probe | GET /v2/ | Registry discovery |
| Blob | HEAD and GET /v2/name/blobs/digest | Digest and length headers; ranged reads |
| Upload | POST /v2/name/blobs/uploads/ and PATCH, PUT, GET, DELETE on upload ID | Bounded streaming, resume/status, final digest check, cancel and expiry |
| Manifest | PUT, GET, HEAD /v2/name/manifests/tag-or-digest | Exact bytes, media type, digest, atomic tag update |
| Catalog | GET /v2/_catalog and GET /v2/name/tags/list | Pagination for the UI |

Do not claim broad OCI conformance until the official conformance tests pass for the supported categories. Direct local publication and HTTP push must produce entries that the same GET/HEAD routes serve identically.

## Service boundary

| Operation | Input | Result or expected failure |
| --- | --- | --- |
| snapshotVM | stopped local VM, stable job ID | Temporary immutable source; running/unsupported/conflict error |
| publishLocalOCI | snapshot, repository, tag, stable job ID | Progress, manifest digest; encoding/storage/conflict error |
| cloneStacked | immutable OCI digest, new VM name | VM ID and parent digest; missing-base/unsupported/conflict error |
| listRegistryImages | filter and page | Tags, digests, source identity, physical use |
| removeImage | manifest or tag | Reject if retained by policy or a running publication; never remove source VM |

Tart is authoritative for VMs and its OCI cache. The built-in registry is authoritative for blobs, manifests, and tags. The GUI stores presentation preferences and observed provenance. It must not edit Tart's private content store.

## Delivery sequence

1. **Native registry:** build on a temporary loopback port, keeping Apple-container registry and ~/TartRegistry/data intact. Verify small disposable Tart push/pull and both clone modes, restart persistence, ranged GET, interrupted upload, and digest rejection.
2. **Direct local publication:** add the Tart-compatible encoder and idempotent jobs. Compare its manifest and stock Tart consumer behavior with a normal Tart push of a disposable image.
3. **One-click clone:** add snapshot, automatic publish/reuse, stock Tart stacked clone, progress, and parent-digest display. Test on the stopped tanzu-brand-golden-gate-base only after disposable verification. Preserve the base.
4. **Cutover:** stop Apple-container registry, bind native service to port 5001, and retain old data for recovery. Offer explicit import or republish; do not assume Distribution's filesystem layout is compatible. Remove container management and the socket relay after native operations pass.

A later, separately scoped Tart enhancement could accept a local VM directly for stacked cloning. That would avoid OCI encoding and the first cache pull on this Mac. It would also need Tart-owned immutable base pinning, reference-aware pruning, and provenance. It is not required for the registry work.

## Acceptance criteria

- A user can select a stopped local macOS VM and create a stacked clone in one GUI flow, without installing Docker or Apple container and without running Tart push manually.
- Local publication sends no HTTP upload request. Stock Tart can pull and stacked-clone the resulting OCI image; the clone shows its immutable parent digest and has a private overlay.
- The source VM is unchanged. A failed snapshot, encode, or clone leaves no false-success image/clone and does not move an existing tag. App restart reconciles its own unfinished work.
- Native registry start/stop, catalog, tags, and data persistence work on loopback. Existing registry data remains until explicitly migrated or removed.
- The UI reports the real processing and storage cost. It does not describe OCI publication or stock Tart's local pull as zero-copy.

## Sources

- [Tart 2.37.0 clone command](https://github.com/openai/tart/blob/2.37.0/Sources/tart/Commands/Clone.swift)
- [Tart stacked VM operations](https://github.com/openai/tart/blob/2.37.0/Sources/tart/VMDirectory%2BDiskImageStack.swift) and [DiskImageKit stack](https://github.com/openai/tart/blob/2.37.0/Sources/tart/DiskImageStack.swift)
- [Tart OCI conversion](https://github.com/openai/tart/blob/2.37.0/Sources/tart/VMDirectory%2BOCI.swift) and [disk-v2 encoder](https://github.com/openai/tart/blob/2.37.0/Sources/tart/OCI/Layerizer/DiskV2.swift)
- [OCI Distribution Specification](https://github.com/opencontainers/distribution-spec/blob/main/spec.md)
