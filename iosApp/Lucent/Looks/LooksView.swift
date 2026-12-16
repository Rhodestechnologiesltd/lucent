import SwiftUI
import UniformTypeIdentifiers

/// Choose, import and remove `.cube` looks.
struct LooksView: View {
    let model: CameraModel
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false
    @State private var working = false
    @State private var errorText: String?

    private static let cubeType = UTType(filenameExtension: "cube", conformingTo: .data) ?? .data

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LookRow(title: "None",
                            subtitle: "The viewfinder shows the camera's own colours.",
                            isSelected: model.looks.selectedID == nil) {
                        Task { await model.chooseLook(nil) }
                    }
                    ForEach(model.looks.entries) { entry in
                        LookRow(title: entry.name, subtitle: nil, isSelected: model.looks.selectedID == entry.id) {
                            Task { await model.chooseLook(entry.id) }
                        }
                    }
                    .onDelete { offsets in
                        let doomed = offsets.map { model.looks.entries[$0] }
                        for entry in doomed { model.looks.delete(entry) }
                        Task { await model.chooseLook(model.looks.selectedID) }
                    }
                } footer: {
                    Text("A look changes the viewfinder only. Your photos are saved without it. Swipe left on a look to remove it.")
                }

                Section {
                    Toggle("Also save a copy with the look", isOn: Binding(
                        get: { model.looks.saveBakedCopy },
                        set: { model.looks.saveBakedCopy = $0 }))
                    .tint(Palette.quiet)
                } footer: {
                    Text("When on, each photo is saved twice: your original, and a separate HEIF copy with the look applied.")
                }

                if let errorText {
                    Section {
                        Text(errorText).foregroundStyle(Palette.warning)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.matte)
            .navigationTitle("Looks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        importing = true
                    } label: {
                        Label("Import .cube", systemImage: "plus")
                    }
                    .disabled(working)
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [Self.cubeType], allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first { Task { await importLook(from: url) } }
                case .failure(let error):
                    errorText = error.localizedDescription
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func importLook(from url: URL) async {
        working = true
        defer { working = false }
        do {
            let entry = try await model.looks.importCube(from: url)
            errorText = nil
            await model.chooseLook(entry.id)
        } catch {
            errorText = "Could not import this file: \(error.localizedDescription)"
        }
    }
}

private struct LookRow: View {
    let title: String
    let subtitle: String?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Palette.ink)
                    if let subtitle {
                        Text(subtitle).font(.footnote).foregroundStyle(Palette.quiet)
                    }
                }
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark").foregroundStyle(Palette.ink)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .listRowBackground(Color(white: 0.08))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
