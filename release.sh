#!/bin/bash
# Makes a release archive: ./release.sh 1.2.0
# Sets the version, builds the app and packs it twice: build/tellyou.dmg, the installer people
# download, and build/tellyou.zip with its signature, which the in-app updater looks for in a
# GitHub release.
# Publishing is left to you: the commands are printed.
set -euo pipefail
cd "$(dirname "$0")"

version="${1:?usage: ./release.sh 1.2.0}"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" Info.plist
./build.sh
rm -f build/tellyou.zip
ditto -c -k --keepParent build/tellyou.app build/tellyou.zip

# The update is signed with the release key: an installed copy takes nothing without it.
swift tools/sign.swift sign build/tellyou.zip > build/tellyou.zip.sig

# The installer: a disk image whose window shows the app and Applications to drag it onto.
# Needs dmgbuild: pip3 install dmgbuild
rm -f build/tellyou.dmg
dmgbuild -s tools/dmg-settings.py -D app=build/tellyou.app tellyou build/tellyou.dmg > /dev/null

echo
echo "build/tellyou.dmg and build/tellyou.zip are ready, version $version. To publish them:"
echo "  git commit -am \"Version $version\" && git tag v$version && git push origin main v$version"
echo "  gh release create v$version build/tellyou.dmg build/tellyou.zip build/tellyou.zip.sig --title \"tellyou $version\" --generate-notes"
