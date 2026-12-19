#!/bin/bash
# Builds NextMeeting.app. Pass --install to copy it to ~/Applications and launch it.
#
# Signing: macOS ties the calendar permission to the app's signature. An ad-hoc
# signature changes on every build, so the permission can stop working after a
# rebuild. To keep it, sign with a stable identity: set SIGN_IDENTITY, or create a
# self-signed "NextMeeting Code Signing" certificate (see README), or have an
# "Apple Development" certificate in your keychain.
set -euo pipefail
cd "$(dirname "$0")"
APP=build/NextMeeting.app

identity="${SIGN_IDENTITY:-}"
if [[ -z "$identity" ]]; then
  # find-identity (not find-certificate) proves the private key is present too. No -v:
  # a self-signed certificate is listed as untrusted but can still sign.
  identities="$(security find-identity -p codesigning 2>/dev/null || true)"
  if grep -qF '"NextMeeting Code Signing"' <<<"$identities"; then
    identity="NextMeeting Code Signing"
  else
    identity="$(security find-identity -v -p codesigning 2>/dev/null \
      | sed -n 's/.*"\(Apple Development[^"]*\)".*/\1/p' | head -n 1)"
  fi
fi
if [[ -z "$identity" ]]; then
  identity="-"
  echo "warning: no signing certificate found, signing ad-hoc. Calendar access may need to be" >&2
  echo "         granted again after each rebuild (see README)." >&2
fi

rm -rf build
mkdir -p "$APP/Contents/MacOS"
swiftc -O -target "$(uname -m)-apple-macos13.0" \
  -o "$APP/Contents/MacOS/NextMeeting" Sources/main.swift \
  -framework AppKit -framework EventKit -framework ServiceManagement
cp Info.plist "$APP/Contents/Info.plist"
# Hardened runtime blocks code injection; the entitlement keeps calendar access working under it.
codesign --force --options runtime --entitlements NextMeeting.entitlements --sign "$identity" "$APP"
echo "Built $APP (signed with: $identity)"

if [[ "${1:-}" == "--install" ]]; then
  mkdir -p ~/Applications
  if pkill -x NextMeeting; then
    # Wait for the old copy to exit, or `open` may just activate it as it quits.
    for _ in $(seq 50); do pgrep -x NextMeeting >/dev/null || break; sleep 0.1; done
    pkill -9 -x NextMeeting || true
  fi
  rm -rf ~/Applications/NextMeeting.app
  cp -R "$APP" ~/Applications/
  open ~/Applications/NextMeeting.app
  echo "Installed to ~/Applications/NextMeeting.app"
fi
