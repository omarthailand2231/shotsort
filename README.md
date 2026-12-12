# ShotSort

A fast photo sorter and RAW editor for macOS. Open a folder straight off the camera, press one key per photo, and it moves into the right folder. Press Return on any photo to edit it, Lightroom-style, without uploading anything.

Built for Nikon `.NEF`. Also reads CR2/CR3, ARW, DNG, RAF, ORF, RW2, JPG, PNG, HEIC and TIFF.

## Sorting

| Key | Moves the photo to |
|---|---|
| `Q` | `Cinematic/` |
| `W` | `Cool/` |
| `E` | `Funny/` |
| `R` | `Discard/` |
| `A` `S` `D` `F` | the same four, inside `Management/` |

- Photos are **moved, never deleted**. Discard is just a folder.
- `Z` undoes the last move, `←` goes back, `Space` or `→` skips.
- `H` switches HDR / SDR, `0` fits, `1` is 100%, scroll or pinch to zoom.
- `⌘O` opens another folder, `⌘R` shows the photo in Finder.
- Reopening a folder skips photos that are already sorted.

## Editing

Press `Return` to edit the current photo and `Esc` to go back to sorting.

- Light, color and effects sliders, plus RAW noise reduction
- Masks: Subject, People, Sky, Linear, Radial and Brush, each with invert, feather and its own sliders
- Crop and straighten (`C`), before / after (`\`), red mask preview (`O`)
- `⌘C` / `⌘V` copies edits between photos, `Z` / `⇧⌘Z` undo and redo

Edits auto-save as a JPG in `Edited/` next to your photos when you leave a photo. The RAW is never changed. `⌘E` saves now, `⇧⌘E` saves every edited photo. Edit settings live in a hidden `.shotsort/` folder, so they survive sorting.

## Build

Needs macOS 15 or later and the Xcode Command Line Tools (`xcode-select --install`). Full Xcode is not needed.

```sh
git clone https://github.com/omarthailand2231/shotsort.git
cd shotsort
./build.sh
open build/ShotSort.app
```

The app is ad-hoc signed, so the first time macOS may say it can't verify it. Right-click the app, choose **Open**, then **Open** again. When ShotSort asks for access to Desktop, Documents or a card, allow it, or it can't see your photos.

Self-test (works on copies of a few photos, never on your originals):

```sh
mkdir /tmp/sstest && cp ~/Pictures/some-raws/*.NEF /tmp/sstest/
build/ShotSort.app/Contents/MacOS/ShotSort --selftest /tmp/sstest
```

## License

MIT
