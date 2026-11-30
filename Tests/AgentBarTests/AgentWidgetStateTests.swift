@testable import AgentBarCore
import Foundation
import Testing

@Test
func widgetStateDefaultsToNineToFiveForOlderSnapshots() throws {
    let json = Data("{\"generatedAt\":0,\"providers\":[]}".utf8)
    let state = try JSONDecoder().decode(AgentWidgetState.self, from: json)
    #expect(state.workingHours == .default)
}

@Test
func widgetStatePreservesConfiguredWorkingHours() throws {
    let state = AgentWidgetState(
        generatedAt: Date(timeIntervalSince1970: 1_700_000_000), providers: [],
        workingHours: .init(weeklyHours: [[9, 10], [11], [], [14], [9, 16], [12, 13], [23]])
    )
    let encoded = try JSONEncoder().encode(state)
    #expect(try JSONDecoder().decode(AgentWidgetState.self, from: encoded) == state)
}

@Test
func widgetStateMigratesLegacyWorkingHourRange() throws {
    let json = Data("""
    {"generatedAt":0,"providers":[],"workingHours":{"startHour":10,"endHour":19}}
    """.utf8)
    let state = try JSONDecoder().decode(AgentWidgetState.self, from: json)
    #expect(state.workingHours.hours(on: .monday) == Array(10..<19))
    #expect(state.workingHours.hours(on: .saturday).isEmpty)
}

@Test
func widgetProviderStateDecodesLegacyCacheWithoutExplicitID() throws {
    let json = """
    {
      "provider": "codex",
      "snapshot": null,
      "errorMessage": null,
      "isAvailable": true,
      "accountCount": 2
    }
    """

    let decoder = JSONDecoder()
    let state = try decoder.decode(AgentWidgetProviderState.self, from: Data(json.utf8))

    #expect(state.id == "codex")
    #expect(state.provider == .codex)
    #expect(state.isAvailable)
}

@Test
func widgetStateKeepsDuplicateProviderOrderStable() {
    let state = AgentWidgetState(
        generatedAt: Date(timeIntervalSince1970: 1_700_000_000),
        providers: [
            AgentWidgetProviderState(
                id: "copilot-1",
                provider: .githubCopilot,
                snapshot: nil,
                errorMessage: nil,
                isAvailable: true
            ),
            AgentWidgetProviderState(
                id: "codex-2",
                provider: .codex,
                snapshot: nil,
                errorMessage: nil,
                isAvailable: true
            ),
            AgentWidgetProviderState(
                id: "codex-1",
                provider: .codex,
                snapshot: nil,
                errorMessage: nil,
                isAvailable: true
            ),
        ]
    )

    #expect(state.sortedProviders.map(\.id) == ["codex-2", "codex-1", "copilot-1"])
}

@Test
func widgetStateStoreChoosesNewestGeneratedState() {
    let olderState = AgentWidgetState(
        generatedAt: Date(timeIntervalSince1970: 1_700_000_000),
        providers: [
            AgentWidgetProviderState(
                id: "old-codex",
                provider: .codex,
                snapshot: nil,
                errorMessage: nil,
                isAvailable: true
            ),
        ]
    )
    let newerState = AgentWidgetState(
        generatedAt: Date(timeIntervalSince1970: 1_700_000_600),
        providers: [
            AgentWidgetProviderState(
                id: "new-codex",
                provider: .codex,
                snapshot: nil,
                errorMessage: nil,
                isAvailable: true
            ),
        ]
    )

    let selectedState = AgentWidgetStateStore.newestState(in: [olderState, newerState])

    #expect(selectedState?.providers.map(\.id) == ["new-codex"])
}

@Test
func widgetStateStoreNeverWritesIntoWidgetSandboxContainer() {
    let writeURLs = AgentWidgetStateStore.writeSnapshotURLs(fileManager: .default)

    #expect(!writeURLs.isEmpty)
    #expect(!writeURLs.contains { $0.path.contains("/Library/Containers/") })
    #expect(!writeURLs.contains { $0.path.contains("/Library/Group Containers/") })
    #expect(writeURLs.contains {
        $0.path.hasSuffix("/Library/Application Support/AgentBar/widget-state.json")
    })
}
