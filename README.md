# NextMeeting

A tiny macOS menu bar app that shows only the title and time until your next meeting, e.g. `Weekly sync in 12m`.

- Reads your calendars through macOS Calendar, so add your Google account in System Settings > Internet Accounts with Calendars on.
- Skips all-day, cancelled, declined and already-ended events. A meeting that started under 5 minutes ago shows as `now`.
- Menu: full title and time, Look Ahead (1h, 4h, 8h, 24h, 48h, 96h; default 24h), Launch at Login, Quit.
- Event titles are shown as plain text with control and bidi characters removed; nothing in an event is opened or run.

Build and install (needs Xcode command line tools):

    ./build.sh --install

## Keeping calendar access across rebuilds

macOS ties the calendar permission to the app's code signature. Without a certificate, `build.sh` signs ad-hoc, which changes on every build, so after a rebuild the app may show "No calendar access" even though System Settings shows it on. To fix that once:

1. Open Keychain Access > Certificate Assistant > Create a Certificate.
2. Name it `NextMeeting Code Signing`, Identity Type "Self Signed Root", Certificate Type "Code Signing".
3. Rebuild. `build.sh` picks it up automatically (or set `SIGN_IDENTITY` to any identity you prefer).

If access is already stuck, reset it and grant it again:

    tccutil reset Calendar local.nextmeeting.NextMeeting
