import Foundation

/// A tree change for POST /git/trees. A nil sha is encoded as JSON null to remove the path.
struct TreeMutation: Encodable, Sendable {
    let path: String
    let mode: String
    let type: String
    let sha: String?

    enum CodingKeys: String, CodingKey {
        case path, mode, type, sha
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(path, forKey: .path)
        try container.encode(mode, forKey: .mode)
        try container.encode(type, forKey: .type)
        if let sha {
            try container.encode(sha, forKey: .sha)
        } else {
            try container.encodeNil(forKey: .sha)
        }
    }
}

/// Minimal GitHub REST client. Uses only HTTPS requests to api.github.com.
struct GitHubClient: @unchecked Sendable {
    let token: String
    let session: URLSession
    private let baseURL = URL(string: "https://api.github.com")!

    init(token: String, session: URLSession = .shared) {
        self.token = token
        self.session = session
    }

    // MARK: - Account and repositories

    func getAuthenticatedUser() async throws -> GitHubUser {
        try await send(method: "GET", path: "/user")
    }

    func listRepositories() async throws -> [GitHubRepo] {
        var all: [GitHubRepo] = []
        var seen = Set<Int>()
        for page in 1...5 {
            let query = [
                URLQueryItem(name: "affiliation", value: "owner,collaborator,organization_member"),
                URLQueryItem(name: "sort", value: "updated"),
                URLQueryItem(name: "per_page", value: "100"),
                URLQueryItem(name: "page", value: String(page))
            ]
            let batch: [GitHubRepo] = try await send(method: "GET", path: "/user/repos", query: query)
            for repo in batch where !seen.contains(repo.id) {
                seen.insert(repo.id)
                all.append(repo)
            }
            if batch.count < 100 { break }
        }
        return all
    }

    func listBranches(owner: String, repo: String) async throws -> [GitHubBranch] {
        var all: [GitHubBranch] = []
        var seen = Set<String>()
        for page in 1...3 {
            let query = [
                URLQueryItem(name: "per_page", value: "100"),
                URLQueryItem(name: "page", value: String(page))
            ]
            let batch: [GitHubBranch] = try await send(
                method: "GET",
                path: repoBase(owner: owner, repo: repo) + "/branches",
                query: query
            )
            for branch in batch where !seen.contains(branch.name) {
                seen.insert(branch.name)
                all.append(branch)
            }
            if batch.count < 100 { break }
        }
        return all
    }

    func hasAnyBranch(owner: String, repo: String) async throws -> Bool {
        let batch: [GitHubBranch] = try await send(
            method: "GET",
            path: repoBase(owner: owner, repo: repo) + "/branches",
            query: [URLQueryItem(name: "per_page", value: "1")]
        )
        return !batch.isEmpty
    }

    // MARK: - Git Data API

    func getRef(owner: String, repo: String, branch: String) async throws -> GitRefResponse {
        try await send(
            method: "GET",
            path: repoBase(owner: owner, repo: repo) + "/git/ref/heads/" + Self.encodePath(branch)
        )
    }

    func getCommit(owner: String, repo: String, sha: String) async throws -> GitCommitDetail {
        try await send(
            method: "GET",
            path: repoBase(owner: owner, repo: repo) + "/git/commits/" + Self.encodeSegment(sha)
        )
    }

    func getTree(owner: String, repo: String, sha: String, recursive: Bool = true) async throws -> GitTreeResponse {
        var query: [URLQueryItem] = []
        if recursive {
            query.append(URLQueryItem(name: "recursive", value: "1"))
        }
        return try await send(
            method: "GET",
            path: repoBase(owner: owner, repo: repo) + "/git/trees/" + Self.encodeSegment(sha),
            query: query
        )
    }

    func createBlob(owner: String, repo: String, data: Data) async throws -> ShaResponse {
        let body = try encodeBody(CreateBlobRequest(content: data.base64EncodedString(), encoding: "base64"))
        return try await send(method: "POST", path: repoBase(owner: owner, repo: repo) + "/git/blobs", body: body)
    }

    func createTree(owner: String, repo: String, baseTree: String?, entries: [TreeMutation]) async throws -> ShaResponse {
        let body = try encodeBody(CreateTreeRequest(baseTree: baseTree, tree: entries))
        return try await send(method: "POST", path: repoBase(owner: owner, repo: repo) + "/git/trees", body: body)
    }

    func createCommit(owner: String, repo: String, message: String, tree: String, parents: [String]) async throws -> ShaResponse {
        let body = try encodeBody(CreateCommitRequest(message: message, tree: tree, parents: parents))
        return try await send(method: "POST", path: repoBase(owner: owner, repo: repo) + "/git/commits", body: body)
    }

    func updateRef(owner: String, repo: String, branch: String, sha: String) async throws {
        let body = try encodeBody(UpdateRefRequest(sha: sha, force: false))
        let _: GitRefResponse = try await send(
            method: "PATCH",
            path: repoBase(owner: owner, repo: repo) + "/git/refs/heads/" + Self.encodePath(branch),
            body: body
        )
    }

    func createRef(owner: String, repo: String, branch: String, sha: String) async throws {
        let body = try encodeBody(CreateRefRequest(ref: "refs/heads/\(branch)", sha: sha))
        let _: GitRefResponse = try await send(
            method: "POST",
            path: repoBase(owner: owner, repo: repo) + "/git/refs",
            body: body
        )
    }

    /// Seeds an empty repository through the Contents API. GitHub rejects Git Data API writes until the first commit exists.
    func uploadFirstFile(owner: String, repo: String, path: String, data: Data, message: String) async throws -> ShaResponse {
        let body = try encodeBody(ContentsPutRequest(message: message, content: data.base64EncodedString()))
        let response: ContentsPutResponse = try await send(
            method: "PUT",
            path: repoBase(owner: owner, repo: repo) + "/contents/" + Self.encodePath(path),
            body: body
        )
        return response.commit
    }

    func downloadBlob(owner: String, repo: String, sha: String) async throws -> Data {
        try await sendData(
            method: "GET",
            path: repoBase(owner: owner, repo: repo) + "/git/blobs/" + Self.encodeSegment(sha),
            accept: "application/vnd.github.raw+json"
        )
    }

    // MARK: - Request plumbing

    private func repoBase(owner: String, repo: String) -> String {
        "/repos/\(Self.encodeSegment(owner))/\(Self.encodeSegment(repo))"
    }

    private static func encodeSegment(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private static func encodePath(_ value: String) -> String {
        value.split(separator: "/", omittingEmptySubsequences: true)
            .map { encodeSegment(String($0)) }
            .joined(separator: "/")
    }

    private func makeURL(path: String, query: [URLQueryItem]) throws -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw GitHubError.invalidURL
        }
        components.percentEncodedPath = path.hasPrefix("/") ? path : "/" + path
        if !query.isEmpty {
            components.queryItems = query
        }
        guard let url = components.url else {
            throw GitHubError.invalidURL
        }
        return url
    }

    private func makeRequest(
        method: String,
        path: String,
        query: [URLQueryItem],
        body: Data?,
        accept: String?
    ) throws -> URLRequest {
        let url = try makeURL(path: path, query: query)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 120
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(accept ?? "application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("FolderSync", forHTTPHeaderField: "User-Agent")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func sendData(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: Data? = nil,
        accept: String? = nil
    ) async throws -> Data {
        let request = try makeRequest(method: method, path: path, query: query, body: body, accept: accept)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            if error.code == .cancelled {
                throw CancellationError()
            }
            throw GitHubError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw GitHubError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            let message = (try? JSONDecoder().decode(APIErrorBody.self, from: data))?.message ?? ""
            throw GitHubError.http(status: http.statusCode, message: message)
        }
        return data
    }

    private func send<T: Decodable>(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: Data? = nil,
        accept: String? = nil
    ) async throws -> T {
        let data = try await sendData(method: method, path: path, query: query, body: body, accept: accept)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw GitHubError.decoding(error.localizedDescription)
        }
    }

    private func encodeBody<T: Encodable>(_ value: T) throws -> Data {
        do {
            return try JSONEncoder().encode(value)
        } catch {
            throw SyncError.message("Could not prepare the GitHub request.")
        }
    }
}

private struct CreateBlobRequest: Encodable {
    let content: String
    let encoding: String
}

private struct CreateTreeRequest: Encodable {
    let baseTree: String?
    let tree: [TreeMutation]

    enum CodingKeys: String, CodingKey {
        case baseTree = "base_tree"
        case tree
    }
}

private struct CreateCommitRequest: Encodable {
    let message: String
    let tree: String
    let parents: [String]
}

private struct UpdateRefRequest: Encodable {
    let sha: String
    let force: Bool
}

private struct CreateRefRequest: Encodable {
    let ref: String
    let sha: String
}

private struct ContentsPutRequest: Encodable {
    let message: String
    let content: String
}
