import AppKit
import EventKit
import ServiceManagement

// NextMeeting: a menu bar app that shows only the title and time until your next meeting.
// Reads events through macOS Calendar (EventKit), so any Google account added in
// System Settings > Internet Accounts with Calendars turned on is included.

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = EKEventStore()
    private var statusItem: NSStatusItem!
    private let detailItem = NSMenuItem(title: "Loading…", action: nil, keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
    private let privacyItem = NSMenuItem(title: "Grant Calendar Access…", action: #selector(openPrivacy), keyEquivalent: "")
    private var timer: Timer?
    private var hasAccess = false

    /// Max characters of the meeting title shown in the menu bar.
    private let maxTitleLength = 30
    /// A meeting that started less than this long ago still shows as "now".
    private let nowGrace: TimeInterval = 5 * 60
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

        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: .EKEventStoreChanged, object: store)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refresh), name: NSWorkspace.didWakeNotification, object: nil)

        requestAccess()
        let t = Timer(timeInterval: 15, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func requestAccess() {
        let done: (Bool, Error?) -> Void = { [weak self] granted, _ in
            DispatchQueue.main.async {
                self?.hasAccess = granted
                self?.refresh()
            }
        }
        if #available(macOS 14.0, *) {
            store.requestFullAccessToEvents(completion: done)
        } else {
            store.requestAccess(to: .event, completion: done)
        }
    }

    @objc private func refresh() {
        guard hasAccess else {
            statusItem.button?.title = "📅 No calendar access"
            detailItem.title = "NextMeeting needs access to your calendars"
            privacyItem.isHidden = false
            return
        }
        privacyItem.isHidden = true

        let now = Date()
        let predicate = store.predicateForEvents(withStart: now.addingTimeInterval(-nowGrace),
                                                 end: now.addingTimeInterval(TimeInterval(lookaheadHours) * 3600),
                                                 calendars: nil)
        let next = store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.status != .canceled && !isDeclined($0) }
            .filter { $0.startDate >= now.addingTimeInterval(-nowGrace) }
            .sorted { $0.startDate < $1.startDate }
            .first

        guard let event = next else {
            statusItem.button?.title = "No meetings"
            detailItem.title = "No meetings in the next \(lookaheadHours)h"
            return
        }

        let title = (event.title?.isEmpty == false ? event.title! : "Untitled")
        let short = title.count > maxTitleLength ? String(title.prefix(maxTitleLength - 1)) + "…" : title
        let seconds = event.startDate.timeIntervalSince(now)
        let when = seconds <= 0 ? "now" : "in " + format(seconds)
        statusItem.button?.title = "\(short) \(when)"

        let tf = DateFormatter()
        tf.dateStyle = .none
        tf.timeStyle = .short
        detailItem.title = "\(title) — \(tf.string(from: event.startDate))–\(tf.string(from: event.endDate))"
    }

    private func format(_ seconds: TimeInterval) -> String {
        let mins = Int((seconds / 60).rounded(.up))
        if mins < 60 { return "\(mins)m" }
        let h = mins / 60, m = mins % 60
        return m == 0 ? "\(h)h" : "\(h)h \(m)m"
    }

    private func isDeclined(_ event: EKEvent) -> Bool {
        guard let me = event.attendees?.first(where: { $0.isCurrentUser }) else { return false }
        return me.participantStatus == .declined
    }

    @objc private func selectLookahead(_ sender: NSMenuItem) {
        lookaheadHours = sender.tag
        updateLookaheadState()
        refresh()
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
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
        } catch {
            NSLog("NextMeeting: launch at login change failed: \(error)")
        }
        updateLoginState()
    }

    private func updateLoginState() {
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
