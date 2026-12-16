import Foundation

/// Lucent's published pages, shown on the paywall (Apple requires both links there).
///
/// Set both to the pages Rhodes Technologies Ltd publishes before a release. While either still
/// contains `PLACEHOLDER`, a Release build stops with an error (see shared/build.gradle.kts), so a
/// placeholder can never reach the App Store.
enum LucentLinks {
    static let privacy = URL(string: "https://PLACEHOLDER.invalid/lucent/privacy")!
    static let terms = URL(string: "https://PLACEHOLDER.invalid/lucent/terms")!
    static let supportEmail = "support@rhodes.mu"
}
