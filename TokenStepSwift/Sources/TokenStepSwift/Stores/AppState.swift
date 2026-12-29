import AppKit
import Network
import Foundation
import UniformTypeIdentifiers

// Coalesce requests while the initial cache, a collection, or a prior
// upload is outstanding. Never retain the snapshot or carry a force request
// to a different enrollment.
struct PendingTeamUsageSync {
    private var request: (device: String, force: Bool)?
    private var deferred = false

    mutating func enqueue(device: String, force: Bool) {
        deferred = false
        request = (device, force || (request?.device == device && request?.force == true))
    }

    // A changing source invalidates the skip checkpoint, not the persisted
    // snapshot. Don't drain a timer tick in the middle of that collection.
    // A new timer tick or a completed stable pass can use validated buckets
    // even on machines that append logs on every pass.
    mutating func deferUntilNextRequest() -> Bool {
        guard request != nil else { return false }
        deferred = true
        return true
    }

    mutating func take(device: String?, busy: Bool) -> Bool? {
        guard request?.device == device else { request = nil; return nil }
        guard !busy, !deferred else { return nil }
        defer { request = nil }
        return request?.force
    }
}

@MainActor
final class AppState: ObservableObject {
    @Published private(set) var snapshot: UsageSnapshot = .empty
    private(set) var historyPricing = HistoryPricingIndex()
    @Published private(set) var isLoadingSnapshot = true
    @Published private(set) var credentialStorageAvailable = false
    private var pendingSync = PendingTeamUsageSync()
    #if TOKENSTEP_TESTING
    private var renderingFixture = false
    #endif
    private var initialSnapshotTask: Task<Void, Never>?
    private var pendingForegroundRefresh = false
    @Published private(set) var settings: TokenStepSettings = .defaults
    @Published private(set) var isRefreshing = false
    @Published private(set) var autostartEnabled = false
    @Published private(set) var isCheckingForUpdates = false
    @Published private(set) var isRefreshingCodexQuota = false
    @Published private(set) var codexQuota: CodexQuotaSnapshot = .unavailable
    @Published private(set) var claudeQuota: CodexQuotaSnapshot = .unavailable
    @Published private(set) var isDownloadingUpdate = false
    @Published private(set) var updateDownloadProgress = 0.0
    @Published private(set) var updateInstallStatus = L("准备更新")
    @Published private(set) var availableUpdate: AvailableUpdate?
    @Published private(set) var lastUpdateCheckAt: Date?
    @Published private(set) var updateDownloadedURL: URL?
    @Published private(set) var tokenIslandAvailable = TokenIslandDisplayDetector.isAvailable
    @Published private(set) var showsUsageRecalibrationNotice = false
    @Published private(set) var showsPricingReestimationNotice = false
    @Published private(set) var teamSyncState: TeamSyncPersistentState?
    @Published private(set) var isTeamSyncing = false
    @Published var additionalDeviceCode: TeamSyncAdditionalDeviceCode?
    @Published var isCreatingDeviceCode = false
    @Published private(set) var teamSyncActionError: String?
    @Published private(set) var communityRank: TeamSyncCommunityRank?
    @Published private(set) var isRefreshingCommunityRank = false
    @Published private(set) var communityRankError: String?
    @Published private(set) var communityLeaderboard: TeamSyncPublicLeaderboard?
    @Published private(set) var isRefreshingCommunityLeaderboard = false
    @Published private(set) var communityLeaderboardError: String?
    @Published private(set) var isOpeningCommunityLeaderboard = false
    @Published private(set) var cursorImportStatus: String?
    @Published private(set) var cursorImportedUsageRecordCount: Int? = nil
    @Published private(set) var sourceUpdate: SourceRelease?
    @Published private(set) var sourceUpdateStatus = ""
    private var checkingSource = false
    @Published var lastError: String?

    private var timer: Timer?
    private var foregroundTimer: Timer?
    private var teamSyncTimer: Timer?
    private var pathMonitor: NWPathMonitor?
    private var wakeObserver: NSObjectProtocol?
    private var recoveryTask: Task<Void, Never>?
    private var lastRecovery: Date?
    private var recoveryDevice: String?

    private func observeConnectivity() {
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.scheduleOfflineRecovery() }
        }
        monitor.start(queue: DispatchQueue(label: "TokenFleet.network", qos: .utility))
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.scheduleOfflineRecovery() }
        }
    }

    private func scheduleOfflineRecovery() {
        guard let state = teamSyncState, settings.teamSyncEnabled, state.isEnrolled,
              !state.automaticRetryStopped, state.lastFailureWasOffline == true else { return }
        recoveryTask?.cancel()
        let delay = max(3, 60 - Date().timeIntervalSince(lastRecovery ?? .distantPast))
        recoveryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(min(delay, 60) * 1_000_000_000))
            guard !Task.isCancelled, let self, self.settings.teamSyncEnabled,
                  self.pathMonitor?.currentPath.status == .satisfied,
                  self.teamSyncState?.devicePublicID == state.devicePublicID,
                  self.teamSyncState?.lastFailureWasOffline == true,
                  self.teamSyncState?.automaticRetryStopped == false else { return }
            self.lastRecovery = Date()
            self.recoveryDevice = state.devicePublicID
            self.syncTeamUsage(force: false)
        }
    }
    private var initialUsageRefreshTask: Task<Void, Never>?
    private var teamSyncStateLoadTask: Task<Void, Never>?
    private var pendingInitialRankRefresh = false
    private var communityRankTask: Task<Void, Never>?
    private var pendingKeychainCheck = false
    private var foregroundRefreshSurfaces = Set<String>()
    private var pendingRefreshAfterCurrent = false
    private var pendingForcedRefresh = false
    private var lastQuotaRefreshAttemptAt: Date?
    private var lastCommunityRankRefreshAttemptAt: Date?
    private var lastCommunityLeaderboardRefreshAttemptAt: Date?
    private var lastAutomaticUsageRefreshAttemptAt: Date?
    private var lastUsageObservedAt: Date?
    private let fixedCommunityServerOrigin: URL?

    convenience init() {
        #if TOKENSTEP_TESTING
        if let rawOrigin = ProcessInfo.processInfo.environment[
            "TOKENFLEET_TEST_COMMUNITY_SERVER_ORIGIN"
        ], !rawOrigin.isEmpty {
            self.init(
                communityServerOrigin:
                    TeamSyncCommunityServerConfiguration.explicitTestingOrigin(rawOrigin)
            )
            if ProcessInfo.processInfo.environment[
                "TOKENFLEET_TEST_BETA8_COMMUNITY_FIXTURE"
            ] == "1" {
                applyCommunityRenderFixture(
                    rank: Beta8CommunityRenderFixture.rank(),
                    leaderboard: Beta8CommunityRenderFixture.leaderboard()
                )
            } else {
                applyEnvironmentCommunityRenderFixtureIfPresent()
            }
            return
        }
        #endif
        self.init(
            communityServerOrigin: TeamSyncCommunityServerConfiguration.productionOrigin
        )
    }

    #if TOKENSTEP_TESTING
    // Render fixtures only consume the files they seeded. Do not bootstrap
    // quota readers, Keychain, autostart, timers, or the live sync service.
    init(renderFixtureOrigin rawValue: String?) {
        fixedCommunityServerOrigin = rawValue.flatMap {
            TeamSyncCommunityServerConfiguration.explicitTestingOrigin($0)
        }
        renderingFixture = true
        credentialStorageAvailable = true
        settings = DataService.loadSettings()
        TokenStepLocalization.apply(settings.language)
        TokenStepThemeRuntime.apply(settings.theme)
        startSnapshotLoad()
    }
    #endif

    private init(communityServerOrigin: URL?) {
        fixedCommunityServerOrigin = communityServerOrigin
        loadSettings()
        startSnapshotLoad()
        observeConnectivity()
        loadInitialTeamSyncState() // Schedules the sync timer after loading the enrollment.
        scheduleInitialUsageRefresh()
        applyDefaultAutostartIfNeeded()
        configureTimer()
        refreshCodexQuota()
        scheduleDeferredUpdateCheck()
    }

    deinit {
        pathMonitor?.cancel()
        recoveryTask?.cancel()
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        timer?.invalidate()
        foregroundTimer?.invalidate()
        teamSyncTimer?.invalidate()
        initialSnapshotTask?.cancel()
        initialUsageRefreshTask?.cancel()
        teamSyncStateLoadTask?.cancel()
    }

    var today: DailyUsage {
        let key = DateFormatter.tokenStepDay.string(from: Date())
        return snapshot.daily.last(where: { $0.date == key })
            ?? DailyUsage(date: key, tools: [:], totalTokens: 0, cost: 0)
    }

    var todayAgentWork: DailyAgentWork {
        let key = DateFormatter.tokenStepDay.string(from: Date())
        return agentWork(for: key)
    }

    var todayRelativePace: UsageRelativePace? {
        relativePace(for: today)
    }

    var activeStreak: UsageStreak {
        UsageStreakCalculator.current(
            rows: snapshot.daily,
            historyDays: settings.historyDays
        )
    }

    func activeStreakMeasurement(endingOn date: String) -> UsageStreakMeasurement {
        UsageStreakCalculator.measurement(
            endingOn: date,
            rows: snapshot.daily,
            historyDays: settings.historyDays
        )
    }

    func relativePace(for day: DailyUsage) -> UsageRelativePace? {
        UsageRelativePaceCalculator.comparison(for: day, in: snapshot.daily)
    }

    var sevenDayAgentAverage: Int {
        sevenDayAgentAverage(endingAt: DateFormatter.tokenStepDay.string(from: Date()))
    }

    var progress: Double {
        guard settings.dailyGoalTokens > 0 else { return 0 }
        return Double(today.totalTokens) / Double(settings.dailyGoalTokens)
    }

    var todayLap: TokenStepLapProgress {
        TokenStepLapProgress(tokens: today.totalTokens, goal: settings.dailyGoalTokens)
    }

    var monthAverage: Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let endDate = calendar.startOfDay(for: Date())
        let values = (0..<30).map { offset -> Int in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: endDate) else {
                return 0
            }
            let key = DateFormatter.tokenStepDay.string(from: date)
            return snapshot.daily.last(where: { $0.date == key })?.totalTokens ?? 0
        }
        return values.reduce(0, +) / 30
    }

    var goalDays: Int {
        snapshot.daily.filter { $0.totalTokens >= settings.dailyGoalTokens }.count
    }

    var visibleHistoryRows: [DailyUsage] {
        Array(snapshot.daily.reversed())
    }

    var shouldShowTokenIsland: Bool {
        switch settings.tokenIslandPlacement {
        case .notchLeft, .notchRight:
            return TokenIslandDisplayDetector.isAvailable(
                for: settings.tokenIslandPlacement,
                size: TokenIslandWindowPresenter.collapsedSize
            )
        case .automatic, .menuBar:
            return false
        }
    }

    var tokenIslandStatus: String {
        switch settings.tokenIslandPlacement {
        case .menuBar:
            return L("菜单栏模式")
        case .automatic:
            return L("自动：菜单栏")
        case .notchLeft:
            return shouldShowTokenIsland ? L("刘海左侧") : L("菜单栏模式")
        case .notchRight:
            return shouldShowTokenIsland ? L("刘海右侧") : L("菜单栏模式")
        }
    }

    var tokenIslandStatusDetail: String {
        if shouldShowTokenIsland {
            return L("鼠标移入后展开 Island")
        }
        if settings.tokenIslandPlacement == .menuBar {
            return L("仅使用右上角菜单栏入口")
        }
        if settings.tokenIslandPlacement == .automatic {
            return L("自动模式保留紧凑菜单栏入口")
        }
        return TokenIslandDisplayDetector.fallbackReason
    }

    var appearanceID: String {
        "\(settings.theme.id)-\(settings.language.resolved.id)"
    }

    var communityServerOrigin: URL? {
        fixedCommunityServerOrigin
    }

    var isCommunitySyncEnrollmentCompatible: Bool {
        guard let fixedCommunityServerOrigin,
              let state = teamSyncState,
              state.isEnrolled
        else {
            return false
        }
        return TeamSyncCommunityServerConfiguration.persistedOrigin(
            state.serverURL,
            matches: fixedCommunityServerOrigin
        )
    }

    func communityLeaderboardURL(isScreenshotRendering: Bool) -> URL? {
        TeamSyncProtocol.publicLeaderboardURL(
            serverURL: fixedCommunityServerOrigin?.absoluteString ?? "",
            isEnrolled: isCommunitySyncEnrollmentCompatible,
            isScreenshotRendering: isScreenshotRendering
        )
    }

    func checkSourceRelease() async {
        guard !checkingSource, !UpdateService.isConfigured, let origin = fixedCommunityServerOrigin else { return }
        checkingSource = true
        defer { checkingSource = false }
        sourceUpdate = nil
        sourceUpdateStatus = L("检查中…")
        do {
            var request = URLRequest(url: origin.appendingPathComponent("desktop-release.json"))
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let loader = BoundedDataLoader(maximumBytes: 2048,
                configuration: BoundedNetworkPolicy.ephemeralConfiguration(requestTimeout: 8, resourceTimeout: 12))
            let (data, response) = try await loader.load(request)
            guard response.statusCode == 200, response.url == request.url,
                  let release = try? JSONDecoder().decode(SourceRelease.self, from: data),
                  release.isValid else { throw TeamSyncProtocolError.invalidServerURL }
            if release.isNewer(than: UpdateService.currentVersion) {
                sourceUpdate = release
                sourceUpdateStatus = L("发现新版本") + " " + release.version
            } else {
                sourceUpdateStatus = L("已是最新版本")
            }
        } catch {
            sourceUpdateStatus = L("暂时无法检查版本")
        }
    }

    func installSourceRelease(_ confirmed: SourceRelease) {
        guard sourceUpdate == confirmed, confirmed.isValid,
              confirmed.isNewer(than: UpdateService.currentVersion), !UpdateService.isConfigured,
              !isTeamSyncing, !isRefreshing, let origin = fixedCommunityServerOrigin,
              let helper = Bundle.main.url(forResource: "source_upgrade", withExtension: "py")
        else { sourceUpdateStatus = L("暂时无法升级"); return }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        task.arguments = ["-I", "-B", helper.path, "--origin", origin.absoluteString,
                          "--current", UpdateService.currentVersion, "--version", confirmed.version,
                          "--commit", confirmed.commit, "--parent", String(ProcessInfo.processInfo.processIdentifier)]
        task.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        do {
            try task.run()
            NSApp.terminate(nil)
        } catch { sourceUpdateStatus = L("暂时无法升级") }
    }

    func personalOverview() async throws -> PersonalOverview {
        guard let origin = fixedCommunityServerOrigin, isCommunitySyncEnrollmentCompatible,
              let device = teamSyncState?.devicePublicID else { throw TeamSyncProtocolError.notEnrolled }
        let value = try await TeamSyncService.live.fetchPersonalOverview(serverURL: origin.absoluteString)
        guard teamSyncState?.devicePublicID == device else { throw TeamSyncProtocolError.operationCancelled }
        return value
    }

    func pendingCount() async -> Int? {
        guard let state = teamSyncState, state.isEnrolled, let sample = snapshotForSync else { return nil }
        return await Task.detached(priority: .utility) {
            guard let data = try? TeamSyncProtocol.dailyBucketBuild(snapshot: sample) else { return nil as Int? }
            return data.buckets.reduce(into: 0) { count, bucket in
                if let floor = state.uploadNotBeforeDate, bucket.date < floor { return }
                if bucket.model == UsageModelPrivacy.redacted || UsageModelPrivacy.isPath(bucket.model) { return }
                if let hash = try? TeamSyncProtocol.contentHash(for: bucket),
                   state.rejectedUntil[hash] != nil || hash != state.syncedBucketHashes[bucket.naturalKey] { count += 1 }
            }
        }.value
    }

    func openCommunityLeaderboard(isScreenshotRendering: Bool, yearReport: Bool = false) {
        guard !isScreenshotRendering,
              !isOpeningCommunityLeaderboard,
              let normalPublicURL = communityLeaderboardURL(
                  isScreenshotRendering: isScreenshotRendering
              ),
              let fixedCommunityServerOrigin
        else {
            return
        }
        isOpeningCommunityLeaderboard = true
        teamSyncActionError = nil
        Task {
            defer { isOpeningCommunityLeaderboard = false }
            do {
                let grant = try await TeamSyncService.live.issueCommunityShareGrant(
                    serverURL: fixedCommunityServerOrigin.absoluteString
                )
                guard isCommunitySyncEnrollmentCompatible,
                      let shareURL = TeamSyncProtocol.personalCommunityShareURL(
                          serverURL: fixedCommunityServerOrigin.absoluteString,
                          isEnrolled: true,
                          isScreenshotRendering: false,
                          grant: grant.grant, annualMember: yearReport ? grant.publicID : nil
                      )
                else {
                    throw TeamSyncProtocolError.operationCancelled
                }
                // The fragment contains an opaque one-time value. Never log
                // this URL, pass it through UI state, or persist it locally.
                NSWorkspace.shared.open(shareURL)
            } catch let error as TeamSyncProtocolError where error == .httpStatus(404) {
                // During a staged rollout an older server can still serve the
                // anonymous board. It must not be presented as verified share
                // access, but browsing remains useful and safe.
                NSWorkspace.shared.open(normalPublicURL)
                teamSyncActionError = L("当前服务器暂不支持网页个人排名分享，已打开公开榜。")
            } catch {
                NSWorkspace.shared.open(normalPublicURL)
                teamSyncActionError = L("暂时无法验证网页个人排名分享，已打开公开榜。")
            }
        }
    }

    private func loadInitialTeamSyncState() {
        // Connection status must pass the same machine guard as networking.
        teamSyncStateLoadTask?.cancel()
        teamSyncStateLoadTask = Task {
            guard !Task.isCancelled else { return }
            // Constructing the live service checks the signature and Keychain.
            // Keep this work off the main actor, including its first initialization.
            let (loadedState, available) = await Task.detached(priority: .utility) {
                (await TeamSyncService.live.loadState(), TeamSyncCredentialStorageAvailability.isAvailable)
            }.value
            guard !Task.isCancelled else { return }
            teamSyncStateLoadTask = nil
            credentialStorageAvailable = available
            guard !isTeamSyncing, teamSyncState == nil else { return }
            teamSyncState = loadedState
            if settings.teamSyncEnabled && isCommunitySyncEnrollmentCompatible {
                Task { await checkSourceRelease() }
            }
            scheduleOfflineRecovery()
            if teamSyncState?.isEnrolled != true {
                communityRank = nil
                additionalDeviceCode = nil
            }
            configureTeamSyncTimer()
            if pendingInitialRankRefresh || shouldCheckKeychain {
                pendingInitialRankRefresh = false
                refreshCommunityRank(force: shouldCheckKeychain)
            }
        }
    }

    private struct CachedUsage {
        let snapshot: UsageSnapshot
        let pricing: HistoryPricingIndex
        let cursorCount: Int?
        let recalibration: Bool
        let reestimation: Bool

        static func read() -> Self {
            defer { MemoryPressure.relieveAllocatorPressure() }
            let snapshot = (try? DataService.loadSnapshot()) ?? .empty
            let pricing = TokenPricingCatalog.context
            return Self(snapshot: snapshot, pricing: HistoryPricingIndex(days: snapshot.daily, pricing: pricing),
                cursorCount: CursorUsageImportStore.recordCount(),
                recalibration: DataService.hasPendingUsageRecalibrationNotice(for: snapshot),
                reestimation: DataService.hasPendingPricingReestimationNotice(for: snapshot))
        }
    }

    private func applyCachedUsage(_ cached: CachedUsage) {
        historyPricing = cached.pricing
        snapshot = cached.snapshot
        cursorImportedUsageRecordCount = cached.cursorCount
        showsUsageRecalibrationNotice = cached.recalibration
        showsPricingReestimationNotice = cached.reestimation
    }

    private func startSnapshotLoad() {
        initialSnapshotTask = Task { [weak self] in
            let cached = await Task.detached(priority: .userInitiated) { CachedUsage.read() }.value
            guard !Task.isCancelled, let self else { return }
            self.applyCachedUsage(cached)
            self.initialSnapshotTask = nil
            self.isLoadingSnapshot = false
            if self.teamSyncState != nil { self.configureTeamSyncTimer() }
            if self.pendingForegroundRefresh {
                self.pendingForegroundRefresh = false
                self.refreshForForeground()
            }
            self.startPendingSyncIfReady()
        }
    }

    func waitForInitialSnapshot() async {
        await initialSnapshotTask?.value
    }

    var hasUsageSnapshot: Bool {
        !isLoadingSnapshot && (snapshot.generatedAt != nil || !snapshot.daily.isEmpty)
    }

    var usageStatusText: String {
        if isLoadingSnapshot { return L("正在读取用量") }
        if isRefreshing { return L("刷新中") }
        return hasUsageSnapshot ? L("本机用量") : L("暂无用量数据")
    }

    var snapshotForSync: UsageSnapshot? {
        hasUsageSnapshot ? snapshot : nil
    }

    #if TOKENSTEP_TESTING
    // Exercise the real async cache load without starting timers, credentials or networking.
    init(isolatedSnapshotOnly: Void) {
        fixedCommunityServerOrigin = nil
        startSnapshotLoad()
    }
    #endif

    private func loadSettings() {
        let loadedSettings = DataService.loadSettings()
        TokenStepLocalization.apply(loadedSettings.language)
        TokenStepThemeRuntime.apply(loadedSettings.theme)
        settings = loadedSettings
        if !loadedSettings.showCodexQuota {
            codexQuota = .unavailable
            claudeQuota = .unavailable
        }
        autostartEnabled = AutostartService.isEnabled
    }

    func refresh(forceCollection: Bool = true) {
        #if TOKENSTEP_TESTING
        guard !renderingFixture else { return }
        #endif
        guard !isRefreshing else {
            if forceCollection {
                pendingRefreshAfterCurrent = true
                pendingForcedRefresh = true
            }
            return
        }
        let refreshStartedAt = Date()
        if !forceCollection,
           EnergyRefreshPolicy.isFresh(
               lastAttemptAt: lastAutomaticUsageRefreshAttemptAt,
               ttl: EnergyRefreshPolicy.automaticRetryTTL(
                   requestedSeconds: settings.refreshIntervalSeconds
               ),
               now: refreshStartedAt
           ) {
            return
        }
        if !forceCollection {
            lastAutomaticUsageRefreshAttemptAt = refreshStartedAt
        }
        isRefreshing = true
        lastError = nil
        let historyDays = settings.historyDays
        let recalibrating = DataService.requiresImmediateCodexRecalibration(snapshot)
        Task {
            var outcome: CollectionRunOutcome = .unchanged
            var collectionSucceeded = false
            if let fixedCommunityServerOrigin {
                await TokenPriceCatalogRefresh.shared.refresh(origin: fixedCommunityServerOrigin)
            }
            do {
                outcome = try await Task.detached(priority: .utility) {
                    try DataService.runCollectorInHelper(
                        historyDays: historyDays,
                        force: forceCollection
                    )
                }.value
                collectionSucceeded = true
            } catch {
                lastError = error.localizedDescription
            }
            // Publish the refreshed snapshot before sync. Never upload the temporary
            // empty startup value or let the initial load overwrite a newer result.
            await initialSnapshotTask?.value
            if outcome != .unchanged {
                let cached = await Task.detached(priority: .utility) { CachedUsage.read() }.value
                applyCachedUsage(cached)
            }
            if collectionSucceeded, outcome != .updatedWhileSourcesChanged {
                lastUsageObservedAt = Date()
                syncTeamUsage(force: false)
            } else if collectionSucceeded && recalibrating &&
                      snapshot.sources["Codex"]?.accountingRevision == UsageCollector.codexAccountingRevision {
                // Ongoing chats can invalidate the outer skip checkpoint.
                // The saved snapshot still contains independently verified days.
                // Use the normal queue, including opt-out, backoff and date floor.
                syncTeamUsage(force: false)
            } else if pendingSync.deferUntilNextRequest() {
                configureTeamSyncTimer()
                if recoveryDevice != nil { scheduleOfflineRecovery() }
            }
            isRefreshing = false
            if pendingRefreshAfterCurrent {
                let force = pendingForcedRefresh
                pendingRefreshAfterCurrent = false
                pendingForcedRefresh = false
                refresh(forceCollection: force)
            }
            startPendingSyncIfReady()
        }
    }

    func refreshForForeground(now: Date = Date()) {
        #if TOKENSTEP_TESTING
        guard !renderingFixture else { return }
        #endif
        if initialSnapshotTask != nil {
            // Multiple surfaces can appear while the same snapshot is loading.
            pendingForegroundRefresh = true
            return
        }
        let snapshotDate = UsageSnapshotRefreshPolicy.generatedDate(snapshot.generatedAt)
        let freshestObservation = [snapshotDate, lastUsageObservedAt]
            .compactMap { $0 }
            .max()
        if EnergyRefreshPolicy.shouldRefreshForForeground(
            generatedAt: freshestObservation,
            requestedSeconds: settings.refreshIntervalSeconds,
            now: now
        ) {
            refresh(forceCollection: false)
        }
        refreshCodexQuota(now: now)
        refreshCommunityRank(now: now)
    }

    func setForegroundRefreshSurface(_ identifier: String, visible: Bool) {
        if visible {
            foregroundRefreshSurfaces.insert(identifier)
            refreshForForeground()
        } else {
            foregroundRefreshSurfaces.remove(identifier)
        }
        configureForegroundTimer()
    }

    func refreshCodexQuota(force: Bool = false, now: Date = Date()) {
        #if TOKENSTEP_TESTING
        guard !renderingFixture else { return }
        #endif
        guard settings.showCodexQuota else {
            // @Published invalidates every observing view even on an equal assignment.
            if codexQuota != .unavailable { codexQuota = .unavailable }
            if claudeQuota != .unavailable { claudeQuota = .unavailable }
            if isRefreshingCodexQuota { isRefreshingCodexQuota = false }
            return
        }
        guard !isRefreshingCodexQuota else { return }
        if !force,
           EnergyRefreshPolicy.isFresh(
               lastAttemptAt: lastQuotaRefreshAttemptAt,
               ttl: EnergyRefreshPolicy.quotaTTL,
               now: now
           ) {
            return
        }
        lastQuotaRefreshAttemptAt = now
        isRefreshingCodexQuota = true
        Task {
            let quotas = await Task.detached(priority: .utility) {
                let codex = Result { try CodexQuotaService.read() }
                let claude = Result { try ClaudeQuotaService.read() }
                return (try? codex.get(), try? claude.get())
            }.value

            if let quota = quotas.0 {
                codexQuota = quota
            } else if !codexQuota.isAvailable {
                codexQuota = .unavailable
            }

            if let quota = quotas.1 {
                claudeQuota = quota
            } else if !claudeQuota.isAvailable {
                claudeQuota = .unavailable
            }

            isRefreshingCodexQuota = false
        }
    }

    var hasAnyQuota: Bool {
        codexQuota.isAvailable || claudeQuota.isAvailable
    }

    func quota(for tool: String) -> CodexQuotaSnapshot {
        switch tool {
        case "Claude Code":
            return claudeQuota
        default:
            return codexQuota
        }
    }

    func agentWork(for date: String) -> DailyAgentWork {
        snapshot.agentWork(for: date)
            ?? DailyAgentWork(
                date: date,
                totalTokens: 0,
                activeHours: 0,
                modelRequestCount: 0,
                toolCallCount: 0,
                sources: []
            )
    }

    func sevenDayAgentAverage(endingAt dateKey: String) -> Int {
        guard let endDate = DateFormatter.tokenStepDay.date(from: dateKey) else { return 0 }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let total = (0..<7).reduce(0) { partial, offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: endDate) else {
                return partial
            }
            let key = DateFormatter.tokenStepDay.string(from: date)
            return partial + agentWork(for: key).totalTokens
        }
        return total / 7
    }

    func clearError() {
        lastError = nil
    }

    func dismissUsageRecalibrationNotice() {
        DataService.acknowledgeUsageRecalibrationNotice()
        showsUsageRecalibrationNotice = false
    }

    func dismissPricingReestimationNotice() {
        DataService.acknowledgePricingReestimationNotice()
        showsPricingReestimationNotice = false
    }

    func refreshTokenIslandAvailability() {
        tokenIslandAvailable = TokenIslandDisplayDetector.isAvailable(for: settings.tokenIslandPlacement, size: TokenIslandWindowPresenter.collapsedSize)
    }

    func setGoal(_ tokens: Int) {
        settings.dailyGoalTokens = max(1_000_000, tokens)
        saveSettingsAndReload()
    }

    func setRefreshInterval(_ seconds: Int) {
        settings.refreshIntervalSeconds = seconds
        saveSettingsAndReload()
        configureTimer()
        configureForegroundTimer()
    }

    func setTheme(_ theme: TokenStepTheme) {
        TokenStepThemeRuntime.apply(theme)
        settings.theme = theme
        saveSettingsAndReload()
    }

    func setLanguage(_ language: TokenStepLanguage) {
        TokenStepLocalization.apply(language)
        settings.language = language
        saveSettingsAndReload()
        updateInstallStatus = L("准备更新")
    }

    func setTokenIslandEnabled(_ enabled: Bool) {
        // Retained for settings-file compatibility. The beta.8 surface is
        // deliberately native-menu-bar only so it cannot cover other extras.
        setTokenIslandPlacement(.menuBar)
    }

    func setTokenIslandPlacement(_ placement: TokenIslandDisplayPlacement) {
        settings.tokenIslandPlacement = .menuBar
        settings.tokenIslandEnabled = false
        saveSettingsAndReload()
        refreshTokenIslandAvailability()
    }

    func setMenuBarTokenCountVisible(_ visible: Bool) {
        settings.menuBarShowsTokenCount = visible
        saveSettingsAndReload()
    }

    func setCodexQuotaVisible(_ visible: Bool) {
        settings.showCodexQuota = visible
        saveSettingsAndReload()
        if visible {
            refreshCodexQuota(force: true)
        } else {
            codexQuota = .unavailable
            claudeQuota = .unavailable
            isRefreshingCodexQuota = false
        }
    }

    func setExperimentalAgentSourcesVisible(_ visible: Bool) {
        settings.showExperimentalAgentSources = visible
        settings.experimentalAgentSourcesConfigured = true
        saveSettingsAndReload()
        refresh()
    }

    func chooseAndImportCursorUsageCSV() {
        let panel = NSOpenPanel()
        panel.title = L("导入 Cursor Usage CSV")
        panel.prompt = L("导入")
        panel.message = L("只会保存时间、模型、Token 和费用字段，不保存原始 CSV。")
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let summary = try CursorUsageImportStore.importCSV(from: url)
            cursorImportStatus = LFormat(
                "本次新增 %d 条，Cursor 共 %d 条",
                summary.addedRecords,
                summary.totalRecords
            )
            cursorImportedUsageRecordCount = summary.totalRecords
            refresh(forceCollection: true)
        } catch {
            cursorImportStatus = error.localizedDescription
        }
    }

    func removeCursorImportedUsage() {
        let alert = NSAlert()
        alert.messageText = L("删除 Cursor 导入数据？")
        alert.informativeText = L("只删除 TokenFleet 保存的 Cursor usage 字段，不影响 Cursor 本身。")
        alert.addButton(withTitle: L("删除"))
        alert.addButton(withTitle: L("取消"))
        alert.alertStyle = .warning
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        do {
            try CursorUsageImportStore.removeImport()
            cursorImportStatus = L("Cursor 导入数据已删除")
            cursorImportedUsageRecordCount = nil
            refresh(forceCollection: true)
        } catch {
            cursorImportStatus = error.localizedDescription
        }
    }

    func createAdditionalDeviceCode() {
        guard !isCreatingDeviceCode, !isTeamSyncing,
              isCommunitySyncEnrollmentCompatible, let origin = fixedCommunityServerOrigin else { return }
        isCreatingDeviceCode = true
        additionalDeviceCode = nil
        teamSyncActionError = nil
        Task {
            defer { isCreatingDeviceCode = false }
            do {
                additionalDeviceCode = try await TeamSyncService.live.additionalDeviceCode(serverURL: origin.absoluteString)
            } catch {
                teamSyncState = await TeamSyncService.live.loadState()
                teamSyncActionError = error.localizedDescription
            }
        }
    }

    func enrollTeamSync(enrollmentToken: String) {
        guard !isTeamSyncing else { return }
        guard let fixedCommunityServerOrigin else {
            teamSyncActionError = TeamSyncProtocolError.communityServerUnavailable.localizedDescription
            return
        }
        pendingSync = PendingTeamUsageSync()
        isTeamSyncing = true
        teamSyncActionError = nil
        Task {
            do {
                let state = try await TeamSyncService.live.enroll(
                    serverURL: fixedCommunityServerOrigin.absoluteString,
                    enrollmentToken: enrollmentToken
                )
                teamSyncState = state
                settings.teamSyncServerURL = state.serverURL
                settings.teamSyncEnabled = true
                saveSettingsAndReload()
                isTeamSyncing = false
                configureTeamSyncTimer()
                syncTeamUsage(force: true)
            } catch {
                teamSyncState = await TeamSyncService.live.loadState()
                teamSyncActionError = error.localizedDescription
                isTeamSyncing = false
                configureTeamSyncTimer()
                startPendingSyncIfReady()
            }
        }
    }

    func setTeamSyncEnabled(_ enabled: Bool) {
        guard fixedCommunityServerOrigin != nil else {
            teamSyncActionError = TeamSyncProtocolError.communityServerUnavailable.localizedDescription
            return
        }
        guard !enabled || credentialStorageAvailable else {
            teamSyncActionError = TeamSyncProtocolError.secureCredentialStorageUnavailable.localizedDescription
            return
        }
        guard !enabled || isCommunitySyncEnrollmentCompatible else {
            teamSyncActionError = TeamSyncProtocolError.notEnrolled.localizedDescription
            return
        }
        if !enabled { stopPendingSync() }
        settings.teamSyncEnabled = enabled
        saveSettingsAndReload()
        teamSyncActionError = nil
        configureTeamSyncTimer()
        if shouldCheckKeychain {
            // A previous read with sync switched off cannot authorize recovery.
            // Check once even with manual refresh and a fresh cached rank.
            if communityRankTask != nil { pendingKeychainCheck = true }
            else { refreshCommunityRank(force: true) }
        } else if enabled {
            syncTeamUsage(force: true)
        }
    }

    private var shouldCheckKeychain: Bool {
        settings.teamSyncEnabled && teamSyncState?.stoppedOnLocalKeychainRead == true
    }

    private func stopPendingSync() {
        pendingSync = PendingTeamUsageSync()
        pendingKeychainCheck = false
        if shouldCheckKeychain { communityRankTask?.cancel() }
    }

    func syncTeamUsage(force: Bool) {
        #if TOKENSTEP_TESTING
        guard !renderingFixture else { return }
        #endif
        guard settings.teamSyncEnabled, isCommunitySyncEnrollmentCompatible,
              let device = teamSyncState?.devicePublicID else { return }
        pendingSync.enqueue(device: device, force: force)
        startPendingSyncIfReady()
    }

    private func startPendingSyncIfReady() {
        let device = teamSyncState?.devicePublicID
        guard let force = pendingSync.take(device: device, busy: isLoadingSnapshot || isRefreshing || isTeamSyncing),
              let device, let fixedCommunityServerOrigin, settings.teamSyncEnabled,
              isCommunitySyncEnrollmentCompatible, let state = teamSyncState,
              !state.automaticRetryStopped || (force && TeamSyncManualRetryPolicy.allowsForceRetry(
                  automaticRetryStopped: true, terminalReason: state.terminalReason))
        else { return }
        guard let snapshotToSync = snapshotForSync else {
            if force { teamSyncActionError = L("暂无用量数据") }
            configureTeamSyncTimer()
            return
        }
        isTeamSyncing = true
        let restored = recoveryDevice == device
        recoveryDevice = nil
        if force { teamSyncActionError = nil }
        Task {
            defer {
                isTeamSyncing = false
                configureTeamSyncTimer()
                startPendingSyncIfReady()
            }
            let available = await Task.detached(priority: .utility) {
                TeamSyncCredentialStorageAvailability.isAvailable
            }.value
            guard settings.teamSyncEnabled, teamSyncState?.devicePublicID == device,
                  isCommunitySyncEnrollmentCompatible else { return }
            if credentialStorageAvailable != available { credentialStorageAvailable = available }
            guard available else {
                teamSyncActionError = TeamSyncProtocolError.secureCredentialStorageUnavailable.localizedDescription
                return
            }
            do {
                let state = try await TeamSyncService.live.synchronize(
                    snapshot: snapshotToSync,
                    serverURL: fixedCommunityServerOrigin.absoluteString,
                    force: force,
                    networkRestored: restored
                )
                teamSyncState = state
                teamSyncActionError = nil
            } catch {
                teamSyncState = await TeamSyncService.live.loadState()
                teamSyncActionError = error.localizedDescription
            }
            refreshCommunityRank(force: true)
        }
    }

    func clearTeamSync() {
        additionalDeviceCode = nil
        guard !isTeamSyncing else { return }
        // Stop every automatic path before touching the Keychain. If deletion
        // fails, keep the binding visible for an explicit retry but never
        // silently resume uploads.
        stopPendingSync()
        settings.teamSyncEnabled = false
        saveSettingsAndReload()
        teamSyncTimer?.invalidate()
        teamSyncTimer = nil
        isTeamSyncing = true
        teamSyncActionError = nil
        Task {
            do {
                try await TeamSyncService.live.clear()
                settings.teamSyncServerURL = ""
                saveSettingsAndReload()
                teamSyncState = nil
                communityRank = nil
                communityRankError = nil
                communityLeaderboard = nil
                communityLeaderboardError = nil
            } catch {
                teamSyncActionError = error.localizedDescription
            }
            isTeamSyncing = false
            configureTeamSyncTimer()
        }
    }

    func refreshCommunityRank(force: Bool = false, now: Date = Date()) {
        #if TOKENSTEP_TESTING
        guard !renderingFixture else { return }
        #endif
        if teamSyncStateLoadTask != nil, teamSyncState == nil {
            // A window can open before enrollment is known. Do not leave the rank
            // blank until the next foreground timer in that case.
            pendingInitialRankRefresh = true
            return
        }
        refreshCommunityLeaderboard(force: force, now: now)
        guard let fixedCommunityServerOrigin, isCommunitySyncEnrollmentCompatible,
              let device = teamSyncState?.devicePublicID else {
            if communityRank != nil { communityRank = nil }
            if communityRankError != nil { communityRankError = nil }
            if isRefreshingCommunityRank { isRefreshingCommunityRank = false }
            return
        }
        guard communityRankTask == nil else { return }
        if !force,
           EnergyRefreshPolicy.isFresh(
               lastAttemptAt: lastCommunityRankRefreshAttemptAt,
               ttl: EnergyRefreshPolicy.rankTTL,
               now: now
           ) {
            return
        }
        isRefreshingCommunityRank = true
        communityRankTask = Task {
            defer {
                communityRankTask = nil
                isRefreshingCommunityRank = false
                if pendingKeychainCheck {
                    pendingKeychainCheck = false
                    if shouldCheckKeychain { refreshCommunityRank(force: true) }
                }
            }
            // Check only when a rank request is due. Recheck the enrollment after
            // the asynchronous wait, before starting the authenticated operation.
            let available = await Task.detached(priority: .utility) {
                TeamSyncCredentialStorageAvailability.isAvailable
            }.value
            guard !Task.isCancelled, teamSyncState?.devicePublicID == device else { return }
            if credentialStorageAvailable != available { credentialStorageAvailable = available }
            guard available, isCommunitySyncEnrollmentCompatible else {
                if communityRank != nil { communityRank = nil }
                if communityRankError != nil { communityRankError = nil }
                return
            }
            lastCommunityRankRefreshAttemptAt = now
            do {
                let recover = shouldCheckKeychain
                let rank = try await TeamSyncService.live.fetchCommunityRank(
                    serverURL: fixedCommunityServerOrigin.absoluteString,
                    recoverLocalReadFailure: recover,
                    now: now
                )
                guard !Task.isCancelled, isCommunitySyncEnrollmentCompatible,
                      teamSyncState?.devicePublicID == device else { return }
                communityRank = rank
                communityRankError = nil
                if recover, let updated = await TeamSyncService.live.loadState(),
                   updated.devicePublicID == device, !updated.automaticRetryStopped,
                   updated.deviceID == teamSyncState?.deviceID, !Task.isCancelled, shouldCheckKeychain {
                    teamSyncState = updated
                    teamSyncActionError = nil
                    configureTeamSyncTimer()
                }
            } catch let error as TeamSyncProtocolError
                where error == .operationCancelled {
                return
            } catch let error as TeamSyncProtocolError
                where error == .machineChanged {
                teamSyncState = await TeamSyncService.live.loadState()
                communityRank = nil
                additionalDeviceCode = nil
                communityRankError = error.localizedDescription
            } catch {
                guard isCommunitySyncEnrollmentCompatible else { return }
                communityRankError = L("暂时无法读取社群排名")
            }
        }
    }

    func refreshCommunityLeaderboard(force: Bool = false, now: Date = Date()) {
        #if TOKENSTEP_TESTING
        guard !renderingFixture else { return }
        #endif
        guard let fixedCommunityServerOrigin,
              isCommunitySyncEnrollmentCompatible
        else {
            if communityLeaderboard != nil { communityLeaderboard = nil }
            if communityLeaderboardError != nil { communityLeaderboardError = nil }
            if isRefreshingCommunityLeaderboard { isRefreshingCommunityLeaderboard = false }
            return
        }
        guard !isRefreshingCommunityLeaderboard else { return }
        if !force,
           EnergyRefreshPolicy.isFresh(
               lastAttemptAt: lastCommunityLeaderboardRefreshAttemptAt,
               ttl: EnergyRefreshPolicy.rankTTL,
               now: now
           ) {
            return
        }
        lastCommunityLeaderboardRefreshAttemptAt = now
        isRefreshingCommunityLeaderboard = true
        Task {
            defer { isRefreshingCommunityLeaderboard = false }
            do {
                let leaderboard = try await TeamSyncService.live.fetchPublicLeaderboard(
                    serverURL: fixedCommunityServerOrigin.absoluteString
                )
                guard isCommunitySyncEnrollmentCompatible else { return }
                communityLeaderboard = leaderboard
                communityLeaderboardError = nil
            } catch {
                guard isCommunitySyncEnrollmentCompatible else { return }
                communityLeaderboardError = L("暂时无法读取社群榜单")
            }
        }
    }

    #if TOKENSTEP_TESTING
    /// Lets a manually launched native preview use deterministic public rank
    /// responses without touching production or making a network request.
    private func applyEnvironmentCommunityRenderFixtureIfPresent() {
        let environment = ProcessInfo.processInfo.environment
        guard let rankPath = environment["TOKENFLEET_TEST_COMMUNITY_RANK_JSON"],
              let leaderboardPath = environment["TOKENFLEET_TEST_COMMUNITY_LEADERBOARD_JSON"]
        else { return }

        do {
            let decoder = JSONDecoder()
            let rank = try decoder.decode(
                TeamSyncCommunityRank.self,
                from: Data(contentsOf: URL(fileURLWithPath: rankPath))
            )
            let leaderboard = try decoder.decode(
                TeamSyncPublicLeaderboard.self,
                from: Data(contentsOf: URL(fileURLWithPath: leaderboardPath))
            )
            applyCommunityRenderFixture(rank: rank, leaderboard: leaderboard)
        } catch {
            preconditionFailure("Invalid TokenFleet native-preview community fixture: \(error)")
        }
    }

    /// Supplies deterministic, already-validated public community data to UI
    /// render fixtures. This never exists in a production build and avoids
    /// turning a screenshot gate into a live network request.
    func applyCommunityRenderFixture(
        rank: TeamSyncCommunityRank,
        leaderboard: TeamSyncPublicLeaderboard
    ) {
        guard let fixedCommunityServerOrigin else {
            preconditionFailure("Community render fixture requires a fixed server origin")
        }
        precondition(rank.isValid, "Community render fixture rank is invalid")
        precondition(leaderboard.isValid, "Community render fixture leaderboard is invalid")
        teamSyncStateLoadTask?.cancel()
        teamSyncStateLoadTask = nil

        teamSyncState = TeamSyncPersistentState(
            serverURL: fixedCommunityServerOrigin.absoluteString,
            devicePublicID: "20000000-0000-4000-8000-000000000001",
            deviceID: "beta8-render-device",
            enrolledAt: Date(),
            lastSyncAt: Date(),
            lastLedgerVersion: 8
        )
        communityRank = rank
        communityRankError = nil
        isRefreshingCommunityRank = false
        communityLeaderboard = leaderboard
        communityLeaderboardError = nil
        isRefreshingCommunityLeaderboard = false
    }

    /// Supplies deterministic quota data to the screenshot fixture without
    /// invoking either local CLI or a network request.
    func applyQuotaRenderFixture(
        codex: CodexQuotaSnapshot,
        claude: CodexQuotaSnapshot
    ) {
        codexQuota = codex
        claudeQuota = claude
        isRefreshingCodexQuota = false
    }
    #endif

    func setAutoUpdateEnabled(_ enabled: Bool) {
        settings.autoUpdateEnabled = enabled
        saveSettingsAndReload()
        if enabled {
            checkForUpdates(silent: true)
        }
    }

    func setAskBeforeDownloadingUpdates(_ enabled: Bool) {
        settings.askBeforeDownloadingUpdates = enabled
        saveSettingsAndReload()
    }

    func setRequireVerifiedUpdates(_ enabled: Bool) {
        settings.requireVerifiedUpdates = true
        saveSettingsAndReload()
    }

    func setAutostart(_ enabled: Bool) {
        do {
            try AutostartService.setEnabled(enabled)
            try markAutostartDefaultApplied()
            autostartEnabled = AutostartService.isEnabled
        } catch {
            lastError = error.localizedDescription
        }
    }

    func checkForUpdates(silent: Bool = false) {
        guard !isCheckingForUpdates else { return }
        guard settings.autoUpdateEnabled || !silent else { return }
        isCheckingForUpdates = true
        if !silent {
            lastError = nil
        }
        Task {
            do {
                let result = try await UpdateService.checkForUpdates()
                lastUpdateCheckAt = Date()
                switch result {
                case .upToDate:
                    availableUpdate = nil
                case let .available(update):
                    availableUpdate = settings.skippedUpdateVersion == update.version ? nil : update
                }
            } catch {
                if !silent {
                    lastError = error.localizedDescription
                }
            }
            isCheckingForUpdates = false
        }
    }

    func showUpdateDetails() {
        guard let availableUpdate else {
            checkForUpdates(silent: false)
            return
        }
        UpdateWindowPresenter.shared.show(appState: self, update: availableUpdate)
    }

    func installAvailableUpdate() {
        guard let update = availableUpdate, !isDownloadingUpdate else { return }
        isDownloadingUpdate = true
        updateDownloadProgress = 0
        updateInstallStatus = L("正在下载")
        updateDownloadedURL = nil
        lastError = nil
        Task {
            do {
                let url = try await UpdateService.downloadAndInstall(
                    update,
                    requireVerified: settings.requireVerifiedUpdates
                ) { [weak self] progress in
                    self?.updateDownloadProgress = progress
                }
                updateDownloadedURL = url
                updateDownloadProgress = 1
                updateInstallStatus = L("正在安装并重启")
            } catch {
                lastError = error.localizedDescription
                updateInstallStatus = L("更新失败")
                isDownloadingUpdate = false
            }
        }
    }

    func postponeUpdateNotice() {
        availableUpdate = nil
    }

    func skipAvailableUpdate() {
        guard let version = availableUpdate?.version else { return }
        settings.skippedUpdateVersion = version
        availableUpdate = nil
        saveSettingsAndReload()
    }

    private func saveSettingsAndReload() {
        do {
            try DataService.saveSettings(settings)
            let loadedSettings = DataService.loadSettings()
            TokenStepLocalization.apply(loadedSettings.language)
            TokenStepThemeRuntime.apply(loadedSettings.theme)
            settings = loadedSettings
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func configureTimer() {
        timer?.invalidate()
        timer = nil
        guard let interval = EnergyRefreshPolicy.backgroundInterval(
            requestedSeconds: settings.refreshIntervalSeconds,
            powerSource: TokenStepPowerState.source,
            lowPowerMode: TokenStepPowerState.lowPowerModeEnabled
        ) else {
            return
        }
        timer = Timer.scheduledTimer(withTimeInterval: TimeInterval(interval), repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.refresh(forceCollection: false)
                self.refreshCodexQuota()
                self.refreshCommunityRank()
                self.configureTimer()
            }
        }
        timer?.tolerance = min(TimeInterval(interval) * 0.1, 60)
    }

    private func configureForegroundTimer() {
        foregroundTimer?.invalidate()
        foregroundTimer = nil
        guard !foregroundRefreshSurfaces.isEmpty,
              let interval = EnergyRefreshPolicy.foregroundTickInterval(
                  requestedSeconds: settings.refreshIntervalSeconds
              )
        else {
            return
        }
        foregroundTimer = Timer.scheduledTimer(
            withTimeInterval: TimeInterval(interval),
            repeats: false
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.refreshForForeground()
                self.configureForegroundTimer()
            }
        }
        foregroundTimer?.tolerance = min(TimeInterval(interval) * 0.1, 10)
    }

    private func configureTeamSyncTimer(now: Date = Date()) {
        teamSyncTimer?.invalidate()
        teamSyncTimer = nil
        guard settings.teamSyncEnabled,
              fixedCommunityServerOrigin != nil,
              let state = teamSyncState,
              state.isEnrolled,
              isCommunitySyncEnrollmentCompatible,
              !state.automaticRetryStopped
        else {
            return
        }

        let interval: TimeInterval
        if let nextAttemptAt = state.nextAttemptAt, nextAttemptAt > now {
            interval = max(1, nextAttemptAt.timeIntervalSince(now))
        } else if !hasUsageSnapshot || !credentialStorageAvailable {
            interval = 60
        } else if let checkedAt = state.lastAttemptAt ?? state.lastSyncAt {
            interval = max(10, (15 * 60) - now.timeIntervalSince(checkedAt))
        } else {
            interval = 10
        }
        teamSyncTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.syncTeamUsage(force: false)
            }
        }
        teamSyncTimer?.tolerance = min(interval * 0.1, 30)
    }

    private func refreshIfSnapshotIsStale() {
        guard let reason = UsageSnapshotRefreshPolicy.reason(
            snapshot: snapshot,
            refreshIntervalSeconds: settings.refreshIntervalSeconds,
            now: Date()
        ) else {
            return
        }

        if reason == .accountingRevision {
            let storedRevision = snapshot.sources["Codex"]?.accountingRevision
                .map(String.init) ?? "legacy"
            LifecycleLogger.log(
                "Codex accounting revision \(storedRevision) is older than "
                    + "\(UsageCollector.codexAccountingRevision); starting immediate recalibration."
            )
        }
        refresh(forceCollection: reason != .stale)
    }

    private func scheduleInitialUsageRefresh() {
        let delay = InitialUsageRefreshPolicy.delaySeconds(for: .automaticStartup)
        initialUsageRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.waitForInitialSnapshot()
            guard !Task.isCancelled else { return }
            self?.refreshIfSnapshotIsStale()
        }
    }

    private func scheduleDeferredUpdateCheck() {
        guard settings.autoUpdateEnabled else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            checkForUpdatesIfNeeded()
        }
    }

    private func checkForUpdatesIfNeeded() {
        guard settings.autoUpdateEnabled else { return }
        checkForUpdates(silent: true)
    }

    private func applyDefaultAutostartIfNeeded() {
        repairAutostartIfNeeded()
        guard !FileManager.default.fileExists(atPath: AppPaths.autostartDefaultMarker.path) else { return }
        guard AutostartService.canEnableForCurrentBundle else {
            autostartEnabled = AutostartService.isEnabled
            return
        }
        do {
            if !AutostartService.isEnabled {
                try AutostartService.setEnabled(true)
            }
            try markAutostartDefaultApplied()
            autostartEnabled = AutostartService.isEnabled
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func repairAutostartIfNeeded() {
        guard AutostartService.needsRepairForCurrentBundle else {
            autostartEnabled = AutostartService.isEnabled
            return
        }
        do {
            if try AutostartService.repairForCurrentBundleIfNeeded() {
                try markAutostartDefaultApplied()
            }
            autostartEnabled = AutostartService.isEnabled
        } catch {
            LifecycleLogger.log("Failed to repair login item target: \(error.localizedDescription)")
            lastError = error.localizedDescription
            autostartEnabled = AutostartService.isEnabled
        }
    }

    private func markAutostartDefaultApplied() throws {
        try FileManager.default.createDirectory(
            at: AppPaths.autostartDefaultMarker.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("applied\n".utf8).write(to: AppPaths.autostartDefaultMarker, options: .atomic)
    }
}

enum UsageSnapshotRefreshReason: Equatable {
    case accountingRevision
    case missingModelBreakdown
    case missingSnapshotTimestamp
    case stale
}

enum InitialUsageRefreshTrigger {
    case automaticStartup
    case manual
}

enum InitialUsageRefreshPolicy {
    static let automaticStartupDelaySeconds: TimeInterval = 105

    static func delaySeconds(for trigger: InitialUsageRefreshTrigger) -> TimeInterval {
        switch trigger {
        case .automaticStartup:
            automaticStartupDelaySeconds
        case .manual:
            0
        }
    }
}

enum UsageSnapshotRefreshPolicy {
    static func reason(
        snapshot: UsageSnapshot,
        refreshIntervalSeconds: Int,
        now: Date
    ) -> UsageSnapshotRefreshReason? {
        if DataService.requiresImmediateCodexRecalibration(snapshot) {
            return .accountingRevision
        }
        if snapshot.daily.contains(where: { $0.totalTokens > 0 && $0.models.isEmpty }) {
            return .missingModelBreakdown
        }
        guard refreshIntervalSeconds > 0 else {
            return snapshot.generatedAt == nil ? .missingSnapshotTimestamp : nil
        }
        guard let generatedDate = generatedDate(snapshot.generatedAt)
        else {
            return .missingSnapshotTimestamp
        }
        if now.timeIntervalSince(generatedDate) >= TimeInterval(refreshIntervalSeconds) {
            return .stale
        }
        return nil
    }

    static func generatedDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        if let date = generatedAtISOWithFractional.date(from: value) {
            return date
        }
        return generatedAtISO.date(from: value)
    }

    private static let generatedAtISOWithFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let generatedAtISO: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}
