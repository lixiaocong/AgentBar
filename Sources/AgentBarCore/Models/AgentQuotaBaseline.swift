import Foundation

public struct AgentQuotaBaseline: Sendable {
    public struct Point: Equatable, Sendable {
        public let date: Date
        public let remainingPercent: Double
        public let surplusRemainingPercent: Double
        public let comfortableRemainingPercent: Double
        public let warningRemainingPercent: Double
        public let criticalRemainingPercent: Double
    }

    private let intervals: [DateInterval]
    private let totalWorkingTime: TimeInterval

    public var hasWorkingTime: Bool { totalWorkingTime > 0 }

    public init?(
        resetsAt: Date?,
        windowDuration: TimeInterval?,
        timeZone: TimeZone = .autoupdatingCurrent,
        workingHours: AgentQuotaWorkingHours = .default
    ) {
        guard let resetsAt, let windowDuration, windowDuration.isFinite, windowDuration > 0 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var intervals: [DateInterval] = []
        var cursor = resetsAt.addingTimeInterval(-windowDuration)

        // Resolve selected wall-clock ranges once for both gauges and chart bands.
        while workingHours.selectedHourCount > 0, cursor < resetsAt,
              let day = calendar.dateInterval(of: .day, for: cursor), day.end > cursor {
            let next = min(day.end, resetsAt)
            if let weekday = AgentQuotaWorkingHours.Weekday(calendarWeekday: calendar.component(.weekday, from: cursor)) {
                let override = workingHours.dayOverride(on: cursor, calendar: calendar)
                for range in workingHours.hourRanges(on: weekday, override: override) {
                    guard let start = calendar.date(
                        bySettingHour: range.lowerBound, minute: 0, second: 0, of: day.start
                    ), let end = range.upperBound == 24 ? day.end : calendar.date(
                        bySettingHour: range.upperBound, minute: 0, second: 0, of: day.start
                    ) else { continue }
                    let overlapStart = max(cursor, start)
                    let overlapEnd = min(next, end)
                    if overlapEnd > overlapStart {
                        intervals.append(DateInterval(start: overlapStart, end: overlapEnd))
                    }
                }
            }
            cursor = next
        }
        self.intervals = intervals
        totalWorkingTime = intervals.reduce(0) { $0 + $1.duration }
    }

    public func remainingPercent(at date: Date) -> Double {
        percent(forWorkingTime: remainingWorkingTime(at: date))
    }

    public func point(at date: Date) -> Point {
        let remaining = remainingWorkingTime(at: date)
        return Point(
            date: date,
            remainingPercent: percent(forWorkingTime: remaining),
            surplusRemainingPercent: percent(forWorkingTime: remaining - AgentQuotaDisplayColor.surplusTimeOffset),
            comfortableRemainingPercent: percent(forWorkingTime: remaining - AgentQuotaDisplayColor.comfortableTimeOffset),
            warningRemainingPercent: percent(forWorkingTime: remaining - AgentQuotaDisplayColor.warningTimeOffset),
            criticalRemainingPercent: percent(forWorkingTime: remaining - AgentQuotaDisplayColor.criticalTimeOffset)
        )
    }

    public func points(in range: ClosedRange<Date>) -> [Point] {
        var dates: Set<Date> = [range.lowerBound, range.upperBound]
        let offsets = [AgentQuotaDisplayColor.surplusTimeOffset, AgentQuotaDisplayColor.comfortableTimeOffset,
                       AgentQuotaDisplayColor.warningTimeOffset, AgentQuotaDisplayColor.criticalTimeOffset]
        var remaining = 0.0
        for interval in intervals.reversed() {
            for boundary in [interval.start, interval.end] where range.contains(boundary) {
                dates.insert(boundary)
            }
            // All bands pause together outside work. Add only their 0%/100% clipping points.
            for offset in offsets {
                for threshold in [offset, totalWorkingTime + offset] {
                    let secondsFromEnd = threshold - remaining
                    if secondsFromEnd > 0, secondsFromEnd < interval.duration {
                        let date = interval.end.addingTimeInterval(-secondsFromEnd)
                        if range.contains(date) { dates.insert(date) }
                    }
                }
            }
            remaining += interval.duration
        }
        return dates.sorted().map { point(at: $0) }
    }

    private func remainingWorkingTime(at date: Date) -> TimeInterval {
        intervals.reduce(0) { sum, interval in
            sum + max(0, interval.end.timeIntervalSince(max(date, interval.start)))
        }
    }

    private func percent(forWorkingTime time: TimeInterval) -> Double {
        guard totalWorkingTime > 0 else { return 0 }
        return min(max(time / totalWorkingTime, 0), 1) * 100
    }
}
