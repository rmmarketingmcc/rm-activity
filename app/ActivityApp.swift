// RM Activity: the app for RM Activity (scripts/activity_tracker.py), built like Sales Coach: a Dock icon and a
// normal window (close, minimise, quit) with the day, the stretch going on now, meetings, clients and the week,
// plus today's time in the menu bar (a red dot while on a call). The window can stay on top or sit on the
// desktop behind other windows. Code on GitHub and "Report a problem" are in the menus.
// It only reads widget.json (written by the tracker every 30 s) and draws widget.html from its own bundle;
// it records nothing itself. A widget: drag the window's edge (or Size in the menus) to make it wider, the height
// follows the panel; Edit widget (⌘E, or right-click the panel) adds, removes, resizes and moves its blocks. Started at login with --login (menu bar only, unless pinned to the desktop).
// RM's Mac builds it with `activity_tracker.py install-widget`; the public app with build.sh.
import AppKit
import WebKit

let navy = NSColor(srgbRed: 25 / 255, green: 34 / 255, blue: 48 / 255, alpha: 1)
let repoURL = URL(string: "https://github.com/rmmarketingmcc/rm-activity")!
let websiteURL = URL(string: "https://rmmarketingmcc.github.io/rm-activity/")!
let issuesURL = URL(string: "https://github.com/rmmarketingmcc/rm-activity/issues/new")!
let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"

final class ActivityApp: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, WKScriptMessageHandler, WKNavigationDelegate {
    let width: CGFloat = 340   // the first time; after that the width you dragged it to (frame autosave)
    let minWidth: CGFloat = 280, maxWidth: CGFloat = 1200   // at actual size; text size scales both
    let sizes: [(String, CGFloat)] = [("Small", 290), ("Medium", 340), ("Large", 460), ("Wide", 680)]
    let dataURL: URL
    let htmlURL: URL
    let pageURL: URL
    let atLogin = CommandLine.arguments.contains("--login")
    var item: NSStatusItem!
    var window: NSWindow!
    var web: WKWebView!
    var json = ""
    var summary = ""   // "Today 5h 12m, 1h 10m in meetings" for the menu
    var state = "stopped"
    var dayStart = "00:00"   // when a day starts, from widget.json (the tracker's current setting)
    let dayStarts = ["00:00", "03:00", "04:00", "05:00", "06:00", "07:00", "08:00"]
    var editing = false
    var pendingHeight: CGFloat?   // a height the panel asked for while the edge was being dragged

    var zoom: CGFloat {  // text size, ⌘+ / ⌘- / ⌘0
        get { CGFloat(UserDefaults.standard.object(forKey: "zoom") as? Double ?? 1.0) }
        set { UserDefaults.standard.set(Double(newValue), forKey: "zoom") }
    }

    override init() {
        let info = Bundle.main.infoDictionary ?? [:]
        let dataDir = (((info["RMDataDir"] as? String) ?? "~/google-ads-mcp/data/activity_tracker") as NSString).expandingTildeInPath
        dataURL = URL(fileURLWithPath: dataDir).appendingPathComponent("widget.json")
        pageURL = URL(fileURLWithPath: (((info["RMPage"] as? String) ?? (dataDir + "/index.html")) as NSString).expandingTildeInPath)
        htmlURL = Bundle.main.url(forResource: "widget", withExtension: "html") ?? URL(fileURLWithPath: "/dev/null")
        super.init()
    }

    /// Which blocks show, in which order and size: JSON from the panel ({order, hidden, big}), "null" = the standard.
    var layout: String {
        get {
            guard let s = UserDefaults.standard.string(forKey: "layout"), let d = s.data(using: .utf8),
                  (try? JSONSerialization.jsonObject(with: d)) != nil else { return "null" }
            return s
        }
        set { UserDefaults.standard.set(newValue, forKey: "layout") }
    }

    var contentWidth: CGFloat { window.contentRect(forFrameRect: window.frame).width }

    /// "normal" | "top" (floats over other windows) | "desktop" (behind every window, on the wallpaper)
    var level: String {
        get { UserDefaults.standard.string(forKey: "windowLevel") ?? "normal" }
        set { UserDefaults.standard.set(newValue, forKey: "windowLevel") }
    }

    // MARK: start

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"), let icon = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = icon
        }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 560),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "RM Activity"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden   // the panel has its own header
        window.backgroundColor = navy
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.standardWindowButton(.zoomButton)?.isEnabled = false   // a widget: no full screen, no zoom
        web = makeWeb()
        web.autoresizingMask = [.width, .height]
        window.contentView = web
        if !window.setFrameUsingName("RMActivityWindow"), let screen = NSScreen.screens.first {  // first time: top right
            let v = screen.visibleFrame
            window.setFrameTopLeftPoint(NSPoint(x: v.maxX - width - 24, y: v.maxY - 24))
        }
        window.setFrameAutosaveName("RMActivityWindow")
        applyLevel()

        NSApp.mainMenu = mainMenu()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.refresh() }
        refresh()
        if !atLogin || level == "desktop" { showWindow() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // Clicking the app in the Dock, Launchpad, Spotlight or Finder while it runs.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return false
    }

    func makeWeb() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "rm")
        let w = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: 560), configuration: config)
        w.setValue(false, forKey: "drawsBackground")
        w.pageZoom = zoom
        w.navigationDelegate = self
        w.loadFileURL(htmlURL, allowingReadAccessTo: htmlURL.deletingLastPathComponent())
        return w
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        web.evaluateJavaScript("window.setLayout && window.setLayout(\(layout))", completionHandler: nil)
        push()
    }

    func push() {
        guard !json.isEmpty else { return }
        web.evaluateJavaScript("window.render && window.render(\(json))", completionHandler: nil)
    }

    // MARK: data

    func refresh() {
        guard let data = try? Data(contentsOf: dataURL), let text = String(data: data, encoding: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            state = "stopped"
            setTitle("RM Activity", symbol: "exclamationmark.triangle", tint: nil)
            return
        }
        json = text
        dayStart = obj["day_starts_at"] as? String ?? "00:00"
        let generated = obj["generated"] as? Double ?? 0
        state = Date().timeIntervalSince1970 - generated > 180 ? "stopped" : (obj["state"] as? String ?? "active")
        let title = obj["menubar"] as? String ?? "0m"
        let day = obj["day"] as? [String: Any] ?? [:]
        let cats = day["cats"] as? [Double] ?? []
        let mi = obj["meetings_cat"] as? Int
        let meet = mi.flatMap { $0 < cats.count ? cats[$0] : nil } ?? 0
        summary = "Today \(title)" + (meet >= 60 ? ", \(dur(meet)) in meetings" : "")
        if state == "stopped" {
            setTitle(title, symbol: "exclamationmark.triangle", tint: nil)
        } else if obj["in_call"] as? Bool == true {
            setTitle(title, symbol: "circle.fill", tint: .systemRed)
        } else {
            setTitle(title, symbol: nil, tint: nil)
        }
        if window.isVisible { push() }
    }

    func dur(_ secs: Double) -> String {
        let m = Int((secs / 60).rounded())
        return m < 60 ? "\(m)m" : (m % 60 == 0 ? "\(m / 60)h" : "\(m / 60)h \(m % 60)m")
    }

    /// Text only in the menu bar; a small red dot while on a call, a warning sign when the tracker stopped.
    func setTitle(_ text: String, symbol: String?, tint: NSColor?) {
        guard let button = item.button else { return }
        if let symbol = symbol {
            let size: CGFloat = symbol == "circle.fill" ? 8 : 13
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "RM Activity")?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .regular))
            image?.isTemplate = tint == nil
            button.image = image
            button.imagePosition = .imageLeading
            button.title = " " + text
        } else {
            button.image = nil
            button.title = text
        }
        button.contentTintColor = tint
        button.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    }

    // MARK: window

    @objc func showWindow() {
        if window.isMiniaturized { window.deminiaturize(nil) }
        refresh()
        if level == "desktop" {
            window.orderFrontRegardless()
        } else {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
        keepOnScreen()
        push()
    }

    @objc func hideWindow() { window.orderOut(nil) }
    @objc func toggleWindow() { window.isVisible && !window.isMiniaturized ? hideWindow() : showWindow() }
    @objc func minimize() { window.miniaturize(nil) }

    func applyLevel() {
        switch level {
        case "top":
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        case "desktop":
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
            window.collectionBehavior = [.canJoinAllSpaces, .stationary]
        default:
            window.level = .normal
            window.collectionBehavior = [.fullScreenNone]
        }
    }

    @objc func toggleTop() { level = level == "top" ? "normal" : "top"; applyLevel(); showWindow() }
    @objc func toggleDesktop() { level = level == "desktop" ? "normal" : "desktop"; applyLevel(); showWindow() }

    /// Keep the whole window on the screen it is mostly on (two screens, a resize, a screen unplugged).
    func keepOnScreen() {
        let f0 = window.frame
        let screen = NSScreen.screens.max(by: { area($0.frame.intersection(f0)) < area($1.frame.intersection(f0)) }) ?? NSScreen.screens.first
        guard let v = screen?.visibleFrame else { return }
        var f = f0
        f.origin.x = min(max(f.origin.x, v.minX + 8), v.maxX - f.width - 8)
        f.origin.y = min(max(f.origin.y, v.minY + 8), v.maxY - f.height - 8)
        if f != f0 { window.setFrame(f, display: true) }
    }

    func area(_ r: NSRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }

    // MARK: size (drag the edge: the width is yours, the height always fits the panel)

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        NSSize(width: min(max(frameSize.width, minWidth * zoom), maxWidth * zoom), height: sender.frame.height)
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        if let h = pendingHeight { pendingHeight = nil; fitHeight(h) }
    }

    func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool { false }

    /// The window takes the panel's height (in CSS px, so times the text size), keeping its top edge where it is.
    func fitHeight(_ panel: CGFloat) {
        if window.inLiveResize { pendingHeight = panel; return }
        let maxH = ((window.screen ?? NSScreen.main)?.visibleFrame.height ?? 900) - 40
        let h = min(max(panel * zoom, 100), maxH)
        let content = window.contentRect(forFrameRect: window.frame)
        let w = min(max(content.width, minWidth * zoom), maxWidth * zoom)
        if abs(content.height - h) > 1 || abs(content.width - w) > 1 {
            var f = window.frameRect(forContentRect: NSRect(x: content.minX, y: content.maxY - h, width: w, height: h))
            f.origin.y = window.frame.maxY - f.height
            window.setFrame(f, display: true)
            keepOnScreen()
        }
    }

    /// A new width (Size menu, text size). A window on the right half of the screen grows to the left.
    func setWidth(_ w: CGFloat) {
        var f = window.frame
        let right = f.midX > ((window.screen ?? NSScreen.main)?.visibleFrame.midX ?? 0)
        let newW = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: min(max(w, minWidth * zoom), maxWidth * zoom), height: 10)).width
        if right { f.origin.x = f.maxX - newW }
        f.size.width = newW
        window.setFrame(f, display: true)
        keepOnScreen()
        push()   // the panel reflows and sends its new height
    }

    @objc func chooseSize(_ sender: NSMenuItem) {
        if let w = sender.representedObject as? Double { setWidth(CGFloat(w) * zoom) }
    }

    func sizeItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Size", action: nil, keyEquivalent: "")
        let sub = NSMenu(title: "Size")
        for (name, w) in sizes {
            let it = entry(name, #selector(chooseSize(_:)), on: abs(contentWidth - w * zoom) < 3)
            it.representedObject = Double(w)
            sub.addItem(it)
        }
        let hint = NSMenuItem(title: "Or drag the window's edge", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        sub.addItem(.separator())
        sub.addItem(hint)
        sub.delegate = self
        item.submenu = sub
        return item
    }

    /// Edit mode in the panel: remove, add, resize and move blocks.
    @objc func toggleEdit() {
        let on = !editing
        if on {
            showWindow()
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
        web.evaluateJavaScript("window.setEditing && window.setEditing(\(on))", completionHandler: nil)
    }

    var editTitle: String { editing ? "Done editing" : "Edit widget..." }

    /// Right-click on the panel.
    func showContextMenu() {
        let m = NSMenu()
        m.addItem(entry(editTitle, #selector(toggleEdit)))
        m.addItem(sizeItem())
        m.addItem(.separator())
        m.addItem(entry("Keep on top", #selector(toggleTop), on: level == "top"))
        m.addItem(entry("Pin to the desktop", #selector(toggleDesktop), on: level == "desktop"))
        m.addItem(.separator())
        m.addItem(entry("Open full page", #selector(openPage)))
        m.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    // MARK: menus

    func entry(_ title: String, _ action: Selector?, _ key: String = "", on: Bool = false) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: action, keyEquivalent: key)
        it.target = self
        it.state = on ? .on : .off
        return it
    }

    func mainMenu() -> NSMenu {
        let bar = NSMenu()
        let app = NSMenu()
        app.addItem(entry("RM Activity website", #selector(openWebsite)))
        app.addItem(entry("Code on GitHub", #selector(openGitHub)))
        app.addItem(entry("Report a problem...", #selector(reportProblem)))
        app.addItem(.separator())
        app.addItem(entry("Hide RM Activity", #selector(hideWindow), "h"))
        app.addItem(.separator())
        app.addItem(entry("Quit RM Activity", #selector(quitApp), "q"))
        let view = NSMenu(title: "View")
        view.addItem(entry("Open full page", #selector(openPage), "o"))
        view.addItem(.separator())
        view.addItem(entry("Edit widget...", #selector(toggleEdit), "e"))
        view.addItem(sizeItem())
        view.addItem(.separator())
        view.addItem(entry("Keep on top", #selector(toggleTop), "t"))
        view.addItem(entry("Pin to the desktop", #selector(toggleDesktop)))
        view.addItem(.separator())
        view.addItem(entry("Bigger text", #selector(bigger), "+"))
        let biggerEq = entry("Bigger text", #selector(bigger), "=")   // ⌘= is ⌘+ without shift on many keyboards
        biggerEq.isHidden = true
        view.addItem(biggerEq)
        view.addItem(entry("Smaller text", #selector(smaller), "-"))
        view.addItem(entry("Actual size", #selector(actualSize), "0"))
        view.addItem(.separator())
        view.addItem(dayStartItem())
        view.delegate = self
        let win = NSMenu(title: "Window")
        win.addItem(entry("Minimize", #selector(minimize), "m"))
        win.addItem(entry("Close", #selector(hideWindow), "w"))
        for (title, sub) in [("RM Activity", app), ("View", view), ("Window", win)] {
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            top.submenu = sub
            bar.addItem(top)
        }
        return bar
    }

    // The menu bar item's menu (and the View menu's ticks) are built fresh each time they open.
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu.title == "Day starts at" {
            for it in menu.items { it.state = (it.representedObject as? String) == dayStart ? .on : .off }
            return
        }
        if menu.title == "Size" {
            for it in menu.items {
                if let w = it.representedObject as? Double { it.state = abs(contentWidth - CGFloat(w) * zoom) < 3 ? .on : .off }
            }
            return
        }
        if menu.title == "View" {
            menu.items.first { $0.action == #selector(toggleEdit) }?.title = editTitle
            menu.items.first { $0.action == #selector(toggleTop) }?.state = level == "top" ? .on : .off
            menu.items.first { $0.action == #selector(toggleDesktop) }?.state = level == "desktop" ? .on : .off
            return
        }
        refresh()
        menu.removeAllItems()
        let head = entry(state == "stopped" ? "Tracking is not running" : summary, nil)
        head.isEnabled = false
        menu.addItem(head)
        menu.addItem(.separator())
        menu.addItem(entry(window.isVisible && !window.isMiniaturized ? "Hide window" : "Show window", #selector(toggleWindow)))
        menu.addItem(entry("Open full page", #selector(openPage)))
        menu.addItem(entry(editTitle, #selector(toggleEdit)))
        menu.addItem(sizeItem())
        menu.addItem(.separator())
        menu.addItem(entry("Keep on top", #selector(toggleTop), on: level == "top"))
        menu.addItem(entry("Pin to the desktop", #selector(toggleDesktop), on: level == "desktop"))
        menu.addItem(dayStartItem())
        menu.addItem(.separator())
        menu.addItem(entry("RM Activity website", #selector(openWebsite)))
        menu.addItem(entry("Code on GitHub", #selector(openGitHub)))
        menu.addItem(entry("Report a problem...", #selector(reportProblem)))
        let about = entry("RM Activity \(appVersion), made by RM Marketing", nil)
        about.isEnabled = false
        menu.addItem(about)
        menu.addItem(.separator())
        menu.addItem(entry("Quit RM Activity", #selector(quitApp)))
    }

    /// "Day starts at": before this time, work still counts as the day before (a night session stays one day).
    func dayStartItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Day starts at", action: nil, keyEquivalent: "")
        let sub = NSMenu(title: "Day starts at")
        for v in dayStarts {
            let it = entry(v == "00:00" ? "Midnight" : v, #selector(chooseDayStart(_:)), on: v == dayStart)
            it.representedObject = v
            sub.addItem(it)
        }
        sub.delegate = self
        item.submenu = sub
        return item
    }

    /// Written to prefs.json next to widget.json; the tracker sees it within 5 s and recounts every day.
    @objc func chooseDayStart(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? String else { return }
        let url = dataURL.deletingLastPathComponent().appendingPathComponent("prefs.json")
        var prefs = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Any] ?? [:]
        prefs["day_starts_at"] = v
        if let data = try? JSONSerialization.data(withJSONObject: prefs, options: [.prettyPrinted]) {
            try? data.write(to: url, options: .atomic)
        }
        dayStart = v
        for delay in [7.0, 15.0] {  // the tracker rewrites widget.json within a few seconds
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.refresh(); self?.push() }
        }
    }

    @objc func bigger() { setZoom(zoom + 0.1) }
    @objc func smaller() { setZoom(zoom - 0.1) }
    @objc func actualSize() { setZoom(1.0) }

    func setZoom(_ z: CGFloat) {
        let old = zoom
        zoom = min(max((z * 10).rounded() / 10, 0.8), 1.6)
        web.pageZoom = zoom
        setWidth(contentWidth / old * zoom)   // the same layout, bigger or smaller; the panel sends its new height
    }

    @objc func openPage() { NSWorkspace.shared.open(pageURL) }
    @objc func openGitHub() { NSWorkspace.shared.open(repoURL) }
    @objc func openWebsite() { NSWorkspace.shared.open(websiteURL) }
    @objc func quitApp() { NSApp.terminate(nil) }

    /// A GitHub issue with the technical facts filled in. Issues are public: never names, sites or clients.
    @objc func reportProblem() {
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let body = "What happened:\n\n\nWhat did you expect:\n\n\n---\nRM Activity \(appVersion), macOS \(os)\nTracker: \(state)\n"
        var parts = URLComponents(url: issuesURL, resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "body", value: body)]
        if let url = parts.url { NSWorkspace.shared.open(url) }
    }

    // MARK: messages from the panel

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let action = body["action"] as? String else { return }
        switch action {
        case "open":
            openPage()
        case "github":
            openGitHub()
        case "website":
            openWebsite()
        case "report":
            reportProblem()
        case "size":  // the window follows the panel's height, keeping its top edge where it is
            fitHeight(CGFloat(body["h"] as? Double ?? 560))
        case "menu":
            showContextMenu()
        case "layout":
            if let s = body["layout"] as? String { layout = s }
        case "editing":
            editing = body["on"] as? Bool ?? false
        default:
            break
        }
    }
}

// One copy only (Rasmus 2026-12-14: two RM Activity icons in the Dock). macOS reopens the app at login and launchd
// starts it as well; a lock held for the app's whole life makes the second copy hand over to the first and quit.
// exit(0) is a clean exit, so launchd's KeepAlive does not start it again.
let lockDir = NSHomeDirectory() + "/Library/Application Support/RM Activity"
try? FileManager.default.createDirectory(atPath: lockDir, withIntermediateDirectories: true)
let lockFD = open(lockDir + "/app.lock", O_CREAT | O_RDWR, 0o644)
if lockFD >= 0 && flock(lockFD, LOCK_EX | LOCK_NB) != 0 {
    let me = ProcessInfo.processInfo.processIdentifier
    if !CommandLine.arguments.contains("--login"),
       let other = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
           .first(where: { $0.processIdentifier != me }) {
        other.activate(options: [])
    }
    exit(0)
}

let app = NSApplication.shared
let delegate = ActivityApp()
app.delegate = delegate
app.setActivationPolicy(.regular)   // a Dock icon: open, minimise, close like any app
app.run()
