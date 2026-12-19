import AppKit
import EventKit
import ServiceManagement

// NextMeeting: a menu bar app that shows only the title and time until your next meeting.
// Reads events through macOS Calendar (EventKit), so any Google account added in
// System Settings > Internet Accounts with Calendars turned on is included.

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var store = EKEventStore()
    private var statusItem: NSStatusItem!
    private let detailItem = NSMenuItem(title: "Loading…", action: nil, keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
    private let privacyItem = NSMenuItem(title: "Grant Calendar Access…", action: #selector(openPrivacy), keyEquivalent: "")
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    /// Whether access was granted at the last refresh, to notice when it changes.
    private var hadAccess = false
    /// The next meeting from the last EventKit query, and when that query ran. The timer
    /// only recomputes the countdown from this; EventKit is queried again on change.
    private var cachedEvent: EKEvent?
    private var lastQuery: Date?

    private enum Access { case granted, denied, undetermined }

    /// Max characters of the meeting title shown in the menu bar (kept short to fit beside the notch).
    private let maxTitleLength = 20
    /// Max characters of the meeting title shown in the menu.
    private let maxDetailLength = 100
    /// A meeting that started less than this long ago still shows as "now".
    private let nowGrace: TimeInterval = 5 * 60
    /// How often to update the countdown, so it is never more than this late.
    private let refreshInterval: TimeInterval = 5
    /// Longest time between EventKit queries when nothing signals a change.
    private let requeryInterval: TimeInterval = 60
    private let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()
    private let datedFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()
    /// Choices for how far ahead to look for the next meeting, in hours.
    private let lookaheadChoices = [1, 4, 8, 24, 48, 96]
    private let lookaheadKey = "lookaheadHours"
    private let lookaheadMenu = NSMenu()
    private var lookaheadHours: Int {
        get {
            let h = UserDefaults.standard.integer(forKey: lookaheadKey)
            return lookaheadChoices.contains(h) ? h : 24
        }
        set { UserDefaults.standard.set(newValue, forKey: lookaheadKey) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "…"

        let menu = NSMenu()
        menu.delegate = self
        detailItem.isEnabled = false
        menu.addItem(detailItem)
        menu.addItem(.separator())
        privacyItem.target = self
        privacyItem.isHidden = true
        menu.addItem(privacyItem)
        for h in lookaheadChoices {
            let item = NSMenuItem(title: "\(h)h", action: #selector(selectLookahead(_:)), keyEquivalent: "")
            item.target = self
            item.tag = h
            lookaheadMenu.addItem(item)
        }
        let lookaheadItem = NSMenuItem(title: "Look Ahead", action: nil, keyEquivalent: "")
        lookaheadItem.submenu = lookaheadMenu
        menu.addItem(lookaheadItem)
        updateLookaheadState()
        loginItem.target = self
        menu.addItem(loginItem)
        let quit = NSMenuItem(title: "Quit NextMeeting", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
        statusItem.menu = menu
        updateLoginState()

        // Deliver on the main queue: EventKit may post its change notification from any thread.
        observers.append(NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: nil, queue: .main) { [weak self] _ in self?.refresh(requery: true) })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.refresh(requery: true) })
        observers.append(NotificationCenter.default.addObserver(
            forName: .NSSystemClockDidChange, object: nil, queue: .main) { [weak self] _ in self?.refresh(requery: true) })

        requestAccess()
        let t = Timer(timeInterval: refreshInterval, repeats: true) { [weak self] _ in self?.refresh(requery: false) }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func menuWillOpen(_ menu: NSMenu) {
        // Pick up changes made in System Settings while the app was running.
        updateLoginState()
        refresh(requery: true)
    }

    private func requestAccess() {
        let done: (Bool, Error?) -> Void = { [weak self] _, _ in
            DispatchQueue.main.async { self?.refresh(requery: true) }
        }
        if #available(macOS 14.0, *) {
            store.requestFullAccessToEvents(completion: done)
        } else {
            store.requestAccess(to: .event, completion: done)
        }
    }

    /// Reads the current permission every time, so granting or revoking access in
    /// System Settings takes effect without relaunching.
    private func currentAccess() -> Access {
        let status = EKEventStore.authorizationStatus(for: .event)
        if status == .notDetermined { return .undetermined }
        if #available(macOS 14.0, *) {
            return status == .fullAccess ? .granted : .denied
        }
        return status == .authorized ? .granted : .denied
    }

    /// Updates the menu bar. With requery false it reuses the cached event unless that
    /// is stale (ended, past the "now" grace, or older than requeryInterval).
    private func refresh(requery: Bool) {
        var requery = requery
        switch currentAccess() {
        case .undetermined:
            // The permission prompt is still open.
            statusItem.button?.title = "…"
            detailItem.title = "Waiting for calendar access"
            privacyItem.isHidden = true
            hadAccess = false
            cachedEvent = nil
            return
        case .denied:
            statusItem.button?.title = "📅 No calendar access"
            detailItem.title = "NextMeeting needs access to your calendars"
            privacyItem.isHidden = false
            hadAccess = false
            cachedEvent = nil
            return
        case .granted:
            if !hadAccess {
                // A store created before access was granted can stay empty; start fresh.
                store = EKEventStore()
                hadAccess = true
                requery = true
            }
        }
        privacyItem.isHidden = true

        let now = Date()
        if let last = lastQuery, now.timeIntervalSince(last) < requeryInterval, now >= last {
            if let e = cachedEvent, e.endDate <= now || e.startDate < now.addingTimeInterval(-nowGrace) {
                requery = true
            }
        } else {
            requery = true
        }
        if requery {
            let predicate = store.predicateForEvents(withStart: now.addingTimeInterval(-nowGrace),
                                                     end: now.addingTimeInterval(TimeInterval(lookaheadHours) * 3600),
                                                     calendars: nil)
            cachedEvent = store.events(matching: predicate)
                .filter { !$0.isAllDay && $0.status != .canceled && !isDeclined($0) }
                .filter { $0.startDate >= now.addingTimeInterval(-nowGrace) && $0.endDate > now }
                .sorted { $0.startDate < $1.startDate }
                .first
            lastQuery = now
        }

        guard let event = cachedEvent else {
            statusItem.button?.title = "No meetings"
            detailItem.title = "No meetings in the next \(lookaheadHours)h"
            return
        }

        // Event titles come from whoever sent the invite, so clean them before display.
        let title = sanitize(event.title)
        let seconds = event.startDate.timeIntervalSince(now)
        let when = seconds <= 0 ? "now" : "in " + format(seconds)
        statusItem.button?.title = "\(truncate(title, to: maxTitleLength)) \(when)"
        detailItem.title = "\(truncate(title, to: maxDetailLength)) — \(timeRange(event.startDate, event.endDate))"
    }

    private func format(_ seconds: TimeInterval) -> String {
        let mins = Int((seconds / 60).rounded(.up))
        if mins < 60 { return "\(mins)m" }
        let h = mins / 60, m = mins % 60
        return m == 0 ? "\(h)h" : "\(h)h \(m)m"
    }

    /// Times only for today ("10:00 AM–10:30 AM"); otherwise the start gets a date
    /// ("Tomorrow, 10:00 AM–10:30 AM"), and so does the end when the event crosses midnight.
    private func timeRange(_ start: Date, _ end: Date) -> String {
        let cal = Calendar.current
        let time = timeFormatter, dated = datedFormatter
        let startText = cal.isDateInToday(start) ? time.string(from: start) : dated.string(from: start)
        let endText = cal.isDate(start, inSameDayAs: end) ? time.string(from: end) : dated.string(from: end)
        return "\(startText)–\(endText)"
    }

    /// Cleans a title that came from whoever sent the invite: drops bidirectional
    /// overrides and other invisible format characters (which can spoof the menu bar
    /// text), keeps ZWJ/ZWNJ so emoji sequences stay intact, turns control characters
    /// and newlines into spaces, caps stacked combining marks (so a title can't draw
    /// tall "Zalgo" text over the menu bar), and collapses runs of whitespace.
    private func sanitize(_ raw: String?) -> String {
        let bidi: ClosedRange<UInt32> = 0x202A...0x202E
        let isolates: ClosedRange<UInt32> = 0x2066...0x2069
        let directionMarks: Set<UInt32> = [0x200E, 0x200F, 0x061C]
        let joiners: Set<UInt32> = [0x200C, 0x200D]
        let maxStackedMarks = 2
        var scalars = String.UnicodeScalarView()
        var markRun = 0
        for s in (raw ?? "").unicodeScalars {
            let v = s.value
            if bidi.contains(v) || isolates.contains(v) || directionMarks.contains(v) { continue }
            if joiners.contains(v) {
                scalars.append(s)
                continue
            }
            switch s.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator:
                scalars.append(" ")
                markRun = 0
            case .format:
                continue
            case .nonspacingMark, .enclosingMark:
                if markRun < maxStackedMarks { scalars.append(s) }
                markRun += 1
            default:
                if CharacterSet.whitespacesAndNewlines.contains(s) {
                    scalars.append(" ")
                } else {
                    scalars.append(s)
                }
                markRun = 0
            }
        }
        let cleaned = String(scalars).split(separator: " ").joined(separator: " ")
        return cleaned.isEmpty ? "Untitled" : cleaned
    }

    private func truncate(_ s: String, to limit: Int) -> String {
        s.count > limit ? String(s.prefix(limit - 1)) + "…" : s
    }

    private func isDeclined(_ event: EKEvent) -> Bool {
        guard let attendees = event.attendees, !attendees.isEmpty else { return false }
        if let me = attendees.first(where: { $0.isCurrentUser }) {
            return me.participantStatus == .declined
        }
        // isCurrentUser can miss when the invite went to a different address than the
        // account's; for Google accounts the calendar's source title is the account email.
        guard let account = event.calendar?.source?.title.lowercased(), account.contains("@") else { return false }
        let me = attendees.first { a in
            a.url.absoluteString.lowercased().replacingOccurrences(of: "mailto:", with: "") == account
        }
        return me?.participantStatus == .declined
    }

    @objc private func selectLookahead(_ sender: NSMenuItem) {
        lookaheadHours = sender.tag
        updateLookaheadState()
        refresh(requery: true)
    }

    private func updateLookaheadState() {
        for item in lookaheadMenu.items { item.state = item.tag == lookaheadHours ? .on : .off }
    }

    @objc private func openPrivacy() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!
        NSWorkspace.shared.open(url)
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        if service.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
            return
        }
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
        } catch {
            NSLog("NextMeeting: launch at login change failed: %@", "\(error)")
            let alert = NSAlert()
            alert.messageText = "Couldn't change Launch at Login"
            alert.informativeText = error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
        if service.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        }
        updateLoginState()
    }

    private func updateLoginState() {
        switch SMAppService.mainApp.status {
        case .enabled:
            loginItem.title = "Launch at Login"
            loginItem.state = .on
        case .requiresApproval:
            loginItem.title = "Launch at Login (approve in System Settings…)"
            loginItem.state = .mixed
        default:
            loginItem.title = "Launch at Login"
            loginItem.state = .off
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
