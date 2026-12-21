import Shared
import SwiftUI

/// M1: shows what each camera on this iPhone can really do, and lets you export the report.
struct CapabilityView: View {
    @State private var report: CapabilityReport?
    @State private var verdict: String?
    @State private var exportURL: URL?
    @State private var exportError: String?
    @State private var showingDiagnostics = false

    var body: some View {
        ZStack {
            Palette.matte.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    header
                    if let report {
                        summary(report)
                        ForEach(report.cameras) { CameraCard(camera: $0) }
                    } else {
                        HStack(spacing: 12) {
                            ProgressView().tint(Palette.quiet)
                            Text("Reading cameras…").foregroundStyle(Palette.quiet)
                        }
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .preferredColorScheme(.dark)
        .task { await load() }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 6) {
                Text("LENSORA")
                    .font(.system(size: 28, weight: .semibold))
                    .tracking(6)
                    .foregroundStyle(Palette.ink)
                Text("Camera capabilities · core \(LucentCore.shared.version)")
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(Palette.quiet)
            }
            Spacer()
            Button {
                showingDiagnostics = true
            } label: {
                Label("Logs", systemImage: "doc.text.magnifyingglass")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Palette.ink)
                    .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("Diagnostics logs")
            .sheet(isPresented: $showingDiagnostics) { DiagnosticsView() }
            if let exportURL {
                ShareLink(item: exportURL) {
                    Label("Export", systemImage: "square.and.arrow.up")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Palette.ink)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Export capability report as JSON")
            }
        }
    }

    private func summary(_ report: CapabilityReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let verdict {
                Text(verdict)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Palette.ink)
            }
            Row("Model", report.model)
            Row("iOS", report.osVersion)
            Row("Camera access", report.cameraAccessGranted ? "Granted" : "Not granted")
            Row("Camera Control button", report.supportsCaptureControls ? "Supported" : "Not on this model")
            Row("Two cameras at once", report.multiCamSupported ? "Supported" : "Not supported")
            if let exportError {
                Text(exportError).font(.system(size: 13)).foregroundStyle(Palette.warning)
            }
        }
    }

    private func load() async {
        let result = await CapabilityProbe.run(coreVersion: LucentCore.shared.version)
        let caps = SharedBridge.capabilities(from: result)
        let tier = caps.tier == .fullManual ? "Full manual" : "Assist mode"
        let count = caps.selectableLenses.count
        verdict = "\(tier) · \(count) selectable \(count == 1 ? "lens" : "lenses")"
        report = result
        do {
            exportURL = try result.writeJSON()
        } catch {
            exportError = "Could not write the report: \(error.localizedDescription)"
        }
    }
}

// MARK: - Camera card

private struct CameraCard: View {
    let camera: CameraReport

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(camera.name)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Spacer()
                Text(badge)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(Palette.quiet)
            }

            if camera.isVirtual {
                Row("Combines", camera.constituents.joined(separator: ", "))
                Row("Switches lens at", camera.switchOverZoomFactors.map { "\(Fmt.trim($0, 2))×" }.joined(separator: ", "))
                Row("Lens can be pinned", (camera.lensSwitchingLockable ?? false) ? "Yes" : "No")
            }

            Row("Focal length", camera.focalLength35mm.map { "≈ \(Int($0.rounded())) mm (35 mm equiv.)" } ?? "Not reported")
            Row("Aperture", "f/\(Fmt.trim(camera.fNumber, 2)) (fixed)")
            Row("Focus", focusText)
            Row("Closest focus", camera.minFocusDistanceMm.map { "\($0) mm" } ?? "Not reported")
            Row("Manual exposure", camera.customExposure ? "Yes" : "No")
            Row("ISO", "\(Int(camera.iso.min.rounded()))–\(Int(camera.iso.max.rounded()))")
            Row("Shutter", "\(Fmt.shutter(camera.shutterSeconds.max)) to \(Fmt.shutter(camera.shutterSeconds.min))")
            Row("Exposure comp.", "\(Fmt.ev(camera.exposureBiasEv.min)) to \(Fmt.ev(camera.exposureBiasEv.max)) EV")
            Row("White balance", camera.whiteBalanceCustomGains ? "Custom (max gain \(Fmt.trim(camera.maxWhiteBalanceGain, 2)))" : "Auto only")
            Row("Digital zoom", "up to \(Fmt.trim(camera.zoom.max, 1))×")
            Row("Max photo", photoSize)
            Row("RAW", rawText)
            Row("Formats", camera.photoCodecs.isEmpty ? "Not checked" : camera.photoCodecs.joined(separator: ", "))
            if let note = camera.note {
                Text(note).font(.system(size: 13)).foregroundStyle(Palette.warning)
            }
        }
        .padding(16)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.rule, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    private var badge: String {
        switch camera.kind {
        case "virtual": return "VIRTUAL · MAY SWITCH"
        case "front": return "FRONT"
        default: return "PHYSICAL · FIXED LENS"
        }
    }

    private var focusText: String {
        switch (camera.autoFocus, camera.manualFocus) {
        case (_, true): return "Auto + manual"
        case (true, false): return "Auto only"
        default: return "Fixed focus"
        }
    }

    private var photoSize: String {
        guard let w = camera.maxPhotoWidth, let h = camera.maxPhotoHeight else { return "Not checked" }
        let megapixels = Double(w * h) / 1_000_000
        return "\(w) × \(h) (\(Int(megapixels.rounded())) MP)"
    }

    private var rawText: String {
        guard let bayer = camera.bayerRaw, let pro = camera.appleProRaw else { return "Not checked" }
        switch (bayer, pro) {
        case (_, true): return bayer ? "RAW + ProRAW" : "ProRAW"
        case (true, false): return "RAW (no ProRAW)"
        default: return "Not supported"
        }
    }
}

// MARK: - Shared pieces

private struct Row: View {
    let label: String
    let value: String

    init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(.system(size: 14))
                .foregroundStyle(Palette.quiet)
            Spacer(minLength: 12)
            Text(value)
                .font(.system(size: 14, design: .monospaced))
                .foregroundStyle(Palette.ink)
                .multilineTextAlignment(.trailing)
        }
    }
}


enum Fmt {
    /// Formats a number with at most `digits` decimals, without trailing zeros: 1.78, 2.8, 5.
    static func trim(_ value: Double, _ digits: Int) -> String {
        var text = String(format: "%.\(digits)f", value)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text
    }

    static func shutter(_ seconds: Double) -> String {
        seconds > 0 ? ExposureMath.shared.formatShutter(seconds: seconds) : "–"
    }

    static func ev(_ value: Double) -> String {
        ExposureMath.shared.formatEv(ev: value)
    }
}
