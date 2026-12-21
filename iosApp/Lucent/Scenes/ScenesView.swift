import Shared
import SwiftUI

/// Choose, edit, duplicate and reset scene profiles.
struct ScenesView: View {
    let model: CameraModel
    @Environment(\.dismiss) private var dismiss
    @State private var editing: SceneRecord?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    SceneRow(title: "None",
                             summary: "Everything automatic, or exactly as you set it.",
                             guidance: nil,
                             isActive: model.activeProfile == nil,
                             onSelect: { choose(nil) },
                             onEdit: nil)
                    ForEach(model.scenes.records) { record in
                        SceneRow(title: record.name + (model.scenes.isEdited(record.id) ? " (edited)" : ""),
                                 summary: summary(record),
                                 guidance: record.guidance.isEmpty ? nil : record.guidance,
                                 isActive: model.scenes.activeID == record.id,
                                 onSelect: { choose(record.id) },
                                 onEdit: { editing = record })
                    }
                } footer: {
                    Text("A profile only sets what it lists. Anything you change by hand afterwards stays yours, and its chip stops showing P.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.matte)
            .navigationTitle("Scenes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        let base = model.scenes.activeID.flatMap { model.scenes.record($0) }
                            ?? model.scenes.records.first
                        if let base { editing = model.scenes.duplicate(base) }
                    } label: {
                        Label("New profile", systemImage: "plus")
                    }
                }
            }
            .sheet(item: $editing) { record in
                SceneEditorView(
                    record: record,
                    isNew: model.scenes.record(record.id) == nil,
                    onSave: { saved in
                        model.scenes.save(saved)
                        if model.scenes.activeID == saved.id { choose(saved.id) }
                    },
                    onReset: record.builtIn ? {
                        model.scenes.resetBuiltIn(record.id)
                        if model.scenes.activeID == record.id { choose(record.id) }
                    } : nil,
                    onDelete: record.builtIn ? nil : {
                        model.scenes.delete(record.id)
                        if model.activeProfile?.profileId == record.id { choose(nil) }
                    })
            }
        }
        .preferredColorScheme(.dark)
    }

    private func choose(_ id: String?) {
        Task { await model.applyProfile(id) }
    }

    private func summary(_ record: SceneRecord) -> String {
        let changes = SceneEngine.shared.changes(profile: record.profile)
        if changes.isEmpty { return "No changes: fully automatic." }
        return changes.map { "\($0.control) \($0.value)" }.joined(separator: " · ")
    }
}

private struct SceneRow: View {
    let title: String
    let summary: String
    let guidance: String?
    let isActive: Bool
    let onSelect: () -> Void
    let onEdit: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.ink)
                        if isActive {
                            Image(systemName: "checkmark").foregroundStyle(Palette.ink)
                        }
                    }
                    Text(summary)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Palette.quiet)
                    if isActive, let guidance {
                        Text(guidance).font(.footnote).foregroundStyle(Palette.ink.opacity(0.8))
                            .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isActive ? .isSelected : [])

            if let onEdit {
                Button("Edit", action: onEdit)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Palette.ink)
                    .frame(minWidth: 44, minHeight: 44)
                    .buttonStyle(.borderless)
            }
        }
        .listRowBackground(Color(white: 0.08))
    }
}

/// Edit what a profile sets. Each setting can be left automatic.
struct SceneEditorView: View {
    @State var record: SceneRecord
    let isNew: Bool
    let onSave: (SceneRecord) -> Void
    let onReset: (() -> Void)?
    let onDelete: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    private let shutterChoices: [Double?] = [nil, 1.0 / 2000, 1.0 / 1000, 1.0 / 500, 1.0 / 250, 1.0 / 125, 1.0 / 60, 1.0 / 30, 1.0 / 15]
    private let steadyChoices: [Double?] = [nil, 1.0 / 8, 1.0 / 4, 1.0 / 2, 1.0]
    private let isoChoices: [Double?] = [nil, 400, 800, 1600, 3200, 6400]

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("Name", text: $record.name)
                        .disabled(record.builtIn)
                }

                Section {
                    Toggle("Exposure compensation", isOn: optionalBinding(\.exposureBiasEv, default: 0))
                    if let ev = record.exposureBiasEv {
                        Stepper(value: Binding(get: { ev }, set: { record.exposureBiasEv = ($0 * 3).rounded() / 3 }),
                                in: -2...2, step: 1.0 / 3) {
                            Text("\(ExposureMath.shared.formatEv(ev: ev)) EV").font(.system(.body, design: .monospaced))
                        }
                    }
                } footer: {
                    Text("Brightens or darkens automatic exposure. Has no effect while shutter priority is on.")
                }

                Section {
                    Picker("Shutter priority", selection: $record.shutterPrioritySeconds) {
                        ForEach(shutterChoices, id: \.self) { value in
                            Text(value.map { ExposureMath.shared.formatShutter(seconds: $0) } ?? "Off").tag(value)
                        }
                    }
                    if record.shutterPrioritySeconds != nil {
                        Picker("When held still", selection: $record.steadyShutterSeconds) {
                            ForEach(steadyChoices, id: \.self) { value in
                                Text(value.map { ExposureMath.shared.formatShutter(seconds: $0) } ?? "Same").tag(value)
                            }
                        }
                        Picker("ISO limit", selection: $record.maxIso) {
                            ForEach(isoChoices, id: \.self) { value in
                                Text(value.map { "\(Int($0))" } ?? "None").tag(value)
                            }
                        }
                    }
                } footer: {
                    Text("Lensora holds this shutter speed and adjusts ISO from the light meter about ten times a second. Neither iOS nor Android offers shutter priority directly.")
                }

                Section {
                    Toggle("Fixed white balance", isOn: optionalBinding(\.whiteBalanceKelvin, default: 5500))
                    if let kelvin = record.whiteBalanceKelvin {
                        Slider(value: Binding(get: { kelvin }, set: { record.whiteBalanceKelvin = ($0 / 100).rounded() * 100 }),
                               in: 2000...10000)
                        Text("\(Int(kelvin))K").font(.system(.body, design: .monospaced))
                    }
                    Toggle("Weight exposure to faces", isOn: $record.faceDrivenExposure)
                }

                if !record.guidance.isEmpty {
                    Section("About this profile") {
                        Text(record.guidance).font(.footnote)
                    }
                }

                if onReset != nil || (onDelete != nil && !isNew) {
                    Section {
                        if let onReset {
                            Button("Reset to Lensora's defaults") {
                                onReset()
                                dismiss()
                            }
                        }
                        if let onDelete, !isNew {
                            Button("Delete profile", role: .destructive) {
                                onDelete()
                                dismiss()
                            }
                        }
                    }
                }
            }
            .navigationTitle(isNew ? "New profile" : "Edit profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") {
                        if record.shutterPrioritySeconds == nil {
                            record.steadyShutterSeconds = nil
                            record.maxIso = nil
                        }
                        onSave(record)
                        dismiss()
                    }
                    .disabled(record.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    /// A toggle that switches an optional setting between "automatic" (nil) and a value.
    private func optionalBinding(_ keyPath: WritableKeyPath<SceneRecord, Double?>, default value: Double) -> Binding<Bool> {
        Binding(
            get: { record[keyPath: keyPath] != nil },
            set: { record[keyPath: keyPath] = $0 ? (record[keyPath: keyPath] ?? value) : nil })
    }
}
