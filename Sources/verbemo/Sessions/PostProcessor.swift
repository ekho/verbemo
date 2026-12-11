import Foundation

/// Everything that happens to a session after its transcript exists: putting
/// names to the speakers, then summarizing.
///
/// Both steps need a language model, which is exactly what a laptop on a train
/// doesn't have, so both have to be able to not happen and be picked up later.
/// The session records which — `deferred` for a machine that was offline,
/// `failed` for work that won't succeed on a retry — and this type is what
/// comes back for the first kind.
///
/// It runs in two situations that used to be different code: immediately after
/// a transcript is written, and later, when something suggests the answer may
/// have changed (a launch, the network returning, a person pressing a button).
/// Making them the same path is what fixes the older bug where a summary
/// skipped offline was dropped for ever — nothing ever went back for it.
enum PostProcessor {
    /// Which optional post-processing steps this invocation should consider.
    /// Production reads it from Config; tests can name the policy they are
    /// exercising without borrowing the machine owner's current preferences.
    struct Policy: Equatable {
        var names: Bool
        var summary: Bool

        /// Naming stays on whenever it is enabled, even with nowhere to send
        /// the transcript: the person recording is named from the account,
        /// which needs no model. The summary is on only when `MeetingEgress`
        /// has somewhere it may go.
        static var configured: Policy {
            Policy(
                names: Config.speakerNames().enabled,
                summary: MeetingEgress.route(for: .summary) != nil)
        }
    }

    /// Steps outstanding for one session, in the order they must run.
    struct Work: Equatable {
        var names = false
        var summary = false
        var isEmpty: Bool { !names && !summary }
    }

    /// What still needs doing, reading the session's own record of itself.
    ///
    /// A step is outstanding when its artifact is missing and it has not
    /// failed for good under the configuration in force now. A session that
    /// will never summarize must stop being offered, or every sweep picks it
    /// up again for ever — but "never" is only true of the settings, keys and
    /// backends it failed with, so a `failed` step whose recorded fingerprint
    /// no longer matches `MeetingEgress.fingerprint` is offered once more. A
    /// `failed` with no fingerprint predates the rule and stays given up.
    static func outstanding(_ dir: URL, policy: Policy = .configured, retryFailed: Bool = false) -> Work {
        let fm = FileManager.default
        func exists(_ name: String) -> Bool {
            fm.fileExists(atPath: dir.appendingPathComponent(name).path)
        }
        let meta = SessionState.read(dir) ?? [:]
        func gaveUp(_ statusKey: String, _ fingerprintKey: String,
                    _ purpose: MeetingEgress.Purpose) -> Bool {
            guard let status = meta[statusKey] as? String,
                  status != SessionState.deferred
            else { return false }
            guard let failedFor = meta[fingerprintKey] as? String else { return true }
            return failedFor == MeetingEgress.fingerprint(for: purpose)
        }

        guard exists("transcript.json"), !TranscriptVersions.isRequested(dir),
              RecordingFragments.permitsPostProcessing(in: dir, metadata: meta),
              DiarizationState.persisted(in: dir).isFinal
        else { return Work() }

        var work = Work()
        work.names = policy.names
            && !exists(SpeakerNames.file)
            && (retryFailed || !gaveUp(SessionState.Key.speakersStatus, SessionState.Key.speakersFailedFor,
                       .speakerNames))
        work.summary = policy.summary
            && meta[SessionState.Key.summaryManual] as? Bool != true
            && !hasCurrentSummary(dir, meta: meta)
            && (retryFailed || !gaveUp(SessionState.Key.summaryStatus, SessionState.Key.summaryFailedFor,
                       .summary))
        return work
    }

    /// Whether `summary.md` is there and was written from the transcript
    /// that is there now.
    static func hasCurrentSummary(_ dir: URL, meta: [String: Any]? = nil) -> Bool {
        guard FileManager.default.fileExists(
            atPath: dir.appendingPathComponent("summary.md").path)
        else { return false }
        let meta = meta ?? SessionState.read(dir) ?? [:]
        return meta[SessionState.Key.summaryStale] as? Bool != true
    }

    enum SummaryRegenerationError: LocalizedError {
        case unavailable(String)
        var errorDescription: String? {
            switch self { case .unavailable(let reason): return reason }
        }
    }

    /// Regenerate just this version's summary; keep the previous bytes on failure.
    static func regenerateSummary(_ dir: URL, policy: Policy = .configured, request: SummaryRequest? = nil) async throws {
        let root = try validatedSessionRoot(for: dir)
        try await ProcessingOperations.shared.run(session: root, kind: .postProcessing) {
            try await regenerateSummaryWork(dir, root: root, policy: policy, request: request)
        }
    }

    private static func regenerateSummaryWork(_ dir: URL, root: URL, policy: Policy, request: SummaryRequest?) async throws {
        ProcessingOperations.shared.stage(.postProcessing, artifactDirectory: dir)
        func validate() throws -> Transcript {
            if request == nil, let reason = Config.unreadableReason {
                throw Refusal.configUnreadable(reason)
            }
            guard request != nil || policy.summary else {
                throw SummaryRegenerationError.unavailable(localised("Summary generation is off.", "Создание сводки выключено."))
            }
            guard !FileManager.default.fileExists(atPath: root.appendingPathComponent(".recording.json").path),
                  !TranscriptVersions.isRequested(root), !TranscriptVersions.isRequested(dir), DiarizationState.persisted(in: dir).isFinal,
                  let transcript = readTranscript(dir), !transcript.segments.isEmpty else {
                throw SummaryRegenerationError.unavailable(localised("A finished transcript is required.", "Сначала нужна готовая расшифровка."))
            }
            return transcript
        }
        _ = try validate()
        try SessionClaim.acquire(root, stage: .finish)
        defer { SessionClaim.release(root) }
        let transcript = try validate()
        try Task.checkCancellation()
        if let instruction = request?.additionalInstruction { try MeetingSummaryInstruction.save(instruction, in: root) }
        if request != nil {
            // A one-run destination must never become a configured background retry.
            try SessionState.amend(dir, with: [SessionState.Key.summaryManual: true])
        }
        try await request?.checkAccess()
        try Task.checkCancellation()
        let meta = SessionState.read(root) ?? [:]
        let calendar = meta["calendar"] as? [String: Any]
        let title = (meta["title"] as? String) ?? (calendar?["title"] as? String) ?? root.lastPathComponent
        var context = ["Meeting: \(title)"]
        let attendees = MeetingCalendarMetadata.modelAttendees(calendar)
        if !attendees.isEmpty {
            context.append("Participants: " + attendees.joined(separator: ", "))
        }
        let names = SpeakerNames.read(from: dir)
        ProcessingOperations.shared.stage(.summary, artifactDirectory: dir)
        defer { ProcessingOperations.shared.stage(.postProcessing, artifactDirectory: dir) }
        let generated = await Summarizer.summarize(transcript: transcript.named(with: names), context: context, into: dir, request: request, meeting: root)
        guard generated != nil else {
            try Task.checkCancellation()
            throw SummaryRegenerationError.unavailable(localised(
                "The summary could not be regenerated. The previous summary is preserved; see the session log.",
                "Не удалось перегенерировать сводку. Предыдущая сводка сохранена; подробности в журнале встречи."))
        }
        try RecordingFragments.finishIfSummarized(in: dir)
    }

    /// Run whatever is outstanding for one session. Returns what it did.
    ///
    /// Order matters and is the whole point: names first, so the summary is
    /// handed "Фёдор" instead of "them" and writes about people rather than
    /// about channels.
    ///
    /// Four things call this — the transcription coordinator, the sweep at
    /// launch and on every network return, the recordings window's button, and
    /// `verbemo process` — and any two of them can be in the same folder at the
    /// same moment. So it takes the session's claim first, and returns an empty
    /// `Work` when somebody else has it: these are model calls, and asking the
    /// same model the same question twice costs money for one answer.
    ///
    /// `policy` is here for the same reason `outstanding` has one: a test can
    /// say which steps it is exercising instead of inheriting whatever the
    /// machine owner has turned on this week.
    @discardableResult
    static func finish(_ dir: URL, policy: Policy = .configured, retryFailed: Bool = false,
                       stopHook: StopHook.Command? = nil) async -> Work {
        do {
            let root = try validatedSessionRoot(for: dir)
            return try await ProcessingOperations.shared.run(session: root, kind: .postProcessing) {
                try await finishWork(dir, policy: policy, retryFailed: retryFailed, stopHook: stopHook)
            }
        } catch is CancellationError {
            return Work()
        } catch {
            ProcessingOperations.shared.reportFailure(String(describing: error))
            appendSessionLog("post-processing skipped — \(error)", to: dir)
            return Work()
        }
    }

    enum Completion {
        case completed, failed, deferred, nothingToDo, cancelled
        case refused(String, String)

        var succeeded: Bool {
            switch self { case .completed, .nothingToDo: return true; default: return false }
        }
        var description: String {
            switch self {
            case .completed: return "Processing completed."
            case .cancelled: return "Processing cancelled. Completed stages are preserved."
            case .failed: return "Processing failed again. See transcribe.log in the recording folder; fix the cause and try Finish processing again."
            case .deferred: return "Processing deferred. See transcribe.log in the recording folder; it can retry when the backend is available."
            case .nothingToDo: return "Everything that can be done here is already done."
            case .refused(let english, _): return english
            }
        }
        var described: String {
            switch self {
            case .completed: return localised(description, "Обработка завершена.")
            case .cancelled: return localised(description, "Обработка отменена. Готовые результаты сохранены.")
            case .failed: return localised(description, "Снова не удалось завершить обработку. Причина — в transcribe.log в папке записи. После исправления нажмите «Доделать» ещё раз.")
            case .deferred: return localised(description, "Обработка отложена. Подробности — в transcribe.log в папке записи. Повтор возможен, когда сервис станет доступен.")
            case .nothingToDo: return localised(description, "Всё, что можно было сделать, уже сделано.")
            case .refused(_, let translated): return translated
            }
        }
    }

    static func manualSummaryRefusal(_ dir: URL) -> Completion? {
        let meta = SessionState.read(dir) ?? [:]
        guard meta[SessionState.Key.summaryManual] as? Bool == true,
              !hasCurrentSummary(dir, meta: meta) else { return nil }
        let english = "This summary needs an explicit provider choice. Use Create a new summary to retry."
        return .refused(english, localised(english,
            "Для этой сводки нужно выбрать способ создания. Нажмите «Создать новую сводку», чтобы повторить попытку."))
    }

    /// The button and command share the explicit retry and its outcome; the sweep uses finish.
    static func finishManually(_ dir: URL, policy: Policy = .configured,
                               stopHook: StopHook.Command? = nil) async -> Completion {
        do {
            let root = try validatedSessionRoot(for: dir)
            return try await ProcessingOperations.shared.run(session: root, kind: .postProcessing) {
                let result = try await finishManuallyWork(dir, policy: policy, stopHook: stopHook)
                if !result.succeeded { ProcessingOperations.shared.reportFailure(result.described) }
                return result
            }
        } catch is CancellationError {
            return .cancelled
        } catch {
            appendSessionLog("post-processing skipped — \(error)", to: dir)
            if let busy = error as? SessionClaim.Busy { return .refused(busy.description, busy.described) }
            if let refusal = error as? Refusal { return .refused(refusal.description, refusal.described) }
            return .refused("Processing could not start. See transcribe.log in the recording folder.",
                localised("Processing could not start. See transcribe.log in the recording folder.",
                    "Не удалось начать обработку. Подробности — в transcribe.log в папке записи."))
        }
    }

    private static func finishManuallyWork(_ dir: URL, policy: Policy,
                                           stopHook: StopHook.Command?) async throws -> Completion {
        let work = try await finishWork(dir, policy: policy, retryFailed: true, stopHook: stopHook)
        if let refusal = manualSummaryRefusal(dir) { return refusal }
        guard !work.isEmpty else { return .nothingToDo }
        let meta = SessionState.read(dir) ?? [:]
        let missingNames = work.names && !FileManager.default.fileExists(atPath: dir.appendingPathComponent(SpeakerNames.file).path)
        let missingSummary = work.summary && !hasCurrentSummary(dir, meta: meta)
        guard missingNames || missingSummary else { return .completed }
        if let reason = Config.unreadableReason {
            let english = "Processing paused — config.json can't be read (\(reason)). Completed stages are preserved."
            return .refused(english, localised(english,
                "Обработка приостановлена: не читается config.json (\(reason)). Готовые результаты сохранены."))
        }
        if (work.names && !Config.speakerNames().enabled)
            || (work.summary && MeetingEgress.route(for: .summary) == nil) {
            let english = "Processing settings changed during the attempt. Completed stages are preserved."
            return .refused(english, localised(english,
                "Настройки обработки изменились во время попытки. Готовые результаты сохранены."))
        }
        if (missingNames && meta[SessionState.Key.speakersStatus] as? String == SessionState.failed)
            || (missingSummary && meta[SessionState.Key.summaryStatus] as? String == SessionState.failed) {
            return .failed
        }
        return .deferred
    }

    private static func finishWork(_ dir: URL, policy: Policy, retryFailed: Bool,
                                   stopHook: StopHook.Command?) async throws -> Work {
        ProcessingOperations.shared.stage(.postProcessing, artifactDirectory: dir)
        try Task.checkCancellation()
        if let reason = Config.unreadableReason { throw Refusal.configUnreadable(reason) }
        let root = try validatedSessionRoot(for: dir)
        try SessionClaim.acquire(root, stage: .finish)
        defer { SessionClaim.release(root) }
        if let reason = Config.unreadableReason { throw Refusal.configUnreadable(reason) }
        guard !TranscriptVersions.isRequested(root), !TranscriptVersions.isRequested(dir),
              !FileManager.default.fileExists(atPath: root.appendingPathComponent(".recording.json").path),
              !FileManager.default.fileExists(atPath: dir.appendingPathComponent(TranscriptVersions.journalDirectory).path)
        else {
            throw SummaryRegenerationError.unavailable("A finished transcript is required before post-processing.")
        }
        let diarization = DiarizationState.persisted(in: dir)
        guard diarization.isFinal else {
            // A disabled, deferred or failed speaker pass cannot advance to naming
            // and summary today. It can still deliver its current transcript.
            if let stopHook, case .valid(let state) = diarization, !state.blocksStopHook {
                await StopHook.fireWhileClaimedIfOwed(dir, command: stopHook)
            }
            throw SummaryRegenerationError.unavailable("A finished transcript is required before post-processing.")
        }

        let work = try await finishClaimed(dir, meeting: root, policy: policy, retryFailed: retryFailed)
        try RecordingFragments.finishIfSummarized(in: dir)
        if let stopHook {
            await StopHook.fireWhileClaimedIfOwed(dir, command: stopHook)
            try Task.checkCancellation()
        }
        return work
    }

    private static func finishClaimed(_ dir: URL, meeting: URL, policy: Policy, retryFailed: Bool) async throws -> Work {
        let work = outstanding(dir, policy: policy, retryFailed: retryFailed)
        guard !work.isEmpty else { return work }

        guard let transcript = readTranscript(dir) else {
            throw SummaryRegenerationError.unavailable("Can't read transcript.json.")
        }

        let meta = SessionState.read(dir) ?? [:]
        let calendar = meta["calendar"] as? [String: Any]
        let title = (meta["title"] as? String) ?? (calendar?["title"] as? String)
        let attendees = MeetingCalendarMetadata.modelAttendees(calendar)
        let app = meta["app"] as? String

        try Task.checkCancellation()
        var names = SpeakerNames.read(from: dir)
        if work.names {
            let named = await SpeakerNamer.name(
                transcript: transcript,
                title: title,
                attendees: attendees,
                app: app,
                into: dir
            )
            names = named ?? names
            if named == nil {
                ProcessingOperations.shared.reportFailure(localised(
                    "Speaker naming did not finish. See the session log.",
                    "Не удалось определить имена участников. Подробности в журнале встречи."))
            }
        }

        try Task.checkCancellation()
        if work.summary {
            ProcessingOperations.shared.stage(.summary, artifactDirectory: dir)
            defer { ProcessingOperations.shared.stage(.postProcessing, artifactDirectory: dir) }
            var context = ["Meeting: \(title ?? dir.lastPathComponent)"]
            if !attendees.isEmpty {
                context.append("Participants: " + attendees.joined(separator: ", "))
            }
            if let app { context.append("Recorded from: \(app)") }
            // The summarizer reads speaker labels straight off the segments,
            // so hand it a renamed copy rather than a note about the names.
            let generated = await Summarizer.summarize(
                transcript: transcript.named(with: names), context: context, into: dir, meeting: meeting
            )
            if generated == nil {
                ProcessingOperations.shared.reportFailure(localised(
                    "The summary was not created. See the session log.",
                    "Не удалось создать сводку. Подробности в журнале встречи."))
            }
        }

        try Task.checkCancellation()
        return work
    }

    /// Walk the recordings root and finish everything that can be finished.
    ///
    /// Oldest first — folder names sort chronologically — so a backlog comes
    /// back in the order it happened. Sessions are handled one at a time on
    /// purpose: this competes with transcription for the same machine, and a
    /// backlog is never urgent.
    @discardableResult
    static func sweep(root: URL) async -> Int {
        (try? await ProcessingOperations.shared.run(kind: .sweep) {
            await sweepWork(root: root)
        }) ?? 0
    }

    private static func sweepWork(root: URL) async -> Int {
        guard Config.unreadableReason == nil else { return 0 }
        var finished = 0
        for dir in SessionInventory.sessionFolders(in: root) {
            guard !Task.isCancelled else { break }
            // Leave a first automatic speaker attempt to the transcription queue.
            // Recheck under the claim in finishWork before the hook can run.
            if DiarizationState.read(dir)?.blocksStopHook == true { continue }
            let work = await finish(dir, stopHook: { Config.onStop() })
            if !work.isEmpty { finished += 1 }
        }
        return finished
    }

    // MARK: - transcribing again

    /// Why a session cannot be transcribed from what is still in its folder,
    /// or nil when it can.
    ///
    /// Both surfaces that offer the work ask this one question — the
    /// recordings window to decide whether its button does anything, `verbemo
    /// process` to print a sentence instead of shrugging — so the two can't
    /// reach different conclusions about the same folder.
    enum Obstacle: Equatable, CustomStringConvertible {
        case unreadable
        /// Transcribed once, then the audio was thrown away on purpose.
        case audioDiscarded
        /// Gone some other way: moved, or cleaned out with the Finder.
        case audioGone

        /// For the terminal, which stays English along with the rest of the
        /// command line.
        var description: String {
            switch self {
            case .unreadable:
                return "its meta.json can't be read"
            case .audioDiscarded:
                return "its audio was discarded after transcribing — keep_audio is off, "
                    + "so the transcript is all there is"
            case .audioGone:
                return "the recording is no longer in the folder"
            }
        }

        /// And for the recordings window, which does not. The pair sits on
        /// one type for the same reason `SessionInventory.Step` carries both
        /// `label` and `described`: the surfaces differ in language and in
        /// nothing else, and keeping the two versions a line apart is what
        /// stops one of them being changed alone.
        var described: String {
            switch self {
            case .unreadable:
                return localised("its meta.json can't be read", "не читается её meta.json")
            case .audioDiscarded:
                return localised(
                    "the audio was discarded after transcribing — keep_audio is off, "
                        + "so the transcript is all there is",
                    "звук выбросили после расшифровки — keep_audio выключен, "
                        + "и кроме расшифровки ничего не осталось")
            case .audioGone:
                return localised(
                    "the recording is no longer in the folder",
                    "записи больше нет в папке")
            }
        }
    }

    /// `meta` is the session's own account of itself, passed in by callers
    /// that have already read it; whether the audio survives is asked of the
    /// disk, because `files` stays true after the files are gone.
    static func obstacleToTranscribing(_ dir: URL, meta: [String: Any]? = nil) -> Obstacle? {
        guard let meta = meta ?? SessionState.read(dir) else { return .unreadable }
        let files = (meta["files"] as? [String: String]).map { Array($0.values) } ?? []
        let survives = files.contains {
            FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path)
        }
        if survives { return nil }
        return meta["audio_discarded"] as? Bool == true ? .audioDiscarded : .audioGone
    }

    /// What `verbemo process` should do with a session, decided before anything
    /// is printed or run.
    ///
    /// Separate from the command because this is the part with opinions in it:
    /// a session missing its transcript is transcribed from the audio it still
    /// has, one that was retired is left alone until somebody says `--again`,
    /// and one that can't be transcribed at all is refused in words rather
    /// than by doing nothing and reporting success.
    enum Plan: Equatable {
        /// Transcribe from the audio, first clearing what an earlier run left
        /// behind when there is anything to clear.
        case transcribe(clearingFirst: Bool)
        /// The transcript is there; only names and a summary can still be owed.
        case finish
        /// Nothing can be done, and this is what to say about it.
        case refuse(Refusal)
    }

    /// Why nothing can be done, in words rather than in a silence.
    ///
    /// A type rather than the sentence itself because both surfaces refuse
    /// and only one of them is in English: `description` is what `verbemo
    /// process` prints, `described` is what the recordings window puts in an
    /// alert, and the two are a line apart so that a reason cannot be added
    /// to one surface alone.
    enum Refusal: Error, Equatable, CustomStringConvertible {
        /// The config file cannot be read, carrying the parser's reason. Every
        /// plan waits on it: which engine, whether to summarize and where to,
        /// and the hook are all answers in the file.
        case configUnreadable(String)
        case transcriptionOff
        case cannotTranscribe(Obstacle)
        /// Retired without a transcript, carrying the reason it recorded —
        /// which came from an engine and stays in the language the engine
        /// said it in.
        case retired(String)

        var description: String {
            switch self {
            case .configUnreadable(let reason):
                return "\(Config.Unreadable(reason: reason)). Nothing in this session has "
                    + "been touched; fix the file and run this again."
            case .transcriptionOff:
                return "Transcription is off in the config, so there is nothing to "
                    + "transcribe with — set transcription.enabled back to true."
            case .cannotTranscribe(let obstacle):
                return "This session can't be transcribed: \(obstacle)."
            case .retired(let why):
                return "This session was retired without a transcript: \(why)\n"
                    + "Transcribe it from its audio anyway with `verbemo process --again`."
            }
        }

        /// The window names its own button where the command line names its
        /// own flag: the two say the same thing, and neither sends a person
        /// looking for the other one.
        var described: String {
            switch self {
            case .configUnreadable(let reason):
                return localised(
                    "config.json can't be read (\(reason)), and until it can, transcription "
                        + "and summaries wait. Nothing in this recording has been touched.",
                    "config.json не читается (\(reason)), и пока это так, расшифровка и "
                        + "сводка ждут. В этой записи ничего не тронуто.")
            case .transcriptionOff:
                return localised(
                    "Transcription is off in the settings, so there is nothing to "
                        + "transcribe with — turn transcription.enabled back on.",
                    "Расшифровка выключена в настройках, расшифровывать нечем — "
                        + "включите transcription.enabled обратно.")
            case .cannotTranscribe(let obstacle):
                return localised(
                    "This recording can't be transcribed: \(obstacle.described).",
                    "Эту запись не расшифровать: \(obstacle.described).")
            case .retired(let why):
                return localised(
                    "This recording was retired without a transcript: \(why)\n"
                        + "Re-transcribe makes one from its audio anyway.",
                    "Эту запись оставили без расшифровки: \(why)\n"
                        + "Кнопка «Расшифровать заново» всё равно сделает её из звука.")
            }
        }
    }

    static func plan(
        for item: SessionInventory.Item,
        again: Bool = false,
        transcriptionEnabled: Bool = Config.transcriptionEnabled(),
        configProblem: String? = Config.unreadableReason
    ) -> Plan {
        // First, and before anything is cleared: `--again` used to delete the
        // transcript, the names and the summary and only then be refused by
        // the transcription it had cleared them for. A process started with
        // the file broken has no settings of its own to fall back on either.
        if let configProblem { return .refuse(.configUnreadable(configProblem)) }
        if SessionState.value(item.dir, RecordingFragments.pendingKey) != nil {
            if !RecordingFragments.canRunWithoutASR(in: item.dir) {
                guard transcriptionEnabled else { return .refuse(.transcriptionOff) }
                if let obstacle = obstacleToTranscribing(item.dir) { return .refuse(.cannotTranscribe(obstacle)) }
            }
            return .transcribe(clearingFirst: true)
        }
        if item.transcript == .done, !again { return .finish }

        guard transcriptionEnabled else { return .refuse(.transcriptionOff) }
        if let obstacle = obstacleToTranscribing(item.dir) {
            return .refuse(.cannotTranscribe(obstacle))
        }
        // A retired session gave up for a reason it recorded, and some of
        // those reasons cost money to rediscover. Say what happened and let
        // the person decide, rather than deciding for them.
        if case .failed(let why) = item.transcript, !again {
            return .refuse(.retired(why))
        }
        return .transcribe(clearingFirst: again)
    }

    /// Request a fresh result without removing the completed one. Only successful
    /// recognition archives and replaces it; failure leaves every artifact readable.
    @discardableResult
    static func markForRetranscription(_ dir: URL, request: TranscriptVersions.Request? = nil) -> Bool {
        do {
            try SessionClaim.acquire(dir, stage: .transcribe)
            defer { SessionClaim.release(dir) }
            guard !DiarizationState.persisted(in: dir).isUnreadable else {
                appendSessionLog("can't replace unreadable saved diarization request", to: dir)
                return false
            }
            if try RecordingFragments.pending(in: dir) != nil {
                // Finish processing (and process --again) retries the confirmed intent.
                // A new engine/range from another action must not substitute for it.
                guard request == nil else { return false }
                try SessionState.amend(dir, with: [SessionState.Key.transcriptionFailed: nil,
                    SessionState.Key.transcriptionAttempts: nil, SessionState.Key.transcriptionDeferred: nil,
                    SessionState.Key.summaryStatus: nil, SessionState.Key.summaryFailedFor: nil,
                    SessionState.Key.summaryDeferrals: nil])
                return true
            }
            let choice = try request ?? .repeating(in: dir, engine: EngineResolver.configuredEngine(for: dir))
            if choice.fragmentID != nil {
                try RecordingFragments.queue(choice, in: dir)
                return true
            }
            try choice.write(to: dir)
            try SessionState.amend(dir, with: [
                SessionState.Key.transcriptionFailed: nil,
                SessionState.Key.transcriptionAttempts: nil,
                SessionState.Key.transcriptionDeferred: nil,
            ])
            // The old speaker result still belongs to the current transcript
            // until a new transcript is committed. The queued request owns
            // its speaker choice even after settings change or a restart.
            TranscriptionScratch.remove(in: dir, includingDerivedAudio: true)
            appendSessionLog("queued a new transcript version", to: dir)
            return true
        } catch {
            appendSessionLog("couldn't request re-transcription — \(error)", to: dir)
            return false
        }
    }

    /// Put a name to a label by hand, and re-render the transcript against it.
    ///
    /// Recorded as `manual`, which is what protects it: a later naming run
    /// merges around it rather than over it. Someone who corrected a name once
    /// shouldn't have to notice it was quietly undone.
    ///
    /// An empty name clears the entry back to unnamed, so a correction can be
    /// taken back as easily as it was made.
    ///
    /// The read, the change and the write are one step under the session's
    /// lock, the same one a naming run merges its answer under, so the two
    /// cannot write each other's work away.
    private static func validatedSessionRoot(for dir: URL) throws -> URL {
        let parent = dir.deletingLastPathComponent()
        let root = parent.deletingLastPathComponent()
        guard parent.lastPathComponent == "transcripts",
              FileManager.default.fileExists(atPath: root.appendingPathComponent("meta.json").path)
        else { return dir }
        guard SessionState.read(root) != nil,
              dir.resolvingSymlinksInPath().deletingLastPathComponent().path == root.resolvingSymlinksInPath().appendingPathComponent("transcripts").path,
              TranscriptVersions.read(root).contains(where: { $0.dir.standardizedFileURL.path == dir.standardizedFileURL.path && !$0.isRequest }) else {
            throw SummaryRegenerationError.unavailable(localised("This transcript version is unavailable.", "Эта версия расшифровки недоступна."))
        }
        return root
    }

    static func setSpeakerParticipant(_ speakerID: String, participant: CalendarParticipant?, name: String? = nil, in dir: URL) throws {
        let root = try validatedSessionRoot(for: dir)
        try SessionClaim.acquire(root, stage: .finish)
        defer { SessionClaim.release(root) }
        guard !TranscriptVersions.isRequested(root) else { throw CocoaError(.fileLocking) }
        guard !SpeakerNames.isUnknown(speakerID),
              let transcript = readTranscript(dir), transcript.segments.contains(where: { $0.speaker == speakerID }),
              DiarizationState.persisted(in: dir).isFinal else { throw CocoaError(.fileReadUnknown) }
        let calendar = MeetingCalendarMetadata.read(from: root)
        if let participant, !(calendar?.isConfirmed == true && calendar?.participants.contains(where: { $0.id == participant.id }) == true) {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        guard !FileManager.default.fileExists(atPath: root.appendingPathComponent(".recording.json").path) else { throw CocoaError(.fileLocking) }
        try SessionLock.withLock(dir) {
            var names = SpeakerNames.read(from: dir) ?? SpeakerNames()
            let previous = names.speakers[speakerID]
            let stored = previous?.participantID == nil && previous?.source == .manual ? previous?.name
                : previous?.manualName ?? (speakerID == "me" ? Config.userName() : nil)
            let cleaned = name?.trimmingCharacters(in: .whitespacesAndNewlines)
            let manual = name == nil ? stored : (cleaned?.isEmpty == false ? cleaned : nil)
            let known = participant.flatMap { person in calendar?.participants.first { $0.id == person.id } }
            names.speakers[speakerID] = SpeakerNames.Entry(name: known?.name ?? manual, source: .manual,
                participantID: known?.id, manualName: manual)
            try names.write(to: dir)
            try transcript.writeMarkdown(to: dir, names: SpeakerNames.read(from: dir))
        }
    }

    static func rename(_ label: String, to name: String?, in dir: URL) {
        let cleaned = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try SessionLock.withLock(dir) {
                var names = SpeakerNames.read(from: dir) ?? SpeakerNames()
                names.speakers[label] = SpeakerNames.Entry(
                    name: (cleaned?.isEmpty ?? true) ? nil : cleaned,
                    source: .manual
                )
                try names.write(to: dir)
                if let transcript = readTranscript(dir) {
                    try transcript.writeMarkdown(to: dir, names: names)
                }
                // The label now has an answer, so the session is no longer
                // waiting on a model for it.
                SessionState.update(dir, with: [SessionState.Key.speakersStatus: nil])
            }
            appendSessionLog(
                cleaned?.isEmpty == false
                    ? "\(label) named \"\(cleaned!)\" by hand"
                    : "\(label) cleared by hand",
                to: dir
            )
        } catch {
            appendSessionLog("couldn't save the name for \(label): \(error)", to: dir)
        }
    }

    static func readTranscript(_ dir: URL) -> Transcript? {
        guard
            let data = try? Data(contentsOf: dir.appendingPathComponent("transcript.json")),
            let transcript = try? JSONDecoder().decode(Transcript.self, from: data)
        else { return nil }
        return transcript
    }
}
