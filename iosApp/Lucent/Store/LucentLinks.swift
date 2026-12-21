import Foundation

/// Lucent's published pages, shown on the paywall (Apple requires both links there).
///
/// Set both to the pages Rhodes Technologies Ltd publishes before a release. While either still
/// contains `placeholder`, a Release build stops with an error (see shared/build.gradle.kts), so a
/// placeholder can never reach the App Store.
enum LucentLinks {
    static let privacy = URL(string: "https://lensora.rhodesemea.com/privacy/")!
    /// Apple's Standard EULA until Lucent's own terms page is published (then link it here and in
    /// App Store Connect › App Information › License Agreement).
    static let terms = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
    static let supportEmail = "support@rhodes.mu"
}
