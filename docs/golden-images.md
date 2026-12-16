# Golden Images

Use a Golden Image when you want a repeatable starting point. A favorite moves up the list. A Golden Image becomes a protected source with its own recovery copy.

## Prepare a base

1. Finish guest setup. Install tools, verify the guest and remove any personal sessions or credentials that shouldn’t be cloned. Run a harmless check with the Tart Guest Agent if you plan to use macOS CI.
2. Shut the guest down fully. Eject installers and detach additional disks. Promotion accepts stopped standalone Tart VMs and Kiln’s emulated PCs. A suspended VM, disposable job or dependent stacked disk isn’t a self-contained base.
3. In **VMs → Image Library**, choose **Promote VM**. You can also use **Promote to Golden Image** in the VM’s menu. Add a note such as “Xcode 27, iOS SDK and Homebrew”. Allow time to read and hash large disks twice.
4. Look for the gold lock and the verification date. A failed copy or checksum leaves the source unpromoted. No existing VM is promoted by a name match.

## Prepare once, clone offline

On a Mac running macOS 27 or later, promote a stopped standalone macOS Tart VM. By default **Clone** creates an independent APFS disk. Promotion skips registry preparation unless you choose **Advanced → Prepare Linked Clones**. **Verify CI readiness** is optional and boots a disposable guest. Local CI still uses independent copy-on-write clones.

For an existing version choose **VMs → Image Library → Advanced → Prepare Linked Clones**. Keep Kiln open. The original stays protected and you can make ordinary clones while preparation runs. For the first Linked Clone you can also go directly to **Clone → Advanced → Use Linked Clone**. No separate Publish step is required. Preparation can expose everything inside the disk to local registry clients. Remove personal accounts and secrets before publishing.

Kiln checks the exact version and reuses its pinned cache when possible. If needed, it restores the matching publication or publishes a dedicated local tag. Tart creates a never-booted overlay. Kiln moves it into its protected vault and records the identities and timestamps of the template and backing file. Once the green bolt appears, each new Linked Clone gets a copy-on-write overlay and fresh MAC address. It can boot with the registry stopped while the immutable Tart backing disk remains available. A changed source, missing disk or damaged template invalidates readiness. Restore a changed base from recovery, or retry preparation for a missing template.

![Independent Clone with an Advanced disclosure](images/clone.png)

**Storage** separates the protected disk, APFS private bytes, registry layers and known writable overlays. **Remove Linked Clone preparation** moves just the small template to Trash. **Review registry cleanup** checks whether Kiln can release its own automatic publication. See [storage and dependency checks](storage.md#golden-image-storage). Manual publications stay separate from automatic cleanup.

**Performance check.** The opt-in `LinkedPerformanceTests` fixture uses a disposable Tart home under `/private/tmp/kiln-linked.*/lab`, a protected test VM named `Bench Golden` and its one matching local registry cache under `cache/OCIs/localhost%3A5001/tart-library`. Use an APFS copy of a clean, stopped macOS test image, promote that copy inside the isolated home and copy the digest directory, never an alias to real storage. Set `TART_HOME` to the isolated lab, `KILN_LINKED_LAB=1` and `TART_NO_AUTO_PRUNE=1`. Run `swift test --filter LinkedPerformanceTests`. Add `KILN_LINKED_BOOT=1` for guest-agent and file transfer checks. Repeat to measure reuse after relaunch. A first upload can take minutes and is excluded from the cached preparation measurement.

## Make an existing Linked Clone independent

Shut it down, choose **Review storage → Convert to Independent Clone** and confirm. You keep the same VM, installed apps, network identity and sharing settings. Kiln preserves the recorded Golden version for checkpoints and reset. The conversion is separate from removing registry data. [Requirements, verification and cleanup](storage.md#convert-a-linked-clone)

## Which copy should I make?

- **Disposable Clone** is for throwaway experiments. Kiln creates a uniquely named copy, launches it and watches the process. When the process exits, Kiln checks the temporary VM’s identity and stopped state before removing it. Closing the session loses its changes. Keep Kiln running. If interrupted, review any leftover `kiln-quick-` VM before deleting it. Kiln won’t delete an unrecognized VM on the next launch.
- **Clone** is for work you want to keep. Kiln uses local APFS copy-on-write by default. For a macOS Tart base on a supported macOS 27 host, choose **Advanced → Use Linked Clone** to publish or reuse an immutable OCI image. The overlay needs its backing image. The recovery copy alone cannot replace that dependency.
- **… → Create Maintenance Clone** creates a separate VM for updates. Test it and shut it down. Choose **Promote as New Version** from that VM’s menu to add it to the original family. The original keeps its lock.
- **Publish to Registry** is optional for standalone Tart images. Clones and Disposable Clones work without a registry. A linked clone can prepare its own backing image. For a manual publication, Kiln starts the registry on demand, proposes a versioned tag and verifies the manifest after upload. Choose a different tag if the name is taken. Open **Local Registry** in the sidebar to manage its lifecycle. Published and cached copies appear together under the Golden version when Kiln has verified the source and manifest. Older images without that link remain separate. Check what’s on disk before publishing. Registry readers can obtain the contents of the guest.
- **Emulated PCs** use their saved QCOW2 disk, machine configuration and UEFI variables where applicable. Copies get a fresh UUID and no inherited installer or forwarded ports. Tart-specific CI, registry and stacked disk options apply to Tart VMs only.

## Test a base for CI

Choose **Check CI readiness → Test clone**. A successful result belongs to that exact protected version. Retest after updating guest tools. See [CI readiness and guest setup](ci-images.md).

## Versions and dependencies

The Image Library overview shows the current version of each family. Expand the version count for history, usage and linked VMs. Select the current base in the sidebar or expand its history and choose **View** to work from a different version.

**Make Current** switches the family default. The new version appears first among the base choices. A project that names a specific base stays pinned. Change the macOS base in its pipeline editor to move future checks, including checks launched from an agent workspace. Set the image explicitly in stack recipes or runner configurations. The dependency list includes linked or inferred local clones and saved macOS pipeline configurations. External scripts and arbitrary Compose files aren’t indexed.

**Restore as New VM** validates the recovery data and writes a separately named VM. Tart copies get a new MAC address. Host folder grants, saved Keychain logins and forwarded ports are not restored. Content already on the guest disk travels with the copy. Existing protected versions are retained. There is no automatic expiration or in-place unlock.

## Checkpoints and reset

Open **VMs → Clones** or **Checkpoints & Reset** on a Clone. Kiln records a unique history for the clone and the exact Golden version that created it. Renaming a VM in Kiln keeps its history. A new clone starts with its own history. Inferred relationships and older name-only records do not enable destructive restores. Linked clones use separate OCI overlays.

Shut the VM down fully before saving a named checkpoint, deleting one, rolling back or resetting. Kiln checks the VM identity, disk layout, power state and file metadata. For a reset it verifies the original version’s recovery copy against the saved SHA-256 digest. Before changing a disk it saves **Before reset** or **Before rollback**. Select that checkpoint to undo the restore. A checkpoint covers the guest disk and associated firmware variables, including the guest’s files, accounts and installed applications. It does not capture RAM, the Mac’s shared files or attached data disks. Restoring an older disk can bring back older guest passwords and shrink the guest’s capacity. Host configuration, VM identity, network rules and share grants stay in place.

Histories live in private \`points-<UUID>\` folders in the Golden vault. Like recovery copies, they share APFS blocks. They can keep old data allocated after files are removed in the guest. Use the trash icon in **Checkpoints & Reset** to delete an individual checkpoint permanently. Remove saved checkpoints before deleting the clone or promoting it to a new base. Use Kiln to manage these files. Renaming or removing a VM outside Kiln can leave its history disconnected.

## Retire one version

Open **VMs → Image Library**, expand a family and select the trash icon next to the exact version. Check the source and recovery paths and any dependencies. Kiln blocks deletion for linked clones and registered CI projects. Resolve those first and review any external recipes separately. Type the original VM name exactly and confirm **Move both to Trash**. Cancel is the default.

Kiln checks the source identity, shutdown state, catalog, recovery checksum and dependencies before moving both folders to the Mac’s Trash together. It preserves other versions and makes the newest remaining version current when needed. Emptying Trash permanently removes the pair. Registry publications and cached copies are separate.

## Disk space and recovery

The vault is `$TART_HOME/kiln-golden`, normally `~/.tart/kiln-golden`. It sits alongside `vms`, outside the live VM list, OCI cache and registry. Keep the catalog and its version directories together. APFS and a shared volume are required. A copy can appear as large as the source even when both still use the same blocks. Kiln shows shared and exclusive allocated data for the recovery copy when the filesystem reports it. Exclusive space can increase as other copies change.

The lock applies to Kiln’s VM controls and command sheet. It cannot prevent a direct CLI command, another application or a filesystem operation. Kiln checks source file metadata before reusing a protected base and compares SHA-256 content on promotion and recovery. If the live VM disappears or changes, open Image Library and restore a new copy. If verification fails, keep the vault and recover from your independent backup.

The recovery copy shares the original storage device. For an independent backup, export a stopped Tart VM to a different disk and check that you can import it.

## Reproduce the disposable guest test

On an Apple silicon Mac with Tart, full Xcode and the Ubuntu Quick Install prerequisites, run the following from the checkout. Supply the path and published SHA-256 for a supported Ubuntu Server ARM64 ISO.

~~~sh
python3 scripts/test-snapshot-clones.py "$UBUNTU_ISO" "$UBUNTU_SHA256"
~~~

This opt-in test installs Ubuntu in a new temporary Tart home with a 64 GB sparse disk and 4 GB RAM. A guest service reads and changes a marker file on each boot. The test checks its contents after rollback and reset, verifies the disposable VM disappears on exit and removes the temporary base. If cleanup fails, inspect the printed lab path before removing any leftovers.
