import AppKit
import SwiftUI

struct PopoverPanelView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.isScreenshotRendering) private var isScreenshotRendering

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let error = appState.lastError {
                ErrorBanner(message: error) {
                    appState.clearError()
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
            }
            if appState.showsUsageRecalibrationNotice {
                UsageRecalibrationNotice {
                    appState.dismissUsageRecalibrationNotice()
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
            } else if appState.showsPricingReestimationNotice {
                PricingReestimationNotice {
                    appState.dismissPricingReestimationNotice()
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
            }
            if appState.teamSyncState?.automaticRetryStopped == true {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.icloud.fill")
                    Text(appState.teamSyncState?.terminalReason == .credentials
                         ? L("社群同步需要重新连接，请打开设置") : L("社群同步已停止，请打开设置检查"))
                }
                .font(.caption.weight(.bold)).foregroundStyle(.orange)
                .padding(.horizontal, 18).padding(.vertical, 8)
            }
            if appState.settings.teamSyncEnabled, let state = appState.teamSyncState,
               state.failureCount > 0, !state.automaticRetryStopped, let retry = state.nextAttemptAt {
                HStack {
                    Text(L("社群同步待重试")) + Text(" · ") + Text(retry, style: .time)
                    Spacer()
                    Button(L("立即同步")) { appState.syncTeamUsage(force: true) }
                        .disabled(appState.isTeamSyncing)
                }
                .font(.caption).foregroundStyle(.orange).padding(.horizontal, 18)
            }
            if appState.hasUsageSnapshot {
                PopoverTodayRingCard()
            } else if appState.isLoadingSnapshot || appState.isRefreshing {
                ProgressView().frame(minHeight: 100)
            } else {
                Text(appState.usageStatusText).foregroundStyle(.secondary).frame(minHeight: 100)
            }
            if appState.settings.showCodexQuota {
                PopoverQuotaCard()
            }
            if let update = appState.availableUpdate {
                UpdateNoticeCard(update: update)
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
            }
            PopoverFooterView()
        }
        .frame(width: 625)
        .clipShape(RoundedRectangle(cornerRadius: 25, style: .continuous))
        .background {
            RoundedRectangle(cornerRadius: 25, style: .continuous)
                .fill(Color.tokenSurface)
                .shadow(color: Color.black.opacity(0.24), radius: 34, x: 0, y: 20)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 25, style: .continuous)
                .stroke(Color.black.opacity(0.12))
        )
        .id(appState.appearanceID)
        .onAppear {
            if !isScreenshotRendering {
                appState.refreshForForeground()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 9) {
            TokenFleetSignalMark(size: 33)
            VStack(alignment: .leading, spacing: 1) {
                Text("TokenFleet")
                    .font(.system(size: 15, weight: .heavy, design: .rounded))
                    .foregroundStyle(Color.tokenInk)
                Text("\(L("每天一个亿")) · \(formattedPopoverDate)")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 6) {
                Circle()
                    .fill(appState.isRefreshing || !appState.hasUsageSnapshot ? Color.secondary.opacity(0.68) : Color.tokenGreen)
                    .frame(width: 7, height: 7)
                Text(appState.usageStatusText)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.tokenInk.opacity(0.72))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.tokenSurface, in: Capsule())
            .overlay(Capsule().stroke(Color.black.opacity(0.055)))

            if !isScreenshotRendering {
                PopoverCaptureMenuButton(
                    shareTodayAction: { copyShareCard(.today) },
                    shareYesterdayAction: { copyShareCard(.yesterday) },
                    shareYesterdayRhythmAction: copyYesterdayRhythmCard,
                    downloadTodayAction: { downloadShareCard(.today) },
                    downloadYesterdayRhythmAction: downloadYesterdayRhythmCard,
                    copyPopoverAction: copyPopoverScreenshot,
                    savePopoverAction: savePopoverScreenshot
                )
                .disabled(!appState.hasUsageSnapshot)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(Color.tokenSurface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.black.opacity(0.08)).frame(height: 1)
        }
    }

    private var formattedPopoverDate: String {
        guard let date = DateFormatter.tokenStepDay.date(from: appState.today.date) else {
            return appState.today.date
        }
        let formatter = DateFormatter()
        formatter.locale = TokenStepLocalization.locale
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter.string(from: date)
    }

    private func copyShareCard(_ mode: ShareCardMode) {
        guard let day = shareDay(for: mode) else {
            appState.lastError = mode == .yesterday ? L("还没有昨日数据") : L("等待下一次同步")
            return
        }

        do {
            try ScreenshotExporter.copy(
                ShareDailyCardView(
                    mode: mode,
                    day: day,
                    previousDay: previousDay(before: day),
                    dailyGoalTokens: appState.settings.dailyGoalTokens,
                    historyRows: appState.snapshot.daily,
                    historyDays: appState.settings.historyDays,
                    appearanceID: appState.appearanceID
                )
                .environment(\.isScreenshotRendering, true)
            )
        } catch {
            appState.lastError = error.localizedDescription
        }
    }

    private func downloadShareCard(_ mode: ShareCardMode) {
        guard let day = shareDay(for: mode) else {
            appState.lastError = mode == .yesterday ? L("还没有昨日数据") : L("等待下一次同步")
            return
        }

        do {
            try ScreenshotExporter.saveJPGToDownloads(
                ShareDailyCardView(
                    mode: mode,
                    day: day,
                    previousDay: previousDay(before: day),
                    dailyGoalTokens: appState.settings.dailyGoalTokens,
                    historyRows: appState.snapshot.daily,
                    historyDays: appState.settings.historyDays,
                    appearanceID: appState.appearanceID
                )
                .environment(\.isScreenshotRendering, true)
            )
        } catch {
            appState.lastError = error.localizedDescription
        }
    }

    private func copyYesterdayRhythmCard() {
        guard let payload = yesterdayRhythmPayload() else { return }

        do {
            try ScreenshotExporter.copy(
                ShareRhythmCardView(
                    day: payload.day,
                    rhythm: payload.rhythm,
                    previousDay: payload.previousDay
                )
                .environmentObject(appState)
                .environment(\.isScreenshotRendering, true)
            )
        } catch {
            appState.lastError = error.localizedDescription
        }
    }

    private func downloadYesterdayRhythmCard() {
        guard let payload = yesterdayRhythmPayload() else { return }

        do {
            try ScreenshotExporter.saveJPGToDownloads(
                ShareRhythmCardView(
                    day: payload.day,
                    rhythm: payload.rhythm,
                    previousDay: payload.previousDay
                )
                .environmentObject(appState)
                .environment(\.isScreenshotRendering, true)
            )
        } catch {
            appState.lastError = error.localizedDescription
        }
    }

    private var popoverScreenshot: some View {
        PopoverPanelView()
            .environmentObject(appState)
            .environment(\.isScreenshotRendering, true)
    }

    private func copyPopoverScreenshot() {
        do {
            try ScreenshotExporter.copy(popoverScreenshot)
        } catch {
            appState.lastError = error.localizedDescription
        }
    }

    private func savePopoverScreenshot() {
        do {
            try ScreenshotExporter.save(
                popoverScreenshot,
                suggestedFileName: ScreenshotExporter.suggestedFileName(prefix: "popover")
            )
        } catch {
            appState.lastError = error.localizedDescription
        }
    }

    private func shareDay(for mode: ShareCardMode) -> DailyUsage? {
        switch mode {
        case .today:
            return appState.today.totalTokens > 0 ? appState.today : nil
        case .yesterday:
            let calendar = Calendar(identifier: .gregorian)
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: Date()) else {
                return nil
            }
            let key = DateFormatter.tokenStepDay.string(from: yesterday)
            return appState.snapshot.daily.first(where: { $0.date == key && $0.totalTokens > 0 })
        }
    }

    private func previousDay(before day: DailyUsage) -> DailyUsage? {
        let rows = appState.snapshot.daily.sorted { $0.date < $1.date }
        guard let index = rows.firstIndex(where: { $0.date == day.date }), index > rows.startIndex else {
            return nil
        }
        return rows[rows.index(before: index)]
    }

    private func yesterdayRhythmPayload() -> (day: DailyUsage, rhythm: DailyRhythm, previousDay: DailyUsage?)? {
        guard let day = shareDay(for: .yesterday) else {
            appState.lastError = L("还没有昨日数据")
            return nil
        }
        guard let rhythm = appState.snapshot.rhythm(for: day.date) else {
            appState.lastError = L("昨日节奏还在等待同步")
            return nil
        }
        return (day, rhythm, previousDay(before: day))
    }

}

private struct PopoverCaptureMenuButton: View {
    var shareTodayAction: () -> Void
    var shareYesterdayAction: () -> Void
    var shareYesterdayRhythmAction: () -> Void
    var downloadTodayAction: () -> Void
    var downloadYesterdayRhythmAction: () -> Void
    var copyPopoverAction: () -> Void
    var savePopoverAction: () -> Void

    var body: some View {
        Menu {
            Button {
                shareYesterdayRhythmAction()
            } label: {
                Label(L("分享昨日节奏"), systemImage: "waveform.path.ecg")
            }

            Button {
                shareYesterdayAction()
            } label: {
                Label(L("分享昨日成绩"), systemImage: "calendar.badge.clock")
            }

            Button {
                shareTodayAction()
            } label: {
                Label(L("分享今日卡片"), systemImage: "sun.max.fill")
            }

            Divider()

            Button {
                downloadYesterdayRhythmAction()
            } label: {
                Label(L("下载昨日节奏"), systemImage: "arrow.down.heart.fill")
            }

            Button {
                downloadTodayAction()
            } label: {
                Label(L("下载今日卡片"), systemImage: "arrow.down.circle.fill")
            }

            Divider()

            Button {
                copyPopoverAction()
            } label: {
                Label(L("复制浮层截图"), systemImage: "doc.on.clipboard")
            }

            Button {
                savePopoverAction()
            } label: {
                Label(L("保存浮层 PNG"), systemImage: "square.and.arrow.down")
            }
        } label: {
            Image(systemName: "camera.fill")
                .font(.system(size: 12, weight: .heavy))
                .foregroundStyle(Color.tokenInk.opacity(0.76))
                .frame(width: 30, height: 30)
                .background(Color.tokenSurface, in: Circle())
                .overlay(Circle().stroke(Color.black.opacity(0.07)))
                .shadow(color: Color.black.opacity(0.055), radius: 9, x: 0, y: 5)
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .help(L("截图与分享"))
        .accessibilityLabel(L("截图与分享"))
    }
}

private struct UpdateNoticeCard: View {
    @EnvironmentObject private var appState: AppState
    var update: AvailableUpdate

    var body: some View {
        HStack(alignment: .center, spacing: 13) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 24, weight: .heavy))
                .foregroundStyle(Color.tokenGreen)
                .frame(width: 38, height: 38)
                .background(Color.tokenMint.opacity(0.22), in: Circle())

            VStack(alignment: .leading, spacing: 4) {
                Text(LFormat("发现新版本 %@", update.version))
                    .font(.callout.weight(.heavy))
                    .foregroundStyle(Color.tokenInk)
                Text(update.noteLines.first ?? L("内存占用优化与稳定性改进"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                appState.showUpdateDetails()
            } label: {
                Text(L("立即更新"))
                    .font(.caption.weight(.heavy))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.tokenGreen, in: Capsule())
            }
            .buttonStyle(.plain)

            Button {
                appState.postponeUpdateNotice()
            } label: {
                Text(L("稍后"))
                    .font(.caption.weight(.heavy))
                    .foregroundStyle(Color.tokenInk.opacity(0.64))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.tokenTrack.opacity(0.42), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(13)
        .background(Color.tokenSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.tokenGreen.opacity(0.14)))
        .shadow(color: Color.black.opacity(0.045), radius: 12, x: 0, y: 7)
    }
}
