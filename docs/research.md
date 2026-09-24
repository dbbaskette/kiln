# Tart and UTM research

## Product model

[Tart](https://tart.run/quick-start/) is a CLI for Apple Silicon macOS and Linux VMs. Its local VM list is the source of truth. Tart can clone an existing local VM or pull and clone an OCI image, and APFS copy-on-write keeps initial clone cost low. `tart create` creates a macOS VM from an IPSW or a blank Linux VM; Linux installation then uses an ISO passed as a `tart run --disk` attachment.

[UTM's Mac library](https://docs.getutm.app/basics/basics/) presents VMs in a list and offers a new-VM wizard, a selected VM detail view, run controls, and folder selection. Its richer device options and support for other virtualization backends are UTM-specific; Tart Library only exposes what the installed Tart binary supports.

## Tart behavior that shaped this app

| Capability | Tart command | Tart Library surface |
| --- | --- | --- |
| Browse local VMs and cached images | `list --format json` | Searchable library, filters, running state |
| Inspect configuration | `get <vm> --format json` | Overview and settings |
| Create from IPSW or blank Linux | `create` | New VM sheet |
| Clone local or remote image | `clone` | New VM sheet and Clone action |
| Run with shared folders | `run --dir` | Per-VM Sharing tab, applied on next app launch |
| Configure hardware | `set` | Settings tab |
| Run, stop, suspend | `run`, `stop`, `suspend` | VM controls |
| Rename and delete | `rename`, `delete` | VM menu |
| Import and export | `import`, `export` | Library toolbar and VM menu |
| Registry and less common options | `login`, `logout`, `pull`, `push`, `prune`, `ip`, `exec`, and command flags | Tart commands sheet |

Tart's [directory-sharing documentation](https://tart.run/quick-start/#mounting-directories) describes `--dir` as a run argument. The app therefore stores share choices in its own JSON file and applies them when launching a VM from this UI. It never claims to modify Tart's VM configuration for folder sharing. The installed Tart 2.37.0 CLI help and read-only JSON queries were checked on this Mac; the code parses that version's numeric `list` disk fields and `get` configuration fields.

## Current boundaries

- The native VM display belongs to Tart. Starting a VM opens Tart's display window.
- Ordinary Tart clones have their own `disk.img` files. APFS can share disk blocks with the source through copy-on-write, but the source VM file is not a runtime dependency. Stacked clones use `manifest.json` plus `overlay.asif` and do depend on immutable base disk content. The Overview pane shows this distinction.
- A CLI command entered in the command sheet runs without a shell. Interactive terminal sessions such as `tart exec -i` and attached serial consoles still need Terminal.
- Commands that run for a long time show activity when they finish. A busy indicator remains visible while they run.
- Shared-folder preferences and clone relationships recorded by this app are local app metadata. Tart's local VM config does not expose a parent reference. For existing macOS VMs, the app infers a **likely clone** only when the complete configs match after removing the MAC address and one VM directory predates another. This is a heuristic, not proof of the exact cloning command or intermediate parent. The relationship can be confirmed, changed, or cleared in Overview without changing the VM.
