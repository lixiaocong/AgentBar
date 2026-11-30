import Foundation

struct QuotaHistoryTimeline {
    let domain: ClosedRange<Date>
    let days: [DateInterval]
    let calendar: Calendar

    init(start: Date, end: Date, calendar: Calendar = .autoupdatingCurrent) {
        self.calendar = calendar
        let end = max(end, start.addingTimeInterval(1))
        domain = start...end

        var days: [DateInterval] = []
        var cursor = start
        while cursor < end, let day = calendar.dateInterval(of: .day, for: cursor), day.end > cursor {
            days.append(day)
            cursor = day.end
        }
        self.days = days
    }

    var duration: TimeInterval { domain.upperBound.timeIntervalSince(domain.lowerBound) }

    func fraction(at date: Date) -> Double {
        min(1, max(0, date.timeIntervalSince(domain.lowerBound) / duration))
    }

    func ticks(width: CGFloat) -> [Date] {
        let start = domain.lowerBound
        let end = domain.upperBound
        if duration <= 2 * 86_400 {
            let intervals = width < 500 ? 2 : 4
            return (0...intervals).map { start.addingTimeInterval(duration * Double($0) / Double(intervals)) }
        }

        var ticks = [start]
        var lastX: CGFloat = 0
        let spacing: CGFloat = duration > 300 * 86_400 ? 90 : 65
        for day in days.dropFirst() {
            if calendar.isDate(day.start, inSameDayAs: end) { continue }
            let x = fraction(at: day.start) * width
            if x - lastX >= spacing && width - x >= spacing {
                ticks.append(day.start)
                lastX = x
            }
        }
        return ticks + [end]
    }

    func tickLabel(_ date: Date) -> String {
        if duration < 120 {
            return date.formatted(.dateTime.hour().minute().second())
        }
        if duration <= 2 * 86_400 {
            return date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        }
        let label = duration > 300 * 86_400
            ? date.formatted(.dateTime.year().month(.defaultDigits).day())
            : date.formatted(.dateTime.month(.defaultDigits).day())
        if date == domain.upperBound {
            return label + "\n" + date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        }
        return label
    }
}

struct QuotaHistoryChartSegment: Identifiable {
    let id: Int
    let samples: [QuotaHistorySample]

    static func segments(from samples: [QuotaHistorySample]) -> [Self] {
        var result: [Self] = []
        var run: [QuotaHistorySample] = []
        func finishRun() {
            guard !run.isEmpty else { return }
            result.append(Self(id: result.count, samples: run))
            run.removeAll(keepingCapacity: true)
        }

        for sample in samples {
            guard !sample.isUnlimited, sample.remainingPercent != nil else {
                finishRun()
                continue
            }
            if sample.eventKind == .reset { finishRun() }
            run.append(sample)
        }
        finishRun()
        return result
    }
}

enum QuotaHistoryChartSmoother {
    static let missingDataThreshold: TimeInterval = 40 * 60
    static let maximumTransitionDuration: TimeInterval = 5 * 60

    static func samples(from samples: [QuotaHistorySample]) -> [QuotaHistorySample] {
        guard samples.count > 1 else { return samples }

        var result = [samples[0]]
        result.reserveCapacity(samples.count * 2)

        for sample in samples.dropFirst() {
            guard let previous = result.last else { continue }
            let gap = sample.sampledAt.timeIntervalSince(previous.sampledAt)

            if gap > missingDataThreshold, sample.eventKind != .reset,
               !previous.isUnlimited, !sample.isUnlimited,
               previous.usedBasisPoints != sample.usedBasisPoints {
                let transitionDuration = min(maximumTransitionDuration, gap * 0.1)
                let transitionStart = sample.sampledAt.addingTimeInterval(-transitionDuration)
                result.append(previous.carryingForward(to: transitionStart))
            }

            result.append(sample)
        }

        return result
    }
}
