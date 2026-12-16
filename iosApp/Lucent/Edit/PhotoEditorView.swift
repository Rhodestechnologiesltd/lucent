import CoreImage
import Photos
import SwiftUI

/// A value carried between threads when its type is not marked Sendable (Core Image and
/// PhotoKit objects are used by one task at a time here).
final class Unchecked<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

/// Edits one photo in the library, non-destructively, like the Photos editor:
/// light and colour, crop and straighten, Lucent looks, and Auto.
struct PhotoEditorView: View {
    let asset: PHAsset
    /// The image already on screen: the editor opens on it instead of a spinner.
    var placeholder: UIImage?
    /// Called the moment Done is tapped, with the edited preview, while saving continues.
    var onPreview: (CGImage) -> Void = { _ in }
    /// Called when the edit is saved (or reverted): success, and a preview of the result.
    var onFinished: (Bool, CGImage?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var looks = LookLibrary()

    @State private var input: Unchecked<PHContentEditingInput>?
    @State private var fullBase: Unchecked<CIImage>?
    @State private var previewBase: Unchecked<CIImage>?
    @State private var autoSteps: [AutoStep] = []
    @State private var lookCube: LookCube?

    @State private var recipe = EditRecipe()
    @State private var startRecipe = EditRecipe()
    @State private var hasEdits = false

    @State private var rendered: UIImage?
    @State private var original: UIImage?
    @State private var showOriginal = false
    @State private var renderInFlight = false
    @State private var renderPending = false

    @State private var tab: Tab = .adjust
    @State private var tool: Tool = .exposure
    @State private var aspect: CropAspect = .free
    @State private var cropStart: CGRect?

    @State private var loading = true
    @State private var saving = false
    @State private var problem: String?
    @State private var confirmRevert = false

    enum Tab: String, CaseIterable { case adjust = "Adjust", crop = "Crop", looks = "Looks" }

    enum Tool: String, CaseIterable, Identifiable {
        case exposure, highlights, shadows, contrast, warmth, saturation
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
        var symbol: String {
            switch self {
            case .exposure: return "plusminus.circle"
            case .highlights: return "sun.max"
            case .shadows: return "circle.lefthalf.filled"
            case .contrast: return "circle.righthalf.filled"
            case .warmth: return "thermometer.medium"
            case .saturation: return "drop"
            }
        }
        var range: ClosedRange<Double> { self == .exposure ? -2...2 : -1...1 }
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ZStack {
                Color.black
                if loading {
                    if let placeholder {
                        Image(uiImage: placeholder)
                            .resizable()
                            .scaledToFit()
                            .padding(12)
                    }
                    ProgressView().tint(.white)
                } else if let problem {
                    Text(problem)
                        .font(.footnote)
                        .foregroundStyle(Palette.quiet)
                        .multilineTextAlignment(.center)
                        .padding(24)
                } else {
                    canvas
                }
                if saving {
                    Color.black.opacity(0.5)
                    ProgressView("Saving…").tint(.white).foregroundStyle(.white)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !loading && problem == nil {
                tools
            }
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .task { await load() }
        .onChange(of: recipe) { _, _ in renderPreview() }
        .onChange(of: tab) { _, _ in renderPreview() }
        .confirmationDialog("Revert to original?", isPresented: $confirmRevert, titleVisibility: .visible) {
            Button("Revert to Original", role: .destructive) { Task { await revert() } }
        } message: {
            Text("All edits to this photo are removed, including edits made in other apps.")
        }
    }

    // MARK: - Layout

    private var topBar: some View {
        HStack {
            Button("Cancel") { dismiss() }
                .foregroundStyle(Palette.ink)
            Spacer()
            if hasEdits {
                Button("Revert") { confirmRevert = true }
                    .foregroundStyle(Palette.warning)
                    .disabled(saving)
            }
            Spacer()
            Button {
                Task { await save() }
            } label: {
                Text("Done")
                    .font(.system(.body, weight: .semibold))
                    .foregroundStyle(Palette.onPlate)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 32)
                    .background(Palette.plate, in: Capsule())
            }
            .disabled(saving || loading || problem != nil)
        }
        .frame(minHeight: 44)
        .padding(.horizontal, 16)
    }

    private var canvas: some View {
        GeometryReader { geometry in
            let image = showOriginal ? original : rendered
            ZStack {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .accessibilityLabel(showOriginal ? "Original photo" : "Edited photo")
                }
                if tab == .crop, let image = rendered {
                    cropOverlay(imageSize: image.size, in: geometry.size)
                }
            }
            // Touch and hold to see the original, as in Photos.
            .onLongPressGesture(minimumDuration: 0.15, maximumDistance: 20, perform: {}, onPressingChanged: { pressing in
                if tab != .crop { showOriginal = pressing }
            })
        }
        .padding(12)
    }

    private var tools: some View {
        VStack(spacing: 10) {
            switch tab {
            case .adjust: adjustTools
            case .crop: cropTools
            case .looks: lookTools
            }
            Picker("Tool", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
        }
        .padding(.vertical, 10)
        .background(Palette.surround)
    }

    // MARK: - Adjust

    private var adjustTools: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    toolChip(symbol: "wand.and.stars", label: "Auto", selected: recipe.auto) {
                        recipe.auto.toggle()
                    }
                    ForEach(Tool.allCases) { item in
                        toolChip(symbol: item.symbol, label: item.label, selected: tool == item,
                                 changed: value(of: item) != 0) {
                            tool = item
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            HStack(spacing: 12) {
                Text(display(tool))
                    .font(.system(.footnote, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Palette.ink)
                    .frame(width: 64, alignment: .leading)
                Slider(value: binding(for: tool), in: tool.range)
                    .tint(Palette.ink)
                    .accessibilityLabel(tool.label)
                    .accessibilityValue(display(tool))
                Button("Reset") { setValue(0, for: tool) }
                    .font(.footnote)
                    .foregroundStyle(value(of: tool) == 0 ? Palette.textDisabled : Palette.ink)
                    .disabled(value(of: tool) == 0)
            }
            .padding(.horizontal, 16)
        }
    }

    private func toolChip(symbol: String, label: String, selected: Bool, changed: Bool = false,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 17))
                Text(label).font(.system(.caption2, weight: .semibold))
            }
            .foregroundStyle(selected ? Palette.onPlate : Palette.ink)
            .frame(width: 72, height: 52)
            .background(selected ? Palette.plate : Palette.deck, in: RoundedRectangle(cornerRadius: LucentSize.corner))
            .overlay(alignment: .topTrailing) {
                if changed && !selected {
                    Circle().fill(Palette.ink).frame(width: 5, height: 5).padding(6)
                }
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func value(of tool: Tool) -> Double {
        switch tool {
        case .exposure: return recipe.exposure
        case .highlights: return recipe.highlights
        case .shadows: return recipe.shadows
        case .contrast: return recipe.contrast
        case .warmth: return recipe.warmth
        case .saturation: return recipe.saturation
        }
    }

    private func setValue(_ value: Double, for tool: Tool) {
        switch tool {
        case .exposure: recipe.exposure = value
        case .highlights: recipe.highlights = value
        case .shadows: recipe.shadows = value
        case .contrast: recipe.contrast = value
        case .warmth: recipe.warmth = value
        case .saturation: recipe.saturation = value
        }
    }

    private func binding(for tool: Tool) -> Binding<Double> {
        Binding(get: { value(of: tool) }, set: { newValue in
            // A gentle snap to zero, so "no change" is easy to find again.
            setValue(abs(newValue) < 0.03 ? 0 : newValue, for: tool)
        })
    }

    private func display(_ tool: Tool) -> String {
        let v = value(of: tool)
        if tool == .exposure { return v == 0 ? "0 EV" : "\(SuggestionEngine.format(v)) EV" }
        let percent = Int((v * 100).rounded())
        return percent > 0 ? "+\(percent)" : "\(percent)"
    }

    // MARK: - Crop

    private var cropTools: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(CropAspect.allCases) { item in
                        Button {
                            aspect = item
                            applyAspect()
                        } label: {
                            Text(item.label)
                                .font(.system(.footnote, weight: .semibold))
                                .foregroundStyle(aspect == item ? Palette.onPlate : Palette.ink)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 34)
                                .background(aspect == item ? Palette.plate : Palette.deck, in: Capsule())
                                .frame(minHeight: 44)
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            HStack(spacing: 12) {
                Button {
                    recipe.quarterTurns = (recipe.quarterTurns + 1) % 4
                    recipe.crop = nil
                    applyAspect()
                } label: {
                    Image(systemName: "rotate.left")
                        .font(.system(size: 18))
                        .foregroundStyle(Palette.ink)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Rotate 90 degrees")
                Text("\(recipe.straighten >= 0 ? "+" : "")\(String(format: "%.1f", recipe.straighten))°")
                    .font(.system(.footnote, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Palette.ink)
                    .frame(width: 52)
                Slider(value: Binding(get: { recipe.straighten }, set: { recipe.straighten = abs($0) < 0.3 ? 0 : $0 }),
                       in: -15...15)
                    .tint(Palette.ink)
                    .accessibilityLabel("Straighten")
                Button("Reset") {
                    recipe.quarterTurns = 0
                    recipe.straighten = 0
                    recipe.crop = nil
                    aspect = .free
                }
                .font(.footnote)
                .foregroundStyle(recipe.hasGeometry ? Palette.ink : Palette.textDisabled)
                .disabled(!recipe.hasGeometry)
            }
            .padding(.horizontal, 16)
        }
    }

    private func applyAspect() {
        guard let size = rendered?.size else { return }
        recipe.crop = aspect == .free ? nil : EditGeometry.centredCrop(ratio: aspect.ratio(for: size), imageSize: size)
    }

    /// The crop frame over the (uncropped) picture: drag inside to move, drag a corner to resize.
    private func cropOverlay(imageSize: CGSize, in container: CGSize) -> some View {
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        let shown = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        let origin = CGPoint(x: (container.width - shown.width) / 2, y: (container.height - shown.height) / 2)
        let crop = recipe.crop ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        let frame = CGRect(x: origin.x + crop.minX * shown.width, y: origin.y + crop.minY * shown.height,
                           width: crop.width * shown.width, height: crop.height * shown.height)
        let ratio = aspect.ratio(for: imageSize)

        return ZStack(alignment: .topLeading) {
            // Dim what is cropped away.
            Path { path in
                path.addRect(CGRect(origin: origin, size: shown))
                path.addRect(frame)
            }
            .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)

            Rectangle()
                .strokeBorder(Color.white, lineWidth: 1.5)
                .overlay {
                    // Rule of thirds.
                    Path { path in
                        for i in 1...2 {
                            let x = frame.width * CGFloat(i) / 3, y = frame.height * CGFloat(i) / 3
                            path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: frame.height))
                            path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: frame.width, y: y))
                        }
                    }
                    .stroke(Color.white.opacity(0.35), lineWidth: 0.5)
                }
                .frame(width: frame.width, height: frame.height)
                .contentShape(Rectangle())
                .offset(x: frame.minX, y: frame.minY)
                .gesture(DragGesture()
                    .onChanged { value in
                        let start = cropStart ?? crop
                        cropStart = start
                        var moved = start
                        moved.origin.x += value.translation.width / shown.width
                        moved.origin.y += value.translation.height / shown.height
                        recipe.crop = EditGeometry.clamp(moved)
                    }
                    .onEnded { _ in cropStart = nil })
                .accessibilityLabel("Crop area")

            ForEach(0..<4, id: \.self) { corner in
                let point = CGPoint(x: corner % 2 == 0 ? frame.minX : frame.maxX,
                                    y: corner < 2 ? frame.minY : frame.maxY)
                Circle()
                    .fill(Color.white)
                    .frame(width: 18, height: 18)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .position(point)
                    .gesture(DragGesture()
                        .onChanged { value in
                            let start = cropStart ?? crop
                            cropStart = start
                            recipe.crop = resized(start, corner: corner,
                                                  dx: value.translation.width / shown.width,
                                                  dy: value.translation.height / shown.height,
                                                  ratio: ratio, imageSize: imageSize)
                        }
                        .onEnded { _ in cropStart = nil })
                    .accessibilityHidden(true)
            }
        }
        .frame(width: container.width, height: container.height, alignment: .topLeading)
    }

    /// Moves one corner (0 top-left, 1 top-right, 2 bottom-left, 3 bottom-right), keeping the
    /// opposite corner fixed and the chosen shape if there is one.
    private func resized(_ start: CGRect, corner: Int, dx: CGFloat, dy: CGFloat,
                         ratio: CGFloat?, imageSize: CGSize) -> CGRect {
        let left = corner % 2 == 0, top = corner < 2
        var minX = start.minX, maxX = start.maxX, minY = start.minY, maxY = start.maxY
        if left { minX += dx } else { maxX += dx }
        if top { minY += dy } else { maxY += dy }
        var rect = CGRect(x: min(minX, maxX), y: min(minY, maxY), width: abs(maxX - minX), height: abs(maxY - minY))
        if let ratio, imageSize.height > 0 {
            // In 0…1 units the shape's height follows from its width.
            let height = rect.width * imageSize.width / (imageSize.height * ratio)
            rect.size.height = height
            if top { rect.origin.y = start.maxY - height }
        }
        return EditGeometry.clamp(rect)
    }

    // MARK: - Looks

    private var lookTools: some View {
        VStack(spacing: 8) {
            if looks.entries.isEmpty {
                Text("Import looks (.cube files) from the camera's ⋯ menu › Looks.")
                    .font(.footnote)
                    .foregroundStyle(Palette.quiet)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .padding(.horizontal, 16)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        lookChip(title: "None", selected: recipe.lookID == nil) { chooseLook(nil) }
                        ForEach(looks.entries) { entry in
                            lookChip(title: entry.name, selected: recipe.lookID == entry.id) { chooseLook(entry) }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                if recipe.lookID != nil {
                    HStack(spacing: 12) {
                        Text("\(Int((recipe.lookAmount * 100).rounded()))%")
                            .font(.system(.footnote, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Palette.ink)
                            .frame(width: 52, alignment: .leading)
                        Slider(value: $recipe.lookAmount, in: 0...1)
                            .tint(Palette.ink)
                            .accessibilityLabel("Look strength")
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
    }

    private func lookChip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(.footnote, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(selected ? Palette.onPlate : Palette.ink)
                .padding(.horizontal, 12)
                .frame(minHeight: 34)
                .background(selected ? Palette.plate : Palette.deck, in: Capsule())
                .frame(minHeight: 44)
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func chooseLook(_ entry: LookLibrary.Entry?) {
        guard let entry else {
            lookCube = nil
            recipe.lookID = nil
            return
        }
        do {
            lookCube = try LookLoader.load(url: entry.url, id: entry.id)
            recipe.lookID = entry.id
            if recipe.lookAmount <= 0 { recipe.lookAmount = 1 }
        } catch {
            problemBanner("That look could not be loaded.")
        }
    }

    private func problemBanner(_ text: String) {
        AppLog.warning("Editor: \(text)", .ui)
    }

    // MARK: - Loading

    private func load() async {
        let box = await PhotoLibrary.editingInput(assetID: asset.localIdentifier)
        guard let input = box.value, let url = input.fullSizeImageURL,
              let image = CIImage(contentsOf: url) else {
            problem = "This photo could not be opened for editing. If it is in iCloud, check your connection."
            loading = false
            return
        }
        let full = image.oriented(forExifOrientation: input.fullSizeImageOrientation)
        let small = EditRenderer.downscaled(full, longSide: 1400)
        self.input = Unchecked(input)
        fullBase = Unchecked(full)
        previewBase = Unchecked(small)
        autoSteps = AutoStep.steps(for: small)

        // Reopen Lucent's own edit with every setting where it was.
        if let data = input.adjustmentData?.data, let saved = EditRecipe.decode(data) {
            recipe = saved
            startRecipe = saved
            if let id = saved.lookID, let entry = looks.entries.first(where: { $0.id == id }) {
                lookCube = try? LookLoader.load(url: entry.url, id: entry.id)
            }
        }
        hasEdits = PhotoLibrary.hasEdits(assetID: asset.localIdentifier)
        original = EditRenderer.cgImage(small).map { UIImage(cgImage: $0) }
        loading = false
        renderPreview()
    }

    // MARK: - Rendering

    /// Renders at most one preview at a time; while dragging, the newest settings are rendered
    /// next and the ones in between are skipped, so the picture keeps up with the finger.
    private func renderPreview() {
        guard let previewBase else { return }
        if renderInFlight {
            renderPending = true
            return
        }
        renderInFlight = true
        let job = Unchecked((recipe, previewBase.value, lookCube, autoSteps, tab != .crop))
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Unchecked<CGImage?> in
                let (recipe, base, look, auto, crop) = job.value
                let image = EditRenderer.render(recipe, image: base, look: look, auto: auto, includeCrop: crop)
                return Unchecked(EditRenderer.cgImage(image))
            }.value
            if let cg = result.value { rendered = UIImage(cgImage: cg) }
            renderInFlight = false
            if renderPending {
                renderPending = false
                renderPreview()
            }
        }
    }

    // MARK: - Saving

    /// Done: the edited preview shows at once and the editor closes; the full-size edit is
    /// written to the library in the background (a few seconds for 48 MP), like Photos does.
    private func save() async {
        guard let input, let fullBase, let previewBase else { return }
        if recipe == startRecipe {
            dismiss()
            return
        }
        let preview = EditRenderer.cgImage(EditRenderer.render(recipe, image: previewBase.value, look: lookCube,
                                                               auto: autoSteps))
        if let preview { onPreview(preview) }
        let assetID = asset.localIdentifier
        // Free version: a crop or straighten could cut the mark off, so it is drawn again.
        let remark = !SubscriptionManager.shared.isPro && (recipe.crop != nil || recipe.straighten != 0)
        let job = Unchecked((input.value, fullBase.value, recipe, lookCube))
        let finished = onFinished
        dismiss()

        // Not tied to this screen: it keeps going after the editor has closed.
        Task { @MainActor in
            let written: Unchecked<PHContentEditingOutput?> = await Task.detached(priority: .userInitiated) {
                let (input, full, recipe, look) = job.value
                let output = PHContentEditingOutput(contentEditingInput: input)
                guard let data = try? recipe.encoded() else { return Unchecked(nil) }
                output.adjustmentData = PHAdjustmentData(formatIdentifier: EditRecipe.formatIdentifier,
                                                         formatVersion: EditRecipe.formatVersion, data: data)
                let auto = recipe.auto ? AutoStep.steps(for: EditRenderer.downscaled(full, longSide: 1400)) : []
                let rendered = EditRenderer.render(recipe, image: full, look: look, auto: auto)
                let result = remark ? Watermark.marked(rendered) : rendered
                let space = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
                do {
                    try EditRenderer.context.writeJPEGRepresentation(
                        of: result, to: output.renderedContentURL, colorSpace: space,
                        options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.93])
                    return Unchecked(output)
                } catch {
                    return Unchecked(nil)
                }
            }.value
            guard let output = written.value else {
                AppLog.error("Rendering an edit failed", .ui)
                finished(false, nil)
                return
            }
            do {
                try await PhotoLibrary.commitEdit(Unchecked(output), assetID: assetID)
                AppLog.info("Photo edited", .ui)
                finished(true, preview)
            } catch {
                AppLog.error("Saving an edit failed: \(error.localizedDescription)", .ui)
                finished(false, nil)
            }
        }
    }

    private func revert() async {
        saving = true
        defer { saving = false }
        let assetID = asset.localIdentifier
        do {
            try await PhotoLibrary.revertEdits(assetID: assetID)
        } catch {
            onFinished(false, nil)
            dismiss()
            return
        }
        AppLog.info("Photo reverted to original", .ui)
        // The original image, for the session preview.
        let box = await PhotoLibrary.editingInput(assetID: assetID, reopenLucentEdits: false)
        var preview: CGImage?
        if let input = box.value, let url = input.fullSizeImageURL, let image = CIImage(contentsOf: url) {
            let oriented = image.oriented(forExifOrientation: input.fullSizeImageOrientation)
            preview = EditRenderer.cgImage(EditRenderer.downscaled(oriented, longSide: 2048))
        }
        onFinished(true, preview)
        dismiss()
    }
}
