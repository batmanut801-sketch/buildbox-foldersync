import Foundation

// MARK: - GitHub API models

struct GitHubUser: Codable, Equatable, Sendable {
    let id: Int
    let login: String
    let name: String?
}

struct GitHubRepo: Codable, Equatable, Hashable, Identifiable, Sendable {
    struct Owner: Codable, Equatable, Hashable, Sendable {
        let login: String
    }

    let id: Int
    let name: String
    let fullName: String
    let owner: Owner
    let defaultBranch: String
    let isPrivate: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, owner
        case fullName = "full_name"
        case defaultBranch = "default_branch"
        case isPrivate = "private"
    }

    var ownerLogin: String { owner.login }
}

struct GitHubBranch: Codable, Equatable, Identifiable, Sendable {
    let name: String
    var id: String { name }
}

struct GitObject: Decodable, Equatable, Sendable {
    let sha: String
    let type: String?
}

struct GitRefResponse: Decodable, Equatable, Sendable {
    let ref: String?
    let object: GitObject
}

struct GitCommitDetail: Decodable, Equatable, Sendable {
    let sha: String
    let tree: GitObject
}

struct GitTreeEntry: Decodable, Equatable, Sendable {
    let path: String
    let mode: String?
    let type: String?
    let sha: String
    let size: Int?
}

struct GitTreeResponse: Decodable, Equatable, Sendable {
    let sha: String
    let tree: [GitTreeEntry]
    let truncated: Bool?
}

struct ShaResponse: Decodable, Equatable, Sendable {
    let sha: String
}

struct ContentsPutResponse: Decodable, Equatable, Sendable {
    let commit: ShaResponse
}

struct APIErrorBody: Decodable {
    let message: String?
}

// MARK: - Errors

enum GitHubError: LocalizedError, Sendable {
    case invalidURL
    case invalidResponse
    case decoding(String)
    case network(String)
    case http(status: Int, message: String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "The GitHub request could not be built."
        case .invalidResponse:
            return "GitHub sent an unexpected response. Try again."
        case .decoding:
            return "GitHub sent data that Folder Sync could not read."
        case .network(let detail):
            return "Network error: \(detail) Check your connection and try again."
        case .http(let status, let message):
            let detail = message.trimmingCharacters(in: .whitespacesAndNewlines)
            let clean = detail.isEmpty ? "No details from GitHub." : detail
            switch status {
            case 401:
                return "GitHub sign-in failed. The token is not valid or has expired. Save a new token in Settings."
            case 403:
                if detail.lowercased().contains("rate limit") {
                    return "GitHub rate limit reached. Wait a few minutes and try again."
                }
                return "GitHub refused the request (403): \(clean)"
            case 404:
                return "GitHub could not find this item (404): \(clean)"
            case 409:
                return "GitHub reported a conflict (409): \(clean)"
            case 422:
                return "GitHub rejected the request (422): \(clean)"
            default:
                return "GitHub returned an error (\(status)): \(clean)"
            }
        }
    }

    var statusCode: Int? {
        if case .http(let status, _) = self { return status }
        return nil
    }

    var serverMessage: String {
        if case .http(_, let message) = self { return message }
        return ""
    }
}

enum SyncError: LocalizedError, Sendable {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text):
            return text
        }
    }
}

func userFacingMessage(_ error: Error) -> String {
    if error is CancellationError {
        return "The operation was cancelled."
    }
    if let localized = error as? LocalizedError, let description = localized.errorDescription, !description.isEmpty {
        return description
    }
    return error.localizedDescription
}

// MARK: - Path helpers

enum RepoPath {
    static let ignoredNames: Set<String> = [".DS_Store", ".git"]

    /// Returns the clean subfolder path, or nil when the path is unsafe.
    static func normalize(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "" }
        let replaced = trimmed.replacingOccurrences(of: "\\", with: "/")
        var parts: [String] = []
        for part in replaced.split(separator: "/", omittingEmptySubsequences: true) {
            let value = String(part)
            if value == "." { continue }
            if value == ".." { return nil }
            parts.append(value)
        }
        return parts.joined(separator: "/")
    }

    /// Returns a clean subfolder path, or nil when it is unsafe or contains an ignored name.
    static func validateSubfolder(_ raw: String) -> String? {
        guard let normalized = normalize(raw) else { return nil }
        if hasIgnoredComponent(normalized) { return nil }
        return normalized
    }

    static func hasIgnoredComponent(_ path: String) -> Bool {
        path.split(separator: "/").contains { ignoredNames.contains(String($0)) }
    }

    static func join(_ base: String, _ child: String) -> String {
        if base.isEmpty { return child }
        if child.isEmpty { return base }
        return base + "/" + child
    }
}

// MARK: - Sync models

enum SyncDirection: String, CaseIterable, Identifiable, Sendable {
    case pushOnly
    case pullOnly
    case sync

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pushOnly: return "Push only"
        case .pullOnly: return "Pull only"
        case .sync: return "Sync"
        }
    }

    var verb: String {
        switch self {
        case .pushOnly: return "Push"
        case .pullOnly: return "Pull"
        case .sync: return "Sync"
        }
    }

    var actionTitle: String {
        switch self {
        case .pushOnly: return "Push now"
        case .pullOnly: return "Pull now"
        case .sync: return "Sync now"
        }
    }

    var systemImage: String {
        switch self {
        case .pushOnly: return "arrow.up.circle.fill"
        case .pullOnly: return "arrow.down.circle.fill"
        case .sync: return "arrow.triangle.2.circlepath"
        }
    }

    var summary: String {
        switch self {
        case .pushOnly:
            return "Upload new and changed files to GitHub. Files deleted locally are removed from the repo inside the synced path."
        case .pullOnly:
            return "Download files from GitHub into the local folder. Local files with the same name are overwritten. Extra local files stay."
        case .sync:
            return "Push first, then pull. The result shows what each step did."
        }
    }
}

struct SyncProgress: Equatable, Sendable {
    let title: String
    let detail: String
    let fraction: Double?
}

struct SkippedFile: Equatable, Sendable {
    let path: String
    let reason: String
}

struct PushResult: Equatable, Sendable {
    let branch: String
    let folderInRepo: String
    let added: Int
    let updated: Int
    let removed: Int
    let unchanged: Int
    let commitSHA: String?
    let repositoryWasEmpty: Bool
    let fileLog: [String]
    let skipped: [SkippedFile]

    var hasChanges: Bool { added + updated + removed > 0 }

    var pathLabel: String {
        folderInRepo.isEmpty ? "Whole branch" : folderInRepo
    }

    var summary: String {
        if !hasChanges {
            return repositoryWasEmpty
                ? "No local files to push. The repository is still empty."
                : "No changes. The branch already matches the local folder."
        }
        var parts: [String] = []
        if added > 0 { parts.append("added \(TextFormat.files(added))") }
        if updated > 0 { parts.append("updated \(TextFormat.files(updated))") }
        if removed > 0 { parts.append("removed \(TextFormat.files(removed))") }
        let action = (repositoryWasEmpty && updated == 0 && removed == 0) ? "Repository initialized" : "Branch updated"
        return "\(action): " + parts.joined(separator: ", ") + "."
    }

    var footnote: String {
        var parts = ["Branch: \(branch)", "Path in repo: \(pathLabel)"]
        if let commitSHA {
            parts.append("Commit: \(commitSHA.prefix(7))")
        }
        return parts.joined(separator: " · ")
    }

    var logLine: String {
        var lines = ["\(summary) Added: \(added), updated: \(updated), removed: \(removed), unchanged: \(unchanged). \(footnote)"]
        lines.append(contentsOf: fileLog)
        for item in skipped {
            lines.append("skipped \(item.path): \(item.reason)")
        }
        return lines.joined(separator: "\n")
    }
}

struct PullResult: Equatable, Sendable {
    let branch: String
    let folderInRepo: String
    let newFiles: Int
    let overwritten: Int
    let unchanged: Int
    let remoteFiles: Int
    let repositoryWasEmpty: Bool
    let fileLog: [String]
    let skipped: [SkippedFile]

    var pathLabel: String {
        folderInRepo.isEmpty ? "Whole branch" : folderInRepo
    }

    var summary: String {
        if repositoryWasEmpty {
            return "The repository is empty. Nothing to pull."
        }
        if remoteFiles == 0 {
            return "No files found at this path. Nothing to pull."
        }
        if newFiles == 0 && overwritten == 0 {
            if !skipped.isEmpty {
                return "No files were written. \(TextFormat.files(skipped.count)) skipped."
            }
            return "No changes. Local files already match GitHub."
        }
        var parts: [String] = []
        if newFiles > 0 { parts.append("downloaded \(TextFormat.files(newFiles))") }
        if overwritten > 0 { parts.append("overwrote \(TextFormat.files(overwritten))") }
        return TextFormat.capitalizeFirst(parts.joined(separator: " and ")) + "."
    }

    var footnote: String {
        "Branch: \(branch) · Path in repo: \(pathLabel)"
    }

    var logLine: String {
        var lines = ["\(summary) New: \(newFiles), overwritten: \(overwritten), unchanged: \(unchanged). \(footnote)"]
        lines.append(contentsOf: fileLog)
        for item in skipped {
            lines.append("skipped \(item.path): \(item.reason)")
        }
        return lines.joined(separator: "\n")
    }
}

struct OperationOutcome: Equatable, Sendable {
    let date: Date
    let direction: SyncDirection
    var push: PushResult?
    var pull: PullResult?
    var error: String?

    var isSuccess: Bool { error == nil }

    var title: String {
        isSuccess ? "\(direction.verb) complete" : "\(direction.verb) failed"
    }

    var logDetail: String {
        var lines: [String] = []
        if let push {
            lines.append("Push: \(push.logLine)")
        }
        if let pull {
            lines.append("Pull: \(pull.logLine)")
        }
        if let error {
            lines.append("Error: \(error)")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Log models

enum LogLevel: String, Codable, Sendable {
    case info
    case success
    case error

    var label: String {
        switch self {
        case .info: return "Info"
        case .success: return "Success"
        case .error: return "Error"
        }
    }

    var systemImage: String {
        switch self {
        case .info: return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }
}

struct LogEntry: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let date: Date
    let level: LogLevel
    let title: String
    let detail: String
}

// MARK: - Formatting helpers

enum TextFormat {
    static func files(_ count: Int) -> String {
        "\(count) \(count == 1 ? "file" : "files")"
    }

    static func capitalizeFirst(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }
}

enum AppFormat {
    private static let dateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    static func dateTimeString(_ date: Date) -> String {
        dateTimeFormatter.string(from: date)
    }

    static func timeString(_ date: Date) -> String {
        timeFormatter.string(from: date)
    }
}
