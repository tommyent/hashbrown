import SwiftUI

struct LocalHistoryPanel: View {
    @ObservedObject var page: PageController
    let history: LocalHistory
    @State private var prompt: Prompt?

    private enum Prompt: Identifiable {
        case clear, disable, restore(LocalHistory.Version)
        var id: String {
            switch self {
            case .clear: "Clear Local History"
            case .disable: "Disable Local History"
            case .restore: "Restore Version"
            }
        }
    }

    private func confirm(_ prompt: Prompt) -> Alert {
        switch prompt {
        case .restore(let version):
            return Alert(title: Text("Restore the version from \(version.timestamp)?"),
                  message: Text("This replaces the current page, including any unsaved edits. You can undo the restore."),
                  primaryButton: .default(Text("Restore")) { page.restoreVersion(version.id) },
                  secondaryButton: .cancel())
        case .clear, .disable:
            let clear: Bool
            if case .clear = prompt { clear = true } else { clear = false }
            return Alert(title: Text("\(prompt.id) for this file?"),
                         message: Text(clear
                            ? "Remove previous versions from this Mac and start again with the latest saved text. Your file stays as it is."
                            : "Remove all stored versions of this file from this Mac and stop keeping new ones. Your file stays as it is."),
                         primaryButton: .destructive(Text(clear ? "Clear History" : "Disable and Clear")) { page.resetHistory(enabled: clear) },
                         secondaryButton: .cancel())
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("Local history").font(.title3.bold())
                Spacer()
                if history.enabled {
                    Menu {
                        Button("Clear Local History…") { prompt = .clear }
                        Button("Disable Local History…") { prompt = .disable }
                    } label: {
                        Label("Manage Local History", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
                Button { page.toggleHistory() } label: {
                    Label("Close Local History", systemImage: "xmark").labelStyle(.iconOnly)
                }.buttonStyle(.plain)
            }
            ViewThatFits(in: .vertical) {
                controls(compact: false)
                ScrollView { controls(compact: true) }
            }
        }
        .padding(16)
        .alert(item: $prompt, content: confirm)
    }

    private func controls(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                page.selectLocal(nil)
            } label: {
                HStack {
                    Image(systemName: "bookmark.fill")
                    VStack(alignment: .leading, spacing: 3) {
                        Text(history.reviewed ? "Last reviewed" : (history.enabled ? "Starting version" : "This session"))
                            .fontWeight(.semibold)
                        if let start = history.reference {
                            Text(start.timestamp).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if page.selectedLocalID == nil { Image(systemName: "checkmark") }
                }
                .padding(10)
                .background(Color(nsColor: page.theme.primary).opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(.plain)
            if history.enabled {
                Text("COMPARE WITH").font(.caption.bold()).kerning(0.8).foregroundStyle(.secondary)
                let versions = LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(history.versions) { version in versionRow(version) }
                }
                if compact { versions }
                else { ScrollView { versions }.frame(minHeight: 64) }
                if page.historyLimited {
                    Text("This version exceeds the space left after keeping the review point.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("Up to 30 versions or 16 MB on this Mac.").font(.caption).foregroundStyle(.secondary)
            } else if page.historyUnreadable {
                Text("Couldn’t read local history. Saved versions have been left untouched.")
            } else {
                Text("History is off for this file. Changes are compared only while it stays open.")
                    .foregroundStyle(.secondary)
                Button("Enable Local History") { page.resetHistory(enabled: true) }
                Spacer()
            }
            Divider()
            HStack {
                Button("Compare") { page.toggleDiff() }.help("Compare with Selected Version (⌃⌘D)")
                if history.enabled {
                    Button("Restore…") {
                        if let version = page.restorableVersion { prompt = .restore(version) }
                    }.disabled(page.restorableVersion == nil)
                }
            }
            Button("Mark Changes as Reviewed") { page.markReviewed() }
                .disabled(!page.canMarkReviewed)
                .help("Use the latest saved text as the starting point for future changes")
        }
    }

    private func versionRow(_ version: LocalHistory.Version) -> some View {
        let selected = page.selectedLocalID == version.id
        return Button {
            page.selectLocal(version.id)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(Color(nsColor: page.theme.accent))
                VStack(alignment: .leading, spacing: 3) {
                    Text(version.timestamp).fontWeight(.medium)
                    Text(version.origin.rawValue).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(9)
            .background(selected ? Color(nsColor: page.theme.primary).opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
