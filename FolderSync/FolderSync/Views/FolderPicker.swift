import Foundation

/// Helpers for the SwiftUI folder importer.
enum FolderImport {
    /// True when the user closed the folder picker without choosing a folder.
    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let nsError = error as NSError
        return nsError.domain == NSCocoaErrorDomain && nsError.code == CocoaError.Code.userCancelled.rawValue
    }
}
