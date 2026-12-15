import AppKit

/// Picks which network the popover reports on. AppKit for the same reason as
/// SettingsMenu: a SwiftUI Menu would close on the popover's per-second refresh.
@MainActor
final class NetworkMenu: NSObject {
    private let model: UsageModel

    init(model: UsageModel) {
        self.model = model
    }

    func popUpAtMouse() {
        make().popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    func make() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(.sectionHeader(title: "Gösterilecek ağ"))
        for network in model.recordedNetworks {
            let connected = network == model.currentNetworkKey
            let item = NSMenuItem(title: UsageModel.displayName(network) + (connected ? " (bağlı)" : ""),
                                  action: #selector(selectNetwork(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = network
            item.state = model.shownNetwork == network ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let all = NSMenuItem(title: "Tüm ağlar", action: #selector(selectAll), keyEquivalent: "")
        all.target = self
        all.state = model.shownNetwork == nil ? .on : .off
        menu.addItem(all)

        let current = model.currentNetworkKey
        let others = model.recordedNetworks.filter {
            $0 != current && !$0.isEmpty && !$0.hasPrefix(UsageModel.unnamedPrefix)
        }
        if !current.isEmpty, !current.hasPrefix(UsageModel.unnamedPrefix), !others.isEmpty {
            menu.addItem(.separator())
            let merge = NSMenuItem(title: "Bağlı ağla birleştir", action: nil, keyEquivalent: "")
            let networks = NSMenu()
            for network in others {
                let item = NSMenuItem(title: network, action: #selector(mergeIntoCurrent(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = network
                networks.addItem(item)
            }
            merge.submenu = networks
            menu.addItem(merge)
        }
        return menu
    }

    /// For one place with several Wi-Fi names, like a router's 2.4 and 5 GHz bands.
    @objc private func mergeIntoCurrent(_ sender: NSMenuItem) {
        guard let network = sender.representedObject as? String else { return }
        let current = model.currentNetworkKey
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "“\(network)” ile “\(current)” birleştirilsin mi?"
        alert.informativeText = "İkisinin kullanımı “\(current)” altında toplanır ve bundan sonra tek ağ "
            + "olarak sayılır; aynı modemin 2,4 ve 5 GHz ağları gibi."
        alert.addButton(withTitle: "Birleştir")
        alert.addButton(withTitle: "Vazgeç")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        model.mergeNetworks([network], into: current)
    }

    @objc private func selectNetwork(_ sender: NSMenuItem) {
        guard let network = sender.representedObject as? String else { return }
        // Choosing the connected network follows the connection from then on.
        model.networkSelection = network == model.currentNetworkKey ? .current : .named(network)
    }

    @objc private func selectAll() {
        model.networkSelection = .all
    }
}
