import SwiftUI

#if canImport(AgentBarCore)
import AgentBarCore
#endif

struct QuotaHistorySidebarView: View {
    @Bindable var viewModel: QuotaHistoryViewModel

    var body: some View {
        accountSidebar
        .confirmationDialog(
            "Delete all history for this account?",
            isPresented: Binding(
                get: { viewModel.pendingDeletion != nil },
                set: { if !$0 { viewModel.pendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: viewModel.pendingDeletion
        ) { preview in
            Button("Delete History", role: .destructive) {
                Task { await viewModel.deleteHistory(for: preview.account) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { preview in
            Text(preview.message)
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
                                        Task { await viewModel.prepareDeletion(for: account) }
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
                    if let account = viewModel.selectedAccount {
                        Task { await viewModel.prepareDeletion(for: account) }
                    }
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

            Text(viewModel.accountLabel(for: account))
                .font(.body)
                .lineLimit(1)
                .truncationMode(.middle)

            if !viewModel.isConfigured(account) {
                Image(systemName: "pause.circle")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .help("Sampling stopped")
                    .accessibilityLabel("Sampling stopped")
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
                                        window: window,
                                        series: viewModel.seriesByWindowID[window.id] ?? .empty,
                                        isCurrent: viewModel.isCurrent(window),
                                        chartHeight: min(320, max(180, geometry.size.height * 0.3)),
                                        range: viewModel.loadedRange,
                                        referenceDate: viewModel.referenceDate,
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
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text(viewModel.accountLabel(for: account))
                            .font(.title3.weight(.bold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .layoutPriority(1)

                        if let plan = account.provider.displayPlanLabel(account.planType) {
                            Text(plan)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
                        }
                    }

                    Text(viewModel.isConfigured(account) ? account.provider.title : "Sampling stopped · History retained")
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
}
