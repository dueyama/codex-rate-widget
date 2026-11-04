import Foundation
import ServiceManagement
import WidgetKit

@MainActor
final class UsageController: ObservableObject {
    @Published private(set) var snapshot = SharedUsageStore.load()
    @Published private(set) var remainingHistory = SharedRemainingUsageHistoryStore.load()
    @Published private(set) var isRefreshing = false
    @Published private(set) var displayDate = Date.now
    @Published private(set) var errorMessage = SharedUsageStore.lastError
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled

    private let client = CodexRateLimitClient()
    private var refreshLoop: Task<Void, Never>?

    func start() {
        guard refreshLoop == nil else { return }
        refreshLoop = Task { [weak self] in
            await self?.refresh()
            var minutes = 0
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(60))
                } catch { return }
                self?.displayDate = .now
                minutes += 1
                if minutes == 15 {
                    minutes = 0
                    await self?.refresh()
                }
            }
        }
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        displayDate = .now
        defer { isRefreshing = false }
        do {
            let newSnapshot = try await client.fetch()
            try SharedUsageStore.save(newSnapshot)
            snapshot = newSnapshot
            do {
                remainingHistory = try SharedRemainingUsageHistoryStore.record(newSnapshot)
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
                SharedUsageStore.save(error: error)
            }
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetConstants.widgetKind)
        } catch {
            errorMessage = error.localizedDescription
            SharedUsageStore.save(error: error)
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = SMAppService.mainApp.status == .enabled
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
            errorMessage = error.localizedDescription
        }
    }
}
