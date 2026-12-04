<p align="center">
  <img src="docs/icon.png" width="160" alt="SimpleNotes icon — a hand-drawn sticky note with a smile">
</p>

<h1 align="center">SimpleNotes</h1>

<p align="center">
  <b>A tiny Mac app for writing in markdown with almost no interface.</b><br>
  One window, one note at a time. Swipe to the next one.
</p>

<p align="center">
  <img src="docs/screenshot.png" width="720" alt="SimpleNotes showing a note with headings, checkboxes, a numbered list, a quote, a divider, a link and inline styles">
</p>

---

No sidebar, no toolbar, no title bar clutter. Just text. The markdown styles itself as you type and the symbols get out of the way, like in Notion. Every note is a plain `.md` file on your disk.

## ✨ Features

- **Live markdown, hidden symbols.** Type `# ` and the line becomes a heading, then the `#` disappears. Same for `##`, `>`, `-`, `- [ ]`. `**bold**`, `*italic*`, `` `code` `` and `[links](…)` show their markers only while the cursor is on them.
- **Real checkboxes.** `- [ ]` turns into a box you can click (or press ⌘↩). Lists continue on Enter, and Tab / ⇧Tab indents them.
- **`/` commands.** Type `/` for a Notion-style menu: headings, to-dos, lists, quote, code block, divider, date, time and more. Keep typing to filter it.
- **Emoji.** Type `:` and a few letters (`:ta` → 🎉 tada, 🌮 taco…) to pick from every emoji, or type the full `:rocket:` and it turns into 🚀. Slack/GitHub names like `:thumbsup:` and `:tada:` work too. ⌃⌘Space opens the system picker.
- **Swipe between notes.** Two-finger swipe on the trackpad or Magic Mouse. The gesture starts the transition right away, and quick swipes in a row work.
- **Infinite notebook.** Moving past the last note gives you a fresh empty one.
- **Screenshots and images.** Paste a screenshot (⌘V) or drop an image file and it shows up in the note. It's saved as a file in `images/` next to your notes and written as `![Screenshot](images/….png)`, so the note stays plain markdown. Click a picture to select it, double-click to open it.
- **Copy out with the pictures.** Copy text that has pictures in it and paste into Claude (or Slack, Mail…): the pictures come along as image files, and the text comes as a `.md` file too, because chat apps keep only the files when a paste has both. A single picture copies like a screenshot.
- **Plain files.** Notes live in `~/Library/Application Support/SimpleNotes/` as `.md` files. Back them up, sync them, grep them. Set `SIMPLENOTES_DIR` to use another folder.
- **Global hotkey.** ⌃⌥Space brings SimpleNotes forward from anywhere.
- **Float on top** for keeping a note visible while you work.
- One Swift file, no dependencies, about 1 MB.

## ⌨️ Shortcuts

| Keys | Action |
| --- | --- |
| ⌘N | New note |
| ⌘← / ⌘→, ⌘[ / ⌘] | Previous / next note (past the last one creates a new note) |
| two-finger swipe | Previous / next note |
| ⌘↩ | Toggle checkbox |
| ⌘= / ⌘- / ⌘0 | Bigger / smaller / actual text size |
| ⇧⌘T | Float on top |
| ⇧⌘⌫ | Move note to Trash |
| ⇧⌘O | Show notes in Finder |
| ⌘F | Find |
| ⌃⌘Space | Emoji & Symbols |
| ⌃⌥Space | Show SimpleNotes from anywhere |

## `/` commands

`Heading 1–3` · `To-do` · `Bullet list` · `Numbered list` · `Quote` · `Code block` · `Divider` · `Bold` · `Italic` · `Strikethrough` · `Inline code` · `Link` · `Emoji` · `Date` · `Time`

## 🛠 Build

You need macOS 13+ and Xcode (for `swiftc` and `actool`).

```bash
git clone https://github.com/sdezubiria/SimpleNotes.git
cd SimpleNotes
./build.sh            # builds SimpleNotes.app here
./build.sh --install  # also copies it to /Applications
```

The app is ad-hoc signed, so the first time you open it you may need to right-click it and choose **Open**.

## 🎨 The icon

The icon started as a pen sketch on paper ([`Assets/sketch.png`](Assets/sketch.png)). [`Assets/make_icon.py`](Assets/make_icon.py) traces it, cleans up the lines, adds the smile, and writes:

- `Assets/icon.png`
- the layer for the new-style macOS icon in `Assets/AppIcon.icon`

Rebuild it with:

```bash
python3 Assets/make_icon.py Assets
```

## 📁 Layout

```
Sources/main.swift          the whole app (AppKit, TextKit, NSPageController)
build.sh                    build + optional install
Assets/                     icon sources
```
