import AgentBarCore
import Foundation
import Testing
@testable import AgentBar

@Test
func quotaHistoryDeletesOnlySelectedAccountAndCanRecordAgain() async throws {
    let fixture = try HistoryStoreFixture(name: #function)
    defer { fixture.cleanup() }
    let first = fixture.account(provider: .codex, name: "first")
    let second = fixture.account(provider: .codex, name: "second")
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    let snapshot = historySnapshot(provider: .codex, usedPercent: 25, updatedAt: date)
    _ = try await fixture.store.record(account: first, snapshot: snapshot, sampledAt: date)
    _ = try await fixture.store.record(account: second, snapshot: snapshot, sampledAt: date)
    let key = QuotaHistoryIdentity.accountKey(for: first)
    let oldWindow = try #require(await fixture.store.windows(for: key).first)

    try await fixture.store.deleteAccountHistory(accountKey: key)
    #expect(try await fixture.store.accounts().map(\.accountKey) == [QuotaHistoryIdentity.accountKey(for: second)])
    #expect(try await fixture.store.windows(for: key).isEmpty)
    #expect(try await fixture.store.samples(for: oldWindow.id, startingAt: nil).isEmpty)
    #expect(try await fixture.store.stats().sampleCount == 1)
    let emptyCounts = try await fixture.store.accountCounts(for: key)
    #expect(emptyCounts.sampleCount == 0)
    #expect(emptyCounts.windowCount == 0)
    try await fixture.store.deleteAccountHistory(accountKey: key)
    _ = try await fixture.store.record(account: first, snapshot: snapshot, sampledAt: date)
    #expect(try await fixture.store.accounts().count == 2)
    #expect(try await fixture.store.stats().sampleCount == 2)
}

@Test
@MainActor
func quotaHistoryDeletionPreviewUsesAllDatesAndKeepsTheOriginalTarget() async throws {
    let fixture = try HistoryStoreFixture(name: #function)
    defer { fixture.cleanup() }
    let suite = "AgentBarHistoryTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let manager = QuotaHistoryManager(store: fixture.store, userDefaults: defaults)
    let model = AppModel(userDefaults: defaults, historyRecorder: manager, startImmediately: false)
    let viewModel = QuotaHistoryViewModel(model: model, manager: manager)
    let first = fixture.account(provider: .codex, name: "one")
    let second = fixture.account(provider: .codex, name: "two")
    let oldDate = Date().addingTimeInterval(-7 * 86400)
    let snapshot = historySnapshot(provider: .codex, metrics: [
        historyMetric(id: "window-300", usedPercent: 15),
        historyMetric(id: "window-10080", usedPercent: 20),
    ], updatedAt: oldDate)
    for account in [first, second] {
        _ = try await fixture.store.record(account: account, snapshot: snapshot)
    }
    _ = try await fixture.store.record(
        account: first, snapshot: historySnapshot(provider: .codex, usedPercent: 25, updatedAt: Date())
    )
    viewModel.range = .hour
    viewModel.selectedAccountKey = QuotaHistoryIdentity.accountKey(for: first)
    await viewModel.load()
    let selected = try #require(viewModel.selectedAccount)
    let counts = try await fixture.store.accountCounts(for: selected.accountKey)
    #expect(counts.sampleCount == 3)
    #expect(counts.windowCount == 3)
    await viewModel.prepareDeletion(for: selected)
    let preview = try #require(viewModel.pendingDeletion)
    #expect(preview.message.contains(String(selected.accountKey.prefix(6))))
    #expect(preview.message.contains("3 samples"))
    #expect(preview.message.contains("3 quota windows"))
    #expect(try await fixture.store.stats().sampleCount == 5)
    viewModel.selectedAccountKey = QuotaHistoryIdentity.accountKey(for: second)
    viewModel.pendingDeletion = nil
    await viewModel.deleteHistory(for: preview.account)
    #expect(viewModel.accounts.map(\.accountKey) == [QuotaHistoryIdentity.accountKey(for: second)])
    #expect(manager.stats.sampleCount == 2)
}

@Test
func quotaHistoryRecordsInitialChangesAndFifteenMinuteHeartbeat() async throws {
    let fixture = try HistoryStoreFixture(name: #function)
    defer { fixture.cleanup() }
    let account = fixture.account(provider: .codex, name: "primary")
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    let initial = try await fixture.store.record(
        account: account,
        snapshot: historySnapshot(provider: .codex, usedPercent: 10, updatedAt: start),
        sampledAt: start
    )
    #expect(initial.insertedSampleCount == 1)

    let unchanged = try await fixture.store.record(
        account: account,
        snapshot: historySnapshot(provider: .codex, usedPercent: 10, updatedAt: start.addingTimeInterval(60)),
        sampledAt: start.addingTimeInterval(60)
    )
    #expect(unchanged.insertedSampleCount == 0)

    let jitter = try await fixture.store.record(
        account: account,
        snapshot: historySnapshot(
            provider: .codex,
            usedPercent: 10.05,
            usedLabel: "10% used",
            remainingLabel: "90% left",
            updatedAt: start.addingTimeInterval(120)
        ),
        sampledAt: start.addingTimeInterval(120)
    )
    #expect(jitter.insertedSampleCount == 0)

    let changed = try await fixture.store.record(
        account: account,
        snapshot: historySnapshot(
            provider: .codex,
            usedPercent: 10.1,
            usedLabel: "10% used",
            remainingLabel: "90% left",
            updatedAt: start.addingTimeInterval(180)
        ),
        sampledAt: start.addingTimeInterval(180)
    )
    #expect(changed.insertedSampleCount == 1)

    let heartbeatDate = start.addingTimeInterval(180 + QuotaHistoryStore.samplingInterval)
    let heartbeat = try await fixture.store.record(
        account: account,
        snapshot: historySnapshot(
            provider: .codex,
            usedPercent: 10.1,
            usedLabel: "10% used",
            remainingLabel: "90% left",
            updatedAt: heartbeatDate
        ),
        sampledAt: heartbeatDate
    )
    #expect(heartbeat.insertedSampleCount == 1)

    let historyAccount = try #require(await fixture.store.accounts().first)
    let window = try #require(await fixture.store.windows(for: historyAccount.accountKey).first)
    let samples = try await fixture.store.samples(for: window.id, startingAt: nil)
    #expect(samples.map(\.eventKind) == [.initial, .changed, .interval])
    #expect(samples.last?.usedLabel == "10% used")
    #expect(samples.last?.remainingLabel == "90% left")
}

@Test
func quotaHistoryConfirmsScheduleBeforeDerivingReset() async throws {
    let fixture = try HistoryStoreFixture(name: #function)
    defer { fixture.cleanup() }
    let account = fixture.account(provider: .gemini, name: "events")
    let start = Date(timeIntervalSince1970: 1_800_100_000)

    let initialMetrics = [
        // No reset time, so a balance jump can't also trigger schedule change.
        historyMetric(id: "balance-jump", usedPercent: 50, resetsAt: nil),
        historyMetric(id: "schedule", usedPercent: 50, resetsAt: start.addingTimeInterval(60 * 60)),
    ]
    _ = try await fixture.store.record(
        account: account,
        snapshot: historySnapshot(provider: .gemini, metrics: initialMetrics, updatedAt: start),
        sampledAt: start
    )

    let next = start.addingTimeInterval((60 * 60) + 5)
    let updatedMetrics = [
        historyMetric(id: "balance-jump", usedPercent: 0, resetsAt: nil),
        historyMetric(id: "schedule", usedPercent: 0, resetsAt: next.addingTimeInterval(2 * 60 * 60)),
    ]
    _ = try await fixture.store.record(
        account: account,
        snapshot: historySnapshot(provider: .gemini, metrics: updatedMetrics, updatedAt: next),
        sampledAt: next
    )
    let confirmation = next.addingTimeInterval(30)
    _ = try await fixture.store.record(
        account: account,
        snapshot: historySnapshot(provider: .gemini, metrics: updatedMetrics, updatedAt: confirmation),
        sampledAt: confirmation
    )

    let historyAccount = try #require(await fixture.store.accounts().first)
    let windows = try await fixture.store.windows(for: historyAccount.accountKey)
    let balanceWindow = try #require(windows.first { $0.metricKey == "balance-jump" })
    let scheduleWindow = try #require(windows.first { $0.metricKey == "schedule" })
    #expect(balanceWindow.latestSample?.eventKind == .changed)

    let storedBalance = try await fixture.store.samples(for: balanceWindow.id, startingAt: nil)
    #expect(storedBalance.map(\.eventKind) == [.initial, .balanceRecovery, .changed])
    let normalizedBalance = QuotaHistoryResetSchedule.normalizeEvents(in: storedBalance)
    #expect(normalizedBalance.map(\.usedBasisPoints) == [5_000, 0, 0])
    #expect(!normalizedBalance.contains { $0.eventKind == .reset })

    let stored = try await fixture.store.samples(for: scheduleWindow.id, startingAt: nil)
    #expect(stored.map(\.eventKind) == [.initial, .scheduleChanged, .changed])
    let normalized = QuotaHistoryResetSchedule.normalizeEvents(in: stored)
    #expect(normalized.map(\.eventKind) == [.initial, .reset, .changed])
}

@Test
func quotaHistoryTreatsRollingResetCountdownAsUnchanged() async throws {
    let fixture = try HistoryStoreFixture(name: #function)
    defer { fixture.cleanup() }
    let account = fixture.account(provider: .codex, name: "rolling-reset")
    let start = Date(timeIntervalSince1970: 1_800_150_000)

    _ = try await fixture.store.record(
        account: account,
        snapshot: historySnapshot(
            provider: .codex,
            metrics: [
                historyMetric(id: "rolling", usedPercent: 0, resetsAt: start.addingTimeInterval(5 * 60 * 60)),
            ],
            updatedAt: start
        ),
        sampledAt: start
    )

    let fiveSecondsLater = start.addingTimeInterval(5)
    let rollingUpdate = try await fixture.store.record(
        account: account,
        snapshot: historySnapshot(
            provider: .codex,
            metrics: [
                historyMetric(
                    id: "rolling",
                    usedPercent: 0,
                    resetsAt: fiveSecondsLater.addingTimeInterval(5 * 60 * 60)
                ),
            ],
            updatedAt: fiveSecondsLater
        ),
        sampledAt: fiveSecondsLater
    )
    #expect(rollingUpdate.insertedSampleCount == 0)

    let heartbeatDate = start.addingTimeInterval(QuotaHistoryStore.samplingInterval)
    let heartbeat = try await fixture.store.record(
        account: account,
        snapshot: historySnapshot(
            provider: .codex,
            metrics: [
                historyMetric(
                    id: "rolling",
                    usedPercent: 0,
                    resetsAt: heartbeatDate.addingTimeInterval(5 * 60 * 60)
                ),
            ],
            updatedAt: heartbeatDate
        ),
        sampledAt: heartbeatDate
    )
    #expect(heartbeat.insertedSampleCount == 1)

    let historyAccount = try #require(await fixture.store.accounts().first)
    let window = try #require(await fixture.store.windows(for: historyAccount.accountKey).first)
    let samples = try await fixture.store.samples(for: window.id, startingAt: nil)
    #expect(samples.map(\.eventKind) == [.initial, .interval])
}

@Test
func quotaHistoryKeepsAccountsAndDynamicWindowsIndependent() async throws {
    let fixture = try HistoryStoreFixture(name: #function)
    defer { fixture.cleanup() }
    let start = Date(timeIntervalSince1970: 1_800_200_000)
    let first = fixture.account(provider: .gemini, name: "one")
    let second = fixture.account(provider: .gemini, name: "two")

    _ = try await fixture.store.record(
        account: first,
        snapshot: historySnapshot(
            provider: .gemini,
            accountLabel: "one@example.com",
            metrics: [
                historyMetric(id: "flash", title: "Gemini Flash", usedPercent: 20),
                historyMetric(id: "pro", title: "Gemini Pro", usedPercent: 80),
            ],
            updatedAt: start
        ),
        sampledAt: start
    )
    _ = try await fixture.store.record(
        account: second,
        snapshot: historySnapshot(
            provider: .gemini,
            accountLabel: "two@example.com",
            metrics: [historyMetric(id: "flash", title: "Gemini Flash", usedPercent: 30)],
            updatedAt: start
        ),
        sampledAt: start
    )

    let accounts = try await fixture.store.accounts()
    #expect(accounts.count == 2)
    let firstAccount = try #require(accounts.first { $0.displayLabel == "one@example.com" })
    let secondAccount = try #require(accounts.first { $0.displayLabel == "two@example.com" })
    let firstWindows = try await fixture.store.windows(for: firstAccount.accountKey)
    let secondWindows = try await fixture.store.windows(for: secondAccount.accountKey)
    #expect(firstWindows.count == 2)
    #expect(secondWindows.count == 1)

    // Removing an account configuration does not call the history store, so its rows remain.
    #expect(try await fixture.store.accounts().contains { $0.accountKey == firstAccount.accountKey })
}

@Test
func quotaHistoryHandlesUnlimitedAndDeletesByCutoff() async throws {
    let fixture = try HistoryStoreFixture(name: #function)
    defer { fixture.cleanup() }
    let oldDate = Date(timeIntervalSince1970: 1_700_000_000)
    let recentDate = oldDate.addingTimeInterval(100 * 24 * 60 * 60)
    let oldAccount = fixture.account(provider: .githubCopilot, name: "old")
    let recentAccount = fixture.account(provider: .githubCopilot, name: "recent")

    _ = try await fixture.store.record(
        account: oldAccount,
        snapshot: historySnapshot(
            provider: .githubCopilot,
            accountLabel: "old@example.com",
            usedPercent: 0,
            usedLabel: "Unlimited",
            remainingLabel: "Unlimited",
            updatedAt: oldDate
        ),
        sampledAt: oldDate
    )
    _ = try await fixture.store.record(
        account: recentAccount,
        snapshot: historySnapshot(
            provider: .githubCopilot,
            accountLabel: "recent@example.com",
            usedPercent: 25,
            updatedAt: recentDate
        ),
        sampledAt: recentDate
    )

    let oldHistoryAccount = try #require(
        await fixture.store.accounts().first { $0.displayLabel == "old@example.com" }
    )
    let oldWindow = try #require(await fixture.store.windows(for: oldHistoryAccount.accountKey).first)
    #expect(oldWindow.latestSample?.isUnlimited == true)
    #expect(oldWindow.latestSample?.remainingPercent == nil)

    let deleted = try await fixture.store.deleteSamples(olderThan: oldDate.addingTimeInterval(50 * 24 * 60 * 60))
    #expect(deleted == 1)
    let remainingAccounts = try await fixture.store.accounts()
    #expect(remainingAccounts.map(\.displayLabel) == ["recent@example.com"])
    #expect(try await fixture.store.stats().sampleCount == 1)
}

@Test
func quotaHistoryDownsamplingPreservesEndpointsAndExtremes() {
    let start = Date(timeIntervalSince1970: 1_800_300_000)
    let resetIndex = 1_111
    let unlimitedIndex = 925
    let samples = (0 ..< 2_000).map { index in
        QuotaHistorySample(
            windowID: 1,
            sampledAt: start.addingTimeInterval(Double(index * 60)),
            usedBasisPoints: index == unlimitedIndex ? nil : index % 500,
            usedLabel: nil,
            remainingLabel: nil,
            resetsAt: nil,
            isUnlimited: index == unlimitedIndex,
            eventKind: index == resetIndex ? .reset : .interval
        )
    }

    let result = QuotaHistoryDownsampler.downsample(samples)
    #expect(result.count < samples.count)
    #expect(result.count <= 400)
    #expect(result.first?.sampledAt == samples.first?.sampledAt)
    #expect(result.last?.sampledAt == samples.last?.sampledAt)
    #expect(result.contains { $0.eventKind == .reset && $0.sampledAt == samples[resetIndex].sampledAt })
    #expect(result.contains(samples[resetIndex - 1]))
    #expect((unlimitedIndex - 1...unlimitedIndex + 1).allSatisfy { result.contains(samples[$0]) })
}

@Test
func quotaHistoryNormalizesLegacyRollingScheduleEvents() {
    let start = Date(timeIntervalSince1970: 1_800_300_000)
    let fiveHours: TimeInterval = 5 * 60 * 60
    let samples: [QuotaHistorySample] = [
        .init(
            windowID: 1,
            sampledAt: start,
            usedBasisPoints: 2_000,
            usedLabel: nil,
            remainingLabel: nil,
            resetsAt: start.addingTimeInterval(fiveHours),
            isUnlimited: false,
            eventKind: .initial
        ),
        .init(
            windowID: 1,
            sampledAt: start.addingTimeInterval(5),
            usedBasisPoints: 2_000,
            usedLabel: nil,
            remainingLabel: nil,
            resetsAt: start.addingTimeInterval(fiveHours + 5),
            isUnlimited: false,
            eventKind: .reset
        ),
        .init(
            windowID: 1,
            sampledAt: start.addingTimeInterval(10),
            usedBasisPoints: 2_000,
            usedLabel: nil,
            remainingLabel: nil,
            resetsAt: start.addingTimeInterval(fiveHours + 10),
            isUnlimited: false,
            eventKind: .reset
        ),
        .init(
            windowID: 1,
            sampledAt: start.addingTimeInterval(15),
            usedBasisPoints: 0,
            usedLabel: nil,
            remainingLabel: nil,
            resetsAt: start.addingTimeInterval((2 * fiveHours) + 10),
            isUnlimited: false,
            eventKind: .reset
        ),
        .init(
            windowID: 1,
            sampledAt: start.addingTimeInterval(20),
            usedBasisPoints: 0,
            usedLabel: nil,
            remainingLabel: nil,
            resetsAt: start.addingTimeInterval((2 * fiveHours) + 10),
            isUnlimited: false,
            eventKind: .changed
        ),
    ]

    let normalized = QuotaHistoryResetSchedule.normalizeEvents(in: samples)
    #expect(normalized.map(\.eventKind) == [.initial, .changed, .changed, .reset, .changed])
}

@Test
func quotaHistoryRejectsAlternatingStaleSchedules() {
    let start = Date(timeIntervalSince1970: 1_800_400_000)
    let oldSchedule = start.addingTimeInterval(3 * 60 * 60)
    let transientSchedule = start.addingTimeInterval((4 * 60 * 60) + (30 * 60))
    let samples = [
        historySample(at: start, usedBasisPoints: 3_700, resetsAt: oldSchedule, eventKind: .initial),
        historySample(at: start.addingTimeInterval(5), usedBasisPoints: 0, resetsAt: transientSchedule, eventKind: .reset),
        historySample(at: start.addingTimeInterval(10), usedBasisPoints: 3_700, resetsAt: oldSchedule, eventKind: .reset),
        historySample(at: start.addingTimeInterval(15), usedBasisPoints: 0, resetsAt: transientSchedule, eventKind: .reset),
        historySample(at: start.addingTimeInterval(20), usedBasisPoints: 3_700, resetsAt: oldSchedule, eventKind: .reset),
    ]

    let normalized = QuotaHistoryResetSchedule.normalizeEvents(in: samples)
    #expect(normalized.map(\.usedBasisPoints) == [3_700, 3_700, 3_700])
    #expect(!normalized.contains { $0.eventKind == .reset })
}

@Test
func quotaHistoryKeepsConfirmedBalanceRecoveryWhenUsageResumes() {
    let start = Date(timeIntervalSince1970: 1_800_450_000)
    let oldSchedule = start.addingTimeInterval(3 * 60 * 60)
    let newSchedule = start.addingTimeInterval(5 * 60 * 60)
    let samples = [
        historySample(at: start, usedBasisPoints: 3_700, resetsAt: oldSchedule, eventKind: .initial),
        historySample(at: start.addingTimeInterval(5), usedBasisPoints: 0, resetsAt: newSchedule, eventKind: .balanceRecovery),
        historySample(at: start.addingTimeInterval(10), usedBasisPoints: 100, resetsAt: newSchedule, eventKind: .changed),
    ]

    let normalized = QuotaHistoryResetSchedule.normalizeEvents(in: samples)
    #expect(normalized.map(\.usedBasisPoints) == [3_700, 0, 100])
    #expect(normalized.map(\.eventKind) == [.initial, .reset, .changed])
}

@Test
func quotaHistoryHidesUnconfirmedTrailingBalanceRecovery() {
    let start = Date(timeIntervalSince1970: 1_800_475_000)
    let samples = [
        historySample(
            at: start,
            usedBasisPoints: 3_700,
            resetsAt: start.addingTimeInterval(3 * 60 * 60),
            eventKind: .initial
        ),
        historySample(
            at: start.addingTimeInterval(5),
            usedBasisPoints: 0,
            resetsAt: start.addingTimeInterval(5 * 60 * 60),
            eventKind: .balanceRecovery
        ),
    ]

    let normalized = QuotaHistoryResetSchedule.normalizeEvents(in: samples)
    #expect(normalized.map(\.usedBasisPoints) == [3_700])
}

@Test
func quotaHistoryRejectsTransientZeroRemainingSpike() {
    let start = Date(timeIntervalSince1970: 1_800_485_000)
    let stableSchedule = start.addingTimeInterval(7 * 24 * 60 * 60)
    let samples = [
        historySample(at: start, usedBasisPoints: 1_700, resetsAt: stableSchedule, eventKind: .initial),
        historySample(
            at: start.addingTimeInterval(5),
            usedBasisPoints: 10_000,
            resetsAt: start.addingTimeInterval(5),
            eventKind: .scheduleChanged
        ),
        historySample(
            at: start.addingTimeInterval(10),
            usedBasisPoints: 1_700,
            resetsAt: stableSchedule,
            eventKind: .scheduleChanged
        ),
    ]

    let normalized = QuotaHistoryResetSchedule.normalizeEvents(in: samples)
    #expect(normalized.map(\.usedBasisPoints) == [1_700, 1_700])
    #expect(!normalized.contains { $0.eventKind == .reset })
}

@Test
func quotaHistoryConfirmsRealTerminalExhaustion() async throws {
    let fixture = try HistoryStoreFixture(name: #function)
    defer { fixture.cleanup() }
    let account = fixture.account(provider: .codex, name: "terminal")
    let start = Date(timeIntervalSince1970: 1_800_490_000)
    let schedule = start.addingTimeInterval(5 * 60 * 60)

    _ = try await fixture.store.record(
        account: account,
        snapshot: historySnapshot(
            provider: .codex,
            metrics: [historyMetric(id: "window", usedPercent: 90, resetsAt: schedule)],
            updatedAt: start
        ),
        sampledAt: start
    )

    let exhaustedAt = start.addingTimeInterval(5)
    _ = try await fixture.store.record(
        account: account,
        snapshot: historySnapshot(
            provider: .codex,
            metrics: [historyMetric(id: "window", usedPercent: 100, resetsAt: schedule)],
            updatedAt: exhaustedAt
        ),
        sampledAt: exhaustedAt
    )

    let historyAccount = try #require(await fixture.store.accounts().first)
    let window = try #require(await fixture.store.windows(for: historyAccount.accountKey).first)
    let unconfirmed = try await fixture.store.samples(for: window.id, startingAt: nil)
    #expect(unconfirmed.map(\.eventKind) == [.initial, .terminalExhaustion])
    #expect(QuotaHistoryResetSchedule.normalizeEvents(in: unconfirmed).map(\.usedBasisPoints) == [9_000])

    let confirmedAt = start.addingTimeInterval(10)
    _ = try await fixture.store.record(
        account: account,
        snapshot: historySnapshot(
            provider: .codex,
            metrics: [historyMetric(id: "window", usedPercent: 100, resetsAt: schedule)],
            updatedAt: confirmedAt
        ),
        sampledAt: confirmedAt
    )

    let stored = try await fixture.store.samples(for: window.id, startingAt: nil)
    #expect(stored.map(\.eventKind) == [.initial, .terminalExhaustion, .changed])
    #expect(QuotaHistoryResetSchedule.normalizeEvents(in: stored).map(\.usedBasisPoints) == [9_000, 10_000, 10_000])
}

@Test
func quotaHistoryIgnoresScheduleJitterAndIdleWindowActivation() {
    let start = Date(timeIntervalSince1970: 1_800_500_000)
    let schedule = start.addingTimeInterval(5 * 60 * 60)
    let jitteredSchedule = schedule.addingTimeInterval(90)
    let jitter = [
        historySample(at: start, usedBasisPoints: 2_000, resetsAt: schedule, eventKind: .initial),
        historySample(at: start.addingTimeInterval(60), usedBasisPoints: 2_000, resetsAt: jitteredSchedule, eventKind: .scheduleChanged),
        historySample(at: start.addingTimeInterval(120), usedBasisPoints: 2_000, resetsAt: jitteredSchedule, eventKind: .changed),
    ]
    #expect(!QuotaHistoryResetSchedule.normalizeEvents(in: jitter).contains { $0.eventKind == .reset })

    let activatedSchedule = start.addingTimeInterval(6 * 60 * 60)
    let activation = [
        historySample(at: start, usedBasisPoints: 0, resetsAt: nil, eventKind: .initial),
        historySample(at: start.addingTimeInterval(60), usedBasisPoints: 100, resetsAt: activatedSchedule, eventKind: .scheduleChanged),
        historySample(at: start.addingTimeInterval(120), usedBasisPoints: 100, resetsAt: activatedSchedule, eventKind: .changed),
    ]
    #expect(!QuotaHistoryResetSchedule.normalizeEvents(in: activation).contains { $0.eventKind == .reset })
}

@Test
func quotaHistoryRecognizesConfirmedDeadlineToNilReset() {
    let start = Date(timeIntervalSince1970: 1_800_600_000)
    let deadline = start.addingTimeInterval(5 * 60)
    let samples = [
        historySample(at: start, usedBasisPoints: 100, resetsAt: deadline, eventKind: .initial),
        historySample(at: deadline.addingTimeInterval(5), usedBasisPoints: 0, resetsAt: nil, eventKind: .scheduleChanged),
        historySample(at: deadline.addingTimeInterval(10), usedBasisPoints: 0, resetsAt: nil, eventKind: .changed),
    ]

    let normalized = QuotaHistoryResetSchedule.normalizeEvents(in: samples)
    #expect(normalized.map(\.eventKind) == [.initial, .reset, .changed])
}

@Test
@MainActor
func quotaHistoryRangeUsesPrecedingSampleForResetContext() async throws {
    let fixture = try HistoryStoreFixture(name: #function)
    defer { fixture.cleanup() }
    let account = fixture.account(provider: .codex, name: "range-context")
    let now = Date(timeIntervalSince1970: 1_800_700_000)
    let rangeStart = try #require(QuotaHistoryRange.day.startDate(relativeTo: now))
    let previousDate = rangeStart.addingTimeInterval(-60)
    let resetDate = rangeStart.addingTimeInterval(5)

    _ = try await fixture.store.record(
        account: account,
        snapshot: historySnapshot(
            provider: .codex,
            metrics: [historyMetric(id: "window", usedPercent: 50, resetsAt: rangeStart)],
            updatedAt: previousDate
        ),
        sampledAt: previousDate
    )
    let resetMetrics = [
        historyMetric(id: "window", usedPercent: 0, resetsAt: resetDate.addingTimeInterval(60 * 60)),
    ]
    _ = try await fixture.store.record(
        account: account,
        snapshot: historySnapshot(provider: .codex, metrics: resetMetrics, updatedAt: resetDate),
        sampledAt: resetDate
    )
    let confirmationDate = resetDate.addingTimeInterval(30)
    _ = try await fixture.store.record(
        account: account,
        snapshot: historySnapshot(provider: .codex, metrics: resetMetrics, updatedAt: confirmationDate),
        sampledAt: confirmationDate
    )

    let historyAccount = try #require(await fixture.store.accounts().first)
    let window = try #require(await fixture.store.windows(for: historyAccount.accountKey).first)
    let suiteName = "AgentBarHistoryTests.\(#function).\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let manager = QuotaHistoryManager(store: fixture.store, userDefaults: defaults)

    let series = try await manager.series(for: window.id, range: .day, now: now)
    let samples = series.samples
    #expect(series.sampleCount == 2)
    #expect(samples.map(\.eventKind) == [.interval, .reset, .changed, .interval])
    #expect(samples.map(\.isCarriedForward) == [true, false, false, true])
    #expect(samples.first?.sampledAt == rangeStart)
    #expect(samples.last?.sampledAt == now)
}

@Test
@MainActor
func quotaHistoryCarriesPreviousValueAcrossEmptyRange() async throws {
    let fixture = try HistoryStoreFixture(name: #function)
    defer { fixture.cleanup() }
    let account = fixture.account(provider: .codex, name: "carry-forward")
    let now = Date(timeIntervalSince1970: 1_800_800_000)
    let rangeStart = try #require(QuotaHistoryRange.hour.startDate(relativeTo: now))
    let recordedAt = rangeStart.addingTimeInterval(-30 * 60)

    _ = try await fixture.store.record(
        account: account,
        snapshot: historySnapshot(
            provider: .codex,
            usedPercent: 37,
            updatedAt: recordedAt
        ),
        sampledAt: recordedAt
    )

    let historyAccount = try #require(await fixture.store.accounts().first)
    let window = try #require(await fixture.store.windows(for: historyAccount.accountKey).first)
    let suiteName = "AgentBarHistoryTests.\(#function).\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let manager = QuotaHistoryManager(store: fixture.store, userDefaults: defaults)

    let series = try await manager.series(for: window.id, range: .hour, now: now)
    let samples = series.samples
    #expect(series.sampleCount == 0)
    #expect(samples.map(\.sampledAt) == [rangeStart, now])
    #expect(samples.map(\.recordedAt) == [recordedAt, recordedAt])
    #expect(samples.map(\.remainingPercent) == [63, 63])
    #expect(samples.allSatisfy { $0.isCarriedForward })
}

@Test
@MainActor
func quotaHistoryNeverExtendsObservedUsageIntoTheFutureHalfOfTheRange() async throws {
    let fixture = try HistoryStoreFixture(name: #function)
    defer { fixture.cleanup() }
    let account = fixture.account(provider: .codex, name: "centered-range")
    let now = Date(timeIntervalSince1970: 1_800_800_000)
    for (offset, used) in [(-1800.0, 25.0), (1800.0, 40.0)] {
        let date = now.addingTimeInterval(offset)
        _ = try await fixture.store.record(
            account: account,
            snapshot: historySnapshot(provider: .codex, usedPercent: used, updatedAt: date),
            sampledAt: date
        )
    }
    let historyAccount = try #require(await fixture.store.accounts().first)
    let window = try #require(await fixture.store.windows(for: historyAccount.accountKey).first)
    let suite = "AgentBarHistoryTests.\(#function).\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let manager = QuotaHistoryManager(store: fixture.store, userDefaults: defaults)
    let series = try await manager.series(for: window.id, range: .hour, now: now)
    #expect(series.sampleCount == 1)
    #expect(series.samples.last?.sampledAt == now)
    #expect(series.samples.allSatisfy { $0.sampledAt <= now && $0.remainingPercent == 75 })
}

@Test
@MainActor
func historyOnlyShowsFiveHourWindowWhenTheConfiguredAccountReportsIt() async throws {
    let fixture = try HistoryStoreFixture(name: #function)
    defer { fixture.cleanup() }
    let suite = "HistoryWindowVisibility.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let manager = QuotaHistoryManager(store: fixture.store, userDefaults: defaults)
    let model = AppModel(userDefaults: defaults, providerAvailabilityResolver: { .none }, historyRecorder: manager,
                         startImmediately: false)
    let directory = CodexAppAuthStore.accountDirectory(for: suite)
    model.addConfiguredAccountDirectory(directory, for: .codex)
    let account = ConfiguredAgentAccount(provider: .codex, directory: ConfiguredAccountDirectory(path: directory.path))
    let week = historyMetric(id: "window-10080", title: "7 day window", usedPercent: 30)
    let five = historyMetric(id: "window-300", title: "5 hour window", usedPercent: 0)
    let both = historySnapshot(provider: .codex, metrics: [five, week], updatedAt: Date())
    _ = try await fixture.store.record(account: account, snapshot: both)

    let history = QuotaHistoryViewModel(model: model, manager: manager)
    model.codexSnapshot = historySnapshot(provider: .codex, metrics: [week], updatedAt: Date())
    await history.load()
    #expect(history.windows.map(\.metricKey) == [week.id])

    model.codexSnapshot = both
    model.codexError = "Temporary refresh failure"
    await history.load()
    #expect(Set(history.windows.map(\.metricKey)) == [week.id, five.id])
    #expect(history.seriesByWindowID.values.allSatisfy { $0.samples.last?.sampledAt == history.referenceDate })
    history.range = .hour
    #expect(history.loadedRange == .day)
    await history.load()
    #expect(history.loadedRange == .hour)
    #expect(history.seriesByWindowID.values.allSatisfy { $0.samples.last?.sampledAt == history.referenceDate })

    let relaunched = AppModel(userDefaults: defaults, providerAvailabilityResolver: { .none }, historyRecorder: manager,
                              startImmediately: false)
    let offlineHistory = QuotaHistoryViewModel(model: relaunched, manager: manager)
    await offlineHistory.load()
    #expect(Set(offlineHistory.windows.map(\.metricKey)) == [week.id, five.id])

    let legacyReserve = QuotaHistoryWindow(
        id: 99, accountKey: account.id, metricKey: "additional-1-window-10080", title: "gpt-reserve 7 day window",
        firstSeenAt: Date(), lastSeenAt: Date(), latestSample: nil
    )
    #expect(!legacyReserve.isVisible(for: .codex, isConfigured: false, reportedMetrics: nil))
}

@Test
func historyChartBreaksAtConfirmedResetsAndUnlimitedPeriods() {
    let start = Date(timeIntervalSince1970: 1_800_900_000)
    let used = historySample(at: start, usedBasisPoints: 9000, resetsAt: nil, eventKind: .initial)
    let reset = historySample(at: start.addingTimeInterval(60), usedBasisPoints: 0, resetsAt: nil, eventKind: .reset)
    let unlimited = QuotaHistorySample(windowID: 1, sampledAt: start.addingTimeInterval(120), usedBasisPoints: nil,
                                       usedLabel: nil, remainingLabel: "Unlimited", resetsAt: nil,
                                       isUnlimited: true, eventKind: .changed)
    let finite = historySample(at: start.addingTimeInterval(180), usedBasisPoints: 4000, resetsAt: nil, eventKind: .changed)
    let segments = QuotaHistoryChartSegment.segments(from: [used, reset, unlimited, finite])
    #expect(segments.map(\.samples) == [[used], [reset], [finite]])
}

@Test
func historyCalendarBandsFollowLocalMidnightAcrossDaylightSavingTime() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
    let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 12)))
    let end = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 12)))
    let timeline = QuotaHistoryTimeline(start: start, end: end, calendar: calendar)
    #expect(timeline.days.map { calendar.component(.weekday, from: $0.start) } == [7, 1, 2])
    #expect(timeline.days.map(\.duration) == [86400, 23 * 3600, 86400])
    #expect(timeline.fraction(at: timeline.days[0].start) == 0)
    #expect(timeline.fraction(at: timeline.days[2].end) == 1)
    #expect(timeline.ticks(width: 410).first == start)
    #expect(timeline.ticks(width: 410).last == end)
}

@Test
func quotaHistoryChartSmoothingPreservesLongMissingIntervals() {
    let start = Date(timeIntervalSince1970: 1_800_900_000)
    let end = start.addingTimeInterval(2 * 60 * 60)
    let samples = [
        historySample(at: start, usedBasisPoints: 2_000, resetsAt: nil, eventKind: .initial),
        historySample(at: end, usedBasisPoints: 4_000, resetsAt: nil, eventKind: .changed),
    ]

    let smoothed = QuotaHistoryChartSmoother.samples(from: samples)
    #expect(smoothed.count == 3)
    #expect(smoothed[1].isCarriedForward)
    #expect(smoothed[1].usedBasisPoints == 2_000)
    #expect(smoothed[1].sampledAt == end.addingTimeInterval(-5 * 60))
    #expect(smoothed[2].usedBasisPoints == 4_000)
}

@Test
func quotaHistoryChartSmoothingUsesNormalSamplesDirectly() {
    let start = Date(timeIntervalSince1970: 1_801_000_000)
    let samples = [
        historySample(at: start, usedBasisPoints: 2_000, resetsAt: nil, eventKind: .initial),
        historySample(
            at: start.addingTimeInterval(15 * 60),
            usedBasisPoints: 2_500,
            resetsAt: nil,
            eventKind: .changed
        ),
    ]

    #expect(QuotaHistoryChartSmoother.samples(from: samples) == samples)
}

@Test
@MainActor
func quotaHistoryManagerDefaultsEnabledAndPersistsPreference() throws {
    let fixture = try HistoryStoreFixture(name: #function)
    defer { fixture.cleanup() }
    let suiteName = "AgentBarHistoryTests.\(#function).\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let first = QuotaHistoryManager(store: fixture.store, userDefaults: defaults)
    #expect(first.isEnabled)
    first.isEnabled = false

    let second = QuotaHistoryManager(store: fixture.store, userDefaults: defaults)
    #expect(!second.isEnabled)
}

private struct HistoryStoreFixture {
    let directory: URL
    let store: QuotaHistoryStore

    init(name: String) throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "AgentBarHistoryTests-\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = QuotaHistoryStore(databaseURL: directory.appending(path: "history.sqlite3"))
    }

    func account(provider: AgentProviderKind, name: String) -> ConfiguredAgentAccount {
        ConfiguredAgentAccount(
            provider: provider,
            directory: ConfiguredAccountDirectory(path: directory.appending(path: name).path)
        )
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: directory)
    }
}

private func historySnapshot(
    provider: AgentProviderKind,
    accountLabel: String = "history@example.com",
    usedPercent: Double,
    usedLabel: String? = nil,
    remainingLabel: String? = nil,
    updatedAt: Date
) -> AgentQuotaSnapshot {
    historySnapshot(
        provider: provider,
        accountLabel: accountLabel,
        metrics: [
            historyMetric(
                id: "primary",
                usedPercent: usedPercent,
                usedLabel: usedLabel,
                remainingLabel: remainingLabel
            ),
        ],
        updatedAt: updatedAt
    )
}

private func historySnapshot(
    provider: AgentProviderKind,
    accountLabel: String = "history@example.com",
    metrics: [AgentQuotaMetric],
    updatedAt: Date
) -> AgentQuotaSnapshot {
    AgentQuotaSnapshot(
        provider: provider,
        accountLabel: accountLabel,
        planType: "Test",
        modelName: nil,
        sourceSummary: "History test",
        metrics: metrics,
        updatedAt: updatedAt
    )
}

private func historyMetric(
    id: String,
    title: String = "Quota window",
    usedPercent: Double,
    usedLabel: String? = nil,
    remainingLabel: String? = nil,
    resetsAt: Date? = nil
) -> AgentQuotaMetric {
    AgentQuotaMetric(
        id: id,
        title: title,
        usedPercent: usedPercent,
        usedLabel: usedLabel ?? "\(Int(usedPercent.rounded()))% used",
        remainingLabel: remainingLabel ?? "\(Int((100 - usedPercent).rounded()))% left",
        resetsAt: resetsAt
    )
}

private func historySample(
    at sampledAt: Date,
    usedBasisPoints: Int?,
    resetsAt: Date?,
    eventKind: QuotaHistoryEventKind
) -> QuotaHistorySample {
    QuotaHistorySample(
        windowID: 1,
        sampledAt: sampledAt,
        usedBasisPoints: usedBasisPoints,
        usedLabel: nil,
        remainingLabel: nil,
        resetsAt: resetsAt,
        isUnlimited: false,
        eventKind: eventKind
    )
}
