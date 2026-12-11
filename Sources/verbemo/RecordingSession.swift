import Foundation
import CallIntegrations
import Darwin

/// A session that is being recorded, as far as the filesystem can tell: the
/// folder, the process that claimed it, and when it started. `ownerIsAlive`
/// separates the two things an in-progress manifest can mean — a recording
/// happening right now, or one a crash left behind.
struct RecordingInProgress: Sendable {
    let dir: URL
    let pid: Int32
    /// Nil only when the manifest was written by something that did not put a
    /// readable `started` in it; every version of verbemo does.
    let started: Date?
    let ownerIsAlive: Bool
}

/// One meeting recording: a timestamped folder holding two independent tracks
/// (mic = you, system = them) plus a meta.json written on clean stop. Tracks
/// are separate on purpose — speech models do better on clean single-source
/// audio, and two tracks give free two-party diarization.
@MainActor
final class RecordingSession {
    enum StartFailure: Error, CustomStringConvertible {
        case systemAudio(Error)
        case microphone(Error)
        case microphoneAccess

        var analyticsComponent: String {
            switch self {
            case .systemAudio: return "system_audio"
            case .microphone, .microphoneAccess: return "microphone"
            }
        }

        var description: String {
            switch self {
            case .systemAudio(let error): return "system audio: \(error)"
            case .microphone(let error): return "microphone: \(error)"
            case .microphoneAccess: return localised("Allow microphone access to use fallback recording.", "Для резервной записи разрешите доступ к микрофону.")
            }
        }
    }

    /// What started this session, independently of how recording stops.
    enum Trigger: String {
        case manual
        case micActivity = "mic-activity"
        case calendar
    }

    let dir: URL
    let startedAt = Date()
    /// Current calendar association and the app that started capture.
    private(set) var context: MeetingContext
    let trigger: Trigger

    private var editedTitle: String?
    var title: String? { editedTitle ?? context.title ?? context.callObservation?.call?.title ?? integrationCall?.call?.title }
    private(set) var integrationCall: CallObservation?
    typealias CallAudioFactory = @Sendable () async throws -> any CallAudioCapture
    enum CaptureSource: Equatable {
        case ordinary, preparing, direct, fallback, ended, failed
        var usesParticipantAudio: Bool { self == .preparing || self == .direct }
        var title: String {
            switch self {
            case .ordinary: localised("Microphone and computer audio", "Микрофон и звук компьютера")
            case .preparing: localised("Preparing call audio…", "Подготовка звука звонка…")
            case .direct: localised("Separate KTalk participant tracks", "Отдельные дорожки участников KTalk")
            case .fallback: localised("Fallback: microphone and computer audio; KTalk mute does not apply", "Резерв: микрофон и звук компьютера; mute KTalk не учитывается")
            case .ended: localised("Call ended — finish recording", "Звонок завершён — завершите запись")
            case .failed: localised("Audio unavailable — recording stopped", "Звук недоступен — запись остановлена")
            }
        }
    }
    private(set) var captureSource: CaptureSource = .ordinary {
        didSet { onSourceChange?(captureSource) }
    }
    private(set) var sourceError: String?
    var onSourceChange: ((CaptureSource) -> Void)?
    private var callAudio: CallAudioMetadata?
    private var participantRecorder: ParticipantAudioRecorder?
    var participantSnapshot: ParticipantAudioRecorder.Snapshot? { participantRecorder?.snapshot }
    var capturedParticipantTracks: [CallAudioMetadata.Track] {
        captureSource == .direct && !recordingStopped ? participantRecorder?.capturedTracks() ?? [] : []
    }
    private var audioCapture: (any CallAudioCapture)?
    private var audioPreparation: Task<Void, Never>?
    private var audioConsumer: Task<Void, Never>?
    private var audioShutdown: Task<Void, Never>?
    private var participantSink: ParticipantAudioRecorder.Sink?
    private var recordingStopped = false
    private var ordinaryStarted = false
    private var ordinaryStartedAt: Date?
    enum StopResult: Equatable {
        case saved, needsRecovery, discarded
        case discardFailed(String)
    }
    private var stopResult: StopResult?

    func updateCallObservation(_ observations: [CallObservation], now: Date = Date()) {
        if integrationCall == nil {
            let joined = observations.filter { $0.participation == .inCall && (0...5).contains(now.timeIntervalSince($0.observedAt)) }
            if joined.count == 1 {
                integrationCall = joined[0]
                context.applyCall(joined[0])
            }
        }
        guard let original = integrationCall else { return }
        let current = observations.first { $0.integrationID == original.integrationID }
        if let current, current.participation == .idle, (0...5).contains(now.timeIntervalSince(current.observedAt)),
           trigger != .manual, participantRecorder != nil {
            endDirectCall()
            return
        }
        guard let current,
              current.participation == .inCall,
              original.call == nil || original.call?.id == current.call?.id
                || (original.source != current.source && original.call?.url != nil && original.call?.url == current.call?.url) else {
            context.callObservation = .init(integrationID: original.integrationID, application: original.application,
                                           observedAt: now, participation: .unknown)
            return
        }
        let age = now.timeIntervalSince(current.observedAt)
        if (0...5).contains(age) {
            context.callObservation = current
            if original.call == nil || (original.source == .accessibility && current.source == .application) {
                integrationCall = current
            }
        } else {
            context.callObservation = .init(integrationID: original.integrationID, application: original.application,
                                           observedAt: now, participation: .unknown)
        }
    }

    func rename(to title: String) throws {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw CocoaError(.validationMissingMandatoryProperty) }
        let marker = dir.appendingPathComponent(Self.manifestFile)
        guard var manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: marker)) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        manifest["title"] = cleaned
        try writeFile(Self.json(manifest), marker)
        editedTitle = cleaned
        EventAction.notify("meeting.updated", in: dir)
    }

    func associateCalendar(_ meeting: CalendarWatcher.Meeting?) throws {
        if let meeting, !meeting.hasPersistentID || meeting.id.isEmpty { throw CalendarSelectionError.missingEvent }
        var updated = MeetingContext(meeting: meeting, app: context.app, appFamilies: context.appFamilies)
        updated.callObservation = context.callObservation
        let updatedTitle = meeting != nil && (title == nil || title == context.title) ? meeting?.title : title
        let marker = dir.appendingPathComponent(Self.manifestFile)
        guard var manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: marker)) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        manifest["calendar"] = updated.metaFields["calendar"]
        manifest["title"] = updatedTitle
        try writeFile(Self.json(manifest), marker)
        context = updated
        editedTitle = updatedTitle
        EventAction.notify("meeting.updated", in: dir)
    }

    private let mic: MicTrackRecorder
    private let system: SystemTrackRecorder

    /// How meta.json and the manifest reach the disk. A parameter so a test
    /// can make one of them fail — disk full is the case that matters, and it
    /// cannot be produced on demand any other way.
    typealias FileWriter = (Data, URL) throws -> Void
    private let writeFile: FileWriter

    typealias LiveAudioSink = LiveAudioBufferRelay.Sink

    nonisolated static let discardMarker = ".recording-discarded"

    /// Written at start, removed on clean stop. Its presence in a folder with
    /// no meta.json is what tells the next launch "this session was
    /// interrupted" — without it, a crash leaves perfectly good CAF files that
    /// nothing ever looks at again, because the transcription queue only
    /// considers folders that have a meta.json (upstream issue #8).
    /// Nonisolated because `inProgress(root:)` reads it from the command line,
    /// where there is no main actor to be on.
    nonisolated private static let manifestFile = ".recording.json"

    // Track-liveness watchdog. Both .caf files grow continuously while their
    // capture is healthy; a track whose file freezes mid-session (a call app
    // reconfiguring the input device, a died tap — anything) is a recording
    // silently going wrong, and the user should hear about it now, not after
    // the meeting (2026.07.28: a 19min call yielded a 1.7s mic track with no
    // visible symptom until the transcript came out one-sided).
    private var watchdog: Timer?
    private var trackSize: [String: Int64] = [:]
    private var trackLastGrew: [String: Date] = [:]
    private var trackStalled: Set<String> = []
    /// Tracks that stalled at any point, recorded in meta.json so a one-sided
    /// transcript can be explained afterwards rather than puzzled over.
    private var trackEverStalled: Set<String> = []
    /// The tracks that have stalled at some point, for meta.json and tests.
    var stalledTracks: Set<String> { trackEverStalled }
    private static let watchdogInterval: TimeInterval = 15
    private static let stallThreshold: TimeInterval = 45

    /// Bundle-id families the system tap is following. Starts as whatever
    /// held the mic when recording began and grows if another call app joins
    /// mid-session — clicking a Zoom link from a browser call, say.
    private var tapFamilies: [String]
    private var farEndWarningShown = false

    /// Total time spent paused, so meta.json can say how much of the session
    /// is deliberate silence.
    private var pausedFor: TimeInterval = 0
    private var pausedSince: Date?
    private var preparingPauses: [DateInterval] = []

    private static let folderFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy.MM.dd-HHmm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    /// Create the session folder under `root` (yyyy.MM.dd-HHmm, plus the
    /// meeting title when we know it, suffixed on collision) without starting
    /// capture yet. The timestamp stays the prefix so folders keep sorting
    /// chronologically — the transcription queue relies on that.
    init(
        root: URL,
        context: MeetingContext = .empty,
        trigger: Trigger = .manual,
        title: String? = nil,
        mic: MicTrackRecorder? = nil,
        system: SystemTrackRecorder? = nil,
        callObservations: [CallObservation] = [],
        writeFile: @escaping FileWriter = RecordingSession.durableWrite
    ) throws {
        let cleanedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanedTitle?.isEmpty != true else { throw CocoaError(.validationMissingMandatoryProperty) }
        self.editedTitle = cleanedTitle
        self.context = context
        self.integrationCall = context.callObservation?.call == nil ? nil : context.callObservation
        self.trigger = trigger
        self.tapFamilies = context.appFamilies
        // Built here rather than as default arguments: a default argument is
        // evaluated in the caller's isolation, and these are only ever made
        // for the session that owns them.
        self.mic = mic ?? MicRecorder()
        self.mic.privacyGate = nil
        self.system = system ?? SystemAudioRecorder()
        self.writeFile = writeFile

        var base = Self.folderFormat.string(from: startedAt)
        if let suffix = MeetingContext(title: cleanedTitle ?? context.title ?? context.callObservation?.call?.title, app: context.app).folderSuffix {
            base += " " + suffix
        }
        var candidate = root.appendingPathComponent(base, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = root.appendingPathComponent("\(base)-\(n)", isDirectory: true)
            n += 1
        }
        try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: true)
        dir = candidate
    }

    /// Start both tracks. If the mic fails after the system tap started, the
    /// tap is torn down so we never run half a session silently.
    ///
    /// A start that fails takes its folder with it. Nothing in it is worth
    /// keeping — at most a few milliseconds of system audio — and a folder
    /// with no meta.json is invisible to every list, so it would never be
    /// transcribed or tidied; an auto-start retrying against a refusal used
    /// to leave one behind per attempt.
    func start(systemAudioScope: String = Config.systemAudioScope(), callAudio: CallAudioFactory? = nil,
               fallbackPermission: @escaping @MainActor @Sendable () -> Bool = { SetupPermissions.microphone() == .granted }) throws {
        guard !recordingStopped, audioPreparation == nil, !ordinaryStarted else { throw CallAudioFailure.stopped }
        if let callAudio {
            prepareCallAudio(callAudio, scope: systemAudioScope, fallbackPermission: fallbackPermission)
        } else {
            try startOrdinary(systemAudioScope: systemAudioScope)
        }
    }

    private func startOrdinary(systemAudioScope: String) throws {
        ordinaryStarted = true
        ordinaryStartedAt = Date()
        // Point the tap at the call app when we know it. Everything else the
        // Mac plays — music, notifications, the video you open afterwards —
        // then stays out of both the transcript and the auto-record loop's
        // idea of whether the far end is still talking.
        let scope: SystemAudioRecorder.Scope =
            (systemAudioScope == "app" && !tapFamilies.isEmpty)
                ? .apps(tapFamilies)
                : .everything
        // The marker must precede capture. A kill after either recorder starts
        // must leave enough information for crash recovery to adopt the audio.
        writeManifest()
        do {
            try system.start(writingTo: dir.appendingPathComponent("system.caf"), scope: scope)
        } catch {
            if callAudio == nil { abandonFolder() }
            throw StartFailure.systemAudio(error)
        }
        do {
            // The mic track follows the same call the tap does: the microphone
            // that app is listening to is the one being spoken into, and it is
            // not always the system default.
            try mic.start(writingTo: dir.appendingPathComponent("mic.caf"), callApps: tapFamilies)
        } catch {
            system.stop()
            if callAudio == nil { abandonFolder() }
            throw StartFailure.microphone(error)
        }
        Analytics.track(.recordingStarted, [.trigger: .text(trigger.rawValue)])
        let watchdog = Timer(timeInterval: Self.watchdogInterval, repeats: true) { [weak self] _ in
            // Same idiom as AppController's elapsed-time ticker: the timer
            // fires on the main run loop, so promote that to the type system
            // rather than capturing non-Sendable state across a boundary.
            MainActor.assumeIsolated { self?.checkTrackLiveness() }
        }
        // Common modes, like the auto-record timer: in the default mode alone
        // an open menu or a window being dragged holds the tick back, and the
        // tick is what follows the microphone and notices a stalled track.
        RunLoop.main.add(watchdog, forMode: .common)
        self.watchdog = watchdog
    }

    private func prepareCallAudio(_ factory: @escaping CallAudioFactory, scope: String,
                                  fallbackPermission: @escaping @MainActor @Sendable () -> Bool) {
        let observation = integrationCall ?? context.callObservation
        callAudio = CallAudioMetadata(integrationID: observation?.integrationID ?? "call",
            callID: observation?.call?.id ?? "unknown", periods: [], tracks: [])
        captureSource = .preparing
        writeManifest()
        audioPreparation = Task { [self] in
            do {
                let capture = try await factory()
                guard !recordingStopped, !Task.isCancelled else { await capture.stop(); return }
                audioCapture = capture
                let preparingAt = Date()
                try await capture.start()
                let origin = await capture.clockOrigin ?? preparingAt
                guard !recordingStopped, !Task.isCancelled else { await capture.stop(); return }
                let offset = max(0, Int(origin.timeIntervalSince(startedAt) * 1000))
                let recorder = ParticipantAudioRecorder(directory: dir, offsetMs: offset,
                    clockOrigin: origin, pauses: preparingPauses)
                preparingPauses.removeAll()
                recorder.setPaused(isPaused, at: pausedSince ?? Date())
                recorder.installLiveSink(participantSink)
                participantRecorder = recorder
                callAudio?.periods.append(.init(mode: .direct, startMs: offset))
                captureSource = .direct
                Analytics.track(.recordingStarted, [.trigger: .text(trigger.rawValue)])
                writeManifest()
                audioConsumer = Task.detached { [weak self] in
                    do {
                        for try await event in capture.events {
                            guard !Task.isCancelled else { return }
                            if case .ended = event { await self?.directEnded(); return }
                            if try recorder.consume(event) { await self?.refreshParticipantManifest() }
                        }
                        if !Task.isCancelled {
                            await self?.startFallback(after: CallAudioFailure.unavailable, scope: scope, permission: fallbackPermission)
                        }
                    } catch {
                        if !Task.isCancelled { await self?.startFallback(after: error, scope: scope, permission: fallbackPermission) }
                    }
                }
            } catch {
                if !recordingStopped, !Task.isCancelled { await startFallback(after: error, scope: scope, permission: fallbackPermission) }
            }
        }
    }

    private func elapsedMs(at date: Date = Date()) -> Int {
        max(0, Int(date.timeIntervalSince(startedAt) * 1000))
    }

    private func closeDirectPeriod(at ended: Date = Date()) {
        participantRecorder?.close()
        callAudio?.tracks = participantSnapshot?.tracks ?? []
        if let index = callAudio?.periods.indices.last, callAudio?.periods[index].endMs == nil {
            callAudio?.periods[index].endMs = elapsedMs(at: ended)
        }
    }

    private func directEnded() async {
        guard !recordingStopped else { return }
        closeDirectPeriod()
        await audioCapture?.stop()
        endDirectCall()
    }

    private func endDirectCall() {
        guard !recordingStopped, captureSource != .ended else { return }
        closeDirectPeriod()
        sourceError = nil
        writeManifest()
        captureSource = .ended
    }

    private func startFallback(after error: any Error, scope: String, permission: @MainActor @Sendable () -> Bool) async {
        guard !recordingStopped, captureSource != .ended, captureSource != .fallback, captureSource != .failed else { return }
        closeDirectPeriod()
        sourceError = String(describing: error)
        captureSource = .preparing
        await audioCapture?.stop()
        if !recordingStopped, captureSource != .ended, trigger != .manual, participantRecorder != nil, integrationCall != nil {
            // The room can close the audio socket before the independent call
            // monitor sees the exit. Give its next polls time to confirm it.
            try? await Task.sleep(for: .seconds(2))
        }
        guard !recordingStopped, captureSource != .ended, !Task.isCancelled else { return }
        do {
            guard permission() else {
                throw StartFailure.microphoneAccess
            }
            mic.privacyGate = nil
            callAudio?.periods.append(.init(mode: .fallback, startMs: elapsedMs(), reason: sourceError))
            try startOrdinary(systemAudioScope: scope)
            captureSource = .fallback
            writeManifest()
        } catch {
            sourceError = String(describing: error)
            captureSource = .failed
            if !recordingStopped { writeManifest() }
        }
    }

    private func refreshParticipantManifest() {
        guard !recordingStopped else { return }
        callAudio?.tracks = participantSnapshot?.tracks ?? []
        writeManifest()
    }

    func finishCapture() async {
        await audioShutdown?.value
    }

    private var audioFiles: [String: String] {
        var files = participantSnapshot?.files ?? [:]
        if callAudio == nil || ordinaryStarted { files.merge(["mic": "mic.caf", "system": "system.caf"]) { _, value in value } }
        return files
    }

    private var audioOffsets: [String: Int] {
        guard callAudio != nil else { return Self.startOffsets(mic: mic.firstBufferAt, system: system.firstBufferAt) }
        var offsets = participantSnapshot?.offsets ?? [:]
        if ordinaryStarted {
            let fallback = callAudio?.periods.last?.startMs ?? elapsedMs()
            offsets["mic"] = mic.firstBufferAt.map { elapsedMs(at: $0) } ?? fallback
            offsets["system"] = system.firstBufferAt.map { elapsedMs(at: $0) } ?? fallback
        }
        return offsets
    }

    /// Remove the folder of a session that never started. Only ever called
    /// before either track is running, so there is nothing in it that a
    /// meeting depends on.
    private func abandonFolder() {
        do {
            try FileManager.default.removeItem(at: dir)
        } catch {
            // Second best: at least do not leave a manifest claiming a
            // recording, which crash recovery would then try to adopt.
            try? FileManager.default.removeItem(
                at: dir.appendingPathComponent(Self.manifestFile))
        }
    }

    /// Stop both tracks, write meta.json, and drop the in-progress manifest.
    ///
    /// Duration ends at the stop request, before audio and file cleanup. Only a
    /// session with durable metadata can be queued without manifest recovery.
    @discardableResult
    func stop(reason: String = "manual", at ended: Date = Date(),
              settings: Config.AutoRecordSettings? = nil) -> StopResult {
        if let stopResult { return stopResult }
        recordingStopped = true
        let length = ended.timeIntervalSince(startedAt)
        let shouldDiscard = settings.map {
            AutoRecordController.shouldDiscard(trigger: trigger, reason: reason, duration: length, settings: $0)
        } ?? false
        if shouldDiscard {
            do {
                try writeFile(Data(), dir.appendingPathComponent(Self.discardMarker))
            } catch {
                // A full disk can still allow unlinking the recovery manifest.
                // discard retries after the devices have released their files.
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(Self.manifestFile))
            }
        }
        closeDirectPeriod(at: ended)
        audioPreparation?.cancel()
        audioConsumer?.cancel()
        let capture = audioCapture, preparing = audioPreparation, consuming = audioConsumer
        audioShutdown = Task {
            await capture?.stop()
            await preparing?.value
            await consuming?.value
        }
        watchdog?.invalidate()
        watchdog = nil
        if pausedSince != nil { resume(at: ended) }
        mic.stop()
        system.stop()

        let systemHeardSomething = lastSystemSoundAt != nil
        Analytics.track(.recordingFinished, [
            .trigger: .text(trigger.rawValue),
            .durationBucket: Analytics.durationBucket(seconds: length),
            .liveUsed: .flag(liveAudioEverInstalled),
            .systemAudio: .flag(systemHeardSomething),
        ])
        if !systemHeardSomething, length > 60 {
            Analytics.track(.systemTrackSilent, [
                .durationBucket: Analytics.durationBucket(seconds: length),
            ])
        }

        if shouldDiscard, let settings {
            let result = discard(duration: length)
            if result == .discarded {
                FileHandle.standardError.write(Data(
                    "discarded \(dir.lastPathComponent): \(reason), below the \(settings.minDuration)s minimum\n".utf8))
            }
            stopResult = result
            return result
        }
        let iso = ISO8601DateFormatter()

        var meta: [String: Any] = [
            "started": iso.string(from: startedAt),
            "ended": iso.string(from: ended),
            "duration_seconds": callAudio == nil ? Int(length) : Int(ceil(length)),
            "files": audioFiles,
            "start_offset_ms": audioOffsets,
            "trigger": trigger.rawValue,
            "stop_reason": reason,
            "system_audio": {
                if case .apps(let families) = system.scope {
                    return "app: " + families.sorted().joined(separator: ", ")
                }
                return "all"
            }(),
        ]
        if let title { meta["title"] = title }
        meta.merge(context.metaFields) { current, _ in current }
        if pausedFor > 0 { meta["paused_seconds"] = Int(pausedFor) }
        if !trackEverStalled.isEmpty { meta["stalled_tracks"] = trackEverStalled.sorted() }
        meta["mic_capture"] = mic.capture.meta
        // Every route change the mic track survived: headphones connecting,
        // AirPods leaving an ear, a call app taking the device. Each one is a
        // seam in the track, and a transcript that goes strange after one is
        // explained here rather than guessed at.
        let restarts = mic.restarts
        if !restarts.isEmpty {
            meta["mic_restarts"] = restarts.map { $0.meta(iso: iso) }
        }

        // meta.json and the manifest are the only two things that make this
        // folder a session, so one of them has to be on disk at every moment.
        // The manifest goes only once meta.json is known to be there; a disk
        // that refuses meta.json keeps the manifest, rewritten without our
        // pid so that the next recovery adopts it instead of taking it for a
        // recording still in progress.
        let result: StopResult
        do {
            if let callAudio { meta["call_audio"] = try callAudio.jsonValue() }
            if captureSource == .failed { meta["capture_failure"] = sourceError ?? "Source unavailable" }
            try writeFile(Self.json(meta), dir.appendingPathComponent("meta.json"))
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(Self.manifestFile))
            result = .saved
            EventAction.notify("audio.saved", in: dir)
        } catch {
            Self.reportMetaFailure(error, in: dir)
            writeManifest(stopped: meta)
            result = .needsRecovery
        }

        stopResult = result
        return result
    }

    /// Attach/detach optional live-ASR consumers without touching the durable
    /// recording. Installing midway through a meeting deliberately receives
    /// only new buffers, so enabling live text never performs catch-up work.
    func installLiveAudioSinks(mic micSink: LiveAudioSink?, system systemSink: LiveAudioSink?,
                               participants: ParticipantAudioRecorder.Sink? = nil) {
        if micSink != nil || systemSink != nil || participants != nil { liveAudioEverInstalled = true }
        participantSink = recordingStopped ? nil : participants
        participantRecorder?.installLiveSink(participantSink)
        let ordinary = callAudio == nil || captureSource == .fallback
        mic.installLiveAudioSink(ordinary ? micSink : nil)
        system.installLiveAudioSink(ordinary ? systemSink : nil)
    }

    private var liveAudioEverInstalled = false

    // MARK: - pause

    private(set) var isPaused = false

    /// Keep capturing but write silence to both tracks. Capture is deliberately
    /// not torn down: rebuilding the tap and the engine mid-session is the
    /// riskiest thing this program does, and a pause is exactly when you don't
    /// want to gamble on it coming back. Writing silence also keeps both files
    /// growing, which keeps the stall watchdog honest and keeps every timestamp
    /// after the pause aligned to the wall clock.
    func pause() {
        guard !isPaused else { return }
        isPaused = true
        pausedSince = Date()
        participantRecorder?.setPaused(true, at: pausedSince!)
        mic.setLiveAudioPaused(true)
        system.setLiveAudioPaused(true)
        mic.isMuted = true
        system.isMuted = true
    }

    func resume(at now: Date = Date()) {
        guard isPaused else { return }
        isPaused = false
        participantRecorder?.setPaused(false, at: now)
        if let since = pausedSince {
            pausedFor += now.timeIntervalSince(since)
            if participantRecorder == nil, callAudio != nil {
                preparingPauses.append(DateInterval(start: since, end: max(since, now)))
            }
        }
        pausedSince = nil
        mic.isMuted = false
        system.isMuted = false
        mic.setLiveAudioPaused(false)
        system.setLiveAudioPaused(false)
    }

    // MARK: - levels

    var audioLevels: (mic: AudioMeter.Reading, system: AudioMeter.Reading) {
        captureSource == .direct ? (participantRecorder?.audioLevels ?? (.off, .off)) : (mic.audioLevel, system.audioLevel)
    }

    /// When either track last carried something audible. The auto-record
    /// controller's silence backstop reads this; nil means nothing has been
    /// heard on that track yet.
    var lastMicSoundAt: Date? { mic.lastSoundAt ?? participantRecorder?.lastSoundAt.local }
    var lastSystemSoundAt: Date? { system.lastSoundAt ?? participantRecorder?.lastSoundAt.remote }

    /// False when either track's sample format defeated the level meter. The
    /// silence backstop must then stand down — "can't measure" and "silent"
    /// look identical, and only one of them should end a meeting.
    var levelsMeasurable: Bool {
        switch captureSource {
        case .direct: return true
        case .ordinary, .fallback: return mic.levelMeasurable && system.levelMeasurable
        case .preparing, .ended, .failed: return false
        }
    }

    // MARK: - discarding

    /// Revoke crash recovery before unlinking audio. No finished metadata is published.
    private func discard(duration: TimeInterval) -> StopResult {
        let fm = FileManager.default
        do {
            let manifest = dir.appendingPathComponent(Self.manifestFile)
            if fm.fileExists(atPath: manifest.path) { try fm.removeItem(at: manifest) }
            try fm.removeItem(at: dir)
            Analytics.track(.recordingDiscarded, [
                .trigger: .text(trigger.rawValue), .durationBucket: Analytics.durationBucket(seconds: duration),
            ])
            return .discarded
        } catch {
            return .discardFailed(error.localizedDescription)
        }
    }

    nonisolated static func hasRecordingManifest(in dir: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: dir.appendingPathComponent(manifestFile).path)
            && !fm.fileExists(atPath: dir.appendingPathComponent(discardMarker).path)
    }

    // MARK: - what is being recorded right now

    /// Every session folder that still holds an in-progress manifest, with the
    /// pid that wrote it and the moment it started.
    ///
    /// This is the only answer on disk to "is something being recorded right
    /// now". `meta.json` is written when a recording stops, so anything that
    /// reads it — `verbemo sessions`, the transcription queue — can only ever
    /// say no, which is the wrong answer in exactly the case that matters
    /// (.issues/005).
    nonisolated static func inProgress(root: URL) -> [RecordingInProgress] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil
        ) else { return [] }

        let iso = ISO8601DateFormatter()
        var found: [RecordingInProgress] = []

        for dir in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let manifestURL = dir.appendingPathComponent(manifestFile)
            guard hasRecordingManifest(in: dir) else { continue }
            // A manifest beside a meta.json is litter from a stop that failed
            // to delete it, not a recording: that session has ended, and
            // recoverInterrupted tidies the file away on the next launch.
            guard !fm.fileExists(atPath: dir.appendingPathComponent("meta.json").path) else {
                continue
            }
            guard
                let data = try? Data(contentsOf: manifestURL),
                let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let pid = manifest["pid"] as? Int32
            else { continue }

            // The same liveness test recovery uses, and the same caveat: a
            // recycled PID could fool it. Here the cost is warning about a
            // recording that has already ended, which is again the safe
            // direction to be wrong in.
            found.append(RecordingInProgress(
                dir: dir,
                pid: pid,
                started: (manifest["started"] as? String).flatMap { iso.date(from: $0) },
                ownerIsAlive: processIsAlive(pid)
            ))
        }
        return found
    }

    // MARK: - crash recovery

    /// Adopt sessions left behind by a crash: a folder with an in-progress
    /// manifest, no meta.json, and no live process owning it. Writes the
    /// meta.json the clean-stop path would have written, so the normal
    /// transcription queue picks the session up as if it had ended politely.
    ///
    /// Returns the recovered folders, oldest first.
    @discardableResult
    static func recoverInterrupted(
        root: URL, writeFile: FileWriter = RecordingSession.durableWrite
    ) -> [URL] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil
        ) else { return [] }

        let fm = FileManager.default
        var recovered: [URL] = []

        for dir in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let manifestURL = dir.appendingPathComponent(manifestFile)
            guard hasRecordingManifest(in: dir) else { continue }
            guard !fm.fileExists(atPath: dir.appendingPathComponent("meta.json").path) else {
                // Clean stop that failed to delete its manifest — tidy up.
                try? fm.removeItem(at: manifestURL)
                continue
            }
            guard
                let data = try? Data(contentsOf: manifestURL),
                let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                FileHandle.standardError.write(Data(
                    "unreadable manifest in \(dir.lastPathComponent) — leaving it alone\n".utf8
                ))
                continue
            }

            // A live owner means a second verbemo is recording into this folder
            // right now. Leave it strictly alone. (A recycled PID could fool
            // this; the cost is deferring recovery to the next launch, which
            // is the safe direction to be wrong in.) A manifest without a pid
            // is one a stop left behind when meta.json would not write.
            if let pid = manifest["pid"] as? Int32, processIsAlive(pid) { continue }

            // Something has to be in the tracks, or there's nothing to recover.
            let files = (manifest["files"] as? [String: String]) ?? [:]
            let sizes = files.values.compactMap { name -> Int64? in
                (try? fm.attributesOfItem(
                    atPath: dir.appendingPathComponent(name).path
                ))?[.size] as? Int64
            }
            guard let largest = sizes.max(), largest > 0 else {
                // Its owner is gone, so nothing will ever be written here.
                // Leaving the manifest meant saying "has no audio" on every
                // launch and `verbemo doctor` warning about an unrecovered
                // recording forever.
                FileHandle.standardError.write(Data(
                    "interrupted session \(dir.lastPathComponent) has no audio — removing it\n".utf8
                ))
                removeEmptySession(dir)
                continue
            }

            let iso = ISO8601DateFormatter()
            let started = (manifest["started"] as? String).flatMap { iso.date(from: $0) }
            // The last write to either track is when the recording really
            // ended — the process died without telling anyone.
            let ended = files.values.compactMap { name -> Date? in
                (try? fm.attributesOfItem(
                    atPath: dir.appendingPathComponent(name).path
                ))?[.modificationDate] as? Date
            }.max() ?? Date()

            var meta: [String: Any] = [
                "started": iso.string(from: started ?? ended),
                "ended": iso.string(from: ended),
                "duration_seconds": manifest["call_audio"] == nil ? Int(ended.timeIntervalSince(started ?? ended)) : Int(ceil(ended.timeIntervalSince(started ?? ended))),
                "files": files,
                "start_offset_ms": manifest["start_offset_ms"] as? [String: Int] ?? [:],
                "trigger": manifest["trigger"] as? String ?? Trigger.manual.rawValue,
                "stop_reason": "recovered-after-crash",
                "recovered": true,
            ]
            if let title = manifest["title"] as? String { meta["title"] = title }
            if let app = manifest["app"] as? String { meta["app"] = app }
            if let calendar = manifest["calendar"] as? [String: Any] {
                meta["calendar"] = calendar
            }
            if let call = manifest["call"] { meta["call"] = call }
            if let callAudio = manifest["call_audio"] { meta["call_audio"] = callAudio }
            // A stop that could not write meta.json kept what it would have
            // written here, and that is a better account than one rebuilt
            // from file dates: it knows why the recording ended and what the
            // microphone did.
            if let stopped = manifest["meta"] as? [String: Any] {
                meta = stopped
                meta["recovered"] = true
            }

            // The manifest goes only once meta.json is on disk. Without either
            // the folder is not a session to anything that lists them, and
            // the recording disappears with its audio still in it.
            do {
                try writeFile(json(meta), dir.appendingPathComponent("meta.json"))
            } catch {
                reportMetaFailure(error, in: dir)
                continue
            }
            try? fm.removeItem(at: manifestURL)
            Analytics.track(.sessionInterrupted, [
                .trigger: .text(manifest["trigger"] as? String ?? Trigger.manual.rawValue),
                .durationBucket: Analytics.durationBucket(
                    seconds: ended.timeIntervalSince(started ?? ended)),
            ])
            EventAction.notify("audio.saved", in: dir)
            recovered.append(dir)
        }

        if !recovered.isEmpty {
            FileHandle.standardError.write(Data(
                "recovered \(recovered.count) interrupted recording(s)\n".utf8
            ))
            notifyUser(
                title: localised(
                    "verbemo — interrupted recording recovered",
                    "verbemo — прерванная запись восстановлена"),
                body: recovered.map { $0.lastPathComponent }.joined(separator: ", ")
            )
        }
        return recovered
    }

    /// Whether the process that wrote a manifest is still running.
    ///
    /// `EPERM` is an answer, not a failure: it means the process exists and
    /// belongs to someone we may not signal. Reading it as "gone" would let
    /// recovery adopt a recording still being written, and the queue then
    /// transcribe it and settle its audio out from under the recorder.
    nonisolated static func processIsAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// Remove a session whose owner is gone and that holds no audio. The
    /// manifest always goes; the folder goes too when nothing in it has a
    /// byte in it, so an empty folder does not outlive its manifest.
    private static func removeEmptySession(_ dir: URL) {
        let fm = FileManager.default
        let contents = (try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])) ?? []
        let onlyEmpty = contents.allSatisfy { item in
            if item.lastPathComponent == manifestFile { return true }
            let values = try? item.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            return values?.isRegularFile == true && (values?.fileSize ?? 1) == 0
        }
        if onlyEmpty {
            try? fm.removeItem(at: dir)
        } else {
            try? fm.removeItem(at: dir.appendingPathComponent(manifestFile))
        }
    }

    // MARK: -

    /// Record who owns this folder and what it is, so a crash is recoverable.
    /// Written once at start and refreshed when the tracks' first buffers have
    /// landed (the offsets aren't known before then).
    ///
    /// `stopped` is the meta.json a stop could not write. It is kept here
    /// instead, without our pid, so that the folder stays a session and the
    /// next recovery adopts it rather than mistaking it for one in progress.
    private func writeManifest(stopped: [String: Any]? = nil) {
        let iso = ISO8601DateFormatter()
        var manifest: [String: Any] = [
            "started": iso.string(from: startedAt),
            "files": audioFiles,
            "start_offset_ms": audioOffsets,
            "trigger": trigger.rawValue,
        ]
        if let stopped {
            manifest["meta"] = stopped
        } else {
            manifest["pid"] = ProcessInfo.processInfo.processIdentifier
        }
        if let title { manifest["title"] = title }
        manifest.merge(context.metaFields) { current, _ in current }
        if callAudio == nil && (mic.firstBufferAt != nil || system.firstBufferAt != nil) {
            manifest["start_offset_ms"] = Self.startOffsets(
                mic: mic.firstBufferAt, system: system.firstBufferAt)
        }
        do {
            if let callAudio { manifest["call_audio"] = try callAudio.jsonValue() }
            try writeFile(Self.json(manifest), dir.appendingPathComponent(Self.manifestFile))
        } catch {
            FileHandle.standardError.write(Data(
                "couldn't write the recording manifest in \(dir.lastPathComponent): \(error)\n".utf8
            ))
        }
    }

    /// How far each track's first buffer lags the earlier of the two, so the
    /// transcripts share one clock.
    ///
    /// A track that never delivered a buffer takes no part in choosing the
    /// reference and is put at zero: it has no audio for an offset to move,
    /// and counting it from when the session was created would push the
    /// track that did record later than it happened.
    nonisolated static func startOffsets(mic: Date?, system: Date?) -> [String: Int] {
        guard let earliest = [mic, system].compactMap({ $0 }).min() else {
            return ["mic": 0, "system": 0]
        }
        func offset(_ start: Date?) -> Int {
            start.map { Int($0.timeIntervalSince(earliest) * 1000) } ?? 0
        }
        return ["mic": offset(mic), "system": offset(system)]
    }

    nonisolated static func json(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    }

    /// Write `data` so that once this returns it is on the disk, not in a
    /// cache: a temporary beside the destination, flushed, then renamed over
    /// it. The manifest is removed on the strength of this returning, so
    /// "the write call did not complain" is not enough.
    nonisolated static func durableWrite(_ data: Data, _ url: URL) throws {
        let fm = FileManager.default
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: temporary.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: temporary.path])
        }
        do {
            let handle = try FileHandle(forWritingTo: temporary)
            do {
                try handle.write(contentsOf: data)
                try handle.synchronize()
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
            guard Darwin.rename(temporary.path, url.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            try? fm.removeItem(at: temporary)
            throw error
        }
    }

    /// Say so when meta.json cannot be written. The session is not lost —
    /// the manifest stays behind for recovery — but it will not be
    /// transcribed until that happens, and a full disk is worth hearing about
    /// while there is still a meeting to save.
    nonisolated static func reportMetaFailure(_ error: Error, in dir: URL) {
        FileHandle.standardError.write(Data(
            "couldn't write meta.json in \(dir.lastPathComponent): \(error)\n".utf8
        ))
        notifyUser(
            title: localised(
                "verbemo: couldn't save the recording's details",
                "verbemo: не удалось сохранить сведения о записи"),
            body: localised(
                "The audio is kept and will be picked up again at the next launch. Is the disk full?",
                "Звук сохранён и будет подхвачен при следующем запуске. Не заполнен ли диск?"),
            opening: dir
        )
    }

    /// Compare each track file's size against the last poll. Growth clears any
    /// stall state (and announces recovery); a freeze past the threshold
    /// notifies once per stall episode, so a track that dies, recovers, and
    /// dies again alerts both times without spamming in between.
    ///
    /// A track that is not there at all is the worst stall of all, not a
    /// reason to look away. The mic recorder deletes its file when voice
    /// processing turns out silent at the start and rebuilds it raw; if that
    /// rebuild fails there is no file, and skipping missing files meant the
    /// one banner that could have said so never came.
    func checkTrackLiveness(now: Date = Date()) {
        var offsetsPending = false

        for name in ["mic", "system"] {
            let path = dir.appendingPathComponent("\(name).caf").path
            let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int64

            if let size, size != trackSize[name] {
                trackSize[name] = size
                trackLastGrew[name] = now
                if trackStalled.remove(name) != nil {
                    notifyUser(
                        title: localised(
                            "verbemo: \(name) track recovered",
                            "verbemo: дорожка \(name) снова пишется"),
                        body: localised(
                            "\(name) audio is being written again.",
                            "Звук \(name) снова записывается."),
                        opening: dir
                    )
                }
                continue
            }
            // Counted from the start for a track that has never grown, so a
            // file that never appeared stalls on the same clock as one that
            // stopped.
            let last = trackLastGrew[name] ?? ordinaryStartedAt ?? startedAt
            guard !trackStalled.contains(name),
                  now.timeIntervalSince(last) >= Self.stallThreshold
            else { continue }
            trackStalled.insert(name)
            trackEverStalled.insert(name)
            let silentFor = Int(now.timeIntervalSince(last))
            notifyUser(
                title: localised(
                    "verbemo: \(name) track stalled", "verbemo: дорожка \(name) встала"),
                body: size == nil
                    ? localised(
                        "There is no \(name) track being written — the recording may be incomplete.",
                        "Дорожка \(name) не записывается — запись может быть неполной.")
                    : localised(
                        "No \(name) audio written for \(silentFor)s — the recording may be incomplete.",
                        "Звук \(name) не пишется уже \(silentFor) с — запись может быть неполной."),
                opening: dir
            )
        }

        followCallApp(now: now)

        // Which microphone is the right one is not settled once at the start.
        // The call app can move to another device without anything
        // system-wide changing, and a default that changes under a running
        // engine is silent in every other way, so the question is asked again
        // on every tick. Both are cheap; being on the wrong microphone for an
        // hour is not.
        mic.follow(callApps: tapFamilies)
        mic.checkRoute()

        // Refresh the manifest once both first buffers have landed, so a crash
        // recovers with the same clock alignment a clean stop would have had.
        if !manifestOffsetsWritten, mic.firstBufferAt != nil, system.firstBufferAt != nil {
            manifestOffsetsWritten = true
            offsetsPending = true
        }
        if offsetsPending { writeManifest() }
    }

    private var manifestOffsetsWritten = false

    /// Keep the tap pointed at the call as its processes come and go, and
    /// notice if that leaves us recording silence.
    private func followCallApp(now: Date) {
        if case .apps = system.scope {
            let settings = Config.autoRecord()
            let mic = MicActivityMonitor.check(
                callApps: settings.callApps, ignoring: settings.ignoreApps
            )
            // A second call app joining the session counts too: clicking a Zoom
            // link during a browser call is an ordinary thing to do, and the
            // far-end track shouldn't go quiet because of it.
            let families = Array(Set(tapFamilies).union(mic.families)).sorted()
            if families != tapFamilies { tapFamilies = families }
            system.refresh(scope: .apps(tapFamilies))
        }

        // The failure mode of a scoped tap is silence with no error: a tap on
        // the wrong process delivers zeroed buffers for as long as you like.
        // If you have been talking and nothing has come back for five minutes,
        // say so — once — rather than letting an hour go by.
        guard !farEndWarningShown else { return }
        guard Self.shouldWarnAboutFarEndSilence(
            scope: system.scope,
            recordingStartedAt: startedAt,
            micLastSoundAt: mic.lastSoundAt,
            systemLastSoundAt: system.lastSoundAt,
            now: now
        ) else { return }
        let farEndSilentFor = now.timeIntervalSince(system.lastSoundAt ?? startedAt)
        farEndWarningShown = true
        let detail: (String, String)
        if case .apps = system.scope {
            detail = (
                "Recording only \(tapFamilies.joined(separator: ", ")) and it has been silent for \(Int(farEndSilentFor / 60)) min. Set system_audio to \"all\" if this is wrong.",
                "Пишется только \(tapFamilies.joined(separator: ", ")), и там тихо уже \(Int(farEndSilentFor / 60)) мин. Если это неверно, поставьте system_audio в \"all\"."
            )
        } else {
            detail = (
                "Nothing has been heard on the system track for \(Int(farEndSilentFor / 60)) min. Check the call output and System Audio Recording permission.",
                "На системной дорожке ничего не слышно уже \(Int(farEndSilentFor / 60)) мин. Проверьте выход звука звонка и разрешение на запись системного аудио."
            )
        }
        notifyUser(
            title: localised(
                "verbemo: nothing from the far end", "verbemo: от дальней стороны ничего нет"),
            body: localised(detail.0, detail.1)
        )
    }

    nonisolated static func shouldWarnAboutFarEndSilence(
        scope: SystemAudioRecorder.Scope,
        recordingStartedAt: Date,
        micLastSoundAt: Date?,
        systemLastSoundAt: Date?,
        now: Date
    ) -> Bool {
        _ = scope // Both app-scoped and global taps can silently lose permission.
        let youSpokeRecently = micLastSoundAt.map { now.timeIntervalSince($0) < 120 } ?? false
        let farEndSilentFor = now.timeIntervalSince(systemLastSoundAt ?? recordingStartedAt)
        return youSpokeRecently && farEndSilentFor > 300
    }
}
