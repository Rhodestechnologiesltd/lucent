import StoreKit
import SwiftUI

/// Lucent Pro: shown once at first launch, and whenever a Pro feature is tapped in the free
/// version. Purchases go through Apple's own sheet. The ✕ always leads to the free version.
struct PaywallView: View {
    enum Reason: String, Identifiable {
        case onboarding, manualControls, rawFormats, prores, log, watermark, settings
        var id: String { rawValue }

        var headline: String {
            switch self {
            case .onboarding, .settings: return "Lensora Pro"
            case .manualControls: return "Manual controls are Pro"
            case .rawFormats: return "RAW and ProRAW are Pro"
            case .prores: return "ProRes is Pro"
            case .log: return "Apple Log is Pro"
            case .watermark: return "Remove the watermark"
            }
        }
    }

    let reason: Reason
    /// Called when the paywall closes, whichever way (purchase, ✕, restore).
    var onClose: () -> Void = {}

    @State private var store = SubscriptionManager.shared
    @State private var selected: SubscriptionManager.Plan = .yearly
    @State private var working = false
    @State private var note: String?
    @State private var showingManage = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        ZStack(alignment: .topLeading) {
            Palette.surround.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    benefits
                    freeTier
                    plans
                    purchaseButton
                    Text(store.disclosure(for: selected))
                        .font(.caption)
                        .foregroundStyle(Palette.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                    links
                }
                .padding(.horizontal, 20)
                .padding(.top, 56)
                .padding(.bottom, 32)
            }
            closeButton
        }
        .preferredColorScheme(.dark)
        .task { await store.loadProducts() }
        .manageSubscriptionsSheet(isPresented: $showingManage)
        .interactiveDismissDisabled(working)
    }

    // MARK: - Sections

    private var closeButton: some View {
        Button {
            close()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Palette.ink)
                .frame(width: 36, height: 36)
                .background(Palette.deck, in: Circle())
                .frame(width: 44, height: 44)
        }
        .padding(.leading, 12)
        .padding(.top, 4)
        .disabled(working)
        .accessibilityLabel(reason == .onboarding ? "Continue with the free version" : "Close")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            LucentSymbol()
                .frame(width: 52, height: 52)
                .accessibilityHidden(true)
            Text(reason.headline)
                .font(.system(.largeTitle, weight: .bold))
                .foregroundStyle(Palette.ink)
            Text(store.isPro
                 ? "Lensora Pro is active on this Apple Account. Thank you."
                 : store.advertisedTrialDays.map { "Every tool for serious photos and video. Try it free for \($0) days." }
                    ?? "Every tool for serious photos and video.")
                .font(.body)
                .foregroundStyle(Palette.quiet)
        }
    }

    private var benefits: some View {
        VStack(alignment: .leading, spacing: 12) {
            benefit("drop.halffull", "No watermark", "Photos and videos save clean.")
            benefit("film", "ProRes and Apple Log video", "For grading and professional editing.")
            benefit("dial.medium", "Manual controls", "ISO, shutter, focus, white balance and shutter angle, on screen and on Camera Control.")
            benefit("camera.aperture", "RAW and ProRAW photos", "Every bit of detail the sensor records.")
            benefit("waveform.path.ecg", "Histogram, focus peaking, false colour", "Judge exposure and focus like a cinema camera.")
        }
    }

    private func benefit(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Palette.ink)
                .frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(.subheadline, weight: .semibold)).foregroundStyle(Palette.ink)
                Text(detail).font(.footnote).foregroundStyle(Palette.quiet)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var freeTier: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Free version")
                .font(.system(.footnote, weight: .semibold))
                .foregroundStyle(Palette.ink)
            Text("The full camera with scenes, suggestions, looks and the editor. HEIF photos and HEVC video, with a “Shot on Lensora” mark across the middle.")
                .font(.footnote)
                .foregroundStyle(Palette.quiet)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.deck, in: RoundedRectangle(cornerRadius: LucentSize.corner))
    }

    private var plans: some View {
        VStack(spacing: 10) {
            if store.products.isEmpty {
                HStack(spacing: 10) {
                    if store.loadingProducts { ProgressView().tint(.white) }
                    Text(store.productsError ?? "Loading plans…")
                        .font(.footnote)
                        .foregroundStyle(Palette.quiet)
                }
                .frame(maxWidth: .infinity, minHeight: 60)
                if store.productsError != nil {
                    Button("Try again") { Task { await store.loadProducts() } }
                        .foregroundStyle(Palette.ink)
                }
            } else {
                ForEach(SubscriptionManager.Plan.allCases) { plan in
                    planCard(plan)
                }
            }
        }
    }

    private func planCard(_ plan: SubscriptionManager.Plan) -> some View {
        let isSelected = plan == selected
        let owned = store.activePlan == plan
        return Button {
            selected = plan
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(isSelected ? Palette.onPlate : Palette.quiet)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(plan.title).font(.system(.headline, weight: .semibold))
                        if plan == .yearly {
                            Text("BEST VALUE")
                                .font(.system(.caption2, weight: .bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(isSelected ? Palette.onPlate.opacity(0.12) : Palette.separator, in: Capsule())
                        }
                    }
                    Text(subtitle(plan))
                        .font(.footnote)
                        .foregroundStyle(isSelected ? Palette.onPlate.opacity(0.75) : Palette.quiet)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(store.price(plan) ?? "—")
                        .font(.system(.headline, weight: .semibold).monospacedDigit())
                    Text(owned ? "Current plan" : (plan == .lifetime ? "once" : (plan == .monthly ? "per month" : "per year")))
                        .font(.caption)
                        .foregroundStyle(isSelected ? Palette.onPlate.opacity(0.75) : Palette.quiet)
                }
            }
            .foregroundStyle(isSelected ? Palette.onPlate : Palette.ink)
            .padding(14)
            .background(isSelected ? Palette.plate : Palette.deck, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Palette.rule, lineWidth: isSelected ? 0 : 1))
        }
        .accessibilityLabel("\(plan.title), \(store.price(plan) ?? ""), \(subtitle(plan))")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func subtitle(_ plan: SubscriptionManager.Plan) -> String {
        switch plan {
        case .yearly:
            let perMonth = store.yearlyPerMonth().map { " · \($0)" } ?? ""
            return (store.trialDays(for: .yearly).map { "\($0)-day free trial" } ?? "Billed yearly") + perMonth
        case .monthly:
            return store.trialDays(for: .monthly).map { "\($0)-day free trial" } ?? "Billed monthly"
        case .lifetime:
            return "One payment, no subscription"
        }
    }

    private var buttonTitle: String {
        if store.activePlan == selected { return "You have this plan" }
        if selected == .lifetime { return "Buy Lifetime" }
        return store.trialDays(for: selected).map { "Start \($0)-Day Free Trial" } ?? "Subscribe"
    }

    private var purchaseButton: some View {
        VStack(spacing: 8) {
            Button {
                Task { await buy() }
            } label: {
                ZStack {
                    Text(buttonTitle)
                        .font(.system(.headline, weight: .semibold))
                        .opacity(working ? 0 : 1)
                    if working { ProgressView().tint(Palette.onPlate) }
                }
                .foregroundStyle(Palette.onPlate)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(Palette.plate, in: RoundedRectangle(cornerRadius: 14))
            }
            .disabled(working || store.products[selected] == nil || store.activePlan == selected)
            if let note {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(Palette.warning)
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
            }
        }
    }

    private var links: some View {
        VStack(spacing: 12) {
            HStack(spacing: 18) {
                Button("Restore Purchases") { Task { await restore() } }
                if store.activePlan?.isSubscription == true {
                    Button("Manage Subscription") { showingManage = true }
                }
            }
            HStack(spacing: 18) {
                Button("Terms of Use") { openURL(LucentLinks.terms) }
                Button("Privacy Policy") { openURL(LucentLinks.privacy) }
            }
        }
        .font(.footnote)
        .foregroundStyle(Palette.ink)
        .frame(maxWidth: .infinity)
        .disabled(working)
    }

    // MARK: - Actions

    private func buy() async {
        working = true
        note = nil
        let outcome = await store.purchase(selected)
        working = false
        switch outcome {
        case .purchased:
            close()
        case .pending:
            note = "Waiting for approval. Lensora Pro unlocks as soon as the purchase is approved."
        case .cancelled:
            break
        case .failed(let reason):
            note = reason
        }
    }

    private func restore() async {
        working = true
        note = nil
        let restored = await store.restore()
        working = false
        if restored {
            close()
        } else {
            note = "No Lensora Pro purchase was found for this Apple Account."
        }
    }

    private func close() {
        onClose()
        dismiss()
    }
}

/// The Lucent symbol (the L of light), drawn natively in the brand gradient.
struct LucentSymbol: View {
    var body: some View {
        GeometryReader { geometry in
            let s = min(geometry.size.width, geometry.size.height) / 100
            ZStack(alignment: .topLeading) {
                Path { path in
                    path.move(to: CGPoint(x: 22 * s, y: 26 * s))
                    path.addLine(to: CGPoint(x: 40 * s, y: 15 * s))
                    path.addLine(to: CGPoint(x: 40 * s, y: 70 * s))
                    path.addLine(to: CGPoint(x: 78 * s, y: 70 * s))
                    path.addLine(to: CGPoint(x: 78 * s, y: 85 * s))
                    path.addLine(to: CGPoint(x: 22 * s, y: 85 * s))
                    path.closeSubpath()
                }
                .fill(LinearGradient(colors: [Color(hex: 0x7CF0E0), Color(hex: 0x4FD3EA), Color(hex: 0x3B82F6), Color(hex: 0x8B5CF6)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                Circle()
                    .fill(Color(hex: 0x4FD3EA).opacity(0.22))
                    .frame(width: 26 * s, height: 26 * s)
                    .offset(x: 54 * s, y: 24 * s)
                Circle()
                    .fill(Color(hex: 0xF1F1EC))
                    .frame(width: 15 * s, height: 15 * s)
                    .offset(x: 59.5 * s, y: 29.5 * s)
            }
        }
    }
}
