import AgentBarCore
import Foundation
import Testing

@Test
func weeklyHoursMigrateBothLegacyFormatsWithoutAddingWeekends() throws {
    for (json, expected) in [
        ("{\"startHour\":10,\"endHour\":19}", Array(10..<19)),
        ("{\"hours\":[10,11,14,15,16,17,19,20]}", [10, 11, 14, 15, 16, 17, 19, 20]),
        ("{\"hours\":[]}", []),
    ] {
        let hours = try JSONDecoder().decode(AgentQuotaWorkingHours.self, from: Data(json.utf8))
        for day in AgentQuotaWorkingHours.Weekday.allCases {
            #expect(hours.hours(on: day) == (day.rawValue < 5 ? expected : []))
        }
        #expect(hours.selectedHourCount == expected.count * 5)
    }
}

@Test
func weeklyHoursNormalizeEachDayAndRoundTripEmptyAndFullWeeks() throws {
    let schedules = [
        AgentQuotaWorkingHours(weeklyHours: [[10, 9, 10, -1, 24], [], [23], [0], [], [11, 12], [21]]),
        .init(weeklyHours: Array(repeating: [], count: 7)),
        .init(weeklyHours: Array(repeating: Array(0..<24), count: 7)),
    ]
    #expect(schedules[0].hours(on: .monday) == [9, 10])
    #expect(schedules[1].selectedHourCount == 0)
    #expect(schedules[2].selectedHourCount == 168)
    for schedule in schedules {
        let encoded = try JSONEncoder().encode(schedule)
        #expect(try JSONDecoder().decode(AgentQuotaWorkingHours.self, from: encoded) == schedule)
    }
}

@Test
func weeklyHoursChangesAffectOnlyTheSelectedCell() {
    var schedule = AgentQuotaWorkingHours.default
    schedule.setSelected(false, day: .wednesday, hour: 12)
    schedule.setSelected(true, day: .sunday, hour: 23)
    #expect(!schedule.contains(day: .wednesday, hour: 12))
    #expect(schedule.contains(day: .thursday, hour: 12))
    #expect(schedule.hours(on: .sunday) == [23])
    let unchanged = schedule
    schedule.setSelected(true, day: .sunday, hour: 24)
    schedule.setSelected(false, day: .monday, hour: -1)
    #expect(schedule == unchanged)
    for day in AgentQuotaWorkingHours.Weekday.allCases {
        #expect(AgentQuotaWorkingHours.Weekday(calendarWeekday: day.calendarWeekday) == day)
    }
    #expect(AgentQuotaWorkingHours.Weekday(calendarWeekday: 0) == nil)
}

@Test
func weeklyBaselineUsesDifferentDaysAndSelectedWeekends() throws {
    let schedule = AgentQuotaWorkingHours(weeklyHours: [[9, 10], [14], [], [9, 10, 11], [], [12, 13], []])
    let baseline = try #require(AgentQuotaBaseline(
        resetsAt: weeklyDate("2026-11-30T00:00:00Z"), windowDuration: 7 * 86_400,
        timeZone: TimeZone(secondsFromGMT: 0)!, workingHours: schedule
    ))
    #expect(baseline.remainingPercent(at: weeklyDate("2026-11-23T00:00:00Z")) == 100)
    #expect(baseline.remainingPercent(at: weeklyDate("2026-11-25T12:00:00Z")) == 62.5)
    #expect(baseline.remainingPercent(at: weeklyDate("2026-11-27T12:00:00Z")) == 25)
    #expect(baseline.remainingPercent(at: weeklyDate("2026-11-28T13:00:00Z")) == 12.5)
    #expect(baseline.remainingPercent(at: weeklyDate("2026-11-29T00:00:00Z")) == 0)
}

@Test
func weeklyBaselineResolvesDaysInTheSelectedTimeZone() throws {
    let schedule = AgentQuotaWorkingHours(weeklyHours: [[0, 23], [], [], [], [], [], [23]])
    let baseline = try #require(AgentQuotaBaseline(
        resetsAt: weeklyDate("2026-11-23T17:00:00Z"), windowDuration: 26 * 3_600,
        timeZone: TimeZone(identifier: "Asia/Shanghai")!, workingHours: schedule
    ))
    #expect(baseline.remainingPercent(at: weeklyDate("2026-11-22T16:00:00Z")) == 2.0 / 3 * 100)
    #expect(baseline.remainingPercent(at: weeklyDate("2026-11-23T16:00:00Z")) == 0)
}

@Test
func weeklyBaselineHandlesDSTWhenSundayIsSelected() throws {
    let schedule = AgentQuotaWorkingHours(weeklyHours: [[], [], [], [], [], [], [1, 2, 3]])
    let zone = try #require(TimeZone(identifier: "America/New_York"))
    let spring = try #require(AgentQuotaBaseline(
        resetsAt: weeklyDate("2026-03-08T04:00:00-04:00"), windowDuration: 5 * 3_600,
        timeZone: zone, workingHours: schedule
    ))
    #expect(spring.remainingPercent(at: weeklyDate("2026-03-08T03:00:00-04:00")) == 50)
    let autumn = try #require(AgentQuotaBaseline(
        resetsAt: weeklyDate("2026-11-01T04:00:00-05:00"), windowDuration: 6 * 3_600,
        timeZone: zone, workingHours: schedule
    ))
    #expect(autumn.remainingPercent(at: weeklyDate("2026-11-01T01:00:00-05:00")) == 75)
}

private func weeklyDate(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
