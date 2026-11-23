import AgentBarCore
import Foundation
import Testing
@testable import AgentBar

@Test
func historyProjectionExtendsOnlyTheAxisToTheNextReset() throws {
    let samples = [projectionSample(hour: 9, resetHour: 14), projectionSample(hour: 12, resetHour: 14)]
    let projection = makeProjection(samples: samples)
    #expect(projection.timeline.domain == projectionDate(hour: 9)...projectionDate(hour: 14))
    #expect(projection.nextReset == projectionDate(hour: 14))
    #expect(projection.observedEnd == projectionDate(hour: 12))
    #expect(samples.last?.sampledAt == projection.observedEnd)
    let period = try #require(projection.periods.first)
    #expect(period.points.first?.remainingPercent == 100)
    #expect(period.points.last?.remainingPercent == 0)
    #expect(period.points.last?.date == projection.nextReset)
}

@Test
func historyProjectionDoesNotInventResetDatesOrProjectRemovedWindows() {
    for resetHour in [nil, 11] as [Int?] {
        let projection = makeProjection(samples: [
            projectionSample(hour: 9, resetHour: resetHour), projectionSample(hour: 12, resetHour: resetHour)
        ])
        #expect(projection.nextReset == nil)
        #expect(projection.timeline.domain.upperBound == projectionDate(hour: 12))
    }
    let removed = makeProjection(samples: [projectionSample(hour: 9, resetHour: 14)], isCurrent: false)
    #expect(removed.nextReset == nil)
    #expect(removed.periods.isEmpty)
}

@Test
func historyProjectionPreservesLunchPlateausAndGaugeThresholds() throws {
    let hours = AgentQuotaWorkingHours(hours: [9, 10, 11, 13, 14, 15, 16])
    let projection = makeProjection(samples: [projectionSample(hour: 10, resetHour: 15)], workingHours: hours)
    let points = try #require(projection.periods.first?.points)
    #expect(points.map(\.date) == [10, 12, 13, 15].map { projectionDate(hour: $0) })
    #expect(points.map(\.remainingPercent) == [100, 50, 50, 0])
    #expect(points.map(\.criticalRemainingPercent) == [50, 25, 25, 0])
    for point in points.dropLast() {
        #expect(point.remainingPercent == AgentQuotaDisplayColor.baselineRemainingPercent(
            resetsAt: projection.nextReset, windowDuration: 5 * 3600,
            now: point.date, timeZone: projectionCalendar.timeZone, workingHours: hours
        ))
        for (fraction, expected) in [(1.0, AgentQuotaDisplayState.healthy), (0.75, .low), (0.25, .empty)] {
            #expect(AgentQuotaDisplayColor.state(
                for: point.remainingPercent * fraction, resetsAt: projection.nextReset, windowDuration: 5 * 3600,
                now: point.date, timeZone: projectionCalendar.timeZone, workingHours: hours
            ) == expected)
        }
    }
}

@Test
func historyProjectionRestartsBandsAtConfirmedResets() throws {
    let projection = makeProjection(samples: [
        projectionSample(hour: 9, resetHour: 12),
        projectionSample(hour: 12, resetHour: 15, event: .reset),
        projectionSample(hour: 13, resetHour: 15),
    ], metricID: "window-180")
    #expect(projection.periods.count == 2)
    let previous = try #require(projection.periods.first)
    let current = try #require(projection.periods.last)
    #expect(previous.points.first?.remainingPercent == 100)
    #expect(previous.points.last?.date == projectionDate(hour: 12))
    #expect(previous.points.last?.remainingPercent == 0)
    #expect(current.points.first?.date == projectionDate(hour: 12))
    #expect(current.points.first?.remainingPercent == 100)
    #expect(current.points.last?.date == projectionDate(hour: 15))
    #expect(current.points.last?.remainingPercent == 0)
}

@Test
func historyProjectionLeavesUnlimitedAndUnknownPeriodsUnshaded() throws {
    for isUnlimited in [false, true] {
        let gap = QuotaHistorySample(
            windowID: 1, sampledAt: projectionDate(hour: 10), usedBasisPoints: nil,
            usedLabel: nil, remainingLabel: nil, resetsAt: projectionDate(hour: 14),
            isUnlimited: isUnlimited, eventKind: .changed
        )
        let paused = makeProjection(samples: [projectionSample(hour: 9, resetHour: 14), gap])
        #expect(paused.nextReset == nil)
        #expect(paused.periods.first?.points.last?.date == gap.sampledAt)
        let resumed = makeProjection(samples: [projectionSample(hour: 9, resetHour: 14), gap,
                                                projectionSample(hour: 11, resetHour: 14)])
        #expect(resumed.periods.count == 2)
        #expect(resumed.periods.first?.points.last?.date == gap.sampledAt)
        #expect(resumed.periods.last?.points.first?.date == projectionDate(hour: 11))
    }
    let unknownDuration = makeProjection(samples: [projectionSample(hour: 9, resetHour: 14)], metricID: "model-quota")
    #expect(unknownDuration.periods.isEmpty)
    #expect(unknownDuration.nextReset == projectionDate(hour: 14))
}

@Test
func historyProjectionSupportsAllHoursAndNoWorkingHours() throws {
    let samples = [projectionSample(hour: 9, resetHour: 14)]
    let empty = makeProjection(samples: samples, workingHours: .init(hours: []))
    #expect(empty.periods.flatMap(\.points).allSatisfy { $0.remainingPercent == 0 })
    let all = makeProjection(samples: samples, workingHours: .init(hours: Array(0..<24)))
    #expect(all.periods.first?.points.first?.remainingPercent == 100)
    #expect(all.periods.first?.points.last?.remainingPercent == 0)
}

@Test
func historyTimelineLabelsTheResetDeadlineWithItsTime() {
    let start = projectionDate(hour: 9)
    let end = start.addingTimeInterval(7 * 86_400 + 4 * 3600)
    let timeline = QuotaHistoryTimeline(start: start, end: end, calendar: projectionCalendar)
    #expect(timeline.tickLabel(end).contains("\n"))
    #expect(timeline.tickLabel(end).hasSuffix(end.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute())))
    #expect(timeline.ticks(width: 730).dropLast().allSatisfy { !projectionCalendar.isDate($0, inSameDayAs: end) })
}

private var projectionCalendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}

private func projectionDate(hour: Int) -> Date {
    projectionCalendar.date(from: DateComponents(year: 2026, month: 9, day: 2, hour: hour))!
}

private func projectionSample(hour: Int, resetHour: Int?, event: QuotaHistoryEventKind = .changed) -> QuotaHistorySample {
    QuotaHistorySample(
        windowID: 1, sampledAt: projectionDate(hour: hour), usedBasisPoints: 3_000,
        usedLabel: "30% used", remainingLabel: "70% left",
        resetsAt: resetHour.map { projectionDate(hour: $0) }, isUnlimited: false, eventKind: event
    )
}

private func makeProjection(
    samples: [QuotaHistorySample], metricID: String = "window-300",
    isCurrent: Bool = true, workingHours: AgentQuotaWorkingHours = .default
) -> QuotaHistoryChartProjection {
    let window = QuotaHistoryWindow(
        id: 1, accountKey: "account", metricKey: metricID, title: "Quota",
        firstSeenAt: projectionDate(hour: 9), lastSeenAt: projectionDate(hour: 12), latestSample: samples.last
    )
    return QuotaHistoryChartProjection(
        window: window, samples: samples, isCurrent: isCurrent, workingHours: workingHours,
        now: samples.last?.sampledAt ?? projectionDate(hour: 12), calendar: projectionCalendar
    )
}
