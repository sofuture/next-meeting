#!/bin/bash
# Builds NextMeeting.app. Pass --install to copy it to ~/Applications and launch it.
set -euo pipefail
cd "$(dirname "$0")"
APP=build/NextMeeting.app
rm -rf build
mkdir -p "$APP/Contents/MacOS"
swiftc -O -o "$APP/Contents/MacOS/NextMeeting" Sources/main.swift \
  -framework AppKit -framework EventKit -framework ServiceManagement
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "Built $APP"
if [[ "${1:-}" == "--install" ]]; then
  mkdir -p ~/Applications
  pkill -x NextMeeting || true
  rm -rf ~/Applications/NextMeeting.app
  cp -R "$APP" ~/Applications/
  open ~/Applications/NextMeeting.app
  echo "Installed to ~/Applications/NextMeeting.app"
fi
