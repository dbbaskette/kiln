# Storage in Kiln

Open **VMs → Storage** and choose **Scan storage**. Start with the largest disks, then check **Dependencies** before removing anything. A clone can depend on a registry image or share blocks with another local disk. The graph shows known relationships. APFS does not identify every owner of a block.

## Convert a Linked Clone

1. Back up important files and shut down the guest fully. In **VMs → Local VMs**, open its menu and choose **Convert to Independent Clone** or **Review storage**.
2. Review the overlay’s exclusive space. On macOS 27+, Kiln supports a single writable macOS ASIF overlay over one immutable ASIF disk on the same APFS volume. Suspended guests, multiple backing layers, missing or altered backing data and unknown private sizes block conversion. Allow three times the guest capacity plus 1 GiB of free space for temporary verification files.
3. Confirm and leave Kiln open. Kiln locks the VM, verifies the backing digest and disk parent, then builds a candidate using private copies. It compares both guest-visible disks byte for byte. It keeps the original if the candidate exceeds the overlay’s private bytes or a check fails. Temporary verification images are removed after the job.
4. Check Activity for the result. The independent VM keeps its folder, firmware, network identity, artwork and shares. For a recorded Golden version, **Checkpoints & Reset** becomes available. The converted disk can still share APFS blocks. It no longer needs the registry or backing cache to boot.
5. Registry cleanup is a separate decision. If other clients need the tag, keep it. Otherwise open the Golden version’s **Storage** panel and review the eligible upload after all dependent overlays are gone. Keep the protected version for reset.

![Disk review for a stopped Linked Clone](images/convert.png)

If an interrupted switch reports a recovery directory, keep it and the VM folder together. Do not start the VM, prune storage or delete either directory until you verify the disk layout.

## Golden Image storage

In **VMs → Image Library** choose **Storage** on a version. The protected disk shows its allocation. Recovery, cache and immutable backing files show only their private blocks. Registry layers and known Linked Clone overlays appear separately. Kiln never adds those rows into an exact total. Private size cannot identify every file sharing a block, and several tags can use the same registry layers.

For example, a 37.63 GiB disk with fully shared local copies, 33.02 GiB of private registry storage and a 0.89 GiB overlay would use roughly **71.54 GiB** if the local copies share the same extents. Guest capacity can be much larger. Finder and command-line totals can count shared blocks multiple times.

* For the largest savings, stop the registry when clients are idle, then choose **Review registry cleanup**. Verify the tag and reclaimable size before confirming. This retires only a verified Kiln-generated upload with no known dependent Linked Clone. The worker checks the version, source, catalog, registry locks, upload state, revisions and blob references again. Explicit publications, other tags, shared layers, unrelated orphans and live backing files are preserved. External tools using the retired tag will need a new publication.
* **Remove Linked Clone preparation** retires only the tiny template. It keeps registry storage and the cache. New Linked Clones will need preparation again. Resolve dependent or unverified guests first.
* Keep the backing image while Linked Clones exist. Remove obsolete clones through Kiln after saving their work. Never manually delete files from Tart’s content store. An independent APFS **Clone** needs no registry upload.

## Read the numbers

- **Capacity** is the size the guest sees. Reclaiming space leaves it unchanged.
- **Allocated** includes blocks shared by other files. Adding these numbers can count the same data twice.
- **Exclusive** is the allocation APFS attributes to this file alone. If a 40 GB clone owns 2 GB exclusively, a 10 GB replacement would take more room. Kiln skips that replacement.
- **History** keeps up to 180 local samples, taken on scans and roughly daily while Kiln is open. The estimate uses the change in free space across the sample period. It needs at least a day of declining space. Other apps and snapshots can change the result.

## Reclaim a disk

1. Keep an independent backup. For a Golden Image, make a maintenance clone and promote it as a new version after testing. Stacked overlays and protected originals are excluded.
2. Optionally prepare a running Tart guest with the guest agent. Linux can run fstrim on the root filesystem if the guest has privileges and supports discard. On macOS, quit developer tools and disconnect shared folders first. Inspect one category in the agent account, review its path and confirm removal. Choices include Xcode DerivedData, diagnostic reports, the npm cache, Trash and outdated simulator runtimes. Removal is permanent. Guest Python 3 is required and simulator cleanup needs Xcode. Linked folders and unexpected mounts are refused.
3. Shut down fully. Choose **Review → Analyze**. Kiln creates a temporary candidate beside the disk. Analysis can take as long as reclaim and discards the candidate afterward.
4. Choose **Reclaim Space** to rebuild and verify again. Keep Kiln open and avoid launching or editing the VM externally. Follow **Activity** with **⌘⇧A**. A failed comparison or no net savings leaves the original in place.

| Disk | Verification | Free space required in addition to the existing disk |
| --- | --- | --- |
| Tart RAW | Compare every byte of the sparse copy | Disk capacity plus 1 GiB |
| Tart ASIF | Use diskutil to rebuild, export both disks as RAW and compare logical bytes before replacement | Three times capacity plus 1 GiB |
| Emulated PC QCOW2 | Check both disks with qemu-img, compare virtual sizes and contents | Configured capacity in GiB plus current allocation and 1 GiB |

Use local APFS storage and install Apple Command Line Tools for Python 3. ASIF needs a diskutil version with image conversion support. QCOW2 needs Homebrew QEMU. Optional compression trades CPU time for space. Backing files, internal snapshots, encryption and dirty bitmaps prevent QCOW2 maintenance.

Kiln checks identity and locks, rechecks exclusive allocation and exchanges verified files atomically. It attempts rollback if the installed identity fails validation. If interrupted, preserve any hidden .kiln-reclaim- directory until you have verified the original and the backup. Deleting files in a guest does not guarantee zero-filled blocks. APFS snapshots can also delay a change in Mac free space.

## Choose when to act

Maintenance defaults to **Manual**. Under **Review**, save a per-machine rule to analyze after shutdown, report growth in exclusive space or allow weekly reclaim. Weekly maintenance requires a stopped eligible machine, Kiln running in the background and an idle local CI queue. It never schedules guest file deletion.

**Policies** lets you set a minimum free-space reserve for new local jobs. It defaults to zero. Cache budgets are warnings. Review older cached macOS installers, choose how many recent downloads to keep and confirm before removal. Recover interrupted runs individually after their leases expire. Existing disposable CI and Disposable Clone cleanup still applies.

For the managed registry, stop the service and scan before collecting. Kiln keeps published revisions including those without a current tag, checks references again before deletion and refuses incomplete uploads. Only unreferenced blobs are eligible. Starting and stopping the managed service once may be necessary to establish the runtime lock. An older image that is still referenced will remain on disk.
