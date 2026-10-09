# Tart Library interface polish

## Review

The 0.3.0 native screenshots show horizontally clipped settings navigation at the
minimum window size, detail content anchored to the far left of a large display,
small form labels, low-emphasis primary actions, and prominent last-access data
where CPU and memory would be more useful. Preserve native single-click selection,
clone indentation, provenance links, running-state controls, and keyboard shortcuts.

## Design direction

Keep the pastry mascot as the distinctive accent. Use a restrained macOS workspace
rather than a full-window berry wash. Palette: berry #B01F67 for primary actions,
frosting #FF82B8 for dark-mode selection, violet #826BDA for stopped machines,
mint #64D9B3 for running machines, and native adaptive window/control backgrounds.
System rounded type is for VM names and resource figures; regular system type at
13–14 pt is for navigation, form labels, and explanations. Align content internally
to the left; center its bounded column within the detail pane.

```
Library sidebar       Centered detail column (max 920)
Mascot + library      VM identity + state + source
VM filters            Start / Clone / More
Search + VM list      All seven categories (wrap when needed)
Indented clones       Resource summary / readable settings form
Commands + version    Persistent operation feedback
```

Use stronger berry action buttons and quiet glass panels. Differentiate controls
from containers with smaller field radii and visible field boundaries. Show CPU,
memory, and guest disk first; retain host storage, last access, and disk backing
in the overview. Add memory presets and display presets without changing Tart's
underlying units or flags. Explain invalid hardware inputs before submission.

## Scope and verification

Reversible presentation changes and hardware form validation only. Do not start,
stop, delete, or edit real VMs during visual review. Existing registry, sharing,
clipboard, and saved-login semantics stay intact. Verify the full Swift suite,
release build, and native Overview/Hardware/Sharing screens at normal and narrow
widths. Publication and installation require a separate user request.

## Evidence

- Source tree SHA256 (ordered Sources, Tests, Package.swift paths and contents):
  `623f9fc6b73d8f7bcdf43a8f22567c467c40ae22e65af139d66f1bbc5e2a3f45`.
- Host Swift suite: 47 tests, one optional Keychain integration test skipped,
  zero failures. Log: `/private/tmp/tart-ui-polish-tests.log`.
- Release 0.3.1 (5) builds successfully; ad hoc bundle signature verifies.
  Log: `/private/tmp/tart-ui-polish-release.log`.
- Native Overview and Hardware inspected at 1280 × 820, with all seven categories
  visible, stronger primary actions, resource summaries, and preset controls.
- Mac locked during further checks. Sharing and compact-window interaction still
  need native visual review after unlock.
- Disposable macOS 27.0 (26A428), arm64 guest: same host-built 47-test bundle
  and matching Xcode runtime passed with one optional test skipped. This verifies
  runtime execution in the guest, not an independent guest compilation. Results:
  `/private/tmp/tart-ui-polish-ci-results/tart-library-polish-test-20261009040741-30299-2adb8741`.
  Its VM and files were deleted. Both failed runtime-packaging attempts also
  deleted their owned clones.
