// Components.swift: the app's building blocks (panels, quota tiles, ring gauges,
// share rows, heat grids) and number/date formatting. Pages compose these only.
//
// Shape rule: panels 14pt, tiles and grid cells 8 to 10pt, controls native.
// Colour rule: provider colour identifies the service; severity (orange/red)
// is only ever applied to numbers and status text, never to whole surfaces.

import SwiftUI

extension Color {
    static let hairline = Color(light: Color.black.opacity(0.08), dark: Color.white.opacity(0.08))
    static let tileBG = Color(light: Color.black.opacity(0.035), dark: Color.white.opacity(0.045))
}

// MARK: - Formatting

/// ISO code of the Gemini billing currency, set from the cache on every load.
var moneyCurrency = "VND"

/// An amount in the Gemini billing currency: "₫412.000" for VND, the system currency style otherwise.
func money(_ v: Double) -> String {
    let f = NumberFormatter()
    if moneyCurrency == "VND" {
        f.numberStyle = .decimal
        f.groupingSeparator = "."
        f.groupingSize = 3
        f.maximumFractionDigits = 0
        return "₫" + (f.string(from: NSNumber(value: v.rounded())) ?? "\(Int(v))")
    }
    // Other currencies in the international style ("$84.20", "€12.50"), matching the
    // USD amounts Anthropic shows, whatever the system region is.
    f.locale = Locale(identifier: "en_US")
    f.numberStyle = .currency
    f.currencyCode = moneyCurrency
    f.maximumFractionDigits = v >= 1000 ? 0 : 2
    return f.string(from: NSNumber(value: v)) ?? String(format: "%.2f", v)
}

func usd(_ v: Double) -> String { "$" + String(format: "%.2f", v) }

func tokens(_ v: Int) -> String {
    if v >= 1_000_000 { return String(format: "%.1fM", Double(v) / 1e6) }
    if v >= 1_000 { return String(format: "%.0fk", Double(v) / 1e3) }
    return "\(v)"
}

/// yyyy-mm-dd of `d` in local time (the fetch script's day keys).
func localDay(_ d: Date) -> String {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = .current; return f.string(from: d)
}

/// "2026-09-16" -> "16/9"
func dayLabel(_ ymd: String?) -> String {
    let p = (ymd ?? "").split(separator: "-"); guard p.count == 3, let d = Int(p[2]), let m = Int(p[1]) else { return "?" }
    return "\(d)/\(m)"
}

func durationLabel(_ s: Int) -> String {
    s >= 3600 ? String(format: "%.1fh", Double(s) / 3600) : s >= 60 ? "\(s / 60)m" : "\(s)s"
}

func shortModel(_ m: String) -> String {
    if m.hasPrefix("gpt-") { return String(m.dropFirst(4)) }
    // "gemini-3.8-flash-lite-tts" -> "3.8-lite-tts": every Gemini row is a flash model,
    // and the full name does not fit the chart's label column (it stays in the tooltip).
    if m.hasPrefix("gemini-") { return String(m.dropFirst(7)).replacingOccurrences(of: "flash-", with: "") }
    return m
}

/// "14:00 hôm nay", "07:00 T5 29/10": when a window refills, in plain local time.
func resetClock(_ d: Date, now: Date) -> String {
    var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
    let f = DateFormatter(); f.timeZone = .current
    if cal.isDate(d, inSameDayAs: now) { f.dateFormat = "HH:mm"; return f.string(from: d) + " " + String(localized: "hôm nay") }
    let wd = cal.component(.weekday, from: d)
    f.dateFormat = "HH:mm d/M"
    return f.string(from: d).replacingOccurrences(of: " ", with: " " + (wd == 1 ? "CN" : "T\(wd)") + " ")
}

// MARK: - Pace reading

/// How a quota is tracking against an even spread across its window.
struct QuotaRead {
    var expected: Int? = nil      // % an even pace would have used by now
    var delta: Int? = nil         // used minus expected (positive = burning faster)
    var safeRate: String? = nil   // the rate that lands exactly on 100% at the reset
}

func quotaRead(_ b: BarItem, now: Date) -> QuotaRead {
    guard b.reported, b.window > 0, let reset = b.resetDate, reset > now,
          let frac = paceFraction(reset: reset, window: b.window, now: now) else { return QuotaRead() }
    let expected = Int((frac * 100).rounded())
    let hours = reset.timeIntervalSince(now) / 3600
    let left = Double(max(0, 100 - b.value))
    var safe: String? = nil
    if hours > 0, b.value < 100 {
        // Per day only while at least a day is left; otherwise per hour.
        safe = hours >= 24
            ? String(localized: "\(String(format: "%.0f", left / (hours / 24)))%/ngày")
            : String(localized: "\(String(format: left / hours >= 10 ? "%.0f" : "%.1f", left / hours))%/giờ")
    }
    return QuotaRead(expected: expected, delta: b.value - expected, safeRate: safe)
}

// MARK: - Panel

/// The one container: titled card with a quiet trailing note.
struct Panel<Content: View, Accessory: View>: View {
    var title: LocalizedStringKey? = nil
    var icon: String? = nil
    var note: String? = nil
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if title != nil || note != nil {
                HStack(spacing: 6) {
                    if let icon { Image(systemName: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary) }
                    if let title { Text(title).font(.system(size: 13, weight: .semibold)) }
                    Spacer(minLength: 8)
                    if let note { Text(note).font(.system(size: 12.5)).foregroundStyle(.tertiary).lineLimit(1) }
                    accessory()
                }
            }
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.cardBG))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.hairline, lineWidth: 1))
    }
}

extension Panel where Accessory == EmptyView {
    init(title: LocalizedStringKey? = nil, icon: String? = nil, note: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title; self.icon = icon; self.note = note
        self.accessory = { EmptyView() }; self.content = content
    }
}

/// Section heading between groups of panels on a page.
struct SectionHeading<Accessory: View>: View {
    let title: LocalizedStringKey
    var detail: String? = nil
    @ViewBuilder var accessory: () -> Accessory

    init(_ title: LocalizedStringKey, detail: String? = nil, @ViewBuilder accessory: @escaping () -> Accessory) {
        self.title = title; self.detail = detail; self.accessory = accessory
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.system(size: 17, weight: .semibold))
            if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(.secondary) }
            Spacer()
            accessory()
        }
        .padding(.top, 6)
    }
}

extension SectionHeading where Accessory == EmptyView {
    init(_ title: LocalizedStringKey, detail: String? = nil) { self.title = title; self.detail = detail; self.accessory = { EmptyView() } }
}

// MARK: - Ring gauge

/// Circular quota meter: fill = % used, tick = where an even pace would be.
struct RingGauge: View {
    let value: Int                 // -1 = not reported
    let color: Color
    var gradient = false
    var pace: Double? = nil
    var size: CGFloat = 68
    var line: CGFloat = 7
    var showText = true

    var body: some View {
        let v = CGFloat(max(0, min(100, value))) / 100
        ZStack {
            Circle().stroke(Color.barTrack, lineWidth: line)
            if value > 0 {
                Circle()
                    .trim(from: 0, to: v)
                    .stroke(gradient ? AnyShapeStyle(AngularGradient(colors: [.geminiBlue, .geminiSky, .geminiBlue], center: .center))
                                     : AnyShapeStyle(color),
                            style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            if let pace, value >= 0 {
                Capsule()
                    .fill(Color.primary.opacity(0.8))
                    .frame(width: 2, height: line + 4)
                    .offset(y: -(size - line) / 2)
                    .rotationEffect(.degrees(360 * pace))
            }
            if showText {
                Text(value < 0 ? "–" : "\(value)%")
                    .font(.system(size: size * 0.24, weight: .semibold).monospacedDigit())
                    .foregroundStyle(usagePercentColor(value))
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .padding(line + 2)
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Quota tile

/// One quota: big % used, bar with the even-pace tick, countdown, and two plain
/// readings: whether usage runs ahead of an even pace, and the rate that still lasts.
/// A button that takes a tile's number and bar (sign in again when the number is stale).
struct TileAction {
    let title: String
    let busy: Bool
    let run: () -> Void
}

struct QuotaTile: View {
    let bar: BarItem
    let color: Color
    let now: Date
    var footer: [String]? = nil    // replaces the pace readings (API credit)
    var action: TileAction? = nil

    var body: some View {
        let read = quotaRead(bar, now: now)
        let pace = bar.reported ? paceFraction(reset: bar.resetDate, window: bar.window, now: now) : nil
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(bar.label).font(.system(size: 14.5, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 4)
                Text(cornerText).font(.system(size: 13.5).monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            }
            if let action {
                Button(action: action.run) {
                    Label(action.busy ? String(localized: "Đang chờ đăng nhập") : action.title,
                          systemImage: "person.crop.circle.badge.checkmark")
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent).tint(color).disabled(action.busy)
                .frame(height: 41)     // the 25pt number + bar it replaces
            } else {
                Text(bar.valueText ?? (bar.reported ? "\(bar.value)%" : "–"))
                    .font(.system(size: 25, weight: .semibold).monospacedDigit())
                    .foregroundStyle(bar.valueText == nil ? usagePercentColor(bar.value) : .primary)
                    .lineLimit(1).minimumScaleFactor(0.6)
                UsageBar(value: max(0, bar.value), color: bar.color ?? color, gradient: bar.gradient, height: 5, pace: pace)
                    .padding(.vertical, 2)
            }
            VStack(alignment: .leading, spacing: 2) { lines(read) }
                .font(.system(size: 12))
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.tileBG))
        .help(helpText(read))
    }

    private var cornerText: String {
        if let note = bar.note { return note }
        guard bar.reported, let r = bar.resetDate else { return "" }
        return r <= now ? String(localized: "đang reset") : shortCountdown(to: r, from: now)
    }

    @ViewBuilder private func lines(_ read: QuotaRead) -> some View {
        if let footer {
            ForEach(footer, id: \.self) { Text($0).foregroundStyle(.secondary) }
        } else if !bar.reported {
            Text("Dịch vụ chưa báo số này").foregroundStyle(.tertiary)
            Text(" ")
        } else if let r = bar.resetDate, r <= now {
            Text("Đã tới giờ reset").foregroundStyle(.secondary)
            Text("Số mới có ở lần làm mới tới").foregroundStyle(.tertiary)
        } else if let d = read.delta {
            HStack(spacing: 4) {
                Image(systemName: d > 5 ? "hare.fill" : d < -5 ? "tortoise.fill" : "equal.circle.fill")
                Text(d > 5 ? String(localized: "Nhanh hơn nhịp \(d) điểm")
                     : d < -5 ? String(localized: "Chậm hơn nhịp \(-d) điểm") : String(localized: "Đúng nhịp đều"))
            }
            .foregroundStyle(d > 5 ? Color.orange : Color.secondary)
            Text(read.safeRate.map { String(localized: "Còn dùng được \($0)") } ?? " ").foregroundStyle(.tertiary)
        } else {
            Text(" ")
            Text(" ")
        }
    }

    private func helpText(_ read: QuotaRead) -> String {
        guard bar.reported, let reset = bar.resetDate else { return bar.label }
        var t = String(localized: "\(bar.label): đã dùng \(bar.value)%, reset lúc \(resetClock(reset, now: now)).")
        if let e = read.expected { t += "\n" + String(localized: "Nếu dùng đều, lúc này mới tới \(e)%.") }
        if let s = read.safeRate { t += "\n" + String(localized: "Giữ dưới \(s) để không chạm trần trước giờ reset.") }
        return t
    }
}

/// One account of a service with several (Antigravity): the name and plan on top, then
/// each quota side by side the way a QuotaTile draws it (name and countdown, the % at
/// the same size, the bar, the pace).
struct AccountTile: View {
    let title: String
    let plan: String
    let note: String?          // instead of numbers: signed out, no data yet
    let bars: [BarItem]
    let names: [String]        // short quota names, by position ("5 giờ", "Tuần")
    let color: Color
    let now: Date
    var showsPace = true       // false: the compact form (several accounts in one column)
    var extras: [BarItem] = [] // side quotas, one small line under the main ones
    var flag: String? = nil    // a short red tag beside the plan ("Chạm giới hạn")
    var hint: String? = nil    // tooltip of the title (models of the account)

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                PlanBadge(tier: plan, color: color, fontSize: 8.5)
                if let flag {
                    Text(flag).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.red)
                        .padding(.horizontal, 5).padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.red.opacity(0.13)))
                }
                Spacer(minLength: 4)
                if let note { Text(note).font(.system(size: 12)).foregroundStyle(.orange).lineLimit(1) }
                // Side quotas ride on the title line: a line of their own per account made the
                // column so tall that the whole board was scaled down.
                else { ForEach(extras) { extra($0) } }
            }
            .help(hint ?? title)
            HStack(alignment: .top, spacing: 18) { quotas }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.tileBG))
    }

    @ViewBuilder private var quotas: some View {
            ForEach(names.indices, id: \.self) { i in
                let bar = note == nil && i < bars.count ? bars[i] : nil
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(names[i]).font(.system(size: 14.5, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                        // Compact form: the number sits on the label's line, which saves a
                        // line per account and keeps the whole board from being scaled down.
                        if !showsPace { number(bar, size: 21) }
                        Spacer(minLength: 2)
                        if let bar { Text(corner(bar)).font(.system(size: 13.5).monospacedDigit()).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    if showsPace { number(bar, size: 25) }
                    UsageBar(value: max(0, bar?.value ?? 0), color: bar?.color ?? color, gradient: bar?.gradient ?? false, height: 5,
                             pace: bar.flatMap { $0.reported ? paceFraction(reset: $0.resetDate, window: $0.window, now: now) : nil })
                        .padding(.vertical, 2)
                        .opacity(bar.map { !$0.reported && $0.valueText != nil } == true ? 0 : 1)
                    if showsPace { paceLine(bar) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(bar.map { help($0) } ?? title)
            }
    }

    @ViewBuilder private func number(_ bar: BarItem?, size: CGFloat) -> some View {
        if let bar, !bar.reported, let text = bar.valueText {
            // No such limit on this account (an extra ChatGPT account without the 5-hour window).
            Text(text).font(.system(size: 14.5, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
        } else {
            Text(bar.map { $0.reported ? "\($0.value)%" : "–" } ?? "–")
                .font(.system(size: size, weight: .semibold).monospacedDigit())
                .foregroundStyle(bar.map { usagePercentColor($0.value) } ?? Color.secondary).lineLimit(1)
        }
    }

    /// A side quota, small, on the title line: its name and percentage.
    private func extra(_ bar: BarItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(bar.label).font(.system(size: 12)).foregroundStyle(.secondary)
            Text("\(bar.value)%").font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(bar.value > 0 ? usagePercentColor(bar.value) : Color.secondary)
        }
        .lineLimit(1).fixedSize()
        .padding(.leading, 6)
        .help(String(localized: "\(bar.label): hạn mức tuần riêng, đã dùng \(bar.value)%.")
              + (corner(bar).isEmpty ? "" : " " + String(localized: "Reset sau \(corner(bar)).")))
    }

    private func corner(_ bar: BarItem) -> String {
        guard bar.reported, let r = bar.resetDate else { return "" }
        return r <= now ? String(localized: "đang reset") : shortCountdown(to: r, from: now)
    }

    /// The pace reading of a QuotaTile on one line: ahead or behind, and the rate left.
    @ViewBuilder private func paceLine(_ bar: BarItem?) -> some View {
        if let bar, bar.reported, let d = quotaRead(bar, now: now).delta {
            let rate = quotaRead(bar, now: now).safeRate
            HStack(spacing: 3) {
                Image(systemName: d > 5 ? "hare.fill" : d < -5 ? "tortoise.fill" : "equal.circle.fill")
                Text(d > 5 ? String(localized: "Nhanh \(d) điểm") : d < -5 ? String(localized: "Chậm \(-d) điểm") : String(localized: "Đúng nhịp"))
                if let rate { Text("· " + String(localized: "còn \(rate)")).foregroundStyle(.tertiary) }
            }
            .foregroundStyle(d > 5 ? Color.orange : Color.secondary)
            .font(.system(size: 12)).lineLimit(1).minimumScaleFactor(0.8)
        } else {
            Text(" ").font(.system(size: 12))
        }
    }

    private func help(_ bar: BarItem) -> String {
        guard bar.reported, let r = bar.resetDate else { return title }
        var t = title + "\n" + String(localized: "\(bar.label): đã dùng \(bar.value)%, reset lúc \(resetClock(r, now: now)).")
        let read = quotaRead(bar, now: now)
        if let s = read.safeRate { t += "\n" + String(localized: "Giữ dưới \(s) để không chạm trần trước giờ reset.") }
        return t
    }
}

// MARK: - Small pieces

struct Metric: View {
    let value: String
    let label: String
    var tint: Color = .primary
    var size: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: size, weight: .semibold).monospacedDigit()).foregroundStyle(tint)
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.system(size: 12.5)).foregroundStyle(.secondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ShareRow: View {
    /// Shared by every label-bar-value row (also the Codex 5-hour windows) so the bars
    /// start and end at the same place in all three columns.
    static let labelWidth: CGFloat = 132, valueWidth: CGFloat = 46, gap: CGFloat = 10
    let name: String
    let pct: Int
    let color: Color
    var detail: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: ShareRow.gap) {
                Text(name).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                    .frame(width: ShareRow.labelWidth, alignment: .leading)
                UsageBar(value: pct, color: color, height: 5)
                Text("\(pct)%").font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .frame(width: ShareRow.valueWidth, alignment: .trailing)
            }
            if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(.tertiary).lineLimit(1) }
        }
    }
}

struct EmptyNote: View {
    let text: LocalizedStringKey
    var body: some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// A source the user switched off or has not connected: one line plus the way into Accounts.
struct NotConnected: View {
    let text: LocalizedStringKey
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            SettingsLink { Label("Mở Tài khoản", systemImage: "person.crop.circle.badge.plus") }
                .buttonStyle(.glass)
        }
    }
}

struct ProviderMark: View {
    let logo: String
    let color: Color
    var size: CGFloat = 13
    var body: some View {
        if logo == "geminiAPI" { GeminiMark(size: size * 1.78) } else { BrandIcon(provider: logo, color: color, size: size) }
    }
}

/// Plan badge plus the stale warning, used in every page and card header.
struct ProviderStatus: View {
    let p: ProviderData
    let now: Date
    var body: some View {
        HStack(spacing: 6) {
            PlanBadge(tier: p.plan, color: p.color, fontSize: 8.5)
            if p.live, isStaleFetch(p.fetchedAt, asOf: now) { StaleBadge(fetchedAt: p.fetchedAt, fontSize: 10) }
        }
    }
}

// MARK: - Heat grid

struct HeatCell {
    let label: String
    let value: Double
    let valueText: String?
    let help: String
    var isNow = false
}

/// Rows of equal cells whose colour depth tracks the value (sqrt scale so small values still show).
/// Row height of every heat chart, set by the dashboard so the three match.
extension EnvironmentValues {
    @Entry var heatRowHeight: CGFloat = HeatGrid.minRow
    @Entry var heatWidth: CGFloat = 0     // inner width of a column section; 0 = unknown
}

struct HeatGrid: View {
    let rows: [(String, [HeatCell?])]
    let header: [String]?
    let color: Color
    @Environment(\.heatRowHeight) private var rowHeight
    @Environment(\.heatWidth) private var width
    static let minRow: CGFloat = 22, maxRow: CGFloat = 70, rowGap: CGFloat = 4
    /// Every chart is laid out as label + 7 cells, so cells match across charts. A row
    /// with fewer cells (the 6 hours of the Claude chart) gives the rest to its label.
    static let slots = 7, labelWidth: CGFloat = 60

    /// A cell's width in a chart of this inner width; the dashboard makes rows this tall (square cells).
    static func cellWidth(in width: CGFloat) -> CGFloat {
        min(maxRow, max(minRow, (width - labelWidth - CGFloat(slots) * rowGap) / CGFloat(slots)))
    }
    private var cellWidth: CGFloat? {
        width > 0 ? (width - Self.labelWidth - CGFloat(Self.slots) * Self.rowGap) / CGFloat(Self.slots) : nil
    }
    private func labelWidth(cells n: Int) -> CGFloat {
        guard let c = cellWidth else { return Self.labelWidth }
        return width - CGFloat(n) * (c + Self.rowGap)
    }

    var body: some View {
        let top = max(rows.flatMap { $0.1 }.compactMap { $0?.value }.max() ?? 0, 0.0001)
        VStack(spacing: Self.rowGap) {
            if let header {
                HStack(spacing: Self.rowGap) {
                    Color.clear.frame(width: labelWidth(cells: header.count), height: 1)
                    ForEach(Array(header.enumerated()), id: \.offset) { _, h in
                        Text(h).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.tertiary)
                            .frame(width: cellWidth).frame(maxWidth: cellWidth == nil ? .infinity : nil)
                    }
                }
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: Self.rowGap) {
                    Text(row.0).font(.system(size: 11.5)).foregroundStyle(.tertiary).monospacedDigit()
                        .frame(width: labelWidth(cells: row.1.count), alignment: .leading).lineLimit(1).truncationMode(.middle)
                    ForEach(Array(row.1.enumerated()), id: \.offset) { _, c in
                        cell(c, top: top).frame(width: cellWidth).frame(maxWidth: cellWidth == nil ? .infinity : nil)
                    }
                }
                .frame(height: rowHeight)
            }
            HStack(spacing: 3) {
                Spacer()
                Text("ít").font(.system(size: 11)).foregroundStyle(.tertiary)
                ForEach([0.0, 0.25, 0.5, 0.75, 1.0], id: \.self) { t in
                    RoundedRectangle(cornerRadius: 2.5).fill(fill(t)).frame(width: 11, height: 8)
                }
                Text("nhiều").font(.system(size: 11)).foregroundStyle(.tertiary)
            }
            .padding(.top, 2)
        }
    }

    private func fill(_ t: Double) -> Color { t > 0 ? color.opacity(0.14 + 0.76 * t) : Color.tileBG }

    @ViewBuilder private func cell(_ c: HeatCell?, top: Double) -> some View {
        if let c {
            let t = c.value > 0 ? sqrt(c.value / top) : 0
            let strong = t > 0.6
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(fill(t))
                if c.isNow {
                    RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.65), lineWidth: 1.2)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(c.label).font(.system(size: 11)).foregroundStyle(strong ? Color.white.opacity(0.8) : Color.secondary)
                    Spacer(minLength: 0)
                    if let v = c.valueText {
                        Text(v).font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(strong ? Color.white : Color.primary)
                            .lineLimit(1).minimumScaleFactor(0.6)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .padding(.horizontal, 5).padding(.vertical, 3)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .help(c.help)
        } else {
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Stacked bar of parts with a legend (Codex token mix).
struct StackedBar: View {
    let parts: [(name: String, n: Int, color: Color)]

    var body: some View {
        let total = max(1, parts.reduce(0) { $0 + $1.n })
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(Array(parts.enumerated()), id: \.offset) { _, p in
                        if p.n > 0 {
                            Rectangle().fill(p.color).frame(width: max(2, (geo.size.width - 6) * CGFloat(p.n) / CGFloat(total)))
                        }
                    }
                }
                .frame(width: geo.size.width, alignment: .leading)
                .clipShape(Capsule())
            }
            .frame(height: 5)   // every bar in the app is 5pt tall
            HStack(spacing: 14) {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, p in
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2).fill(p.color).frame(width: 8, height: 8)
                        Text("\(p.name) \(Int((100.0 * Double(p.n) / Double(total)).rounded()))%")
                            .font(.system(size: 12.5)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .help("\(p.name): \(tokens(p.n)) token")
                }
            }
        }
    }
}


// MARK: - Layouts that share a column's height

/// Vertical stack that hands spare height to the gaps between its children, evenly, so a
/// shorter column spreads its blocks out instead of leaving one hole at the bottom.
/// Empty children take no gap.
struct SpreadStack: Layout {
    var spacing: CGFloat = 10
    var maxExtra: CGFloat = 28     // per gap; beyond that the rest stays at the bottom

    private func heights(_ subviews: Subviews, width: CGFloat?) -> [CGFloat] {
        subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
    }
    private func shown(_ hs: [CGFloat]) -> [Int] { hs.indices.filter { hs[$0] > 0.5 } }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let hs = heights(subviews, width: proposal.width)
        let idx = shown(hs)
        let gaps = CGFloat(max(0, idx.count - 1))
        let natural = idx.reduce(0) { $0 + hs[$1] } + gaps * spacing
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let most = natural + gaps * maxExtra       // lets a parent see this as the stretchy child
        switch proposal.height {
        case nil: return CGSize(width: width, height: natural)
        case .some(let h) where !h.isFinite: return CGSize(width: width, height: most)
        case .some(let h): return CGSize(width: width, height: min(most, max(natural, h)))
        }
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let hs = heights(subviews, width: bounds.width)
        let idx = shown(hs)
        let gaps = CGFloat(max(0, idx.count - 1))
        let natural = idx.reduce(0) { $0 + hs[$1] } + gaps * spacing
        let extra = gaps > 0 ? min(maxExtra, max(0, bounds.height - natural) / gaps) : 0
        var y = bounds.minY
        for i in idx {
            subviews[i].place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: hs[i]))
            y += hs[i] + spacing + extra
        }
    }
}

/// A list of rows that shows as many as fit the height it is given (at least `minRows`) and
/// spreads what is left of that height between them. Rows that do not fit are not drawn.
struct FlexRows: Layout {
    var minRows: Int
    var spacing: CGFloat = 10
    var maxExtra: CGFloat = 8

    private func heights(_ subviews: Subviews, width: CGFloat?) -> [CGFloat] {
        subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
    }
    private func natural(_ hs: [CGFloat], _ k: Int) -> CGFloat {
        k <= 0 ? 0 : hs.prefix(k).reduce(0, +) + CGFloat(k - 1) * spacing
    }
    /// The most rows (never fewer than minRows) whose natural height fits in `h`.
    private func count(_ hs: [CGFloat], fitting h: CGFloat) -> Int {
        var k = min(minRows, hs.count)
        while k < hs.count, natural(hs, k + 1) <= h { k += 1 }
        return k
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let hs = heights(subviews, width: proposal.width)
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let least = natural(hs, min(minRows, hs.count))
        let all = natural(hs, hs.count)
        switch proposal.height {
        case nil: return CGSize(width: width, height: least)
        case .some(let h) where !h.isFinite: return CGSize(width: width, height: all)
        case .some(let h):
            let k = count(hs, fitting: h)
            let own = natural(hs, k) + CGFloat(max(0, k - 1)) * maxExtra
            return CGSize(width: width, height: max(least, min(h, own)))
        }
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let hs = heights(subviews, width: bounds.width)
        let k = count(hs, fitting: bounds.height)
        let extra = k > 1 ? min(maxExtra, max(0, bounds.height - natural(hs, k)) / CGFloat(k - 1)) : 0
        var y = bounds.minY
        for (i, sub) in subviews.enumerated() {
            if i < k {
                sub.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: hs[i]))
                y += hs[i] + spacing + extra
            } else {
                sub.place(at: CGPoint(x: bounds.minX, y: bounds.maxY + 4000), anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: hs[i]))
            }
        }
    }
}

/// The dashboard's three columns and three tiers, nine cells in row-major order. A tier is as
/// tall as its tallest cell, so the hairlines between tiers run straight across all columns.
/// Any height the window has beyond that goes to the middle tier.
struct TierGrid: Layout {
    var gap: CGFloat

    private func colWidth(_ w: CGFloat) -> CGFloat { (w - 2 * gap) / 3 }
    private func rowHeights(_ subviews: Subviews, col: CGFloat) -> [CGFloat] {
        (0..<3).map { r in
            (0..<3).map { c in subviews[r * 3 + c].sizeThatFits(ProposedViewSize(width: col, height: nil)).height }.max() ?? 0
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 9 else { return .zero }
        let w = proposal.width ?? 900
        let natural = rowHeights(subviews, col: colWidth(w)).reduce(0, +)
        let h = proposal.height.flatMap { $0.isFinite ? max($0, natural) : nil } ?? natural
        return CGSize(width: w, height: h)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 9 else { return }
        let col = colWidth(bounds.width)
        var hs = rowHeights(subviews, col: col)
        hs[1] += max(0, bounds.height - hs.reduce(0, +))
        var y = bounds.minY
        for r in 0..<3 {
            for c in 0..<3 {
                subviews[r * 3 + c].place(at: CGPoint(x: bounds.minX + CGFloat(c) * (col + gap), y: y), anchor: .topLeading,
                                          proposal: ProposedViewSize(width: col, height: hs[r]))
            }
            y += hs[r]
        }
    }
}
