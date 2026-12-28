import AgentBarCore
import Foundation
import Testing
@testable import AgentBar

private func instant(_ value: String) -> Date {
    ISO8601DateFormatter().date(from: value)!
}

@Test
func holidayExcludesWorkingHoursFromBothGaugeAndHistoryAcrossYears() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
    let reset = instant("2027-01-04T00:00:00+08:00")
    let now = instant("2026-12-30T17:00:00+08:00")
    var hours = AgentQuotaWorkingHours.default
    hours.dayOverrides = ["2027-01-01": true]
    let metric = AgentQuotaMetric.usageWindow(windowMinutes: 10_080, usedPercent: 75, resetsAt: reset)
    #expect(AgentQuotaDisplayColor.baselineRemainingPercent(
        resetsAt: reset, windowDuration: metric.windowDuration, now: now, timeZone: calendar.timeZone
    ) == 40)
    #expect(AgentQuotaDisplayColor.baselineRemainingPercent(
        resetsAt: reset, windowDuration: metric.windowDuration, now: now, timeZone: calendar.timeZone, workingHours: hours
    ) == 25)
    #expect(AgentQuotaDisplayColor.color(for: metric, now: now, timeZone: calendar.timeZone, workingHours: hours)
            == AgentQuotaDisplayColor.healthy)
    let row = QuotaHistorySample(windowID: 1, sampledAt: now, usedBasisPoints: 7500, usedLabel: nil,
                                 remainingLabel: nil, resetsAt: reset, isUnlimited: false, eventKind: .initial)
    let window = QuotaHistoryWindow(id: 1, accountKey: "account", metricKey: metric.id, title: metric.title,
                                    firstSeenAt: now, lastSeenAt: now, latestSample: row)
    let projection = QuotaHistoryChartProjection(window: window, samples: [row], isCurrent: true,
        range: .all, workingHours: hours, now: now, calendar: calendar)
    #expect(projection.periods.first?.points.first?.remainingPercent == 25)
    #expect(projection.nextReset == reset)
    #expect(try JSONDecoder().decode(AgentQuotaWorkingHours.self, from: JSONEncoder().encode(hours)) == hours)
}

@Test
func holidayFreezesBudgetThroughDSTAndPreservesExhaustion() throws {
    let zone = try #require(TimeZone(identifier: "America/New_York"))
    var hours = AgentQuotaWorkingHours(weeklyHours: Array(repeating: Array(0..<24), count: 7))
    hours.dayOverrides = ["2026-11-01": true]
    let start = instant("2026-11-01T00:00:00-04:00")
    let end = instant("2026-11-02T00:00:00-05:00")
    let baseline = try #require(AgentQuotaBaseline(
        resetsAt: end.addingTimeInterval(4 * 3600), windowDuration: 33 * 3600, timeZone: zone, workingHours: hours
    ))
    let a = baseline.point(at: start), b = baseline.point(at: end)
    #expect(a.remainingPercent == 50 && a.remainingPercent == b.remainingPercent)
    #expect(a.criticalRemainingPercent == b.criticalRemainingPercent)
    #expect(a.comfortableRemainingPercent == b.comfortableRemainingPercent)
    let reset = start.addingTimeInterval(5 * 3600)
    let holiday = try #require(AgentQuotaBaseline(
        resetsAt: reset, windowDuration: 5 * 3600, timeZone: zone, workingHours: hours
    ))
    #expect(!holiday.hasWorkingTime)
    for remaining in [0.0, 2.0] {
        let state = AgentQuotaDisplayColor.state(for: remaining, resetsAt: reset, windowDuration: 5 * 3600,
                                                 now: start, timeZone: zone, workingHours: hours)
        #expect(state == (remaining == 0 ? .empty : .healthy))
    }
}

@Test
func makeupUsesFirstScheduledWeekdayWithPartialHoursAndBreaks() throws {
    let zone = try #require(TimeZone(identifier: "Asia/Shanghai"))
    var hours = AgentQuotaWorkingHours(weeklyHours: [[], [9, 10, 13], [9], [], [], [], []])
    let reset = instant("2027-02-14T14:00:00+08:00")
    let now = instant("2027-02-14T12:00:00+08:00")
    func baseline(_ hours: AgentQuotaWorkingHours) -> Double? {
        AgentQuotaDisplayColor.baselineRemainingPercent(
            resetsAt: reset, windowDuration: 4.5 * 3600, now: now, timeZone: zone, workingHours: hours
        )
    }
    #expect(baseline(hours) == 0)
    hours.dayOverrides = ["2027-02-14": false]
    #expect(baseline(hours) == 40)
}

@Test
func holidaySourcesRespectObservedDatesAndNationalCoverage() throws {
    let opm = """
    BEGIN:VCALENDAR
    BEGIN:VEVENT
    DTSTART;VALUE=DATE:20260703
    SUMMARY:Independence Day
    END:VEVENT
    BEGIN:VEVENT
    DTSTART;VALUE=DATE:20250120
    SUMMARY:Inauguration Day
    END:VEVENT
    END:VCALENDAR
    """
    #expect(try HolidayStore.parseOPM(Data(opm.utf8)) == ["2026-07-03": true])
    let calendar = Data("""
    [
        {"date":"2026-01-01","nationalHoliday":true,"countryCode":"DE","holidayTypes":["Public","Bank"]},
        {"date":"2026-02-01","nationalHoliday":false,"countryCode":"DE","holidayTypes":["Public"]},
        {"date":"2026-02-02","nationalHoliday":true,"countryCode":"DE","holidayTypes":["Bank"]}
    ]
    """.utf8)
    #expect(try HolidayStore.parseDays(calendar, country: "DE", year: 2026) == ["2026-01-01": true])
    #expect(throws: (any Error).self) { try HolidayStore.parseDays(calendar, country: "JP", year: 2026) }
}

@Test
func holidayCacheSurvivesOfflineUpdatesAndMissingNotices() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = HolidayStore(directory: directory) { url in
        guard url.lastPathComponent == "2026.json" else { throw URLError(.fileDoesNotExist) }
        return Data("""
        {"year":2026,"days":[{"date":"2025-12-31","isOffDay":true},{"date":"2026-01-04","isOffDay":false}]}
        """.utf8)
    }
    let data = await store.calendar(country: "CN", years: 2026...2027)
    #expect(data.days == ["2025-12-31": true, "2026-01-04": false])
    #expect(data.missingYears == [2027])
    let file = directory.appendingPathComponent("CN-2026.json")
    try FileManager.default.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: file.path)
    let offline = HolidayStore(directory: directory) { _ in Data("{}".utf8) }
    let cached = await offline.calendar(country: "CN", years: 2026...2026)
    #expect(cached.days == data.days)
    #expect(cached.stale)
}

@Test
@MainActor
func holidaySelectionPersistsAndSwitchingRegionsDropsOldOverrides() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }
    let store = HolidayStore(directory: directory) { url in
        if url.pathExtension == "ics" {
            return Data("BEGIN:VCALENDAR\nBEGIN:VEVENT\nDTSTART;VALUE=DATE:20260703\nEND:VEVENT\nEND:VCALENDAR".utf8)
        }
        let year = url.deletingPathExtension().lastPathComponent
        return Data("""
        {"year":\(year),"days":[{"date":"\(year)-01-01","isOffDay":true},{"date":"\(year)-01-04","isOffDay":false}]}
        """.utf8)
    }
    let holidays = HolidayCalendar(defaults: defaults, store: store)
    let year = Calendar(identifier: .gregorian).component(.year, from: Date())
    #expect(!holidays.settings.enabled)
    holidays.refresh()
    #expect(holidays.task == nil)
    holidays.settings.enabled = true
    await holidays.task?.value
    #expect(holidays.days["\(year)-01-01"] == true)
    #expect(holidays.days["\(year)-01-04"] == false)
    holidays.settings.makeup = false
    #expect(holidays.days["\(year)-01-04"] == nil)
    #expect(holidays.days["\(year)-01-01"] == true)
    holidays.refresh(from: instant("2020-06-01T12:00:00Z"))
    await holidays.task?.value
    #expect(holidays.days["2020-01-01"] == true)
    holidays.settings.country = "US"
    #expect(holidays.days.isEmpty)
    await holidays.task?.value
    #expect(holidays.days == ["2026-07-03": true])
    let restored = HolidayCalendar(defaults: defaults, store: store)
    #expect(restored.settings == holidays.settings)
    holidays.settings.country = "CN"
    holidays.settings.enabled = false
    await holidays.task?.value
    #expect(holidays.days.isEmpty)
}
