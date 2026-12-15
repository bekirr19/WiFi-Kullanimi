import AppKit
import Charts
import SwiftUI

/// State of the statistics window. Data is computed in `reload()` rather than
/// in the view body, so hovering the charts only redraws them.
@MainActor
final class StatsModel: ObservableObject {
    enum Preset: String, CaseIterable, Identifiable {
        case today, yesterday, last7, last30, thisMonth, lastMonth, all, custom
        var id: String { rawValue }
        var title: String {
            switch self {
            case .today: "Bugün"
            case .yesterday: "Dün"
            case .last7: "Son 7 gün"
            case .last30: "Son 30 gün"
            case .thisMonth: "Bu ay"
            case .lastMonth: "Geçen ay"
            case .all: "Tüm kayıtlar"
            case .custom: "Özel aralık"
            }
        }
    }

    struct Data {
        var days: [UsageModel.DayUsage] = []
        var summary = Summary()
        var hourly: [Usage]?
        var networks: [UsageModel.NetworkUsage] = []
        var networkNames: [String] = []
        var firstDay: Date?
    }

    /// Picker tag for "all networks"; real network keys may be "" (unnamed).
    static let allNetworks = "\u{1}all"

    @Published var preset: Preset = .last7 {
        didSet { if preset != .custom { applyPreset() } }
    }
    @Published var start: Date { didSet { rangeEdited() } }
    @Published var end: Date { didSet { rangeEdited() } }
    @Published var network = StatsModel.allNetworks { didSet { reload() } }
    @Published var selectedApp: String?
    @Published var hoveredDay: Date?
    @Published var showAllApps = false
    @Published private(set) var data = Data()

    let usage: UsageModel
    private var settingRange = false
    private var timer: Timer?

    /// How the arrows move the range: by its length in days, or by monthly period.
    private enum Step {
        case days(Int)
        case cycle
    }
    private var step = Step.days(7)

    init(usage: UsageModel) {
        self.usage = usage
        let today = Calendar.current.startOfDay(for: Date())
        start = Calendar.current.date(byAdding: .day, value: -6, to: today)!
        end = today
    }

    /// The window came on screen (opened, or no longer minimized, hidden or
    /// covered): bring the figures up to date and keep them so every minute.
    func windowDidShow() {
        usage.keepsArchive = true
        // Presets follow the calendar: "Son 7 gün" opened tomorrow moves along.
        if preset != .custom { applyPreset() } else { reload() }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    /// The window was closed or can't be seen: no updates, no archive.
    func windowDidHide() {
        timer?.invalidate()
        timer = nil
        usage.keepsArchive = false
    }

    private func applyPreset() {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let range: (Date, Date)
        switch preset {
        case .today:
            range = (today, today)
            step = .days(1)
        case .yesterday:
            let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
            range = (yesterday, yesterday)
            step = .days(1)
        case .last7:
            range = (calendar.date(byAdding: .day, value: -6, to: today)!, today)
            step = .days(7)
        case .last30:
            range = (calendar.date(byAdding: .day, value: -29, to: today)!, today)
            step = .days(30)
        case .thisMonth:
            range = (usage.cycleStart(containing: today), today)
            step = .cycle
        case .lastMonth:
            range = usage.previousCycle(before: today)
            step = .cycle
        case .all:
            range = (usage.firstRecordedDay ?? today, today)
            step = .days(Self.dayCount(range.0, range.1))
        case .custom:
            return
        }
        setRange(range)
    }

    /// Sets the dates without treating it as a manual edit.
    private func setRange(_ range: (Date, Date)) {
        settingRange = true
        start = range.0
        end = range.1
        settingRange = false
        reload()
    }

    private func rangeEdited() {
        guard !settingRange else { return }
        step = .days(Self.dayCount(start, end))
        if preset != .custom { preset = .custom }
        reload()
    }

    private static func dayCount(_ a: Date, _ b: Date) -> Int {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: min(a, b)),
                                           to: calendar.startOfDay(for: max(a, b))).day ?? 0
        return days + 1
    }

    // MARK: Moving through time

    private var firstShown: Date { Calendar.current.startOfDay(for: min(start, end)) }
    private var lastShown: Date { Calendar.current.startOfDay(for: max(start, end)) }

    var canStepBack: Bool {
        data.firstDay.map { firstShown > $0 } ?? false
    }

    var canStepForward: Bool {
        lastShown < Calendar.current.startOfDay(for: Date())
    }

    /// Moves the range one step back (-1) or forward (+1), never into the future.
    func stepRange(_ direction: Int) {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        var range: (Date, Date)
        switch step {
        case .days(let count):
            range = (calendar.date(byAdding: .day, value: count * direction, to: firstShown)!,
                     calendar.date(byAdding: .day, value: count * direction, to: lastShown)!)
        case .cycle where direction < 0:
            range = usage.previousCycle(before: firstShown)
        case .cycle:
            let next = calendar.date(byAdding: .month, value: 1, to: usage.cycleStart(containing: firstShown))!
            let afterNext = calendar.date(byAdding: .month, value: 1, to: next)!
            range = (next, calendar.date(byAdding: .day, value: -1, to: afterNext)!)
        }
        guard range.0 <= today else { return }
        range.1 = min(range.1, today)
        settingRange = true
        preset = .custom
        settingRange = false
        setRange(range)
    }

    func reload() {
        let calendar = Calendar.current
        let first = calendar.startOfDay(for: min(start, end))
        let last = calendar.startOfDay(for: max(start, end))
        let keys = UsageModel.dayKey(first)...UsageModel.dayKey(last)
        let network = network == Self.allNetworks ? nil : network
        data = Data(days: usage.dailyUsage(from: first, to: last, network: network),
                    summary: usage.summary(days: keys, network: network),
                    hourly: usage.hourlyUsage(days: keys, network: network),
                    networks: usage.networkUsage(days: keys),
                    networkNames: usage.recordedNetworks,
                    firstDay: usage.firstRecordedDay)
    }

    // MARK: Derived figures

    /// Days of the range that could have data: not before recording began, not in the future.
    var countedDays: Int {
        let today = Calendar.current.startOfDay(for: Date())
        return data.days.filter { day in
            day.date <= today && (data.firstDay.map { day.date >= $0 } ?? false)
        }.count
    }

    var busiestDay: UsageModel.DayUsage? {
        data.days.max { $0.usage.total < $1.usage.total }.flatMap { $0.usage.total > 0 ? $0 : nil }
    }

    var busiestHour: (hour: Int, usage: Usage)? {
        guard let hourly = data.hourly,
              let hour = hourly.indices.max(by: { hourly[$0].total < hourly[$1].total }),
              hourly[hour].total > 0 else { return nil }
        return (hour, hourly[hour])
    }
}

struct StatsView: View {
    @ObservedObject var stats: StatsModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                controls
                cards
                dailyChart
                HStack(alignment: .top, spacing: 16) {
                    appsCard
                        .frame(maxWidth: .infinity)
                    VStack(spacing: 16) {
                        selectedAppCard
                        hourlyCard
                        networksCard
                    }
                    .frame(width: 330)
                }
            }
            .padding(20)
        }
        .frame(minWidth: 860, minHeight: 640)
        .environment(\.locale, Locale(identifier: "tr_TR"))
    }

    // MARK: Controls

    private var controls: some View {
        HStack(spacing: 10) {
            Picker("Dönem", selection: $stats.preset) {
                ForEach(StatsModel.Preset.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .frame(width: 150)
            DatePicker("Başlangıç", selection: $stats.start, in: ...stats.end, displayedComponents: .date)
                .labelsHidden()
                .datePickerStyle(.compact)
            Text("–").foregroundStyle(.secondary)
            DatePicker("Bitiş", selection: $stats.end, in: stats.start...Date(), displayedComponents: .date)
                .labelsHidden()
                .datePickerStyle(.compact)
            Spacer()
            Picker("Ağ", selection: $stats.network) {
                Text("Tüm ağlar").tag(StatsModel.allNetworks)
                Divider()
                ForEach(stats.data.networkNames, id: \.self) { name in
                    Text(UsageModel.displayName(name)).tag(name)
                }
            }
            .frame(width: 200)
        }
    }

    // MARK: Summary cards

    private var cards: some View {
        let total = stats.data.summary.total
        let counted = stats.countedDays
        return HStack(spacing: 12) {
            StatCard(title: "Toplam", value: Fmt.size(total.total),
                     detail: "↓ \(Fmt.size(total.rx))   ↑ \(Fmt.size(total.tx))")
            StatCard(title: "Günlük ortalama",
                     value: counted > 0 ? Fmt.size(total.total / UInt64(counted)) : "–",
                     detail: counted > 0 ? "\(counted) günün ortalaması" : "Bu aralıkta kayıt yok")
            StatCard(title: "En yoğun gün",
                     value: stats.busiestDay.map { Fmt.size($0.usage.total) } ?? "–",
                     detail: stats.busiestDay.map { Fmt.date("d MMMM, EEEE", $0.date) } ?? "Veri yok")
            StatCard(title: "Kayıt başlangıcı",
                     value: stats.data.firstDay.map { Fmt.date("d MMM yyyy", $0) } ?? "–",
                     detail: "Aralık: " + Fmt.range(min(stats.start, stats.end), max(stats.start, stats.end)))
        }
    }

    // MARK: Daily chart

    private struct DayPoint: Identifiable {
        let date: Date
        let direction: String
        let bytes: Double
        var id: String { "\(date.timeIntervalSince1970)\(direction)" }
    }

    private var dailyChart: some View {
        let days = stats.data.days
        let points = days.flatMap { day in
            [DayPoint(date: day.date, direction: "İndirme", bytes: Double(day.usage.rx)),
             DayPoint(date: day.date, direction: "Yükleme", bytes: Double(day.usage.tx))]
        }
        let hovered = stats.hoveredDay.flatMap { date in days.first { $0.date == date } }
        return Card(title: "Günlük kullanım") {
            HStack(spacing: 10) {
                RangeStepper(stats: stats)
                Spacer(minLength: 12)
                Text(hovered.map { "\(Fmt.date("d MMMM, EEEE", $0.date)): \(Fmt.size($0.usage.total))  ·  ↓ \(Fmt.size($0.usage.rx))  ↑ \(Fmt.size($0.usage.tx))" }
                     ?? "Ayrıntı için bir günün üzerine gelin")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } content: {
            Chart(points) { point in
                BarMark(x: .value("Gün", point.date, unit: .day), y: .value("Bayt", point.bytes))
                    .foregroundStyle(by: .value("Yön", point.direction))
                    .opacity(stats.hoveredDay == nil || stats.hoveredDay == point.date ? 1 : 0.4)
            }
            .chartForegroundStyleScale(["İndirme": Color.blue, "Yükleme": Color.orange])
            .chartYAxis {
                AxisMarks { value in
                    AxisGridLine()
                    AxisValueLabel { Text(Fmt.size(UInt64(max(value.as(Double.self) ?? 0, 0)))) }
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: min(max(days.count, 1), 10))) { value in
                    AxisGridLine()
                    // Charts ignores the environment locale for dates; format in Turkish here.
                    AxisValueLabel { value.as(Date.self).map { Text(Fmt.date("d MMM", $0)) } }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle()
                        .fill(.clear)
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                guard let plot = proxy.plotFrame else { return }
                                let x = location.x - geometry[plot].origin.x
                                if let date: Date = proxy.value(atX: x) {
                                    let day = Calendar.current.startOfDay(for: date)
                                    if stats.hoveredDay != day { stats.hoveredDay = day }
                                }
                            case .ended:
                                stats.hoveredDay = nil
                            }
                        }
                }
            }
            .frame(height: 220)
        }
    }

    // MARK: Apps

    private var appsCard: some View {
        let rows = stats.data.summary.rows
        let shown = stats.showAllApps ? rows : Array(rows.prefix(12))
        let largest = max(rows.first?.usage.total ?? 1, 1)
        return Card(title: "Uygulamalar") {
            Text("Sunucu dökümü için bir uygulama seçin")
                .font(.caption)
                .foregroundStyle(.secondary)
        } content: {
            if rows.isEmpty {
                Text("Bu aralıkta uygulama verisi yok.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            }
            VStack(spacing: 4) {
                ForEach(shown) { row in
                    Button {
                        stats.selectedApp = stats.selectedApp == row.id ? nil : row.id
                    } label: {
                        StatsAppRow(row: row, total: stats.data.summary.total,
                                    fraction: Double(row.usage.total) / Double(largest),
                                    selected: stats.selectedApp == row.id)
                    }
                    .buttonStyle(.plain)
                }
            }
            if rows.count > 12 {
                Button(stats.showAllApps ? "Daha az göster" : "Tüm uygulamalar (\(rows.count))") {
                    stats.showAllApps.toggle()
                }
                .buttonStyle(.link)
                .padding(.top, 4)
            }
        }
    }

    private var selectedAppCard: some View {
        let row = stats.data.summary.rows.first { $0.id == stats.selectedApp }
        return Card(title: row.map { "\($0.name) · sunuculara göre" } ?? "Sunuculara göre") {
            EmptyView()
        } content: {
            if let row {
                RowDetailView(row: row)
            } else {
                Text("Soldan bir uygulama seçin; trafiğinin hangi şirketlerin sunucularına (YouTube, Google, Instagram…) gittiği burada görünür.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Hours

    private struct HourPoint: Identifiable {
        let hour: Int
        let bytes: Double
        var id: Int { hour }
    }

    private var hourlyCard: some View {
        let busiest = stats.busiestHour
        return Card(title: "Saatlere göre") {
            Text(busiest.map { "En yoğun: \(String(format: "%02d:00–%02d:00", $0.hour, ($0.hour + 1) % 24)) · \(Fmt.size($0.usage.total))" } ?? "")
                .font(.caption)
                .foregroundStyle(.secondary)
        } content: {
            if let hourly = stats.data.hourly {
                Chart(hourly.indices.map { HourPoint(hour: $0, bytes: Double(hourly[$0].total)) }) { point in
                    BarMark(x: .value("Saat", point.hour), y: .value("Bayt", point.bytes))
                        .foregroundStyle(point.hour == busiest?.hour ? Color.orange : Color.accentColor)
                }
                .chartXScale(domain: -0.5...23.5)
                .chartXAxis {
                    AxisMarks(values: [0, 3, 6, 9, 12, 15, 18, 21]) { value in
                        AxisValueLabel { Text(String(format: "%02d", value.as(Int.self) ?? 0)) }
                    }
                }
                .chartYAxis {
                    AxisMarks(values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine()
                        AxisValueLabel { Text(Fmt.size(UInt64(max(value.as(Double.self) ?? 0, 0)))) }
                    }
                }
                .frame(height: 130)
            } else {
                Text("Saatlik veriler bu sürümle birlikte kaydedilmeye başladı; bu aralık için henüz yok.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Networks

    private var networksCard: some View {
        let networks = stats.data.networks
        let largest = max(networks.first?.usage.total ?? 1, 1)
        return Card(title: "Ağlara göre") {
            Text(networks.count > 1 ? "Süzmek için bir ağa tıklayın" : "")
                .font(.caption)
                .foregroundStyle(.secondary)
        } content: {
            if networks.isEmpty {
                Text("Bu aralıkta veri yok.").foregroundStyle(.secondary)
            }
            ForEach(networks) { network in
                Button {
                    stats.network = stats.network == network.name ? StatsModel.allNetworks : network.name
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Image(systemName: stats.network == network.name ? "checkmark.circle.fill" : "wifi")
                                .foregroundStyle(stats.network == network.name ? Color.accentColor : .secondary)
                            Text(UsageModel.displayName(network.name)).lineLimit(1)
                            Spacer()
                            Text(Fmt.size(network.usage.total)).monospacedDigit()
                        }
                        .font(.callout)
                        UsageBar(fraction: Double(network.usage.total) / Double(largest))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: Building blocks

/// ‹ range › : steps the shown range by the selected period (⌘← / ⌘→).
private struct RangeStepper: View {
    @ObservedObject var stats: StatsModel

    var body: some View {
        HStack(spacing: 6) {
            Button { stats.stepRange(-1) } label: {
                Image(systemName: "chevron.left").frame(width: 14)
            }
            .keyboardShortcut(.leftArrow, modifiers: .command)
            .disabled(!stats.canStepBack)
            .help("Önceki dönem (⌘←)")
            Text(Fmt.range(min(stats.start, stats.end), max(stats.start, stats.end)))
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .frame(minWidth: 190)
            Button { stats.stepRange(1) } label: {
                Image(systemName: "chevron.right").frame(width: 14)
            }
            .keyboardShortcut(.rightArrow, modifiers: .command)
            .disabled(!stats.canStepForward)
            .help("Sonraki dönem (⌘→)")
        }
        .controlSize(.small)
    }
}

private struct Card<Accessory: View, Content: View>: View {
    let title: String
    @ViewBuilder let accessory: () -> Accessory
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                Spacer(minLength: 8)
                accessory()
            }
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.045)))
    }
}

private struct StatCard: View {
    let title: String
    let value: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.045)))
    }
}

private struct StatsAppRow: View {
    let row: AppRow
    let total: Usage
    let fraction: Double
    let selected: Bool

    var body: some View {
        HStack(spacing: 10) {
            RowIconView(icon: RowIcon(row: row))
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(row.name).lineLimit(1)
                    if let detail = row.detail {
                        Text(detail)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Text("↓ \(Fmt.size(row.usage.rx))  ↑ \(Fmt.size(row.usage.tx))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Text(Fmt.size(row.usage.total))
                        .fontWeight(.medium)
                        .monospacedDigit()
                        .frame(minWidth: 70, alignment: .trailing)
                }
                .font(.callout)
                UsageBar(fraction: fraction)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.accentColor.opacity(0.14) : .clear))
    }
}
