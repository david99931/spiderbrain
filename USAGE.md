# Spiderbrain — How to Use (current build)

A cheat sheet of everything wired up so far. Prototype state as of the last commit
(Dec 2026). Canvases save automatically (§11) and live in a library (§12).

---

## 1. The two modes

Use the segmented control at the top left of the toolbar.

| Mode | iPad | Mac |
|---|---|---|
| ✏️ **Draw** (default) | Apple Pencil draws. Fingers never draw; a finger double tap on a node still edits its text. | Click-drag draws. Double-clicking a node still edits its text. |
| ↖️ **Select** | Pencil does nothing. Taps select, double taps edit text. | Clicks select, double clicks edit text, click-drag pans or moves nodes. |

On the iPad you rarely need Select mode, because fingers already select and move things.
On the Mac you have to switch to it, because a click can't both draw and select.

---

## 2. Canvas navigation

| Action | iPad | Mac |
|---|---|---|
| Pan | One- or two-finger drag on empty space | **Select mode:** click-drag on empty space |
| Zoom | Pinch, anchored where your fingers are | Trackpad pinch (should work, not yet tested) |
| Two-finger trackpad scroll | Pans too, with a Magic Keyboard trackpad | Pans the canvas, in either mode |
| ⌘ + scroll | Same, with a trackpad | Zooms about the pointer |

Pan and zoom won't start while a stroke is being drawn.

---

## 3. Drawing

| | iPad | Mac |
|---|---|---|
| Draw | Pencil, with pressure and tilt, at 120 Hz with prediction | Click-drag in Draw mode. Fixed, even width with no pressure. |
| Undo | **Undo** button: removes the **last stroke** only | Same, or **⌘Z** |
| Clear | **Clear** button: wipes the canvas, on linked devices too if it's shared | Same |

---

## Menu bar and keyboard shortcuts

On the Mac every command is in the menu bar. On an iPad with a keyboard, hold ⌘ to see the
shortcuts.

| Menu | Command | Shortcut | Notes |
|---|---|---|---|
| Edit | Undo Stroke / Undo Typing | ⌘Z | Undoes typing while you're editing a node's text, otherwise the last stroke |
| Edit | Redo Typing | ⇧⌘Z | Only while editing text. The canvas has no redo yet. |
| Canvas | Draw / Select | ⌘1 / ⌘2 | A checkmark shows the current mode |
| Canvas | Delete Selection | ⌘⌫ | Greyed out while typing, so ⌘⌫ deletes text instead |
| Canvas | Clear Canvas | — | No shortcut on purpose, because Clear can't be undone |
| Canvas | Share with Nearby Devices / Stop Sharing | — | |
| View | Show / Hide Sidebar | ⌃⌘S | |

---

## 4. Making nodes

### Draw a closed shape
1. In Draw mode, draw a loop whose start and end meet, such as a circle or a box.
   Small loops that look like the letters o, O or 0 are ignored.
2. It **does not become a node automatically**. Open the sidebar (☰) to see it listed:
   - **Detected Shapes → `Create`** turns the loop into a node. Any loose strokes
     inside it are absorbed into the node.
   - **`✕`** dismisses it, and the ink stays as plain ink.
3. If the loop was drawn **around existing nodes**, it shows under
   **Shapes with Nodes** instead:
   - **`Absorb`** makes a node that swallows the nodes inside.
   - **`Create Empty`** makes an empty node and leaves the inner nodes alone.
   - **`✕`** dismisses it.

### Reply nodes (from AI)
Asking the AI about a node (see §7) creates a **new node with the answer**, connected to
the node that asked.

---

## 5. Working with nodes

| Action | iPad | Mac (Select mode) |
|---|---|---|
| **Select** a node (it highlights orange in the sidebar) | Tap it with a finger | Click it |
| **Deselect** | Tap empty canvas | Click empty canvas |
| **Move** a node, with its ink and text | Finger-drag it | Click-drag it |
| **Resize** proportionally | Select it, then drag the **bottom-right handle** | Same, with the pointer |
| **Edit text in place** | **Double-tap** the node | **Double-click** the node |
| **Leave text editing** | Tap the canvas, or switch to Draw mode | Click the canvas, or switch to Draw mode |
| **Delete** a node | Select it → **Delete** in the toolbar, or sidebar → 🗑 | Same, or select it and press **⌘⌫** |

### Sidebar node buttons (☰ → Nodes)
Each node row has, from top to bottom:

| Icon | Name | Does |
|---|---|---|
| ✨ `sparkles` (orange) | **Ask AI** | Sends the node's text to Claude, and the reply becomes a linked node. It's greyed out if the node has no text. Tapping again cancels and restarts the request. |
| ⌨️ `keyboard` (purple) | **Type text** | Opens a text editor sheet (**Done** / **Cancel**). The node resizes to fit. |
| 🔍 `text.viewfinder` (green) | **Recognize handwriting** | Runs OCR on the node's ink. The result shows under the node as `"text" 87%`. |
| 👁 `eye.fill` (blue) | **Absorb strokes** | One-time action: pulls any loose ink lying inside the node into it. |
| 🗑 `trash` (red) | **Delete** | Removes the node. |

**Fix a bad recognition:** tap the recognized `"text"` line in the row. That opens a
correction sheet (**Save Correction**), and corrections are saved as training data.

---

## 6. Connections (edges)

| Action | iPad | Mac |
|---|---|---|
| **Create**: a stroke that **starts inside one node and ends inside another** becomes a connection instead of ink | Draw it with the Pencil | Click-drag it in Draw mode |
| **Select** (lines take priority over nodes) | Tap the line | Click the line in Select mode |
| **Delete** | Once selected, **Delete** in the toolbar, or sidebar → **Connection Selected → `Delete`** | Same, or **⌘⌫** |

---

## 7. AI (Claude)

Model: `claude-haiku-4-5` through the Anthropic API.

| Way to ask | How |
|---|---|
| **Whole node** | Sidebar → node row → ✨ |
| **Just a phrase** | Double-tap a node to edit, **highlight some words**, then pick **Expand** ✨ from the edit menu (next to Cut/Copy/Paste). It asks about that phrase, using the node's full text as context. |

- What gets sent: the node's **typed text** if it has any, otherwise its **recognized
  handwriting**.
- While a request runs: a spinner shows on ✨ and "Asking…" appears under the toolbar.
  Errors also appear there.
- **Setup:** copy `SpiderbrainInk/SpiderbrainInk/Secrets.example.plist` →
  `Secrets.plist`, fill in `ANTHROPIC_API_KEY`, and make sure it's added to the
  app target. Without it you'll see "No API key — check Secrets.plist is in the bundle."

---

## 8. Sharing a canvas between devices

Any canvas can be shared with nearby devices: the iPad and the Mac, or anyone else's
device running Spiderbrain. Each device keeps its own full copy, saved locally, and
works on it whether or not the others are around.

| Action | iPad | Mac |
|---|---|---|
| **Share** the open canvas | **Share** (👤+) next to the canvas title | Same, or **Canvas → Share with Nearby Devices** |
| **Join** a canvas shared nearby | Library → **Join Nearby** (👥 at top right) → tap the canvas | Same |
| **See who's linked** | Tap **Shared** / **n linked** next to the title | Click it |
| **Stop sharing** on this device | That menu → **Stop Sharing on This Device** | Same, or **Canvas → Stop Sharing** |

- **Shared canvases link by themselves.** Whenever two devices both have the same shared
  canvas open, they find each other and connect, with no button to press. The control
  turns green and says **1 linked**.
- **Edits show up live** while linked: strokes and nodes as soon as they're made, and
  moves and resizes when you let go.
- **Working apart is fine.** Edit on each device while they're apart. Next time both have
  the canvas open, the edits merge, and nothing is lost on either side. If both edited
  the same node, a move from one device and a text edit from the other both survive.
- **Joining needs the other device to have the canvas open**, shared. The canvas lands in
  whichever library folder you're looking at, with a 👥 badge on its tile.
- **Rename the canvas** (library → right-click/long-press → Rename), and it renames for
  everyone it's shared with. Folders stay personal.
- **Stop Sharing** only stops this device linking. Copies on other devices stay, and
  so does yours.
- Devices need the **same Wi-Fi**, or to be near each other (Apple's peer-to-peer Wi-Fi).
  The first time, iPadOS asks for **Local Network** permission: allow it.

---

## 9. Other tools

| Where | What |
|---|---|
| ☰ → Tools → 🧠 **Train Custom Model** | Handwriting learning. Shows how many corrections you've collected and offers **Export Training Data** (to the Files app) once there are enough. |
| Toolbar HUD | Debug stats: `fps`, `cpu` frame time, `strokes`, live `samples`, `predicted`, `corrections`, `verts`. |
| ☰ badge | Number of detected shapes plus nodes |

---

## 10. Quick recipes

**Make a node and type in it (iPad)**
Draw a circle → ☰ → Detected Shapes → **Create** → ⌨️ on the new node → type → **Done**.

**Handwrite, then ask AI**
Draw a box → **Create** → write inside it → 👁 (absorb, if the ink was drawn after) →
🔍 (recognize) → ✨.

**Link two ideas**
With two nodes on the canvas, draw a line from inside one to inside the other.

**Expand one phrase**
Double-tap a node → highlight words → **Expand**.

---

## 11. Saving

There's no Save button. Every change is written to disk within a moment of being
made, and the canvas reopens exactly as you left it.

| | |
|---|---|
| What's saved | Strokes in drawing order, nodes (frame, ink, typed text, recognized text), connections. Clear is saved too. |
| Not saved | Selection, zoom and scroll position, undo history, and handwriting corrections (the 🧠 training data is stored separately). |
| When | Each change as it happens. Moving or resizing a node is saved once you stop dragging. Going to the background rewrites the file in full, so it opens quickly next time. |
| Where | `Application Support/Spiderbrain/Canvases/<canvas id>/` on each device, one folder per canvas. `library.json` next to it holds your folders. |
| If it fails | A line under the toolbar says "Saving is off" and why. The app keeps working, unsaved. |

The file is an Automerge document, a format built to merge edits made on several
devices. That's what makes sharing a canvas work (§8).

---

## 12. Library

The app opens to your library: every canvas on this device, and the folders they're in.

| Action | iPad | Mac |
|---|---|---|
| **New canvas** | ✏️ button, top right. It opens straight away as "Untitled". | Same, or **⌘N** (works from inside a canvas too) |
| **Open** a canvas | Tap it | Click it |
| **Back to the library** | **Library** button, top left of the canvas | Same, or **⇧⌘L** |
| **Rename** a canvas | Long-press → Rename | Right-click → Rename |
| **Rename** the open canvas | Double-tap its name in the toolbar | Double-click its name in the toolbar (Return saves, Esc cancels) |
| **Move** a canvas to a folder | Long-press → Move to → pick a folder (or "Library" for none) | Right-click → Move to |
| **Delete** a canvas | Long-press → Delete, then confirm. **Can't be undone.** | Right-click → Delete |
| **New folder** | 📁+ button, top right (top level only) | Same, or **⇧⌘N** |
| **Open** a folder | Tap it; back arrow to return | Click it |
| **Rename / delete** a folder | Long-press it | Right-click it |

- **Deleting a folder never deletes canvases.** Its canvases move back to the top level.
- **The title belongs to the canvas.** Once a canvas is shared (M5b), renaming it renames
  it for everyone. Folders are yours only: each person files a shared canvas wherever
  they like.
- **Folders are one level deep** for now: no folders inside folders.
- The canvas from before the library came with you, as **"My Canvas"**.

---

## Known gaps (as of now)

- **One window.** The Mac app runs a single window; New Window is replaced by
  New Canvas.
- **No thumbnails yet.** Library tiles show an icon, not a preview of the canvas.
- **Anyone nearby can join a shared canvas.** There's no invite or approval step yet,
  so only share on networks you trust.
- **Linking is local only.** Devices must be near each other; syncing over the
  internet (an always-on copy) comes later.
- **Strokes appear when the pen lifts**, not while they're being drawn.
- **Undo** only removes strokes. It doesn't undo node, connection or move actions.
  To fix in M8 (Undo and semantic zoom). Undo should become command-based and
  cover creating, moving, resizing and deleting nodes and connections, and Clear.
- Shapes are **never auto-promoted**. You always confirm in the sidebar.
- There's no command palette yet.
- Mouse and trackpad ink is plain: fixed width, no smoothing. Polishing it is deferred
  to near the end of the roadmap.
- The Mac app is a Mac Catalyst build: the iPad code compiled as a real Mac app.
