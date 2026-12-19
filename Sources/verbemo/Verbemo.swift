import AppKit
import EventKit
import ArgumentParser
import Foundation

@main
struct Verbemo: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "verbemo",
        abstract: "Local meeting recorder + transcriber. Records mic and system audio as two tracks, then transcribes on-device.",
        subcommands: [
            Run.self, Setup.self, Doctor.self, Install.self, Sessions.self, FormatTranscripts.self,
            ProcessSession.self,
            Record.self, AnalyticsCommand.self, MCPBridgeCommand.self,
        ],
        defaultSubcommand: Run.self
    )
}

struct Run: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Run the menu-bar daemon (default)."
    )

    @Option(name: .long, help: "Recordings root directory (overrides the config file).")
    var out: String?

    func run() throws {
        // ArgumentParser invokes run() on the main thread; promote that fact
        // to the type system so AppKit calls are cleanly isolated.
        try MainActor.assumeIsolated { try runMain() }
    }

    @MainActor
    private func runMain() throws {
        // Someone already recording is the answer to "start verbemo": show them
        // its window rather than starting a second recorder beside it.
        if SingleInstance.handOverToRunningCopy() {
            FileHandle.standardError.write(Data("verbemo is already running\n".utf8))
            return
        }

        // The release image is deliberately read-only. Offer the ordinary Mac
        // installation before anything stores a path to that temporary volume.
        InterfaceLanguage.adoptFromSystem()
        let app = VerbemoApplication.shared
        app.setActivationPolicy(Config.dockIcon() ? .regular : .accessory)
        DockPresentation.update(state: .idle, elapsed: nil, application: app)
        if ApplicationRelocation.offerMoveIfNeeded() { return }

        // A copy started from a shell is not its own responsible process, so
        // everything it asks macOS for is billed to the terminal: the grants
        // land on Ghostty or Terminal, Verbemo.app never appears in the
        // permission lists, and the setup window reads the terminal's answers
        // back as if they were its own — green rows for grants this program
        // does not have (.issues/rca-002, and measured again with a signed
        // bundle on 19 August 2026). The README's `verbemo setup` is exactly
        // that shell, on exactly the machine where nothing is granted yet.
        //
        // So the command opens the app and steps aside. What it was asked to
        // do still happens: `verbemo setup` has already marked setup pending,
        // and the copy LaunchServices starts opens the window itself.
        if Runtime.shouldHandOffToBundle(bundle: Runtime.appBundle), let bundle = Runtime.appBundle {
            // Rebuilt from this command's own options rather than forwarded
            // from the command line: `verbemo setup` reaches here through
            // `Run.parse([])`, and passing "setup" on would send the new copy
            // looking for a running app that is itself.
            let forwarded = ["run"] + (out.map { ["--out", $0] } ?? [])
            if Runtime.handOffToBundle(bundle, arguments: forwarded) {
                FileHandle.standardError.write(Data(
                    "opened Verbemo.app — permissions belong to the app, not to this terminal\n".utf8))
                return
            }
            // Carrying on is better than refusing to start, but the grants
            // this copy collects are the terminal's and someone should know.
            let warning = "warning: could not open Verbemo.app; running here instead, and macOS "
                + "will attribute any permission granted now to this terminal rather than "
                + "to verbemo\n"
            FileHandle.standardError.write(Data(warning.utf8))
        }

        // Keep the command line pointing at this bundle, so agents and
        // scripts reach the same signed program the app runs.
        if case .success(true) = AgentCLI.install() {
            FileHandle.standardError.write(Data(
                "pointed \(AgentCLI.path.path) at this app\n".utf8))
        }

        let root = Config.resolveRoot(cliOverride: out)

        // An app is started in `/`, and every process we spawn inherits that.
        // An agent CLI started at the root of the disk goes looking around it,
        // and macOS bills the privacy prompts it earns to us — we are the
        // responsible process for everything we launch. Sit in the recordings
        // folder instead, which is the only place we have business in.
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        FileManager.default.changeCurrentDirectoryPath(root.path)

        // Start after any handoff or move from the disk image, but before the
        // first setup window can report that it appeared.
        Analytics.start(surface: .app)

        // Non-blocking: permissions prompt on first recording, so warnings at
        // startup are informational, not fatal.
        let checks = DoctorReport.run(recordingsRoot: root, includeBackendChecks: false)
        let startupAction = DoctorReport.startupAction(checks: checks, setupPending: SetupState.isPending)
        if !DoctorReport.allOK(checks) {
            FileHandle.standardError.write(Data("startup checks failed:\n".utf8))
            DoctorReport.print(checks)
            // A failed permission is exactly what the first-run window exists
            // to repair. `verbemo setup` also resets this marker before launching,
            // so a denied grant can never make the repair UI unreachable.
            if startupAction == .refuse {
                let alert = NSAlert()
                alert.messageText = StartupAlert.title
                alert.informativeText = StartupAlert.body(for: checks)
                alert.runJournalModal()
                throw ExitCode(1)
            }
        }
        if startupAction == .setup { SetupState.reset() }

        // Settled before the first window is built, and never again: every
        // label, menu item and banner reads it as it is created, so a language
        // that changed underneath them would leave one window in each. It is
        // the same promise the startup window makes — the
        // setting takes effect at the next launch, and the window says so.
        // Interface language and the NSApplication were settled before the
        // possible move-from-DMG prompt; no window existed before that point.
        // .regular puts verbemo in the Dock and in ⌘-Tab. That's the point: the
        // menu bar is not a dependable place for the only control surface of a
        // recorder — when it fills up macOS parks the status item off-screen
        // and it stays clickable but invisible. The Dock can't be crowded out.
        let controller = AppController(root: root, followsConfiguredRoot: out == nil)

        // NSApp holds its delegate weakly, and a Dock icon is useless if
        // clicking it does nothing.
        let delegate = AppDelegate()
        delegate.onReopen = { alreadyActive in
            MainActor.assumeIsolated { controller.toggleWindow(alreadyActive: alreadyActive) }
        }
        delegate.onPrepareTermination = { completion in
            MainActor.assumeIsolated {
                controller.prepareForTermination(completion: completion)
            }
        }
        // Asked before the quit rather than after it, which is the whole
        // difference: onTerminate saves the session, this decides whether the
        // meeting should be interrupted at all.
        delegate.quitGate = QuitGate(
            recordingElapsed: { MainActor.assumeIsolated { controller.recordingElapsed } })
        delegate.onShowSettings = { MainActor.assumeIsolated { controller.showSettings() } }
        delegate.onShowSetup = { MainActor.assumeIsolated { controller.showSetup() } }
        delegate.onImport = { MainActor.assumeIsolated { controller.chooseMediaToImport() } }
        controller.onSetupAvailable = { available in
            MainActor.assumeIsolated { delegate.setupAvailable(available) }
        }
        delegate.onCheckForUpdates = { MainActor.assumeIsolated { controller.checkForUpdates(showAbout: true) } }
        delegate.onShowAbout = { MainActor.assumeIsolated { controller.showAbout() } }
        app.delegate = delegate
        app.mainMenu = Self.mainMenu(settingsTarget: delegate)

        let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        sigint.setEventHandler {
            FileHandle.standardError.write(Data("\nshutting down\n".utf8))
            Self.quitFromTheRunLoop { MainActor.assumeIsolated { controller.shutdown() } }
        }
        sigint.resume()
        signal(SIGINT, SIG_IGN)

        // Logout, restart, `launchctl kickstart -k`, `verbemo install
        // --uninstall` — all of them send SIGTERM, and the default action for
        // it kills us outright. PCM capture is recoverable after a hard kill,
        // but handling SIGTERM still turns a reboot into a clean stop with a
        // finished meta.json instead of work the next launch has to adopt.
        let sigterm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        sigterm.setEventHandler {
            FileHandle.standardError.write(Data("\nSIGTERM — finalizing\n".utf8))
            Self.quitFromTheRunLoop { MainActor.assumeIsolated { controller.shutdown() } }
        }
        sigterm.resume()
        signal(SIGTERM, SIG_IGN)

        // Start/stop from a hotkey tool: kill -USR1 $(pgrep -x verbemo)
        let sigusr1 = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        sigusr1.setEventHandler {
            MainActor.assumeIsolated { controller.toggleRecording() }
        }
        sigusr1.resume()
        signal(SIGUSR1, SIG_IGN)

        FileHandle.standardError.write(Data(
            "verbemo up · recordings → \(root.path) · ^C to quit\n".utf8
        ))
        WebhookQueue.shared.start()
        BackfillWorker.shared.start()
        app.run()
        // Retained until the run loop exits: NSApp's delegate reference is
        // weak, and a deallocated one silently stops handling Dock clicks.
        withExtendedLifetime(delegate) {}
    }
    // Adapted from dm0xa's upstream safe-quit work; provenance is in docs/history.
    private static func quitFromTheRunLoop(_ quit: @escaping @MainActor () -> Void) {
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated { quit() }
        }
    }

}

struct Doctor: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Check microphone, system audio, and recordings folder."
    )

    func run() throws {
        let checks = DoctorReport.run(recordingsRoot: Config.resolveRoot(cliOverride: nil))
        DoctorReport.print(checks)
        if !DoctorReport.allOK(checks) {
            throw ExitCode(1)
        }
    }
}

/// Owns the menu bar, the current recording session, and the elapsed-time
/// ticker. All state transitions happen on the main actor.
@MainActor
final class AppController {
    /// Where recordings go. It follows `recordings_dir` while verbemo runs —
    /// see `adoptPendingRoot` — unless `--out` named a folder for this run.
    private var root: URL
    private let followsConfiguredRoot: Bool
    /// A folder chosen while something was still being written into the old
    /// one, waiting for that to finish.
    private var pendingRoot: URL?
    private let menuBar = MenuBarController(visible: Config.menuBarIcon())
    private let window: ApplicationWindow
    private(set) lazy var mcp = MCPController { [weak self] in
        guard let self else { return .init(root: Home.current.url, boundaryPending: true) }
        return .init(root: root, boundaryPending: pendingRoot != nil,
                     recording: session.map { [$0.dir.lastPathComponent: $0.isPaused ? "paused" : "recording"] } ?? [:],
                     operations: operations.snapshot(), pendingDeletion: recordingsBuilt ? recordings.mcpPendingDeletion : [])
    }
    private var setupBuilt = false
    private lazy var setupPage: SetupPage = {
        setupBuilt = true
        let setup = SetupPage(calendar: calendar)
        setup.isRecording = { [weak self] in self?.isRecording == true }
        setup.onFinished = { [weak self] in
            self?.startAutomaticFeatures()
            self?.offerSetup()
        }
        return setup
    }()
    /// Sparkle, and verbemo's rule that a meeting outranks an update. Lazy only
    /// so that its gate can ask `self` whether a recording is running; it is
    /// built in `init` all the same, where the menu asks whether updates are
    /// available at all.
    private lazy var updates = AppUpdates(
        gate: UpdateGate(isBusy: { [weak self] in self?.isBusyForUpdate == true })
    )
    private var previewUpdates: PreviewUpdates?
    // Reserve synchronously before spawning a Task: otherwise stopping the
    // recording leaves a gap before the actor has accepted its work.
    private var pendingProcessing = 0
    private var isBusyForUpdate: Bool {
        isStopping || isRecording || pendingProcessing > 0 || imports.isRunning || mediaImportTask != nil
            || sweeps?.isBusy == true || (recordingsBuilt && recordings.isProcessing)
    }
    private func processingStarted() {
        pendingProcessing += 1
        updates.activityDidChange()
    }
    private func processingFinished() {
        pendingProcessing -= 1
        updates.activityDidChange()
    }
    private let operations: ProcessingOperations
    private let transcription: TranscriptionCoordinator
    private lazy var termination = AppTermination(operations: operations)
    private let liveTransitions = LiveTranscriptionTransitions()
    private var uiCleanup: [Task<Void, Never>] = []
    private var isStopping: Bool { !operations.isAccepting }
    /// The sweep of the recordings folder, after the queue and one at a time
    /// — see `SweepScheduler`. It sweeps whatever folder is current when it
    /// runs.
    private var sweeps: SweepScheduler!
    private lazy var cleanup = RecordingCleanupController(root: { [weak self, root] in self?.root ?? root }, operations: operations,
        busy: { [weak self] dir in
            guard let self else { return true }
            return pendingRoot != nil || imports.isRunning || mediaImportTask != nil
                || session?.dir.standardizedFileURL.resolvingSymlinksInPath().path == dir.path
                || (recordingsBuilt && recordings.protectsFromCleanup(dir))
        })
    private var mediaImport: MediaImportCoordinator
    private let liveTranscription = LiveTranscriptionCoordinator()
    private let calendar: CalendarWatcher
    private let autoRecord: AutoRecordController
    private let callIntegrations = CallIntegrationMonitor()
    private var ktalkLaunchTask: Task<Void, Never>?
    private var ktalkLaunchError: String?
    private enum KTalkLaunchRequest { case enable, startup }
    private var pendingKTalkLaunch: KTalkLaunchRequest?
    private var session: RecordingSession?
    private var recordingCleanup: Task<Void, Never>?
    /// Whether a meeting is being recorded. The session itself stays private —
    /// four things need this one fact about it (the settings form, the setup
    /// form, the update gate, and the quit alert) and none of them need the
    /// session.
    var isRecording: Bool { session != nil }
    /// How long the current recording has been running, or nil when there is
    /// none. Both facts in one answer, because whoever is about to be
    /// interrupted needs the number and not just the yes.
    var recordingElapsed: TimeInterval? {
        session.map { Date().timeIntervalSince($0.startedAt) }
    }
    private var liveRecordingStatus = LiveTranscriptionCoordinator.Status.idle
    private var ticker: Timer?
    private var recordingsBuilt = false
    private lazy var recordings: MeetingLibraryController = makeLibrary()

    private func makeLibrary() -> MeetingLibraryController {
        recordingsBuilt = true
        let library = MeetingLibraryController(root: root, hostWindow: self.window.panel)
        self.window.isProcessing = { [weak self] in self?.isBusyForUpdate == true }
        library.calendarSearch = { [weak self] query in
            guard let self else { throw CancellationError() }
            return try await self.calendar.search(query)
        }
        library.calendarResolve = { [weak self] meeting in
            guard let self else { throw CancellationError() }
            return try await self.calendar.resolve(meeting)
        }
        library.onActivityChange = { [weak self] in self?.updates.activityDidChange() }
        library.onOpenActiveRecording = { [weak self] in self?.window.showActiveRecording() }
        library.onRenameActiveRecording = { [weak self] title in
            guard let self, let session = self.session else { throw CocoaError(.fileNoSuchFile) }
            try session.rename(to: title)
            self.window.recordingTitle = title
            self.updateActiveRecording()
        }
        library.onAssociateActiveRecording = { [weak self] dir, meeting in
            guard let self, let session = self.session, session.dir == dir else { throw CocoaError(.fileNoSuchFile) }
            try session.associateCalendar(meeting)
            self.window.recordingTitle = session.title ?? localised("New meeting", "Новая встреча")
            self.updateActiveRecording()
        }
        library.onRetranscribe = { [weak self] _ in self?.catchUp() }
        library.onImportFiles = { [weak self] files in self?.importFiles(files) }
        let coordinator = transcription
        library.onResumeDiarization = { [weak self] dir, request in
            self?.processingStarted()
            defer { self?.processingFinished() }
            try await coordinator.resumeDiarization(dir, request: request)
        }
        library.onRetryDiarization = { [weak self] dir in
            self?.processingStarted()
            defer { self?.processingFinished() }
            try await coordinator.diarizeNow(dir)
        }
        library.onSkipDiarization = { [weak self] dir in
            self?.processingStarted()
            defer { self?.processingFinished() }
            try await coordinator.skipDiarization(dir)
        }
        return library
    }
    private var network: NetworkMonitor?
    private var setupRequestObserver: NSObjectProtocol?
    /// How the app menu is told whether to offer **Setup…**; the status
    /// item's own menu is reached directly.
    var onSetupAvailable: ((Bool) -> Void)?
    /// Takes up settings changed in the UI or configuration file.
    private var settingsApplier: SettingsApplier?
    /// Hears edits made to the config file from outside — above all the one
    /// that fixes a file verbemo could not read.
    private var configDiskWatch: ConfigWatch.DiskWatch?
    /// Whether the config file was unreadable the last time anybody looked,
    /// so that its becoming readable again is acted on once: the sessions
    /// held while it was broken are still in the folder and need offering to
    /// the queue again.
    private var configWasUnreadable = false
    private var recordRequestObserver: NSObjectProtocol?
    private var activateObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    /// App Nap throttles timers, network and IPC for an app nobody is looking
    /// at — which is verbemo's normal condition and exactly when it must not be
    /// slow. A recorder that answers a request three seconds late has already
    /// missed the beginning of the meeting. Idle sleep is allowed between meetings.
    private var awake: NSObjectProtocol?
    /// Held only while recording: the Mac may sleep between meetings, but not
    /// in the middle of one.
    private var recordingActivity: NSObjectProtocol?
    private var automaticFeaturesStarted = false
    private var mediaImportTask: Task<Void, Never>?
    private var importOperationID: UUID?
    private var cancelledImportOperationID: UUID?
    private var imports = ImportQueue()
    /// The request to stop the importer mid-file, kept so that a run started
    /// after it can wait for it: arriving late, it would stop the new run.
    private var importStop: Task<Void, Never>?

    init(root: URL, followsConfiguredRoot: Bool = true, autoRecord watcher: AutoRecordController? = nil,
         operations: ProcessingOperations = .shared, calendar: CalendarWatcher = CalendarWatcher()) {
        self.root = root
        self.calendar = calendar
        window = ApplicationWindow(calendar: calendar, operations: operations)
        self.followsConfiguredRoot = followsConfiguredRoot
        self.operations = operations
        transcription = TranscriptionCoordinator(operations: operations)
        mediaImport = MediaImportCoordinator(root: root, operations: operations)

        let settings = Config.autoRecord()
        // The calendar is worth reading for names even when it isn't a
        // trigger: "Integration sync (zoom.us)" beats "20:39" in a folder list
        // whether or not the event is what started the recording.
        self.autoRecord = watcher ?? AutoRecordController(
            settings: settings, calendar: calendar,
            canStartRecording: { [callIntegrations] in SetupPermissions.microphone() == .granted || callIntegrations.directCallReady },
            callObservations: { [callIntegrations] in callIntegrations.observations })
        sweeps = SweepScheduler(
            waitForQueue: { [transcription] in await transcription.waitUntilIdle() },
            sweep: { [weak self] in
                guard let self, !isStopping else { return }
                await PostProcessor.sweep(root: root)
                sessionsChanged()
            }, operations: operations)
        sweeps.onActivityChange = { [weak self] in self?.updates.activityDidChange() }

        menuBar.onToggle = { [weak self] in self?.toggle() }
        menuBar.onTogglePause = { [weak self] in self?.togglePause() }
        menuBar.onToggleAutoRecord = { [weak self] in self?.toggleAutoRecord() }
        window.onOpenFolder = { [weak self] in self?.openFolder() }
        menuBar.onShowMeetings = { [weak self] in self?.showMeetings() }
        menuBar.onShowRecording = { [weak self] in
            guard let self, self.session != nil else { return }
            self.window.showActiveRecording()
            self.window.bringToFront()
        }
        menuBar.onImport = { [weak self] in self?.chooseMediaToImport() }
        menuBar.onShowSettings = { [weak self] in self?.showSettings() }
        menuBar.onShowSetup = { [weak self] in self?.showSetup() }
        window.onCheckForUpdates = { [weak self] in self?.checkForUpdates() }
        menuBar.onQuit = { NSApp.terminate(nil) }
        menuBar.update(state: .idle, elapsed: nil)
        if let info = Runtime.appBundle?.infoDictionary, info["VerbemoPreview"] as? Bool == true,
           let version = info["CFBundleShortVersionString"] as? String {
            let service = PreviewUpdates { try await PreviewRelease.latest(after: version) }
            service.onChange = { [weak self] state in self?.window.previewUpdateState = state }
            previewUpdates = service
            service.start()
        }
        window.updatesAvailable = updates.isAvailable || previewUpdates != nil
        window.readAudioLevels = { [weak self] in self?.session?.audioLevels ?? (.off, .off) }

        window.libraryProvider = { [weak self] in self?.recordings }
        window.onRenameRecording = { [weak self] name in
            guard let session = self?.session else { throw CocoaError(.fileNoSuchFile) }
            try session.rename(to: name)
        }
        window.onToggle = { [weak self] in self?.toggle() }
        window.recordingCalendar = { [weak self] date in
            guard let self, Config.useCalendar(), self.calendar.authorized else { return nil }
            return (self.calendar.bestMatch(for: Date()), self.calendar.meetings(on: date))
        }
        window.calendarSearch = { [weak self] query in
            guard let self else { throw CancellationError() }
            return try await self.calendar.search(query)
        }
        window.calendarResolve = { [weak self] meeting in
            guard let self else { throw CancellationError() }
            return try await self.calendar.resolve(meeting)
        }
        window.onStartRecording = { [weak self] title, meeting in
            guard let self, self.session == nil else { return }
            self.autoRecord.noteManualStart()
            let context = self.recordingContext(meeting: Config.useCalendar() ? meeting : nil)
            self.startSession(trigger: .manual, context: context, title: title)
        }
        window.onTogglePause = { [weak self] in self?.togglePause() }
        window.onToggleAutoRecord = { [weak self] in self?.toggleAutoRecord() }
        window.onToggleLive = { [weak self] enabled in self?.toggleLive(enabled) }
        window.onImportFiles = { [weak self] files in self?.importFiles(files) }
        window.onCancelImport = { [weak self] in self?.cancelImport() }
        window.onChooseImport = { [weak self] in self?.chooseMediaToImport() }
        window.updateLivePreference(enabled: Config.liveTranscriptionEnabled())
        if Config.showWindowAtLaunch(), !SetupState.isPending { window.show() }

        window.settings.onKTalkEnabledWithLaunchConsent = { [weak self] in self?.pendingKTalkLaunch = .enable }
        window.settings.onKTalkLaunch = { [weak self] restart in self?.launchKTalk(restart: restart) }
        autoRecord.currentSession = { [weak self] in self?.session }
        callIntegrations.onChange = { [weak self] observations in
            self?.autoRecord.observeCallBoundary(observations)
            self?.session?.updateCallObservation(observations)
        }
        autoRecord.startRecording = { [weak self] trigger, context in
            self?.startSession(trigger: trigger, context: context) ?? false
        }
        autoRecord.stopRecording = { [weak self] reason in
            self?.stopSession(reason: reason)
        }

        // Adopt anything a crash left behind *before* the queue scans, so a
        // rescued session is transcribed in the same pass as the clean ones.
        RecordingSession.recoverInterrupted(root: root)

        menuBar.updateAutoRecord(enabled: autoRecord.enabled, notice: nil)
        window.updateAutoRecord(enabled: autoRecord.enabled, decision: nil)
        tick()

        // Runs for the life of the daemon, not just while recording: the menu
        // also shows what the auto-record loop is thinking, and a status line
        // that only updates during a recording is worse than none.
        ticker = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }

        if let ticker { RunLoop.main.add(ticker, forMode: .common) }

        Notifications.install { [weak self] folder in
            if let folder {
                Analytics.track(.artifactOpened, [
                    .artifact: .text(Analytics.Artifact.sessionFolder.rawValue),
                ])
                NSWorkspace.shared.open(folder)
            } else {
                self?.showWindow()
            }
        }

        awake = ProcessInfo.processInfo.beginActivity(
            options: Wakefulness.lifetime,
            reason: "verbemo watches for meetings and answers its command line")

        offerSetup()
        settingsApplier = SettingsApplier(
            apply: { [weak self] change in self?.take(change) },
            always: { [weak self] in
                self?.showConfigProblems()
                // auto_record.enabled is written by Settings, the setup form,
                // the menu and the status window alike, and obeyed from here.
                self?.callIntegrations.reloadConfiguration()
                self?.autoRecord.reloadSettings()
                self?.showAutoRecord()
                self?.mcp.refresh()
            })
        configDiskWatch = ConfigWatch.DiskWatch()
        window.mcp = mcp
        window.cleanup = cleanup
        cleanup.onChange = { [weak self] in
            self?.window.cleanupChanged()
            self?.sessionsChanged()
        }
        operations.observeHistory { [weak self] task, completion in
            guard let self, mcp.listeningAddress != nil, let dir = task.session,
                  MCPContract.normalizedRoot(dir.deletingLastPathComponent()) == MCPContract.normalizedRoot(root) else { return }
            let state: String
            switch completion {
            case .completed?: state = "completed"
            case .failed?: state = "failed"
            case .cancelled?: state = "cancelled"
            case nil: state = String(describing: task.state)
            }
            mcp.workspace.journal(root).record(id: task.id, tool: "processing",
                meeting: MCPContract.meetingID(root: root, relative: dir.lastPathComponent), state: state, terminal: completion != nil,
                stage: String(describing: task.kind))
        }
        mcp.workspace.diagnostics = { [weak self] in
            guard let self else { return [:] }
            var fields: [String: MCPJSON] = [
                "auto_record_enabled": .bool(autoRecord.enabled),
                "auto_record_warning": .bool(autoRecord.notice != nil),
                "auto_record_state": .string(MCPStatus.automation(autoRecord.phase, enabled: autoRecord.enabled,
                                                                 notice: autoRecord.notice))
            ]
            if let session {
                fields["trigger"] = .string(session.trigger.rawValue)
                fields["started_at"] = .string(ISO8601DateFormatter().string(from: session.startedAt))
                let levels = session.audioLevels
                if case .level(let mic) = levels.mic, mic.isFinite { fields["microphone_db"] = .number(20 * log10(max(0.000001, Double(mic)))) }
                if case .level(let system) = levels.system, system.isFinite { fields["system_db"] = .number(20 * log10(max(0.000001, Double(system)))) }
            }
            return fields
        }
        mcp.workspace.perform = { [weak self] name, args, runtime in
            guard let self else { throw MCPFailure(.serverStopping) }
            return try await self.performMCP(name, args, runtime)
        }
        mcp.refresh()
        showConfigProblems()
        setupRequestObserver = SetupRequest.observe { [weak self] in self?.showSetup() }
        activateObserver = SingleInstance.observe { [weak self] in self?.showWindow() }
        // A recording does not go on across a sleep. The Mac only sleeps
        // mid-recording when somebody shuts the lid or chooses Sleep — idle
        // sleep is held off while recording — and for this Mac that is the
        // end of the meeting. Carrying on meant a track that paused for the
        // length of the sleep beside one that did not, a mic restart asked
        // to pad hours of silence, and a duration ceiling reached the moment
        // the lid opened. Stopping here keeps what was recorded exactly as it
        // was; a call still going on after wake is a new recording.
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.autoRecord.noteSystemSleep()
                self?.stopSession(reason: "system-sleep")
            }
        }
        recordRequestObserver = RecordRequest.observe { [weak self] action in
            self?.perform(action)
        }
        // The wizard may remain open indefinitely, including after a revoked
        // permission sent an existing installation back to setup. Watching a
        // call must not wait for that window or for a calendar permission
        // prompt. The watcher itself waits for an already-granted microphone.
        pendingKTalkLaunch = Config.ktalkIntegration().enabled && Config.flag(.ktalkLaunch, in: Config.raw()) ? .startup : nil
        callIntegrations.reloadConfiguration()
        autoRecord.start()
        showAutoRecord()
        if SetupState.isPending {
            showSetup()
        } else {
            startAutomaticFeatures()
        }
    }

    /// Where verbemo is visible: the menu bar, the Dock, both, or neither.
    ///
    /// Applied while running rather than at the next launch, which is the
    /// whole reason the two switches are safe to offer. Turning off the last
    /// icon leaves a program with nowhere to click, and someone who has just
    /// done it by accident should be able to see what happened and put it
    /// back in the window they are already standing in — not restart the
    /// program to find out.
    private func applyIconPreferences() {
        menuBar.setVisible(Config.menuBarIcon())
        window.applyDockPreference()
    }

    /// Resume processing after setup. Microphone
    /// watching starts independently, so this window cannot suppress meetings.
    private func startAutomaticFeatures() {
        guard !isStopping, !automaticFeaturesStarted else { return }
        automaticFeaturesStarted = true

        processingStarted()
        Task { [transcription, root, self] in
            defer { processingFinished() }
            await transcription.setStatusHandler { _ in
                Task { @MainActor [weak self] in
                    self?.processingStatusChanged()
                }
            }
            await transcription.resumePending(root: root)
            if !isStopping { cleanup.start() }
            // After the queue has drained, not merely after it has been asked
            // to start: a session that transcribes in this pass gets named
            // and summarized by the coordinator itself, and the sweep is only
            // for what was left over from earlier runs. `resumePending`
            // returns as soon as its drain begins, and a sweep started then
            // walked the folder alongside it.
            sweeps.request()
            await transcription.waitUntilIdle()
        }

        // A backlog deferred for want of a model is only half-solved by
        // recording the fact — something has to come back for it when the
        // network does.
        let monitor = NetworkMonitor { [weak self] in
            Task { @MainActor [weak self] in self?.sweeps.request() }
        }
        monitor.start()
        network = monitor

        if Config.useCalendar() || Config.autoRecord().calendar {
            Task { [weak self] in
                guard let self, !self.isStopping else { return }
                self.calendar.importOwnEmailsIfNeeded()
            }
        }
        autoRecord.reloadSettings()
        showAutoRecord()
    }

    /// Start or stop by signal — `kill -USR1 $(pgrep -x verbemo)` — so a hotkey
    /// tool can drive recording without going through the menu.
    func toggleRecording() { toggle() }

    func checkForUpdates(showAbout: Bool = false) {
        if let previewUpdates {
            if showAbout { self.showAbout() }
            previewUpdates.checkManually()
        } else {
            updates.checkForUpdates()
        }
    }

    /// Both menu commands end here, so there is one picker and one import
    /// pipeline regardless of where a person starts from.
    func chooseMediaToImport() {
        guard !isStopping else { return }
        guard let files = MediaImportPicker.choose(), !files.isEmpty else { return }
        importFiles(files)
    }

    /// Also used by drag-and-drop entry points in the meeting and live pages. The importer
    /// publishes complete filesystem sessions; only then are they handed to
    /// the ordinary transcription queue, exactly like a recording just ended.
    func importFiles(_ files: [URL]) {
        guard operations.isAccepting else { imports.close(); return }
        if let id = importOperationID,
           !operations.snapshot().contains(where: { $0.id == id && $0.state != .cancelling }) {
            noteImportCancellation(id)
        }
        if imports.add(files) { startImportRun() }
        updates.activityDidChange()
    }

    /// One run of the importer: batch after batch until nothing is waiting
    /// or somebody cancels, then one summary for the whole run.
    private func startImportRun() {
        guard let ticket = try? operations.register(session: nil, kind: .importMedia) else {
            imports.close()
            _ = imports.runEnded()
            return
        }
        importOperationID = ticket.id
        cancelledImportOperationID = nil
        window.navigate(.allMeetings)
        window.bringToFront()
        let stop = importStop
        mediaImportTask = Task { [weak self, mediaImport] in
            do {
                try await ticket.run { [weak self, mediaImport] in
                    guard let self else { return }
                    await withTaskCancellationHandler {
                        await self.runImportBatches(ticket.id, after: stop, using: mediaImport)
                    } onCancel: {
                        Task { @MainActor [weak self] in self?.noteImportCancellation(ticket.id) }
                    }
                }
            } catch {
                self?.noteImportCancellation(ticket.id)
                self?.finishImport(.init(cancelled: true))
            }
            guard let self, importOperationID == ticket.id else { return }
            mediaImportTask = nil
            importOperationID = nil
            cancelledImportOperationID = nil
            if !operations.isAccepting { imports.close() }
            // Files dropped while this run was stopping are a new request.
            if imports.runEnded() {
                startImportRun()
            } else {
                adoptPendingRoot()
            }
            updates.activityDidChange()
        }
    }

    private func runImportBatches(_ id: UUID, after stop: Task<Void, Never>?,
                                  using mediaImport: MediaImportCoordinator) async {
        await stop?.value
        var combined = MediaImportCoordinator.Result()
        while !Task.isCancelled, let batch = imports.nextBatch() {
            let result = await mediaImport.importFiles(batch) { [weak self] update in
                Task { @MainActor [weak self] in self?.showImport(update) }
            }
            combined.imported.append(contentsOf: result.imported)
            combined.duplicates.append(contentsOf: result.duplicates)
            combined.failures.append(contentsOf: result.failures)
            combined.cancelled = combined.cancelled || result.cancelled
            for imported in result.imported {
                guard !Task.isCancelled else { break }
                processingStarted()
                await transcription.enqueue(imported.session)
                Task { [self, transcription] in
                    await transcription.waitUntilIdle()
                    processingFinished()
                }
            }
            if result.cancelled { noteImportCancellation(id); break }
        }
        if Task.isCancelled {
            noteImportCancellation(id)
            combined.cancelled = true
        }
        if combined.cancelled {
            operations.reportCancellation()
        } else if !combined.failures.isEmpty {
            operations.reportFailure(MediaImportPresentation.finished(combined).label)
        }
        finishImport(combined)
    }

    private func noteImportCancellation(_ id: UUID) {
        guard importOperationID == id, cancelledImportOperationID != id else { return }
        cancelledImportOperationID = id
        if operations.isAccepting { imports.cancel() } else { imports.close() }
    }

    func cancelImport() {
        if let id = importOperationID { noteImportCancellation(id) } else { imports.cancel() }
        mediaImportTask?.cancel()
        let previous = importStop
        importStop = Task { [mediaImport] in
            await previous?.value
            await mediaImport.cancel()
        }
    }

    /// Entered only after QuitGate accepts quitting; admission closes before capture stops.
    func prepareForTermination(completion: @escaping () -> Void) -> Bool {
        let task = termination.begin(stop: { [self] in
            stopServices()
            stopSession(reason: "app-quit")
            let text = localised("Stopping…", "Останавливаю…")
            window.showStopping(text)
        }, finishRecording: { [self] in
            await recordingCleanup?.value
            await liveTransitions.wait()
            await liveTranscription.finishRecording()
        }, finishServices: { [self] in
            await mcp.stop()
            await callIntegrations.stop()
            await importStop?.value
            await mediaImportTask?.value
            for task in uiCleanup { await task.value }
            uiCleanup.removeAll()
            if let awake { ProcessInfo.processInfo.endActivity(awake); self.awake = nil }
        })
        Task { await task.value; completion() }
        return true
    }

    private func stopServices() {
        mcp.stopAdmission()
        ticker?.invalidate(); ticker = nil
        autoRecord.stop()
        ktalkLaunchTask?.cancel()
        callIntegrations.stopAdmission()
        network?.stop(); network = nil
        settingsApplier = nil
        configDiskWatch = nil
        if let setupRequestObserver { DistributedNotificationCenter.default().removeObserver(setupRequestObserver) }
        if let recordRequestObserver { DistributedNotificationCenter.default().removeObserver(recordRequestObserver) }
        if let activateObserver { DistributedNotificationCenter.default().removeObserver(activateObserver) }
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        imports.close()
        cancelImport()
        uiCleanup = window.stopForTermination()
        uiCleanup.append(cleanup.stopForTermination())
        if recordingsBuilt { uiCleanup += recordings.stopForTermination() }
        if setupBuilt { uiCleanup += setupPage.stopForTermination() }
    }

    private func showImport(_ update: MediaImportCoordinator.Update) {
        window.updateImport(update)
    }

    private func finishImport(_ result: MediaImportCoordinator.Result) {
        if let job = mcp.workspace.importJob, job.id == importOperationID {
            let allowed = mcp.workspace.importSources
            func item(_ source: URL, _ state: String, _ dir: URL?) -> MCPJSON? {
                guard allowed.contains(source) else { return nil }
                return .object(["file": .string(source.lastPathComponent), "state": .string(state),
                    "meeting_id": .optional(dir.map { MCPContract.meetingID(root: root, relative: $0.lastPathComponent) })])
            }
            let items = result.imported.compactMap { item($0.source, "imported", $0.session) }
                + result.duplicates.compactMap { item($0.source, "duplicate", $0.existingSession) }
                + result.failures.compactMap { item($0.source, "failed", nil) }
            mcp.workspace.importSources = []
            mcp.workspace.importJob = (job.id, .object(["items": .array(items), "state": .string(result.cancelled ? "cancelled" : "finished"),
                "imported": .int(result.imported.count), "duplicates": .int(result.duplicates.count),
                "failed": .int(result.failures.count)]))
        }
        window.finishImport(result)
    }

    /// Signals use the same AppKit confirmation and deferred cleanup as menu/Dock quit.
    func shutdown() { NSApp.terminate(nil) }

    /// What `verbemo record` asks for. Asking to start what is already running,
    /// or to stop what isn't, is not an error — it is the state the caller
    /// wanted, and scripts should be able to say it twice.
    private func perform(_ action: RecordRequest.Action) {
        switch action {
        case .start where session == nil: toggle()
        case .stop where session != nil: toggle()
        case .toggle: toggle()
        case .start, .stop: break
        }
    }

    private func toggle() {
        guard !isStopping else { return }
        if session == nil {
            autoRecord.noteManualStart()
            startSession(trigger: .manual, context: currentContext())
        } else {
            let stoppedAt = Date()
            autoRecord.noteManualStop()
            stopSession(reason: "manual", at: stoppedAt)
        }
    }

    private func togglePause() {
        guard !isStopping, let session else { return }
        if session.isPaused {
            session.resume()
        } else {
            session.pause()
        }
        tick()
    }

    /// The menu's and the main window's switch. It writes
    /// `auto_record.enabled` like every other surface does, so the answer
    /// survives a relaunch and Settings shows the same thing.
    private func toggleAutoRecord() {
        guard !isStopping else { return }
        autoRecord.setEnabled(!autoRecord.enabled)
        showAutoRecord()
    }

    private var ktalkLaunchAllowed: Bool {
        !isStopping && session == nil && !callIntegrations.observations.contains { $0.participation == .inCall }
            && Config.ktalkIntegration().enabled
    }

    private func launchKTalk(restart: Bool) {
        guard ktalkLaunchTask == nil, ktalkLaunchAllowed else { return }
        ktalkLaunchError = nil
        ktalkLaunchTask = Task { [weak self] in
            guard let self else { return }
            defer { ktalkLaunchTask = nil; if !isStopping { showAutoRecord() } }
            do {
                try await KTalkSetup.launch(restart: restart) { !Task.isCancelled && self.ktalkLaunchAllowed }
            } catch is CancellationError {
                return
            } catch { ktalkLaunchError = error.localizedDescription }
        }
    }

    private func showAutoRecord() {
        let automatic = Config.autoRecord()
        let ktalk = Config.ktalkIntegration()
        let connection = ktalk.enabled ? callIntegrations.connection : nil
        if !ktalk.enabled {
            pendingKTalkLaunch = nil
            ktalkLaunchError = nil
            ktalkLaunchTask?.cancel()
        } else if pendingKTalkLaunch == .startup && !Config.flag(.ktalkLaunch, in: Config.raw()) {
            pendingKTalkLaunch = nil
        }
        if pendingKTalkLaunch != nil, let connection, connection != .checking, connection != .missingSpace {
            pendingKTalkLaunch = nil
            if connection == .notRunning { launchKTalk(restart: false) }
        }
        let accessibility = SetupPermissions.accessibility()
        let calendarPermission = SetupPermissions.calendar()
        let access = ActivityAccess(
            microphone: SetupPermissions.microphone(),
            systemAudio: SetupPermissions.rememberedSystemAudio(heardAt: SetupState.systemAudioHeardAt()),
            calendar: Config.useCalendar() || automatic.calendar
                ? (calendarPermission == .notAsked && calendar.authorized ? .granted : calendarPermission) : nil,
            micActivity: automatic.micActivity, autoCalendar: automatic.calendar,
            hasSelectedCalendar: !automatic.calendar || automatic.micActivity || !calendar.selectedCalendars().isEmpty,
            directCallReady: session.map { $0.captureSource == .direct } ?? callIntegrations.directCallReady,
            accessibility: ktalk.enabled && ktalk.accessibility ? accessibility : nil,
            ktalk: connection, ktalkCapture: session?.captureSource.title)
        let restartBlocked = connection == .portClosed && !ktalkLaunchAllowed
        let status = [connection?.detail ?? callIntegrations.statusText, session?.captureSource.title,
                      restartBlocked ? localised("Restart is available after the call and recording end.", "Перезапуск доступен после окончания встречи и записи.") : nil,
                      connection == .connected ? nil : ktalkLaunchError].compactMap { $0 }.joined(separator: "\n")
        window.settings.updateKTalkStatus(status, connection: connection, busy: ktalkLaunchTask != nil, blocked: !ktalkLaunchAllowed)
        window.settings.updateAccessibility(accessibility)
        let decision = autoRecord.enabled ? access.automaticBlockReason ?? autoRecord.notice?.title ?? autoRecord.lastDecision : nil
        menuBar.updateAutoRecord(enabled: autoRecord.enabled, notice: autoRecord.notice)
        let activity = operations.snapshot()
        window.updateActivity(activity, access: access)
        window.updateAutoRecord(enabled: autoRecord.enabled, decision: decision,
            blocked: autoRecord.notice != nil || access.automaticBlockReason != nil)
        menuBar.updateActivity(activity)
    }

    /// The main window's live-transcript switch. It only writes, as the
    /// setup form's switch does; the recording is rewired by `take`, which
    /// hears both.
    private func toggleLive(_ enabled: Bool) {
        guard !isStopping else { return }
        let wasEnabled = Config.liveTranscriptionEnabled()
        Config.update(
            path: ["live_transcription", "enabled"], value: enabled ? true : nil)
        // Download/retry also works when the preference was already on.
        if enabled && wasEnabled { rewireLive(true) }
    }

    /// One setting that changed while verbemo was running.
    private func take(_ change: SettingsApplier.Change) {
        guard !isStopping else { return }
        switch change {
        case .liveTranscription(let enabled):
            window.updateLivePreference(enabled: enabled)
            rewireLive(enabled)
        case .icons:
            applyIconPreferences()
        case .recordingsRoot(let folder):
            guard followsConfiguredRoot else { return }
            pendingRoot = folder
            mcp.refresh()
            adoptPendingRoot()
        }
    }

    /// Move to the recordings folder the config now names, if nothing is
    /// being written into the old one.
    ///
    /// Choosing a folder in Setup used to change nothing until the next
    /// launch, and said nothing about it: the next meeting went on landing
    /// in the old folder while the window showed the new one. Now the next
    /// recording or import goes to the new folder, and the meeting library
    /// shows what is in it. A recording or an import under way finishes where
    /// it started — a session is one folder — and the move waits for it.
    private func adoptPendingRoot() {
        guard !isStopping, let folder = pendingRoot, session == nil, mediaImportTask == nil else { return }
        defer { mcp.refresh() }
        pendingRoot = nil
        guard folder != root.standardizedFileURL else { return }
        root = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // For the same reason `Run` sits in the recordings folder at launch:
        // an agent CLI started anywhere else goes looking around it.
        FileManager.default.changeCurrentDirectoryPath(folder.path)
        mediaImport = MediaImportCoordinator(root: folder, operations: operations)
        FileHandle.standardError.write(Data("recordings → \(folder.path)\n".utf8))
        // The new folder may be an old one, with its own leftovers: a crash
        // to adopt, sessions nobody transcribed.
        RecordingSession.recoverInterrupted(root: folder)
        if automaticFeaturesStarted { catchUp() }
        if recordingsBuilt { recordings.setRoot(folder) }
    }

    /// Start or stop the live transcript under a recording already running.
    private func rewireLive(_ enabled: Bool) {
        guard !isStopping, let session else { return }

        // Close the old epoch synchronously. Any partial result already in
        // flight is rejected by the coordinator's epoch check.
        session.installLiveAudioSinks(mic: nil, system: nil)
        let language = LiveTranscriptionLanguage.prompt(for: Config.transcriptionLanguage())
        liveTransitions.append { [liveTranscription] in
            await liveTranscription.setEnabled(enabled, language: language)
        }
    }

    /// What we can tell about a meeting being started by hand: whichever call
    /// app is already holding the microphone, plus the calendar's view of now.
    private func currentContext() -> MeetingContext {
        recordingContext(meeting: Config.useCalendar() ? calendar.bestMatch(for: Date()) : nil)
    }

    private func recordingContext(meeting: CalendarWatcher.Meeting?) -> MeetingContext {
        let settings = Config.autoRecord()
        let mic = MicActivityMonitor.check(
            callApps: settings.callApps, ignoring: settings.ignoreApps
        )
        var context = MeetingContext(
            meeting: meeting,
            app: mic.names.first,
            appFamilies: mic.families
        )
        let signal = CallIntegrationBridge.signal(microphone: mic, observations: callIntegrations.observations,
            settings: settings, now: Date())
        context.applyCall(signal.observation ?? callIntegrations.observations.first(where: { mic.families.contains($0.application.bundleID) }))
        return context
    }

    /// Whether a recording is running once this returns. The auto-record
    /// loop decides from the answer when to try again.
    @discardableResult
    private func startSession(trigger: RecordingSession.Trigger, context: MeetingContext, title: String? = nil) -> Bool {
        guard !isStopping, recordingCleanup == nil else { return false }
        guard session == nil else { return true }
        do {
            var context = context
            if context.callObservation == nil,
               let joined = CallIntegrationMonitor.directCandidate(in: callIntegrations.observations) {
                context.applyCall(joined)
            }
            let newSession = try RecordingSession(root: root, context: context, trigger: trigger, title: title,
                                                 callObservations: callIntegrations.observations)
            newSession.updateCallObservation(callIntegrations.observations)
            newSession.onSourceChange = { [weak self, weak newSession] source in
                guard let self, let newSession, self.session === newSession else { return }
                self.captureSourceChanged(source, session: newSession)
            }
            try newSession.start(callAudio: callIntegrations.audioFactory(for: context.callObservation))
            session = newSession
            EventAction.notify("meeting.created", in: newSession.dir)
            updates.activityDidChange()
            FileHandle.standardError.write(Data(
                "● recording (\(trigger.rawValue)) → \(newSession.dir.path)\n".utf8
            ))
            if trigger != .manual, newSession.captureSource == .ordinary {
                notifyUser(
                    title: localised("verbemo — recording started", "verbemo — запись началась"),
                    body: context.folderSuffix ?? newSession.dir.lastPathComponent,
                    opening: newSession.dir
                )
            }
        } catch {
            Analytics.track(.recordingStartFailed, [
                .trigger: .text(trigger.rawValue),
                .component: .text(
                    (error as? RecordingSession.StartFailure)?.analyticsComponent ?? "unknown"),
                .reason: .text(Analytics.reason(for: error).rawValue),
            ])
            FileHandle.standardError.write(Data("recording start failed: \(error)\n".utf8))
            // One banner, replaced by each repeat rather than stacked under
            // it: an auto-start retrying against the same refusal has nothing
            // new to say the second time.
            notifyUser(
                title: localised("verbemo — recording failed", "verbemo — не удалось начать запись"),
                body: "\(error)",
                replacing: Self.startFailedBanner)
            return false
        }

        recordingActivity = ProcessInfo.processInfo.beginActivity(
            options: Wakefulness.recording,
            reason: "verbemo is recording a meeting")

        guard let newSession = session else { return true }
        let liveEnabled = Config.liveTranscriptionEnabled()
        let liveLanguage = LiveTranscriptionLanguage.prompt(for: Config.transcriptionLanguage())
        liveTransitions.append { [weak self, liveTranscription] in
            await liveTranscription.beginRecording(
                enabled: liveEnabled,
                language: liveLanguage,
                participants: newSession.captureSource.usesParticipantAudio,
                startedAt: newSession.startedAt,
                update: { [weak self] snapshot in
                    Task { @MainActor in self?.showLive(snapshot) }
                },
                // The sinks arrive when Nemotron starts consuming, which is
                // several seconds after the recording began. Only the session
                // that asked for them may have them.
                attach: { [weak self] sinks in
                    Task { @MainActor in
                        guard let self, self.session === newSession else { return }
                        newSession.installLiveAudioSinks(
                            mic: sinks?.mic, system: sinks?.system, participants: sinks?.participants)
                    }
                }
            )
        }

        present(newSession.captureSource == .preparing ? .preparing : .recording, elapsed: "0:00")
        return true
    }

    private func captureSourceChanged(_ source: RecordingSession.CaptureSource, session: RecordingSession) {
        if source == .fallback {
            let language = LiveTranscriptionLanguage.prompt(for: Config.transcriptionLanguage())
            liveTransitions.append { [liveTranscription] in await liveTranscription.useOrdinarySources(language: language) }
            notifyUser(title: localised("Using microphone and system audio", "Запись с микрофона и системного звука"),
                body: localised("Direct call audio is unavailable. Your microphone is recorded independently of mute in KTalk.",
                    "Прямой звук звонка недоступен. Микрофон записывается независимо от mute в KTalk."), opening: session.dir)
        } else if source == .direct, session.trigger != .manual {
            notifyUser(title: localised("verbemo — recording started", "verbemo — запись началась"),
                body: session.title ?? session.dir.lastPathComponent, opening: session.dir)
        } else if source == .ended, session.trigger != .manual {
            stopSession(reason: "call-ended-confirmed")
        } else if source == .failed {
            notifyUser(title: localised("Recording stopped: audio unavailable", "Запись остановлена: звук недоступен"),
                body: session.sourceError ?? localised("Check audio access in Settings.", "Проверьте доступ к звуку в настройках."),
                opening: session.dir)
            autoRecord.noteCaptureFailure()
            stopSession(reason: "capture-failed")
        }
        tick()
    }

    private static let startFailedBanner = "recording-start-failed"

    private func stopSession(reason: String = "manual", at ended: Date = Date()) {
        if let recordingActivity {
            ProcessInfo.processInfo.endActivity(recordingActivity)
            self.recordingActivity = nil
        }
        guard let session else { return }
        session.installLiveAudioSinks(mic: nil, system: nil)
        let result = session.stop(reason: reason, at: ended, settings: Config.autoRecord())
        let duration = ended.timeIntervalSince(session.startedAt)
        let cleanup = Task { [weak self] in
            await session.finishCapture()
            self?.recordingCleanup = nil
            if reason == "call-changed", let self, !isStopping { autoRecord.resumeAfterCallChange() }
        }
        recordingCleanup = cleanup
        FileHandle.standardError.write(Data(
            "○ stopped (\(reason)) · \(Self.format(duration)) · \(session.dir.path)\n".utf8
        ))
        processingStarted()
        self.session = nil
        present(.idle, elapsed: nil)
        adoptPendingRoot()

        if case .discardFailed(let message) = result {
            notifyUser(title: localised("Couldn’t remove short recording", "Не удалось удалить короткую запись"),
                       body: message)
        }
        let dir = session.dir
        // A folder whose meta.json could not be written is not a session yet:
        // queued, it failed at once for want of one and put a "transcription
        // failed" banner over a recording that had not failed at all. Its
        // manifest is kept, and the next launch's recovery finishes it and
        // hands it to the queue.
        let queue = result == .saved ? transcription : nil
        if result == .needsRecovery {
            FileHandle.standardError.write(Data(
                ("not queued: \(dir.lastPathComponent) has no meta.json yet — recovery "
                    + "finishes it at the next launch\n").utf8))
        }
        let handoff = liveTransitions.append { [liveTranscription] in
            // Drop the large streaming model before Parakeet begins its final,
            // canonical pass so the two heavyweight ASR pipelines don't
            // compete for memory or the Neural Engine.
            await cleanup.value
            await liveTranscription.finishRecording()
            await queue?.enqueue(dir)
        }
        Task { [self] in
            await handoff.value
            await queue?.waitUntilIdle()
            processingFinished()
        }
    }

    /// Say what is wrong with the config file, and pick up the work held
    /// while it could not be read once it can.
    private func showConfigProblems() {
        let problems = Config.problems()
        menuBar.updateConfigProblem(problems.first?.headline)
        window.updateConfigProblem(problems.first?.headline)

        let unreadable = Config.unreadableReason != nil
        defer { configWasUnreadable = unreadable }
        guard configWasUnreadable, !unreadable, automaticFeaturesStarted else { return }
        catchUp()
    }

    /// Offer the current recordings folder to the queue, and sweep it once
    /// the queue has drained. A fixed config that also names a new folder
    /// asks for this twice in one turn — once for the folder, once for the
    /// file — and gets the queue asked twice, which it takes as once, and
    /// one sweep.
    private func catchUp() {
        guard !isStopping else { return }
        let folder = root
        processingStarted()
        Task { [transcription, self] in
            await transcription.resumePending(root: folder)
            sweeps.request()
            await transcription.waitUntilIdle()
            processingFinished()
        }
    }

    private func processingStatusChanged() {
        guard !isStopping else { return }
        // Each change of status follows the end of a session's work — its
        // transcript, names and summary — or the start of the next, so the
        // meeting library reads again rather than going on offering
        // Finish processing for work that has been done.
        sessionsChanged()
    }

    /// The recordings folder changed behind the meeting library's back.
    private func sessionsChanged() {
        if recordingsBuilt { recordings.sessionsChanged() }
    }

    private func showLive(_ snapshot: LiveTranscriptionCoordinator.Snapshot) {
        liveRecordingStatus = snapshot.status
        updateActiveRecording()
        window.updateLive(snapshot)
        switch snapshot.status {
        case .overloaded, .error:
            // The coordinator has closed its queues; detach here as well so
            // the real-time recorders stop making now-unused buffer copies.
            session?.installLiveAudioSinks(mic: nil, system: nil)
        case .idle, .paused, .downloading, .loading, .live, .modelMissing:
            break
        }
    }

    /// Bring the main window up — from the menu, a notification, or a
    /// second launch of an already-running verbemo. All three are someone
    /// asking for the window this second, so it comes forward rather than
    /// waiting behind whatever they were looking at.
    func showWindow() { window.bringToFront() }

    /// Settings use the same window as meetings, including menu-bar activation.
    func showSettings() {
        guard !isStopping else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.navigate(.general)
        window.bringToFront()
    }

    /// About is a page in the same window.
    func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        window.navigate(.about)
        window.bringToFront()
    }

    /// First-run setup: opened by the first launch, by the menu item while
    /// that is still there, and by `verbemo setup` at any time.
    ///
    /// The command resets the marker before it rings, which is what makes it
    /// the way back to the wizard on a machine that has been through setup —
    /// so the menus are asked again here, and the item is on offer for as
    /// long as the first run is unfinished.
    func showSetup() {
        guard !isStopping else { return }
        NSApp.activate(ignoringOtherApps: true)
        offerSetup()
        window.presentSetup(setupPage)
    }

    /// Offer permissions while first-run setup is pending. The CLI can reopen it.
    private func offerSetup() {
        let available = SetupState.isPending
        menuBar.setupAvailable(available)
        onSetupAvailable?(available)
    }

    /// A repeated Dock click minimizes the visible workspace.
    func toggleWindow(alreadyActive: Bool) {
        if alreadyActive, window.isVisible {
            window.minimize()
        } else {
            window.show()
        }
    }

    /// Reflect state everywhere it's shown at once, so the three surfaces can
    /// never disagree about whether something is being recorded.
    private func present(_ state: MenuBarController.State, elapsed: String?) {
        menuBar.update(state: state, elapsed: elapsed)
        window.updateCaptureSource(session?.captureSource ?? .ordinary, tracks: session?.capturedParticipantTracks ?? [],
                                   recovering: session?.sourceError != nil)
        window.recordingTitle = session?.title ?? localised("New meeting", "Новая встреча")
        window.update(state: state, elapsed: elapsed)
        updateActiveRecording()
        DockPresentation.update(state: state, elapsed: elapsed)
    }

    private func updateActiveRecording() {
        guard recordingsBuilt else { return }
        recordings.setActiveRecording(session.map {
            MeetingPresentation.ActiveRecording(dir: $0.dir, title: $0.title ?? localised("New meeting", "Новая встреча"), started: $0.startedAt, paused: $0.isPaused, liveStatus: liveRecordingStatus, captureSource: $0.captureSource)
        })
    }

    private func tick() {
        guard !isStopping else { return }
        showAutoRecord()
        guard let session else { return }
        present(
            session.isPaused ? .paused : session.captureSource == .preparing ? .preparing : session.captureSource == .ended ? .waiting : .recording,
            elapsed: Self.format(Date().timeIntervalSince(session.startedAt))
        )
    }

    private func openFolder() {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        Analytics.track(.artifactOpened, [
            .artifact: .text(Analytics.Artifact.recordingsRoot.rawValue),
        ])
        NSWorkspace.shared.open(root)
    }

    private func showMeetings() {
        guard !isStopping else { return }
        // A session put back in the queue should start transcribing now, not
        // at the next launch — the person asking for it is watching.
        recordings.onRetranscribe = { [weak self] _ in
            self?.catchUp()
        }
        NSApp.activate(ignoringOtherApps: true)
        window.navigate(.allMeetings)
        window.bringToFront()
    }

    /// The elapsed time as the recording controls show it. Not private and not
    /// isolated because `verbemo doctor` prints the same number from a command
    /// that never touches AppKit, and one shape for it is the point.
    nonisolated static func format(_ interval: TimeInterval) -> String {
        let total = Int(interval)
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%d:%02d", m, s)
    }
}

/// Keeps the application icon as stable identity while the system-defined Dock
/// badge carries transient recording state. Appearance variants belong to the
/// app icon asset and follow the person's macOS appearance, not the recorder.
@MainActor
enum DockPresentation {
    static func update(
        state: MenuBarController.State,
        elapsed: String?,
        application: NSApplication = .shared
    ) {
        application.dockTile.badgeLabel = state == .idle ? nil : elapsed
    }
}

extension AppController {
    private func performMCP(_ name: String, _ args: MCPArguments, _ runtime: MCPLibrary.Runtime) async throws -> MCPJSON {
        let invalid = MCPFailure(.invalidParams)
        let changed = MCPFailure(.contentChanged)
        let ok = MCPJSON.object(["ok": .bool(true)])
        guard !isStopping, pendingRoot == nil, MCPContract.normalizedRoot(root) == runtime.root else { throw changed }
        if name == "list_job_history" || name == "get_job_history" {
            return try mcp.workspace.journal(runtime.root).history(args)
        }
        // Leaving setup via navigate() completes the wizard and starts automatic features.
        if window.presentingSetup {
            if ["open_app_view", "request_setting_edit", "delete_model", "request_ktalk_setup", "check_for_updates"].contains(name) { throw changed }
            if name == "request_local_action", let operation = try args.string("operation"),
               ["microphone", "audio_test", "calendar_permission", "mcp", "storage"].contains(operation) { throw changed }
        }
        if name == "request_setting_edit" {
            guard let key = try args.string("key"),
                  let entry = SettingsSchema.everyEntry.first(where: { $0.path.joined(separator: ".") == key }) else { throw invalid }
            window.navigate(SettingsPage.destination(for: entry.path))
            window.bringToFront()
            var state = "opened"
            if key == "recordings_dir" {
                let changedFolder = window.settings.setup.chooseRecordingsFolder {
                    (try? runtime.check()) != nil && self.mcp.workspace.grants.contains("settings") && !self.isStopping
                }
                state = changedFolder ? "selected" : "declined"
            }
            return .object(["state": .string(state), "request_id": .string(UUID().uuidString)])
        }
        if name == "check_provider" { return try await MCPPreferences.checkProvider(args) }
        if ["describe_settings", "validate_settings", "update_settings", "set_provider_secret"].contains(name) {
            if name == "update_settings", let key = try args.string("key") {
                let extra: String?
                switch key.split(separator: ".").first {
                case "auto_record", "system_audio", "mic_voice_processing", "keep_audio": extra = "recording"
                case "transcription", "summary", "speaker_names", "offline_echo_cancellation", "transcript_echo_filter": extra = "processing"
                case "calendar", "calendar_ids": extra = "calendar"
                case "cleanup": extra = "deletion"
                case "live_transcription": extra = "live"
                default: extra = nil
                }
                if let extra, !mcp.workspace.grants.contains(extra) { throw MCPFailure(.permissionDenied) }
                if key == "calendar_ids" {
                    guard calendar.authorized else { throw MCPFailure(.permissionDenied) }
                    let available = Set((calendar.availableCalendars() ?? []).map(\.calendarIdentifier))
                    let ids = (try args.string("value") ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                    guard Set(ids).isSubset(of: available) else { throw invalid }
                }
            }
            if let revision = try args.string("settings_revision") {
                guard let saved = mcp.workspace.settingsRevision, saved.id == revision,
                      saved.config == (try MCPConfiguration.read(home: .current)).raw else { throw changed }
            }
            let result = try MCPPreferences.apply(name, args)
            if name == "describe_settings" || name == "validate_settings" {
                let current = try MCPConfiguration.read(home: .current).raw
                if mcp.workspace.settingsRevision?.config != current {
                    mcp.workspace.settingsRevision = (UUID().uuidString, current)
                }
                var response = result.object ?? [:]
                response["settings_revision"] = .optional(mcp.workspace.settingsRevision?.id)
                return .object(response)
            }
            if name == "update_settings" { settingsApplier?.configChanged() }
            return result
        }
        if let modelID = try args.string("model_id") {
            guard Platform.supportsLocalModels, let model = ModelStorage().all().first(where: { $0.name == modelID }) else { throw invalid }
            if name == "delete_model" {
                window.navigate(.storage)
                window.bringToFront()
                try window.settings.requestModelDeletion(model)
            } else {
                try window.settings.setup.changeModelDownload(model, cancel: name == "cancel_model_download")
            }
            return .object(["state": .string("requested")])
        }
        if name == "list_models" {
            let storage = ModelStorage()
            let models = Platform.supportsLocalModels ? storage.all() : []
            let free = try? Home.current.url.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
            return .object(["free_bytes": .integer(free), "items": .array(models.map { model in
                .object(["model_id": .string(model.name), "installed": .bool(storage.isReady(model)),
                         "size_bytes": .int(model.bytes), "download_bytes": .int(model.advertisedBytes),
                         "downloading": .bool(window.settings.setup.downloading(model)),
                         "partial": .bool(model.bytes > 0 && !storage.isReady(model)),
                         "can_delete": .bool(model.bytes > 0 && window.settings.modelDeletionReason(model) == nil)])
            })])
        }
        let workspace = mcp.workspace
        if let result = try await macOperation(name, args, runtime) { return result }
        if name == "read_live_transcript" {
            guard let session, try args.string("meeting_id") == MCPContract.meetingID(root: root, relative: session.dir.lastPathComponent) else { throw changed }
            let snapshot = await liveTranscription.snapshot
            try runtime.check()
            guard self.session === session, workspace.grants.contains("live"), snapshot.isRecording else { throw changed }
            let cursor = try args.string("cursor")
            guard cursor == nil || args.values["offset"] == nil else { throw invalid }
            var offset = try args.integer("offset") ?? 0
            let limit = try args.integer("limit", range: 1...100) ?? 20
            let all: [MCPJSON] = snapshot.entries.map { entry in
                switch entry {
                case .resumed: return .object(["resumed": .bool(true)])
                case .speech(let block):
                    return .object(["speaker": .string(block.speaker.label), "text": .string(block.text),
                        "start_ms": .int(block.startMilliseconds), "provisional": .bool(block.isProvisional)])
                }
            }
            let meeting = session.dir.lastPathComponent
            func digest(_ n: Int) throws -> String {
                MCPContract.hash(try MCPJSON.array(Array(all.prefix(n))).encoded())
            }
            var gap = offset > all.count
            if let cursor {
                if let previous = workspace.liveCursor, previous.token == cursor, previous.meeting == meeting,
                   previous.offset <= all.count, try digest(previous.offset) == previous.digest { offset = previous.offset }
                else { gap = true }
            }
            if gap { offset = 0 }
            let end = offset + min(limit, all.count - offset)
            let next = UUID().uuidString
            workspace.liveCursor = (next, meeting, end, try digest(end))
            return .object(["items": .array(Array(all[offset..<end])), "total": .int(all.count),
                            "gap": .bool(gap), "next_cursor": .string(next)])
        }
        if name == "preview_import" {
            workspace.media = nil
            guard let selected = MediaImportPicker.choose(), !selected.isEmpty else { throw changed }
            try runtime.check()
            guard workspace.grants.contains("imports") else { throw MCPFailure(.permissionDenied) }
            let files = try selected.map(MCPWorkspace.Input.init)
            let id = UUID().uuidString
            guard Set(files.map(\.url)).count == files.count else { throw invalid }
            workspace.media = (id, ContinuousClock.now.advanced(by: .seconds(300)), files,
                               try MCPConfiguration.read(home: .current).raw)
            return .object(["preview_id": .string(id), "files": .array(files.map { .string($0.url.lastPathComponent) })])
        }
        if name == "start_import" {
            guard let preview = workspace.media, preview.id == (try args.string("preview_id")),
                  preview.expires > .now, preview.config == (try MCPConfiguration.read(home: .current)).raw, importOperationID == nil else { throw changed }
            workspace.media = nil
            guard try preview.files.allSatisfy({ try MCPWorkspace.Input($0.url) == $0 }) else { throw changed }
            importFiles(preview.files.map(\.url))
            guard let job = importOperationID else { throw changed }
            workspace.importSources = Set(preview.files.map(\.url))
            workspace.importJob = (job, .object(["state": .string("running")]))
            return .object(["job_id": .string(job.uuidString)])
        }
        if name == "get_import" || name == "cancel_import" {
            guard let job = workspace.importJob, job.id.uuidString == (try args.string("job_id")) else { throw changed }
            if name == "get_import" { return job.result }
            guard job.id == importOperationID else { throw changed }
            cancelImport()
            return ok
        }
        if name == "get_app_info" {
            return .object(["version": .string(Runtime.appBundle?.infoDictionary?["CFBundleShortVersionString"] as? String ?? "development"),
                "source": .string(AboutPage.sourceRepository), "support": .string(AboutPage.supportPage),
                "licenses": .string(AboutPage.originPage)])
        }
        if name == "check_for_updates" {
            checkForUpdates(showAbout: true)
            return .object(["state": .string("requested")])
        }
        if name == "request_local_action" {
            let request = UUID()
            switch try args.string("operation") {
            case "quit":
                func idle() -> Bool {
                    !isStopping && session == nil && mediaImportTask == nil && !cleanup.isRunning &&
                    !window.settings.setup.hasModelDownloads && operations.snapshot().isEmpty
                }
                guard workspace.pendingQuit == nil, idle() else { throw changed }
                workspace.pendingQuit = request
                defer { if workspace.pendingQuit == request { workspace.pendingQuit = nil } }
                let alert = NSAlert()
                alert.messageText = localised("An MCP client requests quitting Verbemo", "Клиент MCP просит завершить Verbemo")
                alert.addButton(withTitle: localised("Cancel", "Отмена"))
                alert.addButton(withTitle: localised("Quit Verbemo", "Завершить Verbemo"))
                guard alert.runModal() == .alertSecondButtonReturn else {
                    return .object(["request_id": .string(request.uuidString), "state": .string("declined")])
                }
                try runtime.check()
                guard workspace.pendingQuit == request, idle(), workspace.grants.contains("navigation") else { throw changed }
                Task { @MainActor [weak self] in
                    guard let self, workspace.grants.contains("navigation"), idle() else { return }
                    self.shutdown()
                }
            case "login_items": LoginItem.openSettings()
            case "config_folder": NSWorkspace.shared.open(Home.current.configDirectory)
            case "setup": showSetup()
            case "finish_setup":
                guard workspace.grants.contains("settings"), workspace.grants.contains("recording") else {
                    throw MCPFailure(.permissionDenied)
                }
                guard window.presentingSetup else { throw changed }
                let confirm = NSAlert()
                confirm.messageText = localised("Finish setup and start configured automation?", "Завершить настройку и запустить настроенную автоматизацию?")
                confirm.addButton(withTitle: localised("Cancel", "Отмена"))
                confirm.addButton(withTitle: localised("Finish", "Завершить"))
                guard confirm.runModal() == .alertSecondButtonReturn else {
                    return .object(["request_id": .string(request.uuidString), "state": .string("declined")])
                }
                try runtime.check()
                guard window.presentingSetup, workspace.grants.isSuperset(of: ["settings", "recording", "navigation"]) else { throw changed }
                window.navigate(.allMeetings)
                return .object(["request_id": .string(request.uuidString), "state": .string("completed")])
            case "audio_test", "microphone", "calendar_permission":
                guard let operation = try args.string("operation") else { throw invalid }
                window.navigate(operation == "calendar_permission" ? .calendar : .recording)
                window.bringToFront()
                let alert = NSAlert()
                alert.messageText = localised("Allow the requested device or calendar check?", "Разрешить запрошенную проверку устройства или календаря?")
                alert.informativeText = operation
                alert.addButton(withTitle: localised("Cancel", "Отмена"))
                alert.addButton(withTitle: localised("Continue", "Продолжить"))
                guard alert.runModal() == .alertSecondButtonReturn else {
                    return .object(["request_id": .string(request.uuidString), "state": .string("declined")])
                }
                try runtime.check()
                guard workspace.grants.contains("navigation") else { throw changed }
                await window.settings.setup.requestAccessCheck(operation)
            case "cleanup_report":
                guard workspace.grants.contains("deletion"), FileManager.default.fileExists(atPath: cleanup.reportURL.path) else { throw changed }
                NSWorkspace.shared.open(cleanup.reportURL)
            case "mcp": window.navigate(.mcp); window.bringToFront()
            case "storage": window.navigate(.storage); window.bringToFront()
            case "recording_folder": openFolder()
            default: throw invalid
            }
            return .object(["request_id": .string(request.uuidString), "state": .string("requested")])
        }
        if name == "request_meeting_action" {
            guard let operation = try args.choice("operation", ["folder", "open_transcript", "copy_transcript", "copy_summary"]),
                  let id = try args.string("meeting_id") else { throw invalid }
            let format = try args.choice("format", ["text", "markdown"]) ?? "text"
            let confirm = NSAlert()
            confirm.messageText = localised("Allow an MCP action on the selected meeting?", "Разрешить действие MCP с выбранной встречей?")
            confirm.informativeText = operation
            confirm.addButton(withTitle: localised("Cancel", "Отмена"))
            confirm.addButton(withTitle: localised("Allow", "Разрешить"))
            guard confirm.runModal() == .alertSecondButtonReturn else { return .object(["state": .string("declined")]) }
            try runtime.check()
            guard workspace.grants.contains("navigation") else { throw changed }
            try recordings.mcpMeetingAction(id, operation, plain: format == "text")
            return .object(["state": .string("completed")])
        }
        if name == "list_library_view" {
            let result = try await recordings.mcpView(args)
            try runtime.check()
            guard workspace.grants.contains("navigation"), MCPContract.normalizedRoot(root) == runtime.root else { throw changed }
            return result
        }
        if name == "get_playback" {
            guard let id = try args.string("meeting_id") else { throw invalid }
            return try recordings.mcpPlayer(id)
        }
        if name == "control_playback" {
            guard let id = try args.string("meeting_id") else { throw invalid }
            try recordings.controlMCPPlayback(id, args)
            return ok
        }
        if name == "open_app_view" {
            let view = try args.string("view")
            if view == "live" {
                guard try args.string("meeting_id") == nil, window.recordingBarIsVisible else { throw changed }
                window.showActiveRecording()
                window.bringToFront()
                return ok
            }
            guard let page = ApplicationNavigationState.Destination(rawValue: view ?? "") else { throw invalid }
            if let id = try args.string("meeting_id") {
                guard page == .allMeetings else { throw invalid }
                let relative = try await Task.detached { try MCPLibrary.meeting(id, runtime: runtime, includeArchives: false).relative }.value
                try runtime.check()
                guard workspace.grants.contains("navigation") else { throw MCPFailure(.permissionDenied) }
                window.navigate(page)
                guard await recordings.reveal(root.appendingPathComponent(relative, isDirectory: true)) else { throw changed }
            } else { window.navigate(page) }
            window.bringToFront()
            return ok
        }
        let title = try args.string("title")?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let title, title.isEmpty || title.count > 512 || title.contains(where: { $0.isNewline }) { throw invalid }
        if name == "start_recording" || name == "start_calendar_recording" {
            let context: MeetingContext
            if name == "start_calendar_recording" {
                guard workspace.grants.contains("calendar") else { throw MCPFailure(.permissionDenied) }
                guard let choice = workspace.calendarChoices[try args.string("selection_id") ?? ""] else { throw changed }
                let event = try await calendar.resolve(choice)
                try runtime.check()
                guard workspace.grants.contains("calendar"), workspace.grants.contains("recording") else { throw changed }
                context = recordingContext(meeting: event)
            } else { context = currentContext() }
            guard session == nil, SetupPermissions.microphone() == .granted else { throw changed }
            autoRecord.noteManualStart()
            guard startSession(trigger: .manual, context: context, title: title), let session else {
                throw MCPFailure(.artifactNotReady)
            }
            return .object(["meeting_id": .string(MCPContract.meetingID(root: root, relative: session.dir.lastPathComponent))])
        }
        if name == "preview_batch_deletion" || (name == "delete_meetings" && workspace.batch != nil) {
            let approved = name == "delete_meetings" ? workspace.batch : nil
            let config = try MCPConfiguration.read(home: .current).raw
            if let approved {
                guard approved.id == (try args.string("preview_id")), approved.expires > .now,
                      approved.config == config else { throw changed }
                workspace.batch = nil
            }
            guard let ids = try approved?.items.map(\.id) ?? args.strings("meeting_ids"),
                  (1...100).contains(ids.count), Set(ids).count == ids.count else { throw invalid }
            let candidates = try await Task.detached {
                try ids.map { id in
                    let item = try MCPLibrary.meeting(id, runtime: runtime, retainedVersion: "", calendarDetails: true)
                    guard item.recordingState == nil, runtime.processing[item.relative] == nil,
                          !runtime.pendingDeletion(item.relative) else { throw changed }
                    return MCPWorkspace.Candidate(id: id, relative: item.relative, revision: item.revision)
                }
            }.value
            try runtime.check()
            guard !isStopping, pendingRoot == nil, workspace.grants.contains("deletion"),
                  MCPContract.normalizedRoot(root) == runtime.root, config == (try MCPConfiguration.read(home: .current)).raw else { throw changed }
            let dirs = candidates.map { root.appendingPathComponent($0.relative, isDirectory: true) }
            for dir in dirs {
                guard !recordings.isBusy(dir), session?.dir != dir, !recordings.mcpPendingDeletion.contains(dir.lastPathComponent),
                      (try dir.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink == false else { throw changed }
            }
            guard let approved else {
                let plan = MCPWorkspace.Batch(items: candidates, config: config)
                workspace.preview = nil
                workspace.batch = plan
                return .object(["preview_id": .string(plan.id), "meeting_ids": .array(ids.map(MCPJSON.string)),
                    "undo_ms": .int(6500), "expires_seconds": .int(300), "may_send_data": .bool(true)])
            }
            guard approved.items == candidates, approved.expires > .now else { throw changed }
            let group = UUID().uuidString
            let until = ContinuousClock.now.advanced(by: .milliseconds(6500))
            var scheduled: [(String, UUID)] = []
            let results = zip(ids, dirs).map { id, dir -> MCPJSON in
                guard let token = try? recordings.scheduleMCPDeletion(dir) else {
                    return .object(["meeting_id": .string(id), "state": .string("rejected")])
                }
                scheduled.append((id, token))
                return .object(["meeting_id": .string(id), "state": .string("scheduled"), "deletion_id": .string(token.uuidString)])
            }
            workspace.undo = workspace.undo.filter { $0.value.until > .now }
            workspace.undo[group] = (until, scheduled)
            return .object(["deletion_id": .string(group), "items": .array(results), "undo_ms": .int(6500)])
        }
        if name == "undo_deletion" {
            if let id = try args.string("deletion_id"), let group = workspace.undo.removeValue(forKey: id) {
                guard group.until > .now else { throw changed }
                let results = group.items.map { meeting, token in
                    MCPJSON.object(["meeting_id": .string(meeting),
                        "state": .string(recordings.undoMCPDeletion(token) ? "undone" : "unavailable")])
                }
                return .object(["items": .array(results)])
            }
            guard let token = UUID(uuidString: try args.string("deletion_id") ?? ""),
                  recordings.undoMCPDeletion(token) else { throw changed }
            return ok
        }
        let pending: MCPWorkspace.Preview?
        if name == "delete_meetings" || name == "start_processing" {
            guard let ticket = mcp.workspace.preview, ticket.id.uuidString == (try args.string("preview_id")),
                  ticket.expires > .now, ticket.config == (try MCPConfiguration.read(home: .current)).raw,
                  ticket.operation == (try args.string("operation") ?? "delete") else { throw changed }
            mcp.workspace.preview = nil
            pending = ticket
        } else { pending = nil }
        guard let id = try pending?.meeting ?? args.string("meeting_id") else { throw invalid }
        if name == "change_recording" {
            guard let session, id == MCPContract.meetingID(root: root, relative: session.dir.lastPathComponent) else { throw changed }
            switch try args.string("operation") {
            case "pause" where !session.isPaused: togglePause()
            case "resume" where session.isPaused: togglePause()
            case "stop": perform(.stop)
            case "rename":
                guard let title else { throw invalid }
                try session.rename(to: title)
                window.recordingTitle = title
                updateActiveRecording()
            default: throw invalid
            }
            return ok
        }
        guard let revision = try pending?.revision ?? args.string("revision") else { throw invalid }
        let version = try args.string("version_id")
        let relative = try await Task.detached {
            let item = try MCPLibrary.meeting(id, runtime: runtime, retainedVersion: "", calendarDetails: true)
            guard version == nil || item.current.id == version else { throw changed }
            guard item.revision == revision, item.recordingState == nil, runtime.processing[item.relative] == nil else { throw changed }
            return item.relative
        }.value
        try runtime.check()
        guard let scope = MCPWorkspace.scopes[name], mcp.workspace.grants.contains(scope),
              !isStopping, pendingRoot == nil, MCPContract.normalizedRoot(root) == runtime.root,
              session?.dir.lastPathComponent != relative, !recordings.mcpPendingDeletion.contains(relative) else { throw changed }
        let dir = root.appendingPathComponent(relative, isDirectory: true)
        guard !recordings.isBusy(dir), (try dir.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink == false else { throw changed }
        switch name {
        case "preview_deletion", "preview_processing":
            let operation = try args.choice("operation", ["finish", "retranscribe", "summary", "fragment", "retry_diarization", "skip_diarization"]) ?? "delete"
            let engine = try args.string("engine")
            if let engine {
                guard operation == "retranscribe",
                      MeetingLibraryController.retranscriptionEngines.contains(where: { $0.id == engine }) else { throw invalid }
            }
            var range: RecordingRange?
            var plan: String?
            if operation == "fragment" {
                guard let start = try args.integer("start_ms"), let end = try args.integer("end_ms") else { throw invalid }
                let selected = RecordingRange(startMs: start, endMs: end)
                try selected.validate()
                range = selected
                plan = try RecordingFragments.plan(in: dir, range: selected).rawValue
            } else if args.values["start_ms"] != nil || args.values["end_ms"] != nil { throw invalid }
            let preview = MCPWorkspace.Preview(meeting: id, revision: revision, operation: operation,
                config: try MCPConfiguration.read(home: .current).raw, range: range, engine: engine)
            mcp.workspace.batch = nil
            mcp.workspace.preview = preview
            return .object(["preview_id": .string(preview.id.uuidString), "meeting_id": .string(id),
                "operation": .string(operation), "expires_seconds": .int(300),
                "fragment_plan": .optional(plan), "engine": .string(engine ?? EngineResolver.configuredEngine(for: dir)),
                "summary_backend": .string(Config.string(.summaryBackend, in: Config.raw())),
                "may_send_data": .bool(true), "undo_ms": operation == "delete" ? .int(6500) : .null])
        case "delete_meetings":
            return .object(["deletion_id": .string(try recordings.scheduleMCPDeletion(dir).uuidString), "undo_ms": .int(6500)])
        case "set_meeting_event":
            let event: CalendarWatcher.Meeting?
            if try args.string("operation") == "unlink" {
                guard args.values["selection_id"] == nil else { throw invalid }
                event = nil
            } else {
                guard try args.string("operation") == "link",
                      let selected = workspace.calendarChoices[try args.string("selection_id") ?? ""] else { throw invalid }
                event = try await calendar.resolve(selected)
            }
            try runtime.check()
            guard workspace.grants.contains("calendar"), !recordings.isBusy(dir) else { throw changed }
            try MeetingCalendarMetadata.associate(event, in: dir)
            EventAction.notify("meeting.updated", in: dir)
        case "assign_speaker":
            guard let speaker = try args.string("speaker_id") else { throw invalid }
            let display = try args.string("name")
            let person = try args.string("participant_id")
            guard display == nil || person == nil else { throw invalid }
            let participant = MeetingCalendarMetadata.read(from: dir)?.participants.first { $0.id == person }
            guard person == nil || participant != nil else { throw invalid }
            try PostProcessor.setSpeakerParticipant(speaker, participant: participant, name: display, in: dir)
            EventAction.notify("meeting.updated", in: dir)
        case "rename_meeting":
            guard let title else { throw invalid }
            try SessionState.amend(dir, with: ["title": title])
            EventAction.notify("meeting.updated", in: dir)
        case "set_summary_instruction":
            guard let value = try args.string("instruction") else { throw invalid }
            try MeetingSummaryInstruction.save(value, in: dir)
        case "start_processing":
            switch try args.string("operation") {
            case "retry_diarization":
                guard let retry = recordings.onRetryDiarization else { throw changed }
                try await retry(dir)
            case "skip_diarization":
                guard let skip = recordings.onSkipDiarization else { throw changed }
                try await skip(dir)
            case "fragment":
                guard let range = pending?.range else { throw invalid }
                let plan = try RecordingFragments.plan(in: dir, range: range)
                let choice = TranscriptVersions.Request.capture(engine: EngineResolver.configuredEngine(for: dir))
                let request = RecordingFragments.request(engine: choice.engine, diarization: choice.diarization,
                    range: range, summaryInstruction: nil, plan: plan)
                guard MeetingLibraryController.markForRetranscription(dir, engine: choice.engine, request: request) == nil else { throw changed }
                catchUp()
            case "finish":
                let result = await PostProcessor.finishManually(dir)
                guard result.succeeded else { throw MCPFailure(.artifactNotReady) }
            case "retranscribe":
                guard MeetingLibraryController.markForRetranscription(dir, engine: pending?.engine) == nil else { throw changed }
                catchUp()
            case "summary": try await PostProcessor.regenerateSummary(dir)
            default: throw invalid
            }
        default: throw invalid
        }
        recordings.sessionsChanged()
        return ok
    }
}

extension AppController {
    private func macOperation(_ name: String, _ args: MCPArguments, _ runtime: MCPLibrary.Runtime) async throws -> MCPJSON? {
        let invalid = MCPFailure(.invalidParams)
        let changed = MCPFailure(.contentChanged)
        let workspace = mcp.workspace
        switch name {
        case "get_ktalk_status":
            let enabled = Config.ktalkIntegration().enabled
            return .object(["enabled": .bool(enabled), "busy": .bool(ktalkLaunchTask != nil),
                "connection": .string(enabled ? String(describing: callIntegrations.connection) : "disabled")])
        case "request_ktalk_setup":
            window.navigate(.ktalk)
            window.bringToFront()
            try window.settings.requestKTalkSetup()
            return .object(["state": .string("requested")])
        case "list_calendars":
            guard calendar.authorized, let available = calendar.availableCalendars() else { throw MCPFailure(.permissionDenied) }
            let selected = Set(calendar.selectedCalendars().map(\.calendarIdentifier))
            return .object(["items": .array(available.map { item in
                .object(["calendar_id": .string(item.calendarIdentifier), "name": .string(item.title),
                         "selected": .bool(selected.contains(item.calendarIdentifier))])
            })])
        case "suggest_user_emails":
            guard calendar.authorized else { throw MCPFailure(.permissionDenied) }
            return .object(["items": .array(calendar.ownEmailAddresses().map(MCPJSON.string))])
        case "search_calendar_events":
            guard calendar.authorized else { throw MCPFailure(.permissionDenied) }
            guard let date = MCPContract.date(try args.string("date") ?? "") else { throw invalid }
            let events = try await calendar.search(.init(date: date, text: args.string("query") ?? ""))
            try runtime.check()
            guard workspace.grants.contains("calendar") else { throw MCPFailure(.permissionDenied) }
            workspace.calendarChoices.removeAll()
            let formatter = ISO8601DateFormatter()
            let items: [MCPJSON] = events.map { event in
                let token = UUID().uuidString
                workspace.calendarChoices[token] = event
                return .object(["selection_id": .string(token), "title": .string(event.title),
                                "start": .string(formatter.string(from: event.start)), "end": .string(formatter.string(from: event.end))])
            }
            return .object(["items": .array(items)])
        case "list_processing_operations":
            let items: [MCPJSON] = operations.snapshot().compactMap { task in
                guard let dir = task.session, dir.deletingLastPathComponent().standardizedFileURL == runtime.root else { return nil }
                return .object(["operation_id": .string(task.id.uuidString), "stage": .string(String(describing: task.kind)),
                    "state": .string(String(describing: task.state)), "meeting_id": .string(MCPContract.meetingID(root: root, relative: dir.lastPathComponent))])
            }
            return .object(["items": .array(items)])
        case "cancel_job":
            guard let id = UUID(uuidString: try args.string("operation_id") ?? ""),
                  let task = operations.snapshot().first(where: { $0.id == id }),
                  task.session?.deletingLastPathComponent().standardizedFileURL == runtime.root else { throw changed }
            operations.cancel(id)
            return .object(["state": .string("requested")])
        case "preview_merge":
            guard let ids = try args.strings("meeting_ids"), (2...100).contains(ids.count), Set(ids).count == ids.count else { throw invalid }
            workspace.merge = nil
            let plan = try await Task.detached {
                let dirs = try ids.map { id in
                    let meeting = try MCPLibrary.meeting(id, runtime: runtime, includeArchives: false)
                    guard meeting.recordingState == nil, runtime.processing[meeting.relative] == nil else { throw changed }
                    return runtime.root.appendingPathComponent(meeting.relative, isDirectory: true)
                }
                return try RecordingMerge.inspect(dirs)
            }.value
            try runtime.check()
            guard workspace.grants.contains("meetings") else { throw MCPFailure(.permissionDenied) }
            let id = UUID().uuidString
            workspace.merge = (id, ContinuousClock.now.advanced(by: .seconds(300)), plan)
            return .object(["preview_id": .string(id), "duration_ms": .int(plan.durationMs),
                "items": .array(plan.parts.map { .string(MCPContract.meetingID(root: root, relative: $0.dir.lastPathComponent)) })])
        case "merge_recordings":
            guard let ticket = workspace.merge, ticket.id == (try args.string("preview_id")), ticket.expires > .now else { throw changed }
            workspace.merge = nil
            let dirs = ticket.plan.parts.map(\.dir)
            guard !dirs.contains(where: { recordings.isBusy($0) || runtime.pendingDeletion($0.lastPathComponent) }) else { throw changed }
            let worker = Task.detached { [operations] in
                try runtime.check()
                return try RecordingMerge.create(dirs, in: runtime.root, operations: operations, expected: ticket.plan)
            }
            let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            recordings.sessionsChanged()
            return .object(["meeting_id": .string(MCPContract.meetingID(root: root, relative: result.lastPathComponent))])
        case "preview_cleanup":
            workspace.cleanup = nil
            let plan = try cleanup.selection()
            let id = UUID().uuidString
            workspace.cleanup = (id, ContinuousClock.now.advanced(by: .seconds(300)), plan)
            let meetings = plan.meetings.keys.sorted().map { MCPJSON.string(MCPContract.meetingID(root: root, relative: $0)) }
            return .object(["preview_id": .string(id), "mode": .string(plan.policy.mode.rawValue),
                            "days": .int(plan.policy.days), "meeting_ids": .array(meetings)])
        case "apply_cleanup":
            guard let ticket = workspace.cleanup, ticket.id == (try args.string("preview_id")),
                  ticket.expires > .now, try cleanup.selection() == ticket.plan else { throw changed }
            workspace.cleanup = nil
            guard cleanup.request(approved: ticket.plan) != nil else { throw changed }
            return .object(["state": .string("requested")])
        case "get_cleanup_report":
            return .object(["running": .bool(cleanup.isRunning),
                "moved": cleanup.lastCounts.map { .int($0.moved) } ?? .null,
                "failed": cleanup.lastCounts.map { .int($0.failed) } ?? .null,
                "skipped": cleanup.lastCounts.map { .int($0.skipped) } ?? .null,
                "available": .bool(FileManager.default.fileExists(atPath: cleanup.reportURL.path))])
        default: return nil
        }
    }
}
