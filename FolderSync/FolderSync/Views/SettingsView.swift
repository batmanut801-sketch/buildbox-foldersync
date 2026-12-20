import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject private var app: AppState
    @State private var tokenInput = ""
    @State private var message: String?
    @State private var messageIsError = false
    @State private var showRemoveConfirm = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if app.hasToken {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.seal.fill")
                                .foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Token saved in Keychain")
                                    .font(.subheadline.weight(.semibold))
                                if let user = app.user {
                                    Text("Signed in as @\(user.login)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else if app.isLoadingAccount {
                                    Text("Checking saved token…")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    } else {
                        HStack(spacing: 10) {
                            Image(systemName: "key.slash")
                                .foregroundStyle(.secondary)
                            Text("No token saved")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }

                    SecureField(app.hasToken ? "Paste a new token to replace it" : "Paste your GitHub token", text: $tokenInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .submitLabel(.done)
                        .onSubmit { saveToken() }
                        .disabled(app.isSavingToken)

                    HStack(spacing: 10) {
                        Button {
                            pasteFromClipboard()
                        } label: {
                            Label("Paste", systemImage: "doc.on.clipboard")
                        }
                        .buttonStyle(.bordered)
                        .disabled(app.isSavingToken)

                        Spacer()

                        Button {
                            saveToken()
                        } label: {
                            if app.isSavingToken {
                                HStack(spacing: 6) {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("Checking…")
                                }
                            } else {
                                Label("Save token", systemImage: "checkmark")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(app.isSavingToken || tokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if let message {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(messageIsError ? Color.red : Color.green)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } header: {
                    Text("GitHub token")
                } footer: {
                    Text("The token is stored only in the iOS Keychain. Folder Sync sends it only to api.github.com. It is never written to files or logs.")
                }

                Section {
                    Button(role: .destructive) {
                        showRemoveConfirm = true
                    } label: {
                        Label("Remove token", systemImage: "trash")
                    }
                    .disabled(!app.hasToken || app.isSavingToken || app.isSyncing)
                } footer: {
                    Text("Removing the token signs you out and clears the repository selection. Your folder, direction, subfolder, and logs stay on this device.")
                }

                Section {
                    Text("Create a fine-grained token at github.com/settings/personal-access-tokens/new.")
                    Text("Repository access: choose \"Only select repositories\" or \"All repositories\".")
                    Text("Permissions: Repository permissions → Contents → Read and write. GitHub adds Metadata read-only automatically.")
                    Link(destination: URL(string: "https://github.com/settings/personal-access-tokens/new")!) {
                        Label("Open GitHub token page", systemImage: "safari")
                    }
                    Text("A classic token with the “repo” scope also works.")
                } header: {
                    Text("How to make a token")
                } footer: {
                    Text("Folder Sync needs Contents read and write to list branches, push commits, and download files. Choose a branch that your token can write to.")
                }

                Section("About") {
                    LabeledContent("App", value: "Folder Sync")
                    LabeledContent("Version", value: appVersion)
                    Text("Folder Sync pushes, pulls, or syncs one local folder with a GitHub repository. It uses the GitHub REST API over HTTPS and does not run git commands.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .confirmationDialog("Remove saved token?", isPresented: $showRemoveConfirm, titleVisibility: .visible) {
                Button("Remove token", role: .destructive) {
                    removeToken()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("You will need to paste a token again to use Folder Sync.")
            }
        }
    }

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(version) (\(build))"
    }

    private func pasteFromClipboard() {
        guard let pasted = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !pasted.isEmpty else {
            message = "The clipboard is empty."
            messageIsError = true
            return
        }
        tokenInput = pasted
        message = "Token pasted. Tap Save token."
        messageIsError = false
    }

    private func saveToken() {
        let token = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            message = "Paste a GitHub token first."
            messageIsError = true
            return
        }
        Task {
            let error = await app.saveToken(token)
            if let error {
                message = error
                messageIsError = true
            } else {
                tokenInput = ""
                message = "Token saved in Keychain. Loading your repositories…"
                messageIsError = false
            }
        }
    }

    private func removeToken() {
        if let error = app.removeToken() {
            message = error
            messageIsError = true
        } else {
            tokenInput = ""
            message = "Token removed from Keychain."
            messageIsError = false
        }
    }
}
