import SwiftUI
import UniformTypeIdentifiers

struct SyncView: View {
    @EnvironmentObject private var app: AppState
    @Binding var selectedTab: AppTab

    @State private var showRepoPicker = false
    @State private var showBranchPicker = false
    @State private var showFolderPicker = false
    @State private var showAppFolderPicker = false
    @State private var showBrowserPicker = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    githubCard
                    folderCard
                    optionsCard
                    actionCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("Folder Sync")
            .sheet(isPresented: $showRepoPicker) {
                RepoPickerView()
                    .environmentObject(app)
            }
            .sheet(isPresented: $showBranchPicker) {
                BranchPickerView()
                    .environmentObject(app)
            }
            .sheet(isPresented: $showAppFolderPicker) {
                AppFolderPickerView(onFinish: { showAppFolderPicker = false })
                    .environmentObject(app)
            }
            .fullScreenCover(isPresented: $showBrowserPicker) {
                BrowserPickerSheet(
                    onCancel: {
                        showBrowserPicker = false
                        app.browserImportCancelled()
                    },
                    onImported: {
                        showBrowserPicker = false
                    }
                )
                .environmentObject(app)
            }
            .fileImporter(
                isPresented: $showFolderPicker,
                allowedContentTypes: [.folder],
                allowsMultipleSelection: false
            ) { result in
                handleFolderImport(result)
            }
        }
    }

    private func handleFolderImport(_ result: Result<[URL], Error>) {
        showFolderPicker = false
        switch result {
        case .success(let urls):
            guard let url = urls.first else {
                app.folderPickerFailed("The folder picker returned no folder. Tap Choose folder and try again.")
                return
            }
            app.setFolder(url)
        case .failure(let error):
            if FolderImport.isCancellation(error) {
                app.folderPickerCancelled()
            } else {
                app.folderPickerFailed(error.localizedDescription)
            }
        }
    }

    // MARK: - GitHub card

    private var githubCard: some View {
        Card {
            HStack(spacing: 10) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.title2)
                    .foregroundStyle(AppTheme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.hasToken ? accountDisplayName : "Not signed in")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(app.hasToken ? accountSubtitle : "Add a GitHub token in Settings to start.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                if !app.hasToken {
                    Button("Open Settings") {
                        selectedTab = .settings
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else if app.isLoadingAccount {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            if let error = app.accountError {
                errorText(error)
                Button {
                    Task { await app.refreshAccount() }
                } label: {
                    Label("Try again", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(app.isLoadingAccount)
            }

            Divider()
            repositorySection

            if app.selectedRepo != nil {
                Divider()
                branchSection
            }

            if let error = app.repoError, !app.repositories.isEmpty {
                errorText(error)
            }
        }
    }

    private var accountDisplayName: String {
        if let user = app.user, let name = user.name, !name.isEmpty {
            return name
        }
        return app.user?.login ?? "Token saved"
    }

    private var accountSubtitle: String {
        if let user = app.user {
            if let name = user.name, !name.isEmpty {
                return "Signed in as @\(user.login)"
            }
            return "Signed in to GitHub"
        }
        if app.isLoadingAccount {
            return "Signing in…"
        }
        return "Not signed in yet"
    }

    @ViewBuilder
    private var repositorySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Repository")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if app.selectedRepo != nil {
                    Button {
                        showRepoPicker = true
                    } label: {
                        Label("Switch repo", systemImage: "arrow.left.arrow.right")
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(AppTheme.accent)
                    .disabled(app.isSyncing)
                }
            }

            if let repo = app.selectedRepo {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "book.closed.fill")
                        .foregroundStyle(AppTheme.accent)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(repo.fullName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2)
                            .minimumScaleFactor(0.85)
                        HStack(spacing: 6) {
                            if repo.isPrivate {
                                Label("Private", systemImage: "lock.fill")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            } else {
                                Label("Public", systemImage: "globe")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            Text("Default branch: \(repo.defaultBranch)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
            } else if !app.hasToken {
                Text("Add your token in Settings, then choose a repository.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if app.isLoadingRepos && app.repositories.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading repositories…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else if app.user == nil && app.accountError != nil {
                Text("Repositories load after GitHub sign-in works.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if let error = app.repoError, app.repositories.isEmpty {
                errorText(error)
                Button {
                    Task { await app.loadRepositories() }
                } label: {
                    Label("Load repositories", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(app.isLoadingRepos)
            } else if app.repositories.isEmpty {
                Text("No repositories found for this token. Check its repository access on GitHub.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    Task { await app.loadRepositories() }
                } label: {
                    Label("Reload", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(app.isLoadingRepos)
            } else {
                Button {
                    showRepoPicker = true
                } label: {
                    Label("Choose repository", systemImage: "folder.badge.plus")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(app.isSyncing)

                Text("\(app.repositories.count) \(app.repositories.count == 1 ? "repository" : "repositories") ready. Tap to search and choose one.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var branchSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Branch")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if app.isLoadingBranches {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            Button {
                showBranchPicker = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.branch")
                        .foregroundStyle(AppTheme.accent)
                    Text(app.branch.isEmpty ? "Choose a branch" : app.branch)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let repo = app.selectedRepo, app.branch == repo.defaultBranch {
                        Text("default")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.12), in: Capsule())
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(app.isSyncing)

            Text("The default branch is filled in when you pick a repository.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let error = app.branchError, app.branches.isEmpty {
                errorText(error)
                Button {
                    Task { await app.loadBranches() }
                } label: {
                    Label("Reload branches", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(app.isLoadingBranches)
            }
        }
    }

    // MARK: - Local folder card

    private var folderCard: some View {
        Card {
            HStack {
                Text("Local folder")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if app.usesAppFolder && app.folderURL != nil {
                    Text("App folder")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AppTheme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(AppTheme.accent.opacity(0.12), in: Capsule())
                }
            }

            Text("Put your files in the Folder Sync app folder in Files, then pick it here.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if app.folderURL != nil {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "folder.fill")
                        .font(.title3)
                        .foregroundStyle(AppTheme.accent)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(app.folderName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2)
                        Text(app.folderPath)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                Text(app.usesAppFolder ? "This folder is inside the Folder Sync app folder in Files. The app can always read and write it. No bookmark is needed." : "Access is kept with a security-scoped bookmark, so this folder stays linked after the app restarts.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 8) {
                Button {
                    showAppFolderPicker = true
                } label: {
                    Label("Use app folder", systemImage: "folder.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(app.isSyncing)

                Button {
                    showFolderPicker = true
                } label: {
                    Label("Choose folder", systemImage: "folder.badge.plus")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(app.isSyncing)

                Button {
                    showBrowserPicker = true
                } label: {
                    Label("Pick with browser", systemImage: "globe")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(app.isSyncing)

                Text("Choose folder uses the system Files picker. If its Open button does not respond, use the app folder or Pick with browser.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 2)

            if let note = app.folderNotice {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Options card

    private var optionsCard: some View {
        Card {
            Text("Direction")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Picker("Direction", selection: $app.direction) {
                ForEach(SyncDirection.allCases) { direction in
                    Text(direction.title).tag(direction)
                }
            }
            .pickerStyle(.segmented)
            .disabled(app.isSyncing)

            Text(app.direction.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            Text("Folder in repo (optional)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            TextField("e.g. projects/notes", text: $app.subfolder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .disabled(app.isSyncing)
                .submitLabel(.done)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    Color(uiColor: .tertiarySystemFill),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )

            Text("Leave empty to use the whole branch. With a subfolder path, push and pull touch only files under that path.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Action card

    private var actionCard: some View {
        Card {
            Button {
                Task { await app.runSync() }
            } label: {
                HStack(spacing: 8) {
                    if app.isSyncing {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: app.direction.systemImage)
                    }
                    Text(app.isSyncing ? "Working…" : app.direction.actionTitle)
                        .font(.headline)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 3)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(app.isSyncing)

            HStack(spacing: 6) {
                Image(systemName: "clock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Last sync")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text(lastSyncText)
                    .font(.caption)
                    .foregroundStyle(app.lastSyncDate == nil ? Color.secondary : Color.primary)
                    .multilineTextAlignment(.trailing)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Last sync: \(lastSyncText)")

            if let progress = app.progress {
                progressPanel(progress)
            }

            if let notice = app.notice {
                errorText(notice)
            }

            if let outcome = app.lastOutcome {
                ResultPanel(outcome: outcome)
            }
        }
    }

    private var lastSyncText: String {
        guard let lastSyncDate = app.lastSyncDate else { return "Never" }
        return AppFormat.dateTimeString(lastSyncDate)
    }

    private func progressPanel(_ progress: SyncProgress) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(progress.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
            }
            if !progress.detail.isEmpty {
                Text(progress.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            if let fraction = progress.fraction {
                ProgressView(value: min(max(fraction, 0), 1))
                    .progressViewStyle(.linear)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func errorText(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.red)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
