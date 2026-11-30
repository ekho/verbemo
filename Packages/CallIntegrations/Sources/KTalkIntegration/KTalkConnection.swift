import AppKit
import Foundation

public enum KTalkConnection: Error, Equatable, Sendable {
    case checking, missingSpace, notInstalled, notRunning, portClosed, portConflict, inspectionFailed
    case unavailable, waitingForSpace, unsupported, connected
}

/// Inspect the listener before contacting it. The diagnostic CLI uses a synthetic
/// transport in tests; the product always supplies this check.
public actor KTalkListener {
    public init() {}
    private var cached: (ContinuousClock.Instant, KTalkConnection)?
    public func inspect(beforeLaunch: Bool = false) async -> KTalkConnection {
        if !beforeLaunch, let cached, cached.0.duration(to: .now) < .seconds(3) { return cached.1 }
        let (installed, pids) = await MainActor.run {
            (NSWorkspace.shared.urlForApplication(withBundleIdentifier: "kontur.talk") != nil,
             Set(NSRunningApplication.runningApplications(withBundleIdentifier: "kontur.talk").map(\.processIdentifier)))
        }
        if !beforeLaunch && pids.isEmpty {
            let result: KTalkConnection = installed ? .notRunning : .notInstalled
            cached = (.now, result)
            return result
        }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-nP", "-a", "-iTCP:9333", "-sTCP:LISTEN", "-Fpn"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return .inspectionFailed }
        let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let result = Self.classify(output: String(decoding: bytes, as: UTF8.self), exit: process.terminationStatus,
                                   installed: installed, pids: pids)
        cached = (.now, result)
        return result
    }

    static func classify(output: String, exit: Int32, installed: Bool, pids: Set<pid_t>) -> KTalkConnection {
        if exit == 1 && output.isEmpty {
            if pids.isEmpty { return installed ? .notRunning : .notInstalled }
            return .portClosed
        }
        guard exit == 0 else { return .inspectionFailed }
        var owner: pid_t?
        var found = false
        for line in output.split(separator: "\n") {
            switch line.first {
            case "p": owner = pid_t(line.dropFirst())
            case "n":
                guard let owner, pids.contains(owner), line == "n127.0.0.1:9333" else { return .portConflict }
                found = true
            default: break
            }
        }
        return found ? .connected : .inspectionFailed
    }
}
