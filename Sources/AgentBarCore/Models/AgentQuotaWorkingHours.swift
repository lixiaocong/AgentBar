import Foundation

public struct AgentQuotaWorkingHours: Codable, Equatable, Sendable {
    public enum Weekday: Int, CaseIterable, Sendable {
        case monday, tuesday, wednesday, thursday, friday, saturday, sunday

        public var calendarWeekday: Int { (rawValue + 1) % 7 + 1 }

        public init?(calendarWeekday: Int) {
            guard (1...7).contains(calendarWeekday) else { return nil }
            self.init(rawValue: (calendarWeekday + 5) % 7)
        }
    }

    public static let `default` = Self(hours: Array(9..<17))

    // Monday first, with one independently selected set of local hours per day.
    public private(set) var weeklyHours: [[Int]]

    public init(weeklyHours: [[Int]]) {
        self.weeklyHours = Weekday.allCases.map { day in
            guard weeklyHours.indices.contains(day.rawValue) else { return [] }
            return Set(weeklyHours[day.rawValue].filter { (0..<24).contains($0) }).sorted()
        }
    }

    public init(hours: [Int]) {
        self.init(weeklyHours: Array(repeating: hours, count: 5) + [[], []])
    }

    public init(startHour: Int, endHour: Int) {
        if (0...23).contains(startHour), (1...24).contains(endHour), startHour < endHour {
            self.init(hours: Array(startHour..<endHour))
        } else {
            self = .default
        }
    }

    public var selectedHourCount: Int { weeklyHours.reduce(0) { $0 + $1.count } }

    public func hours(on day: Weekday) -> [Int] { weeklyHours[day.rawValue] }

    public func contains(day: Weekday, hour: Int) -> Bool { hours(on: day).contains(hour) }

    public mutating func setSelected(_ selected: Bool, day: Weekday, hour: Int) {
        guard (0..<24).contains(hour) else { return }
        var hours = Set(hours(on: day))
        if selected { hours.insert(hour) } else { hours.remove(hour) }
        weeklyHours[day.rawValue] = hours.sorted()
    }

    func hourRanges(on day: Weekday) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        for hour in hours(on: day) {
            if let last = ranges.last, last.upperBound == hour {
                ranges[ranges.count - 1] = last.lowerBound..<(hour + 1)
            } else {
                ranges.append(hour..<(hour + 1))
            }
        }
        return ranges
    }

    private enum CodingKeys: String, CodingKey {
        case weeklyHours
        case hours
        case startHour
        case endHour
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.weeklyHours) {
            let days = try container.decode([[Int]].self, forKey: .weeklyHours)
            guard days.count == 7 else {
                throw DecodingError.dataCorruptedError(
                    forKey: .weeklyHours, in: container, debugDescription: "Expected seven days of working hours"
                )
            }
            self.init(weeklyHours: days)
        } else if container.contains(.hours) {
            self.init(hours: try container.decode([Int].self, forKey: .hours))
        } else {
            self.init(
                startHour: try container.decode(Int.self, forKey: .startHour),
                endHour: try container.decode(Int.self, forKey: .endHour)
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(weeklyHours, forKey: .weeklyHours)
    }
}
