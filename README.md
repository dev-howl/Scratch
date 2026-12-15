<img src="assets/Cassette.png" width="104" alt="Scratch cassette">

# Scratch for macOS

A multitrack recorder for audio, synth and drums.

## Build and run

Use an Apple Silicon Mac with macOS 15 or later and Xcode 16 or newer. Open `Scratch-macOS/Scratch.xcodeproj`, select the Scratch scheme and press Command-R. Grant microphone access when prompted. Use headphones for input monitoring.

To run the tests and create a local release build from the repository root, run

```sh
swift test --package-path Scratch-macOS/Packages/ScratchCore
xcodebuild -project Scratch-macOS/Scratch.xcodeproj -scheme Scratch -configuration Release -derivedDataPath build ARCHS=arm64 CODE_SIGN_IDENTITY=- build
```

The app is in `build/Build/Products/Release/Scratch.app`.

## GitHub Actions

The workflow tests ScratchCore, builds the app and uploads a DMG artifact. Pushing a version tag such as `v1.0` also publishes the versioned DMG as a downloadable asset on a GitHub Release. The app uses local signing and has not been notarized for public distribution, so macOS may require users to approve opening it.

## Assets and dependencies

The cassette source is in `assets`. The app icon catalog is in `Scratch-macOS/Scratch/Assets.xcassets`. The local Swift package, entitlements and ARM64 audio codec libraries are bundled. See [audio library notices](Scratch-macOS/Scratch/AudioLicenses.txt) for LAME and mpg123 licensing and source links.
