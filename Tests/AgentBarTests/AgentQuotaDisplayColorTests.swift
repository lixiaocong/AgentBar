import AgentBarCore
import Foundation
import Testing

@Test
func quotaColorComparesWorkingTimeOffsetsFromTheBaseline() {
    let now = quotaColorTestDate("2026-09-02T13:00:00Z")
    let reset = quotaColorTestDate("2026-09-04T17:00:00Z")
    let cases: [(Double, AgentQuotaDisplayState)] = [
        (60, .surplus), (57.5, .comfortable), (52.6, .comfortable), (52.5, .healthy), (50, .healthy), (47.5, .healthy),
        (45, .warning), (42.5, .warning), (40, .empty), (0, .empty),
    ]
    for (remaining, expected) in cases {
        #expect(AgentQuotaDisplayColor.state(
            for: remaining, resetsAt: reset, windowDuration: 7 * 86_400,
            now: now, timeZone: quotaColorTestUTC
        ) == expected)
    }
}

@Test
func quotaColorUsesFiveHourWindowBaseline() {
    let now = quotaColorTestDate("2026-09-02T10:00:00Z")
    let fiveHours: TimeInterval = 5 * 60 * 60
    let reset = quotaColorTestDate("2026-09-02T14:00:00Z")

    #expect(
        AgentQuotaDisplayColor.baselineRemainingPercent(
            resetsAt: reset,
            windowDuration: fiveHours,
            now: now,
            timeZone: quotaColorTestUTC
        ) == 80
    )

    for (remaining, expected) in [(60.0, AgentQuotaDisplayState.healthy), (40, .warning), (20, .warning), (10, .empty)] {
        #expect(AgentQuotaDisplayColor.state(
            for: remaining, resetsAt: reset, windowDuration: fiveHours,
            now: now, timeZone: quotaColorTestUTC
        ) == expected)
    }
}

@Test
func aggregateQuotaUsesAverageBalanceAndEarliestResetAsItsWindowEnd() {
    let now = quotaColorTestDate("2026-09-04T00:00:00Z")
    let aggregate = AgentQuotaMetricAggregate(
        id: "window-10080",
        title: "7 day window",
        accountCount: 3,
        remainingPercent: 50,
        isUnlimited: false,
        resetsAt: now.addingTimeInterval(3 * 24 * 60 * 60)
    )

    #expect(
        AgentQuotaDisplayColor.state(
            for: aggregate.remainingPercent,
            resetsAt: aggregate.resetsAt,
            windowDuration: aggregate.windowDuration,
            now: now,
            timeZone: quotaColorTestUTC
        ) == .surplus
    )
    #expect(
        AgentQuotaDisplayColor.baselineRemainingPercent(
            resetsAt: aggregate.resetsAt,
            windowDuration: aggregate.windowDuration,
            now: now,
            timeZone: quotaColorTestUTC
        ) == 20
    )
}

@Test
func quotaBaselineNormalizesTheFullWindowToWeekdays() {
    let reset = quotaColorTestDate("2026-09-07T00:00:00Z")
    let duration: TimeInterval = 7 * 24 * 60 * 60
    for now in [reset.addingTimeInterval(-duration), reset.addingTimeInterval(-duration - 3600)] {
        #expect(AgentQuotaDisplayColor.baselineRemainingPercent(
            resetsAt: reset, windowDuration: duration, now: now, timeZone: quotaColorTestUTC
        ) == 100)
    }

    #expect(AgentQuotaDisplayColor.baselineRemainingPercent(
        resetsAt: reset,
        windowDuration: 30 * 24 * 60 * 60,
        now: quotaColorTestDate("2026-09-04T00:00:00Z"),
        timeZone: quotaColorTestUTC
    ) == 5)
}

@Test
func quotaBaselineRemainsConstantDuringTheWeekend() {
    let reset = quotaColorTestDate("2026-09-08T00:00:00Z")
    for now in ["2026-09-05T00:00:00Z", "2026-09-06T12:00:00Z", "2026-09-07T00:00:00Z"] {
        #expect(AgentQuotaDisplayColor.baselineRemainingPercent(
            resetsAt: reset,
            windowDuration: 7 * 24 * 60 * 60,
            now: quotaColorTestDate(now),
            timeZone: quotaColorTestUTC
        ) == 20)
    }
}

@Test
func quotaBaselineIsZeroWhenNoWorkdayRemains() {
    let now = quotaColorTestDate("2026-09-05T12:00:00Z")
    let reset = now.addingTimeInterval(5 * 60 * 60)
    for duration in [TimeInterval(5 * 60 * 60), TimeInterval(7 * 24 * 60 * 60)] {
        #expect(AgentQuotaDisplayColor.baselineRemainingPercent(
            resetsAt: reset, windowDuration: duration, now: now, timeZone: quotaColorTestUTC
        ) == 0)
        #expect(AgentQuotaDisplayColor.state(
            for: 10, resetsAt: reset, windowDuration: duration, now: now, timeZone: quotaColorTestUTC
        ) == (duration > 86_400 ? .surplus : .healthy))
    }
}

@Test
func quotaBaselineSupportsFullDayWorkingHoursAtWeekendBoundaries() throws {
    let cases: [(String, String, Double)] = [
        ("2026-09-04T22:00:00Z", "2026-09-05T02:00:00Z", 2.0 / 3.0 * 100),
        ("2026-09-06T22:00:00Z", "2026-09-07T02:00:00Z", 100),
        ("2026-09-07T01:00:00Z", "2026-09-07T02:00:00Z", 50),
    ]
    for (now, reset, expected) in cases {
        let baseline = try #require(AgentQuotaDisplayColor.baselineRemainingPercent(
            resetsAt: quotaColorTestDate(reset),
            windowDuration: 5 * 60 * 60,
            now: quotaColorTestDate(now),
            timeZone: quotaColorTestUTC,
            workingHours: .init(startHour: 0, endHour: 24)
        ))
        #expect(abs(baseline - expected) < 0.000_001)
    }
}

@Test
func quotaBaselineAndColorUseTheComputerTimeZone() throws {
    let now = quotaColorTestDate("2026-09-04T15:00:00Z")
    let reset = quotaColorTestDate("2026-09-04T20:00:00Z")
    let shanghai = try #require(TimeZone(identifier: "Asia/Shanghai"))
    let metric = AgentQuotaMetric(
        id: "window-600", title: "10 hour window", usedPercent: 90,
        usedLabel: "90% used", remainingLabel: "10% left", resetsAt: reset
    )
    let baseline = try #require(AgentQuotaDisplayColor.baselineRemainingPercent(
        resetsAt: reset, windowDuration: metric.windowDuration, now: now, timeZone: shanghai
    ))
    #expect(baseline == 0)
    #expect(AgentQuotaDisplayColor.baselineRemainingPercent(
        resetsAt: reset, windowDuration: metric.windowDuration, now: now, timeZone: quotaColorTestUTC
    ) == 2.0 / 7 * 100)
    #expect(AgentQuotaDisplayColor.color(for: metric, now: now, timeZone: shanghai)
        == AgentQuotaDisplayColor.healthy)
    #expect(AgentQuotaDisplayColor.color(for: metric, now: now, timeZone: quotaColorTestUTC)
        == AgentQuotaDisplayColor.warning)
    #expect(AgentQuotaDisplayColor.baselineRemainingPercent(
        resetsAt: reset, windowDuration: metric.windowDuration, now: now
    ) == AgentQuotaDisplayColor.baselineRemainingPercent(
        resetsAt: reset, windowDuration: metric.windowDuration, now: now, timeZone: .current
    ))
}

@Test
func quotaBaselineUsesLocalDayBoundariesAcrossDST() throws {
    let cases: [(String, String, String, Double)] = [
        ("America/New_York", "2026-03-06T00:00:00-05:00", "2026-03-09T00:00:00-04:00", 20),
        ("America/New_York", "2026-10-30T00:00:00-04:00", "2026-11-02T00:00:00-05:00", 20),
        ("America/Santiago", "2026-09-04T00:00:00-04:00", "2026-09-07T00:00:00-03:00", 20),
    ]
    for (zone, now, reset, expected) in cases {
        let timeZone = try #require(TimeZone(identifier: zone))
        let baseline = try #require(AgentQuotaDisplayColor.baselineRemainingPercent(
            resetsAt: quotaColorTestDate(reset),
            windowDuration: 7 * 24 * 60 * 60,
            now: quotaColorTestDate(now),
            timeZone: timeZone
        ))
        #expect(abs(baseline - expected) < 0.000_001)
    }
}

@Test
func quotaWindowDurationRecognizesKnownWindowFormats() {
    #expect(
        AgentQuotaWindowDuration.seconds(metricID: "window-300", title: "5 hour window") == TimeInterval(5 * 60 * 60)
    )
    #expect(
        AgentQuotaWindowDuration.seconds(
            metricID: "gpt-5-3-codex-spark-window-10080",
            title: "GPT-5.3-Codex-Spark 7 day window"
        ) == TimeInterval(7 * 24 * 60 * 60)
    )
    #expect(
        AgentQuotaWindowDuration.seconds(metricID: "claude-five_hour", title: "Session (5h)") == TimeInterval(5 * 60 * 60)
    )
    #expect(
        AgentQuotaWindowDuration.seconds(metricID: "claude-seven_day_opus", title: "Opus weekly") == TimeInterval(7 * 24 * 60 * 60)
    )
    #expect(
        AgentQuotaWindowDuration.seconds(metricID: "zai-token-limit", title: "Token usage 5 hour window") == TimeInterval(5 * 60 * 60)
    )
    #expect(
        AgentQuotaWindowDuration.seconds(metricID: "gemini-2.5-pro", title: "Gemini 2.5 Pro") == nil
    )
}

@Test
func quotaColorFallsBackToPercentageThresholdsWithoutAUsableSchedule() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)

    for duration in [TimeInterval.zero, -1, .infinity, .nan] {
        #expect(AgentQuotaDisplayColor.baselineRemainingPercent(
            resetsAt: now.addingTimeInterval(60), windowDuration: duration, now: now
        ) == nil)
    }

    #expect(
        AgentQuotaDisplayColor.state(
            for: 60,
            resetsAt: nil,
            windowDuration: 5 * 60 * 60,
            now: now
        ) == .warning
    )
    #expect(
        AgentQuotaDisplayColor.state(
            for: 60,
            resetsAt: now.addingTimeInterval(-1),
            windowDuration: 5 * 60 * 60,
            now: now
        ) == .warning
    )
    #expect(
        AgentQuotaDisplayColor.state(
            for: 60,
            resetsAt: now.addingTimeInterval(60),
            windowDuration: nil,
            now: now
        ) == .warning
    )
}

@Test
func quotaBaselinePausesOutsideWeekdayWorkingHours() {
    let reset = quotaColorTestDate("2026-09-04T17:00:00Z")
    for now in ["2026-09-02T17:00:00Z", "2026-09-02T23:00:00Z", "2026-09-03T08:00:00Z", "2026-09-03T09:00:00Z"] {
        #expect(AgentQuotaDisplayColor.baselineRemainingPercent(
            resetsAt: reset, windowDuration: 7 * 24 * 3600,
            now: quotaColorTestDate(now), timeZone: quotaColorTestUTC
        ) == 40)
    }
    #expect(AgentQuotaDisplayColor.baselineRemainingPercent(
        resetsAt: reset, windowDuration: 7 * 24 * 3600,
        now: quotaColorTestDate("2026-09-02T13:00:00Z"), timeZone: quotaColorTestUTC
    ) == 50)
}

@Test
func quotaBaselineUsesPartialWorkdaysForFiveHourLimits() {
    let cases: [(String, String, Double)] = [
        ("2026-09-02T08:00:00Z", "2026-09-02T11:00:00Z", 100),
        ("2026-09-02T09:00:00Z", "2026-09-02T11:00:00Z", 100),
        ("2026-09-02T10:00:00Z", "2026-09-02T11:00:00Z", 50),
        ("2026-09-04T16:00:00Z", "2026-09-04T20:00:00Z", 50),
        ("2026-09-04T17:00:00Z", "2026-09-04T20:00:00Z", 0),
        ("2026-09-04T18:00:00Z", "2026-09-04T22:00:00Z", 0),
    ]
    for (now, reset, expected) in cases {
        #expect(AgentQuotaDisplayColor.baselineRemainingPercent(
            resetsAt: quotaColorTestDate(reset), windowDuration: 5 * 3600,
            now: quotaColorTestDate(now), timeZone: quotaColorTestUTC
        ) == expected)
    }
}

@Test
func quotaBaselineExcludesWeekendAndAfterHoursBeforeReset() {
    let reset = quotaColorTestDate("2026-09-07T10:00:00Z")
    for now in ["2026-09-04T17:00:00Z", "2026-09-05T12:00:00Z", "2026-09-07T09:00:00Z"] {
        #expect(AgentQuotaDisplayColor.baselineRemainingPercent(
            resetsAt: reset, windowDuration: 7 * 24 * 3600,
            now: quotaColorTestDate(now), timeZone: quotaColorTestUTC
        ) == 2.5)
    }
}

@Test
func quotaBaselineAndColorsUseCustomWorkingHours() {
    let now = quotaColorTestDate("2026-09-02T13:00:00Z")
    let reset = quotaColorTestDate("2026-09-02T15:00:00Z")
    let hours = AgentQuotaWorkingHours(startHour: 12, endHour: 18)
    let metric = AgentQuotaMetric(
        id: "window-300", title: "5 hour window", usedPercent: 70,
        usedLabel: "70% used", remainingLabel: "30% left", resetsAt: reset
    )
    #expect(AgentQuotaDisplayColor.baselineRemainingPercent(
        resetsAt: reset, windowDuration: metric.windowDuration, now: now,
        timeZone: quotaColorTestUTC, workingHours: hours
    ) == 2.0 / 3 * 100)
    #expect(AgentQuotaDisplayColor.color(for: metric, now: now, timeZone: quotaColorTestUTC)
        == AgentQuotaDisplayColor.healthy)
    #expect(AgentQuotaDisplayColor.color(
        for: metric, now: now, timeZone: quotaColorTestUTC, workingHours: hours
    ) == AgentQuotaDisplayColor.warning)
    #expect(AgentQuotaDisplayColor.state(
        for: 30, resetsAt: reset, windowDuration: metric.windowDuration,
        now: now, timeZone: quotaColorTestUTC, workingHours: hours
    ) == .warning)
}

@Test
func quotaBaselineSupportsWorkingUntilMidnight() {
    #expect(AgentQuotaDisplayColor.baselineRemainingPercent(
        resetsAt: quotaColorTestDate("2026-09-02T00:00:00Z"), windowDuration: 5 * 3600,
        now: quotaColorTestDate("2026-09-01T23:00:00Z"), timeZone: quotaColorTestUTC,
        workingHours: .init(startHour: 20, endHour: 24)
    ) == 25)
}

@Test
func quotaWorkingHoursValidateAndRoundTrip() throws {
    #expect(AgentQuotaWorkingHours.default.hours(on: .monday) == Array(9..<17))
    for (start, end) in [(-1, 17), (9, 25), (17, 9), (9, 9), (24, 24)] {
        #expect(AgentQuotaWorkingHours(startHour: start, endHour: end) == .default)
        let json = Data("{\"startHour\":\(start),\"endHour\":\(end)}".utf8)
        #expect(try JSONDecoder().decode(AgentQuotaWorkingHours.self, from: json) == .default)
    }
    for hours in [AgentQuotaWorkingHours(startHour: 0, endHour: 1), .init(startHour: 23, endHour: 24)] {
        let data = try JSONEncoder().encode(hours)
        #expect(try JSONDecoder().decode(AgentQuotaWorkingHours.self, from: data) == hours)
    }
}

@Test
func quotaBaselinePausesDuringLunchBreakForFiveHourLimits() {
    let workingHours = AgentQuotaWorkingHours(hours: [9, 10, 11, 13, 14, 15, 16])
    let reset = quotaColorTestDate("2026-09-02T15:00:00Z")
    let cases: [(String, Double)] = [
        ("2026-09-02T10:00:00Z", 100),
        ("2026-09-02T11:30:00Z", 62.5),
        ("2026-09-02T12:00:00Z", 50),
        ("2026-09-02T12:30:00Z", 50),
        ("2026-09-02T13:00:00Z", 50),
        ("2026-09-02T14:00:00Z", 25),
    ]
    for (now, expected) in cases {
        #expect(AgentQuotaDisplayColor.baselineRemainingPercent(
            resetsAt: reset, windowDuration: 5 * 3600,
            now: quotaColorTestDate(now), timeZone: quotaColorTestUTC,
            workingHours: workingHours
        ) == expected)
    }
}

@Test
func quotaBaselineNormalizesWeeklyLimitsToSelectedHours() {
    let workingHours = AgentQuotaWorkingHours(hours: [9, 10, 11, 13, 14, 15, 16])
    let reset = quotaColorTestDate("2026-09-04T17:00:00Z")
    for now in ["2026-09-02T12:00:00Z", "2026-09-02T12:30:00Z", "2026-09-02T13:00:00Z"] {
        #expect(AgentQuotaDisplayColor.baselineRemainingPercent(
            resetsAt: reset, windowDuration: 7 * 24 * 3600,
            now: quotaColorTestDate(now), timeZone: quotaColorTestUTC,
            workingHours: workingHours
        ) == 18.0 / 35 * 100)
    }
}

@Test
func quotaBaselineHandlesMultipleBreaksAndNoSelectedHours() throws {
    let workingHours = AgentQuotaWorkingHours(hours: [1, 9, 10, 14, 23])
    let reset = quotaColorTestDate("2026-09-02T16:00:00Z")
    for now in ["2026-09-02T11:00:00Z", "2026-09-02T12:30:00Z", "2026-09-02T14:00:00Z"] {
        let baseline = try #require(AgentQuotaDisplayColor.baselineRemainingPercent(
            resetsAt: reset, windowDuration: 8 * 3600,
            now: quotaColorTestDate(now), timeZone: quotaColorTestUTC,
            workingHours: workingHours
        ))
        #expect(abs(baseline - 100.0 / 3) < 0.000_001)
    }
    for hours in [AgentQuotaWorkingHours(hours: []), .init(hours: [1, 23])] {
        #expect(AgentQuotaDisplayColor.baselineRemainingPercent(
            resetsAt: reset, windowDuration: 8 * 3600,
            now: quotaColorTestDate("2026-09-02T12:00:00Z"), timeZone: quotaColorTestUTC,
            workingHours: hours
        ) == 0)
    }
}

@Test
func quotaBaselineKeepsBreaksAcrossWeekendAndDST() throws {
    let zone = try #require(TimeZone(identifier: "America/New_York"))
    let cases = [
        ("2026-03-06T12:00:00-05:00", "2026-03-09T00:00:00-04:00"),
        ("2026-10-30T12:00:00-04:00", "2026-11-02T00:00:00-05:00"),
    ]
    for (now, reset) in cases {
        let baseline = try #require(AgentQuotaDisplayColor.baselineRemainingPercent(
            resetsAt: quotaColorTestDate(reset), windowDuration: 7 * 24 * 3600,
            now: quotaColorTestDate(now), timeZone: zone,
            workingHours: .init(hours: [9, 10, 11, 13, 14, 15, 16])
        ))
        #expect(abs(baseline - 4.0 / 35 * 100) < 0.000_001)
    }
}

@Test
func quotaWorkingHoursNormalizeSelectionAndDecodeLegacyRanges() throws {
    let hours = AgentQuotaWorkingHours(hours: [16, 9, 11, 9, 13, 14, 10, 15, -1, 24])
    #expect(hours.hours(on: .monday) == [9, 10, 11, 13, 14, 15, 16])
    for selection in [hours, .init(hours: []), .init(hours: [0, 23])] {
        let data = try JSONEncoder().encode(selection)
        #expect(try JSONDecoder().decode(AgentQuotaWorkingHours.self, from: data) == selection)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["weeklyHours"] as? [[Int]] == selection.weeklyHours)
        #expect(json["hours"] == nil)
        #expect(json["startHour"] == nil)
        #expect(json["endHour"] == nil)
    }
    let legacy = Data("{\"startHour\":10,\"endHour\":19}".utf8)
    #expect(try JSONDecoder().decode(AgentQuotaWorkingHours.self, from: legacy).hours(on: .monday) == Array(10..<19))
    let migrated = Data("{\"startHour\":9,\"endHour\":17,\"hours\":[9,11,13]}".utf8)
    #expect(try JSONDecoder().decode(AgentQuotaWorkingHours.self, from: migrated).hours(on: .monday) == [9, 11, 13])
}

private let quotaColorTestUTC = TimeZone(secondsFromGMT: 0)!

private func quotaColorTestDate(_ value: String) -> Date {
    ISO8601DateFormatter().date(from: value)!
}
