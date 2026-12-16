# Connecting to local test VMs

Select a VM with one click, then choose **Open desktop** for a running VM. Kiln
finds the process holding that VM's configuration lock and asks macOS to activate
its existing Tart window. Run Kiln in the foreground when connecting.

**More → Screen Sharing & SSH** provides network connections, with DHCP, ARP,
or guest-agent IP discovery. The corresponding service must already be enabled
inside the guest. Headless VMs use these network connections.

Before opening Screen Sharing, Kiln asks the guest agent whether
anything is listening on port 5900. If nothing is, it explains that Screen
Sharing is off in the guest instead of opening the Screen Sharing app to a
connection error. Without a guest agent (Linux, or still booting) it opens
Screen Sharing without checking.

**Devices → Open in Screen Sharing instead of a Tart window** passes `--vnc` to
`tart run`. Tart then has no window of its own and opens the Screen Sharing app
at the guest's IP address. This option does not turn on Screen Sharing inside
the guest. Turn that on first in the guest's System Settings → General → Sharing;
otherwise the VM has no visible display. **Experimental VNC server** (`--vnc-experimental`)
serves the display from the host instead and needs no guest setting.

## Clipboard

In **VMs → Local VMs**, select a running Tart VM and click **Clipboard** in Overview. **Saved for next start** reflects **Boot & Devices → Share clipboard**. **Current launch** reads the active Tart flags. Restart manually after changing the setting. Kiln leaves isolated CI launches with `--no-clipboard` alone.

**Check Guest** asks the guest which integration processes are running. Unknown means Kiln cannot verify the session. A detected agent is a signal, and a harmless paste into a guest editor is the end-to-end check. A guest login field may reject ordinary paste.

**Repair Clipboard** requires confirmation and an active RPC connection.

* On macOS, sign in to the desktop. An RPC-only [Tart Guest Agent](https://github.com/cirruslabs/tart-guest-agent#installation) handles commands but lacks clipboard support. Kiln can start a separate user LaunchAgent running `--run-vdagent` using the installed executable. The agent’s combined `--run-agent` mode already includes clipboard and RPC. If RPC is unavailable, install the login agent in the guest first. To undo Kiln’s change, unload and remove only `~/Library/LaunchAgents/dev.kiln.clipboard.plist` inside that guest.
* On Ubuntu Desktop, Kiln tries to start the user agent or install **spice-vdagent** and restart its service. If guest admin approval is needed, run `sudo apt install spice-vdagent` and `sudo systemctl restart spice-vdagentd.service` inside the guest, then sign out and back in. Server guests without a graphical desktop have no desktop clipboard.

**Paste as Keystrokes** asks before sending a single line of up to 1,024 printable US keyboard characters. Choose the guest field first, then return to Kiln and confirm the VM. Kiln checks the display process and focused window on each stroke. Switching windows stops typing. Kiln never sends Return or records the text in Activity. You need macOS Accessibility permission, a visible Tart window and matching keyboard layout. Kiln cannot verify which text field is selected inside the VM. Avoid typing secrets into visible fields.

**Paste Files** reads Finder file URLs only when clicked. Review the destination and names. Kiln streams regular files through the existing Tart Guest Agent to **~/Tart Inbox** for the account running RPC. Existing files are preserved. Folders, symbolic links, inaccessible files and text containing filenames do not qualify. Use **Send File** for the picker or **Sharing** for live directories.

## Saved guest logins

**Guest login** stores the username and password in this Mac's Keychain. Library
preferences contain only a Keychain reference. Existing password text files can
be imported without copying their contents through the clipboard.

A saved login only stores a username and password in Keychain; it never creates
an account in the guest. While a macOS VM is running, Kiln reads the
guest's local accounts through the guest agent (`dscl . -list /Users UniqueID`,
UID 501 and up). If the username isn't one of them, Guest login says so, lists
the real accounts with a button to use each, and won't save or sign in with it.
The Overview's Guest login section shows the same warning for a login saved
earlier. When the VM is stopped or the agent can't answer, nothing is checked.

A clone contains the guest accounts on the copied disk. To reuse a saved Keychain login, select **Guest login → Use saved login from** on the clone and choose the correct source. Editing
a clone's login gives it a separate credential, preserving the base and siblings.
Forgetting a login removes
the reference; the Keychain entry is deleted when no VM references it.

The password stays masked on screen. The VM's **Overview → Guest login** section
shows the saved username with a masked password. **Copy password** there, **Copy**
in Guest login, and **Copy password** next to Open SSH put the real password on
the clipboard for an SSH or Screen Sharing prompt. The copy stays on
this Mac (no Universal Clipboard), is marked concealed so clipboard-history apps
skip it, and is cleared after 90 seconds unless something else was copied since.
With clipboard sharing on, a running guest also receives it.

## Administrator account for new macOS VMs

**New virtual machine → Install macOS** has **Create an administrator account**,
on by default when this Mac runs macOS 27. Enter a full name, a lowercase
username and a password. Kiln saves that login in Keychain, then starts
the VM with Tart's first-boot provisioning (`--provisioning-opts`). macOS creates
the account instead of showing Setup Assistant, and the first account macOS
creates is always an administrator. You can also turn on automatic login and
Remote Login (SSH) there. The password is then masked but copyable in Guest login.

This needs a macOS 27 or newer restore image and takes effect only on the VM's
first boot. If the login can't be saved in Keychain, the VM is created but not
started, so an account is never made without a kept password. Use
**More → First boot provisioning** to create the account later. Clones get their
accounts from their source VM instead.

Automatic boot login and screen locking are separate guest settings. First boot
provisioning offers automatic login and Keychain storage. The Guest login panel
reports the running macOS guest's boot-login setting and offers explicit controls
to keep a disposable test session unlocked or require a password again. These
controls require the guest agent running as the saved account and verify the
result after applying it. These settings do not unlock an already-locked session.

**Sign in with saved password on start or connect** unlocks an existing macOS
session. Kiln verifies the locked guest account through the guest agent,
then sends physical keyboard events only to that VM's Tart process. It does not
use the clipboard. Enable Kiln under macOS Privacy & Security →
Accessibility (called **Device Control and Data Access** on macOS 27) using
**Enable keyboard access**. **Sign in now** is available in
Guest login, and the Open desktop button performs the same action automatically.

Local builds are ad-hoc signed. Rebuilding can invalidate macOS's saved permission
even while its switch remains enabled. If access is rejected after a rebuild,
remove only Kiln from that permission list, add the current
`/Applications/Kiln.app` again, enable it, and reopen the app.

This currently supports printable passwords with a U.S. guest keyboard layout.
The guest must already have a logged-in account (automatic boot login handles
this); FileVault preboot, first login, Linux, and headless guests require manual
or network sign-in. A matching unlocked session receives no keyboard input.
Failed verification never triggers a second password attempt automatically.

Passwords for screen-lock operations travel over the guest agent's standard
input. Tart's first-boot provisioning API requires a password argument; Activity
redacts that argument and any matching password in the command result.

## Clone display

Local clones are grouped with their source, indented, and marked with a branch
arrow. **Likely clone** means the relationship was inferred from configuration
and creation order; expand **Overview → Edit clone origin** and save the source to confirm it. The relationship
label records provenance. The disk-backing field separately identifies standalone
versus stacked disks.
