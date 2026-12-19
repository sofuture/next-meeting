# NextMeeting

A tiny macOS menu bar app that shows only the title and time until your next meeting, e.g. `Weekly sync in 12m`.

- Reads your calendars through macOS Calendar, so add your Google account in System Settings > Internet Accounts with Calendars on.
- Skips all-day, cancelled and declined events. A meeting that started under 5 minutes ago shows as `now`.
- Menu: full title and time, Look Ahead (1h, 4h, 8h, 24h, 48h, 96h; default 24h), Launch at Login, Quit.

Build and install (needs Xcode command line tools):

    ./build.sh --install
