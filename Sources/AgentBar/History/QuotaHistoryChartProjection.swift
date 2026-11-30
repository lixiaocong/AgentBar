import Foundation

#if canImport(AgentBarCore)
import AgentBarCore
#endif

struct QuotaHistoryChartProjection {
    struct Period: Identifiable {
        let id: Int
        let points: [AgentQuotaBaseline.Point]
    }

    let timeline: QuotaHistoryTimeline
    let observedEnd: Date
    let nextReset: Date?
    let periods: [Period]

    init(
        window: QuotaHistoryWindow,
        samples: [QuotaHistorySample],
        isCurrent: Bool,
        range: QuotaHistoryRange,
        workingHours: AgentQuotaWorkingHours,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) {
        let observedEnd = samples.last?.sampledAt ?? now
        self.observedEnd = observedEnd
        if isCurrent, let latest = samples.last, !latest.isUnlimited, latest.remainingPercent != nil,
           let reset = latest.resetsAt, reset > max(now, observedEnd) {
            nextReset = reset
        } else {
            nextReset = nil
        }
        let requestedEnd = range.endDate(relativeTo: now) ?? nextReset ?? observedEnd
        let end = nextReset.map { min(requestedEnd, $0) } ?? requestedEnd
        let start = range.startDate(relativeTo: now) ?? samples.first?.sampledAt ?? now
        timeline = QuotaHistoryTimeline(
            start: start,
            end: end,
            calendar: calendar
        )

        var periods: [Period] = []
        var run: [QuotaHistorySample] = []
        func finish(at end: Date) {
            defer { run.removeAll(keepingCapacity: true) }
            guard let first = run.first, let reset = run.last?.resetsAt,
                  min(reset, end) > max(start, first.sampledAt),
                  let baseline = AgentQuotaBaseline(
                    resetsAt: reset, windowDuration: window.windowDuration,
                    timeZone: calendar.timeZone, workingHours: workingHours
                  ), baseline.hasWorkingTime else { return }
            periods.append(Period(
                id: periods.count,
                points: baseline.points(in: max(start, first.sampledAt)...min(reset, end))
            ))
        }

        // Never connect budget bands across resets or unlimited/unknown periods.
        for sample in samples {
            if sample.eventKind == .reset { finish(at: sample.sampledAt) }
            if sample.isUnlimited || sample.remainingPercent == nil {
                finish(at: sample.sampledAt)
            } else {
                run.append(sample)
            }
        }
        finish(at: nextReset == nil ? min(end, observedEnd) : end)
        self.periods = periods
    }
}
