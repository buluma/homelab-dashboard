# App icon

`AppIcon.png` is the original transparent artwork, generated with the built-in imagegen tool.
`AppIcon.icns` contains the macOS Dock and Finder icon sizes. Regenerate it with
`./scripts/build-icon.sh` after changing the artwork. The app bundle includes it through
`CFBundleIconFile` in `scripts/build-app.sh`.

## Generation prompt

Use case: logo-brand. Create a single polished macOS Dock app icon for Homelab Dashboard, a native Liquid Glass server monitoring app. Square 1024x1024 canvas with real transparent background outside the icon. Center a rounded-square charcoal and midnight navy glass tile, occupying about 84 percent of canvas, with macOS-style rounded corners, subtle dimensional edge and restrained soft shadow. Within it, three stacked frosted glass server drawers, crisp silver-blue rims, one small glowing amber status indicator on each drawer, small understated ventilation details. Minimal front-facing composition, strong recognizable silhouette at 32px, premium Apple-like material craft, subtle cool blue glass refraction with warm amber highlights matching orange dashboard accent. No text, letters, watermark, chart, extra objects, mockup, surrounding UI or perspective rotation. Deliver only the icon artwork.
