# Lucent test-phone matrix

Every milestone ends with a hands-on check on these phones. Each one is here to cover a
specific capability tier, so a feature is never judged on a single "good" phone.

## iOS

| Phone | Why it is in the matrix |
| --- | --- |
| iPhone 12 | Oldest supported model. Sets the performance floor for focus peaking and the histogram. No ProRAW. |
| iPhone 15 | Non-Pro two-lens phone. Checks that telephoto and ProRAW controls are hidden, not broken. |
| iPhone 16 Pro | Camera Control button (`AVCaptureSlider`), ProRAW, telephoto, close-focus ultra-wide. |
| iPhone 17 Pro | Current flagship. Checks new formats and the newest OS behaviour. |

## Android

| Phone | Hardware level (expected) | Why it is in the matrix |
| --- | --- | --- |
| Pixel 8 | FULL / LEVEL_3 | Reference Camera2 behaviour; physical lenses exposed. |
| Pixel 10 | LEVEL_3 | Current Pixel. RAW through CameraX 1.5+; newest Android. |
| Galaxy S24 or S25 | LEVEL_3 | Most common premium Android maker; different logical-camera handling. |
| One mid-range phone | LIMITED | Proves Assist mode: no manual sensor, compensation and locks only. Pick it from the M1 capability reports. |

The expected hardware levels are confirmed (or corrected) by the M1 capability report, which is saved
per phone as a JSON test fixture.

## What to check on each phone at the end of every milestone

- Cold start to first preview frame, in seconds
- The capability report matches what the phone's spec sheet says
- No crash or black preview after 50 background/foreground cycles (from M2)
- Thermal state after 10 minutes of continuous preview (from M3)
