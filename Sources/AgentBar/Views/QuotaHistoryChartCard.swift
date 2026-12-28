import Charts
import SwiftUI

#if canImport(AgentBarCore)
import AgentBarCore
#endif

struct QuotaHistoryChartCard: View {
    let window: QuotaHistoryWindow
    let series: QuotaHistorySeries
    let isCurrent: Bool
    let chartHeight: CGFloat
    let range: QuotaHistoryRange
    let referenceDate: Date
    var workingHours: AgentQuotaWorkingHours = .default

    private var latest: QuotaHistorySample? { series.samples.last }

    var body: some View {
        let projection = QuotaHistoryChartProjection(
            window: window, samples: series.samples, isCurrent: isCurrent, range: range,
            workingHours: workingHours, now: referenceDate
        )
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(window.title)
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    if !isCurrent {
                        Text("No longer reported").font(.caption).foregroundStyle(.secondary)
                    }
                    if let reset = projection.nextReset {
                        Text("Resets \(reset, style: .relative) at \(reset.formatted(date: .omitted, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help(reset.formatted())
                    }
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(series.sampleCount == 1 ? "1 sample" : "\(series.sampleCount.formatted()) samples")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if latest?.isUnlimited == true {
                        Text("Unlimited").foregroundStyle(Color(historyRGB: AgentQuotaDisplayColor.healthy))
                    } else if let latest, let remaining = latest.remainingPercent {
                        Text("\(Int(remaining.rounded()))% left")
                            .foregroundStyle(Color(historyRGB: AgentQuotaDisplayColor.color(
                                for: remaining, resetsAt: latest.resetsAt, windowDuration: window.windowDuration,
                                now: isCurrent ? referenceDate : latest.sampledAt, workingHours: workingHours
                            )))
                    }
                }
                .font(.headline)
                .monospacedDigit()
                .fixedSize()
            }

            if latest != nil,
               series.samples.contains(where: { !$0.isUnlimited && $0.remainingPercent != nil }) {
                QuotaHistoryPlot(
                    samples: series.samples, projection: projection,
                    windowDuration: window.windowDuration, workingHours: workingHours
                )
                .frame(height: chartHeight)
                if !projection.periods.isEmpty {
                    budgetLegend
                }
            } else {
                Label(latest?.isUnlimited == true ? "Unlimited during this period" : "No samples in this range",
                      systemImage: latest?.isUnlimited == true ? "infinity" : "clock")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 72)
            }
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary) }
    }

    private var budgetLegend: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                ForEach(QuotaHistoryBudgetBand.allCases) { legendItem($0) }
            }
            .fixedSize()
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 6) {
                GridRow {
                    legendItem(.surplus)
                    legendItem(.comfortable)
                    legendItem(.healthy)
                }
                GridRow {
                    legendItem(.warning)
                    legendItem(.empty)
                }
            }
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func legendItem(_ band: QuotaHistoryBudgetBand) -> some View {
        Label {
            Text(band.title)
        } icon: {
            RoundedRectangle(cornerRadius: 2)
                .fill(band.color)
                .frame(width: 10, height: 10)
        }
    }
}

private enum QuotaHistoryBudgetBand: String, CaseIterable, Identifiable {
    case surplus, comfortable, healthy, warning, empty

    var id: String { rawValue }

    var title: String {
        switch self {
        case .surplus: "Behind >3h"
        case .comfortable: "Behind 1-3h"
        case .healthy: "On pace"
        case .warning: "Ahead 1-3h"
        case .empty: "Ahead >3h"
        }
    }

    var color: Color {
        let state: AgentQuotaDisplayState = switch self {
        case .surplus: .surplus
        case .comfortable: .comfortable
        case .healthy: .healthy
        case .warning: .warning
        case .empty: .empty
        }
        return Color(historyRGB: AgentQuotaDisplayColor.color(for: state))
    }

    func bounds(at point: AgentQuotaBaseline.Point) -> ClosedRange<Double> {
        switch self {
        case .surplus: point.surplusRemainingPercent...100
        case .comfortable: point.comfortableRemainingPercent...point.surplusRemainingPercent
        case .healthy: point.warningRemainingPercent...point.comfortableRemainingPercent
        case .warning: point.criticalRemainingPercent...point.warningRemainingPercent
        case .empty: 0...point.criticalRemainingPercent
        }
    }
}

private struct QuotaHistoryPlot: View {
    let samples: [QuotaHistorySample]
    let projection: QuotaHistoryChartProjection
    let windowDuration: TimeInterval?
    let workingHours: AgentQuotaWorkingHours
    let segments: [QuotaHistoryChartSegment]

    private var timeline: QuotaHistoryTimeline { projection.timeline }
    private var usageColor: Color { projection.periods.isEmpty ? .primary : .black }
    @State private var selectedTime: Date?
    @FocusState private var focused: Bool

    init(
        samples: [QuotaHistorySample], projection: QuotaHistoryChartProjection,
        windowDuration: TimeInterval?, workingHours: AgentQuotaWorkingHours
    ) {
        self.samples = samples
        self.projection = projection
        self.windowDuration = windowDuration
        self.workingHours = workingHours
        self.segments = QuotaHistoryChartSegment.segments(from: samples)
    }

    private var selectedSample: QuotaHistorySample? {
        guard let selectedTime, timeline.domain.contains(selectedTime), selectedTime <= projection.observedEnd else { return nil }
        return samples.min { abs($0.sampledAt.timeIntervalSince(selectedTime)) < abs($1.sampledAt.timeIntervalSince(selectedTime)) }
    }

    var body: some View {
        GeometryReader { geometry in
            Chart {
                budgetBands
                ForEach(segments) { segment in
                    ForEach(segment.samples) { sample in
                        if let value = sample.remainingPercent {
                            if segment.samples.count == 1 {
                                PointMark(x: .value("Time", sample.sampledAt), y: .value("Remaining", value))
                                    .foregroundStyle(usageColor)
                                    .symbolSize(28)
                            } else {
                                LineMark(x: .value("Time", sample.sampledAt), y: .value("Remaining", value),
                                         series: .value("Series", "usage-\(segment.id)"))
                                    .interpolationMethod(.linear)
                                    .foregroundStyle(usageColor)
                                    .lineStyle(StrokeStyle(lineWidth: 2.25, lineCap: .round, lineJoin: .round))
                            }
                        }
                    }
                }
                ForEach(samples.filter { $0.eventKind == .reset && !$0.isCarriedForward }) { sample in
                    RuleMark(x: .value("Reset", sample.sampledAt))
                        .foregroundStyle(usageColor)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        .accessibilityLabel("Confirmed reset")
                }
                if timeline.domain.upperBound > projection.observedEnd,
                   let latest = samples.last, let remaining = latest.remainingPercent {
                    RuleMark(x: .value("Latest observed usage", projection.observedEnd))
                        .foregroundStyle(Color.secondary.opacity(0.5))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    PointMark(x: .value("Time", latest.sampledAt), y: .value("Remaining", remaining))
                        .foregroundStyle(usageColor)
                        .symbolSize(30)
                }
                if let sample = selectedSample {
                    selectionMarks(for: sample)
                }
            }
            .chartXScale(domain: timeline.domain, range: .plotDimension(startPadding: 0, endPadding: 0))
            .chartYScale(domain: 0...100)
            .chartYAxis {
                AxisMarks(position: .leading, values: [0, 25, 50, 75, 100]) { value in
                    AxisGridLine().foregroundStyle(.secondary.opacity(0.2))
                    AxisValueLabel {
                        if let percent = value.as(Int.self) { Text("\(percent)%").font(.caption2) }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: timeline.ticks(width: max(1, geometry.size.width - 40))) { value in
                    if let date = value.as(Date.self) {
                        AxisValueLabel(anchor: date == timeline.domain.lowerBound ? .topLeading :
                                        (date == timeline.domain.upperBound ? .topTrailing : .top)) {
                            Text(timeline.tickLabel(date))
                                .font(.caption2)
                                .multilineTextAlignment(date == timeline.domain.upperBound ? .trailing : .leading)
                        }
                    }
                }
            }
            .chartBackground { proxy in
                GeometryReader { layout in
                    if let anchor = proxy.plotFrame {
                        let frame = layout[anchor]
                        HistoryCalendarBands(timeline: timeline, showDayFill: projection.periods.isEmpty, workingHours: workingHours)
                            .frame(width: frame.width, height: frame.height + HistoryCalendarBands.headerHeight)
                            .position(x: frame.midX, y: frame.midY - HistoryCalendarBands.headerHeight / 2)
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { layout in
                    Color.clear.contentShape(Rectangle())
                        .onContinuousHover { phase in
                            guard case .active(let point) = phase, let anchor = proxy.plotFrame,
                                  layout[anchor].contains(point) else {
                                selectedTime = nil
                                return
                            }
                            selectedTime = proxy.value(atX: point.x - layout[anchor].minX)
                        }
                }
            }
        }
        .padding(.top, HistoryCalendarBands.headerHeight)
        .focusable()
        .focused($focused)
        .onChange(of: focused) { if !focused { selectedTime = nil } }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .home, .end, .escape]) { press in
            let index = selectedSample.flatMap { sample in samples.firstIndex { $0.id == sample.id } }
            switch press.key {
            case .leftArrow: selectedTime = samples[index.map { max(0, $0 - 1) } ?? (samples.count - 1)].sampledAt
            case .rightArrow: selectedTime = samples[index.map { min(samples.count - 1, $0 + 1) } ?? 0].sampledAt
            case .home: selectedTime = samples.first?.sampledAt
            case .end: selectedTime = samples.last?.sampledAt
            case .escape: selectedTime = nil
            default: return .ignored
            }
            return .handled
        }
    }

    @ChartContentBuilder
    private var budgetBands: some ChartContent {
        ForEach(projection.periods) { period in
            ForEach(period.points, id: \.date) { point in
                ForEach(QuotaHistoryBudgetBand.allCases) { band in
                    let bounds = band.bounds(at: point)
                    AreaMark(x: .value("Time", point.date),
                             yStart: .value("Band lower bound", bounds.lowerBound),
                             yEnd: .value("Band upper bound", bounds.upperBound),
                             series: .value("Budget band", "\(period.id)-\(band.id)"))
                        .foregroundStyle(band.color)
                        .accessibilityHidden(true)
                }
                LineMark(x: .value("Time", point.date), y: .value("One hour ahead", point.warningRemainingPercent),
                         series: .value("Series", "warning-boundary-\(period.id)"))
                    .foregroundStyle(Color(historyRGB: AgentQuotaDisplayColor.warning))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .accessibilityHidden(true)
                LineMark(x: .value("Time", point.date), y: .value("Three hours ahead", point.criticalRemainingPercent),
                         series: .value("Series", "critical-boundary-\(period.id)"))
                    .foregroundStyle(Color(historyRGB: AgentQuotaDisplayColor.empty))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .accessibilityHidden(true)
                LineMark(x: .value("Time", point.date), y: .value("Baseline", point.remainingPercent),
                         series: .value("Series", "baseline-\(period.id)"))
                    .foregroundStyle(Color.secondary.opacity(0.45))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .accessibilityHidden(true)
            }
        }
    }

    @ChartContentBuilder
    private func selectionMarks(for sample: QuotaHistorySample) -> some ChartContent {
        let side: AnnotationPosition = timeline.fraction(at: sample.sampledAt) < 0.5 ? .trailing : .leading
        let rule = RuleMark(x: .value("Selected time", sample.sampledAt))
            .foregroundStyle(.secondary.opacity(0.65))
            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
        if let remaining = sample.remainingPercent, !sample.isUnlimited {
            rule
            PointMark(x: .value("Time", sample.sampledAt), y: .value("Remaining", remaining))
                .foregroundStyle(usageColor)
                .symbolSize(45)
                .annotation(position: side, spacing: 8, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                    tooltip(for: sample)
                }
        } else {
            rule.annotation(position: side, spacing: 8, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                tooltip(for: sample)
            }
        }
    }

    private func tooltip(for sample: QuotaHistorySample) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(sample.recordedAt.formatted(date: .abbreviated, time: .shortened))
            if sample.isUnlimited {
                Text("Unlimited").font(.headline).foregroundStyle(Color(historyRGB: AgentQuotaDisplayColor.healthy))
            } else if let remaining = sample.remainingPercent {
                Text("\(remaining.formatted(.number.precision(.fractionLength(0...2))))% left")
                    .font(.headline)
                    .foregroundStyle(Color(historyRGB: AgentQuotaDisplayColor.color(
                        for: remaining, resetsAt: sample.resetsAt, windowDuration: windowDuration,
                        now: sample.sampledAt, workingHours: workingHours
                    )))
            }
            if let label = sample.remainingLabel,
               label != sample.remainingPercent.map({ "\(Int($0.rounded()))% left" }), !sample.isUnlimited {
                Text(label)
            }
            if let label = sample.usedLabel, label != sample.remainingLabel { Text(label) }
            if let reset = sample.resetsAt {
                Text("Scheduled reset \(reset.formatted(date: .abbreviated, time: .shortened))")
            }
            if sample.eventKind == .reset { Text("Confirmed reset") }
            if sample.isCarriedForward { Text("Carried forward") }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .padding(9)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary) }
        .allowsHitTesting(false)
    }
}

private struct HistoryCalendarBands: View {
    static let headerHeight: CGFloat = 22
    let timeline: QuotaHistoryTimeline
    let showDayFill: Bool
    let workingHours: AgentQuotaWorkingHours

    var body: some View {
        Canvas { context, size in
            for day in timeline.days {
                let x = timeline.fraction(at: day.start) * size.width
                let endX = timeline.fraction(at: day.end) * size.width
                let width = endX - x
                let weekday = timeline.calendar.component(.weekday, from: day.start)
                let weekend = workingHours.dayOverride(on: day.start, calendar: timeline.calendar) ?? (weekday == 1 || weekday == 7)
                let tint: Color = weekend ? .blue : .primary
                let band = CGRect(x: x, y: 0, width: width, height: size.height)
                if showDayFill {
                    context.fill(Path(band), with: .color(tint.opacity(weekend ? 0.075 : 0.025)))
                }
                context.fill(Path(CGRect(x: x, y: 0, width: width, height: Self.headerHeight)),
                             with: .color(tint.opacity(weekend ? 0.12 : 0.055)))
                if x > 0 {
                    context.fill(Path(CGRect(x: x, y: 0, width: 0.6, height: size.height)),
                                 with: .color(.secondary.opacity(0.35)))
                }
                guard width >= 18 else { continue }
                let today = timeline.calendar.isDateInToday(day.start)
                let date = day.start.formatted(.dateTime.month(.defaultDigits).day())
                let shortWeekday = day.start.formatted(.dateTime.weekday(.abbreviated))
                var labels = [today ? "\(date) \(shortWeekday) · Today" : "\(date) \(shortWeekday)"]
                if today { labels.append("\(date) · Today") }
                labels.append(contentsOf: [date, day.start.formatted(.dateTime.day())])
                for label in labels {
                    let text = context.resolve(Text(verbatim: label)
                        .font(.system(size: 10, weight: today ? .bold : .medium))
                        .foregroundStyle(weekend ? Color.blue : .secondary))
                    if text.measure(in: CGSize(width: 1000, height: Self.headerHeight)).width + 5 <= width {
                        context.draw(text, at: CGPoint(x: x + width / 2, y: Self.headerHeight / 2))
                        break
                    }
                }
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

private extension Color {
    init(historyRGB rgb: AgentQuotaDisplayRGB) {
        self.init(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }
}
