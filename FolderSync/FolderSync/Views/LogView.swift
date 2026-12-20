import SwiftUI
import UIKit

struct LogView: View {
    @EnvironmentObject private var app: AppState
    @State private var copied = false
    @State private var showClearConfirm = false

    var body: some View {
        NavigationStack {
            Group {
                if app.logs.isEmpty {
                    ContentUnavailableView(
                        "No Log Entries",
                        systemImage: "list.bullet.rectangle",
                        description: Text("Push, pull, sync, sign-in, and folder actions appear here.")
                    )
                } else {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(app.logs) { entry in
                                LogRow(entry: entry)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                    .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
                }
            }
            .navigationTitle("Log")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !app.logs.isEmpty {
                        Button(role: .destructive) {
                            showClearConfirm = true
                        } label: {
                            Image(systemName: "trash")
                        }
                        .accessibilityLabel("Clear log")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        copyLog()
                    } label: {
                        Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .disabled(app.logs.isEmpty)
                    .accessibilityLabel(copied ? "Log copied" : "Copy log")
                }
            }
            .confirmationDialog("Clear all log entries?", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("Clear log", role: .destructive) {
                    app.clearLogs()
                }
                Button("Cancel", role: .cancel) {}
            }
            .overlay(alignment: .bottom) {
                if copied {
                    Label("Log copied to clipboard", systemImage: "checkmark.circle.fill")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 12)
                        .transition(.opacity)
                }
            }
        }
    }

    private func copyLog() {
        UIPasteboard.general.string = app.logText
        copied = true
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            copied = false
        }
    }
}

private struct LogRow: View {
    let entry: LogEntry

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: entry.level.systemImage)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(levelColor)
                .frame(width: 24, height: 24)
                .background(levelColor.opacity(0.12), in: Circle())

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(entry.title)
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                    Text(AppFormat.timeString(entry.date))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Text(AppFormat.dateTimeString(entry.date))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if !entry.detail.isEmpty {
                    Text(entry.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    private var levelColor: Color {
        switch entry.level {
        case .info: return AppTheme.accent
        case .success: return .green
        case .error: return .red
        }
    }
}
