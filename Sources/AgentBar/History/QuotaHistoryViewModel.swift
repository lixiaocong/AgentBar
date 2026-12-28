import Foundation
import Observation

#if canImport(AgentBarCore)
import AgentBarCore
#endif

@MainActor
@Observable
final class QuotaHistoryViewModel {
    private let model: AppModel
    private let manager: QuotaHistoryManager
    private var loadGeneration = 0

    var accounts: [QuotaHistoryAccount] = []
    var selectedAccountKey: String? {
        didSet {
            if selectedAccountKey != oldValue {
                windows = []
                seriesByWindowID = [:]
            }
        }
    }
    var windows: [QuotaHistoryWindow] = []
    var seriesByWindowID: [Int64: QuotaHistorySeries] = [:]
    var range: QuotaHistoryRange = .day
    private(set) var loadedRange: QuotaHistoryRange = .day
    private(set) var referenceDate = Date()
    var isLoading = false
    var errorMessage: String?
    var deletionError: String?
    private(set) var isDeleting = false
    var pendingDeletion: DeletionPreview?

    struct DeletionPreview {
        let account: QuotaHistoryAccount
        let message: String
    }

    func accountLabel(for account: QuotaHistoryAccount) -> String {
        let duplicate = accounts.contains {
            $0.provider == account.provider && $0.displayLabel == account.displayLabel && $0.accountKey != account.accountKey
        }
        return duplicate ? "\(account.displayLabel) · \(account.accountKey.prefix(6))" : account.displayLabel
    }

    func prepareDeletion(for account: QuotaHistoryAccount) async {
        guard !isDeleting, pendingDeletion == nil else { return }
        isDeleting = true
        defer { isDeleting = false }
        deletionError = nil
        do {
            let counts = try await manager.store.accountCounts(for: account.accountKey)
            guard counts.sampleCount > 0 else {
                await load()
                return
            }
            let samples = counts.sampleCount == 1 ? "1 sample" : "\(counts.sampleCount.formatted()) samples"
            let windows = counts.windowCount == 1 ? "1 quota window" : "\(counts.windowCount.formatted()) quota windows"
            let workspace = model.accountStatuses(for: account.provider).first {
                QuotaHistoryIdentity.accountKey(for: $0.account) == account.accountKey
            }?.snapshot?.spaceLabel
            let plan = workspace ?? account.provider.displayPlanLabel(account.planType)
            let labels = [account.provider.title, accountLabel(for: account), plan].compactMap { $0 }
            let next = isConfigured(account) && manager.isEnabled
                ? " Recording will start again on the next successful refresh." : ""
            pendingDeletion = DeletionPreview(
                account: account,
                message: labels.joined(separator: " · ") + "\n\n" +
                    "All \(samples) in \(windows) will be deleted, regardless of the selected date range. " +
                    "This cannot be undone. Your sign-in is preserved.\(next)"
            )
        } catch {
            deletionError = error.localizedDescription
        }
    }

    func deleteHistory(for account: QuotaHistoryAccount) async {
        guard !isDeleting else { return }
        isDeleting = true
        defer { isDeleting = false }
        deletionError = nil
        if await manager.deleteAccountHistory(accountKey: account.accountKey) {
            await load()
        } else {
            deletionError = manager.lastError ?? "History maintenance is already in progress. Try again shortly."
        }
    }

    init(model: AppModel, manager: QuotaHistoryManager) {
        self.model = model
        self.manager = manager
    }

    var selectedAccount: QuotaHistoryAccount? {
        accounts.first { $0.accountKey == selectedAccountKey }
    }

    var workingHours: AgentQuotaWorkingHours { model.workingHours }

    func isConfigured(_ account: QuotaHistoryAccount) -> Bool {
        model.isHistoryAccountConfigured(account.accountKey)
    }

    struct Query: Equatable {
        let accountKey: String?
        let isConfigured: Bool
        let reportedMetrics: Set<String>?
        let range: QuotaHistoryRange
        let revision: Int
    }

    var query: Query {
        Query(
            accountKey: selectedAccountKey,
            isConfigured: selectedAccountKey.map(model.isHistoryAccountConfigured) ?? false,
            reportedMetrics: selectedAccountKey.flatMap(model.currentHistoryMetricIDs),
            range: range,
            revision: manager.revision
        )
    }

    func isCurrent(_ window: QuotaHistoryWindow) -> Bool {
        guard let account = selectedAccount, isConfigured(account) else { return false }
        return model.currentHistoryMetricIDs(for: account.accountKey)?.contains(window.metricKey) ?? true
    }

    func load() async {
        loadGeneration &+= 1
        let generation = loadGeneration
        isLoading = true
        defer { if generation == loadGeneration { isLoading = false } }

        do {
            let loadedAccounts = try await manager.accounts()
                .sorted(by: Self.accountSort)
            guard generation == loadGeneration, !Task.isCancelled else { return }

            accounts = loadedAccounts
            if selectedAccountKey == nil || !loadedAccounts.contains(where: { $0.accountKey == selectedAccountKey }) {
                selectedAccountKey = loadedAccounts.first?.accountKey
            }
            let selection = query
            let now = Date()
            var loadedWindows: [QuotaHistoryWindow] = []
            var loadedSeries: [Int64: QuotaHistorySeries] = [:]
            if let account = selectedAccount {
                loadedWindows = try await manager.windows(for: account.accountKey)
                    .filter { $0.isVisible(for: account.provider, planType: account.planType, isConfigured: selection.isConfigured,
                                           reportedMetrics: selection.reportedMetrics) }
                    .sorted(by: Self.windowSort)
                for window in loadedWindows {
                    guard generation == loadGeneration, !Task.isCancelled else { return }
                    loadedSeries[window.id] = try await manager.series(for: window.id, range: selection.range, now: now)
                }
            }
            guard generation == loadGeneration, !Task.isCancelled, selection == query else { return }
            windows = loadedWindows
            seriesByWindowID = loadedSeries
            let earliest = loadedWindows.compactMap { window in
                loadedSeries[window.id]?.samples.first?.sampledAt.addingTimeInterval(-(window.windowDuration ?? 0))
            }.min()
            model.holidays.refresh(from: earliest, now: now)
            loadedRange = selection.range
            referenceDate = now
            errorMessage = nil
        } catch {
            guard generation == loadGeneration, !Task.isCancelled else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            windows = []
            seriesByWindowID = [:]
        }

    }

    private static func accountSort(_ lhs: QuotaHistoryAccount, _ rhs: QuotaHistoryAccount) -> Bool {
        let leftProviderIndex = AgentProviderKind.allCases.firstIndex(of: lhs.provider) ?? .max
        let rightProviderIndex = AgentProviderKind.allCases.firstIndex(of: rhs.provider) ?? .max
        if leftProviderIndex != rightProviderIndex {
            return leftProviderIndex < rightProviderIndex
        }
        return lhs.displayLabel.localizedCaseInsensitiveCompare(rhs.displayLabel) == .orderedAscending
    }

    private static func windowSort(_ lhs: QuotaHistoryWindow, _ rhs: QuotaHistoryWindow) -> Bool {
        if lhs.firstSeenAt != rhs.firstSeenAt {
            return lhs.firstSeenAt < rhs.firstSeenAt
        }
        return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
    }
}
