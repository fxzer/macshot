# macshot

<p align="center">
  <img src="assets/logo.svg" alt="macshot logo" width="180"/>
</p>

<p align="center">
  <b>Fast, focused native macOS screenshot & annotation tool</b><br/>
  Pure Swift + AppKit + Metal · No Electron · Zero bloat
</p>

<p align="center">
  <a href="README.md">简体中文</a> · <b>English</b>
</p>

<p align="center">
  <a href="https://github.com/fxzer/macshot/releases/latest">Download</a> ·
  <a href="https://github.com/fxzer/macshot/blob/main/CHANGELOG.md">Changelog</a> ·
  <a href="https://github.com/fxzer/macshot/blob/main/PRIVACY.md">Privacy Policy</a>
</p>

> Forked from [sw33tLie/macshot](https://github.com/sw33tLie/macshot) and heavily evolved. We stripped out screen recording, built-in translation, and locale bloat to focus purely on **precision capture, effortless annotation, studio-grade beautification, lossless Retina fidelity, and instant response**.

<p align="center">
  <img src="assets/preview.png" alt="macshot preview" width="700"/>
</p>
<p align="center">
  <img src="assets/setting.png" alt="macshot settings" width="700"/>
</p>

---

## Key Improvements Over Upstream

### 1. Metal OKLab Beautify Engine: Wide-Gamut, Banding-Free, Pixel-Sharp
- **Custom Metal OKLab Compute Shader**: Renders 5-lobe Gaussian light fields with dual-octave domain warping in perceptual Display P3 → OKLab space, layered with triangular IGN dithering and tunable micro-grain (`0–35`) — cutting 8-bit max banding runs from `38 px` down to `5 px`.
- **30 Perimeter-Anchored P3 Presets**: Light lobes are positioned around outer corners and edges so foreground screenshots never block the color field. Row 1 features 6 airy pastel boundary styles designed specifically to frame white documents and social feeds cleanly.
- **Physical Elevation & Adaptive Glass Rim**: Dual-layer contact + ambient shadows paired with luminance-adaptive `0.5 / 1.0 pt` glass edge highlights.
- **Device Pixel-Snapping**: Both live preview and final export align padding and content origins to integer device pixels, eliminating sub-pixel resampling blur on sharp UI text.

### 2. Snipaste-Inspired Capture & Annotation Flow
- **Hold `Option` for Instant Region Detection**: Switch on the fly during selection to detect multi-color web cards, media containers, `1 px` bordered panels, and multi-section dialogs without divider lines cutting the selection short.
- **Zero-Interference Native Capture Timing**: Matches macOS `Cmd+Shift+4` sequencing — never steals focus or flashes windows before capture, preserving hover tooltips, open dropdown menus, and system sheets intact.
- **Aspect Ratio Lock & Size Snapping**: Press `0`–`9` to lock preset or custom decimal ratios, `R` to flip orientation, edit width/height directly, and auto-snap to `50 / 100 px` increments.
- **Frictionless Editing**: Drag anywhere inside a selection to reposition it; scroll wheel adjusts selected annotation thickness/size (`Cmd+scroll` zooms canvas); right-click opens a quick swatch palette; 6-handle smart text box scales proportionally or reflows width without clipping or jitter; editor crop box covers the full canvas by default and applies automatically on save/copy.

### 3. Overlap-Verified Scroll Capture
- **Pixel-Verified Seam Stitching**: Uses Vision alignment as candidates and actual pixel overlap as the source of truth, stitching raw pixels from the middle of the overlap zone to keep sticky headers, footers, and floating buttons from repeating.
- **Decoupled Preview & Low-Memory Long Captures**: Preview rendering runs off the capture queue; frame settlement uses native `8×8` block hashing (`3.22 → 0.13 ms` on 5K); strips beyond the 128 MiB budget spill to lossless LZ4 temporary blocks and composite once without resampling.

### 4. Seamless macOS Workflow & True Retina Output
- **History Panel Instant Paste & Quick Edit**: Open with `Cmd+Shift+H`, browse with arrow keys, and hit `Enter` to atomically copy and paste directly into the active cursor. Hover any card for a one-click top-right editor button.
- **Native Finder Services**: Built-in `NSServices` adds a clean "Open in MacShot Editor" action directly to Finder's context menu for any image.
- **143× Faster Chinese/English OCR + Silent OCR**: Explicitly scopes Vision to `[zh-Hans, zh-Hant, en]` (4800×2800 cold start `66.2 s → 0.46 s`), plus a Silent OCR mode that copies recognized text without opening a window.
- **True DPI Metadata & Raycast Compatibility**: Every export path (save, copy, upload, history reload) writes accurate Retina DPI (`144 dpi` on 2× displays) so pasted screenshots stay crisp. Clipboard writes clean lossless PNG only — full thumbnail support in Raycast and zero paste errors in Electron/Web apps.

### 5. Intentional Minimalism & Measured Performance
- **Focused Scope**: Removed screen video recording (17 files, 4,660+ lines) and translation engines; streamlined localization to English & Simplified Chinese only, dropping microphone and camera permissions.
- **Verified Hot-Path Gains**:
  - Core Animation backdrop/dimming compositing + parallel background pre-capture: 1080p first-frame P50 `33.3 → 21.2 ms`;
  - Zero-copy native frame reuse for unannotated full captures: 1080p `1.96 → 0.019 ms`;
  - Background history thumbnails + bounded byte-budget caches: cold read of 12× 5K previews median `723.6 → 53.9 ms` (~13.4× faster).

---

## Installation

Download the latest `.zip` from [Releases](https://github.com/fxzer/macshot/releases), unzip, and drag `MacShot.app` to `/Applications`.

> For unsigned builds, right-click `MacShot.app` in Finder and choose **Open** on first launch.

## Quick Start

1. Launch macshot — it lives quietly in the menu bar
2. Press `Cmd+Shift+X` to capture (hold `Option` for region snap, `Tab` for window snap, `F` for fullscreen)
3. Annotate with the toolbar, then press `Cmd+C` to copy or `Enter` for your default action
4. Press `Esc` to cancel

## Raycast / Alfred / URL Scheme

macshot registers the `macshot://` URL scheme for **Raycast Quicklinks**, **Alfred**, and **Shortcuts**:

- `macshot://capture-area` — Capture area
- `macshot://capture-fullscreen` — Capture fullscreen
- `macshot://quick-capture` — Quick capture
- `macshot://ocr` — OCR text extraction
- `macshot://scroll-capture` — Scroll capture
- `macshot://history` — Open history panel
- `macshot://settings` — Open preferences
- `macshot://open?file=/absolute/path/to/image.png` — Open an image in the editor

---

<details>
<summary><b>Full Feature List</b></summary>

### Capture
- **Area / Fullscreen / Delayed Capture**: 3/5/10/30s countdowns, remember last selection, on-demand multi-monitor stitching
- **Window & Region Snapping**: `Tab` toggles window snap; hold `Option` for sub-window cards, media frames, and nested panels
- **Scroll Capture**: Manual or auto vertical scrolling with live preview and configurable height cap
- **Quick Capture & OCR**: `Cmd+Shift+S` instant save/copy; `Cmd+Shift+T` instant OCR; menu bar Silent OCR

### Annotation & Editor
- **Drawing Tools**: 5 arrow styles (right-click for multi-point curves), rectangles/ellipses (stroke/fill/rounded/random gradient), pressure-sensitive pencil with smoothing, OCR text-snapping highlighter, auto-incrementing numbers, stamps & categorized emoji picker
- **Redaction**: Pixelate, Gaussian blur, solid fill, and smart erase; auto-redact PII, faces, or text-only (history retains flattened output for redacted captures)
- **Utilities**: Pixel ruler (`1`/`2` auto-measure), 2× pointer loupe, eyedropper (`C` to copy, `Shift` to toggle HEX/RGB), QR/barcode detection, snap alignment guides
- **Standalone Editor**: Stitch additional captures onto the canvas, crop, flip H/V, smooth 0.1×–8× zoom, non-destructive color adjustments & presets, color invert, and Apple Vision background removal (macOS 14+)

### Export & Uploads
- **Formats**: PNG, JPEG, HEIC, WebP with quality slider, optional 1× Retina downscale, sRGB profile, and custom token filename templates
- **Cloud Uploads**: Google Drive, S3-compatible (Cloudflare R2, AWS S3, MinIO, Backblaze B2), CloudFlare ImgBed, imgbb (with confirmation prompt)
- **Desktop Tools**: Pin floating screenshots on top, auto-dismissing preview thumbnails, editable annotation history with drag-and-drop and Quick Look

</details>

<details>
<summary><b>Keyboard Shortcuts</b></summary>

**Global Hotkeys** (customizable in Preferences)

| Shortcut | Action |
| :--- | :--- |
| `Cmd+Shift+X` | Capture area |
| `Cmd+Shift+F` | Capture fullscreen |
| `Cmd+Shift+S` | Quick capture |
| `Cmd+Shift+T` | OCR capture |
| `Cmd+Shift+H` | Show history panel |

**During Capture & Editing**

| Shortcut | Action |
| :--- | :--- |
| `Tab` / Hold `Option` | Toggle window snap / local region detection |
| `F` | Capture fullscreen (in snap mode) |
| `0`–`9` / `R` | Lock aspect ratio (`0` = free) / invert ratio |
| `C` / `Shift` | Copy color under cursor / toggle HEX & RGB |
| `Scroll` / `Cmd+Scroll` | Resize selected annotation / zoom canvas |
| `Space` (while drawing) | Reposition shape without resizing |
| `Enter` / `Cmd+C` / `Cmd+S` | Confirm default action / Copy / Save |
| `Cmd+Z` / `Cmd+Shift+Z` | Undo / Redo |
| `a` `l` `p` `m` `r` `o` `t` `n` `b` `i` `g` `s` `e` | Arrow / Line / Pencil / Marker / Rect / Ellipse / Text / Number / Redact / Sampler / Stamp / Select / Open in Editor |

</details>

---

## Requirements & Permissions

- **macOS**: 13.0 (Ventura) or later
- **Required**: **Screen Recording** permission (prompted on first capture)
- **Optional**: **Accessibility** permission (only needed for auto-pasting on `Enter` from the History Panel)

## Star History

[![Star History Chart](https://api.star-history.com/svg?repos=fxzer/macshot&type=Date)](https://star-history.com/#fxzer/macshot&Date)

## Credits & License

Forked from [sw33tLie/macshot](https://github.com/sw33tLie/macshot). Licensed under [GPLv3](LICENSE).
