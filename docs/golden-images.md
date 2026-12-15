# Golden Images

Use a Golden Image when you want a repeatable starting point. A favorite moves up the list. A Golden Image becomes a protected source with its own recovery copy.

## Prepare a base

1. Finish guest setup. Install tools, verify the guest and remove any personal sessions or credentials that shouldn’t be cloned. Run a harmless check with the Tart Guest Agent if you plan to use macOS CI.
2. Shut the guest down fully. Eject installers and detach additional disks. Promotion accepts stopped standalone Tart VMs and Kiln’s emulated PCs. A suspended VM, disposable job or dependent stacked disk isn’t a self-contained base.
3. In **VMs → Image Library**, choose **Promote VM**. You can also use **Promote to Golden Image** in the VM’s menu. Add a note such as “Xcode 27, iOS SDK and Homebrew”. Allow time to read and hash large disks twice.
4. Look for the gold lock and the verification date. A failed copy or checksum leaves the source unpromoted. No existing VM is promoted by a name match.

## Which copy should I make?

- **Quick Launch** is for throwaway experiments. Kiln creates a uniquely named copy, launches it and watches the process. When the process exits, Kiln checks the temporary VM’s identity and stopped state before removing it. Closing the session loses its changes. Keep Kiln running. If interrupted, review any leftover `kiln-quick-` VM before deleting it. Kiln won’t delete an unrecognized VM on the next launch.
- **Create from Base** is for work you want to keep. Choose standalone to use APFS copy-on-write locally. For a macOS Tart base on a supported macOS 27 host, choose stacked to publish or reuse an immutable OCI image. The overlay needs its backing image. The recovery copy alone cannot replace that dependency.
- **Maintenance** creates a separate VM for updates. Test it and shut it down. Choose **Promote as New Version** from that VM’s menu to add it to the original family. The original keeps its lock.
- **Publish to Registry** is optional for standalone Tart images. Check what’s on disk before publishing. Registry readers can obtain the contents of the guest.
- **Emulated PCs** use their saved QCOW2 disk, machine configuration and UEFI variables where applicable. Copies get a fresh UUID and no inherited installer or forwarded ports. Tart-specific CI, registry and stacked disk options apply to Tart VMs only.

## Versions and dependencies

The Image Library overview shows the current version of each family. Expand the version count for history, usage and linked VMs. Select the current base in the sidebar or expand its history and choose **View** to work from a different version.

**Make Current** switches the family default. The new version appears first among the base choices. A project that names a specific base stays pinned. Change the macOS base in its pipeline editor to move future checks, including checks launched from an agent workspace. Set the image explicitly in stack recipes or runner configurations. The dependency list includes linked or inferred local clones and saved macOS pipeline configurations. External scripts and arbitrary Compose files aren’t indexed.

**Restore as New VM** validates the recovery data and writes a separately named VM. Tart copies get a new MAC address. Host folder grants, saved Keychain logins and forwarded ports are not restored. Content already on the guest disk travels with the copy. Existing protected versions are retained. There is no automatic expiration or in-place unlock.

## Retire one version

Open **VMs → Image Library**, expand a family and select the trash icon next to the exact version. Check the source and recovery paths and any dependencies. Kiln blocks deletion for linked clones and registered CI projects. Resolve those first and review any external recipes separately. Type the original VM name exactly and confirm **Move both to Trash**. Cancel is the default.

Kiln checks the source identity, shutdown state, catalog, recovery checksum and dependencies before moving both folders to the Mac’s Trash together. It preserves other versions and makes the newest remaining version current when needed. Emptying Trash permanently removes the pair. Registry publications and cached copies are separate.

## Disk space and recovery

The vault is `$TART_HOME/kiln-golden`, normally `~/.tart/kiln-golden`. It sits alongside `vms`, outside the live VM list, OCI cache and registry. Keep the catalog and its version directories together. APFS and a shared volume are required. A copy can appear as large as the source even when both still use the same blocks. Kiln shows shared and exclusive allocated data for the recovery copy when the filesystem reports it. Exclusive space can increase as other copies change.

The lock applies to Kiln’s VM controls and command sheet. It cannot prevent a direct CLI command, another application or a filesystem operation. Kiln checks source file metadata before reusing a protected base and compares SHA-256 content on promotion and recovery. If the live VM disappears or changes, open Image Library and restore a new copy. If verification fails, keep the vault and recover from your independent backup.

The recovery copy shares the original storage device. For an independent backup, export a stopped Tart VM to a different disk and check that you can import it.
