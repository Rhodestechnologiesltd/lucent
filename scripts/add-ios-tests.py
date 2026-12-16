#!/usr/bin/env python3
"""Adds the LucentTests unit-test target to iosApp/project.yml, keeping your Team ID.
Safe to run more than once. Usage: python3 scripts/add-ios-tests.py"""
import pathlib, re, sys

path = pathlib.Path(__file__).resolve().parent.parent / "iosApp" / "project.yml"
text = path.read_text()
if "LucentTests:" in text:
    print("LucentTests already present"); sys.exit(0)

team = re.search(r'DEVELOPMENT_TEAM:\s*"?([^"\n]*)"?', text)
team = team.group(1).strip() if team else ""

# The app's scheme also runs the tests (Product > Test, or xcodebuild test).
text, n = re.subn(r"scheme: \{\}[^\n]*", "scheme:\n      testTargets:\n        - LucentTests", text, count=1)
if n == 0:
    sys.exit("Could not find 'scheme: {}' under the Lucent target; add the test target by hand.")

text = text.rstrip() + f'''

  LucentTests:
    type: bundle.unit-test
    platform: iOS
    sources:
      - LucentTests
    dependencies:
      - target: Lucent
    settings:
      base:
        DEVELOPMENT_TEAM: "{team}"
        CODE_SIGN_STYLE: Automatic
        GENERATE_INFOPLIST_FILE: YES
        FRAMEWORK_SEARCH_PATHS: "$(inherited) $(SRCROOT)/../shared/build/xcode-frameworks/$(CONFIGURATION)/$(SDK_NAME)"
'''
path.write_text(text + "\n")
print("LucentTests added (team kept: %s)" % (team or "none"))
