# Lucent

A manual camera for iPhone and Android. Proprietary and confidential: see `LICENSE`.

Current milestone: **Video V1 (iOS)**, added to the same app. Photo mode is unchanged.

- **PHOTO | VIDEO** switch above the lenses. Video records 1080p or 4K at 24, 25, 30, 50, 60 or
  120 fps, as the lens offers, in HEVC or H.264, with Off / Standard / Cinematic stabilisation.
  Lucent never changes a setting silently: anything the lens cannot do is listed with the reason.
- Same manual controls and dial as photos: focus, ISO, shutter (as **time or angle**, 180° button),
  EV and WB. The shutter is never longer than one frame.
- **Video scenes** (SCENE button in video): Snow / Beach, Bright Sun, Sports, Handheld,
  Night / Dark and Backlit, each mapped to what makes sense for video and what the lens supports
  (e.g. Sports = 60 fps with a 180° shutter, not 1/1000 s, which would look stuttery).
- Sound with a live level meter; if microphone access is off, video is recorded silently and the
  viewfinder says NO SOUND.
- Monitoring: peaking, histogram, level and new **false colour** (top-bar monitoring menu).
- Recording timer, space left, screen kept awake; recordings that end early (a call, low storage,
  heat) are still saved when the file is usable. Saved to Photos; the last clip plays in Lucent.
- Camera Control click or a volume button starts and stops recording.
- **HDR (HLG)**, **Apple Log** and **ProRes 422 HQ**, offered only where the lens reports them.
  Log is recorded with ProRes. With ProRes, iOS cannot run the live-frame tools, so peaking,
  histogram, false colour and look preview are off and the viewfinder says so.
- Music from other apps keeps playing in video mode; unfinished recordings (crash, forced quit)
  are recovered to Photos at the next launch; microphone access granted in Settings is picked
  up on return; monitoring eases off as the phone heats up.
- Not supported: changing lens during a recording (see the project notes for the trade-off),
  recording ProRes to an external drive.

From M7:

- **Quick Dial**: each control (focus, ISO, shutter, EV, WB) is a ruler you drag with your thumb.
  One tick per stop (third-stops for ISO, shutter and EV), felt as a light haptic; a firmer bump
  at the end of the range. VoiceOver: swipe up or down on the dial to step it.
- **Camera Control button** (iPhone 16 and later): light double-press to choose Exposure, ISO,
  Shutter or Focus, then slide. A full click (or a volume button) takes the photo.
- **Level guide**: a horizon line that turns yellow, with a light tap, when the phone is level
  (within 1°). Toggle with the level icon in the top bar.
- Lucent **remembers your file format** (HEIF, RAW, ProRAW) across launches.
- Text follows the system text size (capped on the camera screen so the viewfinder still fits).

From M6:

- **SCENE** button (next to the lenses): Snow / Beach, Action / Sport, Evening / Night, Backlit
  Portrait, plus your own profiles. The rules live in the shared Kotlin `SceneEngine`.
- A profile returns everything to automatic, then sets only what it lists. Controls it set show
  **P** on their chip; anything you change by hand becomes yours (the badge says "edited").
- **Shutter priority is emulated**: Lucent holds the profile's shutter and moves ISO from the light
  meter about 10 times a second (damped, with a dead band). Neither iOS nor Android offers it natively.
  The profile's shutter is the slowest it will use: if ISO is already at its minimum and the scene is
  still too bright, the shutter gets faster (safety shift). It never goes slower, so Action stays
  sharp; the badge turns amber with "too dark" or "too bright" when the limits are reached.
- **Night** uses 1/15 s handheld and 1/2 s when the gyroscope says the phone is held still.
- **Backlit Portrait** turns on iOS face-weighted auto exposure plus +0.3 EV.
- Built-ins can be edited and reset; "+" duplicates a profile into your own.

## Diagnostics logs

Lucent keeps a log on the phone (Application Support/Logs, 14 days, never uploaded):
app and iOS version, phone model, camera and mode changes, settings applied and any Lucent had to
change, recordings, errors, heat, interruptions, and crashes (exceptions, fatal signals, and
Apple's MetricKit crash reports). No photos, video, sound or location are ever written.

- On the phone: **ⓘ > Logs** to read, **Share all logs** (e.g. AirDrop to your Mac), or clear.
  Turn on **Detailed logging** while chasing a problem (adds every setting change).
- On your Mac, with the iPhone connected: `scripts/pull-logs.sh` copies the logs to your Desktop
  and prints the latest errors.

## Verifying on your Mac

```
./gradlew :shared:jvmTest :shared:iosSimulatorArm64Test      # shared rules (Kotlin)
python3 scripts/add-ios-tests.py                              # once: adds the iOS test target
cd iosApp && xcodegen generate
xcodebuild test -project Lucent.xcodeproj -scheme Lucent \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro'   # iOS logic tests
```
The simulator has no camera: these tests cover rules and mappings only. Recording, stabilisation,
sound and monitoring must be checked on a phone.

## Layout

| Path | What it is |
| --- | --- |
| `shared/` | Kotlin Multiplatform core: domain logic only (no UI, no camera APIs). Builds for Android, iOS and the JVM (for fast tests). |
| `shared/src/commonMain/.../capabilities` | `DeviceCapabilities`: what the phone can really do. Filled in by each platform in M1. |
| `shared/src/commonMain/.../control` | `ExposureRules`: how ISO, shutter, compensation and white balance change, identically on both platforms. |
| `shared/src/commonMain/.../exposure` | `ExposureMath`: EV, reciprocity, third-stop scales, labels. |
| `iosApp/Lucent/Camera` | Capture service (session on its own queue), preview, Photos saving, the viewfinder's model. |
| `shared/src/commonMain/.../looks` | `CubeParser`: strict `.cube` (3D LUT) parser with clear error messages. |
| `iosApp/Lucent/Looks` | Look library (import, select, delete), LUT loading for Core Image, baked copies, Looks screen. |
| `shared/src/commonMain/.../scenes` | `SceneEngine`: profiles, change summaries, emulated shutter priority. |
| `shared/src/commonMain/.../video` | `VideoRules`: settings validation with reasons, shutter angle, presets, recording state machine, storage estimate. |
| `iosApp/Lucent/Video` | Video types, settings sheet, playback, audio meter, recording indicator, false colour. |
| `iosApp/Lucent/Controls` | Quick Dial, Camera Control button mapping, level guide. |
| `iosApp/Lucent/Scenes` | Profile storage and editing, steadiness detection, Scenes screen. |
| `sample-looks` | Two sample `.cube` looks for testing. |
| `fixtures/ios` | Real capability reports from test phones, used as test data. |
| `iosApp/Lucent/Capabilities` | iOS capability probe (AVFoundation), the JSON report, and the bridge into the shared model. |
| `androidApp/` | Android app (Jetpack Compose). M1 for Android follows when an Android test phone is available. |
| `iosApp/` | iOS app (SwiftUI). The Xcode project is generated from `iosApp/project.yml`. |
| `.github/workflows/ci.yml` | CI for both platforms. |
| `scripts/check.sh` | The same checks as CI, run locally on your Mac. |
| `docs/device-matrix.md` | The phones every milestone is tested on. |

## Toolchain (pinned in `gradle/libs.versions.toml`)

- Kotlin 2.4.21, Android Gradle plugin 9.5.0, Gradle 9.6.0 (via the wrapper)
- Android: compileSdk/targetSdk 37, minSdk 29 (Android 10), Compose BOM 2026.08.00
- iOS: deployment target iOS 18.0, Swift 6, built with the current Xcode
- JDK 21

## First run

```bash
# Android + shared tests (any OS with JDK 21 and the Android SDK)
./gradlew :shared:jvmTest :androidApp:assembleDebug

# iOS (macOS only)
brew install xcodegen
./gradlew :shared:iosSimulatorArm64Test
cd iosApp && xcodegen generate && open Lucent.xcodeproj
```

Or run everything with `scripts/check.sh`.

Gradle needs the Android SDK even for the iOS build, because the shared module also builds for
Android. Installing Android Studio once and opening it provides the SDK at `~/Library/Android/sdk`,
which the Xcode build phase finds on its own.

### Running on your iPhone

1. In `iosApp/project.yml`, set `PRODUCT_BUNDLE_IDENTIFIER` to an ID of your own
   (for example `com.yourname.lucent`) and `DEVELOPMENT_TEAM` to your Team ID.
2. `cd iosApp && xcodegen generate && open Lucent.xcodeproj`
3. Connect the iPhone, pick it as the run destination, press Run.
4. First time only: on the iPhone, turn on Settings > Privacy & Security > Developer Mode,
   and trust your developer profile under Settings > General > VPN & Device Management.

Both shells show the same line, computed by the shared core:
`f/1.78 · 1/125 · ISO 100 → EV +8.6`. If both phones show it, both apps are linked to the same core.

## M0 is done when

- [ ] CI is green on both jobs (or `scripts/check.sh` passes locally)
- [ ] `:shared:jvmTest` and `:shared:iosSimulatorArm64Test` both pass
- [ ] Both shells launch on one real iPhone and one real Android phone from the matrix

## Ownership

You are the sole owner of this code. Keep the repository private with you as the only admin.
App stores receive compiled builds only, never source. If you use GitHub Actions on a private
repository, GitHub runs the builds on its machines under its terms; to keep builds entirely on your
own hardware, use `scripts/check.sh` or a self-hosted runner instead.
