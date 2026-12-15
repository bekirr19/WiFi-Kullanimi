import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    private let model = UsageModel()
    private lazy var settingsMenu = SettingsMenu(model: model)
    private lazy var networkMenu = NetworkMenu(model: model)
    private lazy var statsModel = StatsModel(usage: model)
    private var statsWindow: NSWindow?
    /// Whether the statistics window can be seen (not closed, minimized,
    /// hidden or covered); its figures are only updated then.
    private var statsOnScreen = false
    private let popover = NSPopover()
    private var statusItem: NSStatusItem!
    private var sigtermSource: DispatchSourceSignal?
    /// Pending release of the closed popover's content (see popoverDidClose).
    private var releasePopoverContent: DispatchWorkItem?
    /// Clicks in other apps; .transient alone misses them over full-screen apps.
    private var outsideClickMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // One copy at a time: two would overwrite each other's data file. A copy
        // left in the Trash is told to quit; otherwise this one steps aside.
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0 != NSRunningApplication.current }
        for other in others where other.bundleURL?.path.contains("/.Trash/") == true {
            other.terminate()
        }
        if others.contains(where: { $0.bundleURL?.path.contains("/.Trash/") != true }) {
            NSApp.terminate(nil)
            return
        }

        // `kill`/`pkill` sends SIGTERM; quit normally so data is saved and nettop stopped.
        signal(SIGTERM, SIG_IGN)
        let sigterm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        sigterm.setEventHandler { NSApp.terminate(nil) }
        sigterm.resume()
        sigtermSource = sigterm

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "Wi-Fi Kullanımı"
        }

        popover.behavior = .transient
        popover.delegate = self

        settingsMenu.onShowStats = { [weak self] in self?.showStats() }
        NSApp.mainMenu = makeMainMenu()

        model.onTick = { [weak self] in self?.updateStatusItem() }
        model.start()
    }

    // MARK: Statistics window

    @objc private func showStats() {
        popover.performClose(nil)
        if statsWindow == nil {
            let hosting = NSHostingController(rootView: StatsView(stats: statsModel))
            hosting.sizingOptions = [.minSize]
            let window = NSWindow(contentViewController: hosting)
            window.title = "Wi-Fi Kullanımı – İstatistikler"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.isReleasedWhenClosed = false
            // Open on the Space the user is on, also over a full-screen app,
            // instead of macOS switching to the Space the window last lived on.
            window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            window.delegate = self
            window.setContentSize(NSSize(width: 960, height: 820))
            window.center()
            window.setFrameAutosaveName("StatsWindow")
            statsWindow = window
        }
        statsModel.windowDidShow()
        statsOnScreen = true
        // Stays an accessory app: a regular app's window can't join another
        // app's full-screen Space, so macOS would switch desktops to show it.
        statsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === statsWindow else { return }
        statsOnScreen = false
        statsModel.windowDidHide()
        // Let the window go: kept hidden it holds its charts and drawing surfaces
        // (~40 MB). It's rebuilt on the next open.
        DispatchQueue.main.async { [weak self] in self?.statsWindow = nil }
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        // After closing, statsOnScreen is already false, so a last "hidden" is a no-op.
        guard let window = notification.object as? NSWindow, window === statsWindow else { return }
        let visible = window.occlusionState.contains(.visible)
        guard visible != statsOnScreen else { return }
        statsOnScreen = visible
        if visible { statsModel.windowDidShow() } else { statsModel.windowDidHide() }
    }

    /// Not shown (accessory app), but supplies ⌘W, ⌘Q, ⌘I and editing shortcuts.
    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let holder = NSMenuItem()
            holder.submenu = menu
            main.addItem(holder)
            return menu
        }
        func item(_ title: String, _ action: Selector, _ key: String, target: AnyObject? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = target
            return item
        }
        _ = submenu("Wi-Fi Kullanımı", [
            item("İstatistikler", #selector(showStats), "i", target: self),
            .separator(),
            item("Wi-Fi Kullanımı'ndan Çık", #selector(NSApplication.terminate(_:)), "q"),
        ])
        _ = submenu("Düzen", [
            item("Kes", #selector(NSText.cut(_:)), "x"),
            item("Kopyala", #selector(NSText.copy(_:)), "c"),
            item("Yapıştır", #selector(NSText.paste(_:)), "v"),
            item("Tümünü Seç", #selector(NSText.selectAll(_:)), "a"),
        ])
        NSApp.windowsMenu = submenu("Pencere", [
            item("Küçült", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Kapat", #selector(NSWindow.performClose(_:)), "w"),
        ])
        return main
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.shutdown()
    }

    func popoverDidClose(_ notification: Notification) {
        model.isPopoverVisible = false
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
        // After a minute closed, let the content go: kept, it holds its views and
        // drawing surfaces (~9 MB). It's made again on the next open (its state,
        // such as the period and the open app rows, lives in the model); opening
        // again within the minute reuses it, so that stays as quick as before.
        releasePopoverContent?.cancel()
        let release = DispatchWorkItem { [weak self] in
            guard let self, !self.popover.isShown else { return }
            self.popover.contentViewController = nil
        }
        releasePopoverContent = release
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: release)
    }

    private func makePopoverContent() -> NSViewController {
        let hosting = NSHostingController(rootView: PopoverView(
            model: model,
            showNetworks: { [weak self] in self?.networkMenu.popUpAtMouse() },
            showSettings: { [weak self] in self?.settingsMenu.popUpAtMouse() },
            showStats: { [weak self] in self?.showStats() }))
        hosting.sizingOptions = [.preferredContentSize]
        return hosting
    }

    /// Opening the app again from Finder/Spotlight while it runs shows the popover.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !popover.isShown { showPopover() }
        return false
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            statusItem.menu = settingsMenu.make(includeQuit: true)
            sender.performClick(nil)
            statusItem.menu = nil
            return
        }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            showPopover()
        }
    }

    private func showPopover() {
        guard let button = statusItem.button else { return }
        // Always open on the connected network; another one can still be
        // picked from the list while the popover is open.
        model.networkSelection = .current
        model.isPopoverVisible = true
        releasePopoverContent?.cancel()
        if popover.contentViewController == nil {
            let content = makePopoverContent()
            popover.contentViewController = content
            // Open at the new content's own size, not the one the popover had last.
            popover.contentSize = content.view.fittingSize
        }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        if outsideClickMonitor == nil {
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.popover.performClose(nil) }
            }
        }
        popover.contentViewController?.view.window?.makeKey()
        NSApp.activate()
    }

    /// What the status item currently shows; redrawing it costs a layout pass,
    /// so it's skipped when nothing visible changed.
    private var shownStatus = ""

    private func updateStatusItem() {
        guard let button = statusItem.button else { return }
        let items = model.menuBarItems
        // Only the parts that are shown: a change in a hidden one (the speed,
        // with only the temperature on) mustn't cost a redraw.
        let speed = items.contains(.speed)
            ? (down: Fmt.compactSpeed(model.downSpeed), up: Fmt.compactSpeed(model.upSpeed)) : nil
        let today = items.contains(.today) ? Fmt.size(model.todayTotal.total) : nil
        let temperature = items.contains(.temperature) ? Fmt.compactTemperature(model.menuBarCPUTemperature) : nil
        let status = "\(items.map(\.rawValue).sorted())|\(speed?.down ?? "")|\(speed?.up ?? "")|\(today ?? "")|\(temperature ?? "")"
        guard status != shownStatus else { return }
        shownStatus = status

        button.title = ""
        button.imagePosition = .imageOnly
        button.image = StatusImage.compose(
            icon: items.contains(.icon),
            speed: speed,
            today: today,
            temperature: temperature)
    }

}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
