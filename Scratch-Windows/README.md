# Scratch for Windows — development preview

Native JUCE/C++ port for Windows 10/11 x64. The macOS application has not been modified.

## Build
Install Visual Studio 2022 with Desktop development with C++, CMake 3.22+, Git and vcpkg. Set VCPKG_INSTALLATION_ROOT to your vcpkg directory.
From the repository root in a Developer PowerShell:

    vcpkg install mp3lame:x64-windows
    cmake -S Scratch-Windows -B build-windows -A x64 "-DCMAKE_TOOLCHAIN_FILE=$env:VCPKG_INSTALLATION_ROOT/scripts/buildsystems/vcpkg.cmake"
    cmake --build build-windows --config Release --parallel 2
    ctest --test-dir build-windows -C Release --output-on-failure
    cmake --install build-windows --config Release --prefix dist

The output is `dist/Scratch.exe`. CMake downloads JUCE 8.0.6 on first configure.
Keep the LAME DLL with the executable. CI stages the app on the Windows runner and uploads only the test report and dashboard renders.
Run the same checks from a fresh working directory with `Start-Process -Wait -FilePath ./dist/Scratch.exe -ArgumentList --verify`. The verification directory contains generated audio and a test project. The callback receives synthetic samples at 44.1, 48 and 96 kHz. A physical input is still needed to check real device selection, monitoring, dropouts, latency, microphone permissions and recovery after disconnect.
A signed installer, dependency/license review, and hardware verification are release gates.

## Preview controls
- Use the top-right gear for open, import, audio settings, appearance, undo and Save As. Click the BPM display for tempo, meter and metronome.
- Add Audio, Synth, or Drum tracks; rename a track and edit volume, pan, mute and solo.
- Import or drop WAV, MP3, AIFF, FLAC or Ogg audio. Input monitoring starts off; use headphones before enabling I.
- Arm an audio track and press R to record from the selected input; press R or Space to stop. Recording replaces the armed take; Undo restores the previous project. Five-minute recording limit.
- Select an armed audio track and use Auto Tune for the recorded take or monitored input. The pitch detector and delay crossfade are ported from ScratchCore. Choose key, scale and sensitivity.
- Space toggles playback, Enter rewinds, 1–9 arms a track, 0 disarms.
- Tab opens synth and F2 opens drums. Choose a waveform or paint a drum pattern. Arm an instrument and press R to capture hits. Synth notes currently have a fixed initial duration.
- Open a synth/drum roll, click to add notes/hits; drag synth notes or their right edge. Right-click removes a note, Delete removes the selected note. Quantization is reversible. A–K previews instrument sounds.
- Ctrl+S saves, Ctrl+O opens, Ctrl+E exports, Ctrl+Z undoes/redoes.
- Export produces stereo 24-bit WAV or 320 kbps MP3 mix and time-aligned stems; muted tracks are excluded, solo is ignored.
- Project files use the Mac NTRK v1 archive structure and 48 kHz mono Float32 audio. Imported Mac rendered audio is retained; editing instrument rolls renders with the current Windows preview instruments.

## Remaining parity work
The instrument panels, presets, settings and tuning controls still differ from the Mac app. The Windows engine uses simplified synthesis. WAV tempo metadata, device persistence, unsaved-change prompts and installer signing remain open. ASIO is not enabled. The Mac/Windows project round-trip must be validated before relying on compatibility. Recording and playback must be tested on real Windows audio devices.

Do not publish this as a stable release before checking JUCE distribution terms and completing the release gates.
