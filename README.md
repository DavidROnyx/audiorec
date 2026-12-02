# AudioRec

AudioRec is a native macOS app that records system audio directly with ScreenCaptureKit, without using the microphone or requiring a virtual audio device.

## Features

- Direct system-audio capture
- Live stereo level meter
- Waveform preview after recording
- Non-destructive start and end trimming
- Lossless WAV export or 320 kbps CBR MP3 export
- Native macOS application bundle and icon

## Requirements

- macOS 13 Ventura or later
- Xcode Command Line Tools (`xcode-select --install`)
- [LAME](https://lame.sourceforge.io/) for MP3 export (`brew install lame`)

If Swift reports that the SDK and compiler do not match, update Xcode and the Command Line Tools so that they come from the same release.

## Build and run

```sh
./scripts/build-app.sh
open dist/AudioRec.app
```

The build script creates an ad-hoc-signed application at `dist/AudioRec.app`.

On first launch, macOS asks for **Screen & System Audio Recording** permission. Grant it in **System Settings > Privacy & Security**, then relaunch AudioRec if requested.

If an older build remains stuck in the permission list, quit AudioRec, run the following command, then rebuild and relaunch the app:

```sh
tccutil reset ScreenCapture fr.audiorec.app
```

## Development

```sh
swift build
swift run AudioRec
```

Press the main button to start recording. When recording stops, adjust the trim handles, choose WAV or MP3, and export the result.

## Contributing

AudioRec is a personal project. Bug reports and thoughtful suggestions are welcome, but there is no guarantee that issues or pull requests will be reviewed, accepted, or merged. Please read [CONTRIBUTING.md](CONTRIBUTING.md) before participating.

## License

No open-source license is currently granted. Unless explicitly stated otherwise, all rights are reserved by the copyright holder. You may view and fork the repository through GitHub under GitHub's Terms of Service, but you may not otherwise copy, modify, or distribute the code.
