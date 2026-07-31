import Foundation
import HealthKit
import SwiftUI

private enum HealthKitExportError: Error {
    case missingWorkout
}

private struct ReadinessSignal {
    let comparison: String
    let normalizedDifference: Double
}

private func isAsleepSample(_ sample: HKCategorySample) -> Bool {
    sample.value == HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue ||
    sample.value == HKCategoryValueSleepAnalysis.asleepCore.rawValue ||
    sample.value == HKCategoryValueSleepAnalysis.asleepDeep.rawValue ||
    sample.value == HKCategoryValueSleepAnalysis.asleepREM.rawValue
}

private func mergedSleepHours(_ samples: [HKCategorySample]) -> Double {
    let intervals = samples
        .map { ($0.startDate, $0.endDate) }
        .sorted { $0.0 < $1.0 }
    guard var current = intervals.first else { return 0 }

    var total: TimeInterval = 0
    for interval in intervals.dropFirst() {
        if interval.0 <= current.1 {
            current.1 = max(current.1, interval.1)
        } else {
            total += current.1.timeIntervalSince(current.0)
            current = interval
        }
    }
    total += current.1.timeIntervalSince(current.0)
    return total / 3600
}

@MainActor
final class HealthKitManager: ObservableObject {
    @Published private(set) var authorizationMessage = "Connect Apple Health to see today's recovery signals."
    @Published private(set) var steps: Double?
    @Published private(set) var activeEnergy: Double?
    @Published private(set) var sleepHours: Double?
    @Published private(set) var restingHeartRate: Double?
    @Published private(set) var hrv: Double?
    @Published private(set) var weight: Double?
    @Published private(set) var sleepBaseline: Double?
    @Published private(set) var restingHeartRateBaseline: Double?
    @Published private(set) var hrvBaseline: Double?
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastUpdated: Date?

    private let store = HKHealthStore()

    var stepsText: String {
        formatNumber(steps, fallback: "--")
    }

    var activeEnergyText: String {
        guard let activeEnergy else { return "--" }
        return "\(Int(activeEnergy.rounded())) kcal"
    }

    var sleepText: String {
        guard let sleepHours else { return "--" }
        return String(format: "%.1f hr", sleepHours)
    }

    var restingHeartRateText: String {
        guard let restingHeartRate else { return "--" }
        return "\(Int(restingHeartRate.rounded())) bpm"
    }

    var hrvText: String {
        guard let hrv else { return "--" }
        return "\(Int(hrv.rounded())) ms"
    }

    var weightText: String {
        guard let weight else { return "--" }
        return String(format: "%.1f lb", weight)
    }

    var readinessScore: Double? {
        let signals = readinessSignals
        guard signals.count >= 2 else { return nil }

        let averageDifference = signals.reduce(0) { $0 + $1.normalizedDifference } / Double(signals.count)
        return min(max(0.5 + (averageDifference * 0.35), 0), 1)
    }

    var readinessScoreText: String {
        guard let readinessScore else { return "—" }
        let score = Int((readinessScore * 100).rounded())
        return "\(score)"
    }

    var readinessColor: Color {
        guard let readinessScore else { return .secondary }
        switch readinessScore {
        case 0.68...:
            return .green
        case 0.45..<0.68:
            return .blue
        default:
            return .orange
        }
    }

    var recoveryGuidance: String {
        guard let readinessScore else {
            return "More recovery data is needed before suggesting training intensity. Wear your Apple Watch overnight and allow access to sleep, resting heart rate, and HRV."
        }

        if readinessScore >= 0.68 {
            return "Good day to train hard. Keep the warm-up honest and use your first working sets to confirm the signal."
        }

        if readinessScore >= 0.45 {
            return "Normal training day. Push if the bar speed is there, but keep a little room for recovery."
        }

        return "Recovery looks compressed. Consider reducing volume, keeping intensity controlled, or making today a technique-focused session."
    }

    var readinessTitle: String {
        guard let readinessScore else { return "More Data Needed" }
        switch readinessScore {
        case 0.68...:
            return "Green Light"
        case 0.45..<0.68:
            return "Train Smart"
        default:
            return "Recovery Bias"
        }
    }

    var readinessConfidenceText: String {
        switch readinessSignals.count {
        case 3:
            return "High confidence · 3 of 3 recovery signals"
        case 2:
            return "Moderate confidence · 2 of 3 recovery signals"
        default:
            return "Not scored · \(readinessSignals.count) of 3 recovery signals"
        }
    }

    var readinessExplanation: String {
        let signals = readinessSignals
        guard !signals.isEmpty else {
            return "The score needs at least two current signals with personal baselines. Baselines use your prior 14 days of sleep and 28 days of heart data."
        }

        let comparisons = signals.map(\.comparison).joined(separator: " · ")
        let prefix = signals.count >= 2 ? "Compared with your personal baselines" : "One usable comparison so far"
        return "\(prefix): \(comparisons)."
    }

    var lastUpdatedText: String {
        guard let lastUpdated else { return "Not synced yet" }

        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return "Updated \(formatter.localizedString(for: lastUpdated, relativeTo: Date()))"
    }

    func requestAuthorizationAndRefresh() async {
        guard HKHealthStore.isHealthDataAvailable() else {
            authorizationMessage = "Apple Health is not available on this device."
            return
        }

        do {
            try await store.requestAuthorization(toShare: shareTypes, read: healthTypes)
            authorizationMessage = "Apple Health connected. Pull to refresh after new data syncs."
            await refresh()
        } catch {
            authorizationMessage = "Health access was not granted. Open Settings to allow Bechtel Fitness to read Health data."
        }
    }

    func exportWorkout(_ session: WorkoutSession) async throws {
        try await exportStrengthWorkout(
            name: session.name,
            startedAt: session.startedAt,
            endedAt: session.endedAt ?? Date(),
            totalVolume: session.totalVolume,
            completedSets: session.completedSetCount
        )
        session.healthKitExportedAt = Date()
    }

    func exportWorkout(_ session: WorkoutLoggedSession, startedAt: Date, endedAt: Date = Date()) async throws {
        let completedSets = session.exercises.reduce(0) { total, exercise in
            total + exercise.sets.filter { $0.skipped != true }.count
        }

        try await exportStrengthWorkout(
            name: session.dayName ?? "Strength Workout",
            startedAt: startedAt,
            endedAt: endedAt,
            totalVolume: session.totalVolume,
            completedSets: completedSets
        )
    }

    private func exportStrengthWorkout(
        name: String,
        startedAt start: Date,
        endedAt end: Date,
        totalVolume: Double,
        completedSets: Int
    ) async throws {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        try await store.requestAuthorization(toShare: shareTypes, read: healthTypes)

        let minutes = max(end.timeIntervalSince(start) / 60, 1)
        let estimatedCalories = max(45, minutes * 5.5)
        let energy = HKQuantity(unit: .kilocalorie(), doubleValue: estimatedCalories)
        let metadata: [String: Any] = [
            "BechtelFitnessTotalVolumeLbs": totalVolume,
            "BechtelFitnessCompletedSets": completedSets,
            "BechtelFitnessWorkoutName": name
        ]

        let configuration = HKWorkoutConfiguration()
        configuration.activityType = .traditionalStrengthTraining

        let builder = HKWorkoutBuilder(healthStore: store, configuration: configuration, device: .local())
        try await builder.beginCollection(at: start)

        if let energyType = HKObjectType.quantityType(forIdentifier: .activeEnergyBurned) {
            let energySample = HKQuantitySample(type: energyType, quantity: energy, start: start, end: end)
            try await builder.addSamples([energySample])
        }

        try await builder.addMetadata(metadata)
        try await builder.endCollection(at: end)
        _ = try await finishWorkout(using: builder)
    }

    func refresh() async {
        isRefreshing = true
        defer {
            isRefreshing = false
            lastUpdated = Date()
        }

        let now = Date()
        let startOfToday = Calendar.current.startOfDay(for: now)
        let baselineStart = Calendar.current.date(byAdding: .day, value: -28, to: startOfToday) ?? startOfToday
        let recentSignalStart = Calendar.current.date(byAdding: .day, value: -3, to: now)

        async let stepsValue = quantitySum(.stepCount, unit: .count(), start: startOfToday)
        async let energyValue = quantitySum(.activeEnergyBurned, unit: .kilocalorie(), start: startOfToday)
        async let sleepValue = sleepSinceYesterday()
        async let restingHeartRateValue = latestQuantity(.restingHeartRate, unit: HKUnit.count().unitDivided(by: .minute()), start: recentSignalStart)
        async let hrvValue = latestQuantity(.heartRateVariabilitySDNN, unit: .secondUnit(with: .milli), start: recentSignalStart)
        async let weightValue = latestQuantity(.bodyMass, unit: .pound())
        async let sleepBaselineValue = averageSleep(days: 14, endingAt: startOfToday)
        async let restingHeartRateBaselineValue = quantityAverage(
            .restingHeartRate,
            unit: HKUnit.count().unitDivided(by: .minute()),
            start: baselineStart,
            end: startOfToday
        )
        async let hrvBaselineValue = quantityAverage(
            .heartRateVariabilitySDNN,
            unit: .secondUnit(with: .milli),
            start: baselineStart,
            end: startOfToday
        )

        steps = await stepsValue
        activeEnergy = await energyValue
        sleepHours = await sleepValue
        restingHeartRate = await restingHeartRateValue
        hrv = await hrvValue
        weight = await weightValue
        sleepBaseline = await sleepBaselineValue
        restingHeartRateBaseline = await restingHeartRateBaselineValue
        hrvBaseline = await hrvBaselineValue
    }

    private var healthTypes: Set<HKObjectType> {
        var types: Set<HKObjectType> = []

        [
            HKQuantityTypeIdentifier.stepCount,
            .activeEnergyBurned,
            .restingHeartRate,
            .heartRateVariabilitySDNN,
            .bodyMass
        ].forEach { identifier in
            if let type = HKObjectType.quantityType(forIdentifier: identifier) {
                types.insert(type)
            }
        }

        if let sleepType = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) {
            types.insert(sleepType)
        }

        return types
    }

    private var shareTypes: Set<HKSampleType> {
        var types: Set<HKSampleType> = [HKObjectType.workoutType()]
        if let energyType = HKObjectType.quantityType(forIdentifier: .activeEnergyBurned) {
            types.insert(energyType)
        }
        return types
    }

    private func finishWorkout(using builder: HKWorkoutBuilder) async throws -> HKWorkout {
        try await withCheckedThrowingContinuation { continuation in
            builder.finishWorkout { workout, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let workout {
                    continuation.resume(returning: workout)
                } else {
                    continuation.resume(throwing: HealthKitExportError.missingWorkout)
                }
            }
        }
    }

    private func quantitySum(_ identifier: HKQuantityTypeIdentifier, unit: HKUnit, start: Date) async -> Double? {
        guard let type = HKObjectType.quantityType(forIdentifier: identifier) else { return nil }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: Date(), options: .strictStartDate)

        return await withCheckedContinuation { continuation in
            let query = HKStatisticsQuery(quantityType: type, quantitySamplePredicate: predicate, options: .cumulativeSum) { _, stats, _ in
                continuation.resume(returning: stats?.sumQuantity()?.doubleValue(for: unit))
            }
            store.execute(query)
        }
    }

    private func latestQuantity(_ identifier: HKQuantityTypeIdentifier, unit: HKUnit, start: Date? = nil) async -> Double? {
        guard let type = HKObjectType.quantityType(forIdentifier: identifier) else { return nil }
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)
        let predicate = start.map {
            HKQuery.predicateForSamples(withStart: $0, end: Date(), options: .strictStartDate)
        }

        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(sampleType: type, predicate: predicate, limit: 1, sortDescriptors: [sort]) { _, samples, _ in
                let sample = samples?.first as? HKQuantitySample
                continuation.resume(returning: sample?.quantity.doubleValue(for: unit))
            }
            store.execute(query)
        }
    }

    private func quantityAverage(
        _ identifier: HKQuantityTypeIdentifier,
        unit: HKUnit,
        start: Date,
        end: Date
    ) async -> Double? {
        guard let type = HKObjectType.quantityType(forIdentifier: identifier) else { return nil }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)

        return await withCheckedContinuation { continuation in
            let query = HKStatisticsQuery(quantityType: type, quantitySamplePredicate: predicate, options: .discreteAverage) { _, stats, _ in
                continuation.resume(returning: stats?.averageQuantity()?.doubleValue(for: unit))
            }
            store.execute(query)
        }
    }

    private func sleepSinceYesterday() async -> Double? {
        guard let type = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else { return nil }
        let start = Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()
        let predicate = HKQuery.predicateForSamples(withStart: start, end: Date(), options: .strictStartDate)

        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(sampleType: type, predicate: predicate, limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, samples, _ in
                let asleepSamples = (samples as? [HKCategorySample])?.filter(isAsleepSample) ?? []
                let total = mergedSleepHours(asleepSamples)

                continuation.resume(returning: total > 0 ? total : nil)
            }
            store.execute(query)
        }
    }

    private func averageSleep(days: Int, endingAt end: Date) async -> Double? {
        guard let type = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else { return nil }
        let start = Calendar.current.date(byAdding: .day, value: -days, to: end) ?? end
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)

        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(sampleType: type, predicate: predicate, limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, samples, _ in
                let asleepSamples = (samples as? [HKCategorySample])?.filter(isAsleepSample) ?? []
                let samplesByNight = Dictionary(grouping: asleepSamples) {
                    Calendar.current.startOfDay(for: $0.endDate)
                }
                let nightlyHours = samplesByNight.values.map { mergedSleepHours($0) }.filter { $0 > 0 }
                let average = nightlyHours.isEmpty ? nil : nightlyHours.reduce(0, +) / Double(nightlyHours.count)
                continuation.resume(returning: average)
            }
            store.execute(query)
        }
    }

    private var readinessSignals: [ReadinessSignal] {
        var signals: [ReadinessSignal] = []

        if let sleepHours, let sleepBaseline, sleepBaseline > 0 {
            signals.append(
                ReadinessSignal(
                    comparison: String(format: "sleep %.1f vs %.1f hr", sleepHours, sleepBaseline),
                    normalizedDifference: normalizedDifference(sleepHours - sleepBaseline, scale: sleepBaseline * 0.2)
                )
            )
        }

        if let restingHeartRate, let restingHeartRateBaseline, restingHeartRateBaseline > 0 {
            signals.append(
                ReadinessSignal(
                    comparison: String(format: "resting HR %.0f vs %.0f bpm", restingHeartRate, restingHeartRateBaseline),
                    normalizedDifference: normalizedDifference(restingHeartRateBaseline - restingHeartRate, scale: restingHeartRateBaseline * 0.12)
                )
            )
        }

        if let hrv, let hrvBaseline, hrvBaseline > 0 {
            signals.append(
                ReadinessSignal(
                    comparison: String(format: "HRV %.0f vs %.0f ms", hrv, hrvBaseline),
                    normalizedDifference: normalizedDifference(hrv - hrvBaseline, scale: hrvBaseline * 0.25)
                )
            )
        }

        return signals
    }

    private func normalizedDifference(_ difference: Double, scale: Double) -> Double {
        guard scale > 0 else { return 0 }
        return min(max(difference / scale, -1), 1)
    }

    private func formatNumber(_ value: Double?, fallback: String) -> String {
        guard let value else { return fallback }
        return NumberFormatter.localizedString(from: NSNumber(value: Int(value.rounded())), number: .decimal)
    }
}
