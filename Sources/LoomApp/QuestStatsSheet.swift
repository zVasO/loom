import Charts
import LoomCore
import LoomReviewQuest
import LoomUI
import SwiftUI

/// "Quest stats": how often the reviewer is right over time and review by
/// review. Opens from the season card of the Quests tab; reads the quests
/// the board already holds.
struct QuestStatsSheet: View {
    let model: AppModel
    let onClose: () -> Void

    @State private var period: QuestStatsPeriod = .week
    @State private var sort: Sort = .recent

    enum Sort: String, CaseIterable, Identifiable {
        case recent = "Recent", best = "Best", worst = "Worst"
        var id: String { rawValue }
    }

    private var stats: QuestStats {
        QuestStats.of(Array(model.quests.values), period: period)
    }

    var body: some View {
        let stats = stats
        VStack(spacing: 0) {
            header
            Divider().overlay(DefaultTheme.cardBorder)
            ScrollView {
                VStack(alignment: .leading, spacing: DefaultTheme.space(18)) {
                    if stats.overall.played == 0 {
                        Text("No round played yet. Play a quest: every answer lands here, by \(period == .week ? "week" : "month") and by review.")
                            .themeFont(size: 12)
                            .foregroundStyle(DefaultTheme.secondaryText)
                            .frame(maxWidth: .infinity, minHeight: 200)
                    } else {
                        tiles(stats)
                        timeline(stats)
                        reviews(stats)
                    }
                }
                .padding(DefaultTheme.space(24))
            }
            Divider().overlay(DefaultTheme.cardBorder)
            Text("A skipped round counts as a miss; a round the session voided counts for nothing.")
                .themeFont(size: 11)
                .foregroundStyle(DefaultTheme.mutedText)
                .padding(.vertical, DefaultTheme.space(12))
        }
        .frame(width: 900, height: 820)
        .background(DefaultTheme.surface)
        .preferredColorScheme(DefaultTheme.colorScheme)
        .font(DefaultTheme.bodyFont)
        .tint(DefaultTheme.controlTint)
    }

    // MARK: - Sections

    private var header: some View {
        HStack(spacing: DefaultTheme.space(10)) {
            AppIcon("chart.line.uptrend.xyaxis", size: 17)
                .foregroundStyle(DefaultTheme.accentInk)
            Text("Quest Stats")
                .themeFont(size: 16, weight: .semibold)
                .foregroundStyle(DefaultTheme.primaryText)
            Spacer()
            segmented(QuestStatsPeriod.allCases, selected: $period, label: \.label)
            GhostButton(systemImage: "xmark", action: onClose)
                .help("Close")
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, DefaultTheme.space(20)).padding(.vertical, DefaultTheme.space(14))
    }

    private func tiles(_ stats: QuestStats) -> some View {
        let current = stats.timeline.last?.tally ?? QuestTally()
        let unit = period == .week ? "this week" : "this month"
        return HStack(spacing: DefaultTheme.space(14)) {
            tile("Success rate", value: QuestStats.percent(stats.overall.successRate),
                 detail: "\(stats.overall.right) right of \(stats.overall.played) rounds")
            tile("Success \(unit)", value: QuestStats.percent(current.successRate),
                 detail: trendText(stats.trend), detailColor: trendColor(stats.trend))
            tile("Right when sure", value: QuestStats.percent(stats.overall.sureRate),
                 detail: "\(stats.overall.sureRight) of \(stats.overall.sureTotal) sure answers")
            tile("Reviews played", value: "\(stats.reviews.count)",
                 detail: "\(stats.overall.points) pts · \(stats.overall.defects) defects found")
        }
    }

    private func tile(_ title: String, value: String, detail: String, detailColor: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(6)) {
            Text(title)
                .themeFont(size: 12)
                .foregroundStyle(DefaultTheme.secondaryText)
            Text(value)
                .themeFont(size: 24, weight: .semibold, design: .rounded)
                .foregroundStyle(DefaultTheme.primaryText)
            Text(detail)
                .themeFont(size: 11)
                .foregroundStyle(detailColor ?? DefaultTheme.mutedText)
                .lineLimit(1)
        }
        .padding(DefaultTheme.space(16))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DefaultTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(10)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(10)).stroke(DefaultTheme.cardBorder))
    }

    private func trendText(_ trend: Double?) -> String {
        guard let trend else { return "no round the \(period == .week ? "week" : "month") before" }
        let rounded = Int(trend.rounded())
        if rounded == 0 { return "same as the \(period == .week ? "week" : "month") before" }
        return "\(rounded > 0 ? "+" : "")\(rounded) pts vs the \(period == .week ? "week" : "month") before"
    }

    private func trendColor(_ trend: Double?) -> Color? {
        guard let trend, Int(trend.rounded()) != 0 else { return nil }
        return trend > 0 ? DefaultTheme.groupHeader : DefaultTheme.danger
    }

    /// The success rate per period (line) over the rounds played (bars).
    private func timeline(_ stats: QuestStats) -> some View {
        let rated = stats.timeline.filter { $0.tally.successRate != nil }
        let maxPlayed = max(stats.timeline.map(\.tally.played).max() ?? 0, 1)
        return VStack(alignment: .leading, spacing: DefaultTheme.space(12)) {
            HStack(alignment: .firstTextBaseline) {
                Text(period == .week ? "SUCCESS RATE BY WEEK" : "SUCCESS RATE BY MONTH")
                    .themeFont(size: 11, weight: .semibold)
                    .foregroundStyle(DefaultTheme.secondaryText)
                Spacer()
                legend("success rate", DefaultTheme.accentInk)
                legend("rounds played", DefaultTheme.line2)
            }
            Chart {
                ForEach(stats.timeline) { bucket in
                    // The bars are scaled onto the 0–100 axis of the rate.
                    BarMark(x: .value("Period", bucket.start, unit: period == .week ? .weekOfYear : .month),
                            y: .value("Rounds", Double(bucket.tally.played) / Double(maxPlayed) * 100))
                        .foregroundStyle(DefaultTheme.line2.opacity(0.5))
                }
                ForEach(rated) { bucket in
                    LineMark(x: .value("Period", bucket.start, unit: period == .week ? .weekOfYear : .month),
                             y: .value("Success", (bucket.tally.successRate ?? 0) * 100))
                        .foregroundStyle(DefaultTheme.accentInk)
                        .interpolationMethod(.monotone)
                    PointMark(x: .value("Period", bucket.start, unit: period == .week ? .weekOfYear : .month),
                              y: .value("Success", (bucket.tally.successRate ?? 0) * 100))
                        .foregroundStyle(DefaultTheme.accentInk)
                        .annotation(position: .top, spacing: 4) {
                            Text("\(Int(((bucket.tally.successRate ?? 0) * 100).rounded()))")
                                .themeFont(size: 9.5, design: .monospaced)
                                .foregroundStyle(DefaultTheme.secondaryText)
                        }
                }
            }
            .chartYScale(domain: 0...110)
            .chartYAxis {
                AxisMarks(position: .leading, values: [0.0, 25, 50, 75, 100]) { value in
                    AxisGridLine().foregroundStyle(DefaultTheme.cardBorder)
                    AxisValueLabel {
                        if let v = value.as(Double.self) {
                            Text("\(Int(v)) %").themeFont(size: 10).foregroundStyle(DefaultTheme.secondaryText)
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: period == .week ? .weekOfYear : .month,
                                          count: period == .week ? 2 : 1)) { _ in
                    AxisValueLabel(format: period == .week
                                   ? .dateTime.month(.abbreviated).day().locale(Locale(identifier: "en_US"))
                                   : .dateTime.month(.abbreviated).locale(Locale(identifier: "en_US")))
                        .font(DefaultTheme.font(size: 10)).foregroundStyle(DefaultTheme.secondaryText)
                }
            }
            .frame(height: 220)
        }
        .padding(DefaultTheme.space(16))
        .background(DefaultTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(10)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(10)).stroke(DefaultTheme.cardBorder))
    }

    private func legend(_ text: String, _ color: Color) -> some View {
        HStack(spacing: DefaultTheme.space(5)) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).themeFont(size: 11).foregroundStyle(DefaultTheme.secondaryText)
        }
    }

    /// One line per review: its success rate, sure answers, boss and points.
    private func reviews(_ stats: QuestStats) -> some View {
        let lines: [QuestStats.Review] = switch sort {
        case .recent: stats.reviews
        case .best: stats.reviews.sorted { ($0.tally.successRate ?? -1) > ($1.tally.successRate ?? -1) }
        case .worst: stats.reviews.sorted { ($0.tally.successRate ?? 2) < ($1.tally.successRate ?? 2) }
        }
        return VStack(alignment: .leading, spacing: DefaultTheme.space(8)) {
            HStack {
                Text("BY REVIEW")
                    .themeFont(size: 11, weight: .semibold)
                    .foregroundStyle(DefaultTheme.secondaryText)
                Spacer()
                segmented(Sort.allCases, selected: $sort, label: \.rawValue)
            }
            ForEach(lines) { review in
                QuestStatsReviewRow(review: review) {
                    model.openQuest = review.id
                    onClose()
                }
                Divider().overlay(DefaultTheme.cardBorder)
            }
        }
    }

    private func segmented<T: Hashable>(_ options: [T], selected: Binding<T>,
                                        label: @escaping (T) -> String) -> some View {
        HStack(spacing: DefaultTheme.space(2)) {
            ForEach(options, id: \.self) { option in
                Button { selected.wrappedValue = option } label: {
                    Text(label(option))
                        .themeFont(size: 11, weight: selected.wrappedValue == option ? .semibold : .regular)
                        .foregroundStyle(selected.wrappedValue == option ? DefaultTheme.primaryText : DefaultTheme.secondaryText)
                        .padding(.horizontal, DefaultTheme.space(10)).padding(.vertical, DefaultTheme.space(5))
                        .background(selected.wrappedValue == option ? DefaultTheme.surface : .clear,
                                    in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(DefaultTheme.space(3))
        .background(DefaultTheme.background, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
    }
}

/// A review of the stats sheet; a click opens its quest.
private struct QuestStatsReviewRow: View {
    let review: QuestStats.Review
    let onOpen: () -> Void
    @State private var hovered = false

    var body: some View {
        let tally = review.tally
        HStack(spacing: DefaultTheme.space(14)) {
            Text("#\(review.number)")
                .themeFont(size: 12, weight: .bold, design: .monospaced)
                .foregroundStyle(DefaultTheme.accentInk)
                .frame(width: 52, alignment: .leading)
            VStack(alignment: .leading, spacing: DefaultTheme.space(3)) {
                Text(review.title)
                    .themeFont(size: 12.5, weight: .medium)
                    .foregroundStyle(DefaultTheme.primaryText)
                    .lineLimit(1)
                Text(subtitle)
                    .themeFont(size: 11)
                    .foregroundStyle(DefaultTheme.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(DefaultTheme.line)
                    Capsule().fill(color(tally.successRate))
                        .frame(width: geo.size.width * CGFloat(tally.successRate ?? 0))
                }
            }
            .frame(width: 110, height: 6)
            Text(QuestStats.percent(tally.successRate))
                .themeFont(size: 13, weight: .semibold, design: .monospaced)
                .foregroundStyle(DefaultTheme.primaryText)
                .frame(width: 52, alignment: .trailing)
            Text("\(tally.points) pts")
                .themeFont(size: 12, design: .monospaced)
                .foregroundStyle(DefaultTheme.secondaryText)
                .frame(width: 64, alignment: .trailing)
        }
        .padding(.vertical, DefaultTheme.space(8))
        .padding(.horizontal, DefaultTheme.space(6))
        .background(hovered ? DefaultTheme.surfaceRaised : .clear,
                    in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture(perform: onOpen)
        .help("Open this quest")
    }

    private var subtitle: String {
        let tally = review.tally
        var parts = [review.repo, "\(tally.right)/\(tally.played) right"]
        if tally.skipped > 0 { parts.append("\(tally.skipped) skipped") }
        if tally.hinted > 0 { parts.append("\(tally.hinted) hinted") }
        if tally.sureTotal > 0 { parts.append("sure \(tally.sureRight)/\(tally.sureTotal)") }
        if tally.bossTotal > 0 { parts.append("boss \(tally.bossFound)/\(tally.bossTotal)") }
        if review.levels > 1 { parts.append("\(review.levelsFinished)/\(review.levels) levels") }
        parts.append(review.lastPlayed.formatted(.dateTime.day().month(.abbreviated).locale(Locale(identifier: "en_US"))))
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func color(_ rate: Double?) -> Color {
        guard let rate else { return DefaultTheme.mutedText }
        if rate >= 0.75 { return DefaultTheme.groupHeader }
        if rate >= 0.5 { return DefaultTheme.accentInk }
        return DefaultTheme.badgeColor(for: .needsInput)
    }
}
