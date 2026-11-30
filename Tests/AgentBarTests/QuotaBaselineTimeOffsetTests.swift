import AgentBarCore
import Foundation
import Testing

@Test
func quotaColorKeepsTheSameWorkingHourThresholdsForShortAndLongWindows() throws {
    let start = offsetDate("2026-11-23T09:00:00Z")
    let durations: [TimeInterval] = [5 * 3600, 7 * 86_400]
    for duration in durations {
        for hours in [AgentQuotaWorkingHours.default, allWeekHours] {
            let reset = start.addingTimeInterval(duration)
            let baseline = try #require(AgentQuotaBaseline(
                resetsAt: reset, windowDuration: duration, timeZone: offsetUTC, workingHours: hours
            ))
            let now = start.addingTimeInterval(1800)
            let cases: [(TimeInterval, AgentQuotaDisplayState)] = [
                (0, .healthy), (3540, .healthy), (3600, .healthy), (3660, .warning),
                (10_800, .warning), (10_860, .empty),
            ]
            for (offset, expected) in cases {
                let remaining = baseline.remainingPercent(at: now.addingTimeInterval(offset))
                #expect(AgentQuotaDisplayColor.state(
                    for: remaining, resetsAt: reset, windowDuration: duration,
                    now: now, timeZone: offsetUTC, workingHours: hours
                ) == expected)
            }

            let later = start.addingTimeInterval(4 * 3600)
            for (offset, expected) in [
                (-10_860.0, AgentQuotaDisplayState.surplus), (-10_800, .comfortable), (-10_740, .comfortable),
                (-3660, .comfortable), (-3600, .healthy), (-3540, .healthy),
            ] {
                #expect(AgentQuotaDisplayColor.state(
                    for: baseline.remainingPercent(at: later.addingTimeInterval(offset)),
                    resetsAt: reset, windowDuration: duration,
                    now: later, timeZone: offsetUTC, workingHours: hours
                ) == expected)
            }
        }
    }
}

@Test
func quotaColorSkipsNonworkingTimeAcrossNightsAndTheWeekend() throws {
    let reset = offsetDate("2026-09-08T00:00:00Z")
    let duration: TimeInterval = 7 * 86_400
    let baseline = try #require(AgentQuotaBaseline(resetsAt: reset, windowDuration: duration, timeZone: offsetUTC))
    for time in ["2026-09-04T17:00:00Z", "2026-09-05T00:00:00Z", "2026-09-06T12:00:00Z", "2026-09-07T09:00:00Z"] {
        let now = offsetDate(time)
        let point = baseline.point(at: now)
        #expect(point.remainingPercent == 20)
        #expect(point.warningRemainingPercent == 17.5)
        #expect(point.criticalRemainingPercent == 12.5)
        #expect(abs(point.surplusRemainingPercent - 27.5) < 0.000_001)
        #expect(point.comfortableRemainingPercent == 22.5)
        for (remaining, expected) in [
            (20.0, AgentQuotaDisplayState.healthy), (19.9, .healthy), (17.5, .healthy),
            (17.4, .warning), (12.5, .warning), (12.4, .empty),
            (22.5, .healthy), (22.6, .comfortable), (27.5, .comfortable), (27.6, .surplus),
        ] {
            #expect(AgentQuotaDisplayColor.state(
                for: remaining, resetsAt: reset, windowDuration: duration, now: now, timeZone: offsetUTC
            ) == expected)
        }
    }
}

@Test
func quotaColorSkipsLunchWithoutChangingTheActiveHourThresholds() throws {
    let hours = AgentQuotaWorkingHours(hours: [9, 10, 11, 14, 15, 16])
    let reset = offsetDate("2026-11-30T09:00:00Z")
    let duration: TimeInterval = 7 * 86_400
    let baseline = try #require(AgentQuotaBaseline(
        resetsAt: reset, windowDuration: duration, timeZone: offsetUTC, workingHours: hours
    ))
    let oneHourAhead = baseline.remainingPercent(at: offsetDate("2026-11-23T15:00:00Z"))
    let threeHoursAhead = baseline.remainingPercent(at: offsetDate("2026-11-23T17:00:00Z"))
    let threeHoursBehind = baseline.remainingPercent(at: offsetDate("2026-11-23T09:00:00Z"))
    for time in ["2026-11-23T12:00:00Z", "2026-11-23T13:00:00Z", "2026-11-23T14:00:00Z"] {
        let now = offsetDate(time)
        let point = baseline.point(at: now)
        #expect(point.warningRemainingPercent == oneHourAhead)
        #expect(point.criticalRemainingPercent == threeHoursAhead)
        #expect(point.surplusRemainingPercent == threeHoursBehind)
        for (remaining, expected) in [(oneHourAhead, AgentQuotaDisplayState.healthy),
                                      (oneHourAhead - 0.1, .warning), (threeHoursAhead, .warning),
                                      (threeHoursAhead - 0.1, .empty)] {
            #expect(AgentQuotaDisplayColor.state(
                for: remaining, resetsAt: reset, windowDuration: duration,
                now: now, timeZone: offsetUTC, workingHours: hours
            ) == expected)
        }
    }
}

@Test
func quotaColorIncludesSelectedWeekendHoursAndSkipsUnselectedWeekdays() throws {
    let hours = AgentQuotaWorkingHours(weeklyHours: [[9, 10], [], [], [], [], [14, 15, 16, 17], []])
    let reset = offsetDate("2026-11-30T09:00:00Z")
    let baseline = try #require(AgentQuotaBaseline(
        resetsAt: reset, windowDuration: 7 * 86_400, timeZone: offsetUTC, workingHours: hours
    ))
    let idle = baseline.point(at: offsetDate("2026-11-24T12:00:00Z"))
    let saturday = baseline.point(at: offsetDate("2026-11-28T14:00:00Z"))
    #expect(idle.remainingPercent == saturday.remainingPercent)
    #expect(idle.warningRemainingPercent == saturday.warningRemainingPercent)
    #expect(idle.criticalRemainingPercent == saturday.criticalRemainingPercent)
    #expect(idle.surplusRemainingPercent == saturday.surplusRemainingPercent)
    #expect(idle.comfortableRemainingPercent == saturday.comfortableRemainingPercent)
    #expect(saturday.warningRemainingPercent == baseline.remainingPercent(at: offsetDate("2026-11-28T15:00:00Z")))
    #expect(saturday.criticalRemainingPercent == baseline.remainingPercent(at: offsetDate("2026-11-28T17:00:00Z")))
}

@Test
func quotaColorDoesNotInventSurplusWhenNoWorkingHoursExist() {
    let now = offsetDate("2026-11-23T12:00:00Z")
    let reset = now.addingTimeInterval(1800)
    for hours in [AgentQuotaWorkingHours.default, .init(hours: [])] {
        #expect(AgentQuotaDisplayColor.state(
            for: 0, resetsAt: reset, windowDuration: 5 * 3600, now: now,
            timeZone: offsetUTC, workingHours: hours
        ) == .empty)
    }
    #expect(AgentQuotaDisplayColor.state(
        for: 90, resetsAt: reset, windowDuration: 5 * 3600, now: now,
        timeZone: offsetUTC, workingHours: .init(hours: [])
    ) == .healthy)
    #expect(AgentQuotaDisplayState.surplus < .comfortable)
    #expect(AgentQuotaDisplayState.comfortable < .healthy)
    #expect(AgentQuotaDisplayColor.color(for: .surplus) == AgentQuotaDisplayColor.surplus)
    #expect(AgentQuotaDisplayColor.color(for: .comfortable) == AgentQuotaDisplayColor.comfortable)
    #expect(AgentQuotaDisplayColor.surplus.green < AgentQuotaDisplayColor.comfortable.green)
    #expect(AgentQuotaDisplayColor.comfortable.green < AgentQuotaDisplayColor.healthy.green)
}

@Test
func baselineBandsIncludeWorkBoundariesAndClippingPoints() throws {
    let start = offsetDate("2026-11-23T09:00:00Z")
    let reset = offsetDate("2026-11-30T09:00:00Z")
    let baseline = try #require(AgentQuotaBaseline(
        resetsAt: reset, windowDuration: 7 * 86_400, timeZone: offsetUTC,
        workingHours: .init(hours: [9, 10, 11, 13, 14, 15, 16])
    ))
    let points = baseline.points(in: start...reset)
    for (left, right) in zip(points, points.dropFirst()) {
        let middleDate = left.date.addingTimeInterval(right.date.timeIntervalSince(left.date) / 2)
        let middle = baseline.point(at: middleDate)
        for field in [\AgentQuotaBaseline.Point.remainingPercent, \.surplusRemainingPercent, \.comfortableRemainingPercent,
                      \.warningRemainingPercent, \.criticalRemainingPercent] {
            #expect(abs(middle[keyPath: field] - (left[keyPath: field] + right[keyPath: field]) / 2) < 0.000_001)
        }
        #expect(middle.surplusRemainingPercent >= middle.comfortableRemainingPercent)
        #expect(middle.comfortableRemainingPercent >= middle.remainingPercent)
        #expect(middle.remainingPercent >= middle.warningRemainingPercent)
        #expect(middle.warningRemainingPercent >= middle.criticalRemainingPercent)
    }
}

@Test
func baselineWorkingOffsetsHandleDSTAndStayWithinTheSameQuotaCycle() throws {
    let now = offsetDate("2026-11-01T01:30:00-04:00")
    let reset = offsetDate("2026-11-01T04:00:00-05:00")
    let baseline = try #require(AgentQuotaBaseline(
        resetsAt: reset, windowDuration: 6 * 3600,
        timeZone: TimeZone(identifier: "America/New_York")!, workingHours: allWeekHours
    ))
    let point = baseline.point(at: now)
    #expect(point.warningRemainingPercent == baseline.remainingPercent(at: offsetDate("2026-11-01T01:30:00-05:00")))
    #expect(point.surplusRemainingPercent == 100)
    #expect(baseline.point(at: reset.addingTimeInterval(-600)).criticalRemainingPercent == 0)
    #expect(baseline.point(at: reset.addingTimeInterval(-600)).warningRemainingPercent == 0)
}

private let offsetUTC = TimeZone(secondsFromGMT: 0)!
private let allWeekHours = AgentQuotaWorkingHours(weeklyHours: Array(repeating: Array(0..<24), count: 7))
private func offsetDate(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
