# Drop zone and shelf

## Drop zone

Drag files, images, links or text from another app to the bar, and the drop zone opens a row of targets under it. As the drag comes within reach, the bar swells toward it, under the pointer; a see-through bar shows a droplet instead, and with Reduce Motion on, the swell fades in rather than grows. Move onto a target and let go:

- **Shelf** keeps what you dropped on the [shelf](#shelf) and opens it right away, ready to drag out.
- **Copy Path** puts the files' paths on the clipboard, one per line, or **Copy Text** the text or link.
- **Save as JPEG** (or PNG or WebP) converts each image and writes it beside the original as *name optimized.jpg*, shrunk to the longest side you choose and without its metadata, such as the camera, the date or where a photo was taken. An image with no file, such as one dragged from a browser, or one in a folder StableBar can't write to, is written to the shelf's folder. If some images can't be converted, the others still are. The new files go on the shelf and open it.
- **Share…** opens the macOS share menu, and **AirDrop** sends the files or links with AirDrop.
- Scripts of your own, below.

A target that can't take what you're dragging is dimmed. Dragging back off the bar and the targets closes them. Dropping files or links on a [docked app](widgets.md#docked-apps)'s icon opens them in that app and slides it out, whether the drop zone is on or not. StableBar's own drags, such as moving widgets while you edit the bar or windows between workspaces, work as before.

```json
{ "dropZone": { "enabled": true,
    "targets": ["shelf", "copy", "image", "share", "airDrop",
                { "id": "ocr", "title": "Read Text", "symbol": "text.viewfinder", "command": "~/bin/ocr \"$@\"", "types": ["public.image"], "extensions": ["pdf"] }],
    "image": { "format": "jpeg", "quality": 0.8, "maxSize": 2400 } } }
```

- `enabled` turns the overlay on; it's off until you turn it on in **Settings → Labs → Drop zone**.
- `targets` lists the slots in order. A script runs `command` with the dropped files' paths as its arguments, so write `"$@"` in the shell and paths with spaces or quotes stay whole. The paths also come in `STABLEBAR_DROP_FILES`, one per line, and dropped text or links in `STABLEBAR_DROP_TEXT`. `types` (uniform type identifiers such as `public.image`) and `extensions` choose the files it takes; with neither it takes any files, text or links, but not an image that has no file. A package that adds a script asks before it installs, as one with any command does.
- `image.format` is `jpeg`, `png` or `webp`, `image.quality` 0.1 to 1, and `image.maxSize` the longest side in pixels, 2400 unless you set it. WebP needs a macOS that writes it.

## Shelf

Dropping on **Shelf** (or converting an image) opens the shelf directly where you dropped, so you can drag items out to any app, copy them, or remove them; **Clear** empties the shelf.

Without a **Shelf** widget on a display, clicking away or pressing the tuck button folds the shelf into a compact tab at the bar's edge (or under the notch on a notched display) on every display without one while items wait there—leaving the bar's own layout untouched. Click any tab to reopen the shelf on that display, right-click it to clear, or drop more files directly onto it; once empty, the tabs disappear.

If you prefer a permanent spot in the bar, add the **Shelf** widget: it shows a tray with how many items wait on the shelf, and clicking away closes the shelf back into it. Drop files or links on the tray or on its list to add them. The shelf keeps the last 50 items until you clear it or quit StableBar; an item that would make 51 pushes out the oldest. Removing an item deletes only a file the shelf made itself, such as an image dragged from a browser. Dragging over the bar while the shelf is open closes it.

`StableBar --shelf` lists the items, `--shelf --open` and `--shelf --close` show or hide the list, and `--shelf --clear` empties it. The [command palette](command-palette.md) offers **Open Shelf** and **Clear Shelf** while it holds items. During a screen share, [Autopilot](autopilot.md) can mask the shelf, which hides it and keeps the drop zone closed.
