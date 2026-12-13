# Kiln artwork

The app icon, sidebar and guide share the smiling pastry inside a glowing kiln.
The Kiln wordmark carries the “Powered by Tart” credit.
The copper arch, golden hearth and floating sparks sit behind the three pastry
layers in Apple Icon Composer. The system supplies depth and lighting.
The README banner uses the same vectors over a San Francisco sunset.

`scripts/build-app.sh` uses Xcode's asset compiler to produce `Assets.car` and a
`KilnIcon.icns` compatibility fallback. The bundle uses `CFBundleIconName`; the app
must not override `NSApplication.applicationIconImage`, which would flatten the
layered appearance. Open `KilnIcon.icon` in Icon Composer to edit or preview it.
The build requires Xcode 26 or later (verified with the macOS 27 SDK).

The original sidebar mascot (TartMascot.png) was generated with the built-in image generation tool on October 2, 2026.

## Generation prompt

Use case: logo-brand. Asset type: macOS app icon and sidebar mascot for Tart Studio, a local virtual machine manager. Create one delightful cartoon frosted toaster pastry character, golden baked rounded rectangular pastry with crimped edges, glossy berry-pink frosting, a few colorful sprinkles, two simple dark eyes and a small confident smile. Modern polished 3D clay illustration with crisp simplified silhouette, soft dimensional highlights, subtle plum outline/shadow for readability at small sizes. Slight jaunty tilt, face front facing, centered in a square canvas with generous 12 percent clear padding. No arms or legs. Transparent background. No text, no lettering, no packaging, no brand logo, no extra objects. Icon should be recognizable at 32 pixels and feel playful but suitable for a premium Mac developer app.

## UI direction

The mascot is the visual focus; the VM controls remain compact and familiar. Berry (#B02166, light mode / #FF82B8, dark mode) marks primary actions, violet (#826BDA) marks VM hardware, and mint (#147559 / #63D9B3) marks running machines. System window and control colors provide adaptive neutral backgrounds. SF Rounded supplies the title hierarchy; system text supplies readable controls and metadata. Glass panels have continuous rounded corners, with opaque surfaces when Reduce Transparency is enabled. No continuous decorative animation is used.
