# Scratch for Windows — development preview

Native JUCE/C++ port for Windows 10/11 x64. The macOS application has not been modified.

## Build
Install Visual Studio 2022 with Desktop development with C++, CMake 3.22+ and Git.
From the repository root in a Developer PowerShell:

    cmake -S Scratch-Windows -B build-windows -A x64
    cmake --build build-windows --config Release --parallel 2
    ctest --test-dir build-windows -C Release --output-on-failure
    cmake --install build-windows --config Release --prefix dist

The output is `dist/Scratch.exe`. CMake downloads JUCE 8.0.6 on first configure.
The GitHub Actions Windows workflow compiles and uploads the portable executable.
A signed installer, dependency/license review, and hardware verification are release gates.

## Preview controls
- Add Audio, Synth, or Drum tracks; rename a track and edit volume, pan, mute and solo.
- Import or drop WAV, MP3, AIFF, FLAC or Ogg audio. Input monitoring starts off; use headphones before enabling I.
- Arm an audio track and press R to record from the selected input; press R or Space to stop. Recording replaces the armed take; Undo restores the previous project. Five-minute recording limit.
- Select an armed audio track and use Auto Tune for the recorded take or monitored input. The pitch detector and delay crossfade are ported from ScratchCore. Choose key, scale and sensitivity.
- Space toggles playback, Enter rewinds, 1–9 arms a track, 0 disarms.
- Open a synth/drum roll, click to add notes/hits; drag synth notes or their right edge. Right-click removes a note, Delete removes the selected note. Quantization is reversible. A–K previews instrument sounds.
- Ctrl+S saves, Ctrl+O opens, Ctrl+E exports, Ctrl+Z undoes/redoes.
- Export produces stereo 24-bit WAV mix and time-aligned stems; muted tracks are excluded, solo is ignored.
- Project files use the Mac NTRK v1 archive structure and 48 kHz mono Float32 audio. Imported Mac rendered audio is retained; editing instrument rolls renders with the current Windows preview instruments.

## Remaining parity work
The preview instruments are simplified versions, not yet the Mac sound engine, presets, or live performance recorder. MP3 export, advanced drum and synth controls, timing metadata in WAV, device persistence, unsaved-change prompts, and installer signing are not implemented. ASIO is not enabled. The Mac/Windows project round-trip must be validated before relying on compatibility. Recording and playback must be tested on real Windows audio devices.

Do not publish this as a stable release before checking JUCE distribution terms and completing the release gates.
