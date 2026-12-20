import SwiftUI

struct ResultPanel: View {
    let outcome: OperationOutcome

    private var isSuccess: Bool { outcome.isSuccess }
    private var accent: Color { isSuccess ? .green : .red }
    private var showStepTitles: Bool { outcome.push != nil && outcome.pull != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: isSuccess ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .font(.title3)
                    .foregroundStyle(accent)
                Text(outcome.title)
                    .font(.headline)
                Spacer(minLength: 8)
                Text(AppFormat.timeString(outcome.date))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let push = outcome.push {
                if showStepTitles {
                    stepHeader("Push", systemImage: "arrow.up.circle.fill")
                }
                PushResultView(result: push)
            }

            if let pull = outcome.pull {
                if showStepTitles {
                    stepHeader("Pull", systemImage: "arrow.down.circle.fill")
                }
                PullResultView(result: pull)
            }

            if let error = outcome.error {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                    Text(error)
                        .font(.subheadline)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(accent.opacity(0.25), lineWidth: 1)
        )
    }

    private func stepHeader(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .tracking(0.6)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 2)
    }
}

struct PushResultView: View {
    let result: PushResult
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(result.summary)
                .font(.subheadline.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: columns, spacing: 8) {
                StatTile(value: result.added, label: "Added", tint: .green)
                StatTile(value: result.updated, label: "Updated", tint: .blue)
                StatTile(value: result.removed, label: "Removed", tint: .orange)
                StatTile(value: result.unchanged, label: "Unchanged", tint: Color.secondary)
            }
            Text(result.footnote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SkippedFilesView(skipped: result.skipped)
        }
    }
}

struct PullResultView: View {
    let result: PullResult
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(result.summary)
                .font(.subheadline.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: columns, spacing: 8) {
                StatTile(value: result.newFiles, label: "New", tint: .green)
                StatTile(value: result.overwritten, label: "Overwritten", tint: .blue)
                StatTile(value: result.unchanged, label: "Unchanged", tint: Color.secondary)
            }
            Text(result.footnote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SkippedFilesView(skipped: result.skipped)
        }
    }
}

struct SkippedFilesView: View {
    let skipped: [SkippedFile]

    var body: some View {
        if !skipped.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Skipped files (\(skipped.count))")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                ForEach(skipped.indices, id: \.self) { index in
                    Text("\(skipped[index].path): \(skipped[index].reason)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }
}
