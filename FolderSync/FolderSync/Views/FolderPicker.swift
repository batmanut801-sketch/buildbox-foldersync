import Foundation
import SwiftUI
import WebKit

/// Helpers for the SwiftUI folder importer.
enum FolderImport {
    /// True when the user closed the folder picker without choosing a folder.
    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let nsError = error as NSError
        return nsError.domain == NSCocoaErrorDomain && nsError.code == CocoaError.Code.userCancelled.rawValue
    }
}

/// The app's Documents folder. It is visible in Files and needs no bookmark.
enum AppFolder {
    static let defaultFolderName = "Sync"

    static var documentsURL: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    }

    static var importedURL: URL? {
        documentsURL?.appendingPathComponent("Imported", isDirectory: true)
    }

    /// Returns a clean relative path inside Documents, or nil when the path is unsafe.
    static func normalize(_ raw: String) -> String? {
        if raw.isEmpty { return "" }
        if raw.hasPrefix("/") { return nil }
        var parts: [String] = []
        for part in raw.split(separator: "/", omittingEmptySubsequences: true) {
            let name = String(part)
            if name == "." || name == ".." { return nil }
            parts.append(name)
        }
        return parts.joined(separator: "/")
    }

    static func url(for relativePath: String) -> URL? {
        guard let normalized = normalize(relativePath), let documents = documentsURL else { return nil }
        if normalized.isEmpty { return documents }
        var url = documents
        for part in normalized.split(separator: "/") {
            url.appendPathComponent(String(part), isDirectory: true)
        }
        return url
    }

    static func folderName(for relativePath: String) -> String {
        let normalized = normalize(relativePath) ?? ""
        if normalized.isEmpty { return "Folder Sync" }
        return normalized.split(separator: "/").last.map(String.init) ?? defaultFolderName
    }

    static func filesDisplayPath(for relativePath: String) -> String {
        let normalized = normalize(relativePath) ?? ""
        if normalized.isEmpty { return "On My iPhone > Folder Sync" }
        let parts = normalized.split(separator: "/").map(String.init).joined(separator: " > ")
        return "On My iPhone > Folder Sync > \(parts)"
    }

    /// Creates Documents/Sync if it does not exist, so it shows in Files on first start.
    @discardableResult
    static func ensureDefaultFolder() throws -> URL {
        guard let documents = documentsURL else {
            throw AppFolderError.documentsUnavailable
        }
        let url = documents.appendingPathComponent(defaultFolderName, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

enum AppFolderError: LocalizedError {
    case documentsUnavailable

    var errorDescription: String? {
        "The app Documents folder is not available."
    }
}

private func formatByteCount(_ bytes: Int) -> String {
    if bytes >= 1024 * 1024 {
        return String(format: "%.1f MB", Double(bytes) / Double(1024 * 1024))
    }
    if bytes >= 1024 {
        return String(format: "%.1f KB", Double(bytes) / 1024)
    }
    return "\(bytes) bytes"
}

// MARK: - Browser import logs and folder selection

extension AppState {
    func browserImportStarted(rootName: String, fileCount: Int, totalBytes: Int) {
        addLog(
            level: .info,
            title: "Browser import started",
            detail: "Folder: \(rootName)\nFiles: \(fileCount)\nTotal size: \(formatByteCount(totalBytes))"
        )
    }

    @discardableResult
    func browserImportFinished(rootName: String, fileCount: Int, totalBytes: Int) -> Bool {
        addLog(
            level: .success,
            title: "Browser import complete",
            detail: "Folder: \(rootName)\nFiles written: \(fileCount)\nTotal size: \(formatByteCount(totalBytes))"
        )
        folderNotice = nil
        return setAppFolder(relativePath: "Imported/\(rootName)")
    }

    func browserImportFailed(_ message: String) {
        folderNotice = "Browser import failed: \(message)"
        addLog(level: .error, title: "Browser import failed", detail: message)
    }

    func browserImportNotice(_ message: String) {
        addLog(level: .info, title: message, detail: "")
    }

    func browserImportCancelled() {
        addLog(
            level: .info,
            title: "Browser import cancelled",
            detail: "The browser picker closed before the import finished."
        )
    }
}

// MARK: - In-app app folder browser

private struct AppFolderEntry: Identifiable, Hashable {
    let name: String
    let relativePath: String

    var id: String { relativePath }
}

/// In-app folder browser for the Documents folder. No system picker is used.
struct AppFolderPickerView: View {
    let onFinish: () -> Void

    var body: some View {
        NavigationStack {
            AppFolderListView(relativePath: "", onFinish: onFinish)
        }
    }
}

private struct AppFolderListView: View {
    let relativePath: String
    let onFinish: () -> Void

    @EnvironmentObject private var app: AppState
    @State private var subfolders: [AppFolderEntry] = []
    @State private var loadError: String?

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Folder Sync app folder")
                        .font(.subheadline.weight(.semibold))
                    Text(AppFolder.filesDisplayPath(for: relativePath))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("Put your files in the Folder Sync app folder in Files, then pick it here.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Subfolders") {
                if let loadError {
                    Text(loadError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                } else if subfolders.isEmpty {
                    Text("No subfolders here. Tap Use this folder to sync this folder.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(subfolders) { entry in
                        NavigationLink {
                            AppFolderListView(relativePath: entry.relativePath, onFinish: onFinish)
                        } label: {
                            Label(entry.name, systemImage: "folder.fill")
                        }
                    }
                }
            }

            Section {
                Text("Tap a folder to open it. Nested folders work too. When you are in the folder you want, tap Use this folder.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .navigationTitle(relativePath.isEmpty ? "App folder" : AppFolder.folderName(for: relativePath))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    app.addLog(
                        level: .info,
                        title: "App folder selection cancelled",
                        detail: "No folder was chosen. Tap Use app folder to try again."
                    )
                    onFinish()
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                Divider()
                Button {
                    if app.setAppFolder(relativePath: relativePath) {
                        onFinish()
                    }
                } label: {
                    Label("Use this folder", systemImage: "checkmark.circle.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .background(.bar)
        }
        .onAppear {
            loadSubfolders()
        }
    }

    private func loadSubfolders() {
        guard let directory = AppFolder.url(for: relativePath) else {
            loadError = "This folder path is not valid. Go back and pick another folder."
            return
        }

        do {
            let urls = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: []
            )
            var entries: [AppFolderEntry] = []
            for url in urls {
                let name = url.lastPathComponent
                if RepoPath.ignoredNames.contains(name) { continue }
                let values = try url.resourceValues(forKeys: [.isDirectoryKey])
                guard values.isDirectory == true else { continue }
                let childPath = relativePath.isEmpty ? name : relativePath + "/" + name
                entries.append(AppFolderEntry(name: name, relativePath: childPath))
            }
            entries.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            subfolders = entries
            loadError = nil
        } catch {
            let message = "Could not read this folder: \(error.localizedDescription)"
            loadError = message
            app.folderPickerFailed("Could not read the app folder: \(error.localizedDescription)")
        }
    }
}

// MARK: - Browser folder picker (WKWebView)

/// Full-screen sheet with the local FolderBrowser.html page.
struct BrowserPickerSheet: View {
    let onCancel: () -> Void
    let onImported: () -> Void

    @EnvironmentObject private var app: AppState

    var body: some View {
        NavigationStack {
            BrowserWebView(app: app, onImported: onImported)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Pick with browser")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") {
                            onCancel()
                        }
                    }
                }
        }
    }
}

struct BrowserWebView: UIViewRepresentable {
    let app: AppState
    let onImported: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(app: app, onImported: onImported)
    }

    func makeUIView(context: Context) -> WKWebView {
        let controller = WKUserContentController()
        controller.add(context.coordinator, name: "folderSync")

        let configuration = WKWebViewConfiguration()
        configuration.userContentController = controller
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.scrollView.bounces = false
        context.coordinator.webView = webView

        if let pageURL = Bundle.main.url(forResource: "FolderBrowser", withExtension: "html") {
            webView.loadFileURL(pageURL, allowingReadAccessTo: pageURL.deletingLastPathComponent())
        } else {
            context.coordinator.reportMissingPage()
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.app = app
        context.coordinator.onImported = onImported
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "folderSync")
        coordinator.closeOpenFiles()
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var app: AppState
        var onImported: () -> Void
        weak var webView: WKWebView?

        private var currentRoot: String?
        private var targetRootURL: URL?
        private var openHandles: [String: FileHandle] = [:]
        private var filesReceived = 0
        private var bytesReceived = 0
        private var failed = false

        init(app: AppState, onImported: @escaping () -> Void) {
            self.app = app
            self.onImported = onImported
        }

        func reportMissingPage() {
            app.browserImportFailed("The browser page is missing from the app.")
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "folderSync",
                  let body = message.body as? [String: Any],
                  let type = body["type"] as? String else {
                return
            }
            switch type {
            case "start":
                handleStart(body)
            case "chunk":
                handleChunk(body)
            case "notice":
                handleNotice(body)
            case "done":
                handleDone(body)
            case "error":
                handlePageError(body)
            default:
                break
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            reportLoadError(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            reportLoadError(error)
        }

        func closeOpenFiles() {
            for handle in openHandles.values {
                try? handle.close()
            }
            openHandles.removeAll()
        }

        private func reportLoadError(_ error: Error) {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
            app.browserImportFailed("Could not load the browser page: \(error.localizedDescription)")
        }

        private func handleStart(_ body: [String: Any]) {
            resetImport(removePartial: false)
            guard let root = body["root"] as? String,
                  isValidRootName(root),
                  let targetURL = AppFolder.importedURL?.appendingPathComponent(root, isDirectory: true) else {
                failImport("The folder name from the browser is not valid.", notifyPage: true)
                return
            }
            let fileCount = body["fileCount"] as? Int ?? 0
            let totalBytes = body["totalBytes"] as? Int ?? 0

            do {
                let fileManager = FileManager.default
                if fileManager.fileExists(atPath: targetURL.path) {
                    try fileManager.removeItem(at: targetURL)
                }
                try fileManager.createDirectory(at: targetURL, withIntermediateDirectories: true)
            } catch {
                failImport("Could not prepare the import folder: \(error.localizedDescription)", notifyPage: true)
                return
            }

            currentRoot = root
            targetRootURL = targetURL
            filesReceived = 0
            bytesReceived = 0
            failed = false
            app.browserImportStarted(rootName: root, fileCount: fileCount, totalBytes: totalBytes)
        }

        private func handleChunk(_ body: [String: Any]) {
            guard !failed,
                  let root = body["root"] as? String,
                  root == currentRoot,
                  let targetRootURL else {
                return
            }
            guard let name = body["name"] as? String,
                  let relativePath = body["relativePath"] as? String,
                  let base64 = body["base64"] as? String,
                  let last = body["last"] as? Bool else {
                failImport("The browser sent a file in the wrong format.", notifyPage: true)
                return
            }
            guard let safeRelative = safeRelativePath(relativePath),
                  let data = Data(base64Encoded: base64) else {
                failImport("Could not read \"\(name)\" from the browser. The path or file data is not valid.", notifyPage: true)
                return
            }

            do {
                let handle: FileHandle
                if let existing = openHandles[safeRelative] {
                    handle = existing
                } else {
                    let destination = destinationURL(root: targetRootURL, relativePath: safeRelative)
                    try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
                        failImport("Could not create \"\(name)\" in the import folder.", notifyPage: true)
                        return
                    }
                    handle = try FileHandle(forWritingTo: destination)
                    openHandles[safeRelative] = handle
                }
                if !data.isEmpty {
                    try handle.write(contentsOf: data)
                }
                bytesReceived += data.count
                if last {
                    try handle.close()
                    openHandles.removeValue(forKey: safeRelative)
                    filesReceived += 1
                }
            } catch {
                failImport("Could not write \"\(name)\": \(error.localizedDescription)", notifyPage: true)
            }
        }

        private func handleDone(_ body: [String: Any]) {
            guard !failed,
                  let root = body["root"] as? String,
                  root == currentRoot else {
                return
            }
            closeOpenFiles()
            let files = filesReceived
            let bytes = bytesReceived
            currentRoot = nil
            targetRootURL = nil
            if app.browserImportFinished(rootName: root, fileCount: files, totalBytes: bytes) {
                onImported()
            }
        }

        private func handleNotice(_ body: [String: Any]) {
            guard let message = body["message"] as? String, !message.isEmpty else { return }
            app.browserImportNotice(message)
        }

        private func handlePageError(_ body: [String: Any]) {
            let message = body["message"] as? String ?? "The browser could not copy the folder."
            failed = true
            resetImport(removePartial: true)
            app.browserImportFailed(message)
        }

        private func failImport(_ message: String, notifyPage: Bool) {
            failed = true
            resetImport(removePartial: true)
            app.browserImportFailed(message)
            if notifyPage {
                notifyPageError(message)
            }
        }

        private func resetImport(removePartial: Bool) {
            closeOpenFiles()
            if removePartial, let targetRootURL {
                try? FileManager.default.removeItem(at: targetRootURL)
            }
            currentRoot = nil
            targetRootURL = nil
            filesReceived = 0
            bytesReceived = 0
        }

        private func notifyPageError(_ message: String) {
            guard let webView else { return }
            let data = (try? JSONSerialization.data(withJSONObject: [message])) ?? Data()
            let json = String(data: data, encoding: .utf8) ?? "[\"\"]"
            let literal: String
            if json.hasPrefix("["), json.hasSuffix("]") {
                literal = String(json.dropFirst().dropLast())
            } else {
                literal = "\"Browser import failed.\""
            }
            webView.evaluateJavaScript("window.folderSyncAbort(\(literal))", completionHandler: nil)
        }

        private func isValidRootName(_ name: String) -> Bool {
            guard !name.isEmpty, name != ".", name != ".." else { return false }
            if RepoPath.ignoredNames.contains(name) { return false }
            return !name.contains("/")
        }

        private func safeRelativePath(_ path: String) -> String? {
            guard !path.isEmpty, !path.hasPrefix("/") else { return nil }
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            guard !parts.isEmpty else { return nil }
            for part in parts {
                if part.isEmpty || part == "." || part == ".." { return nil }
            }
            let cleaned = parts.joined(separator: "/")
            if RepoPath.hasIgnoredComponent(cleaned) { return nil }
            return cleaned
        }

        private func destinationURL(root: URL, relativePath: String) -> URL {
            var url = root
            for part in relativePath.split(separator: "/") {
                url.appendPathComponent(String(part), isDirectory: false)
            }
            return url
        }
    }
}
