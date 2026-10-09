# Native macOS pass — verification

Release: **0.4.0 (7)**. Source/resource/script tree SHA-256:
`fc01f1406c18a01e3214aef64d77d3d926bd80c157dbd5e3e79bcf82c8e666dd`.
Hash input: sorted relative paths and bytes of Package.swift and files beneath
Sources, Tests, Resources, and scripts, separated by NUL bytes.

- Host full suite: 54 tests, 1 optional Keychain integration test skipped, 0 failures.
- Disposable guest: macOS 27.0 (26A428), arm64, 4 CPU / 4096 MB. The same full suite
  passed: 54 tests, 1 skipped, 0 failures. Ran the host-compiled XCTest bundle with
  its matching Xcode test runtime; this was a guest execution check, not a guest
  source build (the base has Command Line Tools, not full Xcode).
- `scripts/build-app.sh` release compilation passed. Asset compilation produced
  Assets.car and TartIcon.icns. Bundle plist lint and strict deep signature
  verification passed.
- Native UI review: single-click VM selection, toolbar actions, overview, grouped
  hardware and sharing forms. An unsaved memory edit survived changing pages and
  refresh; Revert discarded it. Command-7 opened Sharing. No VM hardware or
  credentials were changed in the UI review. Duplicate field labels found during
  review were removed in the final build.
- Icon Composer opened the three-layer document successfully; default and dark
  renditions were visually reviewed. Older macOS availability fallbacks compile
  but were not executed on an older OS.
- New regression coverage exercises family sorting/nesting/collapse, missing and
  cyclic ancestry, drop file/folder validation, duplicate and unsafe import names,
  friendly-name preferences, and independent Network/Devices draft merging.

Local logs: `/private/tmp/tart-native-tests-final.log`,
`/private/tmp/tart-native-release.log`, and
`/private/tmp/tart-native-ci-results/tart-library-native-test-20261009183922-5159-365ad8ae/`.
The runner stopped/deleted its named clone; its VM directory is absent. The cleanup
log retained a transient busy-disk inventory warning. Other projects' VMs were
left untouched. Preview build was separate from the installed application.

Remaining behavior constraints: shared-folder mount changes apply on next launch;
settings drafts are in memory for the current app session; clipboard file transfer
is still provided through shared folders rather than the text clipboard.
