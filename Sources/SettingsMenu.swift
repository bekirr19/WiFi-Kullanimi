import AppKit

/// The settings menu (gear button and right-click on the menu bar item).
/// Built with AppKit rather than a SwiftUI Menu: the popover refreshes every
/// second, and each refresh rebuilt the SwiftUI menu and closed it while open.
@MainActor
final class SettingsMenu: NSObject {
    private let model: UsageModel
    var onShowStats: (() -> Void)?

    init(model: UsageModel) {
        self.model = model
    }

    func popUpAtMouse() {
        make(includeQuit: false).popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    func make(includeQuit: Bool) -> NSMenu {
        let menu = NSMenu()

        addItem(to: menu, "Ayrıntılı istatistikler…", #selector(showStats))
        menu.addItem(.separator())

        menu.addItem(.sectionHeader(title: "Menü çubuğunda göster"))
        for part in MenuBarItem.allCases {
            let item = addItem(to: menu, part.title, #selector(toggleMenuBarItem(_:)))
            item.representedObject = part.rawValue
            item.state = model.menuBarItems.contains(part) ? .on : .off
        }

        menu.addItem(.separator())
        let cycle = NSMenuItem(title: "\"Bu Ay\" başlangıcı: ayın \(model.cycleStartDay). günü", action: nil, keyEquivalent: "")
        let days = NSMenu()
        for day in 1...28 {
            let item = addItem(to: days, "Ayın \(day). günü", #selector(selectCycleStartDay(_:)))
            item.tag = day
            item.state = model.cycleStartDay == day ? .on : .off
        }
        cycle.submenu = days
        menu.addItem(cycle)

        menu.addItem(.separator())
        addItem(to: menu, "Oturum açılışında başlat", #selector(toggleLaunchAtLogin))
            .state = model.launchAtLogin ? .on : .off

        menu.addItem(.separator())
        addItem(to: menu, "Veri dosyasını Finder'da göster", #selector(revealDataFile))
        addItem(to: menu, "Tüm verileri sıfırla…", #selector(confirmReset))

        if includeQuit {
            menu.addItem(.separator())
            menu.addItem(withTitle: "Wi-Fi Kullanımı'ndan Çık",
                         action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        }
        return menu
    }

    @discardableResult
    private func addItem(to menu: NSMenu, _ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func toggleMenuBarItem(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let part = MenuBarItem(rawValue: raw) else { return }
        model.toggleMenuBarItem(part)
    }

    @objc private func showStats() {
        onShowStats?()
    }

    @objc private func selectCycleStartDay(_ sender: NSMenuItem) {
        model.cycleStartDay = sender.tag
    }

    @objc private func toggleLaunchAtLogin() {
        model.setLaunchAtLogin(!model.launchAtLogin)
    }

    @objc private func revealDataFile() {
        model.revealDataFile()
    }

    @objc private func confirmReset() {
        model.confirmReset()
    }
}
