#!/bin/zsh
# Retakes the pictures in docs/images from the built app, using sample data.
# The terminal needs Screen Recording permission. Usage: Support/screenshots.sh [pose...]
set -e
cd "${0:A:h}/.."
app=dist/Observatory.app/Contents/MacOS/Observatory
poses=("$@"); (( $# )) || poses=(overview sessions simulators storage review popover)
for pose in $poses; do for look in light dark; do
  log=$(mktemp)
  "$app" --demo --pose $pose --$look -AppleLocale en_US -AppleLanguages '(en)' > "$log" 2>/dev/null &
  pid=$!
  for _ in {1..60}; do [[ -s "$log" ]] && break; sleep 0.25; done
  screencapture -x -l "$(head -1 "$log")" "docs/images/$pose-$look.png"
  kill $pid; wait $pid 2>/dev/null || true
  rm -f "$log"
done; done
sips -s format png -Z 256 Support/AppIcon.icns --out docs/images/icon.png >/dev/null
