import AgentBarCore
import Foundation
import Testing
@testable import AgentBar

@Test
func codexProHidesMonthlyWindowsInLiveAndCachedSnapshots() throws {
    let week = AgentQuotaMetric.usageWindow(windowMinutes: 10_080, usedPercent: 20, resetsAt: Date())
    let month = AgentQuotaMetric.usageWindow(windowMinutes: 43_200, usedPercent: 90, resetsAt: Date())
    for plan in ["pro", "prolite", "self_serve_business_prolite", "Personal Pro", " PRO "] {
        let snapshot = visibilitySnapshot(plan: plan, metrics: [week, month])
        #expect(snapshot.metrics == [week])
        #expect(snapshot.highlightMetric == week)
        var cached = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any])
        cached["metrics"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode([week, month]))
        let decoded = try JSONDecoder().decode(AgentQuotaSnapshot.self, from: JSONSerialization.data(withJSONObject: cached))
        #expect(decoded.metrics == [week])
    }
    let empty = visibilitySnapshot(plan: "prolite", metrics: [month])
    #expect(empty.metrics.isEmpty)
    #expect(empty.sourceSummary == "No active Codex quota windows")
}

@Test
func monthlyVisibilityDoesNotChangeOtherPlansOrProviders() {
    let month = AgentQuotaMetric.usageWindow(windowMinutes: 43_200, usedPercent: 90, resetsAt: Date())
    for plan in [nil, "free", "plus", "business", "team"] as [String?] {
        #expect(visibilitySnapshot(plan: plan, metrics: [month]).metrics == [month])
    }
    for provider in AgentProviderKind.allCases where provider != .codex {
        #expect(visibilitySnapshot(provider: provider, plan: "pro", metrics: [month]).metrics == [month])
    }
}

@Test
func codexProAlsoHidesStoredMonthlyHistoryWindows() {
    let window = QuotaHistoryWindow(
        id: 1, accountKey: "account", metricKey: "window-43200", title: "30 day window",
        firstSeenAt: Date(), lastSeenAt: Date(), latestSample: nil
    )
    for configured in [true, false] {
        #expect(!window.isVisible(for: .codex, planType: "prolite", isConfigured: configured, reportedMetrics: [window.metricKey]))
        #expect(window.isVisible(for: .codex, planType: "plus", isConfigured: configured, reportedMetrics: [window.metricKey]))
        #expect(window.isVisible(for: .githubCopilot, planType: "pro", isConfigured: configured, reportedMetrics: [window.metricKey]))
    }
}

@Test
func codexProFiltersThirtyDayWindowsReturnedByTheAPI() throws {
    let payload = Data("""
    {"plan_type":"prolite","rate_limit":{
      "primary_window":{"used_percent":90,"limit_window_seconds":2592000,"reset_at":1796000000},
      "secondary_window":{"used_percent":20,"limit_window_seconds":604800,"reset_at":1795500000}
    }}
    """.utf8)
    let snapshot = try CodexQuotaService().decodeSnapshot(from: payload, accountLabel: "account", updatedAt: Date())
    #expect(snapshot.metrics.map(\.id) == ["window-10080"])
}

private func visibilitySnapshot(
    provider: AgentProviderKind = .codex, plan: String?, metrics: [AgentQuotaMetric]
) -> AgentQuotaSnapshot {
    AgentQuotaSnapshot(provider: provider, accountLabel: "account", planType: plan, modelName: nil,
                       sourceSummary: "Test", metrics: metrics, updatedAt: Date())
}
