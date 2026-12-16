# Lucent for Android: setup

Private to Mahetab Patel. Do not share the source code.

## 1. Run it on your Samsung Galaxy

1. Install **Android Studio** from developer.android.com/studio (free). Open it once and let it
   finish downloading the Android SDK.
2. On the phone: Settings › About phone › Software information › tap **Build number** 7 times.
   Then Settings › Developer options › turn on **USB debugging**.
3. Connect the phone with a USB cable and tap **Allow** on the phone.
4. In Android Studio: **File › Open** and choose the whole `lucent` folder (the one with
   `settings.gradle.kts`), not `androidApp`. Wait for "Gradle sync" to finish.
5. Pick **androidApp** and your Galaxy at the top, then press **Run ▶**.

The first build downloads libraries and takes several minutes. If it stops with an error,
send a screenshot of the **Build** window.

## 2. What to test first

- First launch shows Lucent Pro; ✕ opens the free camera; then Android asks for camera and microphone.
- Photo and video save to the gallery under **DCIM/Lucent**; free ones have the mark across the middle
  (also in a portrait video).
- Lens buttons, front camera, scene strip, PRO panel (manual ISO/shutter may say "not available"
  on some lenses: that is the phone's limit, read from the camera).
- Thumbnail → viewer (swipe, pinch, swipe down) → Edit → Done; Revert asks before deleting the copy.
- ⋯ › Camera info and logs shows what your phone allows; **Share logs** if something goes wrong.

## 3. Google Play (needed before purchases work)

Google Play Billing only works for an app that is in the Play Console, installed by a tester.

1. Create a Google Play developer account (one-time USD 25) at play.google.com/console.
2. Create the app with package name **mu.rhodes.lucent** (this can never be changed later). Publisher: Rhodes Technologies Ltd.
3. Monetize › Products:
   - **Subscriptions**: product ID `lucent_pro`, base plans `monthly` (USD 2.99, auto-renewing, 1 month)
     and `yearly` (USD 19.99, 1 year). On each base plan add an offer with a **3-day free trial**,
     eligibility "New customer acquisition".
   - **One-time products** (in-app products): product ID `lucent_pro_lifetime`, USD 59.99.
4. Set up a merchant (payments) profile, then upload a signed build to **Internal testing** and add
   your Google account as a **licence tester** (Setup › License testing). Testers are not charged.
5. Add your **privacy policy** web address in the Play Console, and both addresses (privacy, terms) in
   `androidApp/src/main/kotlin/app/lucent/android/pro/LucentLinks.kt`. A release build stops while either
   is still a placeholder.

## 4. Known differences from iPhone

- No ProRes or Apple Log (Apple-only). Pro on Android: RAW (DNG), manual controls, HDR video,
  monitoring, no watermark.
- HDR video is Pro on Android: the free version's live watermark is drawn on standard-range video.
- Manual controls, RAW and HDR depend on what each phone exposes to other apps; Lucent reads this
  and says when something is not available.
- Edits save as an edited copy next to the original (Android has no "edits inside the photo" like
  iPhone); Revert removes the copy.
- Looks apply in the editor; there is no live look preview in the camera yet.
- Custom scene profiles (editing, duplicating) are iPhone-only for now; Android has the four built-in scenes.

## 5. Upload key (release signing)

Google Play signs the app for users (Play App Signing). You sign each upload with your own **upload
key**. It stays on your Mac: never put it, or its passwords, in the project or send it to anyone.

1. Create the key once (Terminal). Pick a strong password when asked and store it in your password manager:
   ```bash
   mkdir -p ~/keys && keytool -genkeypair -v -keystore ~/keys/lucent-upload.jks \
     -alias lucent-upload -keyalg RSA -keysize 4096 -validity 10000
   ```
2. Tell Gradle where it is: open `~/.gradle/gradle.properties` (create it if missing) and add these four
   lines, with your own passwords. This file is in your home folder, outside the project:
   ```
   LUCENT_UPLOAD_STORE_FILE=/Users/mahetabpatel/keys/lucent-upload.jks
   LUCENT_UPLOAD_STORE_PASSWORD=your-store-password
   LUCENT_UPLOAD_KEY_ALIAS=lucent-upload
   LUCENT_UPLOAD_KEY_PASSWORD=your-key-password
   ```
3. Back up `~/keys/lucent-upload.jks` somewhere safe and private. If it is lost, Google can reset the
   upload key, but it takes time.
4. Build the bundle for Play: `./gradlew :androidApp:bundleRelease`. The file is
   `androidApp/build/outputs/bundle/release/androidApp-release.aab`.

## 6. Version and build number

`python3 scripts/prepare-beta.py N` sets version 1.0.0 and build number N on both iPhone and Android.
Each upload to Google Play or App Store Connect needs a higher N than the last.
