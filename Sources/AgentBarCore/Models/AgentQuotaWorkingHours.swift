import Foundation

public struct AgentQuotaWorkingHours: Codable, Equatable, Sendable {
    public static let `default` = Self(hours: Array(9..<17))

    public let hours: [Int]

    public init(hours: [Int]) {
        self.hours = Set(hours.filter { (0..<24).contains($0) }).sorted()
    }

    public init(startHour: Int, endHour: Int) {
        if (0...23).contains(startHour), (1...24).contains(endHour), startHour < endHour {
            self.init(hours: Array(startHour..<endHour))
        } else {
            self = .default
        }
    }

    var hourRanges: [Range<Int>] {
        var ranges: [Range<Int>] = []
        for hour in hours {
            if let last = ranges.last, last.upperBound == hour {
                ranges[ranges.count - 1] = last.lowerBound..<(hour + 1)
            } else {
                ranges.append(hour..<(hour + 1))
            }
        }
        return ranges
    }

    private enum CodingKeys: String, CodingKey {
        case hours
        case startHour
        case endHour
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.hours) {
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
        try container.encode(hours, forKey: .hours)
    }
}
