import Foundation
import Combine

@MainActor
final class AppState: ObservableObject {
    // Account
    @Published private(set) var token: String?
    @Published var user: GitHubUser?
    @Published private(set) var isLoadingAccount = false
    @Published var accountError: String?

    // Repositories
    @Published var repositories: [GitHubRepo] = []
    @Published private(set) var isLoadingRepos = false
    @Published var repoError: String?

    // Selection
    @Published private(set) var selectedRepo: GitHubRepo?
    @Published private(set) var branch: String = ""
    @Published var branches: [GitHubBranch] = []
    @Published private(set) var isLoadingBranches = false
    @Published var branchError: String?

    // Options
    @Published var subfolder: String = "" {
        didSet {
            if subfolder != oldValue {
                defaults.set(subfolder, forKey: Keys.subfolder)
            }
        }
    }

    @Published var direction: SyncDirection = .pushOnly {
        didSet {
            if direction != oldValue {
                defaults.set(direction.rawValue, forKey: Keys.direction)
            }
        }
    }

    // Local folder
    @Published private(set) var folderURL: URL?
    @Published private(set) var folderName: String = ""
    @Published private(set) var folderPath: String = ""
    @Published private(set) var usesAppFolder = false
    @Published var folderNotice: String?

    // Sync state
    @Published private(set) var isSavingToken = false
    @Published private(set) var isSyncing = false
    @Published private(set) var progress: SyncProgress?
    @Published var notice: String?
    @Published private(set) var lastOutcome: OperationOutcome?
    @Published private(set) var lastSyncDate: Date?
    @Published private(set) var logs: [LogEntry] = []

    private enum Keys {
        static let selectedRepo = "foldersync.selectedRepo.v1"
        static let branch = "foldersync.branch.v1"
        static let subfolder = "foldersync.subfolder.v1"
        static let direction = "foldersync.direction.v1"
        static let bookmark = "foldersync.folderBookmark.v1"
        static let appFolderPath = "foldersync.appFolderPath.v1"
        static let lastSync = "foldersync.lastSync.v1"
        static let logs = "foldersync.logs.v1"
    }

    private let keychain: KeychainStore
    private let defaults: UserDefaults
    private var sessionID = UUID()
    private var didBootstrap = false
    private var folderAccessActive = false
    private var accountLoads = 0
    private var repoLoads = 0
    private var branchLoads = 0

    var hasToken: Bool { token != nil }

    init(keychain: KeychainStore = KeychainStore(), defaults: UserDefaults = .standard) {
        self.keychain = keychain
        self.defaults = defaults
        self.token = keychain.readToken()

        if let rawDirection = defaults.string(forKey: Keys.direction),
           let savedDirection = SyncDirection(rawValue: rawDirection) {
            self.direction = savedDirection
        }
        self.subfolder = defaults.string(forKey: Keys.subfolder) ?? ""

        if let data = defaults.data(forKey: Keys.selectedRepo),
           let savedRepo = try? JSONDecoder().decode(GitHubRepo.self, from: data) {
            self.selectedRepo = savedRepo
            let savedBranch = defaults.string(forKey: Keys.branch) ?? ""
            self.branch = savedBranch.isEmpty ? savedRepo.defaultBranch : savedBranch
        }

        self.lastSyncDate = defaults.object(forKey: Keys.lastSync) as? Date
        loadLogs()
        prepareAppFolders()
        restoreFolder()
    }

    // MARK: - Launch and account

    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true
        guard token != nil else { return }
        await refreshAccount()
    }

    func refreshAccount() async {
        guard let token else {
            accountError = nil
            return
        }
        let id = sessionID
        accountLoads += 1
        isLoadingAccount = true
        defer {
            accountLoads = max(0, accountLoads - 1)
            isLoadingAccount = accountLoads > 0
        }

        do {
            let fetchedUser = try await GitHubClient(token: token).getAuthenticatedUser()
            guard id == sessionID else { return }
            user = fetchedUser
            accountError = nil
            await loadRepositories()
            if selectedRepo != nil {
                await loadBranches()
            }
        } catch {
            guard id == sessionID else { return }
            let message = userFacingMessage(error)
            user = nil
            accountError = message
            addLog(level: .error, title: "GitHub sign-in failed", detail: message)
        }
    }

    /// Verifies the token, then stores it in the Keychain. Returns an error message, or nil on success.
    func saveToken(_ raw: String) async -> String? {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return "Paste a GitHub token first." }
        guard !isSavingToken else { return nil }

        isSavingToken = true
        defer { isSavingToken = false }

        do {
            let fetchedUser = try await GitHubClient(token: clean).getAuthenticatedUser()
            try keychain.saveToken(clean)

            sessionID = UUID()
            token = clean
            user = fetchedUser
            accountError = nil
            repositories = []
            repoError = nil
            clearSelection()
            lastOutcome = nil
            notice = nil
            addLog(level: .info, title: "Signed in", detail: "Signed in as \(fetchedUser.login). Token saved in Keychain.")
            Task { await loadRepositories() }
            return nil
        } catch {
            let message = userFacingMessage(error)
            addLog(level: .error, title: "Token sign-in failed", detail: message)
            return message
        }
    }

    /// Removes the token from the Keychain. Returns an error message, or nil on success.
    func removeToken() -> String? {
        do {
            try keychain.deleteToken()
        } catch {
            let message = "Could not remove the token: \(userFacingMessage(error))"
            addLog(level: .error, title: "Token removal failed", detail: message)
            return message
        }

        sessionID = UUID()
        token = nil
        user = nil
        accountError = nil
        repositories = []
        repoError = nil
        clearSelection()
        lastOutcome = nil
        notice = nil
        addLog(level: .info, title: "Token removed", detail: "The token was removed from the Keychain.")
        return nil
    }

    // MARK: - Repositories and branches

    func loadRepositories() async {
        guard let token else { return }
        let id = sessionID
        repoLoads += 1
        isLoadingRepos = true
        repoError = nil
        defer {
            repoLoads = max(0, repoLoads - 1)
            isLoadingRepos = repoLoads > 0
        }

        do {
            let list = try await GitHubClient(token: token).listRepositories()
            guard id == sessionID else { return }
            repositories = list
            repoError = nil
            syncSelection(with: list)
        } catch {
            guard id == sessionID else { return }
            let message = userFacingMessage(error)
            repoError = message
            addLog(level: .error, title: "Could not load repositories", detail: message)
        }
    }

    func selectRepository(_ repo: GitHubRepo) {
        guard !isSyncing else { return }
        let isSameRepo = selectedRepo?.fullName == repo.fullName
        selectedRepo = repo
        if !isSameRepo || branch.isEmpty {
            branch = repo.defaultBranch
            branches = []
            branchError = nil
        }
        notice = nil
        persistSelection()
        if !isSameRepo {
            addLog(level: .info, title: "Repository selected", detail: "\(repo.fullName) · branch \(repo.defaultBranch)")
        }
        Task { await loadBranches() }
    }

    func loadBranches() async {
        guard let token, let repo = selectedRepo else { return }
        let id = sessionID
        let repoFullName = repo.fullName
        branchLoads += 1
        isLoadingBranches = true
        branchError = nil
        defer {
            branchLoads = max(0, branchLoads - 1)
            isLoadingBranches = branchLoads > 0
        }

        do {
            let list = try await GitHubClient(token: token).listBranches(owner: repo.ownerLogin, repo: repo.name)
            guard id == sessionID, selectedRepo?.fullName == repoFullName else { return }
            branches = list
            branchError = nil
            let names = Set(list.map(\.name))
            if branch.isEmpty || !names.contains(branch) {
                branch = repo.defaultBranch
                persistSelection()
            }
        } catch {
            guard id == sessionID, selectedRepo?.fullName == repoFullName else { return }
            let message = userFacingMessage(error)
            branchError = message
            addLog(level: .error, title: "Could not load branches", detail: message)
        }
    }

    func selectBranch(_ name: String) {
        guard !isSyncing, !name.isEmpty else { return }
        if branch != name {
            branch = name
            persistSelection()
            notice = nil
        }
    }

    private func syncSelection(with list: [GitHubRepo]) {
        guard let selected = selectedRepo else { return }
        if let updated = list.first(where: { $0.fullName == selected.fullName }) {
            if updated != selected {
                selectedRepo = updated
                persistSelection()
            }
        } else {
            let oldName = selected.fullName
            clearSelection()
            addLog(
                level: .info,
                title: "Repository selection cleared",
                detail: "The saved repository \(oldName) is not in the loaded list. Choose a repository again."
            )
        }
    }

    private func clearSelection() {
        selectedRepo = nil
        branch = ""
        branches = []
        branchError = nil
        persistSelection()
    }

    private func persistSelection() {
        if let selectedRepo, let data = try? JSONEncoder().encode(selectedRepo) {
            defaults.set(data, forKey: Keys.selectedRepo)
            defaults.set(branch, forKey: Keys.branch)
        } else {
            defaults.removeObject(forKey: Keys.selectedRepo)
            defaults.removeObject(forKey: Keys.branch)
        }
    }

    // MARK: - Local folder

    func folderPickerCancelled() {
        addLog(
            level: .info,
            title: "Folder selection cancelled",
            detail: "No folder was chosen. Tap Choose folder to try again."
        )
    }

    func folderPickerFailed(_ message: String) {
        folderNotice = "Could not choose the folder: \(message)"
        addLog(level: .error, title: "Folder selection failed", detail: message)
    }

    private func prepareAppFolders() {
        do {
            try AppFolder.ensureDefaultFolder()
        } catch {
            let message = "Could not create the Sync folder in the app folder: \(error.localizedDescription)"
            folderNotice = message
            addLog(level: .error, title: "App folder setup failed", detail: message)
        }
    }

    /// Uses a folder inside the app Documents folder. It needs no system picker and no bookmark.
    @discardableResult
    func setAppFolder(relativePath rawPath: String) -> Bool {
        guard let normalized = AppFolder.normalize(rawPath), let url = AppFolder.url(for: normalized) else {
            folderPickerFailed("The app folder path is not valid.")
            return false
        }

        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            folderPickerFailed("Could not open the app folder: \(error.localizedDescription)")
            return false
        }

        if folderAccessActive, let old = folderURL {
            old.stopAccessingSecurityScopedResource()
        }
        folderAccessActive = false
        usesAppFolder = true
        folderURL = url
        folderName = AppFolder.folderName(for: normalized)
        folderPath = AppFolder.filesDisplayPath(for: normalized)
        defaults.removeObject(forKey: Keys.bookmark)
        defaults.set(normalized, forKey: Keys.appFolderPath)
        notice = nil
        folderNotice = nil
        addLog(
            level: .info,
            title: "Folder selected (app folder)",
            detail: "\(folderName)\n\(folderPath)\nNo bookmark is needed for the app folder."
        )
        return true
    }

    private func restoreFolder() {
        if defaults.object(forKey: Keys.appFolderPath) != nil {
            let savedPath = defaults.string(forKey: Keys.appFolderPath) ?? ""
            restoreAppFolder(relativePath: savedPath)
            return
        }
        restoreFolderBookmark()
    }

    private func restoreAppFolder(relativePath savedPath: String) {
        guard let normalized = AppFolder.normalize(savedPath), let url = AppFolder.url(for: normalized) else {
            defaults.removeObject(forKey: Keys.appFolderPath)
            folderNotice = "The saved app folder path is not valid. Pick the folder again."
            addLog(level: .error, title: "Saved app folder unavailable", detail: "The saved path is not valid: \(savedPath)")
            return
        }

        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            defaults.removeObject(forKey: Keys.appFolderPath)
            folderNotice = "The saved app folder is not available. Pick it again."
            addLog(level: .error, title: "Saved app folder unavailable", detail: error.localizedDescription)
            return
        }

        folderAccessActive = false
        usesAppFolder = true
        folderURL = url
        folderName = AppFolder.folderName(for: normalized)
        folderPath = AppFolder.filesDisplayPath(for: normalized)
        folderNotice = nil
    }

    func setFolder(_ url: URL) {
        if folderAccessActive, let old = folderURL {
            old.stopAccessingSecurityScopedResource()
            folderAccessActive = false
        }

        let started = url.startAccessingSecurityScopedResource()
        folderAccessActive = started
        usesAppFolder = false
        defaults.removeObject(forKey: Keys.appFolderPath)

        folderURL = url
        folderName = url.lastPathComponent.isEmpty ? "Selected folder" : url.lastPathComponent
        folderPath = url.path
        notice = nil

        do {
            // On iOS, a default bookmark of a security-scoped URL keeps folder access.
            let bookmark = try url.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            defaults.set(bookmark, forKey: Keys.bookmark)
            folderNotice = nil
        } catch {
            defaults.removeObject(forKey: Keys.bookmark)
            folderNotice = "Folder selected, but the app could not save access for later: \(error.localizedDescription)"
            addLog(level: .error, title: "Folder access could not be saved", detail: folderNotice ?? "Unknown bookmark error.")
        }

        let accessDetail = started ? "" : "\nSecurity-scoped access did not start; folder access may stop after the app restarts."
        addLog(level: .info, title: "Folder selected", detail: "\(folderName)\n\(folderPath)\(accessDetail)")
    }

    private func restoreFolderBookmark() {
        guard let data = defaults.data(forKey: Keys.bookmark) else { return }
        var isStale = false
        do {
            let url = try URL(
                resolvingBookmarkData: data,
                options: [.withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            let started = url.startAccessingSecurityScopedResource()
            folderAccessActive = started
            usesAppFolder = false
            folderURL = url
            folderName = url.lastPathComponent.isEmpty ? "Selected folder" : url.lastPathComponent
            folderPath = url.path

            if isStale {
                if let fresh = try? url.bookmarkData(
                    options: [],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                ) {
                    defaults.set(fresh, forKey: Keys.bookmark)
                } else {
                    folderNotice = "The saved folder link is old. Choose the folder again if access stops working."
                }
            }
        } catch {
            defaults.removeObject(forKey: Keys.bookmark)
            folderNotice = "The saved folder is no longer available. Choose the folder again."
            addLog(level: .error, title: "Saved folder unavailable", detail: error.localizedDescription)
        }
    }

    // MARK: - Sync

    func runSync() async {
        guard !isSyncing else { return }
        notice = nil
        lastOutcome = nil

        guard let token else {
            notice = "Add your GitHub token in Settings first."
            return
        }
        guard let repo = selectedRepo else {
            notice = "Choose a repository first."
            return
        }
        let branchName = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !branchName.isEmpty else {
            notice = "Choose a branch first."
            return
        }
        guard let folderURL else {
            notice = "Choose a local folder first."
            return
        }
        guard let subfolderPath = RepoPath.validateSubfolder(subfolder) else {
            notice = "The subfolder path is not valid. Do not use '..', '.git', or '.DS_Store'."
            return
        }

        let currentDirection = direction
        let engine = GitHubSyncEngine(client: GitHubClient(token: token))

        isSyncing = true
        progress = SyncProgress(title: "Starting", detail: "Preparing \(currentDirection.verb.lowercased())…", fraction: nil)

        var pushResult: PushResult?
        var pullResult: PullResult?

        do {
            switch currentDirection {
            case .pushOnly:
                pushResult = try await runPush(engine: engine, repo: repo, branch: branchName, folderURL: folderURL, subfolder: subfolderPath)
            case .pullOnly:
                pullResult = try await runPull(engine: engine, repo: repo, branch: branchName, folderURL: folderURL, subfolder: subfolderPath)
            case .sync:
                pushResult = try await runPush(engine: engine, repo: repo, branch: branchName, folderURL: folderURL, subfolder: subfolderPath)
                pullResult = try await runPull(engine: engine, repo: repo, branch: branchName, folderURL: folderURL, subfolder: subfolderPath)
            }

            let finished = Date()
            let outcome = OperationOutcome(
                date: finished,
                direction: currentDirection,
                push: pushResult,
                pull: pullResult,
                error: nil
            )
            lastOutcome = outcome
            lastSyncDate = finished
            defaults.set(finished, forKey: Keys.lastSync)
            addLog(level: .success, title: "\(currentDirection.verb) complete", detail: outcome.logDetail)

            if let pushResult, pushResult.repositoryWasEmpty {
                Task { await loadBranches() }
            }
        } catch {
            let message = userFacingMessage(error)
            let outcome = OperationOutcome(
                date: Date(),
                direction: currentDirection,
                push: pushResult,
                pull: pullResult,
                error: message
            )
            lastOutcome = outcome
            addLog(level: .error, title: "\(currentDirection.verb) failed", detail: outcome.logDetail)
        }

        isSyncing = false
        progress = nil
    }

    private func runPush(
        engine: GitHubSyncEngine,
        repo: GitHubRepo,
        branch: String,
        folderURL: URL,
        subfolder: String
    ) async throws -> PushResult {
        try await engine.push(
            repo: repo,
            branch: branch,
            folderURL: folderURL,
            subfolder: subfolder,
            message: "Sync from Folder Sync"
        ) { [weak self] update in
            await self?.setProgress(stage: "Push", update: update)
        }
    }

    private func runPull(
        engine: GitHubSyncEngine,
        repo: GitHubRepo,
        branch: String,
        folderURL: URL,
        subfolder: String
    ) async throws -> PullResult {
        try await engine.pull(
            repo: repo,
            branch: branch,
            folderURL: folderURL,
            subfolder: subfolder
        ) { [weak self] update in
            await self?.setProgress(stage: "Pull", update: update)
        }
    }

    private func setProgress(stage: String, update: SyncProgress) {
        guard isSyncing else { return }
        let fraction = update.fraction.map { min(max($0, 0), 1) }
        progress = SyncProgress(
            title: "\(stage): \(update.title)",
            detail: update.detail,
            fraction: fraction
        )
    }

    // MARK: - Logs

    func addLog(level: LogLevel, title: String, detail: String) {
        let entry = LogEntry(id: UUID(), date: Date(), level: level, title: title, detail: detail)
        logs.insert(entry, at: 0)
        if logs.count > 200 {
            logs = Array(logs.prefix(200))
        }
        saveLogs()
    }

    func clearLogs() {
        logs = []
        saveLogs()
    }

    var logText: String {
        guard !logs.isEmpty else { return "Folder Sync: no log entries yet." }
        return logs.map { entry in
            let stamp = AppFormat.dateTimeString(entry.date)
            let level = entry.level.label.uppercased()
            if entry.detail.isEmpty {
                return "[\(stamp)] [\(level)] \(entry.title)"
            }
            return "[\(stamp)] [\(level)] \(entry.title)\n\(entry.detail)"
        }.joined(separator: "\n\n")
    }

    private func loadLogs() {
        guard let data = defaults.data(forKey: Keys.logs),
              let saved = try? JSONDecoder().decode([LogEntry].self, from: data) else {
            logs = []
            return
        }
        logs = Array(saved.prefix(200))
    }

    private func saveLogs() {
        if let data = try? JSONEncoder().encode(logs) {
            defaults.set(data, forKey: Keys.logs)
        }
    }
}
