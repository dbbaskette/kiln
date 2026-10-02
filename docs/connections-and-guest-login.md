# Connecting to local test VMs

Select a running VM and choose **Connect**, or double-click its row. Tart Library
finds the process holding that VM's configuration lock and asks macOS to activate
its existing Tart window. Run Tart Library in the foreground when connecting.

The adjacent connection menu provides Screen Sharing and SSH, with DHCP, ARP,
or guest-agent IP discovery. The corresponding service must already be enabled
inside the guest. Headless VMs use these network connections.

## Clipboard

Clipboard sharing is a launch option. Tart Library detects a running process's
`--no-clipboard` flag and displays an explanation in the VM details. Remove the
flag from the CI launcher on its next run, or enable **Share clipboard** when
starting through Tart Library. This does not restart a running CI VM.

Guest clipboard integration is also required. A password field at the guest
login screen may reject paste even when normal desktop clipboard sharing works.

## Saved guest logins

**Guest login** stores the username and password in this Mac's Keychain. Library
preferences contain only a Keychain reference. Existing password text files can
be imported without copying their contents through the clipboard.

Clones created through Tart Library inherit their source's saved login. Editing
a clone's login gives it a separate credential, preserving the base and siblings.
Existing clones can select **Use saved login from**. Forgetting a login removes
the reference; the Keychain entry is deleted when no VM references it.

Automatic boot login and screen locking are separate guest settings. First boot
provisioning offers automatic login and Keychain storage. The Guest login panel
reports the running macOS guest's boot-login setting and offers explicit controls
to keep a disposable test session unlocked or require a password again. These
controls require the guest agent running as the saved account and verify the
result after applying it. They do not type a password into a guest login screen.

Passwords for screen-lock operations travel over the guest agent's standard
input. Tart's first-boot provisioning API requires a password argument; Activity
redacts that argument and any matching password in the command result.

## Clone display

Local clones are grouped with their source, indented, and marked with a branch
arrow. **Likely clone** means the relationship was inferred from configuration
and creation order; save the source in Overview to confirm it. The relationship
label records provenance. The disk-backing field separately identifies standalone
versus stacked disks.
