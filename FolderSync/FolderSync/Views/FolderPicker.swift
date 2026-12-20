import Foundation
import SwiftUI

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
                if name.hasPrefix(".") { continue }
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
