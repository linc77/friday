#if os(iOS)
import Foundation
import HealthKit

/// Local, read-only access. This is independent of the optional daily summaries in HealthSync.
actor HRVHealthStore {
    static let shared = HRVHealthStore()

    enum State {
        case loading, unsupported, rmssdUnavailable, needsAccess, empty, failed
        case ready(HRVDay)
    }

    private let store = HKHealthStore()
    nonisolated static let types: [HKQuantityType] = {
        #if compiler(>=6.4)
        if #available(iOS 27, *) { return [HKQuantityType(.heartRateVariabilityRMSSD)] }
        #endif
        return []
    }()

    func requestAccess() async throws {
        guard !Self.types.isEmpty else { return }
        try await store.requestAuthorization(toShare: [], read: Set(Self.types))
    }

    private static func reading(_ sample: HKQuantitySample) -> HRVReading? {
        guard Self.types.contains(sample.quantityType),
              sample.metadata?[HKMetadataKeyWasUserEntered] as? Bool != true else { return nil }
        let revision = sample.sourceRevision
        return HRVReading(
            id: sample.uuid, date: sample.endDate,
            milliseconds: sample.quantity.doubleValue(for: .secondUnit(with: .milli)),
            metric: .rmssd,
            sourceID: revision.source.bundleIdentifier + "/" + (revision.productType ?? ""),
            sourceName: revision.source.name
        )
    }

    func observe(update: @MainActor (State) -> Void) async {
        guard HKHealthStore.isHealthDataAvailable() else { return await update(.unsupported) }
        guard !Self.types.isEmpty else { return await update(.rmssdUnavailable) }
        do {
            let status = try await store.statusForAuthorizationRequest(toShare: [], read: Set(Self.types))
            try Task.checkCancellation()
            guard status == .unnecessary else { return await update(.needsAccess) }

            // Include yesterday's left edge, its 28 prior days and the full ±90 minute window.
            let start = Calendar.current.date(byAdding: .day, value: -(HRVAnalysis.historyDays + 2), to: Date())
            let predicate = HKQuery.predicateForSamples(withStart: start, end: nil)
            let query = HKAnchoredObjectQueryDescriptor(predicates: Self.types.map {
                .quantitySample(type: $0, predicate: predicate)
            }, anchor: nil)
            var readings: [UUID: HRVReading] = [:]
            for try await result in query.results(for: store) {
                try Task.checkCancellation()
                for sample in result.addedSamples {
                    readings[sample.uuid] = Self.reading(sample)
                }
                for deleted in result.deletedObjects { readings.removeValue(forKey: deleted.uuid) }
                // HealthKit deliberately gives the same empty result for denied reads and missing data.
                let now = Date()
                let snapshot = HRVAnalysis(Array(readings.values), now: now).map { HRVDay(analysis: $0, now: now) }
                try Task.checkCancellation()
                await update(snapshot.map(State.ready) ?? .empty)
            }
        } catch {
            if !Task.isCancelled { await update(.failed) }
        }
    }

    func requestWorkouts() async throws {
        try await store.requestAuthorization(toShare: [], read: [HKObjectType.workoutType()])
    }

    /// Observe workout edits separately. This permission alone never adds workouts to a model request.
    func observeWorkouts(update: @MainActor ([Date]) -> Void) async throws {
        let start = Date().addingTimeInterval(-86400 - 1800)
        let query = HKAnchoredObjectQueryDescriptor(predicates: [
            .workout(HKQuery.predicateForSamples(withStart: start, end: nil))
        ], anchor: nil)
        var ends: [UUID: Date] = [:]
        for try await result in query.results(for: store) {
            try Task.checkCancellation()
            for workout in result.addedSamples { ends[workout.uuid] = workout.endDate }
            for deleted in result.deletedObjects { ends.removeValue(forKey: deleted.uuid) }
            await update(Array(ends.values))
        }
    }

    func recovering(at now: Date) async throws -> Bool {
        let predicate = HKQuery.predicateForSamples(withStart: now.addingTimeInterval(-1800), end: now)
        let workouts = try await HKSampleQueryDescriptor(predicates: [.workout(predicate)], sortDescriptors: []).result(for: store)
        return workouts.contains { (0..<1800).contains(now.timeIntervalSince($0.endDate)) }
    }

    func requestContext() async throws {
        try await store.requestAuthorization(toShare: [], read: [HKQuantityType(.heartRate), HKQuantityType(.restingHeartRate),
            HKCategoryType(.sleepAnalysis), HKQuantityType(.appleExerciseTime), HKObjectType.workoutType()])
    }

    func snapshot(now: Date) async throws -> HRVAnalysis? {
        guard !Self.types.isEmpty else { return nil }
        let start = Calendar.current.date(byAdding: .day, value: -(HRVAnalysis.historyDays + 1), to: now)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: now)
        let query = HKSampleQueryDescriptor(predicates: Self.types.map {
            .quantitySample(type: $0, predicate: predicate)
        }, sortDescriptors: [])
        let readings = try await query.result(for: store).compactMap(Self.reading)
        return HRVAnalysis(readings, now: now)
    }

    func insight(kind: HealthInsight.Kind, analysis: HRVAnalysis, records: [HealthInsight.CheckIn], now: Date, includeContext: Bool) async throws -> HealthInsight {
        let calendar = Calendar(identifier: .gregorian)
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -6, to: today)!
        var heart: Int?, activity: String?
        var sleep: [(Date, Date)] = []
        var resting: [String: Double] = [:], exercise: [String: Double] = [:]
        if includeContext {
            let bpm = HKUnit.count().unitDivided(by: .minute())
            let since = now.addingTimeInterval(-1800)
            let predicate = HKQuery.predicateForSamples(withStart: since, end: now)
            let workouts = try await HKSampleQueryDescriptor(predicates: [.workout(predicate)], sortDescriptors: [], limit: 1).result(for: store)
            let pulse = try await HKSampleQueryDescriptor(predicates: [.quantitySample(type: HKQuantityType(.heartRate), predicate: predicate)],
                                                          sortDescriptors: [SortDescriptor(\HKQuantitySample.endDate, order: .reverse)]).result(for: store)
            let recent = pulse.filter { $0.endDate <= now && $0.endDate >= now.addingTimeInterval(-900) && $0.metadata?[HKMetadataKeyWasUserEntered] as? Bool != true }
            if let sample = recent.first { heart = Int(sample.quantity.doubleValue(for: bpm).rounded()) }
            sleep = try await HealthSync.shared.sleeps(start: start.addingTimeInterval(-43200), end: now)
            resting = try await HealthSync.shared.dailyQuantity(.restingHeartRate, unit: bpm, average: true, start: start, end: now, calendar: calendar)
            exercise = try await HealthSync.shared.dailyQuantity(.appleExerciseTime, unit: .minute(), start: start, end: now, calendar: calendar)
            if sleep.contains(where: { $0.1 >= since }) { activity = "sleep" }
            else if !workouts.isEmpty || recent.contains(where: {
                ($0.metadata?[HKMetadataKeyHeartRateMotionContext] as? NSNumber)?.intValue == HKHeartRateMotionContext.active.rawValue
            }) { activity = "exercise" }
        }
        var days: [HealthInsight.Day] = []
        for offset in 0...6 {
            let day = calendar.date(byAdding: .day, value: offset, to: start)!
            let key = HealthSync.dateKey(day, calendar: calendar)
            let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day)!
            let prior = calendar.date(byAdding: .day, value: -1, to: noon)!
            var entry = HealthInsight.Day(date: key)
            entry.sleepMinutes = healthIntervalMinutes(sleep, within: (prior, min(now, noon))).map { Int($0.rounded()) }
            entry.restingBPM = resting[key].map { Int($0.rounded()) }
            entry.exerciseMinutes = exercise[key].map { Int($0.rounded()) }
            let values = analysis.lastWeek.filter { calendar.isDate($0.date, inSameDayAs: day) }.map(\.milliseconds).sorted()
            entry.samples = values.count
            if !values.isEmpty {
                entry.medianHRV = ((values[values.count / 2] + values[(values.count - 1) / 2]) * 5).rounded() / 10
            }
            let responses = records.filter { $0.backfilledAt == nil && $0.feeling != .exercise && calendar.isDate($0.at, inSameDayAs: day) }
            entry.checkIns = responses.count
            entry.feltStress = responses.filter { $0.feeling == .stressed || $0.feeling == .someStress }.count
            days.append(entry)
        }
        return HealthInsight(kind: kind, analysis: analysis, now: now, records: records, days: days, recentBPM: heart, activity: activity)
    }
}
#endif
