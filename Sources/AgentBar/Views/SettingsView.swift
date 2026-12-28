import AppKit
import SwiftUI

#if canImport(AgentBarCore)
import AgentBarCore
#endif

struct SettingsView: View {
    let model: AppModel
    let historyManager: QuotaHistoryManager
    let openHistoryAction: () -> Void
    @State private var isAddingJunieToken = false
    @State private var isAddingZAICredential = false
    @State private var isClearingHistory = false
    @State private var isConfirmingHistoryRebuild = false

    init(
        model: AppModel,
        historyManager: QuotaHistoryManager = .shared,
        openHistoryAction: @escaping () -> Void = {}
    ) {
        self.model = model
        self.historyManager = historyManager
        self.openHistoryAction = openHistoryAction
    }

    var body: some View {
        @Bindable var model = model
        @Bindable var historyManager = historyManager

        List {
            Text("Settings")
                .font(.title2.weight(.semibold))
                .listRowSeparator(.hidden)

            LaunchAtLoginSettings()
                .listRowSeparator(.hidden)

            GroupBox("Menu Bar") {
                VStack(alignment: .leading, spacing: 10) {
                    Stepper(
                        value: $model.menuBarMaxDisplayedAccounts,
                        in: AppModel.minimumMenuBarMaxDisplayedAccounts ... AppModel.maximumMenuBarMaxDisplayedAccounts
                    ) {
                        LabeledContent(
                            "Menu bar accounts",
                            value: "\(model.menuBarMaxDisplayedAccounts)"
                        )
                    }

                    if model.hasExplicitMenuBarAccountSelection {
                        Button("Use First Accounts Automatically") {
                            model.resetMenuBarAccountSelection()
                        }
                    }

                    Stepper(
                        value: $model.refreshIntervalSeconds,
                        in: AppModel.minimumRefreshIntervalSeconds ... AppModel.maximumRefreshIntervalSeconds,
                        step: AppModel.refreshIntervalStepSeconds
                    ) {
                        LabeledContent("Update interval", value: "\(model.refreshIntervalSeconds) seconds")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }
            .listRowSeparator(.hidden)

            GroupBox("Working Hours") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Rectangle().fill(Color.accentColor).frame(width: 10, height: 10)
                        Text("Working")
                        Rectangle().fill(Color.primary.opacity(0.08)).frame(width: 10, height: 10)
                        Text("Off")
                        Spacer()
                        Text("\(model.workingHours.selectedHourCount) h / week")
                            .monospacedDigit()
                        Button {
                            model.workingHours = .default
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                        }
                        .help("Restore Monday - Friday, 09:00 - 17:00")
                        .accessibilityLabel("Restore default working hours")
                        Button {
                            model.workingHours = .init(hours: [])
                        } label: {
                            Image(systemName: "eraser")
                        }
                        .help("Clear all working hours")
                        .accessibilityLabel("Clear all working hours")
                    }
                    .font(.caption)
                    .controlSize(.small)

                    WorkingHoursGrid(schedule: $model.workingHours)
                        .frame(height: WorkingHoursGridView.preferredHeight)

                    LabeledContent("Time zone", value: TimeZone.autoupdatingCurrent.identifier)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Divider()
                    HolidaySettingsView(holidays: model.holidays)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }
            .listRowSeparator(.hidden)

            GroupBox("History") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Record quota history", isOn: $historyManager.isEnabled)

                    LabeledContent("Sampling", value: "Every 15 minutes + changes")
                        .font(.caption)

                    LabeledContent("Samples", value: historyManager.stats.sampleCount.formatted())
                        .font(.caption)

                    LabeledContent("Oldest sample", value: oldestHistorySampleText)
                        .font(.caption)

                    LabeledContent("Database size", value: historyDatabaseSizeText)
                        .font(.caption)

                    if let error = historyManager.lastError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)

                        Button("Rebuild History Database...") {
                            isConfirmingHistoryRebuild = true
                        }
                        .disabled(historyManager.isMaintaining)
                    }

                    HStack(spacing: 10) {
                        Button("Open History...") {
                            openHistoryAction()
                        }

                        Button("Clear History...") {
                            isClearingHistory = true
                        }
                        .disabled(historyManager.stats.sampleCount == 0 || historyManager.isMaintaining)

                        if historyManager.isMaintaining {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }
            .listRowSeparator(.hidden)

            ForEach(model.providerOrder) { provider in
                providerSettingsSection(provider)
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .sheet(isPresented: $isAddingJunieToken) {
            AddJunieTokenSheet(model: model)
        }
        .sheet(isPresented: $isAddingZAICredential) {
            AddZAICodingPlanCredentialSheet(model: model)
        }
        .sheet(isPresented: $isClearingHistory) {
            QuotaHistoryCleanupSheet(manager: historyManager)
        }
        .confirmationDialog(
            "Rebuild History Database?",
            isPresented: $isConfirmingHistoryRebuild
        ) {
            Button("Rebuild Database", role: .destructive) {
                Task { await historyManager.rebuildDatabase() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently removes all quota history and creates a new database.")
        }
        .onAppear {
            historyManager.start()
            historyManager.refreshStats()
        }
    }

    @ViewBuilder
    private func providerSettingsSection(_ provider: AgentProviderKind) -> some View {
        let statuses = model.accountStatuses(for: provider)
        let hasConfiguredAccounts = !statuses.isEmpty

        Section(groupTitle(for: provider)) {
            ForEach(statuses) { status in
                accountRow(status, canReorder: statuses.count > 1)
                    .listRowSeparator(.hidden)
                    .moveDisabled(statuses.count < 2)
            }
            .onMove { source, destination in
                model.moveAccounts(for: provider, fromOffsets: source, toOffset: destination)
            }

            VStack(alignment: .leading, spacing: 10) {
                if model.supportsBrowserSignIn(for: provider) {
                    HStack(spacing: 8) {
                        Button(signInButtonTitle(for: provider, hasConfiguredAccounts: hasConfiguredAccounts)) {
                            model.signInWithBrowser(
                                for: provider,
                                forceAccountSelection: provider == .codex || hasConfiguredAccounts
                            )
                        }
                        .disabled(model.isLoginInProgress(for: provider))

                        Button {
                            model.copyBrowserSignInURL(
                                for: provider,
                                forceAccountSelection: provider == .codex || hasConfiguredAccounts
                            )
                        } label: {
                            Label("Copy URL", systemImage: "doc.on.doc")
                        }
                        .disabled(!model.canCopyBrowserSignInURL(for: provider))
                        .help("Copy the sign-in URL without opening the default browser")

                        if model.isLoginInProgress(for: provider) {
                            Button("Cancel", role: .cancel) {
                                model.cancelBrowserSignIn(for: provider)
                            }
                        }
                    }

                    if let message = model.loginMessage(for: provider) {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let error = model.loginError(for: provider) {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if provider == .junie {
                    Button(hasConfiguredAccounts ? "Add Another Junie Token..." : "Add Junie Token...") {
                        isAddingJunieToken = true
                    }
                } else if provider == .zai {
                    Button(hasConfiguredAccounts ? "Add Another Coding Plan..." : "Add Coding Plan...") {
                        isAddingZAICredential = true
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
            .listRowSeparator(.hidden)
        }
    }

    @ViewBuilder
    private func accountRow(_ status: AgentAccountStatus, canReorder: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let label = status.displayLabel {
                    NonHyphenatingLabel(label)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    Text(status.displayPath)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                if canReorder {
                    Image(systemName: "line.3.horizontal")
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .help("Drag to reorder account")
                        .accessibilityLabel("Reorder \(status.displayLabel ?? status.displayPath)")
                }
            }

            if let snapshot = status.snapshot {
                if let context = accountContext(for: status, snapshot: snapshot) {
                    LabeledContent(context.label, value: context.value)
                        .font(.caption)
                }
            } else if let error = status.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Toggle(
                    "Menu Bar",
                    isOn: Binding(
                        get: { model.isAccountShownInMenuBar(status.account) },
                        set: { model.setAccount(status.account, shownInMenuBar: $0) }
                    )
                )
                .toggleStyle(.checkbox)

                if status.provider == .codex, status.errorMessage != nil {
                    Button(model.isCodexReconnectInProgress(status.account) ? "Reconnecting…" : "Reconnect") {
                        model.reconnectCodexAccount(status.account)
                    }
                    .disabled(model.isCodexReconnectInProgress(status.account))
                }

                Button("Stop Sampling") {
                    model.removeConfiguredAccount(status.account)
                }
                .help("Hide this account and stop refreshing its quota. Keep its sign-in and history.")
            }
            .font(.caption)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        }
        .contentShape(Rectangle())
    }

    private func accountContext(
        for status: AgentAccountStatus,
        snapshot: AgentQuotaSnapshot
    ) -> (label: String, value: String)? {
        if status.provider == .codex,
           let workspace = trimmedSettingValue(snapshot.spaceLabel) {
            return ("Workspace", workspace)
        }

        if let plan = snapshot.planBadge {
            return ("Plan", plan)
        }

        return nil
    }

    private func trimmedSettingValue(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }

        return trimmed
    }

    private func groupTitle(for provider: AgentProviderKind) -> String {
        switch provider {
        case .codex:
            return "Codex"
        case .githubCopilot:
            return "GitHub Copilot"
        case .gemini:
            return "Gemini Code Assist"
        case .claude:
            return "Claude Code"
        case .zai:
            return "Z.ai Coding Plan"
        case .junie:
            return "Junie"
        }
    }

    private func signInButtonTitle(for provider: AgentProviderKind, hasConfiguredAccounts: Bool) -> String {
        guard !model.isLoginInProgress(for: provider) else {
            return "Signing In…"
        }

        return hasConfiguredAccounts ? "Add Another Account…" : "Sign In with Browser…"
    }

    private var oldestHistorySampleText: String {
        guard let oldest = historyManager.stats.oldestSampleAt else { return "None" }
        return oldest.formatted(date: .abbreviated, time: .shortened)
    }

    private var historyDatabaseSizeText: String {
        ByteCountFormatter.string(
            fromByteCount: historyManager.stats.databaseSizeBytes,
            countStyle: .file
        )
    }

}

private struct QuotaHistoryCleanupSheet: View {
    let manager: QuotaHistoryManager

    @Environment(\.dismiss) private var dismiss
    @State private var daysText = "90"
    @State private var isConfirmingOlderDeletion = false
    @State private var isConfirmingAllDeletion = false
    @State private var errorMessage: String?

    private var days: Int? {
        guard let value = Int(daysText), value > 0 else { return nil }
        return value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Clear Quota History")
                .font(.title3.weight(.semibold))

            Text("To delete a single account’s records, select it in History and click the trash button.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Text("Delete samples older than")

                TextField("Days", text: $daysText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 72)

                Text("days")

                Spacer()

                Button("Delete...", role: .destructive) {
                    isConfirmingOlderDeletion = true
                }
                .disabled(days == nil || manager.isMaintaining)
            }

            Divider()

            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Delete all history")
                        .fontWeight(.semibold)
                    Text("This cannot be undone.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("Delete All...", role: .destructive) {
                    isConfirmingAllDeletion = true
                }
                .disabled(manager.isMaintaining)
            }

            if manager.isMaintaining {
                ProgressView("Compacting database...")
                    .controlSize(.small)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(manager.isMaintaining)
            }
        }
        .padding(20)
        .frame(width: 520)
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .confirmationDialog(
            "Delete Old Quota History?",
            isPresented: $isConfirmingOlderDeletion
        ) {
            Button("Delete", role: .destructive) {
                guard let days else { return }
                perform { await manager.clearHistory(olderThanDays: days) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Samples older than \(days ?? 0) days will be permanently deleted.")
        }
        .confirmationDialog(
            "Delete All Quota History?",
            isPresented: $isConfirmingAllDeletion
        ) {
            Button("Delete All", role: .destructive) {
                perform { await manager.clearAllHistory() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every recorded account and quota window will be permanently deleted.")
        }
    }

    private func perform(_ operation: @escaping @MainActor () async -> Bool) {
        errorMessage = nil
        Task {
            if await operation() {
                dismiss()
            } else {
                errorMessage = manager.lastError ?? "History could not be cleared."
            }
        }
    }
}

private struct AddJunieTokenSheet: View {
    let model: AppModel

    @Environment(\.dismiss) private var dismiss
    @State private var token = ""
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Junie Account")
                .font(.title3.weight(.semibold))

            VStack(alignment: .leading, spacing: 6) {
                Text("Junie API token")
                    .font(.caption.weight(.semibold))

                SecureField(
                    "",
                    text: $token,
                    prompt: Text("perm-...")
                )
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Button("Open Token Page") {
                    NSWorkspace.shared.open(URL(string: "https://junie.jetbrains.com/cli")!)
                }

                Spacer()

                Button("Cancel", role: .cancel) {
                    dismiss()
                }

                Button("Add") {
                    submit()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
        .buttonStyle(.bordered)
        .controlSize(.regular)
    }

    private func submit() {
        switch model.addJunieAPIToken(token) {
        case .added:
            dismiss()
        case .emptyToken:
            errorMessage = "Enter a Junie API token."
        case .duplicate:
            errorMessage = "That Junie account is already configured."
        case .saveFailed(let message):
            errorMessage = message
        }
    }
}

private struct AddZAICodingPlanCredentialSheet: View {
    let model: AppModel

    @Environment(\.dismiss) private var dismiss
    @State private var token = ""
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Z.ai Coding Plan")
                .font(.title3.weight(.semibold))

            VStack(alignment: .leading, spacing: 6) {
                Text("Coding Plan token")
                    .font(.caption.weight(.semibold))

                SecureField(
                    "",
                    text: $token,
                    prompt: Text("Z.ai Coding Plan token")
                )
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Button("Open Usage Page") {
                    NSWorkspace.shared.open(ZAIQuotaService.codingPlanUsagePageURL)
                }

                Spacer()

                Button("Cancel", role: .cancel) {
                    dismiss()
                }

                Button("Add") {
                    submit()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
        .buttonStyle(.bordered)
        .controlSize(.regular)
    }

    private func submit() {
        switch model.addZAICodingPlanCredential(token) {
        case .added:
            dismiss()
        case .emptyToken:
            errorMessage = "Enter a Z.ai Coding Plan token."
        case .duplicate:
            errorMessage = "That Z.ai account is already configured."
        case .invalidBaseURL:
            errorMessage = "Only the international Z.ai host is supported."
        case .saveFailed(let message):
            errorMessage = message
        }
    }

}

private struct HolidaySettingsView: View {
    @Bindable var holidays: HolidayCalendar
    @State private var showCountries = false
    @State private var query = ""

    var body: some View {
        HStack {
            Toggle("Exclude public holidays", isOn: $holidays.settings.enabled)
            Spacer()
            if holidays.settings.enabled {
                Button {
                    query = ""
                    showCountries = true
                } label: {
                    HStack {
                        Text(regionName(holidays.settings.country)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.caption)
                    }
                }
                .accessibilityLabel("Holiday region, \(regionName(holidays.settings.country))")
                .popover(isPresented: $showCountries) {
                    countryPicker
                }
            }
        }
        if holidays.settings.enabled {
            if holidays.settings.country == "CN" {
                Toggle("Include make-up workdays", isOn: $holidays.settings.makeup)
                    .help("Use the first scheduled weekday’s hours, starting with Monday.")
            }
            if let status = holidays.status {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func regionName(_ code: String) -> String {
        Locale.current.localizedString(forRegionCode: code) ?? holidays.countries[code] ?? code
    }

    private var matchingCountries: [String] {
        let selected = holidays.settings.country
        let codes = Set(holidays.countries.keys).union([selected])
        return codes.filter { code in
            query.isEmpty || [code, regionName(code), holidays.countries[code] ?? ""].contains {
                $0.localizedCaseInsensitiveContains(query)
            }
        }.sorted { a, b in
            let order = [selected, "CN", "US"]
            let left = order.firstIndex(of: a) ?? order.count
            let right = order.firstIndex(of: b) ?? order.count
            return left == right ? regionName(a).localizedStandardCompare(regionName(b)) == .orderedAscending : left < right
        }
    }

    private var countryPicker: some View {
        VStack(spacing: 8) {
            TextField("Search country, region or code", text: $query)
                .textFieldStyle(.roundedBorder)
            List(matchingCountries, id: \.self) { code in
                Button {
                    holidays.settings.country = code
                    showCountries = false
                } label: {
                    HStack {
                        Text(regionName(code))
                        Spacer()
                        if code == holidays.settings.country { Image(systemName: "checkmark") }
                        Text(code).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
        }
        .padding(12)
        .frame(width: 300, height: 340)
        .task { await holidays.loadCountries() }
    }
}
