# Native macOS library pass

Implement the six approved improvements: unified VM toolbar, native Liquid Glass
navigation, OS artwork and collapsible VM families, grouped forms with preserved
unsaved edits, a layered pastry icon, and drag/drop plus keyboard and state feedback.

Keep the palette from the preceding review: berry #B01F67, frosting #FF82B8,
violet #826BDA, mint #64D9B3, adaptive system backgrounds. Rounded system type is
reserved for VM identity. Native body text and grouped forms carry configuration.
The pastry remains the distinctive visual element; avoid decorative glass on data.

Layout: unified toolbar above VM identity and persistent category navigation;
scrolling grouped settings below; sidebar retains searchable VM families and image
filters. Native glass is used on supported systems with conventional controls on
older macOS versions. Respect reduced motion and transparency preferences.

Edits are drafts until explicitly saved. Preserve drafts when changing VM or page,
do not overwrite them during inventory polling, and keep failed saves editable.
Imports dropped on the sidebar must review the name before importing. Folders
dropped on Sharing populate the form and require Add to persist. No automatic VM
starts, deletion, or disk modifications during review.

Verify draft comparison, VM family grouping (including cycles and missing bases),
file-drop validation, full Swift tests, release/icon compilation, native screen
review where unlocked, and a disposable Tart guest run with cleanup. Publish a PR
and merge after applicable checks pass, as requested.
