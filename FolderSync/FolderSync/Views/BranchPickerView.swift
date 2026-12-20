import SwiftUI

struct BranchPickerView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var filtered: [GitHubBranch] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return app.branches }
        return app.branches.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Choose Branch")
                .navigationBarTitleDisplayMode(.inline)
                .searchable(
                    text: $query,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Search branches"
                )
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            Task { await app.loadBranches() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .disabled(app.isLoadingBranches)
                        .accessibilityLabel("Reload branches")
                    }
                }
                .task {
                    if app.branches.isEmpty && app.branchError == nil && !app.isLoadingBranches && app.selectedRepo != nil {
                        await app.loadBranches()
                    }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        if app.isLoadingBranches && app.branches.isEmpty {
            loadingView("Loading branches…")
        } else if app.branches.isEmpty, let error = app.branchError {
            ContentUnavailableView {
                Label("Could Not Load Branches", systemImage: "wifi.exclamationmark")
            } description: {
                Text(error)
            } actions: {
                Button("Try Again") {
                    Task { await app.loadBranches() }
                }
                .buttonStyle(.borderedProminent)
            }
        } else if filtered.isEmpty {
            ContentUnavailableView {
                Label(query.isEmpty ? "No Branches Found" : "No Matches", systemImage: "magnifyingglass")
            } description: {
                Text(query.isEmpty
                     ? "GitHub returned no branches for this repository. The default branch stays filled in."
                     : "No branch matches \"\(query)\".")
            } actions: {
                if query.isEmpty {
                    Button("Reload") {
                        Task { await app.loadBranches() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(app.isLoadingBranches)
                }
            }
        } else {
            VStack(spacing: 0) {
                List {
                    ForEach(filtered) { item in
                        Button {
                            app.selectBranch(item.name)
                            dismiss()
                        } label: {
                            row(item)
                        }
                        .buttonStyle(.plain)
                        .disabled(app.isSyncing)
                    }
                }
                .listStyle(.insetGrouped)
                .refreshable {
                    await app.loadBranches()
                }

                Text("Showing \(filtered.count) of \(app.branches.count) \(app.branches.count == 1 ? "branch" : "branches").")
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

    private func row(_ item: GitHubBranch) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.branch")
                .font(.footnote)
                .foregroundStyle(AppTheme.accent)
                .frame(width: 22)
            Text(item.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
            if let repo = app.selectedRepo, item.name == repo.defaultBranch {
                Text("Default")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
            }
            Spacer(minLength: 6)
            if app.branch == item.name {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(AppTheme.accent)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}
