# Verification

- Run `flutter analyze` from this package directory to resolve dependencies and check Dart sources.
- Run `flutter test` for the deterministic playback watchdog and session-recovery tests. This package has no Flutter application target; application builds and device playback smoke tests must run from a consuming app.
- Recovery is opt-in through `AudioPlayerBase.init(playbackRecovery: ...)`. Its conservative watchdog retries loading/buffering stalls and failures, not sparse native position reports during ready-state playback; intentional pauses never trigger autoplay.
- `just_audio`, `just_audio_background`, and `aio_image_provider` are local path dependencies; preserve their relative paths.
