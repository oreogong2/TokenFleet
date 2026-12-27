import Foundation
import SwiftUI

struct CommunityView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.isScreenshotRendering) private var isScreenshotRendering

    @State private var showDiagnostics = false

    var body: some View {
        VStack(spacing: 10) {
            hero
            leaderboardCard
        }
        .sheet(isPresented: $showDiagnostics) {
            PersonalUsageSheet().environmentObject(appState)
        }
        .onAppear {
            if !isScreenshotRendering {
                appState.refreshCommunityRank()
            }
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("COMMUNITY · TODAY")
                .font(.system(size: 8, weight: .heavy, design: .monospaced))
                .tracking(1.1)
                .foregroundStyle(Color.tokenGreen.opacity(0.78))
            Text(rankHeadline)
                .font(.system(size: 22, weight: .heavy, design: .rounded))
                .foregroundStyle(Color.white)
                .monospacedDigit()
            Text(rankDetail)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.62))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.tokenInk, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
    }

    private var leaderboardCard: some View {
        VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("今日 Top 10"))
                            .font(.system(size: 11, weight: .heavy))
                            .foregroundStyle(Color.tokenInk)
                        Text(L("主力工具优先于主力模型；费用是公开 API 标准价等价估算"))
                            .font(.system(size: 7, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(leaderboardStatus).foregroundStyle(Color.tokenGreenDark)
                        if appState.settings.teamSyncEnabled && appState.teamSyncState?.automaticRetryStopped == true {
                            Text(L("本机上传已暂停，请检查社群同步设置")).foregroundStyle(.orange)
                        }
                    }
                    .font(.system(size: 8, weight: .heavy))
                }

                CommunityLeaderboardHeader()

                if leaderboardEntries.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(leaderboardEmptyTitle)
                            .font(.headline.weight(.heavy))
                            .foregroundStyle(Color.tokenInk)
                        Text(leaderboardEmptyDetail)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 132, alignment: .leading)
                    .padding(.horizontal, 16)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(leaderboardEntries) { entry in
                            CommunityLeaderboardRow(
                                entry: entry,
                                isCurrentUser: entry.publicID == appState.communityRank?.publicID
                            )
                        }
                    }
                }
                leaderboardFooter
        }
        .padding(14)
        .background(Color.tokenSurface, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(Color.black.opacity(0.08)))
    }

    private var leaderboardFooter: some View {
        HStack(spacing: 12) {
            Text(L("只公开昵称、排名、工具/模型和聚合用量；不上传提示词、回复、代码或路径。"))
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            if isScreenshotRendering {
                Text(L("分享排名"))
                    .font(.system(size: 9, weight: .heavy))
                    .foregroundStyle(Color.tokenGreenDark)
                    .padding(.horizontal, 11)
                    .frame(height: 30)
                    .background(Color.tokenSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Color.tokenGreen.opacity(0.3)))
            } else {
                Menu {
                    Button(L("复制排名海报"), action: copyRankingPoster)
                    Button(L("保存排名海报 PNG"), action: saveRankingPoster)
                } label: {
                    Text(L("分享排名"))
                        .font(.system(size: 9, weight: .heavy))
                        .frame(width: 80, height: 30)
                }
                .menuStyle(.borderlessButton)
                .buttonStyle(.bordered)
                .tint(Color.tokenGreenDark)
                .disabled(!canShareRanking)
            }

            if isScreenshotRendering {
                Text(L("查看排行榜详情 ↗"))
                    .font(.system(size: 9, weight: .heavy))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .frame(height: 30)
                    .background(Color.tokenGreen, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            } else {
                Button(appState.sourceUpdate == nil ? L("健康与设备") : L("健康与设备") + " •") { showDiagnostics = true }
                    .font(.system(size: 10, weight: .bold)).buttonStyle(.bordered)
                Button(L("年度报告")) {
                    appState.openCommunityLeaderboard(isScreenshotRendering: isScreenshotRendering, yearReport: true)
                }
                .font(.system(size: 10, weight: .bold))
                .buttonStyle(.bordered)
                .disabled(appState.communityLeaderboardURL(isScreenshotRendering: isScreenshotRendering) == nil
                          || appState.isOpeningCommunityLeaderboard)
                Button {
                    appState.openCommunityLeaderboard(isScreenshotRendering: isScreenshotRendering)
                } label: {
                    Text(L("查看排行榜详情 ↗"))
                        .font(.system(size: 9, weight: .heavy))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .frame(height: 30)
                        .background(Color.tokenGreen, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(
                    appState.communityLeaderboardURL(isScreenshotRendering: isScreenshotRendering) == nil
                        || appState.isOpeningCommunityLeaderboard
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.tokenTrack.opacity(0.4), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private var leaderboardEntries: [TeamSyncPublicLeaderboardEntry] {
        appState.communityLeaderboard?.entries ?? []
    }

    private var connectionLabel: String {
        appState.isCommunitySyncEnrollmentCompatible ? L("已连接社群榜") : L("尚未连接社群榜")
    }

    private var connectionSymbol: String {
        appState.isCommunitySyncEnrollmentCompatible ? "checkmark.circle.fill" : "circle.dashed"
    }

    private var connectionTint: Color {
        appState.isCommunitySyncEnrollmentCompatible ? .tokenGreenDark : .secondary
    }

    private var rankNumber: String {
        guard appState.isCommunitySyncEnrollmentCompatible else { return "--" }
        guard appState.communityRank?.publicProfileEnabled == true else { return "--" }
        guard let rank = appState.communityRank?.rank else { return "--" }
        return "#\(rank)"
    }

    private var rankTotal: String {
        guard let total = appState.communityRank?.totalEntries else {
            return appState.isRefreshingCommunityRank ? L("排名读取中") : L("今日排名")
        }
        return LFormat("全榜 %d 人", total)
    }

    private var rankHeadline: String {
        if appState.communityRankError != nil,
           appState.communityLeaderboard != nil,
           appState.communityLeaderboardError == nil {
            return L("已进入社群 · 个人排名暂不可用")
        }
        guard let rank = appState.communityRank?.rank,
              let total = appState.communityRank?.totalEntries,
              appState.communityRank?.publicProfileEnabled == true
        else { return L("今天暂无公开排名") }
        return LFormat("今天第 %d / %d 名", rank, total)
    }

    private var rankDetail: String {
        if appState.communityRankError != nil,
           appState.communityLeaderboard != nil,
           appState.communityLeaderboardError == nil {
            return L("公开榜可正常查看；个人排名暂时无法读取，请稍后重试")
        }
        let exceeded = appState.communityRank?.exceededPercentage.map { LFormat("超过 %d%% 参榜用户", $0) }
        let tool = currentUserEntry?.primaryTool ?? appState.communityRank?.primaryTool
        var parts = [String]()
        let streak = appState.activeStreak
        if let exceeded { parts.append(exceeded) }
        if let tool { parts.append(LFormat("主力工具 %@", tool)) }
        parts.append(localizedStreakDescription(days: streak.days, isLowerBound: streak.isLowerBound))
        return parts.joined(separator: " · ")
    }

    private var currentUserEntry: TeamSyncPublicLeaderboardEntry? {
        guard let publicID = appState.communityRank?.publicID else { return nil }
        return leaderboardEntries.first(where: { $0.publicID == publicID })
    }

    private var leaderboardStatus: String {
        if appState.isRefreshingCommunityLeaderboard { return L("榜单读取中") }
        if let board = appState.communityLeaderboard {
            return LFormat("全榜 %d 人 · 显示前 %d", board.totalEntries, board.entries.count)
        }
        return appState.communityLeaderboardError ?? L("等待读取")
    }

    private var leaderboardEmptyTitle: String {
        if !appState.isCommunitySyncEnrollmentCompatible { return L("连接社群后查看 App 内榜单") }
        if appState.isRefreshingCommunityLeaderboard { return L("正在读取今日榜单") }
        return L("今日还没有公开排名")
    }

    private var leaderboardEmptyDetail: String {
        if !appState.isCommunitySyncEnrollmentCompatible {
            return L("连接后只读取公开聚合榜单，不会把设备凭据带进公开请求。")
        }
        return appState.communityLeaderboardError ?? L("成员同步今天的可验证用量后会显示在这里。")
    }

    private var canShareRanking: Bool {
        appState.communityRank?.rank != nil && appState.communityLeaderboard != nil
    }

    @ViewBuilder
    private var rankingPoster: some View {
        if let rank = appState.communityRank,
           let leaderboard = appState.communityLeaderboard {
            CommunityRankingShareView(
                rank: rank,
                leaderboard: leaderboard,
                appearanceID: appState.appearanceID,
                leaderboardURL: appState.communityServerOrigin.flatMap {
                    try? TeamSyncProtocol.endpointURL(
                        serverURL: $0,
                        path: TeamSyncProtocolConfiguration.publicLeaderboardPath
                    )
                }
            )
            .environment(\.isScreenshotRendering, true)
        }
    }

    private func copyRankingPoster() {
        guard canShareRanking else { return }
        do {
            try ScreenshotExporter.copy(rankingPoster)
        } catch {
            appState.lastError = error.localizedDescription
        }
    }

    private func saveRankingPoster() {
        guard canShareRanking else { return }
        do {
            try ScreenshotExporter.save(
                rankingPoster,
                suggestedFileName: ScreenshotExporter.suggestedFileName(prefix: "community-ranking")
            )
        } catch {
            appState.lastError = error.localizedDescription
        }
    }
}

private struct CommunityLeaderboardHeader: View {
    var body: some View {
        HStack(spacing: 12) {
            Text(L("名次")).frame(width: 42, alignment: .leading)
            Text(L("昵称")).frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)
            Text(L("主力工具")).frame(width: 118, alignment: .leading)
            Text(L("主力模型")).frame(width: 138, alignment: .leading)
            Text(L("总 Token")).frame(width: 104, alignment: .trailing)
            Text(L("估算费用")).frame(width: 104, alignment: .trailing)
        }
        .font(.system(size: 7, weight: .heavy))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.tokenTrack.opacity(0.58), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

private struct CommunityLeaderboardRow: View {
    var entry: TeamSyncPublicLeaderboardEntry
    var isCurrentUser: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text(entry.rank.map { "\($0)" } ?? "--")
                .font(.system(size: 11, weight: .black))
                .foregroundStyle(entry.rank.map(rankColor) ?? .secondary)
                .frame(width: 42, alignment: .leading)
            HStack(spacing: 7) {
                Text(entry.nickname).font(.system(size: 9, weight: .heavy)).lineLimit(1)
                if isCurrentUser {
                    Text(L("我"))
                        .font(.system(size: 6, weight: .black))
                        .foregroundStyle(Color.tokenSurface)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.tokenGreenDark, in: Capsule())
                }
            }
            .frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)
            CommunityDimensionValue(name: entry.primaryTool, tokenValue: entry.primaryToolTokens, count: entry.toolCount)
                .frame(width: 118, alignment: .leading)
            CommunityDimensionValue(name: entry.primaryModel, tokenValue: entry.primaryModelTokens, count: entry.modelCount)
                .frame(width: 138, alignment: .leading)
            Text(TokenStepFormat.tokens(entry.tokenValue, compact: true))
                .font(.system(size: 9, weight: .heavy))
                .monospacedDigit()
                .frame(width: 104, alignment: .trailing)
            Text(costText)
                .lineLimit(2)
                .help(costText)
                .multilineTextAlignment(.trailing)
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 104, alignment: .trailing)
        }
        .foregroundStyle(Color.tokenInk)
        .padding(.horizontal, 14)
        // Keep all ten rows plus the real share/open actions in the standard
        // 760 pt main-window viewport. A taller row silently pushed the
        // footer below the capture and made the actions look removed.
        .frame(height: 34)
        .background(isCurrentUser ? Color.tokenMint.opacity(0.24) : Color.clear)
        .background(alignment: .bottom) {
            Rectangle().fill(Color.black.opacity(0.05)).frame(height: 1)
        }
    }

    private var costText: String {
        if entry.totals.mixedCurrency { return L("多币种，未合计") }
        guard let cost = entry.totals.publiclyPricedCost else { return L("未计价") }
        let amount = TokenStepFormat.money(cost)
        let label = entry.totals.unpriced ? L("已计价部分") + " " + amount : amount
        guard let coverage = entry.totals.pricingCoverage else { return label }
        // Never round a partial estimate up to 100%, even for very large totals.
        let percent = min(entry.totals.unpriced ? 99.9 : 100, floor(coverage * 1000) / 10)
        return label + "\n" + LFormat("价格覆盖率 %.1f%%", percent)
    }

    private func rankColor(_ rank: Int) -> Color {
        switch rank {
        case 1: return .orange
        case 2: return .gray
        case 3: return .brown
        default: return .tokenInk
        }
    }
}

private struct CommunityDimensionValue: View {
    var name: String?
    var tokenValue: String?
    var count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name ?? "--").font(.system(size: 8, weight: .bold)).lineLimit(1)
            Text(dimensionDetail)
                .font(.system(size: 6, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var dimensionDetail: String {
        if let tokenValue, let tokens = Int(tokenValue) {
            return count > 1
                ? "\(TokenStepFormat.tokens(tokens, compact: true)) · \(LFormat("共 %d 项", count))"
                : TokenStepFormat.tokens(tokens, compact: true)
        }
        return count > 0 ? LFormat("共 %d 项", count) : L("暂无")
    }
}

private struct CommunityBoundaryItem: View {
    var symbol: String
    var text: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.headline.weight(.bold))
                .foregroundStyle(Color.tokenGreenDark)
            Text(text)
                .font(.callout.weight(.semibold))
                .foregroundStyle(Color.tokenInk.opacity(0.72))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

private struct PersonalUsageSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var overview: PersonalOverview?
    @State private var pending: Int?
    @State private var loading = false
    @State private var problem = ""
    @State private var tab = 0
    @State private var revision = 0
    @State private var approvedVersion: SourceRelease?

    private func tokens(_ value: String?) -> String {
        guard let value else { return "—" }
        return Int(value).map { TokenStepFormat.tokens($0, compact: true) } ?? value
    }

    private func line(_ label: String, _ detail: String, warning: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(detail).fontWeight(.semibold).multilineTextAlignment(.trailing)
                .foregroundStyle(warning ? Color.orange : Color.primary)
        }.padding(.vertical, 3)
    }

    private func uploadTime(_ stamp: String?) -> String {
        guard let stamp, let date = ISO8601DateFormatter().date(from: stamp) else { return L("尚未同步") }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private var health: some View {
        VStack(alignment: .leading, spacing: 8) {
            let state = appState.teamSyncState
            if !UpdateService.isConfigured {
                HStack {
                    Text(UpdateService.currentVersion)
                    Text(appState.sourceUpdateStatus).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("检查更新")) { Task { await appState.checkSourceRelease() } }
                    if let release = appState.sourceUpdate {
                        Button(L("升级")) { approvedVersion = release }
                            .disabled(appState.isRefreshing || appState.isTeamSyncing)
                    }
                }
                Divider()
            }
            line(L("上次刷新"), TokenStepFormat.generatedTime(appState.snapshot.generatedAt))
            line(L("上次检查"), state?.lastAttemptAt?.formatted(date: .abbreviated, time: .shortened) ?? "—")
            line(L("上次上传"), state?.lastSyncAt?.formatted(date: .abbreviated, time: .shortened) ?? L("尚未同步"))
            line(L("待上传日汇总"), pending.map(String.init) ?? "—", warning: (pending ?? 0) > 0)
            if let state, state.lastOmittedIncompleteBucketCount > 0 {
                line(L("上轮未上传"), String(state.lastOmittedIncompleteBucketCount), warning: true)
            }
            if let error = appState.teamSyncActionError ?? state?.lastError {
                Text(error).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let retry = state?.nextAttemptAt {
                line(L("下次重试"), retry.formatted(date: .abbreviated, time: .shortened))
            }
            Divider()
            if let hints = appState.snapshot.sources["Codex"]?.modelHints, !hints.isEmpty {
                line(L("未确认型号 · 仅本机提示"), hints.joined(separator: "、"))
            }
            ForEach(appState.snapshot.sources.keys.sorted(), id: \.self) { name in
                if let source = appState.snapshot.sources[name] {
                    let status = source.status ?? "unknown"
                    if !["missing", "missing_db", "missing_import", "disabled"].contains(status) ||
                        ["Codex", "Claude Code", "CC Switch Proxy"].contains(name) {
                        line(name, sourceText(status, source.records ?? 0),
                             warning: !["ok", "covered_by_proxy", "missing", "missing_db", "disabled"].contains(status))
                    }
                }
            }
        }
    }

    private func sourceText(_ status: String, _ count: Int) -> String {
        switch status {
        case "ok": return L("已计入") + " · \(count)"
        case "covered_by_proxy": return L("已由 CC Switch 计入")
        case "missing", "missing_db", "missing_import": return L("未发现数据源")
        case "disabled": return L("默认关闭")
        case "schema_missing_data_source": return L("缺来源标记，请升级")
        case "missing_valid_rows", "discovered_no_usage": return L("暂无有效记录")
        case "schema_mismatch", "schema_unreadable", "missing_table": return L("结构待适配")
        default: return L("未计入，请检查") + " · " + status
        }
    }

    private func devices(_ value: PersonalOverview) -> some View {
        ForEach(value.devices, id: \.label) { device in
            VStack(alignment: .leading, spacing: 5) {
                Text(device.label + (device.current ? " · " + L("本机") : ""))
                    .font(.headline).foregroundStyle(Color.tokenGreenDark)
                line(L("上次上传"), device.active ? uploadTime(device.lastUpload) : L("已停用"))
                line(L("今日"), tokens(device.today))
                line(L("近 30 天"), tokens(device.last30))
                line(L("今年累计"), tokens(device.year))
                Divider()
            }
        }
    }

    private func trends(_ value: PersonalOverview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            line(L("本周 / 上周同期"), tokens(value.week) + " / " + tokens(value.priorWeek))
            if let now = Double(value.week), let last = Double(value.priorWeek), last > 0 {
                line(L("较上周同期"), String(format: "%+.1f%%", (now / last - 1) * 100))
            }
            line(L("本周用量增加最多"), value.fastestModel.map { $0 + "  +" + tokens(value.gain) } ?? "—")
            line(L("近 30 天日均"), tokens(value.dailyAverage))
            line(L("近 30 天活跃天数"), String(value.activeDays))
            line(L("近 30 天缓存占比"), value.cacheTenths.map { String(format: "%.1f%%", Double($0)/10) } ?? "—")
            Divider()
            line(L("今年累计 / 去年全年"), tokens(value.year) + " / " + tokens(value.priorYear))
            ForEach(value.months, id: \.month) { row in
                line(String(row.month) + L("月"), tokens(row.current) + " / " + tokens(row.previous))
            }
        }
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text(L("个人用量")).font(.title2.bold())
                Spacer()
                Button(L("关闭")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker("", selection: $tab) {
                Text(L("健康检查")).tag(0)
                Text(L("我的设备")).tag(1)
                Text(L("个人趋势")).tag(2)
            }.labelsHidden().pickerStyle(.segmented)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if tab == 0 { health }
                    else if let overview {
                        Text(L("仅本人可见 · 已同步记录") + "  " + (overview.firstDay ?? "—") + " – " + overview.through)
                            .foregroundStyle(.secondary)
                        if tab == 1 { devices(overview) } else { trends(overview) }
                    } else if loading { ProgressView() }
                    else { Text(problem).foregroundStyle(.secondary) }
                }.padding(.trailing, 8).frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Button(L("重新检查")) { appState.refresh(); revision += 1 }
                Spacer()
                if appState.isRefreshing || appState.isTeamSyncing || loading { ProgressView().controlSize(.small) }
                Button(L("立即同步")) { appState.syncTeamUsage(force: true) }
                    .disabled(!appState.settings.teamSyncEnabled || !appState.isCommunitySyncEnrollmentCompatible ||
                              appState.isTeamSyncing || appState.isRefreshing)
            }
        }
        .padding(24).frame(width: 520, height: 490).monospacedDigit()
        .alert(item: $approvedVersion) { version in
            Alert(title: Text(L("升级") + " " + version.version),
                  message: Text(L("请核对官方发布的完整提交号。确认后将退出并重新编译，保留连接和数据。") + "\n" + version.commit),
                  primaryButton: .default(Text(L("升级"))) { appState.installSourceRelease(version) },
                  secondaryButton: .cancel(Text(L("取消"))))
        }
        .onChange(of: appState.teamSyncState?.devicePublicID) { _, _ in dismiss() }
        .onChange(of: appState.isTeamSyncing) { _, busy in if !busy { revision += 1 } }
        .onChange(of: appState.isRefreshing) { _, busy in if !busy { revision += 1 } }
        .onChange(of: tab) { _, v in if v != 0 && overview == nil { revision += 1 } }
        .task(id: revision) {
            guard !appState.isRefreshing, !appState.isTeamSyncing else { return }
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            let count = await appState.pendingCount()
            guard !Task.isCancelled else { return }
            pending = count
            guard tab != 0 else { overview = nil; return }
            do {
                let result = try await appState.personalOverview()
                if !Task.isCancelled { overview = result }
            } catch {
                if !Task.isCancelled {
                    overview = nil
                    problem = L("请确认已连接，且服务端已升级后再试。")
                }
            }
        }
    }
}
