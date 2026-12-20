import SwiftUI

struct RepoPickerView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var filtered: [GitHubRepo] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return app.repositories }
        return app.repositories.filter { repo in
            repo.fullName.localizedCaseInsensitiveContains(q)
                || repo.name.localizedCaseInsensitiveContains(q)
                || repo.ownerLogin.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Choose Repository")
                .navigationBarTitleDisplayMode(.inline)
                .searchable(
                    text: $query,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Search repositories"
                )
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            Task { await app.loadRepositories() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .disabled(app.isLoadingRepos)
                        .accessibilityLabel("Reload repositories")
                    }
                }
                .task {
                    if app.repositories.isEmpty && app.repoError == nil && !app.isLoadingRepos && app.hasToken {
                        await app.loadRepositories()
                    }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        if app.isLoadingRepos && app.repositories.isEmpty {
            loadingView("Loading repositories…")
        } else if app.repositories.isEmpty, let error = app.repoError {
            ContentUnavailableView {
                Label("Could Not Load Repositories", systemImage: "wifi.exclamationmark")
            } description: {
                Text(error)
            } actions: {
                Button("Try Again") {
                    Task { await app.loadRepositories() }
                }
                .buttonStyle(.borderedProminent)
            }
        } else if filtered.isEmpty {
            ContentUnavailableView {
                Label(query.isEmpty ? "No Repositories" : "No Matches", systemImage: "magnifyingglass")
            } description: {
                Text(query.isEmpty
                     ? "This token can see no repositories. Check the token repository access on GitHub."
                     : "No repository matches \"\(query)\".")
            } actions: {
                if query.isEmpty {
                    Button("Reload") {
                        Task { await app.loadRepositories() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(app.isLoadingRepos)
                }
            }
        } else {
            VStack(spacing: 0) {
                List {
                    ForEach(filtered) { repo in
                        Button {
                            app.selectRepository(repo)
                            dismiss()
                        } label: {
                            row(repo)
                        }
                        .buttonStyle(.plain)
                        .disabled(app.isSyncing)
                    }
                }
                .listStyle(.insetGrouped)
                .refreshable {
                    await app.loadRepositories()
                }

                Text("Showing \(filtered.count) of \(app.repositories.count) \(app.repositories.count == 1 ? "repository" : "repositories") this token can access.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                    .background(Color(uiColor: .systemGroupedBackground))
            }
        }
    }

    private func loadingView(_ text: String) -> some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(text)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(_ repo: GitHubRepo) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: repo.isPrivate ? "lock.fill" : "book.closed")
                .font(.footnote)
                .foregroundStyle(repo.isPrivate ? Color.secondary : AppTheme.accent)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(repo.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(repo.fullName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if repo.isPrivate {
                        Text("Private")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.12), in: Capsule())
                    }
                    Text("Default branch: \(repo.defaultBranch)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if app.selectedRepo?.fullName == repo.fullName {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(AppTheme.accent)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}
