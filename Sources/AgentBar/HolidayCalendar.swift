import Foundation
import Observation

@MainActor
@Observable
final class HolidayCalendar {
    struct Settings: Codable, Equatable {
        var enabled = false
        var country = "CN"
        var makeup = true
    }

    private static let settingsKey = "quotaHolidaySettings"
    private let defaults: UserDefaults
    private let store: HolidayStore
    private(set) var task: Task<Void, Never>?
    private var nextRefresh = Date.distantPast
    private var earliestYear: Int?
    private var requestedYears: ClosedRange<Int>?
    private var calendar = HolidayStore.CalendarData()
    var onChange: (() -> Void)?
    private(set) var countries = ["CN": "China", "US": "United States"]
    private(set) var days: HolidayStore.Days = [:] {
        didSet {
            if days != oldValue { onChange?() }
        }
    }
    private(set) var status: String?
    var settings: Settings {
        didSet {
            guard settings != oldValue else { return }
            defaults.set(try? JSONEncoder().encode(settings), forKey: Self.settingsKey)
            if settings.country != oldValue.country || !settings.enabled {
                task?.cancel()
                requestedYears = nil
                calendar = .init()
                status = nil
            }
            applyCalendar()
            refresh()
        }
    }

    init(defaults: UserDefaults, store: HolidayStore = HolidayStore()) {
        self.defaults = defaults
        self.store = store
        let saved = defaults.data(forKey: Self.settingsKey).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) }
        settings = saved.flatMap { HolidayStore.isCountryCode($0.country) ? $0 : nil } ?? Settings()
    }

    func loadCountries() async {
        for cachedOnly in [true, false] {
            let names = await store.countries(cachedOnly: cachedOnly)
            guard !Task.isCancelled else { return }
            countries.merge(names) { _, new in new }
        }
    }

    private func applyCalendar() {
        days = settings.makeup ? calendar.days : calendar.days.filter { $0.value }
    }

    func refresh(from earliest: Date? = nil, now: Date = Date()) {
        let gregorian = Calendar(identifier: .gregorian)
        let year = gregorian.component(.year, from: now)
        if let earliest {
            earliestYear = min(earliestYear ?? year, gregorian.component(.year, from: earliest))
        }
        guard settings.enabled else { return }
        let years = max(1970, min(earliestYear ?? year, year - 1))...(year + 1)
        guard requestedYears != years || now >= nextRefresh else { return }
        requestedYears = years
        nextRefresh = .distantFuture
        task?.cancel()
        status = "Updating holidays…"
        task = Task { [weak self, store, country = settings.country] in
            for cachedOnly in [true, false] {
                let data = await store.calendar(country: country, years: years, cachedOnly: cachedOnly)
                guard let self, !Task.isCancelled else { return }
                if !cachedOnly || !data.days.isEmpty {
                    self.calendar = data
                    self.applyCalendar()
                }
                guard !cachedOnly else { continue }
                let retry = data.stale || !data.missingYears.isEmpty
                self.nextRefresh = now.addingTimeInterval(retry ? 3600 : 86_400)
                if data.missingYears.contains(year) {
                    self.status = "Holidays unavailable for \(year). Using weekly hours for that year."
                } else if data.stale {
                    self.status = "Using cached holidays. Will retry automatically."
                } else if data.missingYears.contains(year + 1) {
                    self.status = "Holidays for \(year + 1) are not available yet. Will retry automatically."
                } else {
                    self.status = nil
                }
            }
        }
    }
}
