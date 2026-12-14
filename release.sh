#!/bin/bash
# Makes a release archive: ./release.sh 1.2.0
# Sets the version, builds the app and packs it twice: build/tellyou.dmg, the installer people
# download, and build/tellyou.zip, the file the in-app updater looks for in a GitHub release.
# Publishing is left to you: the commands are printed.
set -euo pipefail
cd "$(dirname "$0")"

version="${1:?usage: ./release.sh 1.2.0}"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" Info.plist
./build.sh
rm -f build/tellyou.zip
ditto -c -k --keepParent build/tellyou.app build/tellyou.zip

# The installer: a disk image with the app and a shortcut to Applications to drag it onto.
stage="$(mktemp -d)"
cp -R build/tellyou.app "$stage/"
ln -s /Applications "$stage/Applications"
rm -f build/tellyou.dmg
hdiutil create -quiet -volname "tellyou $version" -srcfolder "$stage" -format UDZO build/tellyou.dmg
rm -rf "$stage"

echo
echo "build/tellyou.dmg and build/tellyou.zip are ready, version $version. To publish them:"
echo "  git commit -am \"Version $version\" && git tag v$version && git push origin main v$version"
echo "  gh release create v$version build/tellyou.dmg build/tellyou.zip --title \"tellyou $version\" --generate-notes"
