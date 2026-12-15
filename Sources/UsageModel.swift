import AppKit
import Combine
import CoreLocation
import CoreWLAN
import Network
import ServiceManagement

struct Usage: Codable, Equatable {
    var rx: UInt64 = 0
    var tx: UInt64 = 0
    var total: UInt64 { rx &+ tx }

    mutating func add(_ other: Usage) {
        rx &+= other.rx
        tx &+= other.tx
    }
}

struct AppRecord: Codable {
    var name: String
    var detail: String?
    var path: String?
    var isApp: Bool
    var usage = Usage()
    /// Usage by server owner (DestinationClassifier label). Optional so data
    /// saved before this existed still decodes.
    var destinations: [String: Usage]?

    mutating func addDestination(_ label: String, _ usage: Usage) {
        destinations = destinations ?? [:]
        destinations![label, default: Usage()].add(usage)
    }
}

struct NetworkDay: Codable {
    /// Interface counters: everything that went over Wi-Fi.
    var total = Usage()
    /// Per-app counters from nettop, keyed by AppIdentity.key.
    var apps: [String: AppRecord] = [:]
    /// Interface usage per hour of the day (24 entries). Optional: only
    /// recorded since hourly statistics were added.
    var hourly: [Usage]?

    mutating func addHourly(_ hour: Int, _ usage: Usage) {
        if hourly?.count != 24 { hourly = Array(repeating: Usage(), count: 24) }
        hourly![hour].add(usage)
    }

    mutating func merge(_ other: NetworkDay) {
        total.add(other.total)
        for (key, app) in other.apps {
            guard var existing = apps[key] else {
                apps[key] = app
                continue
            }
            existing.usage.add(app.usage)
            for (label, usage) in app.destinations ?? [:] { existing.addDestination(label, usage) }
            apps[key] = existing
        }
        if let hours = other.hourly, hours.count == 24 {
            for hour in 0..<24 { addHourly(hour, hours[hour]) }
        }
    }
}

struct UsageDatabase: Codable {
    var version = 1
    /// "yyyy-MM-dd" -> network name ("" when the name can't be read) -> usage
    var days: [String: [String: NetworkDay]] = [:]
    /// Days moved to the archive file (see UsageModel's Archive), without their
    /// apps: what the charts need, a few hundred bytes a day. Optional so that
    /// files without an archive still decode.
    var archived: [String: [String: NetworkDay]]?

    /// The same JSON as JSONEncoder gives for the whole value, made one day at
    /// a time: encoding everything at once builds a copy of the whole history
    /// as intermediate objects first, many MB that stay with the app after
    /// each save.
    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        var out = Data("{\"version\":\(version)".utf8)
        func section(_ name: String, _ days: [String: [String: NetworkDay]]) throws {
            out.append(contentsOf: ",\"\(name)\":{".utf8)
            for (index, day) in days.keys.sorted().enumerated() {
                try autoreleasepool {
                    if index > 0 { out.append(UInt8(ascii: ",")) }
                    out.append(try encoder.encode(day))
                    out.append(UInt8(ascii: ":"))
                    out.append(try encoder.encode(days[day]!))
                }
            }
            out.append(UInt8(ascii: "}"))
        }
        try section("days", days)
        if let archived { try section("archived", archived) }
        out.append(UInt8(ascii: "}"))
        return out
    }

    /// Adds `other`'s usage to this history.
    mutating func merge(_ other: UsageDatabase) {
        for (day, networks) in other.days {
            for (name, data) in networks {
                days[day, default: [:]][name, default: NetworkDay()].merge(data)
            }
        }
        for (day, networks) in other.archived ?? [:] {
            archived = archived ?? [:]
            archived![day] = networks
        }
    }
}

/// The popover's periods. The whole history is in the statistics window, so
/// the popover never needs the archived days (see UsageModel's Archive).
enum Period: String, CaseIterable, Identifiable {
    case today, month
    var id: String { rawValue }
    var title: String {
        switch self {
        case .today: "Bugün"
        case .month: "Bu Ay"
        }
    }
    var caption: String {
        switch self {
        case .today: "Bugün toplam"
        case .month: "Bu ay toplam"
        }
    }
}

/// Which network's usage the popover shows.
enum NetworkSelection: Equatable {
    /// Follows whatever network the Mac is connected to.
    case current
    case all
    case named(String)

    init(storage: String) {
        switch storage {
        case "current": self = .current
        case "all": self = .all
        default: self = storage.hasPrefix("name:") ? .named(String(storage.dropFirst(5))) : .current
        }
    }

    var storage: String {
        switch self {
        case .current: "current"
        case .all: "all"
        case .named(let name): "name:" + name
        }
    }
}

/// Parts of the menu bar item; any combination can be turned on.
enum MenuBarItem: String, CaseIterable, Identifiable {
    case icon, speed, today, temperature
    var id: String { rawValue }
    var title: String {
        switch self {
        case .icon: "Simge"
        case .speed: "Anlık hız"
        case .today: "Bugünkü toplam (bu ağ)"
        case .temperature: "CPU sıcaklığı"
        }
    }
}

struct AppRow: Identifiable {
    struct Destination: Identifiable {
        let name: String
        let usage: Usage
        var id: String { name }
    }

    let id: String
    let name: String
    let detail: String?
    let path: String?
    let isApp: Bool
    let usage: Usage
    /// Largest first; the part not attributed to any server comes last.
    let destinations: [Destination]
    /// The programs merged into this row (Claude and Claude Code), largest
    /// first; empty when it's a single program.
    let parts: [Destination]
}

extension [AppRow] {
    /// Folds apps under `UsageModel.smallAppLimit` into one "Diğer" row at the
    /// end, whose parts are those apps; a lone small app keeps its own row.
    func groupingSmallApps() -> [AppRow] {
        let small = filter { $0.usage.total < UsageModel.smallAppLimit }
        guard small.count > 1 else { return self }
        var usage = Usage()
        var servers: [String: Usage] = [:]
        for row in small {
            usage.add(row.usage)
            for destination in row.destinations where destination.name != UsageModel.unattributed {
                servers[destination.name, default: Usage()].add(destination.usage)
            }
        }
        let others = AppRow(id: UsageModel.smallAppsID, name: "Diğer", detail: "\(small.count) uygulama",
                            path: nil, isApp: false, usage: usage,
                            destinations: UsageModel.destinationList(servers, of: usage),
                            parts: small.map { AppRow.Destination(name: $0.name, usage: $0.usage) })
        return filter { $0.usage.total >= UsageModel.smallAppLimit } + [others]
    }
}

struct Summary {
    var total = Usage()
    var rows: [AppRow] = []
    /// Interface traffic not attributed to any process (protocol overhead, system).
    var other = Usage()
}

@MainActor
final class UsageModel: NSObject, ObservableObject {
    /// Bumped every second while the popover is open so the view re-reads live values.
    @Published private(set) var revision = 0
    @Published var period: Period = .today
    /// App rows whose server breakdown is open in the popover.
    @Published var expandedApps: Set<String> = []
    @Published var networkSelection: NetworkSelection {
        didSet { UserDefaults.standard.set(networkSelection.storage, forKey: "networkSelection") }
    }
    /// Day of the month (1–28) on which "Bu Ay" starts, e.g. an ISP's billing day.
    @Published var cycleStartDay: Int {
        didSet {
            UserDefaults.standard.set(cycleStartDay, forKey: "cycleStartDay")
            revision &+= 1
            onTick?()
        }
    }
    @Published var menuBarItems: Set<MenuBarItem> {
        didSet {
            UserDefaults.standard.set(menuBarItems.map(\.rawValue), forKey: "menuBarItems")
            onTick?()
            refreshMenuBarTemperature()
        }
    }

    /// Turns one part on or off; the icon stays when everything else is off.
    func toggleMenuBarItem(_ item: MenuBarItem) {
        var items = menuBarItems
        if items.contains(item) { items.remove(item) } else { items.insert(item) }
        menuBarItems = items.isEmpty ? [.icon] : items
    }

    private(set) var ssid: String?
    private(set) var wifiOn = true
    private(set) var interfaceName = "en0"
    private(set) var downSpeed: Double = 0
    private(set) var upSpeed: Double = 0
    private(set) var todayTotal = Usage()
    private(set) var temperatures = Temperatures()
    private(set) var menuBarCPUTemperature: Double?
    private(set) var locationStatus: CLAuthorizationStatus = .notDetermined {
        // Kept for troubleshooting: shows whether the permission survived an update.
        didSet { UserDefaults.standard.set(Int(locationStatus.rawValue), forKey: "locationStatus") }
    }
    /// Id of the current Wi-Fi connection, nil when unknown: the fingerprint it
    /// had when it began (see connectionID(for:)).
    private(set) var currentFingerprint: String?
    /// ["id", "router", "address"] of the last connection seen.
    private var lastConnection = UserDefaults.standard.dictionary(forKey: "lastConnection") as? [String: String] ?? [:]
    private var askedForLocation = false
    /// The last network usage was filed under and when it was last confirmed.
    private var lastNetworkKey: (key: String, date: Date)?

    /// Called after every one-second tick (the status item redraws itself here).
    var onTick: (() -> Void)?
    var isPopoverVisible = false {
        didSet {
            if isPopoverVisible {
                revision &+= 1
                refreshTemperatures()
            }
        }
    }

    private var db = UsageDatabase()
    private var lastCounters: ByteCounters?
    private var countersInterface = ""
    private var lastTick = Date()
    private var tickCount = 0
    private var dirty = false
    private var lastSave = Date()
    private var timer: Timer?
    private var monitor: NettopMonitor?
    private let pathMonitor = NWPathMonitor(requiredInterfaceType: .wifi)
    /// ["fingerprint": NetworkFingerprint, "ssid": name] from when the name was last readable.
    private var knownNetwork = UserDefaults.standard.dictionary(forKey: "knownNetwork") as? [String: String] ?? [:]
    /// Wi-Fi names counted as one network, e.g. a router's 2.4 and 5 GHz bands:
    /// name -> the name its usage is recorded and shown under.
    private var networkAliases = UserDefaults.standard.dictionary(forKey: "networkAliases") as? [String: String] ?? [:]
    private let locationManager = CLLocationManager()
    private let fileURL: URL
    /// Holds new data while an existing `fileURL` can't be read (see save()).
    private let pendingURL: URL
    /// Days older than `archiveAgeDays` (see Archive).
    private let archiveURL: URL
    /// The archive file's content while something needs it; nil otherwise.
    private var archive: UsageDatabase?
    private var archiveUsedAt = Date.distantPast
    /// Set while the statistics window is on screen: a loaded archive stays in
    /// memory until then, and 30 seconds more (reopening soon after reuses it).
    var keepsArchive = false {
        didSet { if !keepsArchive { archiveUsedAt = Date() } }
    }
    /// The day the archive was last brought up to date.
    private var archivedOnDay = ""
    private let backupDirectory: URL
    /// False while `fileURL` exists but can't be read: writing it would replace
    /// the history with only what was recorded since launch.
    private var mainFileReadable = true
    private let classifier: DestinationClassifier
    private typealias PendingUsage = (day: String, network: String, app: String, usage: Usage)
    /// Traffic waiting for its server to be identified, by host.
    private var pendingDestinations: [String: [PendingUsage]] = [:]

    static let defaultDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("WiFiKullanim", isDirectory: true)

    convenience override init() {
        self.init(directory: Self.defaultDirectory)
    }

    init(directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("usage.json")
        pendingURL = directory.appendingPathComponent("usage.bekleyen.json")
        archiveURL = directory.appendingPathComponent("gecmis.json")
        backupDirectory = directory.appendingPathComponent("Yedekler", isDirectory: true)
        classifier = DestinationClassifier(directory: directory)
        let savedItems = (UserDefaults.standard.stringArray(forKey: "menuBarItems") ?? []).compactMap(MenuBarItem.init)
        menuBarItems = savedItems.isEmpty ? [.speed] : Set(savedItems)
        let selection = NetworkSelection(storage: UserDefaults.standard.string(forKey: "networkSelection") ?? "")
        if case .named(let key) = selection, key.isEmpty || key.hasPrefix(Self.unnamedPrefix) {
            // Looking at an unnamed network is a one-off; start from the connected one.
            networkSelection = .current
            UserDefaults.standard.set(NetworkSelection.current.storage, forKey: "networkSelection")
        } else {
            networkSelection = selection
        }
        let savedStartDay = UserDefaults.standard.integer(forKey: "cycleStartDay")
        cycleStartDay = (1...28).contains(savedStartDay) ? savedStartDay : 1
        super.init()
        load()
    }

    // MARK: Lifecycle

    func start() {
        // Location permission is asked for when a Wi-Fi name can't be read (see
        // refreshWiFi) or when the user clicks "Ağ adını göster".
        locationManager.delegate = self
        locationStatus = locationManager.authorizationStatus
        // Launch at login is on by default and the choice is remembered. The
        // registration points at where the app was, so after a move it's made
        // again; otherwise the old copy (say, in the Trash) would start at login.
        if launchAtLoginWanted {
            let path = Bundle.main.bundlePath
            if UserDefaults.standard.string(forKey: "loginItemPath") != path {
                try? SMAppService.mainApp.unregister()
            }
            if !launchAtLogin { setLaunchAtLogin(true) }
            UserDefaults.standard.set(path, forKey: "loginItemPath")
        }
        refreshWiFi()
        todayTotal = computeTodayTotal()

        classifier.onClassified = { [weak self] host, label in
            self?.resolvePending(host: host, label: label)
        }
        monitor = NettopMonitor { [weak self] entries in
            MainActor.assumeIsolated { self?.record(entries) }
        }
        monitor?.start()
        refreshMenuBarTemperature()

        // Asking CoreWLAN costs ~10 ms of IPC, so it's done when the Wi-Fi path
        // changes (join, leave, power) and otherwise only every 30 seconds.
        pathMonitor.pathUpdateHandler = { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshWiFi() }
        }
        pathMonitor.start(queue: .main)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.save() }
        }

        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.3  // lets macOS batch the wake-up with others
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tick()
    }

    func shutdown() {
        timer?.invalidate()
        pathMonitor.cancel()
        monitor?.stop()
        save()
    }

    // MARK: Sampling

    private func tick() {
        tickCount &+= 1
        if tickCount % 30 == 0 { refreshWiFi() }

        let now = Date()
        if countersInterface != interfaceName {
            // A different interface has unrelated counters; start a fresh baseline.
            countersInterface = interfaceName
            lastCounters = nil
        }
        if let counters = InterfaceCounters.read(interfaceName) {
            if let last = lastCounters {
                let delta = Usage(rx: counters.rx >= last.rx ? counters.rx - last.rx : 0,
                                  tx: counters.tx >= last.tx ? counters.tx - last.tx : 0)
                let elapsed = max(now.timeIntervalSince(lastTick), 0.5)
                downSpeed = Double(delta.rx) / elapsed
                upSpeed = Double(delta.tx) / elapsed
                if delta.total > 0 {
                    let hour = Calendar.current.component(.hour, from: now)
                    updateToday {
                        $0.total.add(delta)
                        $0.addHourly(hour, delta)
                    }
                }
            }
            lastCounters = counters
        } else {
            lastCounters = nil
            downSpeed = 0
            upSpeed = 0
        }
        lastTick = now

        todayTotal = computeTodayTotal()
        // The whole history is rewritten each time, so not too often; sleep and
        // quit save too.
        if !mainFileReadable, tickCount % 10 == 0 { retryLoadIfNeeded() }
        if dirty, now.timeIntervalSince(lastSave) >= 120 { save() }
        let day = Self.dayKey(now)
        if mainFileReadable, day != archivedOnDay {
            archivedOnDay = day
            archiveOldDays()
        }
        // Let go of the archive once nothing has asked for it for a while; never
        // while the statistics window is on screen, which reloads every minute.
        if archive != nil, !keepsArchive, now.timeIntervalSince(archiveUsedAt) > 30 { archive = nil }
        onTick?()
        // While the popover is open its full read supplies the menu bar's value too.
        if tickCount % 5 == 0, !isPopoverVisible { refreshMenuBarTemperature() }
        if isPopoverVisible {
            if tickCount % 5 == 0 { refreshTemperatures() }
            revision &+= 1
        }
    }

    /// Read only while the menu bar shows it, so it costs nothing otherwise.
    private func refreshMenuBarTemperature() {
        guard menuBarItems.contains(.temperature) else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let value = TemperatureSensors.readCPU()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.menuBarCPUTemperature = value
                    self?.onTick?()
                }
            }
        }
    }

    /// Read only while the popover is open, so it costs nothing in the background.
    private func refreshTemperatures() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let values = TemperatureSensors.read()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.temperatures = values
                    let changed = self.menuBarCPUTemperature != values.cpu
                    self.menuBarCPUTemperature = values.cpu
                    if changed, self.menuBarItems.contains(.temperature) { self.onTick?() }
                    self.revision &+= 1
                }
            }
        }
    }

    private func record(_ entries: [NettopEntry]) {
        let day = Self.dayKey(Date())
        let network = currentNetworkKey
        updateToday { today in
            for entry in entries {
                let identity = entry.identity
                today.apps[identity.key, default: AppRecord(name: identity.name, detail: identity.detail,
                                                            path: identity.path, isApp: identity.isApp)]
                    .usage.add(Usage(rx: entry.rx, tx: entry.tx))
            }
        }
        for entry in entries {
            for (host, usage) in hostShares(entry) {
                if let label = classifier.label(for: host) {
                    db.days[day]?[network]?.apps[entry.identity.key]?.addDestination(label, usage)
                } else {
                    pendingDestinations[host, default: []].append((day, network, entry.identity.key, usage))
                }
            }
        }
    }

    private func resolvePending(host: String, label: String) {
        guard let waiting = pendingDestinations.removeValue(forKey: host) else { return }
        for item in waiting {
            db.days[item.day]?[item.network]?.apps[item.app]?.addDestination(label, item.usage)
        }
        dirty = true
    }

    /// Splits an app's traffic over the hosts it talked to in this sample.
    /// Connections that opened and closed between two samples aren't listed by
    /// nettop, so the hosts in view get the app's traffic in proportion, but
    /// at most `maxStretch` times what was seen going to them; the rest stays
    /// unattributed ("Ayrıntısız"). A sample with no host in view attributes
    /// nothing: hosts from an earlier sample are not assumed, since the traffic
    /// may well be another site's. Sockets without a remote address ("*")
    /// don't say where their traffic went, so they're left out.
    private func hostShares(_ entry: NettopEntry) -> [(String, Usage)] {
        var seen: [String: Usage] = [:]
        var unknown = Usage()
        for flow in entry.flows {
            if flow.host == "*" {
                unknown.add(Usage(rx: flow.rx, tx: flow.tx))
            } else {
                seen[flow.host, default: Usage()].add(Usage(rx: flow.rx, tx: flow.tx))
            }
        }
        // What went through sockets without a remote address isn't the hosts'.
        let amount = Usage(rx: entry.rx - min(unknown.rx, entry.rx), tx: entry.tx - min(unknown.tx, entry.tx))
        guard !seen.isEmpty else { return [] }
        let stretch = Self.maxStretch
        // Each direction on its own: bytes seen received don't vouch for bytes sent.
        let seenSum = seen.values.reduce(into: Usage()) { $0.add($1) }
        func capped(_ total: UInt64, seen: UInt64) -> UInt64 {
            min(total, seen.multipliedReportingOverflow(by: stretch).overflow ? .max : seen * stretch)
        }
        let rx = Self.split(capped(amount.rx, seen: seenSum.rx), weights: seen.mapValues { $0.rx }, fallback: seen.mapValues(\.total))
        let tx = Self.split(capped(amount.tx, seen: seenSum.tx), weights: seen.mapValues { $0.tx }, fallback: seen.mapValues(\.total))
        return seen.keys
            .map { ($0, Usage(rx: rx[$0] ?? 0, tx: tx[$0] ?? 0)) }
            .filter { $0.1.total > 0 }
    }

    /// How far an app's traffic is spread over the connections seen: up to this
    /// many times their bytes (connections come and go between samples).
    private static let maxStretch: UInt64 = 4

    /// Divides `amount` in proportion to `weights` (or `fallback` when those are
    /// all zero); rounding leftovers go to the largest share.
    private static func split(_ amount: UInt64, weights: [String: UInt64], fallback: [String: UInt64]) -> [String: UInt64] {
        let weights = weights.values.contains { $0 > 0 } ? weights : fallback
        let sum = weights.values.reduce(0, +)
        guard amount > 0, sum > 0 else { return [:] }
        var shares = weights.mapValues { UInt64(Double(amount) * Double($0) / Double(sum)) }
        let given = shares.values.reduce(0, +)
        if let largest = weights.max(by: { $0.value < $1.value })?.key, amount > given {
            shares[largest, default: 0] += amount - given
        }
        return shares
    }

    private func updateToday(_ body: (inout NetworkDay) -> Void) {
        body(&db.days[Self.dayKey(Date()), default: [:]][currentNetworkKey, default: NetworkDay()])
        dirty = true
    }

    private func refreshWiFi() {
        guard let interface = CWWiFiClient.shared().interface() else {
            wifiOn = false
            ssid = nil
            return
        }
        if let name = interface.interfaceName { interfaceName = name }
        wifiOn = interface.powerOn()
        guard wifiOn else {
            ssid = nil
            currentFingerprint = nil
            return
        }
        // The name needs Location Services permission. Without it, reuse the name
        // last read on this same connection; failing that, usage is filed under
        // this connection's fingerprint and moved to its name once that's known.
        let fingerprint = NetworkFingerprint.current(interface: interfaceName).map(connectionID(for:))
        currentFingerprint = fingerprint
        let live = interface.ssid()
        if live == nil, locationStatus == .notDetermined, !askedForLocation {
            askedForLocation = true
            locationManager.requestWhenInUseAuthorization()
        }
        if let live {
            let name = networkAliases[live] ?? live
            ssid = name
            if let fingerprint {
                if knownNetwork != ["fingerprint": fingerprint, "ssid": name] {
                    knownNetwork = ["fingerprint": fingerprint, "ssid": name]
                    UserDefaults.standard.set(knownNetwork, forKey: "knownNetwork")
                }
                moveNetworkUsage(Self.unnamedPrefix + fingerprint, to: name)
            }
        } else if let fingerprint, fingerprint == knownNetwork["fingerprint"], let known = knownNetwork["ssid"] {
            ssid = networkAliases[known] ?? known
        } else {
            ssid = nil
        }
        if let key = ssid ?? fingerprint.map({ Self.unnamedPrefix + $0 }) {
            lastNetworkKey = (key, Date())
        }
    }

    /// DHCP renewals change the lease start, so the fingerprint alone would split
    /// one connection into several. While the router and this Mac's address stay
    /// the same, it's treated as the same connection and keeps its first id.
    private func connectionID(for connection: WiFiConnection) -> String {
        if lastConnection["router"] == connection.router, lastConnection["address"] == connection.address,
           let id = lastConnection["id"] {
            return id
        }
        lastConnection = ["id": connection.fingerprint, "router": connection.router, "address": connection.address]
        UserDefaults.standard.set(lastConnection, forKey: "lastConnection")
        return connection.fingerprint
    }

    /// Prefix of keys for connections whose Wi-Fi name isn't known (yet).
    static let unnamedPrefix = "?"

    /// The key the current connection's usage is filed under: its Wi-Fi name,
    /// "?<fingerprint>" while the name is unknown, or "" when even the
    /// connection can't be identified.
    var currentNetworkKey: String {
        if let ssid { return ssid }
        if let currentFingerprint { return Self.unnamedPrefix + currentFingerprint }
        // Moving between networks there's a moment with neither a name nor an
        // address yet; its few KB count toward the network just left.
        if let last = lastNetworkKey, Date().timeIntervalSince(last.date) < 300 { return last.key }
        return ""
    }

    /// Counts the networks `names` as one called `name` from now on, and moves
    /// their past usage under it (a router's 2.4 and 5 GHz bands, say).
    func mergeNetworks(_ names: [String], into name: String) {
        for source in names where source != name {
            networkAliases[source] = name
            // Names merged into `source` earlier now go to `name` too.
            for (alias, target) in networkAliases where target == source { networkAliases[alias] = name }
        }
        UserDefaults.standard.set(networkAliases, forKey: "networkAliases")
        applyNetworkAliases()
        if let current = ssid, let merged = networkAliases[current] { ssid = merged }
    }

    private func applyNetworkAliases() {
        for (alias, name) in networkAliases where alias != name {
            moveNetworkUsage(alias, to: name)
        }
    }

    /// Moves the usage recorded under the network `key` (an unnamed connection
    /// whose name is now known, or a merged network) to `name`, on every day.
    func moveNetworkUsage(_ key: String, to name: String) {
        var moved = Self.move(key, to: name, in: &db.days)
        var archiveMoved = false
        // Archived days too; the archive file is only opened when they have it.
        if db.archived?.values.contains(where: { $0[key] != nil }) == true,
           modifyArchive({ Self.move(key, to: name, in: &$0.days) }) {
            Self.move(key, to: name, in: &db.archived!)
            moved = true
            archiveMoved = true
        }
        guard moved else { return }
        // Server lookups still in flight point at the old key.
        for (host, waiting) in pendingDestinations {
            pendingDestinations[host] = waiting.map { item in
                item.network == key ? (item.day, name, item.app, item.usage) : item
            }
        }
        if case .named(key) = networkSelection { networkSelection = .named(name) }
        dirty = true
        revision &+= 1
        // Keep usage.json's archived totals in step with the file just written.
        if archiveMoved { save() }
    }

    @discardableResult
    private static func move(_ key: String, to name: String, in days: inout [String: [String: NetworkDay]]) -> Bool {
        var moved = false
        for day in days.keys {
            guard let unnamed = days[day]?.removeValue(forKey: key) else { continue }
            days[day]![name, default: NetworkDay()].merge(unnamed)
            moved = true
        }
        return moved
    }

    /// Today's usage on the current network (all networks when it can't be identified).
    private func computeTodayTotal() -> Usage {
        let day = Self.dayKey(Date())
        // Normally empty; has today only if the clock was once far ahead.
        let archived = db.archived?[day] ?? [:]
        let key = currentNetworkKey
        var total = Usage()
        for networks in [db.days[day] ?? [:], archived] {
            if !key.isEmpty {
                total.add(networks[key]?.total ?? Usage())
            } else {
                for data in networks.values { total.add(data.total) }
            }
        }
        return total
    }

    // MARK: Reporting

    var networkTitle: String {
        if !wifiOn { return "Wi-Fi kapalı" }
        return ssid ?? "Wi-Fi (adı bilinmiyor)"
    }

    /// The network key the popover reports on; nil means all networks
    /// (also when following the connected network but its name is unknown).
    var shownNetwork: String? {
        switch networkSelection {
        case .current: currentNetworkKey.isEmpty ? nil : currentNetworkKey
        case .all: nil
        case .named(let name): name
        }
    }

    var shownNetworkTitle: String {
        switch networkSelection {
        case .current: networkTitle
        case .all: "Tüm ağlar"
        case .named(let name): Self.displayName(name)
        }
    }

    /// Networks with recorded usage: the connected one first, unnamed last.
    var recordedNetworks: [String] {
        var names = Set(db.days.values.flatMap(\.keys))
        names.formUnion((db.archived ?? [:]).values.flatMap(\.keys))
        let current = currentNetworkKey
        if !current.isEmpty { names.insert(current) }
        func rank(_ name: String) -> Int {
            name == current ? 0 : (name.isEmpty || name.hasPrefix(Self.unnamedPrefix)) ? 2 : 1
        }
        return names.sorted {
            rank($0) != rank($1) ? rank($0) < rank($1)
                : $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
    }

    // MARK: History

    struct DayUsage: Identifiable {
        let date: Date
        let usage: Usage
        var id: Date { date }
    }

    struct NetworkUsage: Identifiable {
        let name: String
        let usage: Usage
        var id: String { name }
    }

    /// Every day's totals and hourly usage, archived days included (their apps
    /// aren't in memory, see Archive).
    private var chartDays: [(key: String, value: [String: NetworkDay])] {
        Array(db.days) + Array(db.archived ?? [:])
    }

    /// The first day with any recorded usage.
    var firstRecordedDay: Date? {
        [db.days.keys.min(), db.archived?.keys.min()].compactMap { $0 }.min()
            .flatMap { Self.dayFormatter.date(from: $0) }
    }

    /// Every day from `first` to `last`, including days without data.
    func dailyUsage(from first: Date, to last: Date, network: String?) -> [DayUsage] {
        let calendar = Calendar.current
        var result: [DayUsage] = []
        var date = calendar.startOfDay(for: first)
        let end = calendar.startOfDay(for: last)
        while date <= end {
            var usage = Usage()
            let key = Self.dayKey(date)
            for networks in [db.days[key], db.archived?[key]] {
                for (name, data) in networks ?? [:] where network == nil || name == network {
                    usage.add(data.total)
                }
            }
            result.append(DayUsage(date: date, usage: usage))
            date = calendar.date(byAdding: .day, value: 1, to: date)!
        }
        return result
    }

    /// Usage per hour of the day summed over `days`; nil when none of those
    /// days has hourly data yet.
    func hourlyUsage(days: ClosedRange<String>, network: String?) -> [Usage]? {
        var hours = Array(repeating: Usage(), count: 24)
        var found = false
        for (day, networks) in chartDays where days.contains(day) {
            for (name, data) in networks where network == nil || name == network {
                guard let hourly = data.hourly, hourly.count == 24 else { continue }
                found = true
                for hour in 0..<24 { hours[hour].add(hourly[hour]) }
            }
        }
        return found ? hours : nil
    }

    /// Usage per network over `days`, largest first.
    func networkUsage(days: ClosedRange<String>) -> [NetworkUsage] {
        var totals: [String: Usage] = [:]
        for (day, networks) in chartDays where days.contains(day) {
            for (name, data) in networks { totals[name, default: Usage()].add(data.total) }
        }
        return totals.map { NetworkUsage(name: $0.key, usage: $0.value) }
            .filter { $0.usage.total > 0 }
            .sorted { $0.usage.total > $1.usage.total }
    }

    /// The dates the popover's period covers, e.g. "1 – 22 Ekim 2026".
    var periodRangeText: String {
        let today = Date()
        switch period {
        case .today: return Fmt.date("d MMMM, EEEE", today)
        case .month: return Fmt.range(cycleStart(containing: today), today)
        }
    }

    /// Set when recording began after the start of the period shown.
    var recordingStartNote: String? {
        guard period == .month, let first = firstRecordedDay, first > cycleStart(containing: Date()) else { return nil }
        return "Kayıt başlangıcı: " + Fmt.date("d MMMM", first)
    }

    /// Start of the monthly period containing `date`: the most recent
    /// `cycleStartDay` of a month on or before it.
    func cycleStart(containing date: Date) -> Date {
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: date)
        var components = calendar.dateComponents([.year, .month], from: day)
        components.day = cycleStartDay
        let start = calendar.date(from: components)!
        return start <= day ? start : calendar.date(byAdding: .month, value: -1, to: start)!
    }

    /// The monthly period before the one containing `date`.
    func previousCycle(before date: Date) -> (start: Date, end: Date) {
        let calendar = Calendar.current
        let currentStart = cycleStart(containing: date)
        let end = calendar.date(byAdding: .day, value: -1, to: currentStart)!
        return (cycleStart(containing: end), end)
    }

    static func displayName(_ network: String) -> String {
        if network.isEmpty { return "Adı bilinmeyen ağ" }
        guard network.hasPrefix(unnamedPrefix) else { return network }
        // "?192.168.1.1|1792690914" -> "Adı bilinmeyen ağ (192.168.1.1)"
        let router = network.dropFirst().split(separator: "|").first.map(String.init) ?? ""
        return "Adı bilinmeyen ağ (\(router))"
    }

    /// The popover's period on its selected network.
    func summary() -> Summary {
        summary(days: periodDays, network: shownNetwork)
    }

    /// Day keys covered by the popover's period.
    private var periodDays: ClosedRange<String> {
        let today = Date()
        switch period {
        case .today: return Self.dayKey(today)...Self.dayKey(today)
        case .month: return Self.dayKey(cycleStart(containing: today))...Self.dayKey(today)
        }
    }

    /// Usage on the days whose keys fall in `days` (all when nil), on `network`
    /// (all when nil).
    func summary(days: ClosedRange<String>?, network: String?) -> Summary {
        var total = Usage()
        // Rows are merged by name: the same app or tool at another path (e.g. after
        // an update), or recorded by name only because it exited before it could be
        // identified, is still one row.
        var merged: [String: AppRecord] = [:]
        var destinations: [String: [String: Usage]] = [:]
        var parts: [String: [String: Usage]] = [:]
        for (day, networks) in Array(db.days) + archiveDays(for: days) where days?.contains(day) ?? true {
            for (name, data) in networks where network == nil || name == network {
                total.add(data.total)
                for app in data.apps.values {
                    let row = Self.row(for: app)
                    // Prefer a record with a path, which gives the row its icon.
                    if merged[row.name]?.path == nil {
                        merged[row.name] = AppRecord(name: row.name, detail: app.detail, path: row.iconPath,
                                                     isApp: app.isApp, usage: merged[row.name]?.usage ?? Usage())
                    }
                    merged[row.name]!.usage.add(app.usage)
                    parts[row.name, default: [:]][app.name, default: Usage()].add(app.usage)
                    for (label, usage) in app.destinations ?? [:] {
                        destinations[row.name, default: [:]][label, default: Usage()].add(usage)
                    }
                }
            }
        }

        let rows = merged
            .map { name, app in
                AppRow(id: name, name: app.name, detail: app.detail, path: app.path, isApp: app.isApp,
                       usage: app.usage, destinations: Self.destinationList(destinations[name] ?? [:], of: app.usage),
                       parts: Self.partList(parts[name] ?? [:], row: name))
            }
            .filter { $0.usage.total > 0 }
            .sorted { $0.usage.total > $1.usage.total }
            .groupingSmallApps()
        let appSum = rows.reduce(into: Usage()) { $0.add($1.usage) }
        // The headline is the interface counters, which count every packet once.
        // The apps can add up to more (data saved before local announcements
        // were left out counted those once per listening app); then there's
        // simply no unattributed part.
        let other = Usage(rx: total.rx > appSum.rx ? total.rx - appSum.rx : 0,
                          tx: total.tx > appSum.tx ? total.tx - appSum.tx : 0)
        return Summary(total: total, rows: rows, other: other)
    }

    /// Apps that used less than this in the shown period are listed together.
    nonisolated static let smallAppLimit: UInt64 = 10_000_000
    nonisolated static let smallAppsID = "\u{1}small"

    private static var rowCache: [String: (name: String, iconPath: String)] = [:]

    /// The row an app's usage is shown under: a program kept in another app's
    /// Application Support folder (Claude Code under .../Application Support/Claude)
    /// counts as part of that app.
    private static func row(for app: AppRecord) -> (name: String, iconPath: String?) {
        guard app.isApp, let path = app.path else { return (app.name, app.path) }
        if let cached = rowCache[path] { return cached }
        var row = (name: app.name, iconPath: path)
        if let owner = AppResolver.ownerApp(ofBundle: path) {
            row = (AppResolver.displayName(ofBundle: owner), owner)
        }
        rowCache[path] = row
        return row
    }

    private static func partList(_ byName: [String: Usage], row: String) -> [AppRow.Destination] {
        guard byName.count > 1 else { return [] }
        return byName
            .map { AppRow.Destination(name: $0.key == row ? "\(row) uygulaması" : $0.key, usage: $0.value) }
            .filter { $0.usage.total > 0 }
            .sorted { $0.usage.total > $1.usage.total }
    }

    nonisolated static let unattributed = "Ayrıntısız"

    /// Largest first, plus whatever part of the app's usage has no server
    /// (recorded before this breakdown existed, or with no connection in view).
    nonisolated static func destinationList(_ byLabel: [String: Usage], of total: Usage) -> [AppRow.Destination] {
        var list = byLabel
            .map { AppRow.Destination(name: $0.key, usage: $0.value) }
            .sorted { $0.usage.total > $1.usage.total }
        guard !list.isEmpty else { return [] }
        let attributed = list.reduce(into: Usage()) { $0.add($1.usage) }
        let rest = Usage(rx: total.rx > attributed.rx ? total.rx - attributed.rx : 0,
                         tx: total.tx > attributed.tx ? total.tx - attributed.tx : 0)
        if rest.total > 0 { list.append(AppRow.Destination(name: unattributed, usage: rest)) }
        return groupingSmallServers(list)
    }

    /// Servers under this much are listed together in an app's breakdown.
    nonisolated static let smallServerLimit: UInt64 = 50_000_000
    nonisolated static let smallServersPrefix = "Diğer ("

    /// Folds the servers under `smallServerLimit` into "Diğer (n sunucu)". The
    /// largest one keeps its own line when all are small (an app under 50 MB).
    private nonisolated static func groupingSmallServers(_ list: [AppRow.Destination]) -> [AppRow.Destination] {
        var keep = list.filter { $0.usage.total >= smallServerLimit }
        var small = list.filter { $0.usage.total < smallServerLimit }
        if keep.isEmpty, !small.isEmpty {
            let largest = small.indices.max { small[$0].usage.total < small[$1].usage.total }!
            keep = [small.remove(at: largest)]
        }
        guard small.count > 1 else { return list }
        let usage = small.reduce(into: Usage()) { $0.add($1.usage) }
        return keep + [AppRow.Destination(name: smallServersPrefix + "\(small.count) sunucu)", usage: usage)]
    }

    // MARK: Settings & actions

    var needsLocationPermission: Bool {
        switch locationStatus {
        case .notDetermined, .denied, .restricted: true
        default: false
        }
    }

    func requestLocation() {
        if locationStatus == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(url)
        }
    }

    var launchAtLogin: Bool {
        SMAppService.mainApp.status == .enabled
    }

    private var launchAtLoginWanted: Bool {
        UserDefaults.standard.object(forKey: "launchAtLoginWanted") as? Bool ?? true
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: "launchAtLoginWanted")
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("WiFiKullanim: launch at login change failed: \(error)")
        }
        revision &+= 1
    }

    func revealDataFile() {
        save()
        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
    }

    func confirmReset() {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Tüm kullanım verileri silinsin mi?"
        alert.informativeText = "Şimdiye kadar kaydedilen tüm Wi-Fi kullanım geçmişi kalıcı olarak silinir."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Sil")
        alert.addButton(withTitle: "Vazgeç")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        db = UsageDatabase()
        archive = nil
        try? FileManager.default.removeItem(at: archiveURL)
        if FileManager.default.fileExists(atPath: archiveURL.path) {
            // Couldn't delete it: empty it, or its days would come back.
            try? JSONEncoder().encode(UsageDatabase()).write(to: archiveURL, options: .atomic)
        }
        try? FileManager.default.removeItem(at: pendingURL)
        pendingDestinations = [:]
        dirty = true
        save()
        todayTotal = Usage()
        revision &+= 1
        onTick?()
    }

    // MARK: Archive

    // usage.json holds the last `archiveAgeDays` days, which covers the popover's
    // periods (today and the current monthly period). Older days go to
    // gecmis.json, read only when the statistics window shows a range that
    // reaches them. So the history in memory, and what's rewritten every two
    // minutes, stays about a month long however long the app is used. The
    // archived days' totals and hourly usage stay in usage.json for the charts.

    private static let archiveAgeDays = 35

    /// The archived days for a summary over `range` (all days when nil); empty
    /// when it doesn't reach them.
    private func archiveDays(for range: ClosedRange<String>?) -> [(key: String, value: [String: NetworkDay])] {
        guard let archived = db.archived, !archived.isEmpty else { return [] }
        if let range, !archived.keys.contains(where: range.contains) { return [] }
        // Only the days usage.json lists as archived (an older gecmis.json put
        // back from a backup mustn't add days twice). A day missing from the
        // file, or a file that can't be read, still counts its total, without apps.
        let full = loadArchive()?.days ?? [:]
        return archived.map { day, light in (day, full[day] ?? light) }
    }

    /// The archive, read from disk if it isn't in memory; an empty one when the
    /// file doesn't exist yet, nil when it can't be read.
    private func loadArchive() -> UsageDatabase? {
        archiveUsedAt = Date()
        if let archive { return archive }
        guard FileManager.default.fileExists(atPath: archiveURL.path) else { return UsageDatabase() }
        do {
            let loaded = try autoreleasepool {
                try JSONDecoder().decode(UsageDatabase.self, from: Data(contentsOf: archiveURL))
            }
            archive = loaded
            return loaded
        } catch {
            NSLog("WiFiKullanim: can't read \(archiveURL.path): \(error)")
            return nil
        }
    }

    /// Changes the archive file; false (and nothing changed) when it can't be
    /// read or written.
    @discardableResult
    private func modifyArchive(_ body: (inout UsageDatabase) -> Void) -> Bool {
        let wasLoaded = archive != nil
        guard var stored = loadArchive() else { return false }
        body(&stored)
        do {
            let data = try stored.encoded()
            backUpOncePerDay(archiveURL, prefix: "gecmis-")
            try data.write(to: archiveURL, options: .atomic)
        } catch {
            NSLog("WiFiKullanim: can't write \(archiveURL.path): \(error)")
            return false
        }
        archive = wasLoaded ? stored : nil
        return true
    }

    /// Moves the days older than `archiveAgeDays` from usage.json to the archive.
    /// The archive is written first: should the app stop in between, a day is in
    /// both files and the next run, finding it still in usage.json, puts it in
    /// the archive again in place of the copy there.
    private func archiveOldDays() {
        guard mainFileReadable else { return }
        let cutoff = Self.dayKey(Calendar.current.date(byAdding: .day, value: -Self.archiveAgeDays, to: Date())!)
        let old = db.days.filter { $0.key < cutoff }
        guard !old.isEmpty else { return }
        // The first time, keep the whole history as it was in one file.
        let firstCopy = backupDirectory.appendingPathComponent("arsivleme-oncesi-usage.json")
        if db.archived == nil, !FileManager.default.fileExists(atPath: firstCopy.path) {
            try? FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
            try? FileManager.default.copyItem(at: fileURL, to: firstCopy)
        }
        let alreadyArchived = Set((db.archived ?? [:]).keys)
        let written = modifyArchive { archive in
            for (day, networks) in old {
                if alreadyArchived.contains(day) {
                    // Usage filed under an old day later (the clock was changed).
                    for (name, data) in networks { archive.days[day, default: [:]][name, default: NetworkDay()].merge(data) }
                } else {
                    archive.days[day] = networks
                }
            }
        }
        guard written else { return }
        var archived = db.archived ?? [:]
        for (day, networks) in old {
            db.days[day] = nil
            for (name, data) in networks {
                archived[day, default: [:]][name, default: NetworkDay()]
                    .merge(NetworkDay(total: data.total, apps: [:], hourly: data.hourly))
            }
        }
        db.archived = archived
        dirty = true
        save()
    }

    // MARK: Persistence

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func dayKey(_ date: Date) -> String {
        dayFormatter.string(from: date)
    }

    private enum StoredHistory {
        case missing
        case loaded(UsageDatabase)
        case unreadable
    }

    private func load() {
        // Data parked while the main file couldn't be read, possibly in an earlier run.
        if let data = try? Data(contentsOf: pendingURL),
           let parked = try? JSONDecoder().decode(UsageDatabase.self, from: data) {
            db = parked
            dirty = true
        }
        attachStoredHistory()
        renameAppsAsShown()
        applyNetworkAliases()
    }

    /// Brings saved app names in line with how apps are named now (records from
    /// before "claude" was shown as "Claude Code"), so old and new rows merge.
    private func renameAppsAsShown() {
        var names: [String: String] = [:]
        for (day, networks) in db.days {
            for (network, data) in networks {
                for (key, app) in data.apps where app.isApp {
                    guard let path = app.path, FileManager.default.fileExists(atPath: path) else { continue }
                    let name = names[path] ?? AppResolver.displayName(ofBundle: path)
                    names[path] = name
                    if name != app.name {
                        db.days[day]![network]!.apps[key]!.name = name
                        dirty = true
                    }
                }
            }
        }
    }

    /// Retries reading a main file that couldn't be read so far.
    func retryLoadIfNeeded() {
        guard !mainFileReadable else { return }
        attachStoredHistory()
    }

    /// Adds the saved history to what's in memory (normally nothing at launch;
    /// after a failed read, what was recorded since).
    private func attachStoredHistory() {
        switch readStoredHistory() {
        case .unreadable:
            if mainFileReadable {
                NSLog("WiFiKullanim: can't read \(fileURL.path); keeping new data in \(pendingURL.lastPathComponent) and retrying")
            }
            mainFileReadable = false
        case .missing:
            mainFileReadable = true
        case .loaded(var stored):
            stored.merge(db)
            db = stored
            if !mainFileReadable { dirty = true }
            mainFileReadable = true
        }
    }

    private func readStoredHistory() -> StoredHistory {
        let manager = FileManager.default
        guard manager.fileExists(atPath: fileURL.path) else { return .missing }
        guard let data = try? Data(contentsOf: fileURL) else { return .unreadable }
        do {
            return .loaded(try JSONDecoder().decode(UsageDatabase.self, from: data))
        } catch {
            // Content that can't be decoded: keep it aside rather than overwrite it.
            let aside = fileURL.deletingPathExtension()
                .appendingPathExtension("bozuk-\(Int(Date().timeIntervalSince1970)).json")
            guard (try? manager.moveItem(at: fileURL, to: aside)) != nil else { return .unreadable }
            NSLog("WiFiKullanim: could not decode usage data, moved to \(aside.path): \(error)")
            return .missing
        }
    }

    func save() {
        guard dirty else { return }
        do {
            let data = try db.encoded()
            if mainFileReadable {
                backUpOncePerDay(fileURL, prefix: "usage-")
                try data.write(to: fileURL, options: .atomic)
                // Anything parked is part of the main file now.
                try? FileManager.default.removeItem(at: pendingURL)
            } else {
                try data.write(to: pendingURL, options: .atomic)
            }
            dirty = false
            lastSave = Date()
        } catch {
            NSLog("WiFiKullanim: save failed: \(error)")
        }
    }

    /// Before the first write of each day, copies `file` into
    /// Yedekler/<prefix><day>.json, keeping the last 7.
    private func backUpOncePerDay(_ file: URL, prefix: String) {
        let manager = FileManager.default
        let target = backupDirectory.appendingPathComponent("\(prefix)\(Self.dayKey(Date())).json")
        guard manager.fileExists(atPath: file.path), !manager.fileExists(atPath: target.path) else { return }
        try? manager.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        guard (try? manager.copyItem(at: file, to: target)) != nil else { return }
        let backups = ((try? manager.contentsOfDirectory(atPath: backupDirectory.path)) ?? [])
            .filter { $0.hasPrefix(prefix) && $0.hasSuffix(".json") }
            .sorted()
        for old in backups.dropLast(7) {
            try? manager.removeItem(at: backupDirectory.appendingPathComponent(old))
        }
    }
}

extension UsageModel: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.locationStatus = status
            self.refreshWiFi()
            self.revision &+= 1
        }
    }
}
