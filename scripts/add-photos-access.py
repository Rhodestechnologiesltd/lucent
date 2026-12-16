#!/usr/bin/env python3
"""Adds full Photos access to your local Lucent project (for the session viewer and editor).

Usage:  python3 add-photos-access.py /path/to/your/lucent-repo
Then:   cd iosApp && xcodegen

It adds NSPhotoLibraryUsageDescription next to the existing add-only text and updates that
text, which used to promise that Lucent never reads the library. Your bundle ID and team are
untouched. A backup is saved as project.yml.bak. Safe to run twice.
"""
import pathlib, shutil, sys

repo = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else '.').expanduser().resolve()
yml = repo / 'iosApp' / 'project.yml'
if not yml.exists():
    sys.exit(f'Could not find {yml}. Pass the folder that contains iosApp/.')

READ = ("NSPhotoLibraryUsageDescription: Lucent shows, edits and deletes the photos and videos "
        "it took, when you open them in Lucent. Nothing leaves your iPhone.")
ADD = ("NSPhotoLibraryAddUsageDescription: Lucent saves the photos and videos you take to your library.")

text = yml.read_text()
if 'NSPhotoLibraryUsageDescription' in text:
    print('project.yml already has NSPhotoLibraryUsageDescription; nothing changed.')
    sys.exit(0)

lines = text.splitlines(keepends=True)
for i, line in enumerate(lines):
    if line.strip().startswith('NSPhotoLibraryAddUsageDescription:'):
        indent = line[:len(line) - len(line.lstrip())]
        lines[i] = f'{indent}{ADD}\n'
        lines.insert(i + 1, f'{indent}{READ}\n')
        break
else:
    sys.exit('Could not find NSPhotoLibraryAddUsageDescription in project.yml.')

shutil.copy(yml, yml.with_suffix('.yml.bak'))
yml.write_text(''.join(lines))
print('Added full Photos access text to project.yml (backup: project.yml.bak).')
print('Next: cd "' + str(repo / 'iosApp') + '" && xcodegen')
