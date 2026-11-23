import Charts
import SwiftUI

#if canImport(AgentBarCore)
import AgentBarCore
#endif

struct QuotaHistoryChartCard: View {
    let tint: Color
    let window: QuotaHistoryWindow
    let series: QuotaHistorySeries
    let isCurrent: Bool
    let chartHeight: CGFloat
    var workingHours: AgentQuotaWorkingHours = .default

    private var latest: QuotaHistorySample? { series.samples.last }

    var body: some View {
        let projection = QuotaHistoryChartProjection(
            window: window, samples: series.samples, isCurrent: isCurrent, workingHours: workingHours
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
                        Text("Unlimited").foregroundStyle(.green)
                    } else if let latest, let remaining = latest.remainingPercent {
                        Text("\(Int(remaining.rounded()))% left")
                            .foregroundStyle(Color(historyRGB: AgentQuotaDisplayColor.color(
                                for: remaining, resetsAt: latest.resetsAt, windowDuration: window.windowDuration,
                                now: isCurrent ? Date() : latest.sampledAt, workingHours: workingHours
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
                    samples: series.samples, tint: tint, projection: projection,
                    windowDuration: window.windowDuration, workingHours: workingHours
                )
                .frame(height: chartHeight)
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
}

private struct QuotaHistoryPlot: View {
    let samples: [QuotaHistorySample]
    let tint: Color
    let projection: QuotaHistoryChartProjection
    let windowDuration: TimeInterval?
    let workingHours: AgentQuotaWorkingHours
    let segments: [QuotaHistoryChartSegment]

    private var timeline: QuotaHistoryTimeline { projection.timeline }

    @State private var selectedTime: Date?
    @FocusState private var focused: Bool

    init(
        samples: [QuotaHistorySample], tint: Color, projection: QuotaHistoryChartProjection,
        windowDuration: TimeInterval?, workingHours: AgentQuotaWorkingHours
    ) {
        self.samples = samples
        self.tint = tint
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
                                    .foregroundStyle(tint)
                                    .symbolSize(28)
                            } else {
                                LineMark(x: .value("Time", sample.sampledAt), y: .value("Remaining", value),
                                         series: .value("Series", "usage-\(segment.id)"))
                                    .interpolationMethod(.linear)
                                    .foregroundStyle(tint)
                                    .lineStyle(StrokeStyle(lineWidth: 2.25, lineCap: .round, lineJoin: .round))
                            }
                        }
                    }
                }
                ForEach(samples.filter { $0.eventKind == .reset && !$0.isCarriedForward }) { sample in
                    RuleMark(x: .value("Reset", sample.sampledAt))
                        .foregroundStyle(.green.opacity(0.65))
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        .accessibilityLabel("Confirmed reset")
                }
                if projection.nextReset != nil, let latest = samples.last, let remaining = latest.remainingPercent {
                    RuleMark(x: .value("Latest observed usage", projection.observedEnd))
                        .foregroundStyle(Color.secondary.opacity(0.5))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    PointMark(x: .value("Time", latest.sampledAt), y: .value("Remaining", remaining))
                        .foregroundStyle(tint)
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
                        HistoryCalendarBands(timeline: timeline, showDayFill: projection.periods.isEmpty)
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
                AreaMark(x: .value("Time", point.date),
                         yStart: .value("Baseline", point.remainingPercent), yEnd: .value("Remaining", 100),
                         series: .value("Budget band", "\(period.id)-healthy"))
                    .foregroundStyle(Color(historyRGB: AgentQuotaDisplayColor.healthy).opacity(0.13))
                    .accessibilityHidden(true)
                AreaMark(x: .value("Time", point.date),
                         yStart: .value("Critical baseline", point.criticalRemainingPercent),
                         yEnd: .value("Baseline", point.remainingPercent),
                         series: .value("Budget band", "\(period.id)-low"))
                    .foregroundStyle(Color(historyRGB: AgentQuotaDisplayColor.low).opacity(0.15))
                    .accessibilityHidden(true)
                AreaMark(x: .value("Time", point.date),
                         yStart: .value("Remaining", 0), yEnd: .value("Critical baseline", point.criticalRemainingPercent),
                         series: .value("Budget band", "\(period.id)-empty"))
                    .foregroundStyle(Color(historyRGB: AgentQuotaDisplayColor.empty).opacity(0.13))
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
                .foregroundStyle(tint)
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
                Text("Unlimited").font(.headline).foregroundStyle(.green)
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

    var body: some View {
        Canvas { context, size in
            for day in timeline.days {
                let x = timeline.fraction(at: day.start) * size.width
                let endX = timeline.fraction(at: day.end) * size.width
                let width = endX - x
                let weekday = timeline.calendar.component(.weekday, from: day.start)
                let weekend = weekday == 1 || weekday == 7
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
