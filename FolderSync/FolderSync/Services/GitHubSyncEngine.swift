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

    private struct LocalScan: Sendable {
        let files: [LocalFile]
        let skipped: [SkippedFile]
    }

    private struct BranchSnapshot: Sendable {
        let commitSHA: String
        let treeSHA: String
        let remoteFiles: [String: RemoteFile]
        let skipped: [SkippedFile]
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
        let scan = try scanLocalFiles(folderURL: folderURL, subfolder: subfolder)
        let localFiles = scan.files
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
        var seededRelativePath: String?
        var repositoryWasEmpty = false
        var snapshotSkipped: [SkippedFile] = []

        switch referenceState {
        case .existing(let commitSHA):
            let snapshot = try await loadSnapshot(owner: owner, repo: repoName, commitSHA: commitSHA, subfolder: subfolder)
            parentSHA = snapshot.commitSHA
            baseTreeSHA = snapshot.treeSHA
            remoteByRelative = snapshot.remoteFiles
            snapshotSkipped = snapshot.skipped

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
                    repositoryWasEmpty: true,
                    fileLog: [],
                    skipped: mergeSkipped(scan.skipped, [])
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
            snapshotSkipped = snapshot.skipped
            firstCommitSHA = firstCommit.sha
            seededAdded = 1
            seededUnchangedToRemove = 1
            seededRelativePath = firstFile.relativePath
        }

        var toAdd: [LocalFile] = []
        var toUpdate: [(file: LocalFile, remote: RemoteFile)] = []
        var unchangedFiles: [LocalFile] = []
        for file in localFiles {
            if let remote = remoteByRelative[file.relativePath] {
                if remote.sha == file.sha {
                    unchangedFiles.append(file)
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

        let finalUnchanged = max(0, unchangedFiles.count - seededUnchangedToRemove)
        let skippedFiles = mergeSkipped(snapshotSkipped, scan.skipped)

        if localFiles.isEmpty && toRemove.isEmpty {
            return PushResult(
                branch: branch,
                folderInRepo: subfolder,
                added: seededAdded,
                updated: 0,
                removed: 0,
                unchanged: finalUnchanged,
                commitSHA: firstCommitSHA,
                repositoryWasEmpty: repositoryWasEmpty,
                fileLog: [],
                skipped: skippedFiles
            )
        }

        // Upload every local file on every push. Do not skip a blob because its SHA matches the remote.
        let filesToUpload = localFiles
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

        // Set a tree entry for every local file, including files whose SHA matched.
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
            mutations.append(TreeMutation(path: item.remote.repoPath, mode: "100644", type: "blob", sha: sha))
        }
        for file in unchangedFiles {
            guard let sha = blobSHAs[file.relativePath] else {
                throw SyncError.message("Could not upload \(file.relativePath). Try again.")
            }
            mutations.append(TreeMutation(path: file.repoPath, mode: "100644", type: "blob", sha: sha))
        }
        for remote in toRemove {
            mutations.append(TreeMutation(path: remote.repoPath, mode: remote.mode, type: "blob", sha: nil))
        }

        var fileLog: [String] = []
        fileLog.append(contentsOf: toAdd.map { "added \($0.repoPath)" })
        fileLog.append(contentsOf: toUpdate.map { "updated \($0.remote.repoPath)" })
        fileLog.append(contentsOf: toRemove.map { "removed \($0.repoPath)" })
        for file in unchangedFiles {
            if file.relativePath == seededRelativePath {
                fileLog.append("added \(file.repoPath)")
            } else {
                fileLog.append("unchanged \(file.repoPath)")
            }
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
            repositoryWasEmpty: repositoryWasEmpty,
            fileLog: fileLog,
            skipped: skippedFiles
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
                repositoryWasEmpty: true,
                fileLog: [],
                skipped: []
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
                repositoryWasEmpty: false,
                fileLog: [],
                skipped: snapshot.skipped
            )
        }

        try ensureFolderExists(folderURL)

        var newFiles = 0
        var overwritten = 0
        var fileLog: [String] = []
        var skippedFiles: [SkippedFile] = snapshot.skipped
        let total = files.count
        let fileManager = FileManager.default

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
            let parent = destination.deletingLastPathComponent()
            let filename = destination.lastPathComponent

            do {
                try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
            } catch {
                let reason = "Could not create the folder: \(error.localizedDescription)"
                skippedFiles.append(SkippedFile(path: remote.relativePath, reason: reason))
                continue
            }

            var notes: [String] = []
            var hadCaseVariant = false
            if let variant = caseVariantName(in: parent, matching: filename) {
                hadCaseVariant = true
                let variantURL = parent.appendingPathComponent(variant, isDirectory: false)
                do {
                    try fileManager.removeItem(at: variantURL)
                    notes.append("removed old local file \"\(variant)\" because its name differs only by upper or lower case")
                } catch {
                    notes.append("could not remove old local file \"\(variant)\": \(error.localizedDescription)")
                }
            }

            let existed = fileManager.fileExists(atPath: destination.path) || hadCaseVariant

            // Always write the remote file, even if the local file has the same content.
            var firstWriteError: Error?
            do {
                try data.write(to: destination, options: .atomic)
            } catch {
                firstWriteError = error
            }
            if let firstError = firstWriteError {
                if fileManager.fileExists(atPath: destination.path) {
                    do {
                        try fileManager.removeItem(at: destination)
                        notes.append("removed the old file first because the atomic replace failed: \(firstError.localizedDescription)")
                    } catch {
                        let reason = "Could not remove the old local file: \(error.localizedDescription). The replace failed: \(firstError.localizedDescription)"
                        skippedFiles.append(SkippedFile(path: remote.relativePath, reason: reason))
                        continue
                    }
                }
                do {
                    try data.write(to: destination, options: .atomic)
                } catch {
                    let reason = "Could not write the file: \(error.localizedDescription)"
                    skippedFiles.append(SkippedFile(path: remote.relativePath, reason: reason))
                    continue
                }
            }

            let noteText = notes.isEmpty ? "" : " (\(notes.joined(separator: "; ")))"
            if existed {
                overwritten += 1
                fileLog.append("overwritten \(remote.relativePath)\(noteText)")
            } else {
                newFiles += 1
                fileLog.append("new \(remote.relativePath)\(noteText)")
            }
        }

        await progress(SyncProgress(title: "Pull complete", detail: "\(newFiles) new · \(overwritten) overwritten", fraction: 1))
        return PullResult(
            branch: branch,
            folderInRepo: subfolder,
            newFiles: newFiles,
            overwritten: overwritten,
            unchanged: 0,
            remoteFiles: total,
            repositoryWasEmpty: false,
            fileLog: fileLog,
            skipped: skippedFiles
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
        var skipped: [SkippedFile] = []
        for entry in tree.tree where entry.type == "blob" {
            guard let relative = relativeRemotePath(repoPath: entry.path, subfolder: subfolder) else {
                continue
            }
            guard let safeRelative = safeRelativePath(relative) else {
                throw SyncError.message("GitHub returned an unsafe file path: \(entry.path)")
            }
            if RepoPath.hasIgnoredComponent(safeRelative) {
                skipped.append(SkippedFile(path: safeRelative, reason: ".git and .DS_Store are not synced."))
                continue
            }
            files[safeRelative] = RemoteFile(
                repoPath: entry.path,
                relativePath: safeRelative,
                sha: entry.sha,
                mode: entry.mode ?? "100644"
            )
        }

        return BranchSnapshot(commitSHA: commit.sha, treeSHA: tree.sha, remoteFiles: files, skipped: skipped)
    }

    // MARK: - Local folder access

    private func scanLocalFiles(folderURL: URL, subfolder: String) throws -> LocalScan {
        try ensureFolderExists(folderURL)

        var files: [LocalFile] = []
        var skipped: [SkippedFile] = []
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
                let relative = prefix.isEmpty ? name : prefix + "/" + name
                if RepoPath.ignoredNames.contains(name) {
                    skipped.append(SkippedFile(path: relative, reason: ".git and .DS_Store are not synced."))
                    continue
                }

                let values: URLResourceValues
                do {
                    values = try child.resourceValues(forKeys: keySet)
                } catch {
                    throw SyncError.message("Could not read \"\(relative)\": \(error.localizedDescription)")
                }
                if values.isSymbolicLink == true {
                    skipped.append(SkippedFile(path: relative, reason: "Symbolic links are not uploaded."))
                    continue
                }
                if values.isDirectory == true {
                    try walk(child, prefix: relative)
                    continue
                }
                guard values.isRegularFile == true else {
                    skipped.append(SkippedFile(path: relative, reason: "Only regular files are uploaded."))
                    continue
                }

                let data: Data
                do {
                    data = try Data(contentsOf: child)
                } catch {
                    throw SyncError.message("Could not read \"\(relative)\": \(error.localizedDescription)")
                }
                let repoPath = RepoPath.join(subfolder, relative)
                files.append(LocalFile(
                    relativePath: relative,
                    repoPath: repoPath,
                    data: data,
                    sha: Self.gitBlobSHA(for: data)
                ))
            }
        }

        try walk(folderURL, prefix: "")
        files.sort { $0.relativePath < $1.relativePath }
        skipped.sort { $0.path < $1.path }
        return LocalScan(files: files, skipped: skipped)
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

    /// Returns the name of an existing entry in the folder whose name differs only by upper or lower case.
    private func caseVariantName(in directory: URL, matching name: String) -> String? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return nil
        }
        let lower = name.lowercased()
        return names.first { $0 != name && $0.lowercased() == lower }
    }

    private func mergeSkipped(_ first: [SkippedFile], _ second: [SkippedFile]) -> [SkippedFile] {
        var seen = Set<String>()
        var merged: [SkippedFile] = []
        for item in first + second {
            let key = item.path + "\u{0}" + item.reason
            if seen.insert(key).inserted {
                merged.append(item)
            }
        }
        return merged.sorted { $0.path < $1.path }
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

    /// Git blob SHA-1, used only to label a file as updated or unchanged in the report.
    private static func gitBlobSHA(for data: Data) -> String {
        var hasher = Insecure.SHA1()
        hasher.update(data: Data("blob \(data.count)\u{0}".utf8))
        hasher.update(data: data)
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
