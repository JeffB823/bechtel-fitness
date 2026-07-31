import SwiftUI
import WebKit

private struct WorkoutHistoryArchive: Codable {
    let schemaVersion: Int
    let exportedAt: String
    let logs: [String: [WorkoutLoggedSession]]
}

private struct WorkoutHistoryLoadResult {
    let logs: [String: [WorkoutLoggedSession]]
    let recoveredFromBackup: Bool
}

private enum WorkoutHistoryStoreError: LocalizedError {
    case invalidArchive
    case oversizedArchive

    var errorDescription: String? {
        switch self {
        case .invalidArchive:
            "The workout history file could not be decoded."
        case .oversizedArchive:
            "The workout history file is larger than expected."
        }
    }
}

private final class WorkoutHistoryStore {
    private let fileManager: FileManager
    private let folderURL: URL
    private let historyURL: URL
    private let backupURL: URL
    private let exportURL: URL
    private let maximumArchiveSize = 20_000_000

    init(fileManager: FileManager, folderURL: URL) {
        self.fileManager = fileManager
        self.folderURL = folderURL
        historyURL = folderURL.appendingPathComponent("workout-history.json")
        backupURL = folderURL.appendingPathComponent("workout-history.backup.json")
        exportURL = folderURL.appendingPathComponent("Bechtel-Fitness-Workout-History.json")
    }

    func load() throws -> WorkoutHistoryLoadResult? {
        guard fileManager.fileExists(atPath: historyURL.path) else {
            guard fileManager.fileExists(atPath: backupURL.path) else { return nil }
            let backup = try decodeArchive(at: backupURL)
            try encodedArchive(for: backup.logs).write(
                to: historyURL,
                options: [.atomic, .completeFileProtectionUnlessOpen]
            )
            return WorkoutHistoryLoadResult(logs: backup.logs, recoveredFromBackup: true)
        }

        do {
            let archive = try decodeArchive(at: historyURL)
            if !fileManager.fileExists(atPath: backupURL.path) {
                try encodedArchive(for: archive.logs).write(
                    to: backupURL,
                    options: [.atomic, .completeFileProtectionUnlessOpen]
                )
            }
            return WorkoutHistoryLoadResult(logs: archive.logs, recoveredFromBackup: false)
        } catch {
            guard fileManager.fileExists(atPath: backupURL.path) else { throw error }
            let backup = try decodeArchive(at: backupURL)
            try encodedArchive(for: backup.logs).write(
                to: historyURL,
                options: [.atomic, .completeFileProtectionUnlessOpen]
            )
            return WorkoutHistoryLoadResult(logs: backup.logs, recoveredFromBackup: true)
        }
    }

    func save(_ logs: [String: [WorkoutLoggedSession]]) throws {
        try fileManager.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let data = try encodedArchive(for: logs)
        var savedPreviousArchive = false

        if fileManager.fileExists(atPath: historyURL.path),
           let currentData = try? Data(contentsOf: historyURL),
           let currentArchive = try? JSONDecoder().decode(WorkoutHistoryArchive.self, from: currentData),
           currentArchive.schemaVersion == 1 {
            try currentData.write(
                to: backupURL,
                options: [.atomic, .completeFileProtectionUnlessOpen]
            )
            savedPreviousArchive = true
        }

        try data.write(
            to: historyURL,
            options: [.atomic, .completeFileProtectionUnlessOpen]
        )
        if !savedPreviousArchive {
            try data.write(
                to: backupURL,
                options: [.atomic, .completeFileProtectionUnlessOpen]
            )
        }
    }

    func prepareExport(_ logs: [String: [WorkoutLoggedSession]]) throws -> URL {
        let data = try encodedArchive(for: logs)
        try data.write(
            to: exportURL,
            options: [.atomic, .completeFileProtectionUnlessOpen]
        )
        return exportURL
    }

    private func decodeArchive(at url: URL) throws -> WorkoutHistoryArchive {
        let data = try Data(contentsOf: url)
        guard data.count <= maximumArchiveSize else {
            throw WorkoutHistoryStoreError.oversizedArchive
        }
        guard let archive = try? JSONDecoder().decode(WorkoutHistoryArchive.self, from: data),
              archive.schemaVersion == 1
        else {
            throw WorkoutHistoryStoreError.invalidArchive
        }
        return archive
    }

    private func encodedArchive(for logs: [String: [WorkoutLoggedSession]]) throws -> Data {
        let archive = WorkoutHistoryArchive(
            schemaVersion: 1,
            exportedAt: ISO8601DateFormatter().string(from: Date()),
            logs: logs
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(archive)
        guard data.count <= maximumArchiveSize else {
            throw WorkoutHistoryStoreError.oversizedArchive
        }
        guard (try? JSONDecoder().decode(WorkoutHistoryArchive.self, from: data)) != nil else {
            throw WorkoutHistoryStoreError.invalidArchive
        }
        return data
    }
}

enum WorkoutNativeStorage {
    private static let trackedKeys = [
        "bf5_s",
        "bf5_l",
        "bf5_sc",
        "bf5_cf_week",
        "bf5_cf_logs",
        "bf5_active_workout",
        "bf_guided_workout"
    ]
    private static let mirrorPrefix = "bf.native.mirror."

    static func snapshot() -> [String: String] {
        trackedKeys.reduce(into: [String: String]()) { result, key in
            if let value = UserDefaults.standard.string(forKey: mirrorKey(for: key)) {
                result[key] = value
            }
        }
    }

    static func save(key: String, value: String?) {
        guard trackedKeys.contains(key) else { return }

        let storageKey = mirrorKey(for: key)
        if let value {
            UserDefaults.standard.set(value, forKey: storageKey)
        } else {
            UserDefaults.standard.removeObject(forKey: storageKey)
        }
    }

    static func value(for key: String) -> String? {
        guard trackedKeys.contains(key) else { return nil }
        return UserDefaults.standard.string(forKey: mirrorKey(for: key))
    }

    private static func mirrorKey(for key: String) -> String {
        mirrorPrefix + key
    }

    static func activeScreen() -> WorkoutSection {
        guard
            let rawValue = UserDefaults.standard.string(forKey: mirrorKey(for: "bf5_sc")),
            let data = rawValue.data(using: .utf8),
            let decoded = try? JSONDecoder().decode(String.self, from: data),
            let screen = WorkoutSection(rawValue: decoded)
        else {
            return .home
        }

        return screen
    }
}

enum AppSection: CaseIterable, Identifiable, Equatable, Hashable {
    case home
    case today
    case history
    case crossfit
    case plan
    case health

    var id: String { title }

    var title: String {
        switch self {
        case .home:
            "Home"
        case .today:
            "Workout"
        case .history:
            "Progress"
        case .crossfit:
            "WOD"
        case .plan:
            "Program"
        case .health:
            "Health"
        }
    }

    var systemImage: String {
        switch self {
        case .home:
            "house.fill"
        case .today:
            "figure.strengthtraining.traditional"
        case .history:
            "chart.line.uptrend.xyaxis"
        case .crossfit:
            "flame.fill"
        case .plan:
            "calendar"
        case .health:
            "heart.text.square.fill"
        }
    }

    var subtitle: String {
        switch self {
        case .home:
            "Overview, streaks, and your next training session."
        case .today:
            "Live workout logging with your existing program rules."
        case .history:
            "Progress, past sessions, and workout trends."
        case .crossfit:
            "Conditioning, scores, notes, and daily WOD tracking."
        case .plan:
            "Your phase structure, schedule, and program layout."
        case .health:
            "Recovery, readiness, and daily biometric context."
        }
    }

    var workoutSection: WorkoutSection? {
        switch self {
        case .home:
            .home
        case .today:
            .today
        case .history:
            .history
        case .crossfit:
            .crossfit
        case .plan:
            .plan
        case .health:
            nil
        }
    }
}

enum WorkoutSection: String, CaseIterable, Identifiable {
    case home
    case today
    case history
    case crossfit
    case plan

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home:
            "Home"
        case .today:
            "Workout"
        case .history:
            "Progress"
        case .crossfit:
            "WOD"
        case .plan:
            "Program"
        }
    }

    var systemImage: String {
        switch self {
        case .home:
            "house.fill"
        case .today:
            "figure.strengthtraining.traditional"
        case .history:
            "chart.line.uptrend.xyaxis"
        case .crossfit:
            "flame.fill"
        case .plan:
            "calendar"
        }
    }
}

struct WorkoutWebView: View {
    @StateObject private var browser = WorkoutBrowserModel()
    @State private var selectedTab: AppSection = .home
    @State private var showingLiveWorkout = false

    var body: some View {
        NavigationStack {
            ZStack {
                backgroundLayer
                    .ignoresSafeArea()

                if !showingLiveWorkout {
                    TabView(selection: $selectedTab) {
                        tabContent(for: .home)
                            .tabItem { Label("Home", systemImage: AppSection.home.systemImage) }
                            .tag(AppSection.home)

                        tabContent(for: .today)
                            .tabItem { Label("Workout", systemImage: AppSection.today.systemImage) }
                            .tag(AppSection.today)

                        tabContent(for: .plan)
                            .tabItem { Label("Program", systemImage: AppSection.plan.systemImage) }
                            .tag(AppSection.plan)

                        tabContent(for: .history)
                            .tabItem { Label("Progress", systemImage: AppSection.history.systemImage) }
                            .tag(AppSection.history)

                        tabContent(for: .health)
                            .tabItem { Label("Health", systemImage: AppSection.health.systemImage) }
                            .tag(AppSection.health)
                    }
                    .tint(AppTheme.gold)
                    .transition(.opacity)
                } else if let snapshot = browser.snapshot {
                    NativeLiveWorkoutView(
                        snapshot: snapshot,
                        onClose: closeLiveWorkout,
                        onFinish: { session in
                            if browser.saveNativeWorkoutSession(session) {
                                closeLiveWorkout()
                            }
                        }
                    )
                    .transition(.opacity)
                }

                if browser.isLoading && !browser.hasLoadedContent && browser.snapshot == nil {
                    loadingOverlay
                        .transition(.opacity)
                }

                if let message = browser.errorMessage, browser.snapshot == nil {
                    errorState(message)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: browser.isLoading)
            .animation(.spring(response: 0.35, dampingFraction: 0.82), value: browser.errorMessage)
            .animation(.spring(response: 0.3, dampingFraction: 0.9), value: selectedTab)
            .navigationTitle(showingLiveWorkout ? "Live Workout" : currentSection.title)
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .top, spacing: 0) {
                if browser.isLoading && browser.hasLoadedContent && !showingLiveWorkout {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(AppTheme.gold)
                        .padding(.horizontal, AppTheme.Spacing.l)
                        .padding(.bottom, AppTheme.Spacing.xs)
                }
            }
            .toolbarBackground(AppTheme.navy, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                if showingLiveWorkout && browser.snapshot == nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") {
                            closeLiveWorkout()
                        }
                        .buttonStyle(PrimaryButtonStyle())
                    }
                }
            }
            .onAppear {
                if browser.hasActiveWorkoutDraft {
                    resumeLiveWorkout()
                } else {
                    syncSelectedTab(selectedTab)
                }
            }
            .onChange(of: selectedTab) { _, section in
                syncSelectedTab(section)
            }
            .alert(
                "Workout History Needs Attention",
                isPresented: Binding(
                    get: { browser.historySaveError != nil },
                    set: { isPresented in
                        if !isPresented {
                            browser.clearHistorySaveError()
                        }
                    }
                )
            ) {
                Button("OK") {
                    browser.clearHistorySaveError()
                }
            } message: {
                Text(browser.historySaveError ?? "Try saving the workout again.")
            }
        }
    }

    @ViewBuilder
    private func tabContent(for section: AppSection) -> some View {
        switch section {
        case .home:
            if let snapshot = browser.snapshot {
                NativeWorkoutHomeView(
                    snapshot: snapshot,
                    isRefreshing: browser.isLoading,
                    hasActiveWorkout: browser.hasActiveWorkoutDraft,
                    onOpenWorkout: openRecommendedWorkout,
                    onResumeWorkout: resumeLiveWorkout,
                    onOpenProgram: { select(.plan) }
                )
            } else {
                WorkoutSnapshotLoadingView(title: "Home")
            }
        case .today:
            if let snapshot = browser.snapshot {
                NativeWorkoutTodayView(
                    snapshot: snapshot,
                    isRefreshing: browser.isLoading,
                    onOpenLiveWorkout: openRecommendedWorkout,
                    onOpenProgram: { select(.plan) }
                )
            } else {
                WorkoutSnapshotLoadingView(title: "Workout")
            }
        case .plan:
            if let snapshot = browser.snapshot {
                NativeProgramView(
                    snapshot: snapshot,
                    onOpenWorkout: { openRecommendedWorkout() },
                    onOpenProgramWorkout: { phaseID, phaseWeek, dayIndex in
                        let shouldResume = browser.activeDraftMatches(phaseID: phaseID, dayIndex: dayIndex)
                        if !shouldResume {
                            browser.discardNativeWorkoutDraft()
                        }
                        browser.updateProgramProgress(phaseID: phaseID, phaseWeek: phaseWeek, dayIndex: dayIndex)
                        openLiveWorkout(resumingDraft: shouldResume)
                    },
                    onUpdateProgramProgress: { phaseID, phaseWeek in
                        browser.updateProgramProgress(phaseID: phaseID, phaseWeek: phaseWeek)
                    },
                    onResetCrossfitWeek: { browser.resetCrossfitWeek() },
                    onOpenCrossfitSource: { browser.openCrossfitSource() },
                    onToggleCrossfitDone: { day, isDone in browser.setCrossfitDone(day: day, isDone: isDone) },
                    onUpdateCrossfitScore: { day, score in browser.updateCrossfitLog(day: day, patch: ["score": score]) },
                    onUpdateCrossfitNotes: { day, notes in browser.updateCrossfitLog(day: day, patch: ["notes": notes]) }
                )
            } else {
                WorkoutSnapshotLoadingView(title: "Program")
            }
        case .history:
            if let snapshot = browser.snapshot {
                NativeProgressView(
                    snapshot: snapshot,
                    historyExportURL: browser.historyExportURL,
                    historyNotice: browser.historyNotice,
                    onOpenWorkout: { select(.today) }
                )
            } else {
                WorkoutSnapshotLoadingView(title: "Progress")
            }
        case .health:
            HealthDashboardContent()
        case .crossfit:
            EmptyView()
        }
    }

    private var currentSection: AppSection {
        selectedTab
    }

    private var backgroundLayer: some View {
        Group {
            if selectedTab == .health {
                AppTheme.pageGradient
            } else if showingLiveWorkout {
                AppTheme.workoutCanvas
            } else {
                AppTheme.dashboardGradient
            }
        }
    }

    private func select(_ section: AppSection) {
        selectedTab = section
        syncSelectedTab(section)
    }

    private func syncSelectedTab(_ section: AppSection) {
        if section != .today {
            showingLiveWorkout = false
            browser.setNativeLiveMode(false)
        }
        if let workoutSection = section.workoutSection {
            browser.navigate(to: workoutSection)
        }
    }

    private func openLiveWorkout(resumingDraft: Bool = true) {
        selectedTab = .today
        if resumingDraft && browser.hasActiveWorkoutDraft {
            browser.restoreNativeWorkoutDraftContext()
        }
        browser.navigate(to: .today)
        browser.setNativeLiveMode(true)
        showingLiveWorkout = true
    }

    private func openRecommendedWorkout() {
        guard
            let snapshot = browser.snapshot,
            let phase = snapshot.currentPhase,
            let dayIndex = snapshot.recommendedDayIndex()
        else {
            openLiveWorkout()
            return
        }

        let shouldResume = browser.activeDraftMatches(phaseID: phase.id, dayIndex: dayIndex)
        if !shouldResume {
            browser.discardNativeWorkoutDraft()
        }

        let phaseWeek = min(max(snapshot.weekContext().phaseWeek, 1), 9)
        browser.updateProgramProgress(phaseID: phase.id, phaseWeek: phaseWeek, dayIndex: dayIndex)
        openLiveWorkout(resumingDraft: shouldResume)
    }

    private func resumeLiveWorkout() {
        selectedTab = .today
        browser.restoreNativeWorkoutDraftContext()
        browser.navigate(to: .today)
        browser.setNativeLiveMode(true)
        showingLiveWorkout = true
    }

    private func closeLiveWorkout() {
        showingLiveWorkout = false
        browser.setNativeLiveMode(false)
        browser.refreshActiveWorkoutDraftStatus()
    }

    private var loadingOverlay: some View {
        VStack(spacing: 12) {
            Image("BrandMark")
                .resizable()
                .scaledToFit()
                .frame(width: AppTheme.Size.icon, height: AppTheme.Size.icon)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.chip))
                .shadow(color: .black.opacity(0.18), radius: 8, y: 4)

            ProgressView()
                .tint(AppTheme.gold)

            Text("Pulling your latest training data")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
        }
        .frame(maxWidth: 280)
        .padding(.horizontal, AppTheme.Spacing.l)
        .padding(.vertical, AppTheme.Spacing.m)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: AppTheme.Radius.row))
        .shadow(color: .black.opacity(0.18), radius: AppTheme.Spacing.xl, y: AppTheme.Spacing.s)
    }

    private func errorState(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.slash")
                .font(.largeTitle.weight(.semibold))
                .foregroundStyle(AppTheme.gold)

            Text("Can't reach training data")
                .font(.title3.weight(.bold))

            Text(message)
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)

            Button {
                browser.reload()
            } label: {
                Label("Try Again", systemImage: "arrow.clockwise")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle())
        }
        .padding(AppTheme.Spacing.xl)
        .frame(maxWidth: 320)
        .background(.background, in: RoundedRectangle(cornerRadius: AppTheme.Radius.card))
        .shadow(color: .black.opacity(0.18), radius: AppTheme.Spacing.xxl, y: AppTheme.Spacing.m)
        .padding()
    }
}

final class WorkoutBrowserModel: ObservableObject {
    let homeURL = URL(string: "https://jeffb823.github.io/bechtel-fitness/")!
    private let cacheURL: URL
    private let historyStore: WorkoutHistoryStore

    @Published var isLoading = false
    @Published var hasLoadedContent = false
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var errorMessage: String?
    @Published private(set) var historyExportURL: URL?
    @Published private(set) var historyNotice: String?
    @Published private(set) var historySaveError: String?
    @Published var activeScreen: WorkoutSection = WorkoutNativeStorage.activeScreen()
    @Published private(set) var hasActiveWorkoutDraft = WorkoutNativeStorage.value(for: "bf5_active_workout") != nil
    @Published var snapshot: WorkoutEngineSnapshot? {
        didSet {
            persistSnapshot(snapshot)
        }
    }

    weak var webView: WKWebView?
    private var nativeLiveModeEnabled = false
    private var nativeLivePhaseID: Int?
    private var nativeLiveDayIndex: Int?

    init(fileManager: FileManager = .default) {
        let supportURL = (try? fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let folderURL = supportURL.appendingPathComponent("BechtelFitness", isDirectory: true)
        try? fileManager.createDirectory(at: folderURL, withIntermediateDirectories: true)
        cacheURL = folderURL.appendingPathComponent("last-snapshot.json")
        let durableStore = WorkoutHistoryStore(fileManager: fileManager, folderURL: folderURL)
        historyStore = durableStore

        let durableHistory: WorkoutHistoryLoadResult?
        let startupHistoryError: String?
        do {
            durableHistory = try durableStore.load()
            startupHistoryError = nil
        } catch {
            durableHistory = nil
            startupHistoryError = "Your protected history file could not be opened. Legacy workout data was left unchanged, and no file was overwritten."
        }

        let size = (try? fileManager.attributesOfItem(atPath: cacheURL.path)[.size] as? NSNumber)?.intValue ?? 0
        let cachedSnapshot: WorkoutEngineSnapshot?
        if size > 0,
           size <= 200_000,
           let data = try? Data(contentsOf: cacheURL) {
            cachedSnapshot = try? JSONDecoder().decode(WorkoutEngineSnapshot.self, from: data)
        } else {
            cachedSnapshot = nil
        }

        var localSnapshot = NativeProgramStore.bundledSnapshot() ?? cachedSnapshot
        if var hydratedSnapshot = localSnapshot {
            let legacyLogs = Self.storedValue(for: "bf5_l", as: [String: [WorkoutLoggedSession]].self)
                ?? cachedSnapshot?.logs
                ?? hydratedSnapshot.logs
            hydratedSnapshot.settings = Self.storedValue(for: "bf5_s", as: WorkoutEngineSettings.self)
                ?? cachedSnapshot?.settings
                ?? hydratedSnapshot.settings
            hydratedSnapshot.logs = durableHistory?.logs ?? legacyLogs
            hydratedSnapshot.crossfitWeek = Self.storedValue(for: "bf5_cf_week", as: CrossfitWeek.self)
                ?? cachedSnapshot?.crossfitWeek
                ?? hydratedSnapshot.crossfitWeek
            hydratedSnapshot.crossfitLogs = Self.storedValue(for: "bf5_cf_logs", as: [String: CrossfitDayLog].self)
                ?? cachedSnapshot?.crossfitLogs
                ?? hydratedSnapshot.crossfitLogs
            localSnapshot = hydratedSnapshot
        }

        snapshot = localSnapshot
        hasLoadedContent = localSnapshot != nil
        errorMessage = localSnapshot == nil ? "The bundled training program could not be loaded." : nil
        historySaveError = startupHistoryError

        if durableHistory?.recoveredFromBackup == true {
            historyNotice = "Workout history was restored from the most recent backup."
        }

        if let logs = localSnapshot?.logs {
            do {
                if durableHistory == nil && startupHistoryError == nil {
                    try durableStore.save(logs)
                    historyNotice = logs.isEmpty ? nil : "Existing workout history was moved into protected local storage."
                }
                historyExportURL = try durableStore.prepareExport(logs)
            } catch {
                historySaveError = "Workout history protection could not be initialized: \(error.localizedDescription)"
            }
        }
    }

    func goBack() {
        webView?.goBack()
    }

    func goForward() {
        webView?.goForward()
    }

    func reload() {
        guard var refreshedSnapshot = NativeProgramStore.bundledSnapshot() else {
            errorMessage = "The bundled training program could not be loaded."
            return
        }

        refreshedSnapshot.settings = Self.storedValue(for: "bf5_s", as: WorkoutEngineSettings.self) ?? refreshedSnapshot.settings
        refreshedSnapshot.logs = (try? historyStore.load())?.logs
            ?? Self.storedValue(for: "bf5_l", as: [String: [WorkoutLoggedSession]].self)
            ?? refreshedSnapshot.logs
        refreshedSnapshot.crossfitWeek = Self.storedValue(for: "bf5_cf_week", as: CrossfitWeek.self) ?? refreshedSnapshot.crossfitWeek
        refreshedSnapshot.crossfitLogs = Self.storedValue(for: "bf5_cf_logs", as: [String: CrossfitDayLog].self) ?? refreshedSnapshot.crossfitLogs

        snapshot = refreshedSnapshot
        hasLoadedContent = true
        errorMessage = nil
    }

    func openInSafari() {
        UIApplication.shared.open(webView?.url ?? homeURL)
    }

    func openCrossfitSource() {
        guard let source = snapshot?.crossfitWeek?.sourceUrl,
              let sourceURL = URL(string: source)
        else {
            return
        }
        UIApplication.shared.open(sourceURL)
    }

    func navigate(to screen: WorkoutSection) {
        activeScreen = screen
        persistStorageValue(screen.rawValue, key: "bf5_sc")
    }

    func syncActiveScreen(_ screen: WorkoutSection) {
        activeScreen = screen
    }

    func applyPendingNavigationIfNeeded() {}

    func updateNavigationState(from webView: WKWebView) {
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
    }

    func requestSnapshot() {}

    func setNativeLiveMode(_ enabled: Bool) {
        nativeLiveModeEnabled = enabled
        if enabled {
            nativeLivePhaseID = snapshot?.settings.currentPhase
            nativeLiveDayIndex = snapshot?.settings.currentDayIndex
        } else {
            nativeLivePhaseID = nil
            nativeLiveDayIndex = nil
        }
    }

    func receiveWebSnapshot(_ incomingSnapshot: WorkoutEngineSnapshot) {
        var resolvedSnapshot = incomingSnapshot

        // The hidden web engine continues refreshing while the native logger is
        // open. Lock its phase/day to the workout that was actually started so
        // a refresh cannot relabel in-memory set logs as a different workout.
        if nativeLiveModeEnabled,
           let nativeLivePhaseID,
           let nativeLiveDayIndex {
            resolvedSnapshot.settings.currentPhase = nativeLivePhaseID
            resolvedSnapshot.settings.currentDayIndex = nativeLiveDayIndex
        }

        snapshot = resolvedSnapshot
    }

    func refreshActiveWorkoutDraftStatus() {
        hasActiveWorkoutDraft = WorkoutNativeStorage.value(for: "bf5_active_workout") != nil
    }

    func activeDraftMatches(phaseID: Int, dayIndex: Int) -> Bool {
        guard
            let rawDraft = WorkoutNativeStorage.value(for: "bf5_active_workout"),
            let data = rawDraft.data(using: .utf8),
            let draft = try? JSONDecoder().decode(NativeActiveWorkoutDraft.self, from: data)
        else {
            return false
        }

        return draft.phase == phaseID && draft.dayIndex == dayIndex
    }

    func discardNativeWorkoutDraft() {
        WorkoutNativeStorage.save(key: "bf5_active_workout", value: nil)
        hasActiveWorkoutDraft = false
    }

    func receiveWebStorageValue(key: String, value: String?) {
        // The native logger owns this key while it is open. Ignoring the web
        // mirror here prevents a queued storage callback from restoring the
        // workout draft that the user explicitly switched away from.
        if nativeLiveModeEnabled && key == "bf5_active_workout" {
            return
        }
        WorkoutNativeStorage.save(key: key, value: value)
    }

    func restoreNativeWorkoutDraftContext() {
        refreshActiveWorkoutDraftStatus()
        guard
            let rawDraft = WorkoutNativeStorage.value(for: "bf5_active_workout"),
            let data = rawDraft.data(using: .utf8),
            let draft = try? JSONDecoder().decode(NativeActiveWorkoutDraft.self, from: data),
            var snapshot
        else {
            return
        }

        snapshot.settings.currentPhase = draft.phase
        snapshot.settings.currentDayIndex = draft.dayIndex
        self.snapshot = snapshot
    }

    func applyNativePresentationMode() {
    }

    func updateProgramProgress(phaseID: Int, phaseWeek: Int, dayIndex: Int? = nil) {
        let boundedWeek = min(max(phaseWeek, 1), 9)
        let resolvedPhaseID = snapshot?.phases.first(where: { $0.id == phaseID })?.id ?? snapshot?.phases.first?.id ?? phaseID
        applyOptimisticProgramProgress(phaseID: resolvedPhaseID, phaseWeek: boundedWeek, dayIndex: dayIndex)
    }

    func updateCrossfitLog(day: String, patch: [String: Any]) {
        guard var updatedSnapshot = snapshot else { return }

        var logs = updatedSnapshot.crossfitLogs ?? [:]
        var log = logs[day] ?? CrossfitDayLog(
            done: nil,
            completedOn: nil,
            score: nil,
            notes: nil
        )

        if let done = patch["done"] as? Bool {
            log.done = done
        }
        if let completedOn = patch["completedOn"] as? String {
            log.completedOn = completedOn.isEmpty ? nil : completedOn
        }
        if let score = patch["score"] as? String {
            log.score = score.isEmpty ? nil : score
        }
        if let notes = patch["notes"] as? String {
            log.notes = notes.isEmpty ? nil : notes
        }

        logs[day] = log
        updatedSnapshot.crossfitLogs = logs
        snapshot = updatedSnapshot
        persistStorageValue(logs, key: "bf5_cf_logs")
    }

    func setCrossfitDone(day: String, isDone: Bool) {
        updateCrossfitLog(
            day: day,
            patch: [
                "done": isDone,
                "completedOn": isDone ? todayStorageDateKey() : ""
            ]
        )
    }

    func resetCrossfitWeek() {
        guard var updatedSnapshot = snapshot else { return }

        updatedSnapshot.crossfitWeek = NativeProgramStore.bundledSnapshot()?.crossfitWeek
        updatedSnapshot.crossfitLogs = [:]
        snapshot = updatedSnapshot

        if let crossfitWeek = updatedSnapshot.crossfitWeek {
            persistStorageValue(crossfitWeek, key: "bf5_cf_week")
        } else {
            WorkoutNativeStorage.save(key: "bf5_cf_week", value: nil)
        }
        persistStorageValue([String: CrossfitDayLog](), key: "bf5_cf_logs")
    }

    @discardableResult
    func saveNativeWorkoutSession(_ session: WorkoutLoggedSession) -> Bool {
        let updatedSnapshot = snapshot ?? NativeProgramStore.bundledSnapshot()
        guard var updatedSnapshot else {
            historySaveError = "The training program is unavailable, so this workout could not be filed. Try again without closing the workout."
            return false
        }

        let key = storageDateKey(for: Date())
        var dayLogs = updatedSnapshot.logs[key] ?? []
        let isDuplicate = session.sessionId.map { sessionID in
            dayLogs.contains { $0.sessionId == sessionID }
        } ?? false
        if !isDuplicate {
            dayLogs.append(session)
        }
        updatedSnapshot.logs[key] = dayLogs

        if let phase = updatedSnapshot.currentPhase, !phase.days.isEmpty {
            updatedSnapshot.settings.currentDayIndex = updatedSnapshot.recommendedDayIndex() ?? ((updatedSnapshot.settings.currentDayIndex + 1) % phase.days.count)
        }

        do {
            let encodedLogs = try Self.encodedStorageValue(updatedSnapshot.logs)
            let encodedSettings = try Self.encodedStorageValue(updatedSnapshot.settings)
            try historyStore.save(updatedSnapshot.logs)

            snapshot = updatedSnapshot
            WorkoutNativeStorage.save(key: "bf5_l", value: encodedLogs)
            WorkoutNativeStorage.save(key: "bf5_s", value: encodedSettings)
            WorkoutNativeStorage.save(key: "bf5_active_workout", value: nil)
            refreshActiveWorkoutDraftStatus()
            historyExportURL = try? historyStore.prepareExport(updatedSnapshot.logs)
            historyNotice = "Workout history is protected locally and ready to export."
            historySaveError = nil
            return true
        } catch {
            historySaveError = "Your workout is still open and has not been cleared. \(error.localizedDescription) Try saving again."
            return false
        }
    }

    func clearHistorySaveError() {
        historySaveError = nil
    }

    private func evaluateNavigation(on webView: WKWebView, to screen: WorkoutSection) {
        let script = "window.__bfNativeNavigate && window.__bfNativeNavigate('\(screen.rawValue)');"
        webView.evaluateJavaScript(script)
    }

    func applyPendingProgramProgressUpdate() {
    }

    private func applyOptimisticProgramProgress(phaseID: Int, phaseWeek: Int, dayIndex: Int? = nil) {
        guard var snapshot else { return }
        guard let phase = snapshot.phases.first(where: { $0.id == phaseID }) ?? snapshot.phases.first else { return }

        let absoluteWeek = ((phase.id - 1) * 9) + phaseWeek
        let startOfToday = Calendar.current.startOfDay(for: Date())
        let startDate = Calendar.current.date(byAdding: .day, value: -((absoluteWeek - 1) * 7), to: startOfToday) ?? startOfToday
        let previousPhaseID = snapshot.settings.currentPhase
        let previousDayIndex = snapshot.settings.currentDayIndex

        snapshot.settings.startDate = storageDateKey(for: startDate)
        snapshot.settings.currentPhase = phase.id
        if let dayIndex, phase.days.indices.contains(dayIndex) {
            snapshot.settings.currentDayIndex = dayIndex
        } else {
            snapshot.settings.currentDayIndex = previousPhaseID == phase.id && phase.days.indices.contains(previousDayIndex) ? previousDayIndex : 0
        }

        if let data = try? JSONEncoder().encode(snapshot.settings),
           let encoded = String(data: data, encoding: .utf8) {
            WorkoutNativeStorage.save(key: "bf5_s", value: encoded)
        }

        self.snapshot = snapshot
    }

    private func persistStorageValue<T: Encodable>(_ value: T, key: String) {
        guard let data = try? JSONEncoder().encode(value),
              let encoded = String(data: data, encoding: .utf8)
        else {
            return
        }
        WorkoutNativeStorage.save(key: key, value: encoded)
    }

    private static func storedValue<T: Decodable>(for key: String, as type: T.Type) -> T? {
        guard let rawValue = WorkoutNativeStorage.value(for: key),
              let data = rawValue.data(using: .utf8)
        else {
            return nil
        }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func encodedStorageValue<T: Encodable>(_ value: T) throws -> String {
        let data = try JSONEncoder().encode(value)
        guard let encoded = String(data: data, encoding: .utf8) else {
            throw WorkoutHistoryStoreError.invalidArchive
        }
        return encoded
    }

    private func syncNativeWorkoutSessionToWebStorage(logs: [String: [WorkoutLoggedSession]], settings: WorkoutEngineSettings) {
        guard let webView,
              let logsData = try? JSONEncoder().encode(logs),
              let settingsData = try? JSONEncoder().encode(settings),
              let logsString = String(data: logsData, encoding: .utf8),
              let settingsString = String(data: settingsData, encoding: .utf8),
              let logsLiteral = jsonLiteral(logsString),
              let settingsLiteral = jsonLiteral(settingsString)
        else {
            return
        }

        let script = """
        try {
          localStorage.setItem('bf5_l', \(logsLiteral));
          localStorage.setItem('bf5_s', \(settingsLiteral));
          localStorage.removeItem('bf5_active_workout');
          window.__bfSendSnapshot && window.__bfSendSnapshot();
        } catch (error) {}
        """
        webView.evaluateJavaScript(script)
    }

    private func persistSnapshot(_ snapshot: WorkoutEngineSnapshot?) {
        guard let snapshot else { return }
        let cacheURL = cacheURL
        DispatchQueue.global(qos: .utility).async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: cacheURL, options: [.atomic])
        }
    }

    private func jsonLiteral(_ value: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(value) || value is String || value is NSNumber || value is NSNull else {
            return nil
        }

        if let string = value as? String {
            guard let data = try? JSONEncoder().encode(string), let encoded = String(data: data, encoding: .utf8) else {
                return nil
            }
            return encoded
        }

        guard let data = try? JSONSerialization.data(withJSONObject: value, options: []),
              let encoded = String(data: data, encoding: .utf8)
        else {
            return nil
        }

        return encoded
    }

    private func todayStorageDateKey() -> String {
        storageDateKey(for: Date())
    }

    private func storageDateKey(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

struct WorkoutBrowser: UIViewRepresentable {
    @ObservedObject var model: WorkoutBrowserModel

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: nativeStorageSeedScript(),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
        )
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: embeddedModeScript,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            )
        )
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: nativeSnapshotBridgeScript,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            )
        )
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: nativeStorageBridgeScript,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            )
        )
        configuration.userContentController.add(context.coordinator, name: "bfNavigation")
        configuration.userContentController.add(context.coordinator, name: "bfStorage")
        configuration.userContentController.add(context.coordinator, name: "bfSnapshot")

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.allowsBackForwardNavigationGestures = true
        webView.navigationDelegate = context.coordinator
        webView.scrollView.contentInsetAdjustmentBehavior = .automatic
        webView.isOpaque = false
        webView.backgroundColor = UIColor.clear
        webView.scrollView.backgroundColor = UIColor.clear
        let refreshControl = UIRefreshControl()
        refreshControl.addTarget(
            context.coordinator,
            action: #selector(Coordinator.handleRefreshControl(_:)),
            for: .valueChanged
        )
        webView.scrollView.refreshControl = refreshControl
        model.webView = webView
        webView.load(URLRequest(url: model.homeURL, cachePolicy: .returnCacheDataElseLoad))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        model.webView = webView

        if webView.url == nil && !model.isLoading {
            webView.load(URLRequest(url: model.homeURL, cachePolicy: .returnCacheDataElseLoad))
        } else {
            model.applyPendingNavigationIfNeeded()
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "bfNavigation")
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "bfStorage")
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "bfSnapshot")
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        private let model: WorkoutBrowserModel

        init(model: WorkoutBrowserModel) {
            self.model = model
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "bfNavigation" {
                guard let screenID = message.body as? String, let screen = WorkoutSection(rawValue: screenID) else { return }

                DispatchQueue.main.async {
                    self.model.syncActiveScreen(screen)
                }
                return
            }

            if message.name == "bfStorage" {
                guard let payload = message.body as? [String: Any], let key = payload["key"] as? String else { return }
                let value = payload["value"] as? String
                self.model.receiveWebStorageValue(key: key, value: value)
                return
            }

            if message.name == "bfSnapshot" {
                guard let payload = message.body as? String, let data = payload.data(using: .utf8) else { return }

                do {
                    let snapshot = try JSONDecoder().decode(WorkoutEngineSnapshot.self, from: data)
                    DispatchQueue.main.async {
                        self.model.receiveWebSnapshot(snapshot)
                    }
                } catch {
                    return
                }
            }
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            model.isLoading = true
            model.errorMessage = nil
            model.updateNavigationState(from: webView)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            model.isLoading = false
            model.hasLoadedContent = true
            webView.scrollView.refreshControl?.endRefreshing()
            model.updateNavigationState(from: webView)
            model.applyPendingNavigationIfNeeded()
            model.applyNativePresentationMode()
            model.applyPendingProgramProgressUpdate()
            webView.evaluateJavaScript("window.__bfReportScreen && window.__bfReportScreen();")
            model.requestSnapshot()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            handle(error, webView: webView)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            handle(error, webView: webView)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }

            if ["tel", "mailto"].contains(url.scheme?.lowercased()) {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }

            decisionHandler(.allow)
        }

        @objc func handleRefreshControl(_ sender: UIRefreshControl) {
            model.reload()
        }

        private func handle(_ error: Error, webView: WKWebView) {
            let nsError = error as NSError
            guard nsError.code != NSURLErrorCancelled else { return }

            model.isLoading = false
            webView.scrollView.refreshControl?.endRefreshing()
            model.errorMessage = "Check your connection, then retry. Your saved workout logs still live in the site once it loads."
            model.updateNavigationState(from: webView)
        }
    }
}

private func nativeStorageSeedScript() -> String {
    let snapshot = WorkoutNativeStorage.snapshot()
    let jsonData = (try? JSONSerialization.data(withJSONObject: snapshot, options: [])) ?? Data("{}".utf8)
    let json = String(data: jsonData, encoding: .utf8) ?? "{}"

    return """
    (function() {
      var seed = \(json);
      try {
        Object.keys(seed).forEach(function(key) {
          if (localStorage.getItem(key) == null && typeof seed[key] === 'string') {
            localStorage.setItem(key, seed[key]);
          }
        });
      } catch (error) {}
    })();
    """
}

private let embeddedModeScript = """
(function() {
  if (window.__bfNativeBridgeLoaded) return;
  window.__bfNativeBridgeLoaded = true;

  function postScreen(screen) {
    try {
      window.webkit.messageHandlers.bfNavigation.postMessage(screen);
    } catch (error) {}
  }

  function currentScreen() {
    var active = document.querySelector('.nav .ntab.on');
    if (!active) return null;
    var label = (active.textContent || '').trim().toLowerCase();
    var map = {
      'home': 'home',
      'workout': 'today',
      'progress': 'history',
      'wod': 'crossfit',
      'program': 'plan'
    };
    return map[label] || null;
  }

  function reportCurrentScreen() {
    var screen = currentScreen();
    if (screen) {
      postScreen(screen);
    }
    return screen;
  }

  function navButtonFor(screen) {
    var labelMap = {
      'home': 'home',
      'today': 'workout',
      'history': 'progress',
      'crossfit': 'wod',
      'plan': 'program'
    };
    var target = labelMap[screen];
    if (!target) return null;

    return Array.from(document.querySelectorAll('.nav .ntab')).find(function(button) {
      return ((button.textContent || '').trim().toLowerCase() === target);
    }) || null;
  }

  window.__bfNativeNavigate = function(screen) {
    var button = navButtonFor(screen);
    if (!button) return false;
    button.click();
    return true;
  };

  window.__bfReportScreen = reportCurrentScreen;

  window.__bfNativeSetLiveMode = function(enabled) {
    if (enabled) {
      document.documentElement.setAttribute('data-bf-live', '1');
    } else {
      document.documentElement.removeAttribute('data-bf-live');
    }
    return true;
  };

  function attachObserver() {
    var nav = document.querySelector('.nav');
    if (!nav) return false;

    reportCurrentScreen();

    var observer = new MutationObserver(function() {
      reportCurrentScreen();
    });

    observer.observe(nav, {
      subtree: true,
      attributes: true,
      attributeFilter: ['class']
    });

    return true;
  }

  (function waitForNav(attempt) {
    if (attachObserver()) return;
    if (attempt > 80) return;
    setTimeout(function() { waitForNav(attempt + 1); }, 150);
  })(0);

  if (!document.getElementById('bf-embedded-style')) {
    var style = document.createElement('style');
    style.id = 'bf-embedded-style';
    style.textContent = `
      html,
      body {
        background: #07111f !important;
      }

      #root {
        max-width: none !important;
        min-height: 100vh !important;
      }

      .screen {
        bottom: 0 !important;
      }

      .nav {
        display: none !important;
      }

      html[data-bf-live="1"],
      html[data-bf-live="1"] body {
        background: #07111f !important;
      }

      html[data-bf-live="1"] .screen {
        padding-top: 8px !important;
      }
    `;
    document.head.appendChild(style);
  }
})();
"""

private let nativeSnapshotBridgeScript = """
(function() {
  if (window.__bfNativeSnapshotBridgeLoaded) return;
  window.__bfNativeSnapshotBridgeLoaded = true;

  function pad2(value) {
    return String(value).padStart(2, '0');
  }

  function todayString() {
    var now = new Date();
    return now.getFullYear() + '-' + pad2(now.getMonth() + 1) + '-' + pad2(now.getDate());
  }

  function storageDateKey(date) {
    return date.getFullYear() + '-' + pad2(date.getMonth() + 1) + '-' + pad2(date.getDate());
  }

  function readStorage(key, fallback) {
    try {
      var value = localStorage.getItem(key);
      return value ? JSON.parse(value) : fallback;
    } catch (error) {
      return fallback;
    }
  }

  function asDayLogs(day) {
    return Array.isArray(day) ? day : (day ? [day] : []);
  }

  function normalizeLogs(raw) {
    if (!raw || typeof raw !== 'object') return {};
    return Object.entries(raw).reduce(function(result, entry) {
      var date = entry[0];
      var value = entry[1];
      result[date] = asDayLogs(value).filter(Boolean).map(function(item, index) {
        return Object.assign({}, item, {
          completedAt: item.completedAt || (date + 'T00:00:00'),
          sessionId: item.sessionId || (date + '-' + (index + 1))
        });
      });
      return result;
    }, {});
  }

  function currentScreen() {
    var active = document.querySelector('.nav .ntab.on');
    if (!active) return readStorage('bf5_sc', 'home');
    var label = (active.textContent || '').trim().toLowerCase();
    var map = {
      'home': 'home',
      'workout': 'today',
      'progress': 'history',
      'wod': 'crossfit',
      'program': 'plan'
    };
    return map[label] || readStorage('bf5_sc', 'home');
  }

  window.__bfSendSnapshot = function() {
    var payload = {
      screen: currentScreen(),
      settings: readStorage('bf5_s', { startDate: todayString(), currentPhase: 1, currentDayIndex: 0 }),
      logs: normalizeLogs(readStorage('bf5_l', {})),
      phases: (window.WORKOUT_DATA && window.WORKOUT_DATA.phases) || [],
      crossfitWeek: readStorage('bf5_cf_week', null),
      crossfitLogs: readStorage('bf5_cf_logs', {})
    };

    try {
      window.webkit.messageHandlers.bfSnapshot.postMessage(JSON.stringify(payload));
    } catch (error) {}
  };

  window.__bfNativeUpdateCrossfitLog = function(day, patch) {
    try {
      var logs = readStorage('bf5_cf_logs', {});
      logs[day] = Object.assign({}, logs[day] || {}, patch || {});
      localStorage.setItem('bf5_cf_logs', JSON.stringify(logs));
      window.__bfSendSnapshot();
      return true;
    } catch (error) {
      return false;
    }
  };

  window.__bfNativeUpdateProgramProgress = function(phaseID, phaseWeek, dayIndexOverride) {
    try {
      var phases = (window.WORKOUT_DATA && window.WORKOUT_DATA.phases) || [];
      var targetPhaseID = parseInt(phaseID, 10);
      var targetWeek = Math.max(1, Math.min(9, parseInt(phaseWeek, 10) || 1));
      var phase = phases.find(function(item) { return item.id === targetPhaseID; }) || phases[0];
      if (!phase) return false;

      var current = readStorage('bf5_s', { startDate: todayString(), currentPhase: 1, currentDayIndex: 0 });
      var absoluteWeek = ((phase.id - 1) * 9) + targetWeek;
      var startDate = new Date();
      startDate.setHours(0, 0, 0, 0);
      startDate.setDate(startDate.getDate() - ((absoluteWeek - 1) * 7));

      var dayIndex = current.currentPhase === phase.id ? (parseInt(current.currentDayIndex, 10) || 0) : 0;
      if (dayIndexOverride !== null && dayIndexOverride !== undefined) {
        dayIndex = parseInt(dayIndexOverride, 10) || 0;
      }
      if (!phase.days || !phase.days[dayIndex]) {
        dayIndex = 0;
      }

      localStorage.setItem('bf5_s', JSON.stringify(Object.assign({}, current, {
        startDate: storageDateKey(startDate),
        currentPhase: phase.id,
        currentDayIndex: dayIndex
      })));
      window.__bfSendSnapshot();
      return true;
    } catch (error) {
      return false;
    }
  };

  window.__bfNativeResetCrossfitWeek = function() {
    try {
      if (typeof DEFAULT_CROSSFIT_WEEK !== 'undefined') {
        localStorage.setItem('bf5_cf_week', JSON.stringify(DEFAULT_CROSSFIT_WEEK));
      }
      window.__bfSendSnapshot();
      return true;
    } catch (error) {
      return false;
    }
  };

  setTimeout(function() {
    window.__bfSendSnapshot && window.__bfSendSnapshot();
  }, 0);
})();
"""

private let nativeStorageBridgeScript = """
(function() {
  if (window.__bfNativeStorageBridgeLoaded) return;
  window.__bfNativeStorageBridgeLoaded = true;

  var trackedKeys = ['bf5_s', 'bf5_l', 'bf5_sc', 'bf5_cf_week', 'bf5_cf_logs', 'bf5_active_workout', 'bf_guided_workout'];

  function shouldTrack(key) {
    return trackedKeys.indexOf(key) !== -1;
  }

  function postValue(key, value) {
    try {
      window.webkit.messageHandlers.bfStorage.postMessage({ key: key, value: value });
    } catch (error) {}
  }

  try {
    trackedKeys.forEach(function(key) {
      var value = localStorage.getItem(key);
      if (value !== null) {
        postValue(key, value);
      }
    });
  } catch (error) {}

  var originalSetItem = Storage.prototype.setItem;
  Storage.prototype.setItem = function(key, value) {
    var result = originalSetItem.apply(this, arguments);
    var trackedKey = String(key);
    if (shouldTrack(trackedKey)) {
      postValue(trackedKey, this.getItem(trackedKey));
      if (window.__bfSendSnapshot) {
        window.__bfSendSnapshot();
      }
    }
    return result;
  };

  var originalRemoveItem = Storage.prototype.removeItem;
  Storage.prototype.removeItem = function(key) {
    var trackedKey = String(key);
    var result = originalRemoveItem.apply(this, arguments);
    if (shouldTrack(trackedKey)) {
      postValue(trackedKey, null);
      if (window.__bfSendSnapshot) {
        window.__bfSendSnapshot();
      }
    }
    return result;
  };
})();
"""

private extension AppSection {
    init(from section: WorkoutSection) {
        switch section {
        case .home:
            self = .home
        case .today:
            self = .today
        case .history:
            self = .history
        case .crossfit:
            self = .crossfit
        case .plan:
            self = .plan
        }
    }
}
