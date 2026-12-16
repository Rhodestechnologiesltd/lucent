#!/usr/bin/env python3
"""Release settings for both apps. Keeps your Team ID and bundle ID. Safe to re-run.

Usage:   python3 scripts/prepare-beta.py           keeps the current build number
         python3 scripts/prepare-beta.py 2         sets build number 2 on iPhone and Android

- Version 1.0.0 on both platforms (iOS CFBundleShortVersionString, Android versionName).
- Build number: iOS CFBundleVersion and Android versionCode. Every upload to App Store Connect
  or Google Play needs a higher number than the last one.
- ITSAppUsesNonExemptEncryption = NO: Lucent uses no encryption of its own.
- Permission texts that match what Lucent does (full Photos access included).
- Launch screen in the camera's background colour, so there is no white flash at start.
"""
import pathlib, re, sys

VERSION = "1.0.0"
root = pathlib.Path(__file__).resolve().parent.parent
build = sys.argv[1] if len(sys.argv) > 1 else None
if build is not None and not build.isdigit():
    sys.exit("The build number must be a whole number, e.g. 2")

# --- iOS: iosApp/project.yml (yours, never shipped) -------------------------------------------
path = root / "iosApp" / "project.yml"
text = path.read_text()

def set_property(text, key, value):
    line = f"        {key}: {value}"
    pattern = re.compile(rf"^        {re.escape(key)}:.*$", re.M)
    if pattern.search(text):
        return pattern.sub(lambda _: line, text, count=1)
    anchor = "        CFBundleDisplayName: Lucent"
    if anchor not in text:
        sys.exit("Could not find the Info.plist properties under the Lucent target.")
    return text.replace(anchor, anchor + "\n" + line, 1)

text = set_property(text, "CFBundleShortVersionString", f'"{VERSION}"')
current = re.search(r'^        CFBundleVersion: "?(\d+)"?', text, re.M)
number = build or (current.group(1) if current else "1")
text = set_property(text, "CFBundleVersion", f'"{number}"')
text = set_property(text, "ITSAppUsesNonExemptEncryption", "false")
text = set_property(text, "UILaunchScreen", "{UIColorName: LaunchBackground}")
text = set_property(text, "NSCameraUsageDescription",
                    "Lucent uses the camera to take photos and record videos. They stay on your device.")
text = set_property(text, "NSMicrophoneUsageDescription",
                    "Lucent records sound with your videos. Audio stays on your device.")
text = set_property(text, "NSPhotoLibraryAddUsageDescription",
                    "Lucent saves the photos and videos you take to your library.")
text = set_property(text, "NSPhotoLibraryUsageDescription",
                    "Lucent shows, edits and deletes the photos and videos it took, when you open them in Lucent. "
                    "Nothing leaves your iPhone.")
path.write_text(text)
team = re.search(r'DEVELOPMENT_TEAM:\s*"?([^"\n]*)"?', text)
bundle = re.search(r'PRODUCT_BUNDLE_IDENTIFIER:\s*(\S+)', text)

# --- Android: androidApp/build.gradle.kts -----------------------------------------------------
gradle = root / "androidApp" / "build.gradle.kts"
g = gradle.read_text()
g = re.sub(r'versionName = "[^"]*"', f'versionName = "{VERSION}"', g, count=1)
g = re.sub(r'versionCode = \d+', f'versionCode = {number}', g, count=1)
gradle.write_text(g)

print(f"Lucent {VERSION} build {number} ready on iPhone and Android")
print(f"  iOS bundle ID: {bundle.group(1) if bundle else 'not found'}; team: {(team.group(1).strip() if team else '') or 'none set'}")
print("  Next: cd iosApp && xcodegen")
