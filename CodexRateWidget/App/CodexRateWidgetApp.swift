import Charts
import SwiftUI
import WidgetKit

enum AppRuntime {
    static func shouldStartMonitoring(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        // The application is the XCTest host. Starting the refresh loop here
        // would turn deterministic unit tests into live Codex account calls.
        environment["XCTestConfigurationFilePath"] == nil
    }
}

@main
@MainActor
struct CodexRateWidgetApp: App {
    @StateObject private var controller: UsageController
    @State private var displayLanguage: DisplayLanguage

    init() {
        let controller = UsageController()
        _controller = StateObject(wrappedValue: controller)
        _displayLanguage = State(initialValue: DisplayLanguagePreferences.load())

        if AppRuntime.shouldStartMonitoring() {
            // A menu-bar-only app has no regular windows, so macOS may otherwise
            // consider it eligible for automatic termination. The host app must
            // stay alive to collect Codex usage and refresh the widget periodically.
            ProcessInfo.processInfo.disableAutomaticTermination("Codex usage monitoring")
            controller.start()
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContent(controller: controller, displayLanguage: $displayLanguage, now: controller.displayDate)
                .frame(width: 300)
                .environment(\.locale, displayLanguage.locale)
                .onChange(of: displayLanguage) { _, newLanguage in
                    DisplayLanguagePreferences.save(newLanguage)
                    WidgetCenter.shared.reloadTimelines(ofKind: WidgetConstants.widgetKind)
                }
        } label: {
            Label {
                AppLocalizedText("Codex Rate")
            } icon: {
                Image(systemName: controller.snapshot.isStale(at: controller.displayDate)
                    ? "clock"
                    : controller.snapshot.weeklyPaceAssessment(
                        at: controller.displayDate, history: controller.remainingHistory
                    )?.isWarning == true
                        ? "exclamationmark.circle.fill" : "gauge.with.dots.needle.50percent")
            }
                .environment(\.locale, displayLanguage.locale)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct MenuContent: View {
    @Environment(\.locale) private var locale
    @ObservedObject var controller: UsageController
    @Binding var displayLanguage: DisplayLanguage
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    AppLocalizedText("Codex Remaining Capacity")
                        .font(.headline)
                    Text(updatedText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { await controller.refresh() }
                } label: {
                    if controller.isRefreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .buttonStyle(.plain)
                .disabled(controller.isRefreshing)
                .help(AppLocalization.string("Refresh now", locale: locale))
            }

            HStack(spacing: 12) {
                LimitCard(
                    title: AppLocalization.string("5 hours", locale: locale),
                    window: controller.snapshot.fiveHour,
                    paceAssessment: nil
                )
                LimitCard(
                    title: AppLocalization.string("Weekly", locale: locale),
                    window: controller.snapshot.weekly,
                    paceAssessment: weeklyPaceAssessment
                )
            }

            WeeklyResetRow(window: controller.snapshot.weekly)
            WeeklyPaceSection(
                window: controller.snapshot.weekly,
                history: controller.remainingHistory,
                through: controller.snapshot.updatedAt,
                isStale: controller.snapshot.isStale(at: now)
            )

            if let error = controller.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            Toggle(isOn: Binding(
                get: { controller.launchAtLogin },
                set: { controller.setLaunchAtLogin($0) }
            )) {
                AppLocalizedText("Launch at Login")
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            HStack(spacing: 8) {
                Label {
                    AppLocalizedText("Language")
                } icon: {
                    Image(systemName: "globe")
                }
                    .font(.callout)
                Spacer()
                Picker(selection: $displayLanguage) {
                    ForEach(DisplayLanguage.allCases, id: \.self) { language in
                        Text(verbatim: language.displayName(locale: locale))
                            .tag(language)
                    }
                } label: {
                    AppLocalizedText("Language")
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .accessibilityLabel(Text(verbatim: AppLocalization.string("Language", locale: locale)))
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                AppLocalizedText("Widget syncs every 15 minutes")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if let version = BuildVersionInfo.current {
                    Text(verbatim: version.compactLabel)
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .accessibilityLabel(Text(verbatim: version.accessibilityLabel(locale: locale)))
                }
                Button { NSApplication.shared.terminate(nil) } label: {
                    AppLocalizedText("Quit")
                }
                    .buttonStyle(.plain)
                    .font(.caption)
            }
        }
        .padding(16)
    }

    private var updatedText: String {
        guard controller.snapshot.updatedAt != .distantPast else {
            return AppLocalization.string("Not fetched", locale: locale)
        }
        let updated = AppLocalization.format(
            "Updated %@",
            locale: locale,
            controller.snapshot.updatedAt.formatted(
                .dateTime.hour().minute().locale(locale)
            )
        )
        return controller.snapshot.isStale(at: now)
            ? AppLocalization.format("Update pending · %@", locale: locale, updated)
            : updated
    }

    private var weeklyPaceAssessment: WeeklyPaceAssessment? {
        controller.snapshot.weeklyPaceAssessment(at: now, history: controller.remainingHistory)
    }
}

private struct WeeklyResetRow: View {
    @Environment(\.locale) private var locale
    let window: RateLimitWindow?

    var body: some View {
        if let window {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label {
                    AppLocalizedText("Weekly reset")
                } icon: {
                    Image(systemName: "calendar.badge.clock")
                }
                    .font(.caption.weight(.semibold))
                Spacer(minLength: 8)
                if let resetDate = window.resetDate {
                    if let remaining = ResetScheduleFormatting.remainingDuration(
                        until: resetDate,
                        locale: locale
                    ) {
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(verbatim: ResetScheduleFormatting.dateTime(resetDate, locale: locale))
                            Text(AppLocalization.format("%@ remaining", locale: locale, remaining))
                                .foregroundStyle(.secondary)
                        }
                        .font(.caption)
                        .monospacedDigit()
                    } else {
                        AppLocalizedText("Refresh to update the weekly reset")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    AppLocalizedText("Weekly reset time unknown")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct LimitCard: View {
    @Environment(\.locale) private var locale
    let title: String
    let window: RateLimitWindow?
    let paceAssessment: WeeklyPaceAssessment?

    var body: some View {
        VStack(spacing: 7) {
            Text(title).font(.caption.weight(.semibold))
            ZStack {
                Circle().stroke(.secondary.opacity(0.16), lineWidth: 7)
                if let window {
                    if
                        let paceAssessment,
                        paceAssessment.targetRemainingPercent > Double(window.remainingPercent)
                    {
                        Circle()
                            .trim(
                                from: 0,
                                to: CGFloat(min(100, max(0, paceAssessment.targetRemainingPercent))) / 100
                            )
                            .stroke(
                                Color.blue.opacity(0.38),
                                style: StrokeStyle(lineWidth: 7, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))
                            .accessibilityHidden(true)
                    }
                    Circle()
                        .trim(from: 0, to: CGFloat(window.remainingPercent) / 100)
                        .stroke(color, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(window.remainingPercent)%")
                        .font(.system(.title3, design: .rounded, weight: .bold))
                } else {
                    Image(systemName: "minus")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 76, height: 76)
            .overlay(alignment: .topTrailing) {
                if paceWarning {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                        .background(.background, in: Circle())
                        .accessibilityLabel(Text(verbatim: AppLocalization.string(
                            "Weekly pace warning",
                            locale: locale
                        )))
                }
            }
            Text(resetText)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
    }

    private var paceWarning: Bool {
        paceAssessment?.isWarning == true
    }

    private var color: Color {
        guard let remaining = window?.remainingPercent else { return .secondary }
        if paceWarning { return .red }
        if remaining <= 20 { return .red }
        if remaining <= 40 { return .orange }
        return .green
    }

    private var resetText: String {
        guard let window else { return AppLocalization.string("Unavailable", locale: locale) }
        guard let date = window.resetDate else {
            return AppLocalization.string("Reset time unknown", locale: locale)
        }
        return AppLocalization.format(
            "Resets %@",
            locale: locale,
            date.formatted(
                .relative(presentation: .named, unitsStyle: .abbreviated)
                    .locale(locale)
            )
        )
    }
}

private struct WeeklyPaceSection: View {
    @Environment(\.locale) private var locale
    let window: RateLimitWindow?
    let history: RemainingUsageHistory
    let through: Date
    let isStale: Bool

    @ViewBuilder
    var body: some View {
        if
            let window,
            let assessment = WeeklyPace.assessment(for: window, at: through, history: history)
        {
            let visibleStart = through.addingTimeInterval(-WeeklyPace.duration)
            let guidePoints = WeeklyPace.guidePoints(
                for: window,
                observedAt: through,
                history: history,
                from: visibleStart,
                through: through
            )
            let historyPoints = history.chartPoints(in: .sevenDays, through: through)
                .filter { $0.kind == .weekly }
            let zeroProjection = assessment.isWarning && !isStale
                ? history.weeklyZeroProjection(for: window, through: through)
                : WeeklyZeroProjection.collectingData

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    AppLocalizedText("7-day pace")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    if assessment.isWarning && !isStale {
                        Label {
                            AppLocalizedText("Weekly pace warning")
                        } icon: {
                            Image(systemName: "exclamationmark.circle.fill")
                        }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.red)
                    } else {
                        Text(AppLocalization.format(
                            "Pace target %d%%",
                            locale: locale,
                            Int(assessment.targetRemainingPercent.rounded())
                        ))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                Chart {
                    ForEach(guidePoints) { point in
                        LineMark(
                            x: .value(AppLocalization.string("Time", locale: locale), point.date),
                            y: .value(
                                AppLocalization.string(point.isEstimated ? "Estimated pace" : "7-day pace", locale: locale),
                                point.targetRemainingPercent
                            ),
                            series: .value(
                                AppLocalization.string("Series", locale: locale),
                                point.seriesID
                            )
                        )
                        .foregroundStyle(Color.gray.opacity(0.82))
                        .lineStyle(StrokeStyle(lineWidth: 1.4, dash: point.isEstimated ? [5, 3] : [2, 3]))
                    }

                    ForEach(historyPoints) { point in
                        LineMark(
                            x: .value(AppLocalization.string("Time", locale: locale), point.capturedAt),
                            y: .value(
                                AppLocalization.string("Remaining %", locale: locale),
                                point.remainingPercent
                            ),
                            series: .value(AppLocalization.string("Series", locale: locale), point.seriesID)
                        )
                        .foregroundStyle(isStale ? Color.secondary : assessment.isWarning ? Color.red : Color.green)
                        .lineStyle(StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                    }

                    PointMark(
                        x: .value(AppLocalization.string("Time", locale: locale), assessment.assessedAt),
                        y: .value(
                            AppLocalization.string("Remaining %", locale: locale),
                            assessment.actualRemainingPercent
                        )
                    )
                    .foregroundStyle(isStale ? Color.secondary : assessment.isWarning ? Color.red : Color.green)
                    .symbolSize(28)
                }
                .chartXScale(domain: visibleStart...through)
                .chartYScale(domain: 0...100)
                .chartXAxis(.hidden)
                .chartYAxis {
                    AxisMarks(position: .leading, values: [0, 50, 100]) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 1))
                            .foregroundStyle(Color.primary.opacity(0.28))
                        AxisValueLabel {
                            if let percent = value.as(Int.self) {
                                Text("\(percent)%")
                                    .font(.system(size: 8, weight: .medium, design: .rounded))
                                    .foregroundStyle(Color.primary.opacity(0.65))
                            }
                        }
                    }
                }
                .chartOverlay { _ in
                    if !isStale, let minutes = assessment.warningRecoveryMinutes {
                        let duration = WeeklyPaceRecoveryFormatting.duration(
                            minutes: minutes,
                            locale: locale
                        )
                        let projectionLabel = WeeklyZeroProjectionFormatting.shortLabel(
                            zeroProjection,
                            resetDate: window.resetDate ?? through,
                            locale: locale
                        )
                        VStack(spacing: 0) {
                            HStack(spacing: 0) {
                                Spacer(minLength: 0)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(AppLocalization.format(
                                        "Pause for %@ to get back on pace",
                                        locale: locale,
                                        duration
                                    ))
                                        .foregroundStyle(.red)
                                    Text(verbatim: projectionLabel)
                                        .foregroundStyle(.secondary)
                                    AppLocalizedText("Based on recent weekly usage")
                                        .foregroundStyle(.secondary)
                                }
                                    .font(.system(size: 8, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 3)
                                    .background(
                                        Color(nsColor: .windowBackgroundColor).opacity(0.92),
                                        in: Capsule()
                                    )
                                    .overlay {
                                        Capsule()
                                            .stroke(Color.red.opacity(0.35), lineWidth: 0.7)
                                    }
                                    .accessibilityLabel(Text(verbatim: AppLocalization.format(
                                        "Pause all account usage for %@ to return to the 7-day pace",
                                        locale: locale,
                                        duration
                                    ) + ". " + projectionLabel))
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(4)
                        .allowsHitTesting(false)
                    }
                }
                .frame(height: 58)
                .padding(7)
                .background(
                    assessment.isWarning && !isStale ? Color.red.opacity(0.08) : Color.secondary.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 10)
                )
                .accessibilityLabel(Text(verbatim: paceAccessibilityLabel(
                    assessment,
                    zeroProjection: zeroProjection,
                    resetDate: window.resetDate ?? through
                )))
                if guidePoints.contains(where: \.isEstimated) {
                    AppLocalizedText("Long dashes show estimated pace")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func paceAccessibilityLabel(
        _ assessment: WeeklyPaceAssessment,
        zeroProjection: WeeklyZeroProjection,
        resetDate: Date
    ) -> String {
        guard !isStale else { return AppLocalization.string("Update pending", locale: locale) }
        let key = assessment.isWarning
            ? "Weekly remaining is at least 10 points below the 7-day pace"
            : "Weekly remaining is within 10 points of the 7-day pace"
        let status = AppLocalization.string(key, locale: locale)
        guard let minutes = assessment.warningRecoveryMinutes else { return status }
        let duration = WeeklyPaceRecoveryFormatting.duration(minutes: minutes, locale: locale)
        let recovery = AppLocalization.format(
            "Pause all account usage for %@ to return to the 7-day pace",
            locale: locale,
            duration
        )
        let projection = WeeklyZeroProjectionFormatting.shortLabel(
            zeroProjection,
            resetDate: resetDate,
            locale: locale
        )
        return status + ". " + recovery + ". " + projection
    }
}
