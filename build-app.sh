#!/bin/zsh
# Builds Observatory.app into ./dist.
#
#   ./build-app.sh            for yourself. Signs with your Apple Development identity when there is one,
#                             so macOS remembers folder access between builds.
#   ./build-app.sh --release  for sharing. Signs without an identity, because a personal one would put your name in the app,
#                             strips local paths, and zips the result.
set -e
cd "${0:A:h}"
swift build -c release --product Observatory
app=dist/Observatory.app
rm -rf "$app"; mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/Observatory "$app/Contents/MacOS/"
cp Support/Info.plist "$app/Contents/"
if [[ ! -f Support/AppIcon.icns ]]; then
  swift Support/icon.swift .build/AppIcon.iconset && iconutil -c icns .build/AppIcon.iconset -o Support/AppIcon.icns
fi
cp Support/AppIcon.icns "$app/Contents/Resources/"
if [[ "$1" == "--release" ]]; then
  strip -Sx "$app/Contents/MacOS/Observatory"
  codesign --force --options runtime -s - "$app"
  version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Support/Info.plist)
  zip="dist/Observatory-$version.zip"
  rm -f "$zip"; ditto -c -k --norsrc --keepParent "$app" "$zip"
  echo "Built $zip"
else
  id=$(security find-identity -v -p codesigning | awk '/Apple Development/{print $2; exit}')
  codesign --force --options runtime --timestamp=none -s "${id:--}" "$app" 2>/dev/null || codesign --force -s - "$app"
  echo "Built $app"
fi
