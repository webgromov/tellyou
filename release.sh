#!/bin/bash
# Makes a release archive: ./release.sh 1.2.0
# Sets the version, builds the app and packs it as build/tellyou.zip, the file the in-app
# updater looks for in a GitHub release. Publishing is left to you: the commands are printed.
set -euo pipefail
cd "$(dirname "$0")"

version="${1:?usage: ./release.sh 1.2.0}"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" Info.plist
./build.sh
rm -f build/tellyou.zip
ditto -c -k --keepParent build/tellyou.app build/tellyou.zip

echo
echo "build/tellyou.zip is ready, version $version. To publish it:"
echo "  git commit -am \"Version $version\" && git tag v$version && git push origin main v$version"
echo "  gh release create v$version build/tellyou.zip --title \"tellyou $version\" --generate-notes"
