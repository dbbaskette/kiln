# Tart Library interface review and redesign

Reviewed the installed 0.2.1 (3) app and UTM's native library on October 7, 2026.
The source tree also includes earlier selection, sign-in, and sharing work;
this change preserves those changes.

## Findings and implementation

| Problem observed | Change |
| --- | --- |
| Two left columns consume 545 px before VM details. Long CI names dominate the remaining header and truncate in rows. | One resizable library sidebar, wider details, two-line row names, full selectable identifier in details. |
| Mascot and branding take a large part of the navigation. | Keep the pastry mascot at 44 px beside the name; use berry only for selection and primary actions. |
| Settings requires selecting Settings and another category. Clipboard settings opens General. | Direct Overview, General, Hardware, Storage, Network, Devices, Sharing pages. Clipboard settings opens Devices. |
| Start, Connect, login, commands, and lifecycle controls have inconsistent positions and prominence. | One primary Start/Resume/Open desktop position, adjacent Clone or Stop, and a consistent More menu. |
| A running VM can offer disk operations, clone, rename, export, and delete that fail. | Disable operations requiring a stopped VM; hardware fields explain the lock. Stop asks for confirmation and explains unsaved work. |
| Progress disappears when its sheet closes. | Persistent activity strip with actual stage, reported progress, and access to logs/retry. |
| Empty results leave no useful next step. | Browse local VMs, New VM, or Clear search actions according to context. |
| Disabled creation flow offers little explanation. | Inline reasons for missing values, duplicate names, and running clone sources. |
| Sharing and network changes can be mistaken for live changes. | Timing beside editing controls, short network explanations, folder removal labels, disabled empty Add action. |
| Core library work requires pointer interaction. | File menu New VM and Import, Edit menu Search, and Command-N/F/R shortcuts. Preserve native List selection and arrow-key navigation. |

## Design direction

A native Mac workbench with a compact library and a generous configuration pane.
The pastry is the memorable element; the surrounding interface stays restrained.

- Color: system window/control surfaces adapt to light and dark mode. Berry
  #B02166 / #FF82B8 highlights selection, violet #826BD9 marks VM identity,
  mint #147559 / #63D9B3 accompanies a labeled running state. Neutral text and
  hairlines use semantic macOS colors; avoid fixed low-contrast text.
- Type: San Francisco for controls and body; rounded SF for the product and VM
  title. Use monospaced text only for identifiers/references when useful.
- Layout: left-aligned 320 px sidebar, resizable 280–440 px. Detail content has
  a 920 px reading width. Navigation and actions stay in predictable positions.
- Surfaces: material backgrounds with 16 px section corners and 9–12 px
  controls. Remove stacked shadows and capsule decoration on every control.
- Accessibility: retain native list selection, labeled controls and menu
  shortcuts. Honor Reduce Transparency and allow horizontal page navigation
  scrolling when the window is narrow. VM state uses text as well as color.

```text
┌ Library 320 px ───────┬ Selected VM ───────────────────────────┐
│ small mascot + name  │ emblem  readable name / state / base   │
│ Local / Running      │ Start or Open desktop · Clone/Stop     │
│ Clones / Images      │ More                                   │
│ search               │ Overview General Hardware Storage ... │
│ base                 │                                       │
│   ↳ clone            │ selected page                          │
│   ↳ clone            │                                       │
│ commands + version   │                                       │
├──────────────────────┴───────────────────────────────────────┤
│ current operation · actual stage/progress · Show activity     │
└──────────────────────────────────────────────────────────────┘
```

## Research

These patterns inform the design; they do not imply Tart supports every feature
of these products. No snapshot/revert or live folder attachment is promised.

- [UTM library basics](https://docs.getutm.app/basics/basics/): selected VM
  details, a direct start control, settings, and shared directory access. Also
  inspected the installed UTM library and selected mac-downloader without
  starting it.
- [Parallels macOS configuration](https://kb.parallels.com/en/128842): General
  identity, behavior options, and hardware allocation are distinct tasks.
- [Parallels library arrangement](https://docs.parallels.com/landing/pdfm-ug/v20-en-us/parallels-desktop-for-mac-20-users-guide/advanced-topics/working-with-virtual-machines/arranging-virtual-machines): compact libraries and arrangement matter as inventory grows.
- [Fusion library and Show in Finder](https://knowledge.broadcom.com/external/article/344570): library context actions make VM files discoverable.

## Remaining product work

Real VM preview thumbnails require a deliberate capture/storage/privacy design.
Live folder mounting needs runtime support; current edits apply next launch.
Consistent app signing is needed to preserve Accessibility approval across builds.
These are separate from reorganizing the existing interface.

## Verification

- Final host suite: 44 tests, one optional Keychain integration test skipped,
  zero failures. Log: `/private/tmp/tart-ui-final-tests.log`.
- Final source SHA-256 (ordered paths and contents of Sources, Tests, and
  Package.swift): `7e19ba4a76a9fc8a86647e9462b74a32b807abd66fa0c91a3c5a32af3a91b2a8`.
- Native guest: macOS 27.0 (26A428), arm64. Full 44-test suite passed with the
  same optional integration skip. Log directory:
  `/private/tmp/tart-ui-native-results/tart-library-ui-test-20261007103726-82986-b132ddfe/`.
  Its compiled source hash was
  `c3961b30c68381736de034b4f62c625eb7b588e84deaf81b957a909c1d3ff7b6`.
  Subsequent changes restored the Image tools button and captured the VM for
  rename/delete confirmation; the final host suite recompiles those UI changes.
- The guest executes the host-compiled test bundle with the matching Xcode
  XCTest runtime. It does not independently rebuild the app in the guest.
- The shared runner stopped and deleted the disposable guest; its VM directory
  is absent. Earlier incomplete test attempts were also deleted.
- Release app: version 0.3.0 (4), locally built and ad-hoc signed.
- Visual verification remains pending while the Mac is locked. No guest
  password has been submitted during this verification; physical keyboard input
  still requires the approved macOS permission and supported guest session.
- This PR does not replace or restart the installed app.
