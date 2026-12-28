import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 按公告年份下载，只有通过解析的数据才能替换上次成功的缓存。
struct HolidayStore: Sendable {
    typealias Days = [String: Bool]
    typealias Fetch = @Sendable (URL) async throws -> Data

    struct CalendarData: Sendable {
        var days: Days = [:]
        var missingYears: Set<Int> = []
        var stale = false
    }

    private static let nager = "https://nagerholidays.com/api/v4/"
    private static let opm = "https://www.opm.gov/policy-data-oversight/pay-leave/federal-holidays/holidays.ics"
    private let directory: URL
    private let fetch: Fetch

    init(
        directory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AgentBar/holidays", isDirectory: true),
        fetch: @escaping Fetch = HolidayStore.download
    ) {
        self.directory = directory
        self.fetch = fetch
    }

    private static func download(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("AgentBar/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue(url.pathExtension == "ics" ? "text/calendar" : "application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 1_048_576 else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    private func load<T>(
        _ filename: String, url: String, cachedOnly: Bool, parse: (Data) throws -> T
    ) async -> (value: T?, stale: Bool) {
        let file = directory.appendingPathComponent(filename)
        let cached = try? parse(Data(contentsOf: file))
        let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if cached != nil, let modified, (0..<86_400).contains(-modified.timeIntervalSinceNow) { return (cached, false) }
        guard !cachedOnly, !Task.isCancelled, let url = URL(string: url) else { return (cached, true) }
        do {
            let data = try await fetch(url)
            try Task.checkCancellation()
            let value = try parse(data)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
            return (value, false)
        } catch {
            return (cached, true)
        }
    }

    static func isCountryCode(_ code: String) -> Bool {
        code.utf8.count == 2 && code.utf8.allSatisfy { (65...90).contains($0) }
    }

    func countries(cachedOnly: Bool = false) async -> [String: String] {
        struct Country: Decodable { let countryCode, name: String }
        let result = await load("countries.json", url: Self.nager + "Countries/Available", cachedOnly: cachedOnly) { data in
            var names = [String: String]()
            for row in try JSONDecoder().decode([Country].self, from: data)
            where Self.isCountryCode(row.countryCode) && !row.name.isEmpty {
                names[row.countryCode] = row.name
            }
            guard !names.isEmpty else { throw URLError(.cannotParseResponse) }
            return names
        }
        return result.value ?? [:]
    }

    func calendar(country: String, years: ClosedRange<Int>, cachedOnly: Bool = false) async -> CalendarData {
        var result = CalendarData()
        guard Self.isCountryCode(country) else { return CalendarData(missingYears: Set(years)) }
        if country == "US" {
            // OPM 一份日历涵盖多个年份，DTSTART 已经是实际补休日。
            let data = await load("US.ics", url: Self.opm, cachedOnly: cachedOnly, parse: Self.parseOPM)
            result.days = data.value ?? [:]
            result.stale = data.stale
            result.missingYears = Set(years).subtracting(result.days.keys.compactMap { Int($0.prefix(4)) })
        } else {
            // 元旦公告可能会调整前一年 12 月，按公告年份顺序合并。
            for year in years {
                if Task.isCancelled { break }
                let url = country == "CN"
                    ? "https://raw.githubusercontent.com/NateScarlet/holiday-cn/master/\(year).json"
                    : Self.nager + "Holidays/\(country)/\(year)"
                let data = await load("\(country)-\(year).json", url: url, cachedOnly: cachedOnly) {
                    try Self.parseDays($0, country: country, year: year)
                }
                if let days = data.value {
                    result.days.merge(days) { _, newer in newer }
                    result.stale = result.stale || data.stale
                } else {
                    result.missingYears.insert(year)
                }
            }
        }
        return result
    }

    private static func validDate(_ date: String) -> Bool {
        let parts = date.split(separator: "-")
        guard parts.map(\.count) == [4, 2, 2], let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              date == String(format: "%04d-%02d-%02d", y, m, d) else { return false }
        return DateComponents(year: y, month: m, day: d).isValidDate(in: Calendar(identifier: .gregorian))
    }

    static func parseDays(_ data: Data, country: String, year: Int) throws -> Days {
        var days = Days()
        if country == "CN" {
            struct Notice: Decodable {
                struct Day: Decodable { let date: String; let isOffDay: Bool }
                let year: Int
                let days: [Day]
            }
            let notice = try JSONDecoder().decode(Notice.self, from: data)
            guard notice.year == year, !notice.days.isEmpty else { throw URLError(.cannotParseResponse) }
            for row in notice.days {
                guard validDate(row.date), row.date.hasPrefix("\(year)-") || row.date.hasPrefix("\(year - 1)-12-") else {
                    throw URLError(.cannotParseResponse)
                }
                days[row.date] = row.isOffDay
            }
        } else {
            struct Holiday: Decodable {
                let date, countryCode: String
                let nationalHoliday: Bool
                let holidayTypes: [String]
            }
            let rows = try JSONDecoder().decode([Holiday].self, from: data)
            guard !rows.isEmpty else { throw URLError(.cannotParseResponse) }
            for row in rows {
                guard row.countryCode == country, validDate(row.date), row.date.hasPrefix("\(year)-") else {
                    throw URLError(.cannotParseResponse)
                }
                if row.nationalHoliday && row.holidayTypes.contains("Public") { days[row.date] = true }
            }
        }
        return days
    }

    static func parseOPM(_ data: Data) throws -> Days {
        guard let text = String(data: data, encoding: .utf8), text.contains("END:VCALENDAR") else {
            throw URLError(.cannotParseResponse)
        }
        var days = Days()
        for event in text.components(separatedBy: "BEGIN:VEVENT").dropFirst() {
            if event.contains("SUMMARY:Inauguration Day") { continue }
            guard event.contains("END:VEVENT"),
                  let line = event.split(whereSeparator: \.isNewline).first(where: {
                      $0.hasPrefix("DTSTART;VALUE=DATE:") || $0.hasPrefix("DTSTART:")
                  }), let raw = line.split(separator: ":").last, raw.count == 8 else {
                throw URLError(.cannotParseResponse)
            }
            let date = "\(raw.prefix(4))-\(raw.dropFirst(4).prefix(2))-\(raw.suffix(2))"
            guard validDate(date) else { throw URLError(.cannotParseResponse) }
            days[date] = true
        }
        guard !days.isEmpty else { throw URLError(.cannotParseResponse) }
        return days
    }
}
