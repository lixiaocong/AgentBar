import Foundation

public struct AgentQuotaBaseline: Sendable {
    public struct Point: Equatable, Sendable {
        public let date: Date
        public let remainingPercent: Double

        public var criticalRemainingPercent: Double {
            remainingPercent * AgentQuotaDisplayColor.criticalBaselineFraction
        }
    }

    private let intervals: [DateInterval]
    private let totalWorkingTime: TimeInterval

    public init?(
        resetsAt: Date?,
        windowDuration: TimeInterval?,
        timeZone: TimeZone = .autoupdatingCurrent,
        workingHours: AgentQuotaWorkingHours = .default
    ) {
        guard let resetsAt, let windowDuration, windowDuration.isFinite, windowDuration > 0 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let ranges = workingHours.hourRanges
        var intervals: [DateInterval] = []
        var cursor = resetsAt.addingTimeInterval(-windowDuration)

        // Resolve selected wall-clock ranges once for both gauges and chart bands.
        while !ranges.isEmpty, cursor < resetsAt,
              let day = calendar.dateInterval(of: .day, for: cursor), day.end > cursor {
            let next = min(day.end, resetsAt)
            let weekday = calendar.component(.weekday, from: cursor)
            if weekday != 1 && weekday != 7 {
                for range in ranges {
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
        guard totalWorkingTime > 0 else { return 0 }
        let remaining = intervals.reduce(0) { sum, interval in
            sum + max(0, interval.end.timeIntervalSince(max(date, interval.start)))
        }
        return min(max(remaining / totalWorkingTime, 0), 1) * 100
    }

    public func points(in range: ClosedRange<Date>) -> [Point] {
        var dates: Set<Date> = [range.lowerBound, range.upperBound]
        for interval in intervals {
            if range.contains(interval.start) { dates.insert(interval.start) }
            if range.contains(interval.end) { dates.insert(interval.end) }
        }
        return dates.sorted().map { Point(date: $0, remainingPercent: remainingPercent(at: $0)) }
    }
}
