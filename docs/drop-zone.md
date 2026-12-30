# Drop zone and shelf

## Drop zone

Drag files, images, links or text from another app to the bar, and the drop zone opens a row of targets under it. As the drag comes within reach, the bar swells toward it, under the pointer; a see-through bar, or [Melt](themes.md#melt)'s sheet, shows a droplet instead, and with Reduce Motion on, the swell fades in rather than grows. Move onto a target and let go:

- **Shelf** (`shelf`) keeps what you dropped on the [shelf](#shelf) and opens it right away, ready to drag out or transform.
- **Copy Path** (`copy`) puts the files' paths on the clipboard, one per line, or **Copy Text** the text or link.
- **Save Image** (`image`) converts each image to the selected JPEG, PNG, WebP or HEIC format (labeled **Save JPEG**, **Save PNG**, **Save WebP**, or **Save HEIC** in the overlay) and writes it beside the original as *name optimized* with that format's extension, shrunk to the longest side you choose and without its metadata, such as the camera, the date or where a photo was taken. An image with no file, such as one dragged from a browser, or one in a folder StableBar can't write to, is written to the shelf's folder. If some images can't be converted, the others still are. The new files go on the shelf and open it.
- **Share…** (`share`) opens the macOS share menu, and **AirDrop** (`airDrop`) sends the files or links with AirDrop.
- **Remove BG** (`removeBackground`) isolates the foreground subject of dropped images on-device using macOS Vision and places transparent PNG cutouts on the shelf.
- **Reduce PDF** (`reducePDF`) creates compressed PDF copies using `dropZone.shelf.pdfQuality` (`light`, `balanced`, or `small`) and places the smaller copies on the shelf. A PDF that can't get at least 5% smaller stays as it is: StableBar says **PDF already compact**, makes no copy and shows the original on the shelf.
- **Read Text** (`extractText`) extracts text from dropped images or PDFs using Vision OCR, copies it to the clipboard, and adds it to the shelf.
- **Compress** (`compressVideo`) shrinks dropped videos using `dropZone.shelf.videoPreset` (`hd1080`, `hd720`, or `hevc`) and places the smaller copies on the shelf. A copy is kept only if it's at least 5% smaller and, when StableBar held it below the preset's own size (see `shelf.videoPreset` below), if it still looks like the original. Otherwise StableBar says **Video already compact**, makes no copy and shows the original on the shelf.
- **Zip** (`zip`) archives dropped files or folders into a `.zip` file on the shelf.
- Scripts of your own, below.

Only targets that can handle what you're dragging appear—for example, with the default built-in targets, dragging a PDF shows **Reduce PDF** and **Read Text** without image targets like **Remove BG** or **Save Image**, and dragging plain text shows **Shelf**, **Copy Text**, and **Share…** (plus any custom script whose filters accept text). If none of your configured targets match what you're dragging, the overlay stays hidden. Dragging back off the bar and the targets closes them. Dropping files or links on a [docked app](widgets.md#docked-apps)'s icon opens them in that app and slides it out, whether the drop zone is on or not. StableBar's own drags, such as moving widgets while you edit the bar or windows between workspaces, work as before.

```json
{ "dropZone": { "enabled": true,
    "targets": ["shelf", "copy", "image", "removeBackground", "reducePDF", "share", "airDrop",
                { "id": "upload", "title": "Upload", "symbol": "icloud.and.arrow.up", "command": "~/bin/upload \"$@\"", "types": ["public.image"], "extensions": ["pdf"] }],
    "image": { "format": "jpeg", "quality": 0.8, "maxSize": 2400 },
    "shelf": { "pdfQuality": "balanced", "videoPreset": "hd1080", "autoCatchScreenshots": false, "persistPinned": true, "autoRemoveAfterDrag": false } } }
```

- `enabled` turns the overlay on; it's off until you turn it on in **Settings → Labs → Drop zone**.
- `targets` lists the slots in order. Omitted, all built-in targets are available and filtered to what's being dragged. A script runs `command` with the dropped files' paths as its arguments, so write `"$@"` in the shell and paths with spaces or quotes stay whole. The paths also come in `STABLEBAR_DROP_FILES`, one per line, and dropped text or links in `STABLEBAR_DROP_TEXT`. `types` (uniform type identifiers such as `public.image`) and `extensions` choose the files it takes; with neither it takes any files, text or links, but not an image that has no file. Run on a mixed selection from the shelf, a script with either gets only the files it takes. If you change or remove a script while it waits behind another action, it doesn't run. A package that adds a script asks before it installs, as one with any command does.
- `image.format` is `jpeg`, `png`, `webp` or `heic`, `image.quality` 0.1 to 1, and `image.maxSize` the longest side in pixels, 2400 unless you set it. WebP and HEIC need a macOS that writes them.
- `shelf.pdfQuality` sets the default preset for **Reduce PDF Size** (`light`, `balanced` or `small`, default `balanced`).
- `shelf.videoPreset` sets the default preset for **Compress Video** (`hd1080`, `hd720` or `hevc`, default `hd1080`). When a preset alone would leave a video near its size or make it bigger, StableBar aims for about 60% of the original's size instead.
- `shelf.autoCatchScreenshots` watches macOS's screenshot folder and adds new screenshots to the shelf automatically. Turning it on prompts macOS once for access to your screenshot folder (Desktop by default).
- `shelf.persistPinned` keeps pinned shelf items across restarts (on by default), stored under `~/Library/Application Support/StableBar/Shelf`. Turning it off deletes the saved pins, and so does [Uninstall](getting-started.md#uninstall). If StableBar can't read the saved list, turning it off keeps the list beside the original as `pinned-unreadable.json`.
- `shelf.autoRemoveAfterDrag` removes unpinned items once you drop them into another app (off by default).

## Shelf

Dropping on **Shelf** (or running a built-in drop target) opens the shelf directly where you dropped. You can also drop files, images, links or text straight onto the open shelf, or press the clipboard button in the header to paste what's on the clipboard.

Each item shows a live thumbnail (with a checkerboard behind transparent cutouts) and metadata such as file size, dimensions, PDF page count, or video duration. Click a file's thumbnail, or Force Click its thumbnail or row, to toggle **Quick Look** beside the shelf without leaving your current app. On a trackpad, twist two fingers over an image or PDF row to rotate it live in 90° steps (releasing commits the rotated copy), swipe a row right to pin or unpin it or left to remove it, and push two fingers, or turn a mouse wheel, toward the bar, over the shelf or empty bar space, to tuck or close it; a list long enough to scroll scrolls instead, so push on its header. While the drop zone is on, a Shelf widget is on the bar or something waits on the shelf, pulling two fingers, or turning the wheel, away from empty bar space or the notch swells the bar's tongue and opens the shelf there (configurable under **Settings → Hover & motion → Trackpad gestures**).

### Quick actions on shelf items

Hover an item for its primary one-click action, or click **`…`** (or right-click) for every action matching its type—including any custom scripts from `dropZone.targets`:

- **Images:** Remove Background, Extract Text (OCR), Convert & Resize (PNG, JPEG, WebP, HEIC, 1920 px, 1080 px, 50%), Strip Metadata (EXIF/GPS), Rotate 90°, Save as PDF, Scan QR / Barcode.
- **PDFs:** Reduce PDF Size (Light / Balanced / Small, showing before → after size savings), Extract Text (OCR), Export Pages as PNG, Split Pages, Rotate 90°, Strip Metadata, Lock with Password.
- **Video:** Compress Video (1080p / 720p / HEVC, showing before → after size savings), Convert to GIF, Mute (Strip Audio), Extract Audio (M4A).
- **Archives:** Compress (Zip) any file or folder, Unzip `.zip` archives straight onto the shelf.
- **Links & text:** Clean Tracking Parameters, Generate QR Code, Copy Markdown Link, Save as `.txt` or `.md`, Format JSON.
- **File actions:** Quick Look, Save Beside Original (for transformed copies), Rename (for shelf-owned files), Share…, AirDrop, Copy File / Copy Path, Open, Reveal in Finder, and Pin to Top.

### Multi-item staging, pinning and undo

- **Drag All / Drag Selected:** When two or more items wait on the shelf, drag the **Drag All** pill (or select items with the checklist button or ⌘-click and drag any selected row) to drop them all together into Finder, Mail, Slack, or a browser.
- **Batch actions:** Zip selected files, Merge multiple PDFs, Combine Images to PDF, batch Remove Background / Reduce PDF / Optimize Images, or Share / AirDrop all at once from the footer bar. Actions that make files, and scripts, wait their turn when another is running: they find files you pin or rename meanwhile, and report any that were deleted or replaced.
- **Pin & Undo:** Pinning an item keeps it at the top, protects it from **Clear** (when only pinned items remain, the button becomes **Clear Pinned**, or Option-click **Clear** to remove pinned items too), and saves it across restarts when `shelf.persistPinned` is on. Removing items or clearing the shelf offers an inline **Undo** bar. `--shelf --clear`, the command palette's **Clear Shelf**, and the edge tab's **Clear Shelf** empty the whole shelf, pinned items included.

Without a **Shelf** widget on a display, clicking away or pressing the tuck button folds the shelf into a compact tab at the bar's edge (or under the notch on a notched display) on every display without one while items wait there—leaving the bar's own layout untouched. Click any tab to reopen the shelf on that display, right-click it to clear, or drop more files directly onto it; once empty, the tabs disappear.

If you prefer a permanent spot in the bar, add the **Shelf** widget: it shows a tray with how many items wait on the shelf, and clicking away closes the shelf back into it. Drop files or links on the tray or on its list to add them. The shelf keeps the last 50 items until you clear it or quit StableBar; an item that would make 51 pushes out the oldest unpinned item. Removing an item deletes only a file the shelf made itself, such as a browser image or a transformed copy. Dragging over the bar while the shelf is open closes it.

`StableBar --shelf` lists the items, `--shelf --open` and `--shelf --close` show or hide the list, and `--shelf --clear` empties it. The [command palette](command-palette.md) offers **Open Shelf** and **Paste to Shelf** while the drop zone is on, a Shelf widget is on the bar or the shelf holds items, and **Clear Shelf** while it holds items. It also finds each item by name, and **Show on Shelf** under **⌘K** opens the shelf at it. During a screen share, [Autopilot](autopilot.md) can mask the shelf, which hides it and keeps the drop zone closed.
