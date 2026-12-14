<div align="center">

<img src="docs/icon.png" width="160" alt="Action Replay icon">

# Action Replay

**Circle the bug. Hand it to your AI.**

A native macOS app for marking up screen recordings frame by frame, so an AI agent can see *exactly* what went wrong,
on which frame and where.

[![Download](https://img.shields.io/badge/Download-Action%20Replay%201.0-7B61FF?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/genericmilk/action-replay/releases/latest/download/Action-Replay-1.0.dmg)

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black?logo=apple)
![Universal](https://img.shields.io/badge/Apple%20Silicon%20%2B%20Intel-universal-555)
![Swift](https://img.shields.io/badge/Swift-SwiftUI-F05138?logo=swift&logoColor=white)
![MCP](https://img.shields.io/badge/MCP-server%20built%20in-0A84FF)

</div>

---

"The button jumps when you hover it" is hard to explain in words. A screen recording helps, but your AI still has to
work out *which* of 4,000 frames you mean and *which* pixels matter.

Action Replay fixes that. Open the recording, swipe through it a frame at a time on your trackpad, and draw on the
frames that show the problem: circles, boxes, arrows, scribbles and text. Add a comment to the frame and a note to
each mark. Your agent then gets frame numbers, timestamps, pixel coordinates, plain-English descriptions and images
with your marks drawn on. It can read them directly over MCP, or you can export them as files.

```mermaid
flowchart LR
    A["🎬 Screen recording"] --> B["Action Replay<br/>scrub · circle · comment"]
    B -- "MCP (live)" --> C["🤖 Claude Code · Codex · Cursor…"]
    B -- "⌘E export" --> D["annotations.json<br/>+ annotated PNGs"]
    D --> C
```

## Features

- **Trackpad scrubbing.** Two-finger swipe to move frame by frame, with adjustable sensitivity, acceleration and momentum.
- **Six markup tools.** Pen, arrow, circle, box, text and select. Hold ⇧ for perfect circles and squares and 45° arrows.
- **Numbered badges.** Every mark gets a label that matches its entry in the JSON, so image and data line up.
- **Comments and notes.** One comment per frame and a note per mark, written in the inspector.
- **Built-in MCP server.** Agents can list your sessions, read your markings and pull any frame as an image.
- **Built for AI export.** Exports carry a self-describing JSON schema, full-resolution raw and annotated stills, and a Markdown summary.
- **Autosave.** Close the app, come back tomorrow, and your marks are still there.
- **Quick share.** ⇧⌘C copies the annotated frame, ready to paste into any chat.

## Install

1. [Download the DMG](https://github.com/genericmilk/action-replay/releases/latest) and drag **Action Replay** to
   **Applications**.
2. The app isn't notarized yet, so the first time you open it macOS will refuse. Go to
   **System Settings → Privacy & Security** and click **Open Anyway**, or run:

   ```sh
   xattr -dr com.apple.quarantine "/Applications/Action Replay.app"
   ```

## Connect your AI agent (MCP)

Action Replay ships an [MCP](https://modelcontextprotocol.io) server inside the app bundle. It reads your autosaved
sessions, so the app doesn't even need to be open.

**Claude Code**

```sh
claude mcp add action-replay -- "/Applications/Action Replay.app/Contents/MacOS/action-replay-mcp"
```

**Any other MCP client** (stdio)

```json
{
  "mcpServers": {
    "action-replay": {
      "command": "/Applications/Action Replay.app/Contents/MacOS/action-replay-mcp"
    }
  }
}
```

You can also go to **Settings (⌘,) → AI Agents (MCP)** in the app, which copies either of these for you.

| Tool | What it does |
| --- | --- |
| `list_sessions` | Lists the videos you've annotated, most recently edited first, with their marked frame numbers |
| `get_annotations` | Returns the full annotation JSON for a video; `include_images` attaches up to 8 annotated frames |
| `get_frame_image` | Returns any frame (by `frame` or `seconds`), annotated or raw, with its comment and mark descriptions |
| `open_in_app` | Opens the video in Action Replay at a specific frame, so the agent can show you what it means |

Every tool takes an optional `video` (a full path or just the file name). Without it, they use your most recently
edited video, so for an agent "look at what I just marked up" *just works*.

> **Tip:** Try: *"Use Action Replay to look at the bug I marked up and fix it."*

## Using it

| Action | How |
| --- | --- |
| Open a video | ⌘O, drag a file onto the window, or *Open With → Action Replay* in Finder |
| Scrub | Two-finger swipe over the video or the filmstrip (left/up = forward) |
| Step frames | ← / → (⇧ for 10 frames), or ⌥← / ⌥→ |
| Play / pause | Space |
| Tools | **V** select · **P** pen · **A** arrow · **C** circle · **R** box · **T** text |
| Edit | Select tool to move, Delete to remove, ⌘Z / ⇧⌘Z to undo/redo. Picking a colour recolours the selected mark |
| Jump between annotated frames | **[** and **]**, or click a frame in the sidebar |
| Export for AI | ⌘E |
| Copy / save the current frame | ⇧⌘C / ⇧⌘E |

Sessions are autosaved to `~/Library/Application Support/Action Replay/Sessions/`.

## Export format

⌘E writes a folder that you can drop into any chat or repo:

```
<video> – Annotations/
  annotations.json
  README.md
  stills/frame-000022.png
  stills/frame-000022-annotated.png
```

`annotations.json` (schema `action-replay.annotations/v1`) starts with a `guide` that explains the coordinate system
to the model. Then come the `video` metadata and one entry per annotated frame:

```json
{
  "frameIndex": 22,
  "timestampSeconds": 0.7333,
  "timecode": "00:00:00.733",
  "comment": "Submit button slides right every frame; it should stay put.",
  "stills": { "raw": "stills/frame-000022.png", "annotated": "stills/frame-000022-annotated.png" },
  "annotations": [
    {
      "label": 1,
      "type": "ellipse",
      "description": "Red circle around the region centred at (354, 385), spanning x 209–498, y 322–448.",
      "note": "this button",
      "color": "red",
      "boundingBox": { "x": 209, "y": 322.2, "width": 289.4, "height": 125.4 },
      "normalizedBoundingBox": { "x": 0.1633, "y": 0.4475, "width": 0.2261, "height": 0.1742 },
      "geometry": { "center": { "x": 353.7, "y": 384.9 }, "radiusX": 144.7, "radiusY": 62.7 }
    }
  ]
}
```

Coordinates are pixels in the video's display resolution, with the origin at the top-left. The shape of `geometry`
depends on `type`:

- `ellipse`: `center` and radii
- `rectangle`: the bounding box
- `arrow`: `from` and `to` (the arrow points at `to`)
- `freehand`: simplified `points`
- `text`: `text`, `position` and `fontSize`

## Build from source

Requires Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
./scripts/build.sh          # → build/Action Replay.app (universal, ad-hoc signed)
./scripts/build-dmg.sh      # → build/Action-Replay-1.0.dmg (builds the app too)
# or
xcodegen generate && open ActionReplay.xcodeproj
```

- **Signing.** To sign with a Developer ID, set `SIGNING_IDENTITY='Developer ID Application: Your Name (TEAMID)'`.
  The scripts don't notarize.
- **DMG.** `--skip-build` packages the existing app. Building the DMG needs a logged-in desktop, so that Finder can
  save the window layout. The artwork lives in `packaging/`; regenerate it with
  `swift scripts/make-dmg-background.swift packaging`.

### Project layout

| Path | What's there |
| --- | --- |
| `ActionReplay/` | The SwiftUI app: model, views, exporter, renderer |
| `MCPServer/` | The `action-replay-mcp` stdio server. It shares the model, exporter and renderer with the app, so frame numbers and drawn marks match exactly |
| `scripts/` | Build, DMG and artwork scripts |
| `project.yml` | XcodeGen spec for both targets |
