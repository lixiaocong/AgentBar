import Foundation

public enum AgentProviderKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case codex
    case githubCopilot
    case gemini
    case claude
    case zai
    case junie

    public var id: String { rawValue }

    /// Keep the provider's raw plan type for quota rules and history storage.
    public func displayPlanLabel(_ planType: String?, alongside spaceLabel: String? = nil) -> String? {
        guard let plan = planType?.trimmingCharacters(in: .whitespacesAndNewlines),
              !plan.isEmpty else { return nil }
        guard self == .codex else { return plan }

        let label = CodexQuotaService.displaySpaceLabel(rawSpaceLabel: nil, planType: plan) ?? plan
        let normalizedLabel = label.lowercased()
        let space = spaceLabel?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if space == normalizedLabel || space.hasSuffix(" · " + normalizedLabel) {
            return nil
        }
        return label
    }

    public static func fromStoredValue(_ rawValue: String?) -> Self {
        switch rawValue {
        case AgentProviderKind.githubCopilot.rawValue:
            return .githubCopilot
        case AgentProviderKind.gemini.rawValue:
            return .gemini
        case AgentProviderKind.claude.rawValue:
            return .claude
        case AgentProviderKind.zai.rawValue, "z.ai", "zAI", "glm", "zhipu":
            return .zai
        case AgentProviderKind.junie.rawValue:
            return .junie
        case AgentProviderKind.codex.rawValue, "codexCloudAPI", "localCodex", "openAIAdminAPI":
            return .codex
        default:
            return .codex
        }
    }

    public var title: String {
        switch self {
        case .codex:
            return "Codex"
        case .githubCopilot:
            return "GitHub Copilot"
        case .gemini:
            return "Gemini"
        case .claude:
            return "Claude"
        case .zai:
            return "Z.ai"
        case .junie:
            return "Junie"
        }
    }

    public var subtitle: String {
        switch self {
        case .codex:
            return "Reads Codex usage windows and banked reset credits shown by ChatGPT."
        case .githubCopilot:
            return "Tracks monthly GitHub Copilot premium-request usage for one personal account."
        case .gemini:
            return "Tracks per-model request quota for Gemini Code Assist (shared with Antigravity IDE)."
        case .claude:
            return "Tracks Claude Code session and weekly usage windows, including per-model limits."
        case .zai:
            return "Tracks GLM Coding Plan quota windows from Z.ai's usage monitor API."
        case .junie:
            return "Tracks the Junie by JetBrains account linked with an AgentBar-owned Junie API token."
        }
    }

    public var menuBarTitlePrefix: String {
        switch self {
        case .codex:
            return "Codex"
        case .githubCopilot:
            return "Copilot"
        case .gemini:
            return "Gemini"
        case .claude:
            return "Claude"
        case .zai:
            return "Z.ai"
        case .junie:
            return "Junie"
        }
    }

    public var menuBarShortPrefix: String {
        switch self {
        case .codex:
            return "C"
        case .githubCopilot:
            return "P"
        case .gemini:
            return "G"
        case .claude:
            return "Cl"
        case .zai:
            return "Z"
        case .junie:
            return "J"
        }
    }

    public var refreshInterval: Duration {
        switch self {
        case .codex:
            return .seconds(20)
        case .githubCopilot:
            return .seconds(60)
        case .gemini:
            return .seconds(30)
        case .claude:
            return .seconds(30)
        case .zai:
            return .seconds(30)
        case .junie:
            return .seconds(60)
        }
    }
}

public struct AgentProviderAvailability: Sendable, Equatable {
    public var codex: Bool
    public var githubCopilot: Bool
    public var gemini: Bool
    public var claude: Bool
    public var zai: Bool
    public var junie: Bool

    public init(codex: Bool, githubCopilot: Bool, gemini: Bool, claude: Bool, zai: Bool = false, junie: Bool = false) {
        self.codex = codex
        self.githubCopilot = githubCopilot
        self.gemini = gemini
        self.claude = claude
        self.zai = zai
        self.junie = junie
    }

    public static let none = AgentProviderAvailability(codex: false, githubCopilot: false, gemini: false, claude: false, zai: false, junie: false)
    public static let all = AgentProviderAvailability(codex: true, githubCopilot: true, gemini: true, claude: true, zai: true, junie: true)

    public var availableProviders: [AgentProviderKind] {
        AgentProviderKind.allCases.filter(isAvailable)
    }

    public func isAvailable(_ provider: AgentProviderKind) -> Bool {
        switch provider {
        case .codex:
            return codex
        case .githubCopilot:
            return githubCopilot
        case .gemini:
            return gemini
        case .claude:
            return claude
        case .zai:
            return zai
        case .junie:
            return junie
        }
    }
}

public struct ConfiguredAgentAccount: Identifiable, Equatable, Sendable {
    public let provider: AgentProviderKind
    public let directory: ConfiguredAccountDirectory

    public init(provider: AgentProviderKind, directory: ConfiguredAccountDirectory) {
        self.provider = provider
        self.directory = directory
    }

    public var id: String {
        "\(provider.rawValue)::\(directory.path)"
    }

    public var displayPath: String {
        directory.displayPath
    }
}

public struct AgentAccountStatus: Identifiable, Equatable, Sendable {
    public let account: ConfiguredAgentAccount
    public let accountLabel: String?
    public let snapshot: AgentQuotaSnapshot?
    public let errorMessage: String?
    public let credentialsDetected: Bool

    public init(
        account: ConfiguredAgentAccount,
        accountLabel: String? = nil,
        snapshot: AgentQuotaSnapshot?,
        errorMessage: String?,
        credentialsDetected: Bool
    ) {
        self.account = account
        self.accountLabel = accountLabel
        self.snapshot = snapshot
        self.errorMessage = errorMessage
        self.credentialsDetected = credentialsDetected
    }

    public var id: String { account.id }
    public var provider: AgentProviderKind { account.provider }
    public var displayPath: String { account.displayPath }
    public var displayLabel: String? { snapshot?.accountLabel ?? accountLabel }

    public var shouldDisplayInMenu: Bool {
        credentialsDetected || snapshot != nil || errorMessage != nil
    }
}

public struct AgentQuotaSnapshot: Codable, Sendable, Equatable {
    public let provider: AgentProviderKind
    public let accountLabel: String
    public let spaceLabel: String?
    public let planType: String?
    public let modelName: String?
    public let sourceSummary: String
    public let metrics: [AgentQuotaMetric]
    public let updatedAt: Date
    public let resetCredits: AgentQuotaResetCredits?

    public init(
        provider: AgentProviderKind,
        accountLabel: String,
        spaceLabel: String? = nil,
        planType: String?,
        modelName: String?,
        sourceSummary: String,
        metrics: [AgentQuotaMetric],
        updatedAt: Date,
        resetCredits: AgentQuotaResetCredits? = nil
    ) {
        self.provider = provider
        self.accountLabel = accountLabel
        self.spaceLabel = spaceLabel
        self.planType = planType
        self.modelName = modelName
        self.metrics = provider == .codex
            ? metrics.filter { !AgentQuotaMetric.isHiddenCodexWindow(id: $0.id, title: $0.title, planType: planType) }
            : metrics
        self.sourceSummary = !metrics.isEmpty && self.metrics.isEmpty ? "No active Codex quota windows" : sourceSummary
        self.updatedAt = updatedAt
        self.resetCredits = resetCredits
    }

    public init(from decoder: Decoder) throws {
        // Apply current visibility rules to older widget snapshots as well.
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            provider: fields.decode(AgentProviderKind.self, forKey: .provider),
            accountLabel: fields.decode(String.self, forKey: .accountLabel),
            spaceLabel: fields.decodeIfPresent(String.self, forKey: .spaceLabel),
            planType: fields.decodeIfPresent(String.self, forKey: .planType),
            modelName: fields.decodeIfPresent(String.self, forKey: .modelName),
            sourceSummary: fields.decode(String.self, forKey: .sourceSummary),
            metrics: fields.decode([AgentQuotaMetric].self, forKey: .metrics),
            updatedAt: fields.decode(Date.self, forKey: .updatedAt),
            resetCredits: fields.decodeIfPresent(AgentQuotaResetCredits.self, forKey: .resetCredits)
        )
    }

    public var planBadge: String? {
        provider.displayPlanLabel(planType, alongside: spaceLabel)
    }

    public var highlightMetric: AgentQuotaMetric? {
        metrics.filter(\.participatesInOverallQuotaStatus).max { lhs, rhs in
            lhs.usedPercent < rhs.usedPercent
        }
    }
}

public struct AgentQuotaResetCredits: Codable, Sendable, Equatable {
    public let availableCount: Int
    public let credits: [AgentQuotaResetCredit]

    public init(
        availableCount: Int,
        credits: [AgentQuotaResetCredit] = []
    ) {
        self.availableCount = max(0, availableCount)
        self.credits = credits
    }

    public var visibleAvailableCount: Int {
        max(availableCount, availableCredits.count)
    }

    public var hasAvailableCredits: Bool {
        visibleAvailableCount > 0
    }

    public var availableCredits: [AgentQuotaResetCredit] {
        credits
            .filter(\.isAvailable)
            .sorted { lhs, rhs in
                switch (lhs.expiresAt, rhs.expiresAt) {
                case let (left?, right?):
                    return left < right
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    return lhs.idSuffix < rhs.idSuffix
                }
            }
    }

    public var nextExpiringCredit: AgentQuotaResetCredit? {
        availableCredits.first
    }
}

public struct AgentQuotaResetCredit: Codable, Sendable, Equatable, Identifiable {
    public let idSuffix: String
    public let status: String
    public let resetType: String
    public let expiresAt: Date?
    public let grantedAt: Date?
    public let redeemedAt: Date?
    public let redeemStartedAt: Date?

    public init(
        idSuffix: String,
        status: String,
        resetType: String,
        expiresAt: Date?,
        grantedAt: Date? = nil,
        redeemedAt: Date? = nil,
        redeemStartedAt: Date? = nil
    ) {
        self.idSuffix = idSuffix
        self.status = status
        self.resetType = resetType
        self.expiresAt = expiresAt
        self.grantedAt = grantedAt
        self.redeemedAt = redeemedAt
        self.redeemStartedAt = redeemStartedAt
    }

    public var id: String {
        let expiration = expiresAt.map { String(Int($0.timeIntervalSince1970)) } ?? "unknown"
        return "\(idSuffix)-\(expiration)"
    }

    public var isAvailable: Bool {
        status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "available"
    }
}

public struct AgentQuotaMetric: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let usedPercent: Double
    public let usedLabel: String
    public let remainingLabel: String
    public let resetsAt: Date?

    public init(
        id: String,
        title: String,
        usedPercent: Double,
        usedLabel: String,
        remainingLabel: String,
        resetsAt: Date?
    ) {
        self.id = id
        self.title = title
        self.usedPercent = usedPercent
        self.usedLabel = usedLabel
        self.remainingLabel = remainingLabel
        self.resetsAt = resetsAt
    }

    public var remainingPercent: Double {
        max(0, 100 - usedPercent)
    }

    public var percentText: String {
        "\(Int(remainingPercent.rounded()))%"
    }

    public var participatesInOverallQuotaStatus: Bool {
        !Self.isGPTReserve(title)
    }

    public static func isWeeklyCodexReserve(id: String, title: String) -> Bool {
        isGPTReserve(title) && AgentQuotaWindowDuration.seconds(metricID: id, title: title) == 7 * 86_400
    }

    public static func isHiddenCodexWindow(id: String, title: String, planType: String?) -> Bool {
        if isWeeklyCodexReserve(id: id, title: title) { return true }
        let planWords = (planType ?? "").lowercased().split { !$0.isLetter && !$0.isNumber }
        let isPro = planWords.contains("pro") || planWords.contains("prolite")
        return isPro && AgentQuotaWindowDuration.seconds(metricID: id, title: title) == 30 * 86_400
    }

    private static func isGPTReserve(_ title: String) -> Bool {
        let words = title.lowercased().split { character in
            !character.isLetter && !character.isNumber
        }
        return words.prefix(2).elementsEqual(["gpt", "reserve"])
    }

    public static func usageWindow(
        windowMinutes: Int,
        usedPercent: Double,
        resetsAt: Date
    ) -> AgentQuotaMetric {
        AgentQuotaMetric(
            id: "window-\(windowMinutes)",
            title: windowTitle(for: windowMinutes),
            usedPercent: usedPercent,
            usedLabel: "\(Int(usedPercent.rounded()))% used",
            remainingLabel: "\(Int(max(0, 100 - usedPercent).rounded()))% left",
            resetsAt: resetsAt
        )
    }

    public static func cappedUsage(
        id: String,
        title: String,
        used: Int,
        limit: Int,
        resetsAt: Date
    ) -> AgentQuotaMetric {
        let cappedLimit = max(limit, 1)
        let percent = min((Double(used) / Double(cappedLimit)) * 100, 100)

        return AgentQuotaMetric(
            id: id,
            title: title,
            usedPercent: percent,
            usedLabel: "\(used)/\(limit) used",
            remainingLabel: "\(max(0, limit - used)) left",
            resetsAt: resetsAt
        )
    }

    private static func windowTitle(for windowMinutes: Int) -> String {
        switch windowMinutes {
        case 60:
            return "1 hour window"
        case 300:
            return "5 hour window"
        case 1_440:
            return "24 hour window"
        case 10_080:
            return "7 day window"
        default:
            if windowMinutes % 1_440 == 0 {
                return "\(windowMinutes / 1_440) day window"
            }

            return "\(windowMinutes) minute window"
        }
    }
}

public struct AgentQuotaMetricAggregate: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let accountCount: Int
    public let remainingPercent: Double
    public let isUnlimited: Bool
    public let resetsAt: Date?

    public init(
        id: String,
        title: String,
        accountCount: Int,
        remainingPercent: Double,
        isUnlimited: Bool,
        resetsAt: Date?
    ) {
        self.id = id
        self.title = title
        self.accountCount = accountCount
        self.remainingPercent = remainingPercent
        self.isUnlimited = isUnlimited
        self.resetsAt = resetsAt
    }

    public var displayValue: String {
        if isUnlimited { return "Unlimited" }

        let roundedToInteger = remainingPercent.rounded()
        if abs(remainingPercent - roundedToInteger) < 0.005 {
            return "\(Int(roundedToInteger))%"
        }

        return String(format: "%.2f%%", remainingPercent)
    }
}

public enum AgentQuotaMetricAggregation {
    /// Returns aggregate quota percentages only when every loaded account
    /// exposes the same metric ID and title. Missing data is not treated as zero.
    public static func completeAggregates(
        for snapshots: [AgentQuotaSnapshot]
    ) -> [AgentQuotaMetricAggregate] {
        guard snapshots.count > 1,
              let firstSnapshot = snapshots.first else {
            return []
        }

        return firstSnapshot.metrics.compactMap { firstMetric in
            guard firstMetric.participatesInOverallQuotaStatus else {
                return nil
            }

            let normalizedTitle = normalizeTitle(firstMetric.title)
            let matchingMetrics = snapshots.compactMap { snapshot in
                snapshot.metrics.first { metric in
                    metric.id == firstMetric.id && normalizeTitle(metric.title) == normalizedTitle
                }
            }

            guard matchingMetrics.count == snapshots.count else {
                return nil
            }

            let isUnlimited = matchingMetrics.contains(where: isUnlimitedMetric)
            let summedRemainingPercent = matchingMetrics.reduce(0) { total, metric in
                total + min(max(metric.remainingPercent, 0), 100)
            }
            let remainingPercent = summedRemainingPercent / Double(snapshots.count)
            let resetsAt = matchingMetrics.compactMap(\.resetsAt).min()

            return AgentQuotaMetricAggregate(
                id: firstMetric.id,
                title: firstMetric.title,
                accountCount: snapshots.count,
                remainingPercent: remainingPercent,
                isUnlimited: isUnlimited,
                resetsAt: resetsAt
            )
        }
    }

    private static func normalizeTitle(_ title: String) -> String {
        title
            .split(whereSeparator: \Character.isWhitespace)
            .joined(separator: " ")
            .lowercased()
    }

    private static func isUnlimitedMetric(_ metric: AgentQuotaMetric) -> Bool {
        metric.remainingLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            .localizedCaseInsensitiveCompare("Unlimited") == .orderedSame ||
            metric.usedLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            .localizedCaseInsensitiveCompare("Unlimited") == .orderedSame
    }
}
