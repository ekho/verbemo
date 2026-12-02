import Foundation

/// The `on_stop` hook: a shell command, given the session folder, run once a
/// session is finished.
///
/// The contract, which is the whole of this type:
///
/// - It fires **once per transcript**, after immediate diarization and the
///   current naming and summary pass. Disabled, failed or deferred work can
///   leave partial results. A later retry does not fire the hook again.
/// - The transcription queue, a sweep, or `verbemo process` holds the session
///   claim through the end of post-processing and the hook itself.
/// - With transcription off it fires once the recording has been archived.
/// - A session retired without a transcript does not fire it.
/// - Transcribing a session again owes the hook again.
///
/// It used to fire from the transcription queue the moment post-processing
/// returned — which was also the moment post-processing gave up because
/// another process had the session, so the hook was handed a folder with no
/// names and no summary in it; and a session whose post-processing a later
/// sweep did complete, after a crash or a quit, never fired it at all.
///
/// What is owed is written in meta.json, so that a process that dies
/// between the transcript and the hook leaves the debt for the next one.
/// Sessions recorded before the debt was written down owe nothing, which is
/// what keeps the first sweep after an update from running the hook over
/// every recording on the disk.
enum StopHook {
    typealias Command = @Sendable () -> String?

    static let key = "on_stop_hook"
    static let owed = "owed"
    static let fired = "fired"

    /// Record that this session's hook is due once its post-processing has run.
    static func owe(_ dir: URL) {
        SessionState.update(dir, with: [key: owed])
    }

    /// Fire the hook if this session owes it and nobody is working on the
    /// session. Returns whether it fired.
    ///
    /// Nothing is fired or marked while the config file cannot be read. The
    /// command is one of its answers, and `fired` is final: a debt settled
    /// with the default — no command at all — was a hook that never ran for
    /// that session, however soon the file was fixed. The debt stays in
    /// meta.json, and the sweep that follows the fix pays it.
    @discardableResult
    static func fireIfOwed(_ dir: URL, command: @autoclosure @Sendable () -> String? = Config.onStop()) async -> Bool {
        guard !Task.isCancelled, SessionState.value(dir, key) as? String == owed else { return false }
        do {
            try SessionClaim.acquire(dir, stage: .finish)
        } catch {
            return false
        }
        defer { SessionClaim.release(dir) }
        return await fireWhileClaimedIfOwed(dir, command: command)
    }

    /// The caller holds the session claim from post-processing through hook exit.
    @discardableResult
    static func fireWhileClaimedIfOwed(_ dir: URL, command: Command) async -> Bool {
        guard !Task.isCancelled, SessionState.value(dir, key) as? String == owed else { return false }
        let configuredCommand = command()
        if let reason = Config.unreadableReason {
            appendSessionLog(
                "on_stop hook waits — config.json can't be read (\(reason))", to: dir)
            return false
        }
        SessionState.update(dir, with: [key: fired])
        guard let command = configuredCommand else { return false }
        await run(command, in: dir)
        return true
    }

    /// The command with the folder as `$0`, so a path with spaces or quotes
    /// in it reaches the command as one argument rather than as shell text.
    private static func run(_ command: String, in dir: URL) async {
        do {
            let output = try await Subprocess.run(
                executable: "/bin/sh", arguments: ["-c", "\(command) \"$0\"", dir.path],
                input: Data(), timeout: .infinity, currentDirectory: dir)
            try? FileHandle.standardOutput.write(contentsOf: output.stdout)
            try? FileHandle.standardError.write(contentsOf: output.stderr)
            appendSessionLog("on_stop hook exited with status \(output.status)", to: dir)
        } catch is CancellationError {
            appendSessionLog("on_stop hook cancelled", to: dir)
        } catch {
            appendSessionLog("on_stop hook failed: \(error)", to: dir)
        }
    }
}
