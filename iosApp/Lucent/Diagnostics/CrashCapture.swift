import Darwin
import Foundation
import MetricKit

/// Records crashes into Lucent's own log folder, using only Apple's facilities (no third-party
/// crash service, nothing sent anywhere).
///
/// Three layers, because no single one catches everything:
/// 1. Objective-C exceptions (for example from AVFoundation): reason and call stack, written
///    immediately.
/// 2. Fatal signals (Swift runtime errors, crashes in system code): a short line written at the
///    moment of the crash with async-signal-safe calls only.
/// 3. MetricKit crash reports: Apple's full diagnostic, with call stacks, delivered at the next
///    launch and saved as crash-*.json. Apple may deliver these only for TestFlight and App Store
///    installs, so layers 1 and 2 cover builds installed from Xcode.
enum CrashCapture {

    @MainActor
    static func install() {
        let crashFile = LogStore.defaultFolder.appendingPathComponent("crash-signals.txt")
        if !FileManager.default.fileExists(atPath: crashFile.path) {
            FileManager.default.createFile(atPath: crashFile.path, contents: nil)
        }
        crashDescriptor = open(crashFile.path, O_WRONLY | O_APPEND)

        NSSetUncaughtExceptionHandler { exception in
            let stack = exception.callStackSymbols.joined(separator: "\n")
            AppLog.error("Uncaught exception \(exception.name.rawValue): \(exception.reason ?? "no reason")\n\(stack)", .crash)
            LogStore.shared.flush()
        }

        for code in [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE] {
            signal(code, crashSignalHandler)
        }

        MXMetricManager.shared.add(MetricReceiver.shared)
    }
}

// Written only before the handlers are installed, then read inside the signal handler.
nonisolated(unsafe) private var crashDescriptor: Int32 = -1

/// Runs at the moment of a crash: only async-signal-safe calls (no allocation, no Swift strings).
private func crashSignalHandler(_ code: Int32) {
    if crashDescriptor >= 0 {
        let message: StaticString
        switch code {
        case SIGABRT: message = "*** Lensora crashed: SIGABRT (abort, often a failed check or exception)\n"
        case SIGSEGV: message = "*** Lensora crashed: SIGSEGV (bad memory access)\n"
        case SIGBUS: message = "*** Lensora crashed: SIGBUS (bad memory alignment)\n"
        case SIGILL: message = "*** Lensora crashed: SIGILL (illegal instruction)\n"
        case SIGTRAP: message = "*** Lensora crashed: SIGTRAP (Swift runtime error, e.g. force unwrap or index out of range)\n"
        case SIGFPE: message = "*** Lensora crashed: SIGFPE (arithmetic error)\n"
        default: message = "*** Lensora crashed: fatal signal\n"
        }
        _ = write(crashDescriptor, message.utf8Start, message.utf8CodeUnitCount)
    }
    // Hand the crash back to iOS so its own crash report is still produced.
    signal(code, SIG_DFL)
    raise(code)
}

/// Receives Apple's diagnostic reports (crashes, hangs, CPU and disk-write problems).
final class MetricReceiver: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = MetricReceiver()

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        for (index, payload) in payloads.enumerated() {
            let crashes = payload.crashDiagnostics ?? []
            let hangs = payload.hangDiagnostics ?? []
            for crash in crashes {
                let type = crash.exceptionType.map { "exception type \($0)" } ?? "no exception type"
                let signal = crash.signal.map { "signal \($0)" } ?? "no signal"
                let reason = crash.terminationReason ?? "no termination reason"
                AppLog.error("Apple crash report: \(type), \(signal), \(reason), app \(crash.applicationVersion)", .crash)
            }
            if !hangs.isEmpty { AppLog.warning("Apple report: \(hangs.count) hang(s), the app was unresponsive", .crash) }
            let file = LogStore.defaultFolder.appendingPathComponent("crash-\(stamp)-\(index).json")
            try? payload.jsonRepresentation().write(to: file)
        }
    }
}
