# Folder Sync

A native SwiftUI app for iPhone (iOS 17+) that pushes, pulls, or syncs one local folder with a GitHub repository. It uses only the GitHub REST API over HTTPS. It does not run git commands.

- Bundle ID: `com.webrap.foldersync`
- Display name: Folder Sync
- Language: English
- Dependencies: none (SwiftUI, Foundation, CryptoKit, Security)

## What it does

- **Token sign-in:** Paste a GitHub fine-grained token in Settings. Contents read and write is enough. The token is saved in the iOS Keychain, never in files or logs.
- **Repository picker:** Loads repositories for the token and shows them in a searchable list. Pick a repository, then pick a branch. The default branch is filled in. You can switch repository later.
- **App folder (default):** The app turns on Files sharing and creates a `Sync` folder in `Documents` on first start. In Files, put files in `On My iPhone > Folder Sync > Sync`. In the app, tap **Use app folder**, open the folder (nested folders work), and tap **Use this folder**. This needs no system picker and no bookmark. The chosen relative path is saved, so it stays after restart.
- **Other folders:** The **Choose folder** button still opens the system Files folder picker. The app starts security-scoped access, keeps access with a default bookmark, and shows the folder name and path right away. Cancel and picker errors are written to the log.
- **Pick with browser:** Opens a full-screen page with a local folder input (`webkitdirectory`). The page sends each file to the app in small base64 chunks. The app copies the files into `Documents/Imported/<folder>` and selects that folder automatically. Hidden files and folders (names that start with a dot) are copied, except `.git` and `.DS_Store`. If Safari does not list hidden files, the page sends a note and the log says so. The limit is 500 files and 100 MB in total. The import stops before copying if the limit is passed, and a file over 100 MB shows a clear error. Progress and Done lines show in the page, and the import writes log lines with file count and total size.
- **Direction:** Push only (default), Pull only, or Sync (push, then pull).
- **Push:** One commit that makes the selected branch match the local folder inside the synced path. On every push, the app uploads a blob for every local file and sets its tree entry, so changed files are always overwritten on GitHub. Adds new files, updates changed files, and removes files deleted locally. A repo file whose name differs only by upper or lower case is removed and the local name is added. With a subfolder path, only files under that path are touched. Hidden files and folders are included, except `.git` and `.DS_Store`. The log has one line per file: `added`, `updated`, `removed`, or `unchanged`. Uses the Git Data API: blobs, tree with `base_tree`, commit, then update the branch ref. Empty repositories are seeded with the first file through the Contents API.
- **Pull:** Downloads every file from the branch (or the subfolder path) and always writes it to the local folder with an atomic replace, even if the content is the same. Extra local files stay. If a local file has a name that differs only by upper or lower case, the old file is removed first and the new one is written. If an atomic replace fails, the app removes the old file and writes the new one again. The log has one line per file. Hidden files and folders are included, except `.git` and `.DS_Store`.
- **Sync:** Push first, then pull. The result shows what each step did.
- **Result and log:** Shows added, updated, removed, new, overwritten, and unchanged counts, or a clear error. Shows skipped files with the reason when any file is skipped. Shows a Last sync line with date and time. The Log tab lists recent actions, errors, and one line per file and has a Copy button.

## Build and release

The GitHub Actions workflow at `.github/workflows/build-ipa.yml` runs on push to `main` and on manual dispatch:

1. Runs `xcodebuild` for the `FolderSync` scheme in Release for generic iOS with `CODE_SIGNING_ALLOWED=NO`. The app version is `1.0.<run_number>` and the build number is `<run_number>`.
2. Copies `FolderSync.app` into `Payload/` and zips it as `FolderSync-unsigned.ipa`.
3. Publishes the IPA in a GitHub release tagged `ipa-<run_number>`.

The IPA is unsigned. Sign it with your own certificate and provisioning profile before installing it.

## Signing and installing

Use your preferred sideloading tool to sign `FolderSync-unsigned.ipa` with a provisioning profile that allows the bundle ID `com.webrap.foldersync`. The app needs no special entitlements. Folder access is granted by the system Files picker.

## GitHub token

Create a fine-grained token at <https://github.com/settings/personal-access-tokens/new>:

- Repository access: Only select repositories (or All repositories).
- Repository permissions: Contents = Read and write. Metadata = Read-only is added automatically.

A classic token with the `repo` scope also works. For a classic token, the repository picker lists all repositories the account can access.

## Limits

- A push is a single commit. If the branch moves on GitHub during a push, the update is rejected. Pull first, then push again.
- A pull never deletes local files. Use Push or Sync to remove files from the repository.
- With no subfolder, the whole branch is the synced path. A push removes repository files that are missing locally.
- Repositories whose recursive tree GitHub truncates are refused to avoid incomplete or unsafe pushes.
- No background sync. Each operation runs while the app is open.
- The system folder picker may not return a folder on some iOS versions. Use the app folder or Pick with browser option when that happens.
- Pick with browser copies files into the app Documents folder. It does not link the original folder. Importing a folder with the same name replaces the earlier copy in `Documents/Imported`.
