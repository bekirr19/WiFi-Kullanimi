import Foundation
import SystemConfiguration

/// What the system tells about the current connection without Location
/// Services permission. (Router MAC addresses are hidden from apps without
/// Local Network permission, and the Wi-Fi name without Location.)
struct WiFiConnection {
    let router: String
    /// This Mac's IPv4 address on the network.
    let address: String
    /// Start of the DHCP lease; changes when the Mac joins a network, and also
    /// on lease renewals (every 30 minutes on some phone hotspots).
    let leaseStart: Int

    /// e.g. "192.168.1.1|1792690914"
    var fingerprint: String { "\(router)|\(leaseStart)" }
}

enum NetworkFingerprint {
    private static let store = SCDynamicStoreCreate(nil, "WiFiKullanim" as CFString, nil, nil)

    static func current(interface: String) -> WiFiConnection? {
        guard let store,
              let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
              global["PrimaryInterface"] as? String == interface,
              let router = global["Router"] as? String,
              let service = global["PrimaryService"] as? String,
              let dhcp = SCDynamicStoreCopyValue(store, "State:/Network/Service/\(service)/DHCP" as CFString) as? [String: Any],
              let leaseStart = dhcp["LeaseStartTime"] as? Date else { return nil }
        let ipv4 = SCDynamicStoreCopyValue(store, "State:/Network/Service/\(service)/IPv4" as CFString) as? [String: Any]
        let address = (ipv4?["Addresses"] as? [String])?.first ?? ""
        return WiFiConnection(router: router, address: address, leaseStart: Int(leaseStart.timeIntervalSince1970))
    }
}
