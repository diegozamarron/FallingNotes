# Falling Notes

A native macOS app that turns a MIDI file into a Synthesia-style "falling notes" video. Open a song, preview it,
adjust how each instrument looks and sounds, and export an `.mp4` or `.mov`.

## Features

- **Fast export** — frames are drawn on the GPU (Metal) and the video is cut into 8-second pieces that are encoded in parallel and joined without re-encoding. A 3:48 song takes about 13 seconds at 1080p with H.264 and about 50 seconds at 4K. Pieces are cached, so re-exporting after changing only the audio, or only some instruments, reuses what didn't change.
- **Encoding** — **Best quality** encodes on the CPU with x264 (H.264) or x265 (HEVC), tuned for this kind of image: the dither grain that prevents banding in the dark gradients survives, and x265 files come out several times smaller than x264's. **Cooler and quieter** uses the Mac's hardware encoder instead (faster for HEVC, slower for H.264, larger files).
- **Export queue** — add more exports while one is running (each keeps the settings it was queued with); they run one after another. The Mac stays awake while rendering, progress shows on the Dock icon, and you get a notification when the queue is done.
- **Remembers your settings** — video style, key fade, background, size, frame rate, codec and encoding choice come back the next time you open the app.
- **Preview and export** — notes fall onto an 88-key piano; export at 720p, 1080p, 1440p, 4K, vertical 1080×1920 or square 1080×1080, 30 or 60 fps, H.264 or HEVC, with audio. Shows an estimated size before exporting and the time remaining while it renders.
- **Real instruments** — each instrument is read from the MIDI file and played with the macOS General MIDI sounds, or any SoundFont (`.sf2`) / DLS file you choose. If a file only labels its tracks by name ("Violas (section)"), the name decides the instrument (see `InstrumentRules.swift`).
- **Per-instrument control** — colour, volume (0–150%, type an exact value), mute the sound, and show / fade into the background / hide the notes. These are independent, so you can hear an instrument without seeing it, or the other way round.
- **Order** — drag the ≡ handle (or right-click ▸ Move Up / Move Down) to reorder instruments. The key lists them in that order, and where two instruments play the same key at once the one nearer the top is drawn on top and lights the key.
- **Select and group** — tick several instruments to change them together, or group them (by hand or **Auto-group** by family). A group's volume keeps the balance between its members.
- **Your own audio, a key and titles** — use a recording of the song (for example exported from MuseScore from the same MIDI) instead of the built-in sounds, show a key listing each instrument's colour, and give each instrument a title.
- **Video styles** — **Simple** (flat and very readable), **Polished** (shaded notes, glossy keys, gradient background, fade at the top) and **Cinematic** (treats the keyboard as the light source: notes emerge from the dark, sounding keys glow and fade out on release, with embers on note starts, slowly shifting coloured light and a soft vignette, for presentations and videos). Frames are drawn in 16-bit and dithered down so the dark gradients don't band. Applies to the preview and the export.
- **Pick up where you left off** — the app reopens the last song, File ▸ Open Recent lists the last ten, and each song remembers its colours, titles, volumes, mutes, groups, instruments, your own audio, transpose and speed. ⌘Z undoes instrument changes.
- **Mute, solo, transpose, speed** — M and S on each instrument (or the keys M and S for the selected ones); transpose the whole song up or down and play it faster or slower (not with your own audio).
- **Title, watermark, background** — a title and subtitle that fade in at the start, a watermark (text, a logo, or both) in a corner, and a picture or short video behind the notes (dimmed; a video repeats and is kept small in memory, so long clips play at a lower frame rate).
- **Readability extras** (under *Advanced*) — brightness that follows note velocity, beat and measure lines from the file's time signature, note names on the keys, and a 49 / 61 / 76 / 88-key or fitted keyboard.
- **Presets and batches** — save the look and export choices as a named preset; drop several MIDI files on the window (or File ▸ Export Several Files…) to queue a video for each with the current look; File ▸ Export Audio Only… saves the mix as .m4a or .wav. Master volume and fade in / out apply to the exported audio.
- **Clips and stills** — export only part of the song (I / O at the playhead mark the start and end), choose how long the video stays after the last note, and save the current frame as a PNG (⇧⌘S).
- **Colour palette** — Synthesia-style green and blue, with a coral orange as the third colour.

## Install

Download the latest `FallingNotes-x.y.z.dmg` from [Releases](https://github.com/diegozamarron/FallingNotes/releases),
open it, and drag **FallingNotes** onto **Applications**. Requires an Apple Silicon Mac (M1 or later) running macOS 14 or later. Intel Macs are not supported.

The app isn't signed with a paid Apple Developer certificate, so the first time you open it macOS will say it can't
check it for malware. Either open **System Settings → Privacy & Security**, scroll down and click **Open Anyway**,
or run `xattr -dr com.apple.quarantine /Applications/FallingNotes.app` once.

## Build

Requires an Apple Silicon Mac, macOS 14+, and Xcode (or the Swift toolchain).

```sh
./build.sh          # builds libx264 and libx265 the first time (a few minutes; needs cmake: brew install cmake), then FallingNotes.app (ad-hoc signed)
open FallingNotes.app
```

To regenerate the app icon: `Tools/make_icon.sh`.

To make a release: bump `VERSION`, run `Tools/make_dmg.sh` (builds the app and `dist/FallingNotes-<version>.dmg`),
then `gh release create v<version> dist/FallingNotes-<version>.dmg`.

## Use

Open a `.mid` file with ⌘O or drag it onto the window. Space plays and pauses, ← → jump 5 seconds (⇧ for 1), Home / End go to the ends, ⌃⌘S hides the sidebar; ⌘E exports (or adds to the queue while one is running).

For scripted exports without the window:

```sh
FallingNotes.app/Contents/MacOS/FallingNotes --export in.mid out.mp4 \
    [--res 720|1080|1440|2160|vertical|square] [--fps 30|60] [--hevc] [--silent] \
    [--key [--title 0=Name,1=Name]] [--audio file.wav [--audio-offset 0.1]] [--mute 0,2] [--hide 1] [--faint 3] [--volume 0=0.5,1=1.2] [--soundfont file.sf2] \
    [--look simple|polished|cinematic] [--mode cpu|hardware] [--no-cache] \
    [--velocity] [--grid] [--names] [--keyboard fit|88|76|61|49] \
    [--bg picture-or-video [--bg-dim 0.55]] [--card-title "Name" [--card-subtitle "Composer"]] [--watermark "text"] [--logo logo.png [--corner topRight]] \
    [--master 1.0] [--fade-in 2] [--fade-out 2] \
    [--from 10 --to 40] [--transpose 2] [--speed 1.25] [--tail 4] [--order 1,0,2] [--audio-only]
```

The numbers are instrument positions in the list the command prints. `--order` is the instrument list's order, top first (see below).

After changing anything in the renderer, check that the GPU and CPU renderers still agree:
`FallingNotes.app/Contents/MacOS/FallingNotes --check-renderers song.mid` (exits with status 1 if they have drifted).
Setting `FN_RENDERER=cg` makes the app draw with CoreGraphics on the CPU instead of Metal.

## Layout

| File | What it does |
| --- | --- |
| `MIDIParser.swift`, `InstrumentRules.swift` | Reads notes and instruments; picks instruments from track names |
| `Renderer.swift` | Describes one frame as a list of drawing operations (the whole look is defined here) and draws it with CoreGraphics (the reference renderer and the fallback) |
| `MetalRenderer.swift` | Draws the same list on the GPU, dithers to 8 bits and converts to the encoders' format; used by the preview and the export |
| `RendererCheck.swift` | The `--check-renderers` self-test |
| `FrameView.swift` | Fast preview surface |
| `AudioEngine.swift` | One sampler per instrument; live and offline playback |
| `Exporter.swift` | Single-encoder video + audio export with `AVAssetWriter` (the fallback) |
| `Sources/CX264/`, `Sources/CX265/` | Small C wrappers around libx264 and libx265 (built by `Tools/build_x264.sh`, `Tools/build_x265.sh`) |
| `SegmentedExporter.swift` | Fast export: parallel encoder lanes, segment cache, lossless join |
| `AppModel.swift`, `Groups.swift` | App state, selection and groups |
| `Views.swift`, `Sidebar.swift` | The interface |

## License

Copyright (C) 2026 Diego Zamarron ([zamarron.com](https://zamarron.com)).

Falling Notes is free software under the **GNU General Public License, version 3 or later** (see [LICENSE](LICENSE)).
It includes the [x264](https://www.videolan.org/developers/x264.html) and [x265](https://www.videolan.org/developers/x265.html) encoders (GPL-2.0-or-later); see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). The exact x264 and x265 source used for each release is attached to that release.
