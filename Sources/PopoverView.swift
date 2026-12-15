import SwiftUI
import AppKit

enum Fmt {
    /// Decimal units (1 MB = 1000 KB), as ISPs count. Formatted by hand because
    /// ByteCountFormatter spells small values in English ("544 bytes").
    static func size(_ bytes: UInt64) -> String {
        format(Double(bytes))
    }

    static func temperature(_ celsius: Double) -> String {
        "\(Int(celsius.rounded()))°C"
    }

    /// Short form for the menu bar; a dash until the first reading arrives.
    static func compactTemperature(_ celsius: Double?) -> String {
        celsius.map { "\(Int($0.rounded()))°" } ?? "–°"
    }

    static func speed(_ bytesPerSecond: Double) -> String {
        format(bytesPerSecond) + "/s"
    }

    /// Menu bar form without "/s" to save width (the arrows already imply a rate).
    static func compactSpeed(_ bytesPerSecond: Double) -> String {
        format(bytesPerSecond)
    }

    private static var dateFormatters: [String: DateFormatter] = [:]

    /// Turkish date text: date("d MMMM yyyy", …) -> "22 Ekim 2026".
    static func date(_ format: String, _ date: Date) -> String {
        let formatter = dateFormatters[format] ?? {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "tr_TR")
            formatter.dateFormat = format
            dateFormatters[format] = formatter
            return formatter
        }()
        return formatter.string(from: date)
    }

    /// "22 Ekim 2026", "1 – 22 Ekim 2026", "28 Eylül – 22 Ekim 2026" or
    /// "28 Aralık 2025 – 3 Ocak 2026".
    static func range(_ start: Date, _ end: Date) -> String {
        let calendar = Calendar.current
        let last = date("d MMMM yyyy", end)
        if calendar.isDate(start, inSameDayAs: end) { return last }
        if calendar.isDate(start, equalTo: end, toGranularity: .month) { return date("d", start) + " – " + last }
        if calendar.isDate(start, equalTo: end, toGranularity: .year) { return date("d MMMM", start) + " – " + last }
        return date("d MMMM yyyy", start) + " – " + last
    }

    private static func format(_ bytes: Double) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = max(bytes, 0)
        var unit = 0
        while value >= 1000, unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        let number = (unit == 0 || value >= 100) ? String(format: "%.0f", value) : String(format: "%.1f", value)
        let separator = Locale.current.decimalSeparator ?? "."
        return number.replacingOccurrences(of: ".", with: separator) + " " + units[unit]
    }
}

@MainActor
enum IconCache {
    private static var icons: [String: NSImage] = [:]

    static func icon(for path: String) -> NSImage {
        if let icon = icons[path] { return icon }
        let icon = NSWorkspace.shared.icon(forFile: ownerAppWithIcon(of: path) ?? path)
        icon.size = NSSize(width: 32, height: 32)
        icons[path] = icon
        return icon
    }

    /// A bundle without an icon kept in an app's Application Support folder
    /// (Claude Code lives in ~/Library/Application Support/Claude/) is shown
    /// with that app's icon.
    private static func ownerAppWithIcon(of path: String) -> String? {
        guard path.hasSuffix(".app"),
              let info = Bundle(path: path)?.infoDictionary,
              info["CFBundleIconFile"] == nil, info["CFBundleIconName"] == nil else { return nil }
        return AppResolver.ownerApp(ofBundle: path)
    }
}

struct PopoverView: View {
    @ObservedObject var model: UsageModel
    /// Open the AppKit menus (see NetworkMenu and SettingsMenu).
    let showNetworks: () -> Void
    let showSettings: () -> Void
    let showStats: () -> Void

    var body: some View {
        let summary = model.summary()
        VStack(alignment: .leading, spacing: 12) {
            HeaderView(model: model, showNetworks: showNetworks)
            Picker("Dönem", selection: $model.period) {
                ForEach(Period.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            TotalCard(model: model, summary: summary)
            if !model.temperatures.isEmpty {
                TemperatureRow(temperatures: model.temperatures)
            }
            AppListView(model: model, summary: summary)
            Divider()
            FooterView(model: model, showSettings: showSettings, showStats: showStats)
        }
        .padding(14)
        .frame(width: 360)
    }
}

private struct HeaderView: View {
    @ObservedObject var model: UsageModel
    let showNetworks: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: model.wifiOn ? "wifi" : "wifi.slash")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(Circle().fill(model.wifiOn ? Color.accentColor : Color.gray))
            VStack(alignment: .leading, spacing: 2) {
                Button(action: showNetworks) {
                    HStack(spacing: 4) {
                        Text(model.shownNetworkTitle)
                            .font(.headline)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Gösterilecek ağı seç")
                HStack(spacing: 12) {
                    if model.networkSelection != .current {
                        Text("Bağlı: " + model.networkTitle)
                            .lineLimit(1)
                    }
                    Text("↓ " + Fmt.speed(model.downSpeed))
                    Text("↑ " + Fmt.speed(model.upSpeed))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if model.needsLocationPermission && model.ssid == nil {
                Button("Ağ adını göster") { model.requestLocation() }
                    .controlSize(.small)
                    .help("macOS, Wi-Fi ağ adını yalnızca Konum Servisleri izni olan uygulamalara gösterir.")
            }
        }
    }
}

private struct TemperatureRow: View {
    let temperatures: Temperatures

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "thermometer.medium")
                .foregroundStyle(.secondary)
            item("CPU", temperatures.cpu)
                .help(temperatures.cpuHottest.map { "En sıcak nokta: " + Fmt.temperature($0) } ?? "")
            item("GPU", temperatures.gpu)
            item("SSD", temperatures.ssd)
            item("Pil", temperatures.battery)
            Spacer(minLength: 0)
        }
        .font(.caption)
    }

    @ViewBuilder
    private func item(_ title: String, _ value: Double?) -> some View {
        if let value {
            HStack(spacing: 4) {
                Text(title)
                    .foregroundStyle(.secondary)
                Text(Fmt.temperature(value))
                    .monospacedDigit()
                    .foregroundStyle(value >= 100 ? Color.red : value >= 85 ? Color.orange : Color.primary)
            }
        }
    }
}

private struct TotalCard: View {
    @ObservedObject var model: UsageModel
    let summary: Summary

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(model.period.caption)
                Spacer(minLength: 8)
                Text(model.periodRangeText)
                    .lineLimit(1)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Text(Fmt.size(summary.total.total))
                .font(.system(size: 30, weight: .semibold, design: .rounded))
                .monospacedDigit()
            if let note = model.recordingStartNote {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            HStack(spacing: 16) {
                stat("arrow.down.circle.fill", .blue, "İndirme", summary.total.rx)
                stat("arrow.up.circle.fill", .orange, "Yükleme", summary.total.tx)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
    }

    private func stat(_ symbol: String, _ color: Color, _ title: String, _ value: UInt64) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).foregroundStyle(color)
            Text(title).foregroundStyle(.secondary)
            Text(Fmt.size(value)).monospacedDigit()
        }
        .font(.callout)
    }
}

private struct AppListView: View {
    @ObservedObject var model: UsageModel
    let summary: Summary

    private var expanded: Set<String> { model.expandedApps }

    private static let rowHeight: CGFloat = 44
    private static let rowSpacing: CGFloat = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Text("Uygulamalara göre")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("· ayrıntı için tıklayın")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            if summary.rows.isEmpty {
                Text("Henüz veri yok. İnternet kullandıkça uygulamalar burada listelenecek.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                ScrollView {
                    VStack(spacing: Self.rowSpacing) {
                        ForEach(summary.rows) { row in
                            VStack(spacing: DestinationListView.topPadding) {
                                AppRowView(name: row.name, detail: row.detail, icon: RowIcon(row: row),
                                           usage: row.usage, fraction: fraction(row.usage),
                                           isExpanded: expanded.contains(row.id))
                                    .contentShape(Rectangle())
                                    .onTapGesture { toggle(row.id) }
                                if expanded.contains(row.id) {
                                    RowDetailView(row: row)
                                        .padding(.leading, 36)
                                }
                            }
                        }
                        if summary.other.total > 0 {
                            AppRowView(name: "Ek yük", detail: "protokol başlıkları, sistem",
                                       icon: .symbol("ellipsis.circle"),
                                       usage: summary.other, fraction: fraction(summary.other), isExpanded: nil)
                        }
                    }
                    .padding(.trailing, 4)
                }
                .frame(height: listHeight)
            }
        }
    }

    private func toggle(_ id: String) {
        if model.expandedApps.remove(id) == nil { model.expandedApps.insert(id) }
    }

    private var listHeight: CGFloat {
        var heights = summary.rows.map { row in
            Self.rowHeight + (expanded.contains(row.id)
                ? DestinationListView.topPadding + RowDetailView.height(for: row) : 0)
        }
        if summary.other.total > 0 { heights.append(Self.rowHeight) }
        let content = heights.reduce(0, +) + CGFloat(max(heights.count - 1, 0)) * Self.rowSpacing
        return min(content, 360)
    }

    private var largest: UInt64 {
        max(summary.rows.first?.usage.total ?? 0, summary.other.total, 1)
    }

    private func fraction(_ usage: Usage) -> Double {
        Double(usage.total) / Double(largest)
    }
}

/// Where an app's traffic went, by server owner.
/// What's inside an expanded app row: its parts when several programs are
/// merged into it, then where its traffic went.
struct RowDetailView: View {
    let row: AppRow

    private static let headerHeight: CGFloat = 14
    private static let spacing: CGFloat = 6

    static func height(for row: AppRow) -> CGFloat {
        let servers = DestinationListView.height(for: row.destinations)
        guard !row.parts.isEmpty else { return servers }
        return 2 * headerHeight + DestinationListView.height(for: row.parts) + servers + 3 * spacing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Self.spacing) {
            if !row.parts.isEmpty {
                header(row.id == UsageModel.smallAppsID ? "Uygulamalar" : "Bölümler")
                DestinationListView(destinations: row.parts, total: row.usage, isParts: true)
                header("Sunucular")
            }
            DestinationListView(destinations: row.destinations, total: row.usage)
        }
    }

    private func header(_ title: String) -> some View {
        Text(title.uppercased(with: Locale(identifier: "tr_TR")))
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.tertiary)
            .frame(height: Self.headerHeight)
    }
}

struct DestinationListView: View {
    let destinations: [AppRow.Destination]
    let total: Usage
    /// Lists the programs merged into a row rather than servers.
    var isParts = false

    static let topPadding: CGFloat = 6
    private static let lineHeight: CGFloat = 18
    private static let lineSpacing: CGFloat = 4

    static func height(for destinations: [AppRow.Destination]) -> CGFloat {
        let lines = CGFloat(max(destinations.count, 1))
        return lines * lineHeight + (lines - 1) * lineSpacing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Self.lineSpacing) {
            if destinations.isEmpty {
                Text("Bu uygulama için henüz sunucu dökümü yok.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(height: Self.lineHeight)
            }
            ForEach(destinations) { destination in
                HStack(spacing: 6) {
                    Circle()
                        .fill(destination.name == UsageModel.unattributed || destination.name.hasPrefix(UsageModel.smallServersPrefix)
                              ? Color.secondary.opacity(0.4) : Color.accentColor)
                        .frame(width: 5, height: 5)
                    Text(destination.name)
                        .font(.caption)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Text(percent(destination.usage))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                    Text(Fmt.size(destination.usage.total))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 58, alignment: .trailing)
                }
                .frame(height: Self.lineHeight)
                .help(help(for: destination))
            }
        }
    }

    private func percent(_ usage: Usage) -> String {
        guard total.total > 0 else { return "" }
        let percent = Int((Double(usage.total) / Double(total.total) * 100).rounded())
        return percent == 0 && usage.total > 0 ? "<%1" : "%" + String(percent)
    }

    private func help(for destination: AppRow.Destination) -> String {
        let amounts = "↓ \(Fmt.size(destination.usage.rx))   ↑ \(Fmt.size(destination.usage.tx))"
        if isParts { return amounts }
        if destination.name.hasPrefix(UsageModel.smallServersPrefix) {
            return amounts + "\n50 MB'ın altında kalan sunucular birlikte."
        }
        if destination.name == UsageModel.unattributed {
            return amounts + "\nSunucusu belirlenemeyen kısım: bu döküm eklenmeden önceki veri veya çok kısa bağlantılar."
        }
        return amounts + "\nSunucuların kime ait olduğuna göre; aynı şirketin hizmetleri birlikte sayılır."
    }
}

private struct AppRowView: View {
    let name: String
    let detail: String?
    let icon: RowIcon
    let usage: Usage
    let fraction: Double
    /// nil when the row has no breakdown to show.
    let isExpanded: Bool?

    var body: some View {
        HStack(spacing: 10) {
            RowIconView(icon: icon)
                .frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(name)
                        .font(.callout)
                        .lineLimit(1)
                    if let detail {
                        Text(detail)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    if let isExpanded {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    }
                    Spacer(minLength: 6)
                    Text(Fmt.size(usage.total))
                        .font(.callout.weight(.medium))
                        .monospacedDigit()
                }
                UsageBar(fraction: fraction)
                Text("↓ \(Fmt.size(usage.rx))    ↑ \(Fmt.size(usage.tx))")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .frame(height: 44)
    }
}

/// An app's icon, or a symbol for tools and system services.
enum RowIcon {
    case file(String)
    case symbol(String)

    init(row: AppRow) {
        if row.id == UsageModel.smallAppsID {
            self = .symbol("square.grid.2x2")
            return
        }
        guard let path = row.path else {
            self = .symbol("questionmark.app.dashed")
            return
        }
        if row.isApp {
            self = .file(path)
        } else if path.hasPrefix("/System/") || path.hasPrefix("/usr/libexec/") || path.hasPrefix("/usr/sbin/")
                    || path.hasPrefix("/Library/Apple/") {
            self = .symbol("gearshape.2.fill")
        } else {
            self = .symbol("terminal.fill")
        }
    }
}

struct RowIconView: View {
    let icon: RowIcon

    var body: some View {
        switch icon {
        case .file(let path):
            Image(nsImage: IconCache.icon(for: path))
                .resizable()
                .aspectRatio(contentMode: .fit)
        case .symbol(let name):
            Image(systemName: name)
                .font(.system(size: 17))
                .foregroundStyle(.secondary)
        }
    }
}

struct UsageBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: max(3, geometry.size.width * fraction))
            }
        }
        .frame(height: 4)
    }
}

private struct FooterView: View {
    @ObservedObject var model: UsageModel
    let showSettings: () -> Void
    let showStats: () -> Void

    var body: some View {
        HStack {
            Button(action: showStats) {
                Label("İstatistikler", systemImage: "chart.bar.xaxis")
            }
            .buttonStyle(.borderless)
            .help("Ayrıntılı istatistikler: tarih seçimi, günlük ve saatlik grafikler")

            Button(action: showSettings) {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.borderless)
            .help("Ayarlar")

            Spacer()
            Text("Yalnızca Wi-Fi (\(model.interfaceName))")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Spacer()

            Button("Çık") { NSApp.terminate(nil) }
                .controlSize(.small)
        }
    }
}
