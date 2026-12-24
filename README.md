<p align="center"><img src="docs/logo/icon.png" width="128" alt="House Cut icon"></p>

# House Cut

A video editor for the Mac, named for both front of house and house of worship. Stack video and audio tracks, edit by cutting words out of the transcript, switch cameras live, and let Claude edit alongside you.

![House Cut](docs/screenshot.png)

## Install

1. Download `House-Cut.zip` from the [latest release](https://github.com/connorduckett/house-cut/releases/latest) and unzip it.
2. Move **House Cut** to your Applications folder and open it.
3. The app isn't notarized by Apple, so the first time macOS will stop it. Open **System Settings > Privacy & Security**, scroll down, and choose **Open Anyway**.

Needs macOS 26 or later on Apple silicon. After that, updates are in **Settings > Updates**. macOS may ask again for access to your folders after an update.

## What it does

- **Timeline.** Any number of video and audio tracks. Trim, blade, ripple, slip, fades, dissolves, titles, markers, speed. Slow zooms, speed ramps and animated titles. Hold a track still (the link button in its header) so music stays put while you cut.
- **Text editing.** Speech is transcribed on import. Delete, cut, paste or drag words and the video follows. Remove "um"s, tighten pauses, burn in captions, or export subtitles.
- **Multicam.** Lines cameras up by their sound. Press 1 to 9 while playing to cut live.
- **Object mask.** Click a person or object to follow it, then blur, dim, desaturate or cut out the rest. Color can target just the subject or background.
- **Enhance speech and isolate voice.** One click for noisy or echoey dialogue, with an amount control.
- **Auto reframe.** Makes a 9:16, 1:1, 4:5 or 16:9 copy that follows the speaker.
- **Color.** Light, balance, three wheels, `.cube` looks, auto correction, and scopes.
- **Workspaces.** Save panel layout, track heights, target tracks and shortcuts together. Shortcut presets for Premiere Pro and Final Cut Pro.
- **Export.** MP4 (H.264, HEVC), ProRes 422, 422 HQ and 4444, MKV, WebM, GIF; WAV, AIFF, M4A, Apple Lossless, FLAC, MP3, Opus; PNG, SRT, VTT and plain text. Loudness targets for YouTube, podcasts and broadcast.

Transcription, masking and voice cleanup run on your Mac. Nothing is uploaded.

MKV, WebM and Opus export, and importing formats macOS can't open, use [ffmpeg](https://ffmpeg.org) if it's installed (`brew install ffmpeg`).

## Editing with Claude

House Cut takes commands while it's open, and every change can be undone. To add it to Claude Code:

```bash
claude mcp add house-cut -- "/Applications/House Cut.app/Contents/MacOS/HouseCut" mcp
```

Then ask for things like "import the files in ~/Desktop/Sunday, cut the announcements, and export a podcast MP3." Turn this off in **Settings > Claude**.

## Building

Needs the Xcode command line tools.

```bash
scripts/build-app.sh --install
```

`scripts/test.sh` runs the checks. `scripts/release.sh 1.1.0 "What changed"` tests, builds and publishes an update.

MP3 export uses [LAME](https://lame.sourceforge.io) 3.100, under the LGPL. Its license is in `Vendor/lame`.
