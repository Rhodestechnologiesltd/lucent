#!/usr/bin/env python3
"""Lets Xcode test Lucent Pro purchases locally, with no App Store Connect setup.

Usage:  python3 add-storekit-testing.py /path/to/your/lucent-repo
Then:   cd iosApp && xcodegen

Adds `storeKitConfiguration: Lucent.storekit` to the Lucent scheme in your project.yml, so
running from Xcode uses the test products in iosApp/Lucent.storekit (no real money, purchases
can be cleared in Xcode › Debug › StoreKit › Manage Transactions). Builds for TestFlight and
the App Store ignore it and use the real products. Backup: project.yml.bak. Safe to run twice.
"""
import pathlib, shutil, sys

repo = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else '.').expanduser().resolve()
yml = repo / 'iosApp' / 'project.yml'
if not yml.exists():
    sys.exit(f'Could not find {yml}. Pass the folder that contains iosApp/.')
if not (repo / 'iosApp' / 'Lucent.storekit').exists():
    sys.exit('iosApp/Lucent.storekit is missing: unzip the update first.')

text = yml.read_text()
if 'storeKitConfiguration' in text:
    print('project.yml already uses a StoreKit configuration; nothing changed.')
    sys.exit(0)

lines = text.splitlines(keepends=True)
in_lucent = False
for i, line in enumerate(lines):
    stripped = line.strip()
    if line.startswith('  Lucent:'):
        in_lucent = True
    elif line.startswith('  ') and not line.startswith('   ') and stripped.endswith(':'):
        in_lucent = False
    if in_lucent and stripped == 'scheme:':
        indent = line[:len(line) - len(line.lstrip())] + '  '
        lines.insert(i + 1, f'{indent}storeKitConfiguration: Lucent.storekit\n')
        break
else:
    sys.exit('Could not find the Lucent target\'s scheme in project.yml.')

shutil.copy(yml, yml.with_suffix('.yml.bak'))
yml.write_text(''.join(lines))
print('Added StoreKit testing to the Lucent scheme (backup: project.yml.bak).')
print('Next: cd "' + str(repo / 'iosApp') + '" && xcodegen')
