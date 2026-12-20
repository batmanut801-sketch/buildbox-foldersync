import Foundation
import CryptoKit

/// Pushes and pulls one local folder with the GitHub Git Data API.
struct GitHubSyncEngine: Sendable {
    let client: GitHubClient

    init(client: GitHubClient) {
        self.client = client
    }

    private struct RemoteFile: Sendable {
        let repoPath: String
        let relativePath: String
        let sha: String
        let mode: String
    }

    private struct LocalFile: Sendable {
        let relativePath: String
        let repoPath: String
        let data: Data
        let sha: String
    }

    private struct BranchSnapshot: Sendable {
        let commitSHA: String
        let treeSHA: String
        let remoteFiles: [String: RemoteFile]
    }

    private enum ReferenceState {
        case existing(commitSHA: String)
        case emptyRepository
    }

    // MARK: - Push

    func push(
        repo: GitHubRepo,
        branch rawBranch: String,
        folderURL: URL,
        subfolder rawSubfolder: String,
        message: String,
        progress: @escaping @Sendable (SyncProgress) async -> Void
    ) async throws -> PushResult {
        let branch = try validateBranch(rawBranch)
        let subfolder = try validateSubfolder(rawSubfolder)
        let owner = repo.ownerLogin
        let repoName = repo.name

        let access = folderURL.startAccessingSecurityScopedResource()
        defer {
            if access { folderURL.stopAccessingSecurityScopedResource() }
        }

        await progress(SyncProgress(title: "Reading folder", detail: "Scanning local files…", fraction: 0))
        let localFiles = try scanLocalFiles(folderURL: folderURL, subfolder: subfolder)
        var localByRelative: [String: LocalFile] = [:]
        for file in localFiles {
            localByRelative[file.relativePath] = file
        }

        await progress(SyncProgress(title: "Checking branch", detail: "Reading \(branch) on GitHub…", fraction: 0.05))
        let referenceState = try await resolveReference(owner: owner, repo: repoName, branch: branch)

        let parentSHA: String
        let baseTreeSHA: String
        var remoteByRelative: [String: RemoteFile] = [:]
        var firstCommitSHA: String?
        var seededAdded = 0
        var seededUnchangedToRemove = 0
        var repositoryWasEmpty = false

        switch referenceState {
        case .existing(let commitSHA):
            let snapshot = try await loadSnapshot(owner: owner, repo: repoName, commitSHA: commitSHA, subfolder: subfolder)
            parentSHA = snapshot.commitSHA
            baseTreeSHA = snapshot.treeSHA
            remoteByRelative = snapshot.remoteFiles

        case .emptyRepository:
            repositoryWasEmpty = true
            guard let firstFile = localFiles.first else {
                return PushResult(
                    branch: branch,
                    folderInRepo: subfolder,
                    added: 0,
                    updated: 0,
                    removed: 0,
                    unchanged: 0,
                    commitSHA: nil,
                    repositoryWasEmpty: true
                )
            }
            await progress(SyncProgress(title: "Creating first commit", detail: firstFile.repoPath, fraction: 0.1))
            let firstCommit = try await client.uploadFirstFile(
                owner: owner,
                repo: repoName,
                path: firstFile.repoPath,
                data: firstFile.data,
                message: message
            )
            if branch != repo.defaultBranch {
                do {
                    try await client.createRef(owner: owner, repo: repoName, branch: branch, sha: firstCommit.sha)
                } catch let error as GitHubError {
                    throw mapRefError(error, branch: branch)
                }
            }
            let snapshot = try await loadSnapshot(owner: owner, repo: repoName, commitSHA: firstCommit.sha, subfolder: subfolder)
            parentSHA = snapshot.commitSHA
            baseTreeSHA = snapshot.treeSHA
            remoteByRelative = snapshot.remoteFiles
            firstCommitSHA = firstCommit.sha
            seededAdded = 1
            seededUnchangedToRemove = 1
        }

        var toAdd: [LocalFile] = []
        var toUpdate: [(file: LocalFile, remote: RemoteFile)] = []
        var unchanged = 0
        for file in localFiles {
            if let remote = remoteByRelative[file.relativePath] {
                if remote.sha == file.sha {
                    unchanged += 1
                } else {
                    toUpdate.append((file: file, remote: remote))
                }
            } else {
                toAdd.append(file)
            }
        }

        var toRemove: [RemoteFile] = []
        for remote in remoteByRelative.values where localByRelative[remote.relativePath] == nil {
            toRemove.append(remote)
        }
        toRemove.sort { $0.repoPath < $1.repoPath }

        let finalUnchanged = max(0, unchanged - seededUnchangedToRemove)

        if toAdd.isEmpty && toUpdate.isEmpty && toRemove.isEmpty {
            return PushResult(
                branch: branch,
                folderInRepo: subfolder,
                added: seededAdded,
                updated: 0,
                removed: 0,
                unchanged: finalUnchanged,
                commitSHA: firstCommitSHA,
                repositoryWasEmpty: repositoryWasEmpty
            )
        }

        let filesToUpload = toAdd + toUpdate.map { $0.file }
        var blobSHAs: [String: String] = [:]
        let uploadTotal = filesToUpload.count
        var uploadIndex = 0
        for file in filesToUpload {
            let fraction = 0.12 + (Double(uploadIndex) / Double(max(uploadTotal, 1))) * 0.55
            await progress(SyncProgress(
                title: "Uploading files",
                detail: "\(uploadIndex + 1) of \(uploadTotal): \(file.relativePath)",
                fraction: fraction
            ))
            let blob = try await client.createBlob(owner: owner, repo: repoName, data: file.data)
            blobSHAs[file.relativePath] = blob.sha
            uploadIndex += 1
        }

        var mutations: [TreeMutation] = []
        for file in toAdd {
            guard let sha = blobSHAs[file.relativePath] else {
                throw SyncError.message("Could not upload \(file.relativePath). Try again.")
            }
            mutations.append(TreeMutation(path: file.repoPath, mode: "100644", type: "blob", sha: sha))
        }
        for item in toUpdate {
            guard let sha = blobSHAs[item.file.relativePath] else {
                throw SyncError.message("Could not upload \(item.file.relativePath). Try again.")
            }
            mutations.append(TreeMutation(path: item.remote.repoPath, mode: item.remote.mode, type: "blob", sha: sha))
        }
        for remote in toRemove {
            mutations.append(TreeMutation(path: remote.repoPath, mode: remote.mode, type: "blob", sha: nil))
        }

        await progress(SyncProgress(
            title: "Building tree",
            detail: "Added: \(toAdd.count) · Updated: \(toUpdate.count) · Removed: \(toRemove.count)",
            fraction: 0.72
        ))
        let newTree = try await client.createTree(owner: owner, repo: repoName, baseTree: baseTreeSHA, entries: mutations)

        await progress(SyncProgress(title: "Creating commit", detail: "Saving changes on GitHub…", fraction: 0.82))
        let newCommit = try await client.createCommit(
            owner: owner,
            repo: repoName,
            message: message,
            tree: newTree.sha,
            parents: [parentSHA]
        )

        await progress(SyncProgress(title: "Updating branch", detail: branch, fraction: 0.92))
        do {
            try await client.updateRef(owner: owner, repo: repoName, branch: branch, sha: newCommit.sha)
        } catch let error as GitHubError {
            throw mapRefError(error, branch: branch)
        }

        await progress(SyncProgress(title: "Push complete", detail: branch, fraction: 1))
        return PushResult(
            branch: branch,
            folderInRepo: subfolder,
            added: seededAdded + toAdd.count,
            updated: toUpdate.count,
            removed: toRemove.count,
            unchanged: finalUnchanged,
            commitSHA: newCommit.sha,
            repositoryWasEmpty: repositoryWasEmpty
        )
    }

    // MARK: - Pull

    func pull(
        repo: GitHubRepo,
        branch rawBranch: String,
        folderURL: URL,
        subfolder rawSubfolder: String,
        progress: @escaping @Sendable (SyncProgress) async -> Void
    ) async throws -> PullResult {
        let branch = try validateBranch(rawBranch)
        let subfolder = try validateSubfolder(rawSubfolder)
        let owner = repo.ownerLogin
        let repoName = repo.name

        let access = folderURL.startAccessingSecurityScopedResource()
        defer {
            if access { folderURL.stopAccessingSecurityScopedResource() }
        }

        await progress(SyncProgress(title: "Checking branch", detail: "Reading \(branch) on GitHub…", fraction: 0.02))
        let referenceState = try await resolveReference(owner: owner, repo: repoName, branch: branch)

        let commitSHA: String
        switch referenceState {
        case .emptyRepository:
            return PullResult(
                branch: branch,
                folderInRepo: subfolder,
                newFiles: 0,
                overwritten: 0,
                unchanged: 0,
                remoteFiles: 0,
                repositoryWasEmpty: true
            )
        case .existing(let sha):
            commitSHA = sha
        }

        let snapshot = try await loadSnapshot(owner: owner, repo: repoName, commitSHA: commitSHA, subfolder: subfolder)
        let files = snapshot.remoteFiles.values.sorted { $0.relativePath < $1.relativePath }
        if files.isEmpty {
            return PullResult(
                branch: branch,
                folderInRepo: subfolder,
                newFiles: 0,
                overwritten: 0,
                unchanged: 0,
                remoteFiles: 0,
                repositoryWasEmpty: false
            )
        }

        try ensureFolderExists(folderURL)

        var newFiles = 0
        var overwritten = 0
        var unchanged = 0
        let total = files.count

        for (index, remote) in files.enumerated() {
            let fraction = 0.06 + (Double(index) / Double(total)) * 0.88
            await progress(SyncProgress(
                title: "Downloading files",
                detail: "\(index + 1) of \(total): \(remote.relativePath)",
                fraction: fraction
            ))
            try Task.checkCancellation()
            let data = try await client.downloadBlob(owner: owner, repo: repoName, sha: remote.sha)
            let destination = try localURL(folderURL: folderURL, relativePath: remote.relativePath)
            do {
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let existing = try? Data(contentsOf: destination) {
                    if existing == data {
                        unchanged += 1
                        continue
                    }
                    overwritten += 1
                } else {
                    newFiles += 1
                }
                try data.write(to: destination, options: .atomic)
            } catch {
                throw SyncError.message("Could not write \"\(remote.relativePath)\" in the local folder: \(error.localizedDescription)")
            }
        }

        await progress(SyncProgress(title: "Pull complete", detail: "\(newFiles) new · \(overwritten) overwritten", fraction: 1))
        return PullResult(
            branch: branch,
            folderInRepo: subfolder,
            newFiles: newFiles,
            overwritten: overwritten,
            unchanged: unchanged,
            remoteFiles: total,
            repositoryWasEmpty: false
        )
    }

    // MARK: - Branch lookup

    private func resolveReference(owner: String, repo: String, branch: String) async throws -> ReferenceState {
        do {
            let reference = try await client.getRef(owner: owner, repo: repo, branch: branch)
            return .existing(commitSHA: reference.object.sha)
        } catch let error as GitHubError {
            guard let status = error.statusCode, [404, 409, 422].contains(status) else {
                throw error
            }
            let message = error.serverMessage.lowercased()
            if status == 409 && message.contains("empty") {
                return .emptyRepository
            }
            if let hasAny = try? await client.hasAnyBranch(owner: owner, repo: repo) {
                if !hasAny {
                    return .emptyRepository
                }
                if status == 404 || status == 422 {
                    throw SyncError.message("Branch \"\(branch)\" was not found in \(owner)/\(repo). Choose another branch.")
                }
            }
            throw error
        }
    }

    private func loadSnapshot(owner: String, repo: String, commitSHA: String, subfolder: String) async throws -> BranchSnapshot {
        let commit = try await client.getCommit(owner: owner, repo: repo, sha: commitSHA)
        let tree = try await client.getTree(owner: owner, repo: repo, sha: commit.tree.sha, recursive: true)
        if tree.truncated == true {
            throw SyncError.message("This repository has too many files for Folder Sync to read safely. GitHub cut off the file list.")
        }

        var files: [String: RemoteFile] = [:]
        for entry in tree.tree where entry.type == "blob" {
            guard let relative = relativeRemotePath(repoPath: entry.path, subfolder: subfolder) else {
                continue
            }
            guard let safeRelative = safeRelativePath(relative) else {
                throw SyncError.message("GitHub returned an unsafe file path: \(entry.path)")
            }
            if RepoPath.hasIgnoredComponent(safeRelative) {
                continue
            }
            files[safeRelative] = RemoteFile(
                repoPath: entry.path,
                relativePath: safeRelative,
                sha: entry.sha,
                mode: entry.mode ?? "100644"
            )
        }

        return BranchSnapshot(commitSHA: commit.sha, treeSHA: tree.sha, remoteFiles: files)
    }

    // MARK: - Local folder access

    private func scanLocalFiles(folderURL: URL, subfolder: String) throws -> [LocalFile] {
        try ensureFolderExists(folderURL)

        var results: [LocalFile] = []
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        let keySet = Set(keys)

        func walk(_ directory: URL, prefix: String) throws {
            let children: [URL]
            do {
                children = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys, options: [])
            } catch {
                throw SyncError.message("Could not read the folder \"\(directory.lastPathComponent)\": \(error.localizedDescription)")
            }

            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let name = child.lastPathComponent
                if RepoPath.ignoredNames.contains(name) { continue }
                let relative = prefix.isEmpty ? name : prefix + "/" + name

                let values: URLResourceValues
                do {
                    values = try child.resourceValues(forKeys: keySet)
                } catch {
                    throw SyncError.message("Could not read \"\(relative)\": \(error.localizedDescription)")
                }
                if values.isSymbolicLink == true { continue }
                if values.isDirectory == true {
                    try walk(child, prefix: relative)
                    continue
                }
                guard values.isRegularFile == true else { continue }

                let data: Data
                do {
                    data = try Data(contentsOf: child)
                } catch {
                    throw SyncError.message("Could not read \"\(relative)\": \(error.localizedDescription)")
                }
                let repoPath = RepoPath.join(subfolder, relative)
                results.append(LocalFile(
                    relativePath: relative,
                    repoPath: repoPath,
                    data: data,
                    sha: Self.gitBlobSHA(for: data)
                ))
            }
        }

        try walk(folderURL, prefix: "")
        results.sort { $0.relativePath < $1.relativePath }
        return results
    }

    private func ensureFolderExists(_ folderURL: URL) throws {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: folderURL.path, isDirectory: &isDirectory)
        guard exists, isDirectory.boolValue else {
            throw SyncError.message("The local folder is not available. Choose the folder again.")
        }
    }

    private func localURL(folderURL: URL, relativePath: String) throws -> URL {
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw SyncError.message("Unsafe file path from GitHub: \(relativePath)")
        }
        var url = folderURL
        for part in parts {
            url.appendPathComponent(part, isDirectory: false)
        }
        return url
    }

    // MARK: - Path helpers

    private func validateBranch(_ raw: String) throws -> String {
        let branch = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !branch.isEmpty else {
            throw SyncError.message("Choose a branch first.")
        }
        return branch
    }

    private func validateSubfolder(_ raw: String) throws -> String {
        guard let normalized = RepoPath.validateSubfolder(raw) else {
            throw SyncError.message("The subfolder path is not valid. Do not use '..', '.git', or '.DS_Store'.")
        }
        return normalized
    }

    private func relativeRemotePath(repoPath: String, subfolder: String) -> String? {
        if subfolder.isEmpty {
            return repoPath
        }
        let prefix = subfolder + "/"
        guard repoPath.hasPrefix(prefix) else { return nil }
        let relative = String(repoPath.dropFirst(prefix.count))
        return relative.isEmpty ? nil : relative
    }

    private func safeRelativePath(_ path: String) -> String? {
        guard !path.isEmpty, !path.hasPrefix("/") else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        for part in parts {
            if part.isEmpty || part == "." || part == ".." {
                return nil
            }
        }
        return path
    }

    private func mapRefError(_ error: GitHubError, branch: String) -> Error {
        guard let status = error.statusCode, status == 409 || status == 422 else {
            return error
        }
        let message = error.serverMessage
        let lower = message.lowercased()
        let conflict = lower.contains("fast forward")
            || lower.contains("fast-forward")
            || lower.contains("reference does not exist")
            || lower.contains("reference already exists")
            || lower.contains("object does not exist")
            || lower.contains("sha")
        if conflict {
            return SyncError.message("Could not update branch \"\(branch)\". The branch changed on GitHub or the update was rejected. Pull first, then push again. (GitHub: \(message))")
        }
        let detail = message.isEmpty ? "unknown reason" : message
        return SyncError.message("GitHub rejected the branch update for \"\(branch)\": \(detail)")
    }

    /// Git blob SHA-1, so local files can be compared with GitHub tree entries without downloading them.
    private static func gitBlobSHA(for data: Data) -> String {
        var hasher = Insecure.SHA1()
        hasher.update(data: Data("blob \(data.count)\u{0}".utf8))
        hasher.update(data: data)
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
