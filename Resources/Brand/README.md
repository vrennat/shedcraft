# Shedcraft • Tape deck

Open [preview.html](preview.html) to see the responsive website or [social.html](social.html) to view the sharing card. Both work offline. The GitHub links open the app repository.

The amber reels and ivory transport keys are the signature of the Shedcraft app icon. Use the full deck in the Dock and the website hero. For headers and small placements, use the [reel mark and wordmark](logos/lockup.svg). The orange play key supplies the accent for interactive controls.

## Voice

Lead with a musical task. Use concrete words like bar, key, loop and count-in. Write Shedcraft as one word with a capital S.

- **Headline** — Learn songs by ear.
- **Short description** — A free, open-source Mac app for practicing and transcribing music from your own recordings.
- **Drum lock** — Change the key while the drums keep their original pitch and timing.
- **Auto-restart** — Lose your place mid-phrase? Stop playing and Shedcraft counts you back in. It waits through rests and held notes.
- **Local files** — Practice offline on your Mac. Your recordings stay on your machine.

Before using the copy in a release, check which features are shipping. The development plan allows diagnostic telemetry in pre-1.0 builds. Reserve any promise of no telemetry for a verified build with it removed. Optional model downloads and online playback need a connection. Avoid absolute claims that nothing ever goes online.

## Handing off the assets

- **macOS/AppIcon.appiconset** contains ten PNGs plus Contents.json. Use the folder in the app's asset catalog. The 16 and 32 pixel renditions use a slightly larger image area. Keep the transparent margin intact.
- **macOS/Shedcraft.icns** is the compiled alternative for a bundle that uses a standalone icon. **Shedcraft.iconset** is the input to Apple's iconutil. The tiny 1× images in the ICNS can have slightly darker translucent edges after conversion. Prefer the PNG catalog for Xcode.
- **original.png** is the 1254 × 1254 generated instrument artwork. It is a transparent raster master. **web/app-icon.png** is the normalized 1024 × 1024 export. Use **web/app-icon.webp** for the page hero. The tilt and shadow live in the page CSS.
- **logos/** contains outlined SVG marks, wordmarks and horizontal combinations. Choose the default on light backgrounds, reverse on dark and black for single-ink printing. Transparent PNG fallbacks are included. Leave at least half the height of the capital S clear on all sides. Below 128 CSS pixels wide, use the mark alone. Below 24 pixels, use the favicon.
- **web/** contains the transparent browser icons, a simplified vector alternative, touch and manifest icons, social avatar, 1200 × 630 sharing card, CSS colors and a manifest. Use the ICO for the detailed hardware favicon. The SVG is the simpler graphic option.
- **web/features/** holds six 32-unit stroke icons. Inline them at 24–40 CSS pixels to inherit currentColor. Add an accessible label or use aria-hidden when a visible label already supplies the meaning.
- **preview.html** and **social.html** are working art direction examples. Keep the web and logos folders next to both HTML files. The social template uses a fixed 1200 × 630 canvas. **proofs/** has phone and desktop captures.
- **web/fonts/** includes Latin WOFF2 files with their individual licenses. Keep each license with its font when distributing it. The SVG logos need no font files.

## Color and type

| Theme | Ink | Paper | Paint | Signal | Trim | Display face |
|---|---|---|---|---|---|---|
| Tape deck | #2E211B | #FBF5EA | #F66A0B | #AB3D04 | #E8DCCA | Inter 710 |

Set body text in Inter 420–500 and small instrument labels in IBM Plex Mono 500. Sans.woff2 contains Inter and Mono.woff2 contains IBM Plex Mono. Use ink on paper for reading text. Reserve bright orange for controls, marks and punctuation. Pair orange buttons with dark ink. Use the darker signal color for small links in the Tape deck palette. Keep highlights and cast shadows on the objects and keys. Leave the typography flat.

## Web placement

This example assumes the contents of the web folder are served at /brand/. Set the sharing image to the absolute public URL when the host is known.

```html
<link rel="icon" href="/brand/favicon.ico" sizes="16x16 32x32 48x48 64x64">
<link rel="apple-touch-icon" href="/brand/apple-touch-icon.png">
<link rel="manifest" href="/brand/site.webmanifest">
<link rel="stylesheet" href="/brand/colors.css">
<meta property="og:title" content="Shedcraft — Learn songs by ear">
<meta property="og:description" content="Free, open-source music practice and transcription for Mac.">
<meta property="og:image:width" content="1200">
<meta property="og:image:height" content="630">
```

The app artwork was generated for Shedcraft. The vector symbols were drawn separately, with the wordmarks outlined from the fonts listed above. The artwork has no separate license declaration in this handoff. Confirm the intended artwork license before public distribution. No app source or release settings are part of this package.
