# Tart Library UX overhaul plan

Contract: implement the approved `docs/ux-audit.md` in the existing SwiftUI app, preserving existing VMs, registry data, and Tart's CLI as source of truth. No VM or image deletion is part of this work.

1. **Library identity and presentation** — Group OCI tag/digest aliases, merge cached and locally published locations into image records, correct counts and host-storage units, improve long names and empty states. Check model grouping with fixtures and inspect the app.
2. **Creation and boot media** — Replace the remote-image default with source selection and a guided configuration/review path. Make Linux ISO selection, create-and-run, persistent removable media, and eject available in the UI. Check Tart argument construction with fixtures and inspect sheets.
3. **Clone and registry operations** — Show first-use cost and reuse state, associate an existing published base only after verification, pin registry clones to digests, expose digest/source/usage/copy actions, and add a persistent progress/activity surface. Check manifest lookup and operation transitions. Preserve the current managed registry and its storage.
4. **Settings and common CLI controls** — Add local display names, notes, purpose, structured compute/display/storage/network/sharing/boot settings, valid run modes, cache pruning/pull, exec and registry logout. Keep the command sheet for uncommon flags. Check run argument construction and conditional controls.
5. **Integration** — Build the release app, run the full relevant suite if toolchain permits, run targeted smoke checks otherwise, and inspect changed screens. Do not create another large copy of the user's base just to test UI wiring.

Risk focus: image identity and storage must not double-count aliases; clone association must not silently treat a different disk as the base; boot media and network options must use Tart's actual syntax; long operations should not freeze or lose error output.
