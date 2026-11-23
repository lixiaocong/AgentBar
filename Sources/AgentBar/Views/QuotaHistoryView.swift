import SwiftUI

#if canImport(AgentBarCore)
import AgentBarCore
#endif

struct QuotaHistorySidebarView: View {
    @Bindable var viewModel: QuotaHistoryViewModel
    @State private var accountToDelete: QuotaHistoryAccount?

    var body: some View {
        accountSidebar
        .confirmationDialog(
            "Delete account history?",
            isPresented: Binding(
                get: { accountToDelete != nil },
                set: { if !$0 { accountToDelete = nil } }
            ),
            titleVisibility: .visible,
            presenting: accountToDelete
        ) { account in
            Button("Delete History", role: .destructive) {
                Task { await viewModel.deleteHistory(for: account) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { account in
            Text("Delete all quota history for \(account.displayLabel)? This cannot be undone. The account will remain signed in. If it is still configured, future refreshes will start recording new history.")
        }
        .alert("Unable to Delete History", isPresented: Binding(
            get: { viewModel.deletionError != nil },
            set: { if !$0 { viewModel.deletionError = nil } }
        )) {
            Button("OK") { viewModel.deletionError = nil }
        } message: {
            Text(viewModel.deletionError ?? "")
        }
    }

    private var accountSidebar: some View {
        List(selection: $viewModel.selectedAccountKey) {
            ForEach(AgentProviderKind.allCases) { provider in
                let providerAccounts = viewModel.accounts.filter { $0.provider == provider }
                if !providerAccounts.isEmpty {
                    Section(provider.title) {
                        ForEach(providerAccounts) { account in
                            accountRow(account)
                                .tag(account.accountKey)
                                .contextMenu {
                                    Button("Delete Account History...", role: .destructive) {
                                        accountToDelete = account
                                    }
                                    .disabled(viewModel.isDeleting)
                                }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Text("Recorded while AgentBar is running")
                Spacer(minLength: 4)
                Button {
                    accountToDelete = viewModel.selectedAccount
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Delete selected account history")
                .accessibilityLabel("Delete selected account history")
                .disabled(viewModel.selectedAccount == nil || viewModel.isDeleting)
            }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.bar)
        }
    }

    private func accountRow(_ account: QuotaHistoryAccount) -> some View {
        HStack(spacing: 8) {
            Image(account.provider.historyAssetName)
                .resizable()
                .scaledToFit()
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)

            Text(account.displayLabel)
                .font(.body)
                .lineLimit(1)
                .truncationMode(.middle)

            if !viewModel.isConfigured(account) {
                Image(systemName: "minus.circle")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Removed account")
            }
        }
    }
}

struct QuotaHistoryDetailView: View {
    let manager: QuotaHistoryManager

    @Bindable var viewModel: QuotaHistoryViewModel

    var body: some View {
        historyDetail
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: viewModel.query) {
                manager.start()
                await viewModel.load()
            }
    }

    @ViewBuilder
    private var historyDetail: some View {
        if let account = viewModel.selectedAccount {
            VStack(alignment: .leading, spacing: 0) {
                detailHeader(account: account)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)

                Divider()

                if let errorMessage = viewModel.errorMessage {
                    ContentUnavailableView(
                        "History Unavailable",
                        systemImage: "exclamationmark.triangle",
                        description: Text(errorMessage)
                    )
                } else if viewModel.isLoading && viewModel.windows.isEmpty {
                    ProgressView("Loading quota history...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if viewModel.windows.isEmpty {
                    ContentUnavailableView(
                        "No Quota History",
                        systemImage: "chart.xyaxis.line",
                        description: Text("History begins after the next successful quota refresh.")
                    )
                } else {
                    GeometryReader { geometry in
                        let width = geometry.size.width - 32
                        let count = max(1, min(viewModel.windows.count, Int((width + 16) / (420 + 16))))
                        let columns = Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top), count: count)
                        ScrollView {
                            LazyVGrid(columns: columns, spacing: 16) {
                                ForEach(viewModel.windows) { window in
                                    QuotaHistoryChartCard(
                                        tint: account.provider.historyTint,
                                        window: window,
                                        series: viewModel.seriesByWindowID[window.id] ?? .empty,
                                        isCurrent: viewModel.isCurrent(window),
                                        chartHeight: min(320, max(180, geometry.size.height * 0.3)),
                                        workingHours: viewModel.workingHours
                                    )
                                    .transaction { $0.animation = nil }
                                }
                            }
                            .padding(16)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if viewModel.isLoading {
                            ProgressView()
                                .controlSize(.small)
                                .padding(12)
                        }
                    }
                }
            }
        } else {
            ContentUnavailableView(
                "No History Yet",
                systemImage: "chart.xyaxis.line",
                description: Text("AgentBar will record the first sample after a successful quota refresh.")
            )
        }
    }

    private func detailHeader(account: QuotaHistoryAccount) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(account.provider.historyAssetName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 30, height: 30)
                    .padding(6)
                    .background(account.provider.historyTint.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text(account.displayLabel)
                            .font(.title3.weight(.bold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .layoutPriority(1)

                        if let planType = account.planType, !planType.isEmpty {
                            Text(planType)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(account.provider.historyTint)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(account.provider.historyTint.opacity(0.10), in: Capsule())
                        }
                    }

                    Text(viewModel.isConfigured(account) ? account.provider.title : "Removed account - history retained")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }

            HStack {
                Spacer(minLength: 0)

                Picker("Range", selection: $viewModel.range) {
                    ForEach(QuotaHistoryRange.allCases) { range in
                        Text(range.title).tag(range)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 360)
            }
        }
    }
}

private extension AgentProviderKind {
    var historyAssetName: String {
        switch self {
        case .codex: return "ProviderLogoCodex"
        case .githubCopilot: return "ProviderLogoCopilot"
        case .gemini: return "ProviderLogoGemini"
        case .claude: return "ProviderLogoClaude"
        case .zai: return "ProviderLogoZAI"
        case .junie: return "ProviderLogoJunie"
        }
    }

    var historyTint: Color {
        switch self {
        case .codex: return .orange
        case .githubCopilot: return .green
        case .gemini: return .purple
        case .claude: return .orange
        case .zai: return .blue
        case .junie: return .green
        }
    }
}
