import Foundation

enum RemainingHistoryRange: String, Codable, CaseIterable, Sendable {
    case oneDay
    case sevenDays

    var duration: TimeInterval {
        switch self {
        case .oneDay: 86_400
        case .sevenDays: 7 * 86_400
        }
    }
}

enum RemainingLimitKind: String, CaseIterable, Hashable, Sendable {
    case fiveHour
    case weekly
}

struct RemainingUsageSample: Codable, Equatable, Identifiable, Sendable {
    let capturedAt: Date
    let fiveHourRemainingPercent: Int?
    let weeklyRemainingPercent: Int?
    let weeklyResetsAt: Int?
    let weeklyCycleStartedAt: Date?

    var id: Date { capturedAt }

    init(
        capturedAt: Date,
        fiveHourRemainingPercent: Int?,
        weeklyRemainingPercent: Int?,
        weeklyResetsAt: Int? = nil,
        weeklyCycleStartedAt: Date? = nil
    ) {
        self.capturedAt = capturedAt
        self.fiveHourRemainingPercent = fiveHourRemainingPercent.map(Self.clamp)
        self.weeklyRemainingPercent = weeklyRemainingPercent.map(Self.clamp)
        self.weeklyResetsAt = weeklyResetsAt
        self.weeklyCycleStartedAt = weeklyCycleStartedAt
    }

    init(snapshot: UsageSnapshot, capturedAt: Date, weeklyCycleStartedAt: Date? = nil) {
        self.init(
            capturedAt: capturedAt,
            fiveHourRemainingPercent: snapshot.fiveHour?.remainingPercent,
            weeklyRemainingPercent: snapshot.weekly?.remainingPercent,
            weeklyResetsAt: snapshot.weekly?.resetsAt,
            weeklyCycleStartedAt: weeklyCycleStartedAt
        )
    }

    func remainingPercent(for kind: RemainingLimitKind) -> Int? {
        switch kind {
        case .fiveHour: fiveHourRemainingPercent
        case .weekly: weeklyRemainingPercent
        }
    }

    private static func clamp(_ value: Int) -> Int {
        max(0, min(100, value))
    }
}

struct RemainingUsageChartPoint: Equatable, Identifiable, Sendable {
    let capturedAt: Date
    let remainingPercent: Int
    let kind: RemainingLimitKind
    let segment: Int

    var id: String {
        "\(kind.rawValue)-\(capturedAt.timeIntervalSince1970)"
    }

    var seriesID: String {
        "\(kind.rawValue)-\(segment)"
    }
}

enum WeeklyZeroProjection: Equatable, Sendable {
    case collectingData
    case noDownwardTrend
    case uncertain
    case unavailable
    case projected(Date)
}

enum WeeklyZeroProjectionFormatting {
    static func shortLabel(
        _ projection: WeeklyZeroProjection,
        resetDate: Date,
        locale: Locale = .current
    ) -> String {
        switch projection {
        case .collectingData:
            AppLocalization.string("Projected 0%: collecting data", locale: locale)
        case .noDownwardTrend:
            AppLocalization.string("Projected 0%: no recent decline", locale: locale)
        case .uncertain:
            AppLocalization.string("Projected 0%: uncertain", locale: locale)
        case .unavailable:
            AppLocalization.string("Projected 0%: unavailable", locale: locale)
        case .projected(let date) where date >= resetDate:
            AppLocalization.string("Projected 0%: after reset", locale: locale)
        case .projected(let date):
            AppLocalization.format(
                "Projected 0%%: %@",
                locale: locale,
                ResetScheduleFormatting.dateTime(date, locale: locale)
            )
        }
    }
}

struct RemainingUsageHistory: Codable, Equatable, Sendable {
    static let retentionInterval: TimeInterval = 7 * 86_400
    static let sampleInterval: TimeInterval = 15 * 60
    static let maximumContinuousGap: TimeInterval = 30 * 60
    private static let forecastLookback: TimeInterval = 48 * 3_600
    private static let forecastHalfLife: TimeInterval = 6 * 3_600
    private static let forecastMaximumGap: TimeInterval = 60 * 60
    private static let forecastRecentWindow: TimeInterval = 6 * 3_600
    private static let forecastQuietDuration: TimeInterval = 5 * 3_600
    private static let forecastMinimumDuration: TimeInterval = 3 * 3_600
    private static let forecastMinimumSampleCount = 8
    private static let forecastMaximumAge: TimeInterval = 30 * 60

    let samples: [RemainingUsageSample]

    static let empty = RemainingUsageHistory(samples: [])

    func recording(_ snapshot: UsageSnapshot, at capturedAt: Date? = nil) -> RemainingUsageHistory {
        let date = capturedAt ?? snapshot.updatedAt
        guard date != .distantPast else { return self }

        let cutoff = date.addingTimeInterval(-Self.retentionInterval)
        let latestAllowedDate = date.addingTimeInterval(Self.sampleInterval)
        var samplesByBucket: [Int64: RemainingUsageSample] = [:]

        for sample in samples where sample.capturedAt >= cutoff && sample.capturedAt <= latestAllowedDate {
            samplesByBucket[Self.bucket(for: sample.capturedAt)] = sample
        }

        samplesByBucket[Self.bucket(for: date)] = RemainingUsageSample(
            snapshot: snapshot,
            capturedAt: date,
            weeklyCycleStartedAt: WeeklyPace.detectedCycleStart(for: snapshot.weekly, at: date, history: self)
        )

        return RemainingUsageHistory(samples: samplesByBucket.values.sorted {
            $0.capturedAt < $1.capturedAt
        })
    }

    func chartPoints(
        in range: RemainingHistoryRange,
        through endDate: Date
    ) -> [RemainingUsageChartPoint] {
        let startDate = endDate.addingTimeInterval(-range.duration)
        let relevantSamples = samples
            .filter { $0.capturedAt >= startDate && $0.capturedAt <= endDate }
            .sorted { $0.capturedAt < $1.capturedAt }

        return RemainingLimitKind.allCases.flatMap { kind in
            chartPoints(for: kind, from: relevantSamples)
        }
    }

    func weeklyZeroProjection(
        for window: RateLimitWindow?,
        through endDate: Date
    ) -> WeeklyZeroProjection {
        guard
            let window,
            window.windowDurationMins == WeeklyPace.durationMinutes,
            let resetDate = window.resetDate,
            let resetsAt = window.resetsAt,
            endDate < resetDate
        else { return .collectingData }
        guard window.remainingPercent > 0 else { return .unavailable }

        let startDate = max(resetDate.addingTimeInterval(-WeeklyPace.duration),
                            endDate.addingTimeInterval(-Self.forecastLookback))
        guard startDate <= endDate else { return .collectingData }
        let observations = weeklyForecastTail(from: startDate, through: endDate, resetsAt: resetsAt)

        guard
            observations.count >= Self.forecastMinimumSampleCount,
            let first = observations.first,
            let last = observations.last,
            last.date.timeIntervalSince(first.date) >= Self.forecastMinimumDuration,
            endDate.timeIntervalSince(last.date) <= Self.forecastMaximumAge
        else { return .collectingData }
        // Snapshot and history are saved separately. Do not anchor a differently
        // recorded history (for example, one that still precedes a reset).
        guard last.percent == window.remainingPercent else { return .uncertain }

        let recent = observations.filter {
            last.date.timeIntervalSince($0.date) <= Self.forecastRecentWindow
        }
        if let recentFirst = recent.first,
           last.date.timeIntervalSince(recentFirst.date) >= Self.forecastQuietDuration,
           let low = recent.map(\.percent).min(), let high = recent.map(\.percent).max(),
           high - low <= 1 {
            return .noDownwardTrend
        }

        let drops = zip(observations, observations.dropFirst()).filter { older, newer in
            older.percent > newer.percent
        }.count
        guard first.percent - last.percent >= 3, drops >= 2 else { return .uncertain }

        guard let slope = Self.weightedSlope(observations, endingAt: last.date) else { return .uncertain }
        guard slope < 0 else { return .noDownwardTrend }
        let secondsToZero = Double(window.remainingPercent) / -slope
        guard secondsToZero.isFinite else { return .unavailable }
        return .projected(endDate.addingTimeInterval(secondsToZero))
    }

    private struct ForecastObservation {
        let date: Date
        let percent: Int
    }

    private func weeklyForecastTail(from start: Date, through end: Date, resetsAt: Int) -> [ForecastObservation] {
        let ordered = samples.filter { (start...end).contains($0.capturedAt) }
            .sorted { $0.capturedAt < $1.capturedAt }
        var tail: [ForecastObservation] = []
        for sample in ordered.reversed() {
            guard let percent = sample.weeklyRemainingPercent,
                  (0...100).contains(percent),
                  sample.weeklyResetsAt == nil || sample.weeklyResetsAt == resetsAt else { break }
            if let newer = tail.last {
                let gap = newer.date.timeIntervalSince(sample.capturedAt)
                if gap == 0 { continue }
                // A material upward step is a boundary even in legacy records.
                if gap > Self.forecastMaximumGap || newer.percent - percent >= 2 { break }
            }
            tail.append(ForecastObservation(date: sample.capturedAt, percent: percent))
        }
        return tail.reversed()
    }

    private static func weightedSlope(_ observations: [ForecastObservation], endingAt end: Date) -> Double? {
        let lastIndex = observations.count - 1
        let rows = observations.indices.map { index in
            let observation = observations[index]
            let time = observation.date.timeIntervalSince(end)
            let left = observations[max(0, index - 1)].date
            let right = observations[min(lastIndex, index + 1)].date
            // Half the interval to each neighbor, with exponential age decay.
            let weight = right.timeIntervalSince(left) / 2 * exp2(time / forecastHalfLife)
            return (time: time, level: Double(observation.percent), weight: weight)
        }
        let weightSum = rows.reduce(0) { $0 + $1.weight }
        guard weightSum > 0 else { return nil }
        let meanTime = rows.reduce(0) { $0 + $1.weight * $1.time } / weightSum
        let meanLevel = rows.reduce(0) { $0 + $1.weight * $1.level } / weightSum
        let covariance = rows.reduce(0) { $0 + $1.weight * ($1.time - meanTime) * ($1.level - meanLevel) }
        let variance = rows.reduce(0) { $0 + $1.weight * pow($1.time - meanTime, 2) }
        return variance > 0 ? covariance / variance : nil
    }

    private func chartPoints(
        for kind: RemainingLimitKind,
        from samples: [RemainingUsageSample]
    ) -> [RemainingUsageChartPoint] {
        var points: [RemainingUsageChartPoint] = []
        var previousSample: RemainingUsageSample?
        var segment = 0

        for sample in samples {
            guard let remainingPercent = sample.remainingPercent(for: kind) else {
                previousSample = nil
                continue
            }

            if let previousSample {
                let hasLongGap = sample.capturedAt.timeIntervalSince(previousSample.capturedAt)
                    > Self.maximumContinuousGap
                if hasLongGap {
                    segment += 1
                }
            } else if !points.isEmpty {
                segment += 1
            }

            points.append(RemainingUsageChartPoint(
                capturedAt: sample.capturedAt,
                remainingPercent: remainingPercent,
                kind: kind,
                segment: segment
            ))
            previousSample = sample
        }

        return points
    }

    private static func bucket(for date: Date) -> Int64 {
        Int64(floor(date.timeIntervalSince1970 / sampleInterval))
    }
}

enum SharedRemainingUsageHistoryStore {
    static var historyURL: URL? {
        guard let appGroup = WidgetConstants.appGroup else { return nil }
        return FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent(WidgetConstants.remainingHistoryFileName, isDirectory: false)
    }

    static func load() -> RemainingUsageHistory {
        guard
            let historyURL,
            let data = try? Data(contentsOf: historyURL),
            let history = try? JSONDecoder().decode(RemainingUsageHistory.self, from: data)
        else { return .empty }
        return history
    }

    @discardableResult
    static func record(_ snapshot: UsageSnapshot) throws -> RemainingUsageHistory {
        let history = load().recording(snapshot)
        try save(history)
        return history
    }

    static func save(_ history: RemainingUsageHistory) throws {
        guard let historyURL else {
            throw SharedUsageStore.StoreError.appGroupUnavailable
        }
        let data = try JSONEncoder().encode(history)
        try data.write(to: historyURL, options: .atomic)
    }
}
