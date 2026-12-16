<p align="center">
  <img src="assets/Cassette.png" width="128" alt="Scratch cassette icon">
</p>

<h1 align="center">Scratch</h1>

<p align="center">
  <strong>A multitrack recorder for Mac.</strong><br>
  Record a vocal over a beat, play a synth part, or build a drum loop from an empty grid.
</p>

<p align="center">
  <a href="https://github.com/dev-howl/Scratch/releases/download/v1.0/Scratch-1.0-Universal.dmg">
    <img alt="Download for macOS (Universal)" src="https://img.shields.io/badge/Download-macOS%20Universal-334155?style=for-the-badge&amp;logo=apple">
  </a>
</p>

<p align="center">
  <a href="#get-scratch">Get Scratch</a> ·
  <a href="#record-over-a-backing-track">First take</a> ·
  <a href="#edit-notes">Note editing</a> ·
  <a href="#shortcuts">Shortcuts</a> ·
  <a href="#build-from-source">Build from source</a>
</p>

Scratch gives you three kinds of tracks in one window. Start with a backing track from Finder or play a part on your Mac keyboard. When you're ready to keep working in Logic Pro, Ableton Live, or another DAW, export the individual tracks and line them up at the start of the session.

<table>
  <tr>
    <td width="50%" align="center" valign="middle"><a href="https://dev-howl.github.io/Howl.Dev/#scratch"><img src="assets/screenshots/scratch-main-window.png" width="100%" alt="Scratch main window in light appearance with a drum track and transport controls"></a></td>
    <td width="50%" align="center" valign="middle"><a href="https://dev-howl.github.io/Howl.Dev/#scratch"><img src="assets/screenshots/dashboard-dark-frame.svg" width="100%" alt="Scratch main window in dark appearance with drum and audio tracks"></a></td>
  </tr>
</table>

## Get Scratch

**Requires macOS 15 or later.** The Universal DMG runs natively on Intel and Apple silicon Macs.

Open the downloaded disk image, then drag **Scratch** into **Applications**. Allow microphone access when you want to record or monitor audio.

The app is locally signed and has not been notarized by Apple. macOS may block it on first launch and require you to approve opening it in System Settings.

## Record over a backing track

1. Drag a beat or backing track from Finder into Scratch. Choose **Add Audio Track** to confirm.
2. Click **+ Add Track → Audio** to create a separate vocal or instrument track. The red record button on that row shows where the next take will go.
3. Put on headphones and click **I** on the new track to hear yourself. Each audio track has its own monitoring switch.
4. Press **R** to record. Press **Space** to stop, then **Space** again to listen back.
5. Adjust **Vol** and **Pan** to place your take in the mix. Press **⌘S** to save an editable `.scratch` project.

> **Keeping a take?** Add another audio track before recording a double or harmony. Recording into an existing track replaces its take. Use **⌘Z** to undo a replacement.

### Pitch correction

Open **Auto Tune** to choose a monitored input or a recorded audio track. Pick the key, mode, and sensitivity. Modes include chromatic, major, minor, harmonic minor, and major and minor pentatonic.

Choose the monitored input to hear the correction in your headphones while keeping the original recording dry.

## Play synth and drums

| Track | How to start |
| --- | --- |
| **Synth** | Add a Synth track, choose a sound, and play the letter keys. Use **Z** and **X** to change octaves. |
| **Drum** | Add a Drum track. Tap **A S D F G H J K** to play the pads, or drag across the empty step grid to paint a pattern. |

Set the project BPM before playing to a click. Choose **3/4** or **4/4** to set the bar lines and metronome accents.

## Edit notes

Click the **piano keys** button on a Synth or Drum track. The roll opens below the tracks, so you can keep playback running as you edit.

- **Piano roll** — Click empty space to draw a note. Drag the note to move it or drag its right edge to resize it. Select a note and press **Delete** to remove it.
- **Drum roll** — Click to add or remove a hit. Drag an existing hit to move it, or drag from an empty cell to paint several hits. Shift-click a hit to select it and adjust its velocity.

| Control | What it changes |
| --- | --- |
| **Snap** | Sets the spacing for drawing, moving, and resizing. Hold **⌥ Option** while moving or resizing for fine timing. |
| **Quantize** | Aligns the selected note or the whole roll to a subdivision. Choose 1/4, 1/8, 1/16, 1/32, or a triplet grid. |
| **↶ Revert** | Restores timing from before quantization across the roll. |
| **Follow** | Scrolls the editor with the playhead. |

Try quantizing a loose drum take to **1/4**, then switch to **1/8**. Scratch recalculates from the original hits, so the finer rhythm can come back. Moving a note by hand gives that note a new timing reference.

## Export a mix or stems

Press **⌘E** and choose **24-bit WAV** for further editing or **320 kbps MP3** for sharing. Scratch exports a full mix and a separate file for each unmuted track. **Mute** excludes a track from export. **Solo** only changes what you hear during playback.

All stems start at **00:00.0**. For sample-accurate alignment, use WAV and place every stem at the same starting point in your DAW. If the project has a BPM, Scratch embeds it in the files. Automatic tempo matching depends on the receiving app and its import settings.

## Shortcuts

| Keys | Action |
| --- | --- |
| **R** | Start or stop recording |
| **Space** | Play, pause, or stop a recording |
| **Return** | Rewind |
| **1–9** / **0** | Arm a track / disarm |
| **Tab** / **Caps Lock** | Toggle the synth / drum panel |
| **⌘Z** | Undo |
| **⌘S** / **⇧⌘S** | Save / Save As |
| **⌘O** / **⌘E** | Open a project / export audio |

## Build from source

Use **Xcode 16 or newer** on a Mac. Open [Scratch.xcodeproj](Scratch-macOS/Scratch.xcodeproj), select the **Scratch** scheme and **My Mac**, then press **⌘R**.

The checked-in MP3 libraries target Apple silicon. For a universal release with MP3 export on both architectures, use the [build workflow](.github/workflows/build.yml), which compiles LAME 4.1 from source.

To test and build locally for Apple silicon, run

```sh
swift test --package-path Scratch-macOS/Packages/ScratchCore

xcodebuild -project Scratch-macOS/Scratch.xcodeproj \
  -scheme Scratch -configuration Release \
  -derivedDataPath build ARCHS=arm64 CODE_SIGN_IDENTITY=- build
```

The app is written to `build/Build/Products/Release/Scratch.app`. The [GitHub Actions workflow](.github/workflows/build.yml) runs the core tests and builds a downloadable DMG artifact. Pushing a version tag such as `v1.0` publishes the versioned DMG as a downloadable asset on a [GitHub Release](https://github.com/dev-howl/Scratch/releases).

### Project files

- [Scratch](Scratch-macOS/Scratch) contains the SwiftUI interface, audio engine, recording, and project storage.
- [ScratchCore](Scratch-macOS/Packages/ScratchCore) contains the instruments, timing, pitch correction, file formats, and tests.
- [Audio library notices](Scratch-macOS/Scratch/AudioLicenses.txt) cover the bundled LAME and mpg123 libraries.

## More screenshots

<table>
  <tr>
    <td width="25%" align="center" valign="middle"><a href="https://dev-howl.github.io/Howl.Dev/#scratch"><img src="assets/screenshots/scratch-synth-panel.png" width="100%" alt="Scratch synth panel"></a></td>
    <td width="25%" align="center" valign="middle"><a href="https://dev-howl.github.io/Howl.Dev/#scratch"><img src="assets/screenshots/scratch-drum-panel.png" width="100%" alt="Scratch drum machine panel"></a></td>
    <td width="25%" align="center" valign="middle"><a href="https://dev-howl.github.io/Howl.Dev/#scratch"><img src="assets/screenshots/scratch-drum-roll.png" width="100%" alt="Scratch drum note roll editor"></a></td>
    <td width="25%" align="center" valign="middle"><a href="https://dev-howl.github.io/Howl.Dev/#scratch"><img src="assets/screenshots/scratch-auto-tune.png" width="100%" alt="Scratch pitch correction settings"></a></td>
  </tr>
  <tr>
    <td width="25%" align="center" valign="middle"><a href="https://dev-howl.github.io/Howl.Dev/#scratch"><img src="assets/screenshots/scratch-settings.png" width="100%" alt="Scratch application settings"></a></td>
    <td width="25%" align="center" valign="middle"><a href="https://dev-howl.github.io/Howl.Dev/#scratch"><img src="assets/screenshots/scratch-import-audio.png" width="100%" alt="Scratch import audio dialog"></a></td>
    <td width="25%" align="center" valign="middle"><a href="https://dev-howl.github.io/Howl.Dev/#scratch"><img src="assets/screenshots/scratch-export.png" width="100%" alt="Scratch audio export dialog"></a></td>
    <td width="25%" align="center" valign="middle"><a href="https://dev-howl.github.io/Howl.Dev/#scratch"><img src="assets/screenshots/scratch-save-project.png" width="100%" alt="Scratch save project dialog"></a></td>
  </tr>
  <tr>
    <td width="25%" align="center" valign="middle"><a href="https://dev-howl.github.io/Howl.Dev/#scratch"><img src="assets/screenshots/scratch-save-sound.png" width="100%" alt="Scratch save sound dialog"></a></td>
    <td width="25%" align="center" valign="middle"><a href="https://dev-howl.github.io/Howl.Dev/#scratch"><img src="assets/screenshots/scratch-add-track-light.png" width="100%" alt="Scratch add track dialog in light appearance"></a></td>
    <td width="25%" align="center" valign="middle"><a href="https://dev-howl.github.io/Howl.Dev/#scratch"><img src="assets/screenshots/scratch-add-track-dark.png" width="100%" alt="Scratch add track dialog in dark appearance"></a></td>
    <td width="25%" align="center" valign="middle"><a href="https://dev-howl.github.io/Howl.Dev/#scratch"><img src="assets/screenshots/scratch-synth-panel-dark.png" width="100%" alt="Scratch synth panel in dark appearance"></a></td>
  </tr>
</table>

<p align="center"><a href="https://dev-howl.github.io/Howl.Dev/#scratch"><strong>Browse the Scratch screenshots and project details on Howl.Dev →</strong></a></p>

---

Made by **howldev**.
