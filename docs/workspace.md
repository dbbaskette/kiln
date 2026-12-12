# Tart Library 0.5

## Using the gallery

Open **Local VMs** and choose **Gallery** or **List**. The library remembers your choice. Select a card or sidebar row for details. Press **⌘0** to switch views. **⌘F** searches names, descriptions, notes, guest operating systems and clone sources. Press Return to open a single match or Escape to clear the search. Stars stay in this Mac’s Tart Library preferences. Favorites, Running and Clones filter the library. The running count and allocated resources cover all running local guests, even when a filter hides some of them. These are configured resources, not utilization readings.

Use **Start**, **Resume**, or **Connect** directly in either view. The square Stop button asks for confirmation. To avoid losing unsaved changes, shut down from inside the guest instead. The sidebar keeps clone families together. Inferred relationships remain labeled as likely until confirmed.

## Changing VM artwork

Click the picture in VM details or choose **Artwork…** from a VM’s ellipsis menu. Select one of 12 scenes, click **Choose Image…**, or drop one local image from Finder onto the preview. **Fill** crops the center and **Fit** keeps the whole image visible. Choose **Save** to apply the preview or **Cancel** to leave the current artwork unchanged.

Tart Library stores a resized PNG with a longest edge of up to 1,440 pixels in `~/Library/Application Support/Tart Library/Artwork/`. You can move the original. Switching to **Automatic** or another scene and saving removes an unused copy. The original file stays untouched. Artwork belongs to the local library and follows the VM when renamed in the app. Clones start with their own automatic artwork.

## Creating a workspace

In **New VM**, choose a macOS restore image, an ARM Linux installer, a local source or an OCI image. Light, Developer and Build presets set CPU, RAM and disk together for a fresh install. Review the three numbers before creation. A preset sets disk capacity as well as memory.

The Clone sheet suggests the next available name. You can change it before creating the VM. Local clones retain the guest’s contents, including any signed-in sessions on its disk. They can reference the base’s saved login in the host Keychain. Tart Library clears the display name, notes, favorite, additional disk attachments and forwarded host ports. Copy shared folders only when the new guest should have the same access, including write access. A standalone disk and an OCI-backed stacked disk have different dependencies. Editing the displayed parent leaves the backing image unchanged.

## Sending a file

Choose **Send File** on a running VM and select one regular file. The Tart Guest Agent needs to be running in a macOS or Linux guest with a POSIX shell. The file goes to `~/Tart Inbox` for the account running the agent, which can differ from the desktop user. Activity shows the destination. Files with the same name are refused. Use Sharing for whole directories, large transfers that would exceed the two-minute timeout, or ongoing access.

## Devices and networking

Tart 2.43 supports disabling USB accessories and exposing guest virtio socket ports as Unix sockets. Configure USB in Devices and enter comma-separated guest socket ports in Network. Each port creates a `vsock-<port>.sock` in the VM directory while it runs. These are separate from Softnet TCP forwarding rules. Changes apply at the next start.

## Verification

The standard Swift suite runs with disposable local fixtures. Set `TART_GALLERY_RENDER` to an absolute PNG path to render the gallery, list, clone dialog and VM details with sample data in a graphical session. Build the release first to include the mascot and current version from the app bundle. Set `TART_TEST_LIVE_INVENTORY=1` on a Mac with Tart to compare the directory snapshot against Tart. The optional live transfer check accepts only a disposable `tart-workspace-test-*` VM via `TART_TEST_TRANSFER_VM`. It writes a binary fixture in that guest and verifies its contents and duplicate handling. Use the shared macOS test runner and let it stop and remove the clone.
