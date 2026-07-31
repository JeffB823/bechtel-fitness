import SwiftUI
import Charts
import PhotosUI
import UIKit
import UserNotifications
import Vision

struct WorkoutEngineSnapshot: Codable, Equatable {
    var screen: String?
    var settings: WorkoutEngineSettings
    var logs: [String: [WorkoutLoggedSession]]
    var phases: [WorkoutPhase]
    var crossfitWeek: CrossfitWeek?
    var crossfitLogs: [String: CrossfitDayLog]?

    var currentPhase: WorkoutPhase? {
        phases.first(where: { $0.id == settings.currentPhase }) ?? phases.first
    }

    var currentDay: WorkoutDay? {
        guard let phase = currentPhase else { return nil }
        if phase.days.indices.contains(settings.currentDayIndex) {
            return phase.days[settings.currentDayIndex]
        }
        return phase.days.first
    }

    var recommendedDay: WorkoutDay? {
        guard let phase = currentPhase,
              let index = recommendedDayIndex(),
              phase.days.indices.contains(index)
        else {
            return currentDay
        }
        return phase.days[index]
    }

    var sessions: [FlattenedWorkoutSession] {
        logs.flatMap { date, values in
            values.enumerated().map { index, value in
                FlattenedWorkoutSession(date: date, sessionIndex: index, session: value)
            }
        }
        .sorted { lhs, rhs in
            let left = lhs.session.completedAt ?? lhs.date
            let right = rhs.session.completedAt ?? rhs.date
            if left != right { return left > right }
            return lhs.sessionIndex > rhs.sessionIndex
        }
    }

    var totalSessions: Int {
        sessions.count
    }

    var crossfitCompletedCount: Int {
        (crossfitWeek?.days ?? []).filter { crossfitLogs?[$0.day]?.done == true }.count
    }

    var recentSessions: [FlattenedWorkoutSession] {
        Array(sessions.prefix(10))
    }

    func weekContext(now: Date = .now) -> WorkoutWeekContext {
        let startDate = settings.startDateValue ?? now
        let elapsedDays = max(0, Calendar.current.dateComponents([.day], from: startDate.startOfDayValue, to: now.startOfDayValue).day ?? 0)
        let weekNumber = max(1, (elapsedDays / 7) + 1)
        let phaseWeek = max(1, weekNumber - ((settings.currentPhase - 1) * 9))
        return WorkoutWeekContext(
            weekNumber: weekNumber,
            phaseWeek: phaseWeek,
            progress: min(Double(min(phaseWeek, 8)) / 8.0, 1.0),
            isDeload: phaseWeek == 9
        )
    }

    func currentProgramWeekStart(now: Date = .now) -> Date {
        let startDate = settings.startDateValue ?? now
        let elapsedDays = max(0, Calendar.current.dateComponents([.day], from: startDate.startOfDayValue, to: now.startOfDayValue).day ?? 0)
        let weekOffset = elapsedDays / 7
        return Calendar.current.date(byAdding: .day, value: weekOffset * 7, to: startDate.startOfDayValue) ?? now.startOfDayValue
    }

    func completedDayNumbersForCurrentProgramWeek(now: Date = .now) -> Set<Int> {
        let weekStart = currentProgramWeekStart(now: now)
        let weekEnd = Calendar.current.date(byAdding: .day, value: 7, to: weekStart) ?? now.startOfDayValue
        let startKey = dateKey(for: weekStart)
        let endKey = dateKey(for: weekEnd)

        return Set(
            sessions.compactMap { item in
                guard let dayNumber = item.session.dayNum else { return nil }
                if let loggedPhase = item.session.phase, loggedPhase != settings.currentPhase {
                    return nil
                }

                let completedKey = item.session.completedDateKey ?? item.date
                guard completedKey >= startKey && completedKey < endKey else { return nil }
                return dayNumber
            }
        )
    }

    func recommendedDayIndex(now: Date = .now) -> Int? {
        guard let phase = currentPhase, !phase.days.isEmpty else { return nil }
        let completedDayNumbers = completedDayNumbersForCurrentProgramWeek(now: now)
        if let index = phase.days.firstIndex(where: { !completedDayNumbers.contains($0.dayNum) }) {
            return index
        }
        return phase.days.indices.contains(settings.currentDayIndex) ? settings.currentDayIndex : 0
    }

    func isCurrentProgramWeekComplete(now: Date = .now) -> Bool {
        guard let phase = currentPhase, !phase.days.isEmpty else { return false }
        let completedDayNumbers = completedDayNumbersForCurrentProgramWeek(now: now)
        return phase.days.allSatisfy { completedDayNumbers.contains($0.dayNum) }
    }

    func streak(now: Date = .now) -> Int {
        var streak = 0
        var day = now.startOfDayValue
        for index in 0..<60 {
            let key = dateKey(for: day)
            let count = logs[key]?.count ?? 0
            if count > 0 {
                streak += 1
            } else if index > 0 {
                break
            }
            guard let previous = Calendar.current.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return streak
    }

    func weekDays(now: Date = .now) -> [WorkoutWeekdayStatus] {
        let today = now.startOfDayValue
        let startOfWeek = Calendar.current.date(byAdding: .day, value: -(Calendar.current.component(.weekday, from: today) - 1), to: today) ?? today
        let labels = ["Su", "Mo", "Tu", "We", "Th", "Fr", "Sa"]

        return (0..<7).map { offset in
            let date = Calendar.current.date(byAdding: .day, value: offset, to: startOfWeek) ?? today
            let key = dateKey(for: date)
            return WorkoutWeekdayStatus(
                label: labels[Calendar.current.component(.weekday, from: date) - 1],
                isToday: Calendar.current.isDate(date, inSameDayAs: today),
                isLogged: (logs[key]?.isEmpty == false)
            )
        }
    }

    func weeklyVolumes(now: Date = .now) -> [Double] {
        let today = now.startOfDayValue
        let startOfWeek = Calendar.current.date(byAdding: .day, value: -(Calendar.current.component(.weekday, from: today) - 1), to: today) ?? today

        return (0..<7).map { offset in
            let date = Calendar.current.date(byAdding: .day, value: offset, to: startOfWeek) ?? today
            let key = dateKey(for: date)
            return (logs[key] ?? []).reduce(0) { partialResult, session in
                partialResult + session.totalVolume
            }
        }
    }

    func topPersonalRecords(limit: Int = 4) -> [WorkoutPersonalRecord] {
        var bestByExercise: [String: WorkoutBestSet] = [:]

        for session in sessions {
            for exercise in session.session.exercises {
                guard let best = exercise.bestSet else { continue }
                let current = bestByExercise[exercise.name]
                if current == nil || best.isBetter(than: current) {
                    bestByExercise[exercise.name] = best
                }
            }
        }

        let records = bestByExercise.map { entry in
            WorkoutPersonalRecord(name: entry.key, bestSet: entry.value)
        }

        let sorted = records.sorted { lhs, rhs in
            if lhs.bestSet.estimatedOneRepMax != rhs.bestSet.estimatedOneRepMax {
                return lhs.bestSet.estimatedOneRepMax > rhs.bestSet.estimatedOneRepMax
            }
            return lhs.bestSet.weight > rhs.bestSet.weight
        }

        return Array(sorted.prefix(limit))
    }

    var exerciseNames: [String] {
        let names = sessions.flatMap { session in
            session.session.exercises.compactMap { exercise in
                exercise.sets.isEmpty ? nil : exercise.name
            }
        }
        return Array(Set(names)).sorted()
    }

    func history(for exerciseName: String) -> [WorkoutExerciseHistoryPoint] {
        let filtered = sessions.filter { session in
            session.session.exercises.contains(where: { $0.name == exerciseName && !$0.sets.isEmpty })
        }

        let counts = Dictionary(grouping: filtered, by: \.date).mapValues(\.count)
        var seen: [String: Int] = [:]

        return filtered.reversed().compactMap { session in
            guard let exercise = session.session.exercises.first(where: { $0.name == exerciseName }),
                  let bestSet = exercise.bestSet
            else {
                return nil
            }

            seen[session.date, default: 0] += 1
            let suffixNeeded = (counts[session.date] ?? 0) > 1
            let labelBase = String(session.date.dropFirst(5))
            let label = suffixNeeded ? "\(labelBase) #\(seen[session.date] ?? 1)" : labelBase

            return WorkoutExerciseHistoryPoint(
                id: "\(session.id)-\(exerciseName)",
                date: session.date,
                label: label,
                weight: bestSet.weight,
                reps: bestSet.reps,
                estimatedOneRepMax: bestSet.estimatedOneRepMax,
                metric: bestSet.estimatedOneRepMax > 0 ? bestSet.estimatedOneRepMax : (bestSet.weight > 0 ? bestSet.weight : Double(bestSet.reps)),
                volume: bestSet.volume
            )
        }
    }

    func stats(for exerciseName: String) -> WorkoutExerciseStats? {
        let relevantBestSets = sessions.compactMap { session in
            session.session.exercises.first(where: { $0.name == exerciseName })?.bestSet
        }

        guard !relevantBestSets.isEmpty else { return nil }

        let bestWeight = relevantBestSets.map(\.weight).max() ?? 0
        let bestVolume = relevantBestSets.map(\.volume).max() ?? 0
        let bestOneRepMax = relevantBestSets.map(\.estimatedOneRepMax).max() ?? 0
        let bestSet = relevantBestSets.max(by: { !$0.isBetter(than: $1) })

        return WorkoutExerciseStats(
            bestWeight: bestWeight,
            bestVolume: bestVolume,
            bestOneRepMax: bestOneRepMax,
            bestSet: bestSet,
            sessionCount: relevantBestSets.count
        )
    }
}

struct WorkoutEngineSettings: Codable, Equatable {
    var startDate: String
    var currentPhase: Int
    var currentDayIndex: Int

    var startDateValue: Date? {
        dateFromKey(startDate)
    }
}

struct WorkoutPhase: Codable, Equatable, Identifiable {
    var id: Int
    var label: String
    var weekRange: String
    var days: [WorkoutDay]
}

struct WorkoutDay: Codable, Equatable, Identifiable {
    var dayNum: Int
    var name: String
    var muscleGroup: String?
    var exercises: [WorkoutExercise]

    var id: String {
        "\(dayNum)-\(name)"
    }

    var trainingExercises: [WorkoutExercise] {
        exercises.filter { !($0.isAbs ?? false) }
    }

    var exerciseCount: Int {
        trainingExercises.count
    }

    var workingSetCount: Int {
        trainingExercises.reduce(0) { $0 + $1.sets }
    }
}

struct WorkoutExercise: Codable, Equatable, Identifiable {
    var name: String
    var warmup: Bool?
    var sets: Int
    var repRange: String
    var isAbs: Bool?
    var optional: Bool?
    var bodyweight: Bool?

    var id: String { name }
}

struct WorkoutLoggedSession: Codable, Equatable {
    var completedAt: String?
    var sessionId: String?
    var phase: Int?
    var dayNum: Int?
    var dayName: String?
    var duration: Double?
    var volume: Double?
    var prsHit: [String]?
    var notes: String?
    var exercises: [WorkoutLoggedExercise]

    var totalVolume: Double {
        if let volume { return volume }
        return exercises.reduce(0.0) { partialResult, exercise in
            partialResult + exercise.sets.reduce(0.0) { setTotal, set in
                guard set.skipped != true else { return setTotal }
                return setTotal + ((set.weight ?? 0) * Double(set.reps ?? 0))
            }
        }
    }

    var completedDateKey: String? {
        guard let completedAt else { return nil }
        if completedAt.count >= 10 {
            let prefix = String(completedAt.prefix(10))
            if dateFromKey(prefix) != nil {
                return prefix
            }
        }
        return nil
    }
}

struct WorkoutLoggedExercise: Codable, Equatable, Identifiable {
    var name: String
    var bodyweight: Bool?
    var sets: [WorkoutLoggedSet]

    var id: String { name }

    var bestSet: WorkoutBestSet? {
        sets.compactMap { WorkoutBestSet(set: $0) }.max(by: { !$0.isBetter(than: $1) })
    }
}

struct WorkoutLoggedSet: Codable, Equatable {
    var weight: Double?
    var reps: Int?
    var skipped: Bool?
}

struct FlattenedWorkoutSession: Identifiable, Equatable {
    let date: String
    let sessionIndex: Int
    let session: WorkoutLoggedSession

    var id: String {
        session.sessionId ?? "\(date)-\(sessionIndex)"
    }
}

struct WorkoutWeekContext: Equatable {
    let weekNumber: Int
    let phaseWeek: Int
    let progress: Double
    let isDeload: Bool
}

struct WorkoutWeekdayStatus: Identifiable, Equatable {
    let label: String
    let isToday: Bool
    let isLogged: Bool

    var id: String { label }
}

struct WorkoutBestSet: Equatable {
    let weight: Double
    let reps: Int
    let volume: Double
    let estimatedOneRepMax: Double

    init?(set: WorkoutLoggedSet) {
        guard set.skipped != true else { return nil }
        let weight = set.weight ?? 0
        let reps = set.reps ?? 0
        guard weight > 0 || reps > 0 else { return nil }
        self.weight = weight
        self.reps = reps
        self.volume = weight * Double(reps)
        self.estimatedOneRepMax = weight > 0 && reps > 0 ? round(weight * (1 + (Double(reps) / 30.0))) : 0
    }

    func isBetter(than other: WorkoutBestSet?) -> Bool {
        guard let other else { return true }
        if estimatedOneRepMax != other.estimatedOneRepMax { return estimatedOneRepMax > other.estimatedOneRepMax }
        if weight != other.weight { return weight > other.weight }
        if reps != other.reps { return reps > other.reps }
        return volume > other.volume
    }

    var setLabel: String {
        if weight > 0 {
            return "\(formatWholeNumber(weight)) x \(reps)"
        }
        return "\(reps) reps"
    }

    var metricValue: String {
        if estimatedOneRepMax > 0 { return formatWholeNumber(estimatedOneRepMax) }
        if weight > 0 { return formatWholeNumber(weight) }
        return "\(reps)"
    }

    var metricLabel: String {
        if estimatedOneRepMax > 0 { return "Est. 1RM" }
        if weight > 0 { return "Top load" }
        return "Top reps"
    }
}

struct WorkoutPersonalRecord: Identifiable, Equatable {
    let name: String
    let bestSet: WorkoutBestSet

    var id: String { name }
}

struct WorkoutExerciseHistoryPoint: Identifiable, Equatable {
    let id: String
    let date: String
    let label: String
    let weight: Double
    let reps: Int
    let estimatedOneRepMax: Double
    let metric: Double
    let volume: Double
}

struct WorkoutExerciseStats: Equatable {
    let bestWeight: Double
    let bestVolume: Double
    let bestOneRepMax: Double
    let bestSet: WorkoutBestSet?
    let sessionCount: Int
}

struct CrossfitWeek: Codable, Equatable {
    var source: String
    var sourceUrl: String
    var importedAt: String
    var days: [CrossfitWorkoutDay]
}

struct CrossfitWorkoutDay: Codable, Equatable, Identifiable {
    var day: String
    var section: String
    var lines: [String]
    var notes: [String]?
    var extra: [String]?

    var id: String { day }
}

struct CrossfitDayLog: Codable, Equatable {
    var done: Bool?
    var completedOn: String?
    var score: String?
    var notes: String?
}

struct NativeWorkoutHomeView: View {
    let snapshot: WorkoutEngineSnapshot
    let isRefreshing: Bool
    let hasActiveWorkout: Bool
    let onOpenWorkout: () -> Void
    let onResumeWorkout: () -> Void
    let onOpenProgram: () -> Void

    private var weekContext: WorkoutWeekContext {
        snapshot.weekContext()
    }

    private var todayWorkout: WorkoutDay? {
        snapshot.recommendedDay
    }

    private var weeklyVolume: Double {
        snapshot.weeklyVolumes().reduce(0, +)
    }

    private var streak: Int {
        snapshot.streak()
    }

    private var topRecords: [WorkoutPersonalRecord] {
        snapshot.topPersonalRecords()
    }

    var body: some View {
        let canvas = AppTheme.PhoneCanvas.current

        ScrollView {
            VStack(spacing: canvas.sectionSpacing) {
                todayHero
                weekStripCard
                summaryGrid

                if !topRecords.isEmpty {
                    recordsCard
                }
            }
            .frame(maxWidth: canvas.contentMaxWidth)
            .padding(.horizontal, canvas.horizontalPadding)
            .padding(.top, canvas.topContentPadding)
            .padding(.bottom, canvas.sectionSpacing)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .background(AppTheme.dashboardGradient)
    }

    private var todayHero: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 8) {
                if let currentPhase = snapshot.currentPhase {
                    workoutChip(currentPhase.label, style: .accent)
                }
                workoutChip("Week \(min(weekContext.phaseWeek, 9))", style: .neutral)
                if weekContext.isDeload {
                    workoutChip("Deload", style: .gold)
                }

                Spacer()

                if isRefreshing {
                    ProgressView()
                        .tint(AppTheme.softGold)
                }
            }

            if let workout = todayWorkout {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Today's workout")
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.72))

                    Text(workout.name)
                        .font(.system(size: AppTheme.PhoneCanvas.current.heroTitleSize, weight: .bold, design: .default))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("Day \(workout.dayNum) · \(workout.exerciseCount) exercises · \(workout.workingSetCount) working sets")
                        .font(.body)
                        .foregroundStyle(.white.opacity(0.76))
                }

                VStack(spacing: 10) {
                    ForEach(workout.trainingExercises.prefix(4)) { exercise in
                        HStack(alignment: .top, spacing: 10) {
                            Circle()
                                .fill(AppTheme.softGold.opacity(0.85))
                                .frame(width: 8, height: 8)
                                .padding(.top, 6)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(exercise.name)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .fixedSize(horizontal: false, vertical: true)

                                Text("\(exercise.sets) sets · \(exercise.repRange) reps")
                                    .font(.subheadline)
                                    .foregroundStyle(.white.opacity(0.65))
                            }

                            Spacer(minLength: 0)
                        }
                    }
                }

                HStack(spacing: 12) {
                    Button(action: hasActiveWorkout ? onResumeWorkout : onOpenWorkout) {
                        Label(hasActiveWorkout ? "Resume Workout" : "Start Workout", systemImage: hasActiveWorkout ? "arrow.clockwise" : "play.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: AppTheme.PhoneCanvas.current.primaryActionHeight)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AppTheme.gold)
                    .foregroundStyle(AppTheme.navy)
                    .accessibilityLabel(hasActiveWorkout ? "Resume Active Workout" : "Start Today's Workout")
                    .accessibilityHint(hasActiveWorkout ? "Reopens your in-progress workout." : "Opens the live workout flow for the current programmed day.")

                    Button(action: onOpenProgram) {
                        Label("Program", systemImage: "calendar")
                            .font(.headline)
                            .frame(minHeight: AppTheme.PhoneCanvas.current.primaryActionHeight)
                    }
                    .buttonStyle(.bordered)
                    .tint(.white.opacity(0.85))
                }
            } else {
                Text("Waiting for your program state.")
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.72))
            }
        }
        .padding(AppTheme.PhoneCanvas.current.heroPadding)
        .background(AppTheme.heroGradient, in: RoundedRectangle(cornerRadius: 24))
        .shadow(color: AppTheme.navy.opacity(0.24), radius: 24, y: 14)
    }

    private var weekStripCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("This week")
                        .font(.headline)
                    Text(streak > 0 ? "\(streak)-day streak" : "No streak yet")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Text(weeklyVolume > 0 ? "\(formatCompactVolume(weeklyVolume)) volume" : "No sessions yet")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.blue)
            }

            HStack(spacing: 10) {
                ForEach(snapshot.weekDays()) { day in
                    VStack(spacing: 8) {
                        Text(day.label)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(day.isToday ? AppTheme.blue : .secondary)

                        RoundedRectangle(cornerRadius: 10)
                            .fill(day.isLogged ? AppTheme.blue.opacity(day.isToday ? 0.95 : 0.2) : Color.secondary.opacity(0.12))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(day.isToday ? AppTheme.blue.opacity(0.75) : Color.clear, lineWidth: 1.5)
                            }
                            .frame(height: 42)
                            .overlay {
                                Image(systemName: day.isLogged ? "checkmark" : (day.isToday ? "circle.fill" : "circle"))
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(day.isLogged ? (day.isToday ? .white : AppTheme.blue) : .secondary.opacity(day.isToday ? 0.85 : 0.45))
                            }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(AppTheme.PhoneCanvas.current.cardPadding)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .stroke(AppTheme.border, lineWidth: 1)
        }
    }

    private var summaryGrid: some View {
        let canvas = AppTheme.PhoneCanvas.current

        return LazyVGrid(
            columns: [GridItem(.adaptive(minimum: canvas.summaryTileMinWidth, maximum: canvas.summaryTileMaxWidth), spacing: canvas.gridSpacing)],
            spacing: canvas.gridSpacing
        ) {
            WorkoutSummaryTile(title: "Current phase", value: snapshot.currentPhase?.label ?? "—", subtitle: snapshot.currentPhase?.weekRange ?? "Program syncing", symbol: "square.stack.3d.up.fill")
            WorkoutSummaryTile(title: "Phase week", value: "\(min(weekContext.phaseWeek, 9))", subtitle: weekContext.isDeload ? "Deload week" : "Week in current block", symbol: "calendar.badge.clock")
            WorkoutSummaryTile(title: "Sessions logged", value: "\(snapshot.totalSessions)", subtitle: "Tracked over time", symbol: "checkmark.seal.fill")
            WorkoutSummaryTile(title: "Weekly volume", value: formatCompactVolume(weeklyVolume), subtitle: "From completed sets", symbol: "chart.bar.fill")
        }
    }

    private var recordsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Top personal records")
                .font(.headline)

            ForEach(topRecords) { record in
                HStack(alignment: .top, spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(AppTheme.gold.opacity(0.14))
                            .frame(width: 38, height: 38)

                        Image(systemName: "trophy.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(AppTheme.gold)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(record.name)
                            .font(.body.weight(.semibold))

                        Text("Best set \(record.bestSet.setLabel)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 12)

                    VStack(alignment: .trailing, spacing: 4) {
                        Text(record.bestSet.metricValue)
                            .font(.title3.weight(.bold))
                            .foregroundStyle(AppTheme.blue)

                        Text(record.bestSet.metricLabel)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }

                if record.id != topRecords.last?.id {
                    Divider()
                }
            }
        }
        .padding(AppTheme.PhoneCanvas.current.cardPadding)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .stroke(AppTheme.border, lineWidth: 1)
        }
    }
}

struct NativeWorkoutTodayView: View {
    let snapshot: WorkoutEngineSnapshot
    let isRefreshing: Bool
    let onOpenLiveWorkout: () -> Void
    let onOpenProgram: () -> Void

    @State private var showingTravelMode = false

    private var weekContext: WorkoutWeekContext {
        snapshot.weekContext()
    }

    private var workout: WorkoutDay? {
        snapshot.recommendedDay
    }

    private var recentMatch: FlattenedWorkoutSession? {
        guard let workout else { return nil }
        return snapshot.sessions.first { session in
            let dayMatch = session.session.dayNum == workout.dayNum
            let nameMatch = session.session.dayName == workout.name
            return dayMatch || nameMatch
        }
    }

    var body: some View {
        let canvas = AppTheme.PhoneCanvas.current

        ScrollView {
            VStack(spacing: canvas.sectionSpacing) {
                workoutHero
                workoutSummaryGrid
                exerciseLineupCard

                if let recentMatch {
                    recentPerformanceCard(recentMatch)
                }
            }
            .frame(maxWidth: canvas.contentMaxWidth)
            .padding(.horizontal, canvas.horizontalPadding)
            .padding(.top, canvas.topContentPadding)
            .padding(.bottom, workout == nil ? canvas.sectionSpacing : 96)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .background(AppTheme.dashboardGradient)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if workout != nil {
                startWorkoutBar
            }
        }
        .sheet(isPresented: $showingTravelMode) {
            if let workout {
                NativeTravelModeView(workout: workout)
            }
        }
    }

    private var workoutHero: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 8) {
                if let currentPhase = snapshot.currentPhase {
                    workoutChip(currentPhase.label, style: .accent)
                }
                workoutChip("Week \(min(weekContext.phaseWeek, 9))", style: .neutral)
                if let muscleGroup = workout?.muscleGroup, !muscleGroup.isEmpty {
                    workoutChip(muscleGroup, style: .gold)
                }

                Spacer()

                if isRefreshing {
                    ProgressView()
                        .tint(AppTheme.softGold)
                }
            }

            if let workout {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Workout")
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.72))

                    Text(workout.name)
                        .font(.system(size: AppTheme.PhoneCanvas.current.heroTitleSize, weight: .bold, design: .default))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("Day \(workout.dayNum) · \(workout.exerciseCount) exercises · \(workout.workingSetCount) working sets")
                        .font(.body)
                        .foregroundStyle(.white.opacity(0.78))
                }

                Button(action: onOpenProgram) {
                    Label("View program", systemImage: "calendar")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.bordered)
                .tint(.white.opacity(0.85))
            } else {
                Text("Waiting for your workout.")
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.72))
            }
        }
        .padding(AppTheme.PhoneCanvas.current.heroPadding)
        .background(AppTheme.heroGradient, in: RoundedRectangle(cornerRadius: 24))
        .shadow(color: AppTheme.navy.opacity(0.24), radius: 24, y: 14)
    }

    private var startWorkoutBar: some View {
        VStack(spacing: 0) {
            Divider()
                .background(Color.white.opacity(0.08))

            HStack(spacing: 10) {
                Button {
                    showingTravelMode = true
                } label: {
                    Label("Travel", systemImage: "suitcase.fill")
                        .font(.headline)
                        .foregroundStyle(AppTheme.softGold)
                        .frame(maxWidth: .infinity, minHeight: AppTheme.PhoneCanvas.current.primaryActionHeight)
                        .background(AppTheme.navy.opacity(0.94), in: RoundedRectangle(cornerRadius: 16))
                        .overlay {
                            RoundedRectangle(cornerRadius: 16)
                                .stroke(AppTheme.softGold.opacity(0.38), lineWidth: 1)
                        }
                }
                .buttonStyle(.plain)

                Button(action: onOpenLiveWorkout) {
                    Label("Start", systemImage: "play.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: AppTheme.PhoneCanvas.current.primaryActionHeight)
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.gold)
                .foregroundStyle(AppTheme.navy)
            }
            .padding(.horizontal, AppTheme.PhoneCanvas.current.horizontalPadding)
            .padding(.top, 12)
            .padding(.bottom, 12)
            .background(.ultraThinMaterial)
        }
    }

    private var workoutSummaryGrid: some View {
        let canvas = AppTheme.PhoneCanvas.current

        return LazyVGrid(
            columns: [GridItem(.adaptive(minimum: canvas.summaryTileMinWidth, maximum: canvas.summaryTileMaxWidth), spacing: canvas.gridSpacing)],
            spacing: canvas.gridSpacing
        ) {
            WorkoutSummaryTile(
                title: "Working sets",
                value: "\(workout?.workingSetCount ?? 0)",
                subtitle: "Across today’s main work",
                symbol: "number.square.fill"
            )
            WorkoutSummaryTile(
                title: "Exercises",
                value: "\(workout?.exerciseCount ?? 0)",
                subtitle: workout?.muscleGroup ?? "Planned for today",
                symbol: "list.bullet.rectangle.portrait.fill"
            )
            WorkoutSummaryTile(
                title: "Last session",
                value: recentMatch.map { formatCompactVolume($0.session.totalVolume) } ?? "—",
                subtitle: recentMatch.map { String($0.date.dropFirst(5)) } ?? "No matching log yet",
                symbol: "clock.arrow.circlepath"
            )
            WorkoutSummaryTile(
                title: "Phase week",
                value: "\(min(weekContext.phaseWeek, 9))",
                subtitle: weekContext.isDeload ? "Deload week" : "Current block",
                symbol: "calendar.badge.clock"
            )
        }
    }

    private var exerciseLineupCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Exercise lineup")
                .font(.headline)

            if let workout {
                let exercises = workout.trainingExercises

                ForEach(Array(exercises.enumerated()), id: \.element.id) { index, exercise in
                    HStack(alignment: .top, spacing: 12) {
                        Text("\(index + 1)")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(AppTheme.blue)
                            .frame(width: 22, alignment: .leading)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(exercise.name)
                                .font(.body.weight(.semibold))

                            Text("\(exercise.sets) sets · \(exercise.repRange) reps")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }

                        Spacer(minLength: 0)

                        if exercise.warmup == true {
                            workoutChip("Warm-up", style: .neutral)
                        }
                    }

                    if exercise.id != exercises.last?.id {
                        Divider()
                    }
                }
            } else {
                Text("No workout loaded yet.")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(AppTheme.PhoneCanvas.current.cardPadding)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .stroke(AppTheme.border, lineWidth: 1)
        }
    }

    private func recentPerformanceCard(_ session: FlattenedWorkoutSession) -> some View {
        let exercises = Array(session.session.exercises.prefix(3))

        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Last time on this day")
                        .font(.headline)
                    Text(String(session.date.dropFirst(5)))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 4) {
                    Text(formatCompactVolume(session.session.totalVolume))
                        .font(.title3.weight(.bold))
                        .foregroundStyle(AppTheme.blue)
                    Text("volume")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }

            ForEach(exercises) { exercise in
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(exercise.name)
                            .font(.body.weight(.semibold))

                        if let bestSet = exercise.bestSet {
                            Text("Best set \(bestSet.setLabel)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("No tracked set data")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer(minLength: 0)

                    if let bestSet = exercise.bestSet {
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(bestSet.metricValue)
                                .font(.headline.weight(.bold))
                                .foregroundStyle(AppTheme.blue)
                            Text(bestSet.metricLabel)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if exercise.id != exercises.last?.id {
                    Divider()
                }
            }
        }
        .padding(AppTheme.PhoneCanvas.current.cardPadding)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .stroke(AppTheme.border, lineWidth: 1)
        }
    }
}

struct NativeTravelModeView: View {
    let workout: WorkoutDay

    @Environment(\.dismiss) private var dismiss
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var selectedPhotoData: Data?
    @State private var selectedEquipment: Set<TravelEquipment> = [.dumbbells, .bench, .cables, .machines, .bodyweight]
    @State private var detectedEquipment: [TravelEquipment: Double] = [:]
    @State private var isAnalyzingPhoto = false
    @State private var analysisMessage = "Upload a gym photo, then analyze it for suggested equipment."

    private var adaptedExercises: [TravelExercisePlan] {
        TravelSubstitutionEngine.adapt(workout: workout, equipment: selectedEquipment)
    }

    private var equipmentSummary: String {
        if selectedEquipment.isEmpty {
            return "Bodyweight only"
        }
        return "\(selectedEquipment.count) available"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headerCard
                    photoCard
                    equipmentCard
                    adaptedWorkoutCard
                }
                .padding(AppTheme.Spacing.l)
            }
            .background(AppTheme.dashboardGradient)
            .navigationTitle("Travel Mode")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                    .font(.headline)
                }
            }
            .onChange(of: selectedPhoto) { _, item in
                Task {
                    selectedPhotoData = try? await item?.loadTransferable(type: Data.self)
                    detectedEquipment = [:]
                    analysisMessage = selectedPhotoData == nil ? "Upload a gym photo, then analyze it for suggested equipment." : "Photo ready. Analyze it to suggest equipment."
                }
            }
        }
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(workout.name)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)

                    Text("Day \(workout.dayNum) · \(workout.workingSetCount) working sets")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.72))
                }

                Spacer()

                workoutChip(equipmentSummary, style: .gold)
            }

            Text("Same stimulus, travel equipment.")
                .font(.headline)
                .foregroundStyle(.white.opacity(0.82))
        }
        .padding(20)
        .background(AppTheme.heroGradient, in: RoundedRectangle(cornerRadius: 24))
        .shadow(color: AppTheme.navy.opacity(0.18), radius: 18, y: 10)
    }

    private var photoCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Gym photo")
                    .font(.headline)

                Spacer()

                PhotosPicker(selection: $selectedPhoto, matching: .images) {
                    Label(selectedPhotoData == nil ? "Upload" : "Replace", systemImage: "photo")
                        .font(.subheadline.weight(.bold))
                }
                .buttonStyle(.bordered)
                .tint(AppTheme.blue)
            }

            if let selectedPhotoData, let image = UIImage(data: selectedPhotoData) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(height: 190)
                    .frame(maxWidth: .infinity)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 18))

                Button {
                    analyzePhoto()
                } label: {
                    Label(isAnalyzingPhoto ? "Analyzing" : "Analyze Photo", systemImage: "sparkles")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.gold)
                .foregroundStyle(AppTheme.navy)
                .disabled(isAnalyzingPhoto)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 18)
                        .fill(Color(.secondarySystemGroupedBackground))
                        .frame(height: 150)

                    VStack(spacing: 10) {
                        Image(systemName: "camera.viewfinder")
                            .font(.largeTitle.weight(.semibold))
                            .foregroundStyle(AppTheme.blue)

                        Text("Add the gym setup")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            HStack(alignment: .top, spacing: 8) {
                if isAnalyzingPhoto {
                    ProgressView()
                        .tint(AppTheme.blue)
                } else {
                    Image(systemName: detectedEquipment.isEmpty ? "info.circle" : "checkmark.seal.fill")
                        .foregroundStyle(detectedEquipment.isEmpty ? .secondary : Color.green)
                }

                Text(analysisMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(AppTheme.PhoneCanvas.current.cardPadding)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .stroke(AppTheme.border, lineWidth: 1)
        }
    }

    private var equipmentCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Available equipment")
                    .font(.headline)

                Spacer()

                Button("Hotel gym") {
                    selectedEquipment = [.dumbbells, .bench, .machines, .cables, .bodyweight]
                }
                .font(.caption.weight(.bold))
                .buttonStyle(.bordered)
                .tint(AppTheme.blue)
            }

            if !detectedEquipment.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Photo suggestions")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.secondary)

                    ForEach(detectedEquipment.sorted(by: { $0.value > $1.value }), id: \.key) { equipment, confidence in
                        HStack(spacing: 10) {
                            Image(systemName: selectedEquipment.contains(equipment) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(confidenceColor(confidence))

                            VStack(alignment: .leading, spacing: 2) {
                                Text(equipment.label)
                                    .font(.subheadline.weight(.semibold))

                                Text(confidenceLabel(confidence))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Button(selectedEquipment.contains(equipment) ? "Using" : "Add") {
                                toggle(equipment)
                            }
                            .font(.caption.weight(.bold))
                            .buttonStyle(.bordered)
                            .tint(confidenceColor(confidence))
                        }
                        .padding(10)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                    }
                }
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: 10)], spacing: 10) {
                ForEach(TravelEquipment.allCases) { equipment in
                    Button {
                        toggle(equipment)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: selectedEquipment.contains(equipment) ? "checkmark.circle.fill" : equipment.symbol)
                                .font(.subheadline.weight(.bold))

                            Text(equipment.label)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.78)

                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 42)
                        .background(
                            RoundedRectangle(cornerRadius: 14)
                                .fill(selectedEquipment.contains(equipment) ? AppTheme.blue.opacity(0.14) : Color(.secondarySystemGroupedBackground))
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 14)
                                .stroke(selectedEquipment.contains(equipment) ? AppTheme.blue.opacity(0.38) : AppTheme.border, lineWidth: 1)
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(selectedEquipment.contains(equipment) ? AppTheme.blue : .primary)
                }
            }
        }
        .padding(AppTheme.PhoneCanvas.current.cardPadding)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .stroke(AppTheme.border, lineWidth: 1)
        }
    }

    private var adaptedWorkoutCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Adapted workout")
                    .font(.headline)

                Spacer()

                workoutChip("\(adaptedExercises.count) moves", style: .accent)
            }

            ForEach(adaptedExercises) { plan in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: plan.isDirectMatch ? "checkmark.seal.fill" : "arrow.triangle.2.circlepath")
                            .font(.headline.weight(.bold))
                            .foregroundStyle(plan.isDirectMatch ? Color.green : AppTheme.gold)
                            .frame(width: 24)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(plan.substituteName)
                                .font(.body.weight(.bold))
                                .fixedSize(horizontal: false, vertical: true)

                            Text("\(plan.sets) sets · \(plan.repRange) reps · \(plan.restLabel)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)

                            if !plan.isDirectMatch {
                                Text("Instead of \(plan.originalName)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Spacer(minLength: 0)
                    }

                    Text(plan.stimulus)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))

                if plan.id != adaptedExercises.last?.id {
                    Divider()
                }
            }
        }
        .padding(AppTheme.PhoneCanvas.current.cardPadding)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .stroke(AppTheme.border, lineWidth: 1)
        }
    }

    private func toggle(_ equipment: TravelEquipment) {
        if selectedEquipment.contains(equipment) {
            selectedEquipment.remove(equipment)
        } else {
            selectedEquipment.insert(equipment)
        }
    }

    private func analyzePhoto() {
        guard let selectedPhotoData else { return }
        isAnalyzingPhoto = true
        analysisMessage = "Scanning photo for benches, free weights, machines, cables, and racks."

        Task.detached {
            let detections = TravelPhotoAnalyzer.detectEquipment(in: selectedPhotoData)
            await MainActor.run {
                detectedEquipment = detections
                isAnalyzingPhoto = false

                if detections.isEmpty {
                    analysisMessage = "No clear equipment detected. Confirm the equipment manually below."
                    return
                }

                let confidentEquipment = detections
                    .filter { $0.value >= 0.34 }
                    .map(\.key)
                selectedEquipment.formUnion(confidentEquipment)
                selectedEquipment.insert(.bodyweight)

                let top = detections.sorted { $0.value > $1.value }.prefix(3).map { $0.key.label }.joined(separator: ", ")
                analysisMessage = "Suggested from photo: \(top). Confirm or edit before training."
            }
        }
    }

    private func confidenceLabel(_ confidence: Double) -> String {
        if confidence >= 0.52 { return "Seen with high confidence" }
        if confidence >= 0.34 { return "Likely in photo" }
        return "Maybe visible"
    }

    private func confidenceColor(_ confidence: Double) -> Color {
        if confidence >= 0.52 { return Color.green }
        if confidence >= 0.34 { return AppTheme.gold }
        return AppTheme.blue
    }
}

enum TravelEquipment: String, CaseIterable, Identifiable, Hashable {
    case barbell
    case squatRack
    case dumbbells
    case bench
    case cables
    case machines
    case pullupBar
    case legPress
    case bands
    case kettlebells
    case bodyweight

    var id: String { rawValue }

    var label: String {
        switch self {
        case .barbell: "Barbell"
        case .squatRack: "Rack"
        case .dumbbells: "Dumbbells"
        case .bench: "Bench"
        case .cables: "Cables"
        case .machines: "Machines"
        case .pullupBar: "Pull-up bar"
        case .legPress: "Leg press"
        case .bands: "Bands"
        case .kettlebells: "Kettlebells"
        case .bodyweight: "Bodyweight"
        }
    }

    var symbol: String {
        switch self {
        case .barbell, .squatRack: "figure.strengthtraining.traditional"
        case .dumbbells: "dumbbell.fill"
        case .bench: "rectangle.compress.vertical"
        case .cables, .machines: "slider.horizontal.3"
        case .pullupBar: "figure.pullup"
        case .legPress: "figure.strengthtraining.functional"
        case .bands: "link"
        case .kettlebells: "circle.bottomhalf.filled"
        case .bodyweight: "figure.core.training"
        }
    }
}

struct TravelExercisePlan: Identifiable, Equatable {
    let originalName: String
    let substituteName: String
    let sets: Int
    let repRange: String
    let restLabel: String
    let stimulus: String
    let isDirectMatch: Bool

    var id: String {
        "\(originalName)-\(substituteName)-\(sets)-\(repRange)"
    }
}

enum TravelPhotoAnalyzer {
    static func detectEquipment(in imageData: Data) -> [TravelEquipment: Double] {
        guard let image = UIImage(data: imageData), let cgImage = image.cgImage else {
            return [:]
        }

        let request = VNClassifyImageRequest()

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return [:]
        }

        let observations = (request.results ?? [])
            .filter { $0.confidence >= 0.04 }
            .prefix(30)

        var detections: [TravelEquipment: Double] = [:]
        for observation in observations {
            let labels = observation.identifier
                .lowercased()
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

            for label in labels {
                for (equipment, score) in equipmentMatches(label: label, confidence: Double(observation.confidence)) {
                    detections[equipment] = max(detections[equipment] ?? 0, score)
                }
            }
        }

        if detections[.machines] != nil || detections[.cables] != nil || detections[.dumbbells] != nil {
            detections[.bodyweight] = max(detections[.bodyweight] ?? 0, 0.24)
        }

        return detections.filter { $0.value >= 0.18 }
    }

    private static func equipmentMatches(label: String, confidence: Double) -> [(TravelEquipment, Double)] {
        var matches: [(TravelEquipment, Double)] = []

        func add(_ equipment: TravelEquipment, multiplier: Double = 1.0) {
            matches.append((equipment, min(confidence * multiplier, 0.98)))
        }

        if contains(label, ["dumbbell", "free weight", "weight", "barbell plate", "weight room", "weightlifting"]) {
            add(.dumbbells, multiplier: 1.1)
        }
        if contains(label, ["barbell", "olympic bar", "weightlifting", "powerlifting"]) {
            add(.barbell, multiplier: 0.95)
        }
        if contains(label, ["squat rack", "power rack", "rack", "smith machine"]) {
            add(.squatRack, multiplier: 1.1)
        }
        if contains(label, ["bench", "workbench", "weight bench", "gym bench"]) {
            add(.bench, multiplier: 1.1)
        }
        if contains(label, ["cable", "pulley", "lat pulldown", "exercise machine", "weight machine"]) {
            add(.cables, multiplier: 0.95)
        }
        if contains(label, ["exercise machine", "fitness machine", "gym equipment", "weight machine", "machine"]) {
            add(.machines, multiplier: 0.95)
        }
        if contains(label, ["pull-up", "pullup", "chin-up", "horizontal bar"]) {
            add(.pullupBar, multiplier: 1.05)
        }
        if contains(label, ["leg press"]) {
            add(.legPress, multiplier: 1.1)
        }
        if contains(label, ["resistance band", "elastic band", "band"]) {
            add(.bands, multiplier: 1.05)
        }
        if contains(label, ["kettlebell"]) {
            add(.kettlebells, multiplier: 1.1)
        }
        if contains(label, ["gymnasium", "fitness center", "health club", "exercise room", "weight room"]) {
            add(.machines, multiplier: 0.52)
            add(.dumbbells, multiplier: 0.48)
            add(.bench, multiplier: 0.42)
        }

        return matches
    }

    private static func contains(_ label: String, _ terms: [String]) -> Bool {
        terms.contains { label.contains($0) }
    }
}

enum TravelSubstitutionEngine {
    static func adapt(workout: WorkoutDay, equipment: Set<TravelEquipment>) -> [TravelExercisePlan] {
        workout.trainingExercises.map { exercise in
            adapt(exercise: exercise, equipment: equipment)
        }
    }

    private static func adapt(exercise: WorkoutExercise, equipment: Set<TravelEquipment>) -> TravelExercisePlan {
        let replacement = replacement(for: exercise, equipment: equipment)
        return TravelExercisePlan(
            originalName: exercise.name,
            substituteName: replacement.name,
            sets: exercise.sets,
            repRange: replacement.repRange ?? exercise.repRange,
            restLabel: restLabel(for: exercise),
            stimulus: replacement.stimulus,
            isDirectMatch: replacement.name == exercise.name
        )
    }

    private static func replacement(for exercise: WorkoutExercise, equipment: Set<TravelEquipment>) -> (name: String, repRange: String?, stimulus: String) {
        let name = exercise.name.lowercased()
        let hasBarbell = equipment.contains(.barbell)
        let hasRack = equipment.contains(.squatRack)
        let hasDumbbells = equipment.contains(.dumbbells)
        let hasBench = equipment.contains(.bench)
        let hasCables = equipment.contains(.cables)
        let hasMachines = equipment.contains(.machines)
        let hasPullup = equipment.contains(.pullupBar)
        let hasLegPress = equipment.contains(.legPress)
        let hasBands = equipment.contains(.bands)
        let hasKettlebells = equipment.contains(.kettlebells)

        if name.contains("bench press") || name.contains("close-grip bench") {
            if hasBarbell && hasBench { return direct(exercise, "Horizontal press with comparable loading and rest.") }
            if hasDumbbells && hasBench { return ("Dumbbell Bench Press", nil, "Match pressing angle, use controlled reps, and push close to the programmed effort.") }
            if hasMachines { return ("Machine Chest Press", nil, "Same horizontal press pattern with stable loading.") }
            return ("Weighted Push-Up", "8-12", "Preserve chest and triceps stimulus with slower tempo and near-failure sets.") 
        }

        if name.contains("incline") && name.contains("press") {
            if hasBarbell && hasBench { return direct(exercise, "Incline press pattern with comparable load intent.") }
            if hasDumbbells && hasBench { return ("Incline Dumbbell Press", nil, "Same upper-chest press angle with independent-arm loading.") }
            if hasMachines { return ("Incline Chest Press Machine", nil, "Keeps the incline press stimulus with machine stability.") }
            return ("Feet-Elevated Push-Up", "8-12", "Bias the upper chest with a harder bodyweight press.") 
        }

        if name.contains("military press") || name.contains("shoulder press") {
            if hasBarbell { return direct(exercise, "Vertical press with comparable loading.") }
            if hasDumbbells { return ("Dumbbell Shoulder Press", nil, "Same vertical press stimulus with dumbbells.") }
            if hasMachines { return ("Machine Shoulder Press", nil, "Same deltoid and triceps pattern with fixed path loading.") }
            return ("Pike Push-Up", "8-12", "Preserve vertical pressing demand with bodyweight leverage.") 
        }

        if name.contains("deadlift") {
            if hasBarbell { return direct(exercise, "Heavy hip hinge with the programmed strength intent.") }
            if hasDumbbells { return ("Dumbbell Romanian Deadlift", nil, "Keep the hinge stimulus with slower eccentrics and deep hamstring tension.") }
            if hasKettlebells { return ("Kettlebell Romanian Deadlift", nil, "Keep posterior-chain loading with tempo and full range.") }
            return ("Single-Leg Hip Hinge", "8-12", "Use unilateral control and tempo to replace heavy hinge loading.") 
        }

        if name.contains("squat") {
            if hasBarbell && hasRack { return direct(exercise, "Knee-dominant strength work with full loading options.") }
            if hasLegPress { return ("Leg Press", nil, "Preserve quad-dominant loading without a rack.") }
            if hasDumbbells { return ("Dumbbell Front Squat", "6-10", "Keep quad and trunk demand with front-loaded dumbbells.") }
            return ("Tempo Split Squat", "8-12", "Use unilateral loading, range, and tempo to match leg stimulus.") 
        }

        if name.contains("leg press") {
            if hasLegPress { return direct(exercise, "Machine quad loading as programmed.") }
            if hasDumbbells { return ("Dumbbell Bulgarian Split Squat", "8-12", "Replace machine loading with unilateral quad and glute work.") }
            return ("Walking Lunge", "10-14", "Use longer sets to match lower-body volume and burn.") 
        }

        if name.contains("row") {
            if hasBarbell { return direct(exercise, "Horizontal pull with comparable loading.") }
            if hasDumbbells && hasBench { return ("Chest-Supported Dumbbell Row", nil, "Same upper-back pull with torso support.") }
            if hasDumbbells { return ("One-Arm Dumbbell Row", nil, "Same lat and mid-back pull using unilateral loading.") }
            if hasCables { return ("Cable Row", nil, "Same horizontal pull with cable resistance.") }
            return ("Band Row", "10-15", "Preserve scapular retraction and lat work with higher tension reps.") 
        }

        if name.contains("pull-up") || name.contains("chin-up") || name.contains("pulldown") {
            if hasPullup { return ("Pull-Up / Chin-Up", nil, "Same vertical pull pattern with bodyweight loading.") }
            if hasCables { return ("Lat Pulldown", nil, "Same vertical pull stimulus with adjustable cable load.") }
            if hasBands { return ("Band Lat Pulldown", "10-15", "Keep vertical pulling with higher-rep band tension.") }
            if hasDumbbells { return ("Dumbbell Pullover", "8-12", "Closest lat-focused substitute when no vertical pull station is available.") }
            return ("Prone Lat Sweep", "12-15", "Use controlled bodyweight lat work as the minimum-equipment fallback.") 
        }

        if name.contains("curl") {
            if hasBarbell { return direct(exercise, "Elbow-flexion loading as programmed.") }
            if hasDumbbells { return ("Dumbbell Curl", nil, "Same biceps stimulus with dumbbells.") }
            if hasCables { return ("Cable Curl", nil, "Same elbow-flexion pattern with constant tension.") }
            return ("Band Curl", "10-15", "Use higher reps and squeeze to replace free-weight load.") 
        }

        if name.contains("triceps") || name.contains("pressdown") {
            if hasCables { return direct(exercise, "Direct triceps work with cable tension.") }
            if hasDumbbells { return ("Dumbbell Overhead Triceps Extension", nil, "Direct triceps loading with a long-head bias.") }
            if hasBands { return ("Band Pressdown", "10-15", "Match pressdown mechanics with higher-rep band tension.") }
            return ("Close-Grip Push-Up", "8-12", "Keep triceps-heavy pressing stimulus without equipment.") 
        }

        if name.contains("lateral raise") || name.contains("rear delt") || name.contains("face pull") {
            if hasCables && name.contains("face pull") { return direct(exercise, "Rear-delt and upper-back cable tension as programmed.") }
            if hasDumbbells { return ("Dumbbell \(exercise.name)", nil, "Keep shoulder isolation with strict tempo and clean range.") }
            if hasBands { return ("Band \(exercise.name)", "12-20", "Use higher reps to keep delt and upper-back tension.") }
            return ("Prone Y-T-W Raise", "12-15", "Bodyweight shoulder isolation fallback with controlled holds.") 
        }

        if name.contains("calf") {
            if hasMachines || hasLegPress { return direct(exercise, "Loaded calf work with stable setup.") }
            if hasDumbbells { return ("Dumbbell Standing Calf Raise", nil, "Same calf pattern with handheld loading and pauses.") }
            return ("Single-Leg Calf Raise", "12-20", "Higher-rep unilateral calf work with full stretch and pause.") 
        }

        if hasDumbbells {
            return ("Dumbbell \(exercise.name)", nil, "Closest loaded substitute while preserving the programmed target muscle.")
        }

        return ("Tempo Bodyweight \(exercise.name)", "10-15", "Minimum-equipment fallback using tempo, pauses, and proximity to failure.")
    }

    private static func direct(_ exercise: WorkoutExercise, _ stimulus: String) -> (name: String, repRange: String?, stimulus: String) {
        (exercise.name, nil, stimulus)
    }

    private static func restLabel(for exercise: WorkoutExercise) -> String {
        if exercise.repRange == "4-6" { return "2-4 min" }
        if exercise.repRange == "8-10" { return "90-120 sec" }
        return "60-90 sec"
    }
}

struct NativeProgramView: View {
    enum ProgramSubtab: String, CaseIterable, Identifiable {
        case program = "Program"
        case wod = "WOD"

        var id: String { rawValue }
    }

    let snapshot: WorkoutEngineSnapshot
    let onOpenWorkout: () -> Void
    let onOpenProgramWorkout: (_ phaseID: Int, _ phaseWeek: Int, _ dayIndex: Int) -> Void
    let onUpdateProgramProgress: (_ phaseID: Int, _ phaseWeek: Int) -> Void
    let onResetCrossfitWeek: () -> Void
    let onOpenCrossfitSource: () -> Void
    let onToggleCrossfitDone: (_ day: String, _ isDone: Bool) -> Void
    let onUpdateCrossfitScore: (_ day: String, _ score: String) -> Void
    let onUpdateCrossfitNotes: (_ day: String, _ notes: String) -> Void

    @State private var selectedPhaseID: Int
    @State private var selectedSubtab: ProgramSubtab = .program

    init(
        snapshot: WorkoutEngineSnapshot,
        onOpenWorkout: @escaping () -> Void,
        onOpenProgramWorkout: @escaping (_ phaseID: Int, _ phaseWeek: Int, _ dayIndex: Int) -> Void,
        onUpdateProgramProgress: @escaping (_ phaseID: Int, _ phaseWeek: Int) -> Void,
        onResetCrossfitWeek: @escaping () -> Void,
        onOpenCrossfitSource: @escaping () -> Void,
        onToggleCrossfitDone: @escaping (_ day: String, _ isDone: Bool) -> Void,
        onUpdateCrossfitScore: @escaping (_ day: String, _ score: String) -> Void,
        onUpdateCrossfitNotes: @escaping (_ day: String, _ notes: String) -> Void
    ) {
        self.snapshot = snapshot
        self.onOpenWorkout = onOpenWorkout
        self.onOpenProgramWorkout = onOpenProgramWorkout
        self.onUpdateProgramProgress = onUpdateProgramProgress
        self.onResetCrossfitWeek = onResetCrossfitWeek
        self.onOpenCrossfitSource = onOpenCrossfitSource
        self.onToggleCrossfitDone = onToggleCrossfitDone
        self.onUpdateCrossfitScore = onUpdateCrossfitScore
        self.onUpdateCrossfitNotes = onUpdateCrossfitNotes
        _selectedPhaseID = State(initialValue: snapshot.settings.currentPhase)
    }

    private var selectedPhase: WorkoutPhase? {
        snapshot.phases.first(where: { $0.id == selectedPhaseID }) ?? snapshot.currentPhase
    }

    private var currentPhaseWeek: Int {
        min(max(snapshot.weekContext().phaseWeek, 1), 9)
    }

    private var currentWeekLabel: String {
        currentPhaseWeek == 9 ? "Week 9 · Deload" : "Week \(currentPhaseWeek)"
    }

    private var phaseWeekBinding: Binding<Int> {
        Binding(
            get: { currentPhaseWeek },
            set: { onUpdateProgramProgress(snapshot.settings.currentPhase, $0) }
        )
    }

    private var recommendedDayIndex: Int? {
        snapshot.recommendedDayIndex()
    }

    private var completedDayNumbers: Set<Int> {
        snapshot.completedDayNumbersForCurrentProgramWeek()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Picker("Program section", selection: $selectedSubtab) {
                    ForEach(ProgramSubtab.allCases) { subtab in
                        Text(subtab.rawValue).tag(subtab)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Program section")

                if selectedSubtab == .program {
                    currentProgrammingCard
                    phaseSelector

                    if let phase = selectedPhase {
                        phaseOverview(phase)

                        ForEach(Array(phase.days.enumerated()), id: \.element.id) { index, day in
                            ProgramDayCard(
                                day: day,
                                isCurrent: phase.id == snapshot.settings.currentPhase && day.dayNum == snapshot.currentDay?.dayNum,
                                isRecommended: phase.id == snapshot.settings.currentPhase && index == recommendedDayIndex,
                                isCompletedThisWeek: phase.id == snapshot.settings.currentPhase && completedDayNumbers.contains(day.dayNum),
                                startAction: {
                                    onOpenProgramWorkout(phase.id, currentPhaseWeek, index)
                                }
                            )
                        }
                    }

                    trainingRules
                } else {
                    NativeCrossfitView(
                        snapshot: snapshot,
                        onResetWeek: onResetCrossfitWeek,
                        onOpenSource: onOpenCrossfitSource,
                        onToggleDone: onToggleCrossfitDone,
                        onUpdateScore: onUpdateCrossfitScore,
                        onUpdateNotes: onUpdateCrossfitNotes
                    )
                }
            }
            .padding(AppTheme.Spacing.l)
        }
        .background(AppTheme.dashboardGradient)
        .onChange(of: snapshot.settings.currentPhase) { _, phaseID in
            selectedPhaseID = phaseID
        }
    }

    private var currentProgrammingCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Current programming")
                        .font(.headline)
                        .foregroundStyle(.primary)

                    Text("\(snapshot.currentPhase?.label ?? "Program") · \(currentWeekLabel)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                workoutChip(snapshot.weekContext().isDeload ? "Deload" : "Active", style: snapshot.weekContext().isDeload ? .gold : .accent)
            }

            HStack(spacing: 12) {
                Menu {
                    ForEach(snapshot.phases) { phase in
                        Button {
                            selectedPhaseID = phase.id
                            onUpdateProgramProgress(phase.id, currentPhaseWeek)
                        } label: {
                            Text("\(phase.label) · \(phase.weekRange)")
                        }
                    }
                } label: {
                    Label(snapshot.currentPhase?.label ?? "Phase", systemImage: "square.stack.3d.up.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .tint(AppTheme.blue)

                Stepper(value: phaseWeekBinding, in: 1...9) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(currentWeekLabel)
                            .font(.subheadline.weight(.semibold))
                        Text("Phase week")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(18)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .stroke(AppTheme.border, lineWidth: 1)
        }
    }

    private var phaseSelector: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(snapshot.phases) { phase in
                    Button {
                        selectedPhaseID = phase.id
                    } label: {
                        Text(phase.label)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(selectedPhaseID == phase.id ? AppTheme.navy : .white.opacity(0.82))
                            .padding(.horizontal, 14)
                            .frame(minHeight: 40)
                            .background(
                                Capsule()
                                    .fill(selectedPhaseID == phase.id ? AppTheme.gold : Color.white.opacity(0.08))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func phaseOverview(_ phase: WorkoutPhase) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(phase.label)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)

                    Text(phase.weekRange)
                        .font(.body)
                        .foregroundStyle(.white.opacity(0.72))
                }

                Spacer()

                if phase.id == snapshot.settings.currentPhase {
                    workoutChip("Current", style: .gold)
                }
            }

            Text("Select any workout for the week. The recommended next day stays highlighted so you can keep the program order in view.")
                .font(.body)
                .foregroundStyle(.white.opacity(0.8))

            if phase.id != snapshot.settings.currentPhase {
                Button {
                    onOpenProgramWorkout(phase.id, currentPhaseWeek, 0)
                } label: {
                    Label("Start this phase", systemImage: "play.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent)
                .tint(.white)
                .foregroundStyle(AppTheme.navy)
            } else {
                Button(action: onOpenWorkout) {
                    Label(snapshot.isCurrentProgramWeekComplete() ? "Start another workout" : "Start recommended workout", systemImage: "figure.strengthtraining.traditional")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.gold)
                .foregroundStyle(AppTheme.navy)
            }
        }
        .padding(22)
        .background(
            LinearGradient(
                colors: [AppTheme.navy, AppTheme.blue.opacity(0.92)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 24)
        )
    }

    private var trainingRules: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Training rules")
                .font(.headline)

            ForEach(programRules, id: \.title) { rule in
                HStack(alignment: .top, spacing: 12) {
                    Text(rule.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 110, alignment: .leading)

                    Text(rule.detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if rule.title != programRules.last?.title {
                    Divider()
                }
            }
        }
        .padding(18)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .stroke(AppTheme.border, lineWidth: 1)
        }
    }

    private var programRules: [(title: String, detail: String)] {
        [
            ("Rep ranges", "Heavy lifts use 4-6 reps. Accessory work uses 8-10 where programmed."),
            ("Progression", "Add 10 pounds when you hit the top of the rep range."),
            ("Primary rest", "3-4 minutes for heavy barbell work."),
            ("Accessory rest", "90-120 seconds for assistance work."),
            ("Strength week", "Every fourth week trims set count while keeping the same loads."),
            ("Deload", "Week 9 of each phase is a no-lifting recovery week.")
        ]
    }
}

struct ProgramDayCard: View {
    let day: WorkoutDay
    let isCurrent: Bool
    let isRecommended: Bool
    let isCompletedThisWeek: Bool
    let startAction: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Day \(day.dayNum)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    Text(day.name)
                        .font(.title3.weight(.bold))
                        .fixedSize(horizontal: false, vertical: true)

                    Text("\(day.exerciseCount) exercises · \(day.workingSetCount) working sets")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 8) {
                    if isCompletedThisWeek {
                        workoutChip("Done", style: .gold)
                    } else if isRecommended {
                        workoutChip("Recommended", style: .accent)
                    } else if isCurrent {
                        workoutChip("Queued", style: .neutral)
                    }

                    Button(action: startAction) {
                        Label(isCompletedThisWeek ? "Repeat" : "Start", systemImage: isCompletedThisWeek ? "arrow.clockwise" : "play.fill")
                            .font(.subheadline.weight(.bold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(isRecommended ? AppTheme.gold : AppTheme.blue)
                    .foregroundStyle(isRecommended ? AppTheme.navy : .white)
                }
            }

            VStack(spacing: 10) {
                ForEach(day.exercises) { exercise in
                    HStack(alignment: .top, spacing: 10) {
                        Circle()
                            .fill(exercise.optional == true ? Color.secondary.opacity(0.35) : AppTheme.blue.opacity(0.82))
                            .frame(width: 8, height: 8)
                            .padding(.top, 6)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(exercise.name)
                                .font(.body.weight(exercise.warmup == true ? .semibold : .regular))
                                .foregroundStyle(exercise.optional == true ? .secondary : .primary)
                                .fixedSize(horizontal: false, vertical: true)

                            if exercise.isAbs != true {
                                Text("\(exercise.sets) sets · \(exercise.repRange) reps\(exercise.optional == true ? " · Optional" : "")")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .padding(18)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .stroke(cardBorderColor, lineWidth: isRecommended ? 1.5 : 1)
        }
    }

    private var cardBorderColor: Color {
        if isRecommended { return AppTheme.gold.opacity(0.55) }
        if isCompletedThisWeek { return AppTheme.gold.opacity(0.28) }
        if isCurrent { return AppTheme.blue.opacity(0.35) }
        return AppTheme.border
    }
}

private enum NativeHealthExportState: Equatable {
    case idle
    case saving
    case saved
    case failed

    var message: String {
        switch self {
        case .idle:
            "Ready to save to Apple Health"
        case .saving:
            "Saving workout to Apple Health…"
        case .saved:
            "Saved to Apple Health"
        case .failed:
            "Apple Health save failed"
        }
    }

    var systemImage: String {
        switch self {
        case .idle:
            "heart"
        case .saving:
            "arrow.triangle.2.circlepath"
        case .saved:
            "heart.fill"
        case .failed:
            "exclamationmark.triangle.fill"
        }
    }

    var color: Color {
        switch self {
        case .idle, .saving:
            .white.opacity(0.72)
        case .saved:
            .green
        case .failed:
            .orange
        }
    }
}

struct NativeLiveWorkoutView: View {
    let snapshot: WorkoutEngineSnapshot
    let onClose: () -> Void
    let onFinish: (WorkoutLoggedSession) -> Void

    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var liveActivity = WorkoutLiveActivityManager()
    @StateObject private var healthKit = HealthKitManager()
    @State private var startedAt = Date()
    @State private var workingLogs: [String: [NativeWorkoutSetLog]] = [:]
    @State private var warmupLogs: [String: Set<Int>] = [:]
    @State private var warmupSetLogs: [String: [NativeWorkoutSetLog]] = [:]
    @State private var skippedWarmups: [String: Set<Int>] = [:]
    @State private var skippedWorkingSets: [String: Set<Int>] = [:]
    @State private var activeRest: NativeWorkoutRest?
    @State private var restEndsAt: Date?
    @State private var restPausedRemaining: Int?
    @State private var restDurationOverride: Int?
    @State private var restNotificationID: String?
    @State private var remainingRest = 0
    @State private var sessionNote = ""
    @State private var finishedSummary: NativeWorkoutFinishedSummary?
    @State private var healthExportState: NativeHealthExportState = .idle

    private var workout: WorkoutDay? {
        snapshot.currentDay
    }

    private var phase: WorkoutPhase? {
        snapshot.currentPhase
    }

    private var steps: [NativeWorkoutStep] {
        guard let workout else { return [] }
        return NativeWorkoutStep.build(from: workout, workingLogs: workingLogs)
    }

    private var activeStepIndex: Int? {
        steps.firstIndex { !isComplete($0) }
    }

    private var activeStep: NativeWorkoutStep? {
        guard let activeStepIndex else { return nil }
        return steps[activeStepIndex]
    }

    private var nextStep: NativeWorkoutStep? {
        guard let activeStepIndex, steps.indices.contains(activeStepIndex + 1) else { return nil }
        return steps[activeStepIndex + 1]
    }

    private var completedStepCount: Int {
        steps.filter(isComplete).count
    }

    private var completedWorkingSetCount: Int {
        guard let workout else { return 0 }
        return workout.trainingExercises.reduce(0) { count, exercise in
            count + (workingLogs[exercise.name] ?? []).filter { $0.isDone && !$0.isSkipped }.count
        }
    }

    private var totalWorkingSetCount: Int {
        workout?.trainingExercises.reduce(0) { $0 + ($1.isAbs == true ? 0 : $1.sets) } ?? 0
    }

    private var progress: Double {
        guard !steps.isEmpty else { return 0 }
        return Double(completedStepCount) / Double(steps.count)
    }

    private var restDurationOptions: [Int] {
        [60, 90, 120, 150, 180, 210, 240, 300]
    }

    var body: some View {
        let canvas = AppTheme.PhoneCanvas.current

        ZStack {
            AppTheme.workoutCanvas
                .ignoresSafeArea()

            if let finishedSummary {
                finishedView(finishedSummary)
            } else if let workout {
                VStack(spacing: 0) {
                    header(workout)

                    ScrollView {
                        VStack(spacing: canvas.sectionSpacing) {
                            progressHeader(workout)

                            if let activeStep {
                                activeStepCard(activeStep)
                            } else {
                                readyToFinishCard(workout)
                            }

                            upcomingCard
                            notesCard
                        }
                        .frame(maxWidth: canvas.liveContentMaxWidth)
                        .padding(.horizontal, canvas.horizontalPadding)
                        .padding(.top, 14)
                        .padding(.bottom, canvas.liveBottomPadding)
                        .frame(maxWidth: .infinity)
                    }
                    .scrollIndicators(.hidden)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    bottomActionBar
                }
            } else {
                WorkoutSnapshotLoadingView(title: "Live Workout")
            }
        }
        .foregroundStyle(.white)
        .onAppear {
            if !restoreDraftIfAvailable() {
                startedAt = Date()
                initializeLogsIfNeeded()
                persistDraft()
            }
            requestRestNotificationPermission()
            WatchConnectivityManager.shared.activate()
            startLiveActivityIfNeeded()
            refreshRestRemaining()
            syncWatchState()
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            guard activeRest != nil else { return }
            refreshRestRemaining()
        }
        .onChange(of: workingLogs) { _, _ in persistDraft(); syncWatchState() }
        .onChange(of: warmupLogs) { _, _ in persistDraft(); syncWatchState() }
        .onChange(of: warmupSetLogs) { _, _ in persistDraft(); syncWatchState() }
        .onChange(of: skippedWarmups) { _, _ in persistDraft(); syncWatchState() }
        .onChange(of: skippedWorkingSets) { _, _ in persistDraft(); syncWatchState() }
        .onChange(of: activeRest) { _, _ in persistDraft(); syncWatchState() }
        .onChange(of: restEndsAt) { _, _ in persistDraft(); syncWatchState() }
        .onChange(of: restPausedRemaining) { _, _ in persistDraft(); syncWatchState() }
        .onChange(of: restDurationOverride) { _, _ in persistDraft() }
        .onChange(of: sessionNote) { _, _ in persistDraft() }
        .onChange(of: activeStep?.id) { _, _ in updateLiveActivity(); syncWatchState() }
        .onChange(of: completedStepCount) { _, _ in updateLiveActivity(); syncWatchState() }
        .onReceive(NotificationCenter.default.publisher(for: .watchLogSetRequested)) { _ in
            handleWatchLogSet()
        }
        .onReceive(NotificationCenter.default.publisher(for: .watchSkipSetRequested)) { _ in
            handleWatchSkipSet()
        }
        .onReceive(NotificationCenter.default.publisher(for: .watchStateSyncRequested)) { _ in
            syncWatchState()
        }
        .onReceive(NotificationCenter.default.publisher(for: .watchSetUpdateRequested)) { notification in
            handleWatchSetUpdate(notification.userInfo)
        }
        .onReceive(NotificationCenter.default.publisher(for: .watchRestToggleRequested)) { _ in
            toggleRestPause()
        }
        .onReceive(NotificationCenter.default.publisher(for: .watchRestExtendRequested)) { notification in
            let seconds = notification.userInfo?[WatchBridgePayload.restRemainingSecondsKey] as? Int ?? 30
            extendRest(by: seconds)
        }
        .onReceive(NotificationCenter.default.publisher(for: .watchRestSkipRequested)) { _ in
            clearRest()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                refreshRestRemaining()
                syncWatchState()
            } else {
                persistDraft()
            }
        }
    }

    private func header(_ workout: WorkoutDay) -> some View {
        HStack(spacing: 12) {
            Button(action: closeWorkout) {
                Image(systemName: "xmark")
                    .font(.headline)
                    .frame(width: 44, height: 44)
                    .background(Color.white.opacity(0.1), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close workout")
            .accessibilityHint("Saves your progress and returns to the workout screen.")

            VStack(alignment: .leading, spacing: 3) {
                Text(workout.name)
                    .font(.headline.weight(.bold))
                    .lineLimit(1)

                Text("\(completedWorkingSetCount)/\(totalWorkingSetCount) working sets")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.65))
            }

            Spacer()

            if let phase {
                workoutChip(phase.label.replacingOccurrences(of: "Phase ", with: "P"), style: .gold)
            }
        }
        .padding(.horizontal, AppTheme.PhoneCanvas.current.horizontalPadding)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(.ultraThinMaterial)
    }

    private func progressHeader(_ workout: WorkoutDay) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Guided workout")
                    .font(.title3.weight(.bold))

                Spacer()

                Text("\(completedStepCount)/\(steps.count) steps")
                    .font(.caption.weight(.heavy))
                    .foregroundStyle(AppTheme.softGold)
            }

            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.12))
                    Capsule()
                        .fill(AppTheme.gold)
                        .frame(width: max(12, proxy.size.width * progress))
                }
            }
            .frame(height: 9)

            Text("Day \(workout.dayNum) - current set, rest, and next action stay visible.")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.68))
        }
        .padding(16)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .stroke(AppTheme.glassBorder, lineWidth: 1)
        }
    }

    private func activeStepCard(_ step: NativeWorkoutStep) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    workoutChip(step.kind.title, style: step.kind.chipStyle)

                    Text(step.exerciseName)
                        .font(.system(size: AppTheme.PhoneCanvas.current.liveExerciseTitleSize, weight: .black, design: .rounded))
                        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(step.subtitle)
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.72))
                }

                Spacer(minLength: 12)

                Text("Step \(step.displayIndex(in: steps))")
                    .font(.caption.weight(.heavy))
                    .foregroundStyle(.white.opacity(0.58))
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(Color.white.opacity(0.08), in: Capsule())
            }

            if let preview = previousPerformancePreview(for: step) {
                Label(preview, systemImage: "clock.arrow.circlepath")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.78))
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
            }

            if let activeRest {
                restPanel(activeRest)
            } else {
                stepInputs(step)
            }

            if step.kind == .warmup {
                Text("Warmups are logged for flow and timing only. They do not change working-set volume or PR history.")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.62))
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .padding(AppTheme.PhoneCanvas.current.cardPadding)
        .background(
            LinearGradient(
                colors: [
                    step.kind == .warmup ? AppTheme.gold.opacity(0.16) : AppTheme.electricBlue.opacity(0.16),
                    Color.white.opacity(0.06)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 24)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 24)
                .stroke(step.kind == .warmup ? AppTheme.gold.opacity(0.32) : AppTheme.electricBlue.opacity(0.28), lineWidth: 1)
        }
    }

    @ViewBuilder
    private func stepInputs(_ step: NativeWorkoutStep) -> some View {
        switch step.kind {
        case .warmup:
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    NativeWorkoutMetricPanel(title: "Prescribed", value: "\(formatWholeNumber(step.targetWeight)) lb", subtitle: "\(step.targetRepsText) reps")
                    NativeWorkoutMetricPanel(title: "Rest after", value: step.restLabel ?? "1 min", subtitle: "then next step")
                }

                NativeWorkoutWeightInput(
                    title: "Actual warm-up weight",
                    value: warmupWeightBinding(for: step)
                )

                NativeWorkoutRepsInput(
                    title: "Actual warm-up reps",
                    value: warmupRepsBinding(for: step)
                )

                NativeWorkoutWeightInput(
                    title: "Working-set weight",
                    value: workingWeightBinding(for: step.exerciseName)
                )
            }

        case .work:
            VStack(spacing: 12) {
                NativeWorkoutWeightInput(
                    title: step.bodyweight ? "Added weight" : "Weight",
                    value: workingSetWeightBinding(for: step)
                )

                NativeWorkoutRepsInput(
                    title: "Reps",
                    value: workingSetRepsBinding(for: step)
                )
            }

        case .abs:
            Text("Complete the full circuit round, then log it here. Rest follows the same guided flow.")
                .font(.headline)
                .foregroundStyle(.white.opacity(0.72))
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
        }
    }

    private func restPanel(_ rest: NativeWorkoutRest) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(restPausedRemaining == nil ? "Resting now" : "Rest paused")
                        .font(.caption.weight(.heavy))
                        .foregroundStyle(Color.green.opacity(0.9))

                    Text("From \(rest.fromLabel)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.76))

                    if !rest.nextLabel.isEmpty {
                        Text("Next \(rest.nextLabel)")
                            .font(.subheadline.weight(.bold))
                    }
                }

                Spacer()

                Text(formatRestTime(remainingRest))
                    .font(.system(size: AppTheme.PhoneCanvas.current.restTimerSize, weight: .black, design: .rounded))
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    .monospacedDigit()
                    .foregroundStyle(Color.green)
            }

            HStack(spacing: 10) {
                Button {
                    toggleRestPause()
                } label: {
                    Label(restPausedRemaining == nil ? "Pause" : "Resume", systemImage: restPausedRemaining == nil ? "pause.fill" : "play.fill")
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(.bordered)
                .tint(.white.opacity(0.9))

                Button {
                    extendRest(by: 30)
                } label: {
                    Label("30 sec", systemImage: "plus")
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(.bordered)
                .tint(.white.opacity(0.9))
            }

            HStack(spacing: 10) {
                Menu {
                    ForEach(restDurationOptions, id: \.self) { seconds in
                        Button(formatRestTime(seconds)) {
                            changeRestDuration(to: seconds)
                        }
                    }
                } label: {
                    Label("Duration", systemImage: "timer")
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(.bordered)
                .tint(.white.opacity(0.9))

                Button {
                    clearRest()
                } label: {
                    Label(remainingRest > 0 ? "Skip rest" : "Continue", systemImage: "forward.fill")
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.green)
                .foregroundStyle(AppTheme.navy)
            }
        }
        .padding(AppTheme.PhoneCanvas.current.cardPadding)
        .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .stroke(Color.green.opacity(0.26), lineWidth: 1)
        }
    }

    private func warmupWeightBinding(for step: NativeWorkoutStep) -> Binding<Double> {
        Binding(
            get: { warmupLog(for: step).weight },
            set: { updateWarmupLog(step, weight: max(0, $0)) }
        )
    }

    private func warmupRepsBinding(for step: NativeWorkoutStep) -> Binding<Int> {
        Binding(
            get: { warmupLog(for: step).reps },
            set: { updateWarmupLog(step, reps: max(0, $0)) }
        )
    }

    private func workingWeightBinding(for exerciseName: String) -> Binding<Double> {
        Binding(
            get: { workingWeight(for: exerciseName) },
            set: { setWorkingWeight(max(0, $0), for: exerciseName) }
        )
    }

    private func workingSetWeightBinding(for step: NativeWorkoutStep) -> Binding<Double> {
        Binding(
            get: { log(for: step).weight },
            set: { updateWorkingLog(step, weight: max(0, $0)) }
        )
    }

    private func workingSetRepsBinding(for step: NativeWorkoutStep) -> Binding<Int> {
        Binding(
            get: { log(for: step).reps },
            set: { updateWorkingLog(step, reps: max(0, $0)) }
        )
    }

    private var upcomingCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Workout flow")
                    .font(.headline)

                Spacer()

                Text("\(completedWorkingSetCount)/\(totalWorkingSetCount) sets")
                    .font(.caption.weight(.heavy))
                    .foregroundStyle(.secondary)
            }
            .padding(16)

            let start = activeStepIndex == nil ? 0 : max(0, (activeStepIndex ?? steps.count) - 4)
            let visible = Array(steps.enumerated()).filter { index, _ in
                activeStepIndex == nil || (index >= start && index < start + 8)
            }

            ForEach(visible, id: \.element.id) { index, step in
                if isComplete(step) {
                    Button {
                        reopen(step)
                    } label: {
                        NativeWorkoutStepRow(
                            index: index + 1,
                            step: step,
                            detail: rowDetail(for: step),
                            isActive: index == activeStepIndex,
                            isRestingNext: activeRest?.nextLabel == step.label,
                            isComplete: true,
                            isSkipped: isSkipped(step),
                            isEditable: true
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Edit \(step.label)")
                    .accessibilityHint("Reopens this completed or skipped set so you can change and log it again.")
                } else {
                    NativeWorkoutStepRow(
                        index: index + 1,
                        step: step,
                        detail: rowDetail(for: step),
                        isActive: index == activeStepIndex,
                        isRestingNext: activeRest?.nextLabel == step.label,
                        isComplete: false,
                        isSkipped: false,
                        isEditable: false
                    )
                }

                if step.id != visible.last?.element.id {
                    Divider()
                        .background(AppTheme.border)
                }
            }
        }
        .foregroundStyle(.primary)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 20))
        .overlay {
            RoundedRectangle(cornerRadius: 20)
                .stroke(AppTheme.border, lineWidth: 1)
        }
    }

    private var notesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Session notes")
                .font(.headline)

            TextEditor(text: $sessionNote)
                .frame(minHeight: AppTheme.PhoneCanvas.current.notesMinHeight)
                .scrollContentBackground(.hidden)
                .padding(10)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        }
        .foregroundStyle(.primary)
        .padding(16)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 20))
    }

    private func readyToFinishCard(_ workout: WorkoutDay) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            workoutChip("All Sets Complete", style: .accent)

            Text("Ready to finish")
                .font(.system(size: 30, weight: .black, design: .rounded))
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)

            Text("Save this session to your existing workout history and advance to the next program day.")
                .font(.headline)
                .foregroundStyle(.white.opacity(0.72))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 24))
        .overlay {
            RoundedRectangle(cornerRadius: 24)
                .stroke(AppTheme.glassBorder, lineWidth: 1)
        }
    }

    private var bottomActionBar: some View {
        VStack(spacing: 10) {
            if let activeStep {
                Button {
                    if activeRest != nil {
                        clearRest()
                    } else {
                        complete(activeStep)
                    }
                } label: {
                    Label(primaryActionTitle(for: activeStep), systemImage: activeRest == nil ? "checkmark" : "forward.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: AppTheme.PhoneCanvas.current.primaryActionHeight)
                }
                .buttonStyle(.borderedProminent)
                .tint(activeStep.kind == .warmup ? Color.green : AppTheme.gold)
                .foregroundStyle(AppTheme.navy)
                .disabled(activeRest == nil && !canComplete(activeStep))

                if activeRest == nil {
                    Button {
                        skip(activeStep)
                    } label: {
                        Text(activeStep.kind == .warmup ? "Skip warmup" : "Skip set")
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity, minHeight: AppTheme.PhoneCanvas.current.secondaryActionHeight)
                            .foregroundStyle(.white.opacity(0.76))
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
                    }
                    .buttonStyle(.plain)
                }
            } else {
                Button {
                    finishWorkout()
                } label: {
                    Label("Finish Session", systemImage: "checkmark.seal.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: AppTheme.PhoneCanvas.current.primaryActionHeight)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.green)
                .foregroundStyle(AppTheme.navy)
            }
        }
        .frame(maxWidth: AppTheme.PhoneCanvas.current.liveContentMaxWidth)
        .padding(.horizontal, AppTheme.PhoneCanvas.current.horizontalPadding)
        .padding(.top, 12)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial)
    }

    private func finishedView(_ summary: NativeWorkoutFinishedSummary) -> some View {
        VStack(spacing: 20) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 70))
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                .foregroundStyle(AppTheme.gold)

            VStack(spacing: 6) {
                Text("Session Complete")
                    .font(.system(size: 32, weight: .black, design: .rounded))
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)

                Text(summary.workoutName)
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.68))
            }

            HStack(spacing: 10) {
                NativeWorkoutMetricPanel(title: "Duration", value: summary.durationText, subtitle: "total time")
                NativeWorkoutMetricPanel(title: "Volume", value: formatCompactVolume(summary.volume), subtitle: "lb")
                NativeWorkoutMetricPanel(title: "PRs", value: "\(summary.prs.count)", subtitle: "new")
            }

            if !summary.nextWorkoutLabel.isEmpty {
                Text("Up next: \(summary.nextWorkoutLabel)")
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.76))
                    .padding(14)
                    .frame(maxWidth: .infinity)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
            }

            Label(healthExportState.message, systemImage: healthExportState.systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(healthExportState.color)

            if healthExportState == .failed {
                Button {
                    exportToHealth(summary.session)
                } label: {
                    Label("Retry Apple Health", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(.bordered)
                .tint(.white)
            }

            Button {
                liveActivity.end()
                onFinish(summary.session)
            } label: {
                Text("Done")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 56)
            }
            .buttonStyle(.borderedProminent)
            .tint(AppTheme.gold)
            .foregroundStyle(AppTheme.navy)
            .disabled(healthExportState == .saving)
        }
        .padding(24)
    }

    private func initializeLogsIfNeeded() {
        guard let workout else { return }

        var initial: [String: [NativeWorkoutSetLog]] = [:]
        for exercise in workout.exercises where exercise.isAbs != true {
            let previousSets = previousWorkingSets(for: exercise.name)
            let fallbackWeight = topWorkingSetWeight(for: exercise.name) ?? 0
            let fallbackReps = topRepTarget(for: exercise.repRange)
            let existingLogs = workingLogs[exercise.name] ?? []

            initial[exercise.name] = (0..<exercise.sets).map { index in
                if var existing = existingLogs[safe: index] {
                    // A snapshot refresh used to be able to change the workout while
                    // preserving the old view state. Repair missing zero weights from
                    // history, but keep any real in-progress edits and completed sets.
                    if !existing.isDone,
                       exercise.bodyweight != true,
                       existing.weight <= 0 {
                        existing.weight = previousSets[safe: index]?.weight ?? fallbackWeight
                    }
                    return existing
                }

                let previous = previousSets[safe: index]
                return NativeWorkoutSetLog(
                    weight: previous?.weight ?? fallbackWeight,
                    reps: previous?.reps ?? fallbackReps,
                    isDone: false,
                    isSkipped: false
                )
            }
        }

        // Keep the active draft scoped to the workout it claims to represent.
        // This also repairs older drafts whose logs came from a different day.
        workingLogs = initial
        let exerciseNames = Set(workout.exercises.map(\.name))
        warmupLogs = warmupLogs.filter { exerciseNames.contains($0.key) }
        warmupSetLogs = warmupSetLogs.filter { exerciseNames.contains($0.key) }
        skippedWarmups = skippedWarmups.filter { exerciseNames.contains($0.key) }
        skippedWorkingSets = skippedWorkingSets.filter { exerciseNames.contains($0.key) }
        initializeWarmupLogsIfNeeded()
    }

    private func initializeWarmupLogsIfNeeded() {
        guard let workout else { return }

        var nextWarmupLogs = warmupSetLogs
        let warmupSteps = NativeWorkoutStep.build(from: workout, workingLogs: workingLogs).filter { $0.kind == .warmup }
        let grouped = Dictionary(grouping: warmupSteps, by: \.exerciseName)

        for (exerciseName, steps) in grouped {
            var logs = nextWarmupLogs[exerciseName] ?? []
            let orderedSteps = steps.sorted { $0.setIndex < $1.setIndex }

            for step in orderedSteps {
                let defaultLog = NativeWorkoutSetLog(
                    weight: step.targetWeight,
                    reps: step.targetReps,
                    isDone: warmupLogs[exerciseName]?.contains(step.setIndex) == true,
                    isSkipped: skippedWarmups[exerciseName]?.contains(step.setIndex) == true
                )

                if logs.indices.contains(step.setIndex) {
                    if !logs[step.setIndex].isDone {
                        // Populate an uninitialized legacy draft without clobbering
                        // an actual warm-up value the user has already entered.
                        if logs[step.setIndex].weight <= 0, step.targetWeight > 0 {
                            logs[step.setIndex].weight = step.targetWeight
                        }
                        if logs[step.setIndex].reps <= 0 {
                            logs[step.setIndex].reps = step.targetReps
                        }
                    }
                } else {
                    logs.append(defaultLog)
                }
            }

            nextWarmupLogs[exerciseName] = logs
        }

        warmupSetLogs = nextWarmupLogs
    }

    @discardableResult
    private func restoreDraftIfAvailable() -> Bool {
        guard
            let rawDraft = WorkoutNativeStorage.value(for: "bf5_active_workout"),
            let data = rawDraft.data(using: .utf8),
            let draft = try? JSONDecoder().decode(NativeActiveWorkoutDraft.self, from: data),
            draft.phase == phase?.id,
            draft.dayIndex == snapshot.settings.currentDayIndex,
            draft.workoutName == nil || draft.workoutName == workout?.name,
            draft.workoutDayNumber == nil || draft.workoutDayNumber == workout?.dayNum
        else {
            return false
        }

        startedAt = draft.startedAt
        workingLogs = draft.workingLogs
        warmupLogs = draft.warmupLogs
        warmupSetLogs = draft.warmupSetLogs ?? [:]
        skippedWarmups = draft.skippedWarmups
        skippedWorkingSets = draft.skippedWorkingSets
        restDurationOverride = draft.restDurationOverride
        sessionNote = draft.sessionNote

        if let rest = draft.activeRest {
            activeRest = rest
            restEndsAt = draft.restEndsAt
            restPausedRemaining = draft.restPausedRemaining
            refreshRestRemaining()
        } else {
            activeRest = nil
            restEndsAt = nil
            restPausedRemaining = nil
            remainingRest = 0
        }

        // Always reconcile. Older drafts can be nonempty while containing a
        // different workout's exercise keys, which otherwise makes input
        // bindings silently fail and leaves warm-up weights at zero.
        initializeLogsIfNeeded()
        persistDraft()
        return true
    }

    private func persistDraft() {
        guard
            finishedSummary == nil,
            let phaseID = phase?.id,
            workout != nil,
            !workingLogs.isEmpty
        else {
            return
        }

        let draft = NativeActiveWorkoutDraft(
            nativeVersion: 3,
            phase: phaseID,
            dayIndex: snapshot.settings.currentDayIndex,
            workoutName: workout?.name,
            workoutDayNumber: workout?.dayNum,
            startedAt: startedAt,
            workingLogs: workingLogs,
            warmupLogs: warmupLogs,
            warmupSetLogs: warmupSetLogs,
            skippedWarmups: skippedWarmups,
            skippedWorkingSets: skippedWorkingSets,
            activeRest: activeRest,
            restEndsAt: restEndsAt,
            restPausedRemaining: restPausedRemaining,
            restDurationOverride: restDurationOverride,
            sessionNote: sessionNote,
            savedAt: Date()
        )

        guard
            let data = try? JSONEncoder().encode(draft),
            let encoded = String(data: data, encoding: .utf8)
        else {
            return
        }

        WorkoutNativeStorage.save(key: "bf5_active_workout", value: encoded)
    }

    private func log(for step: NativeWorkoutStep) -> NativeWorkoutSetLog {
        workingLogs[step.exerciseName]?[safe: step.setIndex] ?? NativeWorkoutSetLog(weight: 0, reps: 0, isDone: false, isSkipped: false)
    }

    private func warmupLog(for step: NativeWorkoutStep) -> NativeWorkoutSetLog {
        warmupSetLogs[step.exerciseName]?[safe: step.setIndex]
            ?? NativeWorkoutSetLog(weight: step.targetWeight, reps: step.targetReps, isDone: false, isSkipped: false)
    }

    private func workingWeight(for exerciseName: String) -> Double {
        workingLogs[exerciseName]?.first?.weight ?? 0
    }

    private func setWorkingWeight(_ weight: Double, for exerciseName: String) {
        guard var logs = workingLogs[exerciseName] else { return }
        for index in logs.indices where !logs[index].isDone {
            logs[index].weight = weight
        }
        workingLogs[exerciseName] = logs
        initializeWarmupLogsIfNeeded()
    }

    private func updateWorkingLog(_ step: NativeWorkoutStep, weight: Double? = nil, reps: Int? = nil) {
        var logs = workingLogs[step.exerciseName] ?? []
        while logs.count <= step.setIndex {
            logs.append(
                NativeWorkoutSetLog(
                    weight: step.targetWeight,
                    reps: topRepTarget(for: step.exercise.repRange),
                    isDone: false,
                    isSkipped: false
                )
            )
        }
        if let weight {
            logs[step.setIndex].weight = weight
        }
        if let reps {
            logs[step.setIndex].reps = reps
        }
        workingLogs[step.exerciseName] = logs
    }

    private func updateWarmupLog(_ step: NativeWorkoutStep, weight: Double? = nil, reps: Int? = nil) {
        initializeWarmupLogsIfNeeded()
        var logs = warmupSetLogs[step.exerciseName] ?? []
        while logs.count <= step.setIndex {
            logs.append(NativeWorkoutSetLog(weight: step.targetWeight, reps: step.targetReps, isDone: false, isSkipped: false))
        }
        if let weight {
            logs[step.setIndex].weight = weight
        }
        if let reps {
            logs[step.setIndex].reps = reps
        }
        warmupSetLogs[step.exerciseName] = logs
    }

    private func updateLogFromWatch(_ step: NativeWorkoutStep, weight: Double, reps: Int) {
        switch step.kind {
        case .warmup:
            updateWarmupLog(step, weight: min(max(weight, 0), 1000), reps: min(max(reps, 0), 100))
        case .work:
            updateWorkingLog(step, weight: min(max(weight, 0), 1000), reps: min(max(reps, 0), 100))
        case .abs:
            break
        }
    }

    private func canComplete(_ step: NativeWorkoutStep) -> Bool {
        switch step.kind {
        case .warmup:
            return warmupLog(for: step).reps > 0
        case .abs:
            return true
        case .work:
            let setLog = log(for: step)
            if setLog.reps <= 0 { return false }
            return step.bodyweight || setLog.weight > 0
        }
    }

    private func complete(_ step: NativeWorkoutStep) {
        switch step.kind {
        case .warmup:
            warmupLogs[step.exerciseName, default: []].insert(step.setIndex)
            var logs = warmupSetLogs[step.exerciseName] ?? []
            while logs.count <= step.setIndex {
                logs.append(NativeWorkoutSetLog(weight: step.targetWeight, reps: step.targetReps, isDone: false, isSkipped: false))
            }
            logs[step.setIndex].isDone = true
            logs[step.setIndex].isSkipped = false
            warmupSetLogs[step.exerciseName] = logs
        case .work:
            guard var logs = workingLogs[step.exerciseName], logs.indices.contains(step.setIndex) else { return }
            logs[step.setIndex].isDone = true
            logs[step.setIndex].isSkipped = false
            workingLogs[step.exerciseName] = logs
        case .abs:
            guard var logs = workingLogs[step.exerciseName] else {
                workingLogs[step.exerciseName] = [NativeWorkoutSetLog(weight: 0, reps: 0, isDone: true, isSkipped: false)]
                startRest(from: step)
                return
            }
            if logs.isEmpty {
                logs = [NativeWorkoutSetLog(weight: 0, reps: 0, isDone: true, isSkipped: false)]
            } else {
                logs[0].isDone = true
                logs[0].isSkipped = false
            }
            workingLogs[step.exerciseName] = logs
        }

        UINotificationFeedbackGenerator().notificationOccurred(.success)
        startRest(from: step)
        syncWatchState()
    }

    private func skip(_ step: NativeWorkoutStep) {
        switch step.kind {
        case .warmup:
            warmupLogs[step.exerciseName, default: []].insert(step.setIndex)
            skippedWarmups[step.exerciseName, default: []].insert(step.setIndex)
            var logs = warmupSetLogs[step.exerciseName] ?? []
            while logs.count <= step.setIndex {
                logs.append(NativeWorkoutSetLog(weight: step.targetWeight, reps: step.targetReps, isDone: false, isSkipped: false))
            }
            logs[step.setIndex].isDone = true
            logs[step.setIndex].isSkipped = true
            warmupSetLogs[step.exerciseName] = logs
        case .work, .abs:
            skippedWorkingSets[step.exerciseName, default: []].insert(step.setIndex)
            if var logs = workingLogs[step.exerciseName], logs.indices.contains(step.setIndex) {
                logs[step.setIndex].isDone = true
                logs[step.setIndex].isSkipped = true
                workingLogs[step.exerciseName] = logs
            } else {
                workingLogs[step.exerciseName] = [NativeWorkoutSetLog(weight: 0, reps: 0, isDone: true, isSkipped: true)]
            }
        }

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        clearRest()
        syncWatchState()
    }

    private func reopen(_ step: NativeWorkoutStep) {
        switch step.kind {
        case .warmup:
            warmupLogs[step.exerciseName, default: []].remove(step.setIndex)
            skippedWarmups[step.exerciseName, default: []].remove(step.setIndex)

            var logs = warmupSetLogs[step.exerciseName] ?? []
            while logs.count <= step.setIndex {
                logs.append(
                    NativeWorkoutSetLog(
                        weight: step.targetWeight,
                        reps: step.targetReps,
                        isDone: false,
                        isSkipped: false
                    )
                )
            }
            logs[step.setIndex].isDone = false
            logs[step.setIndex].isSkipped = false
            if logs[step.setIndex].weight <= 0, step.targetWeight > 0 {
                logs[step.setIndex].weight = step.targetWeight
            }
            if logs[step.setIndex].reps <= 0 {
                logs[step.setIndex].reps = step.targetReps
            }
            warmupSetLogs[step.exerciseName] = logs

        case .work:
            skippedWorkingSets[step.exerciseName, default: []].remove(step.setIndex)

            var logs = workingLogs[step.exerciseName] ?? []
            while logs.count <= step.setIndex {
                logs.append(
                    NativeWorkoutSetLog(
                        weight: step.targetWeight,
                        reps: topRepTarget(for: step.exercise.repRange),
                        isDone: false,
                        isSkipped: false
                    )
                )
            }
            logs[step.setIndex].isDone = false
            logs[step.setIndex].isSkipped = false
            if logs[step.setIndex].weight <= 0,
               step.bodyweight == false {
                logs[step.setIndex].weight =
                    previousSet(for: step)?.weight
                    ?? topWorkingSetWeight(for: step.exerciseName)
                    ?? 0
            }
            if logs[step.setIndex].reps <= 0 {
                logs[step.setIndex].reps =
                    previousSet(for: step)?.reps
                    ?? topRepTarget(for: step.exercise.repRange)
            }
            workingLogs[step.exerciseName] = logs

        case .abs:
            skippedWorkingSets[step.exerciseName, default: []].remove(step.setIndex)
            var logs = workingLogs[step.exerciseName] ?? []
            if logs.isEmpty {
                logs = [NativeWorkoutSetLog(weight: 0, reps: 0, isDone: false, isSkipped: false)]
            } else {
                logs[0].isDone = false
                logs[0].isSkipped = false
            }
            workingLogs[step.exerciseName] = logs
        }

        clearRest()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        syncWatchState()
    }

    private func isComplete(_ step: NativeWorkoutStep) -> Bool {
        switch step.kind {
        case .warmup:
            return warmupLogs[step.exerciseName]?.contains(step.setIndex) == true
        case .work, .abs:
            return workingLogs[step.exerciseName]?[safe: step.setIndex]?.isDone == true
                || skippedWorkingSets[step.exerciseName]?.contains(step.setIndex) == true
        }
    }

    private func isSkipped(_ step: NativeWorkoutStep) -> Bool {
        switch step.kind {
        case .warmup:
            return warmupSetLogs[step.exerciseName]?[safe: step.setIndex]?.isSkipped == true
                || skippedWarmups[step.exerciseName]?.contains(step.setIndex) == true
        case .work, .abs:
            return workingLogs[step.exerciseName]?[safe: step.setIndex]?.isSkipped == true
                || skippedWorkingSets[step.exerciseName]?.contains(step.setIndex) == true
        }
    }

    private func rowDetail(for step: NativeWorkoutStep) -> String {
        if isSkipped(step) {
            return "Skipped"
        }

        switch step.kind {
        case .warmup:
            if isComplete(step) {
                let actual = warmupLog(for: step)
                return "Logged \(formatWholeNumber(actual.weight)) lb x \(actual.reps)"
            }
            return "Warmup from last top set: \(formatWholeNumber(step.targetWeight)) lb x \(step.targetRepsText)"
        case .work:
            if isComplete(step) {
                let actual = log(for: step)
                return "Logged \(formatWholeNumber(actual.weight)) lb x \(actual.reps)"
            }
            if let previous = previousSet(for: step) {
                return "Last time \(formatWholeNumber(previous.weight)) lb x \(previous.reps) · target \(step.exercise.repRange)"
            }
            return "No last set logged · target \(step.exercise.repRange)"
        case .abs:
            return isComplete(step) ? "Circuit completed" : "Complete the circuit round"
        }
    }

    private func previousPerformancePreview(for step: NativeWorkoutStep) -> String? {
        switch step.kind {
        case .warmup:
            guard let topWeight = topWorkingSetWeight(for: step.exerciseName), topWeight > 0 else { return nil }
            return "Warmups calculated from last top working set: \(formatWholeNumber(topWeight)) lb"
        case .work:
            if let previous = previousSet(for: step) {
                return "Last time set \(step.setIndex + 1): \(formatWholeNumber(previous.weight)) lb x \(previous.reps)"
            }
            guard let topWeight = topWorkingSetWeight(for: step.exerciseName), topWeight > 0 else { return nil }
            return "Last top working set: \(formatWholeNumber(topWeight)) lb"
        case .abs:
            return nil
        }
    }

    private func startRest(from step: NativeWorkoutStep) {
        guard let next = nextIncompleteStep(after: step) else {
            clearRest()
            return
        }

        let defaultSeconds = step.kind == .warmup ? step.restSeconds : restSeconds(for: step.exercise)
        let seconds = restDurationOverride ?? defaultSeconds
        activeRest = NativeWorkoutRest(fromLabel: step.label, nextLabel: next.label, duration: seconds)
        restPausedRemaining = nil
        restEndsAt = Date().addingTimeInterval(TimeInterval(seconds))
        remainingRest = seconds
        scheduleRestCompleteNotification(seconds: seconds)
        NotificationCenter.default.post(
            name: .watchRestStarted,
            object: nil,
            userInfo: ["remainingSeconds": seconds]
        )
        updateLiveActivity()
    }

    private func nextIncompleteStep(after step: NativeWorkoutStep) -> NativeWorkoutStep? {
        guard let index = steps.firstIndex(where: { $0.id == step.id }) else { return nil }
        return steps.dropFirst(index + 1).first { !isComplete($0) }
    }

    private func clearRest() {
        cancelRestCompleteNotification()
        activeRest = nil
        restEndsAt = nil
        restPausedRemaining = nil
        remainingRest = 0
        updateLiveActivity()
        syncWatchState()
    }

    private func refreshRestRemaining() {
        guard activeRest != nil else {
            remainingRest = 0
            restEndsAt = nil
            restPausedRemaining = nil
            return
        }

        if let restPausedRemaining {
            remainingRest = restPausedRemaining
            return
        }

        guard let restEndsAt else {
            remainingRest = 0
            return
        }

        let remaining = max(0, Int(ceil(restEndsAt.timeIntervalSinceNow)))
        remainingRest = remaining
        if remaining == 0 {
            clearRest()
        } else {
            updateLiveActivity()
        }
    }

    private func toggleRestPause() {
        guard activeRest != nil else { return }

        if let paused = restPausedRemaining {
            restPausedRemaining = nil
            restEndsAt = Date().addingTimeInterval(TimeInterval(paused))
            scheduleRestCompleteNotification(seconds: paused)
        } else {
            refreshRestRemaining()
            restPausedRemaining = remainingRest
            restEndsAt = nil
            cancelRestCompleteNotification()
        }
        updateLiveActivity()
    }

    private func extendRest(by seconds: Int) {
        guard activeRest != nil else { return }

        if let paused = restPausedRemaining {
            restPausedRemaining = paused + seconds
            remainingRest = paused + seconds
        } else {
            let currentEnd = restEndsAt ?? Date()
            restEndsAt = max(Date(), currentEnd).addingTimeInterval(TimeInterval(seconds))
            refreshRestRemaining()
            scheduleRestCompleteNotification(seconds: remainingRest)
        }
        updateLiveActivity()
    }

    private func changeRestDuration(to seconds: Int) {
        restDurationOverride = seconds
        guard activeRest != nil else { return }

        activeRest = activeRest.map {
            NativeWorkoutRest(fromLabel: $0.fromLabel, nextLabel: $0.nextLabel, duration: seconds)
        }
        restPausedRemaining = nil
        restEndsAt = Date().addingTimeInterval(TimeInterval(seconds))
        remainingRest = seconds
        scheduleRestCompleteNotification(seconds: seconds)
        updateLiveActivity()
    }

    private func requestRestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    private func scheduleRestCompleteNotification(seconds: Int) {
        cancelRestCompleteNotification()
        guard seconds > 0 else { return }

        let identifier = "native-rest-\(UUID().uuidString)"
        restNotificationID = identifier

        let content = UNMutableNotificationContent()
        content.title = "Rest complete"
        content.body = "Your next set is ready."
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: TimeInterval(max(1, seconds)), repeats: false)
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request)
    }

    private func cancelRestCompleteNotification() {
        guard let restNotificationID else { return }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [restNotificationID])
        self.restNotificationID = nil
    }

    private func startLiveActivityIfNeeded() {
        guard let workout else { return }
        liveActivity.start(
            workoutName: workout.name,
            exerciseName: activeStep?.exerciseName ?? workout.name,
            setProgress: "\(completedStepCount)/\(steps.count)"
        )
        updateLiveActivity()
    }

    private func updateLiveActivity() {
        liveActivity.update(
            exerciseName: activeStep?.exerciseName ?? "Workout complete",
            setProgress: "\(completedStepCount)/\(steps.count)",
            restEndsAt: restPausedRemaining == nil ? restEndsAt : nil
        )
    }

    private func primaryActionTitle(for step: NativeWorkoutStep) -> String {
        if activeRest != nil {
            return "Skip rest and start next"
        }

        switch step.kind {
        case .warmup:
            return "Log Warmup"
        case .work:
            return "Log Set"
        case .abs:
            return "Complete Circuit"
        }
    }

    private func finishWorkout() {
        guard let workout else { return }

        cancelRestCompleteNotification()
        liveActivity.end()
        WatchConnectivityManager.shared.sendWorkoutEnded()
        let endedAt = Date()
        let duration = endedAt.timeIntervalSince(startedAt)
        let completedAt = ISO8601DateFormatter().string(from: endedAt)
        let loggedExercises = workout.exercises.map { exercise in
            WorkoutLoggedExercise(
                name: exercise.name,
                bodyweight: exercise.bodyweight == true,
                sets: loggedSets(for: exercise)
            )
        }
        let volume = loggedExercises.reduce(0.0) { total, exercise in
            total + exercise.sets.reduce(0.0) { setTotal, set in
                guard set.skipped != true else { return setTotal }
                let weight = set.weight ?? 0
                let reps = Double(set.reps ?? 0)
                return setTotal + (weight * reps)
            }
        }
        let prs = workout.exercises.compactMap { exercise -> String? in
            guard let currentBest = bestSet(from: loggedSets(for: exercise)) else { return nil }
            let previous = snapshot.stats(for: exercise.name)
            if currentBest.estimatedOneRepMax > (previous?.bestOneRepMax ?? 0) { return exercise.name }
            if currentBest.weight > (previous?.bestWeight ?? 0) { return exercise.name }
            if currentBest.volume > (previous?.bestVolume ?? 0) { return exercise.name }
            return nil
        }
        let nextWorkout = nextWorkoutLabel(afterCompleting: workout)
        let session = WorkoutLoggedSession(
            completedAt: completedAt,
            sessionId: "\(dateKey(for: Date()))-\(Int(Date().timeIntervalSince1970 * 1000))",
            phase: phase?.id,
            dayNum: workout.dayNum,
            dayName: workout.name,
            duration: duration,
            volume: volume,
            prsHit: prs,
            notes: sessionNote.trimmingCharacters(in: .whitespacesAndNewlines),
            exercises: loggedExercises
        )

        finishedSummary = NativeWorkoutFinishedSummary(
            session: session,
            workoutName: workout.name,
            duration: duration,
            volume: volume,
            prs: prs,
            nextWorkoutLabel: nextWorkout
        )
        exportToHealth(session, endedAt: endedAt)
    }

    private func exportToHealth(_ session: WorkoutLoggedSession, endedAt: Date = Date()) {
        healthExportState = .saving
        Task {
            do {
                try await healthKit.exportWorkout(session, startedAt: startedAt, endedAt: endedAt)
                healthExportState = .saved
            } catch {
                healthExportState = .failed
            }
        }
    }

    private func closeWorkout() {
        cancelRestCompleteNotification()
        liveActivity.end()
        WatchConnectivityManager.shared.sendWorkoutEnded()
        persistDraft()
        onClose()
    }

    private func handleWatchLogSet() {
        if activeRest != nil {
            clearRest()
            return
        }
        guard let activeStep, canComplete(activeStep) else {
            syncWatchState()
            return
        }
        complete(activeStep)
    }

    private func handleWatchSkipSet() {
        if activeRest != nil {
            clearRest()
            return
        }
        guard let activeStep else {
            syncWatchState()
            return
        }
        skip(activeStep)
    }

    private func handleWatchSetUpdate(_ userInfo: [AnyHashable: Any]?) {
        guard activeRest == nil, let activeStep else {
            syncWatchState()
            return
        }

        let weight = userInfo?[WatchBridgePayload.weightKey] as? Double ?? currentWeight(for: activeStep)
        let reps = userInfo?[WatchBridgePayload.repsKey] as? Int ?? currentReps(for: activeStep)
        updateLogFromWatch(activeStep, weight: weight, reps: reps)
    }

    private func syncWatchState() {
        guard finishedSummary == nil, let workout, let activeStep else {
            WatchConnectivityManager.shared.sendWorkoutEnded()
            return
        }

        WatchConnectivityManager.shared.sendCurrentSet(
            workoutName: workout.name,
            exerciseName: activeStep.exerciseName,
            setProgress: watchSetProgress(for: activeStep),
            weight: currentWeight(for: activeStep),
            reps: currentReps(for: activeStep),
            restEndsAt: restPausedRemaining == nil ? restEndsAt : nil,
            restRemainingSeconds: activeRest == nil ? nil : remainingRest,
            isResting: activeRest != nil,
            isRestPaused: restPausedRemaining != nil
        )
    }

    private func watchSetProgress(for step: NativeWorkoutStep) -> String {
        if activeRest != nil {
            return "Rest before \(step.label)"
        }
        return "\(step.kind.title) \(step.displayIndex(in: steps)) of \(steps.count)"
    }

    private func currentWeight(for step: NativeWorkoutStep) -> Double {
        switch step.kind {
        case .warmup:
            return warmupLog(for: step).weight
        case .work:
            return log(for: step).weight
        case .abs:
            return 0
        }
    }

    private func currentReps(for step: NativeWorkoutStep) -> Int {
        switch step.kind {
        case .warmup:
            return warmupLog(for: step).reps
        case .work:
            return log(for: step).reps
        case .abs:
            return 0
        }
    }

    private func loggedSets(for exercise: WorkoutExercise) -> [WorkoutLoggedSet] {
        guard exercise.isAbs != true else {
            let completed = workingLogs[exercise.name]?.first?.isDone == true
            let skipped = workingLogs[exercise.name]?.first?.isSkipped == true
            return completed ? [WorkoutLoggedSet(weight: 0, reps: 0, skipped: skipped ? true : nil)] : []
        }

        return (workingLogs[exercise.name] ?? [])
            .filter(\.isDone)
            .map { WorkoutLoggedSet(weight: $0.weight, reps: $0.reps, skipped: $0.isSkipped ? true : nil) }
    }

    private func nextWorkoutLabel(afterCompleting workout: WorkoutDay) -> String {
        guard let phase else { return "" }
        var completedDayNumbers = snapshot.completedDayNumbersForCurrentProgramWeek()
        completedDayNumbers.insert(workout.dayNum)
        guard let next = phase.days.first(where: { !completedDayNumbers.contains($0.dayNum) }) else {
            return "Week complete"
        }
        return "Day \(next.dayNum) - \(next.name)"
    }

    private func previousSet(for step: NativeWorkoutStep) -> NativePreviousWorkoutSet? {
        previousWorkingSets(for: step.exerciseName)[safe: step.setIndex]
    }

    private func previousWorkingSets(for exerciseName: String) -> [NativePreviousWorkoutSet] {
        guard let exercise = latestLoggedExercise(for: exerciseName) else { return [] }
        return exercise.sets.compactMap { set in
            guard set.skipped != true else { return nil }
            let weight = set.weight ?? 0
            let reps = set.reps ?? 0
            guard weight > 0 || reps > 0 else { return nil }
            return NativePreviousWorkoutSet(weight: weight, reps: reps)
        }
    }

    private func topWorkingSetWeight(for exerciseName: String) -> Double? {
        let weights = previousWorkingSets(for: exerciseName).map(\.weight).filter { $0 > 0 }
        return weights.max()
    }

    private func latestLoggedExercise(for exerciseName: String) -> WorkoutLoggedExercise? {
        for session in snapshot.sessions {
            guard let exercise = session.session.exercises.first(where: { $0.name == exerciseName }) else { continue }
            let hasLoggedSet = exercise.sets.contains { set in
                set.skipped != true && ((set.weight ?? 0) > 0 || (set.reps ?? 0) > 0)
            }
            if hasLoggedSet {
                return exercise
            }
        }
        return nil
    }

    private func topRepTarget(for repRange: String) -> Int {
        let parts = repRange.split { !$0.isNumber }.compactMap { Int($0) }
        return parts.last ?? parts.first ?? 0
    }

    private func restSeconds(for exercise: WorkoutExercise) -> Int {
        if exercise.isAbs == true { return 60 }
        if NativeWorkoutStep.primaryRestExerciseNames.contains(exercise.name) { return 210 }
        if exercise.repRange == "8-10" { return 90 }
        if exercise.optional == true || exercise.bodyweight == true { return 105 }
        return 120
    }

    private func bestSet(from sets: [WorkoutLoggedSet]) -> NativeWorkoutBestSet? {
        sets.compactMap { NativeWorkoutBestSet(set: $0) }.max { lhs, rhs in
            if lhs.estimatedOneRepMax != rhs.estimatedOneRepMax {
                return lhs.estimatedOneRepMax < rhs.estimatedOneRepMax
            }
            if lhs.weight != rhs.weight {
                return lhs.weight < rhs.weight
            }
            if lhs.reps != rhs.reps {
                return lhs.reps < rhs.reps
            }
            return lhs.volume < rhs.volume
        }
    }

    private func formatRestTime(_ seconds: Int) -> String {
        "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
    }
}

private enum NativeWorkoutStepKind: Equatable {
    case warmup
    case work
    case abs

    var title: String {
        switch self {
        case .warmup:
            return "Warmup"
        case .work:
            return "Working Set"
        case .abs:
            return "Circuit"
        }
    }

    var chipStyle: WorkoutChipStyle {
        switch self {
        case .warmup:
            return .gold
        case .work:
            return .accent
        case .abs:
            return .neutral
        }
    }
}

private struct NativeWorkoutStep: Identifiable, Equatable {
    let kind: NativeWorkoutStepKind
    let exercise: WorkoutExercise
    let exerciseName: String
    let exerciseIndex: Int
    let setIndex: Int
    let totalSets: Int
    let targetReps: Int
    let targetWeight: Double
    let restLabel: String?
    let restSeconds: Int
    let bodyweight: Bool

    var id: String {
        "\(kind)-\(exerciseName)-\(setIndex)"
    }

    var targetRepsText: String {
        targetReps > 0 ? "\(targetReps)" : exercise.repRange
    }

    var subtitle: String {
        switch kind {
        case .warmup:
            return "Warmup \(setIndex + 1) of \(totalSets) - \(formatWholeNumber(targetWeight)) lb x \(targetRepsText)"
        case .work:
            return "Set \(setIndex + 1) of \(totalSets) - target \(exercise.repRange)"
        case .abs:
            return "Complete the circuit round"
        }
    }

    var label: String {
        switch kind {
        case .warmup:
            return "\(exerciseName) - Warmup \(setIndex + 1)"
        case .work:
            return "\(exerciseName) - Set \(setIndex + 1)"
        case .abs:
            return "\(exerciseName) - Circuit"
        }
    }

    func displayIndex(in steps: [NativeWorkoutStep]) -> Int {
        (steps.firstIndex { $0.id == id } ?? 0) + 1
    }

    static let primaryRestExerciseNames: Set<String> = [
        "Barbell Deadlift",
        "Barbell Squat",
        "Barbell Front Squat",
        "Romanian Deadlift",
        "Flat Barbell Bench Press",
        "Incline Barbell Bench Press",
        "Barbell Military Press",
        "Close-Grip Bench Press"
    ]

    static func build(from workout: WorkoutDay, workingLogs: [String: [NativeWorkoutSetLog]]) -> [NativeWorkoutStep] {
        var steps: [NativeWorkoutStep] = []

        for (exerciseIndex, exercise) in workout.exercises.enumerated() {
            if exercise.isAbs == true {
                steps.append(
                    NativeWorkoutStep(
                        kind: .abs,
                        exercise: exercise,
                        exerciseName: exercise.name,
                        exerciseIndex: exerciseIndex,
                        setIndex: 0,
                        totalSets: 1,
                        targetReps: 0,
                        targetWeight: 0,
                        restLabel: nil,
                        restSeconds: 60,
                        bodyweight: exercise.bodyweight == true
                    )
                )
                continue
            }

            let workingWeight = workingLogs[exercise.name]?.first?.weight ?? 0

            if exercise.warmup == true {
                warmups(for: workingWeight).enumerated().forEach { index, warmup in
                    steps.append(
                        NativeWorkoutStep(
                            kind: .warmup,
                            exercise: exercise,
                            exerciseName: exercise.name,
                            exerciseIndex: exerciseIndex,
                            setIndex: index,
                            totalSets: 4,
                            targetReps: warmup.reps,
                            targetWeight: warmup.weight,
                            restLabel: warmup.restLabel,
                            restSeconds: warmup.restSeconds,
                            bodyweight: exercise.bodyweight == true
                        )
                    )
                }
            }

            for setIndex in 0..<exercise.sets {
                steps.append(
                    NativeWorkoutStep(
                        kind: .work,
                        exercise: exercise,
                        exerciseName: exercise.name,
                        exerciseIndex: exerciseIndex,
                        setIndex: setIndex,
                        totalSets: exercise.sets,
                        targetReps: 0,
                        targetWeight: workingWeight,
                        restLabel: nil,
                        restSeconds: 0,
                        bodyweight: exercise.bodyweight == true
                    )
                )
            }
        }

        return steps
    }

    private static func warmups(for workingWeight: Double) -> [NativeWorkoutWarmup] {
        [
            NativeWorkoutWarmup(percent: 0.5, reps: 12, restLabel: "1 min", restSeconds: 60),
            NativeWorkoutWarmup(percent: 0.5, reps: 10, restLabel: "1 min", restSeconds: 60),
            NativeWorkoutWarmup(percent: 0.7, reps: 4, restLabel: "1 min", restSeconds: 60),
            NativeWorkoutWarmup(percent: 0.9, reps: 1, restLabel: "2-3 min", restSeconds: 150)
        ].map { warmup in
            var copy = warmup
            copy.weight = (workingWeight * warmup.percent / 5).rounded() * 5
            return copy
        }
    }
}

private struct NativeWorkoutWarmup: Equatable {
    let percent: Double
    let reps: Int
    let restLabel: String
    let restSeconds: Int
    var weight: Double = 0
}

struct NativeActiveWorkoutDraft: Codable, Equatable {
    var nativeVersion: Int
    var phase: Int
    var dayIndex: Int
    var workoutName: String? = nil
    var workoutDayNumber: Int? = nil
    var startedAt: Date
    var workingLogs: [String: [NativeWorkoutSetLog]]
    var warmupLogs: [String: Set<Int>]
    var warmupSetLogs: [String: [NativeWorkoutSetLog]]?
    var skippedWarmups: [String: Set<Int>]
    var skippedWorkingSets: [String: Set<Int>]
    var activeRest: NativeWorkoutRest?
    var restEndsAt: Date?
    var restPausedRemaining: Int?
    var restDurationOverride: Int?
    var sessionNote: String
    var savedAt: Date
}

struct NativeWorkoutSetLog: Codable, Equatable {
    var weight: Double
    var reps: Int
    var isDone: Bool
    var isSkipped: Bool
}

struct NativeWorkoutRest: Codable, Equatable {
    let fromLabel: String
    let nextLabel: String
    let duration: Int
}

private struct NativePreviousWorkoutSet: Equatable {
    let weight: Double
    let reps: Int
}

private struct NativeWorkoutFinishedSummary: Equatable {
    let session: WorkoutLoggedSession
    let workoutName: String
    let duration: TimeInterval
    let volume: Double
    let prs: [String]
    let nextWorkoutLabel: String

    var durationText: String {
        let seconds = Int(duration.rounded())
        return "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
    }
}

private struct NativeWorkoutBestSet: Equatable {
    let weight: Double
    let reps: Int
    let volume: Double
    let estimatedOneRepMax: Double

    init?(set: WorkoutLoggedSet) {
        guard set.skipped != true else { return nil }
        let weight = set.weight ?? 0
        let reps = set.reps ?? 0
        guard weight > 0 || reps > 0 else { return nil }

        self.weight = weight
        self.reps = reps
        volume = weight * Double(reps)
        estimatedOneRepMax = weight > 0 && reps > 0 ? round(weight * (1 + (Double(reps) / 30.0))) : 0
    }
}

private struct NativeWorkoutMetricPanel: View {
    let title: String
    let value: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 5) {
            Text(title)
                .font(.caption.weight(.heavy))
                .foregroundStyle(.white.opacity(0.58))
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            Text(value)
                .font(.system(size: AppTheme.PhoneCanvas.current.metricValueSize, weight: .black, design: .rounded))
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                .lineLimit(1)
                .minimumScaleFactor(0.65)

            Text(subtitle)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.58))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .padding(.horizontal, 10)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
    }
}

private struct NativeWorkoutStepper: View {
    let title: String
    let value: String
    let suffix: String
    let decrement: () -> Void
    let increment: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.heavy))
                .foregroundStyle(.white.opacity(0.58))

            HStack(spacing: 10) {
                Button(action: decrement) {
                    Image(systemName: "minus")
                        .font(.headline.weight(.heavy))
                        .frame(width: 52, height: 52)
                }
                .buttonStyle(.bordered)
                .tint(.white.opacity(0.9))
                .accessibilityLabel("Decrease \(title)")
                .accessibilityValue("\(value) \(suffix)")

                VStack(spacing: 1) {
                    Text(value)
                        .font(.system(size: 34, weight: .black, design: .rounded))
                        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)

                    Text(suffix)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.55))
                }
                .frame(maxWidth: .infinity, minHeight: 58)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))

                Button(action: increment) {
                    Image(systemName: "plus")
                        .font(.headline.weight(.heavy))
                        .frame(width: 52, height: 52)
                }
                .buttonStyle(.bordered)
                .tint(.white.opacity(0.9))
                .accessibilityLabel("Increase \(title)")
                .accessibilityValue("\(value) \(suffix)")
            }
        }
    }
}

private struct NativeWorkoutWeightInput: View {
    let title: String
    @Binding var value: Double

    @FocusState private var isFocused: Bool
    @State private var draft = ""

    var body: some View {
        inputBody(suffix: "lb", keyboardType: .decimalPad)
        .onAppear {
            draft = formatWeight(value)
        }
        .onChange(of: draft) { _, newValue in
            value = parseWeight(newValue)
        }
        .onChange(of: value) { _, newValue in
            guard !isFocused else { return }
            draft = formatWeight(newValue)
        }
    }

    private func inputBody(suffix: String, keyboardType: UIKeyboardType) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .firstTextBaseline, spacing: 10) {
                TextField("0", text: $draft)
                    .focused($isFocused)
                    .keyboardType(keyboardType)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.leading)
                    .font(.system(size: AppTheme.PhoneCanvas.current.inputValueSize, weight: .black, design: .rounded))
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .submitLabel(.done)
                    .accessibilityLabel(title)

                Text(suffix)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .frame(maxWidth: .infinity, minHeight: AppTheme.PhoneCanvas.current.inputMinHeight, alignment: .leading)
            .padding(.horizontal, 16)
            .background(Color.white.opacity(isFocused ? 0.14 : 0.08), in: RoundedRectangle(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .stroke(isFocused ? AppTheme.gold.opacity(0.85) : Color.white.opacity(0.08), lineWidth: 1)
            }
        }
    }

    private func parseWeight(_ input: String) -> Double {
        let filtered = input.filter { $0.isNumber || $0 == "." }
        return max(0, Double(filtered) ?? 0)
    }

    private func formatWeight(_ value: Double) -> String {
        value.cleanPounds
    }
}

private struct NativeWorkoutRepsInput: View {
    let title: String
    @Binding var value: Int

    @FocusState private var isFocused: Bool
    @State private var draft = ""

    var body: some View {
        inputBody(suffix: "reps", keyboardType: .numberPad)
        .onAppear {
            draft = "\(value)"
        }
        .onChange(of: draft) { _, newValue in
            value = parseReps(newValue)
        }
        .onChange(of: value) { _, newValue in
            guard !isFocused else { return }
            draft = "\(newValue)"
        }
    }

    private func parseReps(_ input: String) -> Int {
        max(0, Int(input.filter(\.isNumber)) ?? 0)
    }

    private func inputBody(suffix: String, keyboardType: UIKeyboardType) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .firstTextBaseline, spacing: 10) {
                TextField("0", text: $draft)
                    .focused($isFocused)
                    .keyboardType(keyboardType)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.leading)
                    .font(.system(size: AppTheme.PhoneCanvas.current.inputValueSize, weight: .black, design: .rounded))
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .submitLabel(.done)
                    .accessibilityLabel(title)

                Text(suffix)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .frame(maxWidth: .infinity, minHeight: AppTheme.PhoneCanvas.current.inputMinHeight, alignment: .leading)
            .padding(.horizontal, 16)
            .background(Color.white.opacity(isFocused ? 0.14 : 0.08), in: RoundedRectangle(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .stroke(isFocused ? AppTheme.gold.opacity(0.85) : Color.white.opacity(0.08), lineWidth: 1)
            }
        }
    }
}

private struct NativeWorkoutStepRow: View {
    let index: Int
    let step: NativeWorkoutStep
    let detail: String?
    let isActive: Bool
    let isRestingNext: Bool
    let isComplete: Bool
    let isSkipped: Bool
    let isEditable: Bool

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(dotFill)
                    .frame(width: 32, height: 32)

                if isComplete {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.black))
                        .foregroundStyle(AppTheme.navy)
                } else {
                    Text("\(index)")
                        .font(.caption.weight(.black))
                        .foregroundStyle(isActive ? AppTheme.navy : .secondary)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(step.exerciseName)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(isComplete && !isActive ? .secondary : .primary)
                    .lineLimit(2)

                Text(detail ?? step.subtitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isSkipped ? .red.opacity(0.78) : .secondary)
                    .lineLimit(2)
            }

            Spacer()

            HStack(spacing: 8) {
                Text(step.kind == .warmup ? "WU" : step.kind == .abs ? "ABS" : "SET")
                    .font(.caption2.weight(.black))
                    .foregroundStyle(step.kind == .warmup ? AppTheme.navy : .white)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(step.kind == .warmup ? AppTheme.gold : AppTheme.blue, in: Capsule())

                if isEditable {
                    Image(systemName: "pencil")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(rowFill)
    }

    private var dotFill: Color {
        if isComplete { return Color.green }
        if isActive { return AppTheme.gold }
        if isRestingNext { return Color.green.opacity(0.22) }
        return Color.secondary.opacity(0.14)
    }

    private var rowFill: Color {
        if isActive { return AppTheme.gold.opacity(0.08) }
        if isRestingNext { return Color.green.opacity(0.08) }
        return .clear
    }
}

private extension Array {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

struct NativeProgressView: View {
    let snapshot: WorkoutEngineSnapshot
    let historyExportURL: URL?
    let historyNotice: String?
    let onOpenWorkout: () -> Void

    @State private var selectedExerciseName: String?

    private var weeklyVolumes: [WeeklyVolumeEntry] {
        let labels = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        return snapshot.weeklyVolumes().enumerated().map { index, value in
            WeeklyVolumeEntry(id: index, label: labels[index], volume: value)
        }
    }

    private var selectedHistory: [WorkoutExerciseHistoryPoint] {
        guard let selectedExerciseName else { return [] }
        return snapshot.history(for: selectedExerciseName)
    }

    private var selectedStats: WorkoutExerciseStats? {
        guard let selectedExerciseName else { return nil }
        return snapshot.stats(for: selectedExerciseName)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                progressHero
                historyProtectionCard
                weeklyVolumeCard
                exerciseProgressCard
                recentSessionsCard
            }
            .padding(18)
        }
        .background(AppTheme.dashboardGradient)
        .onAppear {
            if selectedExerciseName == nil {
                selectedExerciseName = snapshot.exerciseNames.first
            }
        }
    }

    private var historyProtectionCard: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: "externaldrive.badge.checkmark")
                .font(.title2)
                .foregroundStyle(AppTheme.blue)
                .frame(width: 44, height: 44)
                .background(AppTheme.blue.opacity(0.12), in: Circle())
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text("Workout history protected")
                    .font(.headline)

                Text(historyNotice ?? "Saved on this iPhone with an automatic fallback copy.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if let historyExportURL {
                ShareLink(item: historyExportURL) {
                    Label("Export", systemImage: "square.and.arrow.up")
                        .labelStyle(.iconOnly)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Export workout history")
                .accessibilityHint("Opens the share sheet with a JSON backup of every logged workout.")
            }
        }
        .padding(18)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .stroke(AppTheme.border, lineWidth: 1)
        }
    }

    private var progressHero: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Progress")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)

                    Text("Recent sessions, top sets, and trends from the same workout logs you already trust.")
                        .font(.body)
                        .foregroundStyle(.white.opacity(0.74))
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer()

                Button(action: onOpenWorkout) {
                    Label("Workout", systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint(.white.opacity(0.85))
            }

            HStack(spacing: 12) {
                WorkoutHeroMetric(value: "\(snapshot.totalSessions)", label: "Sessions")
                WorkoutHeroMetric(value: formatCompactVolume(snapshot.weeklyVolumes().reduce(0, +)), label: "This week")
                WorkoutHeroMetric(value: "\(snapshot.streak())", label: "Streak")
            }
        }
        .padding(22)
        .background(
            LinearGradient(
                colors: [AppTheme.navy, AppTheme.blue.opacity(0.92)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 24)
        )
    }

    private var weeklyVolumeCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Weekly volume")
                .font(.headline)

            if weeklyVolumes.contains(where: { $0.volume > 0 }) {
                Chart(weeklyVolumes) { entry in
                    BarMark(
                        x: .value("Day", entry.label),
                        y: .value("Volume", entry.volume)
                    )
                    .foregroundStyle(entry.volume > 0 ? AppTheme.blue : Color.secondary.opacity(0.18))
                    .cornerRadius(6)
                }
                .frame(height: 180)
                .chartYAxis {
                    AxisMarks(position: .leading)
                }
                .accessibilityLabel("Weekly training volume")
                .accessibilityValue(weeklyVolumeAccessibilitySummary)
            } else {
                Text("Log a few sessions and your weekly training volume will show up here.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .stroke(AppTheme.border, lineWidth: 1)
        }
    }

    private var exerciseProgressCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Exercise progress")
                .font(.headline)

            if snapshot.exerciseNames.isEmpty {
                Text("Your exercise history will appear here once you have a few logged sessions.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(snapshot.exerciseNames, id: \.self) { name in
                            Button {
                                selectedExerciseName = name
                            } label: {
                                Text(name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(selectedExerciseName == name ? AppTheme.navy : .primary)
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 38)
                                    .background(
                                        Capsule()
                                            .fill(selectedExerciseName == name ? AppTheme.gold : Color.secondary.opacity(0.12))
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityValue(selectedExerciseName == name ? "Selected" : "")
                        }
                    }
                }

                if let selectedExerciseName, let stats = selectedStats {
                    HStack(spacing: 12) {
                        WorkoutSummaryTile(title: "Best set", value: stats.bestSet?.setLabel ?? "—", subtitle: selectedExerciseName, symbol: "trophy.fill")
                        WorkoutSummaryTile(title: "Est. 1RM", value: stats.bestOneRepMax > 0 ? formatWholeNumber(stats.bestOneRepMax) : "—", subtitle: "\(stats.sessionCount) sessions", symbol: "chart.line.uptrend.xyaxis")
                    }

                    if !selectedHistory.isEmpty {
                        Chart(selectedHistory) { point in
                            LineMark(
                                x: .value("Session", point.label),
                                y: .value("Metric", point.metric)
                            )
                            .foregroundStyle(AppTheme.blue)

                            AreaMark(
                                x: .value("Session", point.label),
                                y: .value("Metric", point.metric)
                            )
                            .foregroundStyle(AppTheme.blue.opacity(0.15))

                            PointMark(
                                x: .value("Session", point.label),
                                y: .value("Metric", point.metric)
                            )
                            .foregroundStyle(AppTheme.gold)
                        }
                        .frame(height: 210)
                        .chartXAxis {
                            AxisMarks(values: .automatic(desiredCount: 3))
                        }
                        .chartYAxis {
                            AxisMarks(position: .leading)
                        }
                        .accessibilityLabel("\(selectedExerciseName) progress")
                        .accessibilityValue(selectedHistoryAccessibilitySummary)
                    }
                }
            }
        }
        .padding(18)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .stroke(AppTheme.border, lineWidth: 1)
        }
    }

    private var weeklyVolumeAccessibilitySummary: String {
        weeklyVolumes
            .filter { $0.volume > 0 }
            .map { "\($0.label), \(formatWholeNumber($0.volume)) pounds" }
            .joined(separator: "; ")
    }

    private var selectedHistoryAccessibilitySummary: String {
        guard let first = selectedHistory.first, let last = selectedHistory.last else {
            return "No logged history"
        }
        if selectedHistory.count == 1 {
            return "One session, \(last.label), \(formatWholeNumber(last.metric))"
        }
        return "\(selectedHistory.count) sessions, from \(formatWholeNumber(first.metric)) to \(formatWholeNumber(last.metric))"
    }

    private var recentSessionsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Recent sessions")
                .font(.headline)

            if snapshot.recentSessions.isEmpty {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.m) {
                    Text("Your completed workouts will appear here.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    Button(action: onOpenWorkout) {
                        Label("Start your first workout", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                }
                .padding(AppTheme.Spacing.l)
                .background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppTheme.Radius.card))
            } else {
                ForEach(snapshot.recentSessions) { session in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(session.session.dayName ?? "Workout")
                                    .font(.body.weight(.semibold))
                                Text(session.date)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            if session.session.totalVolume > 0 {
                                Text("\(formatCompactVolume(session.session.totalVolume)) lbs")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(AppTheme.blue)
                            }
                        }

                        Text(sessionSummary(for: session))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        if let prs = session.session.prsHit, !prs.isEmpty {
                            Text("PR: \(prs.joined(separator: ", "))")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.gold)
                        }
                    }

                    if session.id != snapshot.recentSessions.last?.id {
                        Divider()
                    }
                }
            }
        }
        .padding(18)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .stroke(AppTheme.border, lineWidth: 1)
        }
    }

    private func sessionSummary(for session: FlattenedWorkoutSession) -> String {
        let parts = session.session.exercises
            .filter { !$0.sets.isEmpty }
            .prefix(3)
            .map { exercise -> String in
                let setSummary = exercise.sets.prefix(2).map { set in
                    "\(formatWholeNumber(set.weight ?? 0))x\(set.reps ?? 0)"
                }.joined(separator: ", ")
                return "\(exercise.name) (\(setSummary))"
            }
        return parts.joined(separator: " · ")
    }
}

struct NativeCrossfitView: View {
    let snapshot: WorkoutEngineSnapshot
    let onResetWeek: () -> Void
    let onOpenSource: () -> Void
    let onToggleDone: (_ day: String, _ isDone: Bool) -> Void
    let onUpdateScore: (_ day: String, _ score: String) -> Void
    let onUpdateNotes: (_ day: String, _ notes: String) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                crossfitHero
                crossfitSummary

                if let week = snapshot.crossfitWeek {
                    ForEach(week.days) { day in
                        NativeCrossfitDayCard(
                            day: day,
                            log: snapshot.crossfitLogs?[day.day],
                            onToggleDone: { isDone in onToggleDone(day.day, isDone) },
                            onUpdateScore: { score in onUpdateScore(day.day, score) },
                            onUpdateNotes: { notes in onUpdateNotes(day.day, notes) }
                        )
                    }
                } else {
                    WorkoutSnapshotLoadingView(title: "WOD")
                }
            }
            .padding(18)
        }
        .background(AppTheme.dashboardGradient)
    }

    private var crossfitHero: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("CrossFit WOD")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)

                    Text(snapshot.crossfitWeek?.source ?? "Member-site import")
                        .font(.body)
                        .foregroundStyle(.white.opacity(0.74))
                }

                Spacer()

                workoutChip("Member", style: .gold)
            }

            HStack(spacing: 12) {
                Button(action: onResetWeek) {
                    Label("Reset week", systemImage: "arrow.counterclockwise")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.bordered)
                .tint(.white.opacity(0.85))

                Button(action: onOpenSource) {
                    Label("Open source", systemImage: "safari")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.gold)
                .foregroundStyle(AppTheme.navy)
            }
        }
        .padding(22)
        .background(
            LinearGradient(
                colors: [AppTheme.navy, AppTheme.blue.opacity(0.92)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 24)
        )
    }

    private var crossfitSummary: some View {
        HStack(spacing: 12) {
            WorkoutSummaryTile(title: "Days loaded", value: "\(snapshot.crossfitWeek?.days.count ?? 0)", subtitle: "This imported week", symbol: "calendar")
            WorkoutSummaryTile(title: "Completed", value: "\(snapshot.crossfitCompletedCount)", subtitle: "Marked done", symbol: "checkmark.circle.fill")
            WorkoutSummaryTile(title: "Imported", value: snapshot.crossfitWeek.map { String($0.importedAt.dropFirst(5)) } ?? "—", subtitle: "Snapshot date", symbol: "square.and.arrow.down.fill")
        }
    }
}

struct NativeCrossfitDayCard: View {
    let day: CrossfitWorkoutDay
    let log: CrossfitDayLog?
    let onToggleDone: (Bool) -> Void
    let onUpdateScore: (String) -> Void
    let onUpdateNotes: (String) -> Void

    @State private var scoreText: String = ""
    @State private var notesText: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(day.day)
                        .font(.title3.weight(.bold))

                    Text(day.section)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    onToggleDone(!(log?.done ?? false))
                } label: {
                    Label(log?.done == true ? "Completed" : "Mark done", systemImage: log?.done == true ? "checkmark.circle.fill" : "circle")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint(log?.done == true ? AppTheme.gold : AppTheme.blue)
            }

            VStack(alignment: .leading, spacing: 9) {
                ForEach(Array(day.lines.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .top, spacing: 10) {
                        Circle()
                            .fill(AppTheme.blue.opacity(0.85))
                            .frame(width: 8, height: 8)
                            .padding(.top, 6)

                        Text(line)
                            .font(.body)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)

                        Spacer(minLength: 0)
                    }
                }
            }

            if let extra = day.extra, !extra.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Extra")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.gold)

                    ForEach(Array(extra.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(14)
                .background(AppTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 16))
            }

            if let notes = day.notes, !notes.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Coach notes")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    ForEach(Array(notes.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(14)
                .background(AppTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 16))
            }

            VStack(spacing: 12) {
                TextField("Score / time / weight", text: $scoreText)
                    .textFieldStyle(.roundedBorder)
                    .font(.body)
                    .onChange(of: scoreText) { _, newValue in
                        onUpdateScore(newValue)
                    }

                TextField("Workout notes, substitutions, or scaling", text: $notesText, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(4, reservesSpace: true)
                    .font(.body)
                    .onChange(of: notesText) { _, newValue in
                        onUpdateNotes(newValue)
                    }
            }
        }
        .padding(18)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .stroke((log?.done == true ? AppTheme.gold.opacity(0.3) : AppTheme.border), lineWidth: 1)
        }
        .onAppear {
            scoreText = log?.score ?? ""
            notesText = log?.notes ?? ""
        }
        .onChange(of: log?.score ?? "") { _, newValue in
            if newValue != scoreText {
                scoreText = newValue
            }
        }
        .onChange(of: log?.notes ?? "") { _, newValue in
            if newValue != notesText {
                notesText = newValue
            }
        }
    }
}

struct WorkoutHeroMetric: View {
    let value: String
    let label: String

    var body: some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.title2.weight(.bold))
                .foregroundStyle(.white)

            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.7))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }
}

struct WeeklyVolumeEntry: Identifiable {
    let id: Int
    let label: String
    let volume: Double
}

struct WorkoutSummaryTile: View {
    let title: String
    let value: String
    let subtitle: String
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ZStack {
                Circle()
                    .fill(AppTheme.blue.opacity(0.12))
                    .frame(width: 38, height: 38)

                Image(systemName: symbol)
                    .font(.headline)
                    .foregroundStyle(AppTheme.blue)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(value)
                    .font(.title3.weight(.bold))
                    .minimumScaleFactor(0.75)
                    .lineLimit(1)

                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(AppTheme.PhoneCanvas.current.isProMaxOptimized ? 18 : 16)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .stroke(AppTheme.border, lineWidth: 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("\(value), \(subtitle)")
    }
}

struct WorkoutSnapshotLoadingView: View {
    let title: String

    var body: some View {
        VStack(spacing: 14) {
            ProgressView()
                .tint(AppTheme.gold)

            Text("Loading \(title.lowercased())")
                .font(.headline)
                .foregroundStyle(.white)

            Text("Still using your existing workout engine. We’re just waiting for the current app state.")
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.7))
                .frame(maxWidth: 320)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
        .background(AppTheme.navy)
    }
}

enum WorkoutChipStyle {
    case accent
    case neutral
    case gold
}

func workoutChip(_ title: String, style: WorkoutChipStyle) -> some View {
    let fill: Color
    let foreground: Color

    switch style {
    case .accent:
        fill = AppTheme.blue.opacity(0.18)
        foreground = AppTheme.electricBlue
    case .neutral:
        fill = Color.white.opacity(0.1)
        foreground = .white.opacity(0.86)
    case .gold:
        fill = AppTheme.gold.opacity(0.18)
        foreground = AppTheme.softGold
    }

    return Text(title)
        .font(.caption.weight(.semibold))
        .foregroundStyle(foreground)
        .padding(.horizontal, 10)
        .frame(minHeight: 30)
        .background(Capsule().fill(fill))
}

private extension Date {
    var startOfDayValue: Date {
        Calendar.current.startOfDay(for: self)
    }
}

private func dateKey(for date: Date) -> String {
    let components = Calendar.current.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
}

private func dateFromKey(_ value: String) -> Date? {
    let parts = value.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3 else { return nil }
    return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
}

private func formatCompactVolume(_ value: Double) -> String {
    guard value > 0 else { return "—" }
    if value >= 1000 {
        return "\(Int(round(value / 1000)))k"
    }
    return formatWholeNumber(value)
}

private func formatWholeNumber(_ value: Double) -> String {
    String(Int(round(value)))
}
