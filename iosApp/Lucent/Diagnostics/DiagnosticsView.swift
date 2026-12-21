import SwiftUI

/// View, share and clear Lucent's diagnostic logs. Reached from the capabilities screen (ⓘ).
struct DiagnosticsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var files: [URL] = []
    @State private var selected: URL?
    @State private var text = ""
    @State private var exportURL: URL?
    @State private var detailed = LogStore.shared.detailed
    @State private var confirmClear = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Detailed logging", isOn: $detailed)
                        .onChange(of: detailed) { _, on in
                            LogStore.shared.detailed = on
                            AppLog.info("Detailed logging \(on ? "on" : "off")")
                        }
                    if let exportURL {
                        ShareLink(item: exportURL) {
                            Label("Share all logs", systemImage: "square.and.arrow.up")
                        }
                    }
                    Button("Clear logs", role: .destructive) { confirmClear = true }
                } footer: {
                    Text("Logs stay on this iPhone and are deleted after 14 days. They record what Lensora did (settings, recordings, errors, crashes), never photos, video, sound or location. Share them only with people you trust to read them. Detailed logging adds every setting change; turn it on while chasing a problem.")
                }

                Section("Files") {
                    if files.isEmpty {
                        Text("No logs yet.").foregroundStyle(Palette.quiet)
                    }
                    ForEach(files, id: \.self) { file in
                        Button {
                            open(file)
                        } label: {
                            HStack {
                                Image(systemName: file.pathExtension == "json" || file.lastPathComponent.hasPrefix("crash")
                                      ? "exclamationmark.triangle" : "doc.text")
                                Text(file.lastPathComponent).font(.system(.footnote, design: .monospaced))
                                Spacer()
                                Text(size(of: file)).font(.caption).foregroundStyle(Palette.quiet)
                            }
                        }
                        .foregroundStyle(Palette.ink)
                    }
                }

                if selected != nil {
                    Section("Last 400 lines") {
                        Text(text)
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .navigationTitle("Diagnostics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
            .confirmationDialog("Delete all Lensora logs and crash reports?", isPresented: $confirmClear,
                                titleVisibility: .visible) {
                Button("Delete logs", role: .destructive) {
                    LogStore.shared.removeAll()
                    AppLog.info("Logs cleared by user")
                    reload()
                }
            }
            .task { reload() }
        }
        .preferredColorScheme(.dark)
    }

    private func reload() {
        files = LogStore.shared.files()
        exportURL = LogStore.shared.exportBundle()
        selected = nil
        text = ""
    }

    private func open(_ file: URL) {
        selected = file
        let content = (try? String(contentsOf: file, encoding: .utf8)) ?? "(could not read this file)"
        text = content.split(separator: "\n", omittingEmptySubsequences: false).suffix(400).joined(separator: "\n")
    }

    private func size(of file: URL) -> String {
        let bytes = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int64 ?? 0
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
