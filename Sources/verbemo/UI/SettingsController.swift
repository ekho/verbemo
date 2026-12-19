import AppKit
import KTalkIntegration

/// Settings pages hosted by the application's Journal window.
@MainActor
final class SettingsController: NSObject, NSTextFieldDelegate {
    var isRecording: (() -> Bool)? {
        didSet { setup.isRecording = isRecording }
    }
    var isProcessing: (() -> Bool)?
    var cleanup: RecordingCleanupController? { didSet { refreshCleanup() } }
    private let cleanupStatus = NSTextField(wrappingLabelWithString: "")
    private let cleanupRun = NSButton(title: localised("Check now / retry", "Проверить сейчас / повторить"), target: nil, action: nil)
    private let cleanupReport = NSButton(title: localised("Last cleanup report…", "Отчёт последней очистки…"), target: nil, action: nil)
    var mcp: MCPController? {
        didSet { mcpSettings.controller = mcp }
    }
    private let ktalkStatus = NSTextField(wrappingLabelWithString: localised("Waiting for call information", "Ожидание сведений о звонке"))
    private let ktalkAction = NSButton()
    private var connection: KTalkConnection?
    var onKTalkEnabledWithLaunchConsent: (() -> Void)?
    var onKTalkLaunch: ((_ restart: Bool) -> Void)?
    func updateKTalkStatus(_ text: String, connection: KTalkConnection? = nil, busy: Bool = false, blocked: Bool = false) {
        self.connection = connection
        ktalkStatus.stringValue = text
        ktalkStatus.setAccessibilityLabel(text)
        ktalkAction.isHidden = connection != .portClosed && connection != .notRunning
        ktalkAction.isEnabled = !busy && !blocked
        ktalkAction.title = connection == .portClosed
            ? localised("Restart KTalk with direct audio…", "Перезапустить Толк с прямым звуком…")
            : localised("Open KTalk with direct audio…", "Открыть Толк с прямым звуком…")
    }

    private func confirmKTalk(_ title: String, detail: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: localised("Continue", "Продолжить"))
        alert.addButton(withTitle: localised("Cancel", "Отмена"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    private var diagnosticNotice: String {
        localised("While KTalk runs, other processes on this Mac can access its session through local port 9333.",
                  "Пока Толк работает, другие процессы на этом Mac смогут обращаться к его сессии через локальный порт 9333.")
    }

    func requestKTalkSetup() throws {
        guard ktalkAction.isEnabled, !ktalkAction.isHidden else { throw MCPFailure(.artifactNotReady) }
        launchKTalk()
    }

    @objc private func launchKTalk() {
        let restart = connection == .portClosed
        var detail = diagnosticNotice
        if restart {
            detail += "\n" + localised("A call might be active even if Verbemo cannot detect it. Continue only after leaving the meeting.",
                                       "Толк может быть на встрече, даже если Verbemo её не распознал. Продолжайте только после выхода из встречи.")
        }
        guard confirmKTalk(ktalkAction.title, detail: detail) else { return }
        onKTalkLaunch?(restart)
    }
    var requestAccessibility: () -> Void = { SetupPermissions.requestAccessibility() }
    private let accessibilityAccess = AccessRow(
        title: localised("Accessibility", "Универсальный доступ"),
        detail: localised("Recognizes KTalk's join screen when direct call information is unavailable.",
                          "Позволяет распознавать экран подключения KTalk, когда прямые данные о звонке недоступны."),
        action: localised("Allow…", "Разрешить…"))

    func updateAccessibility(_ state: SetupPermissions.State) {
        accessibilityAccess.update(state,
            note: state == .granted ? nil : localised("not granted", "не разрешено"),
            action: state == .granted ? nil : localised("Allow…", "Разрешить…"))
    }
    private let mcpSettings = MCPSettingsView()
    private var mcpNotice = ""
    private let panel: NSWindow
    private let calendar: CalendarWatcher
    private let calendarSelection: CalendarSettingsView
    let setup: SetupForm
    private var deletionTask: Task<Void, Never>?
    private var emailLookupTask: Task<Void, Never>?
    private var pages: [ApplicationNavigationState.Destination: NSView] = [:]
    private let serviceNotice = NSTextField(labelWithString: "")
    var serviceViews: [NSView] { [serviceNotice] }
    private(set) var hasConfigProblemNotice = false
    private var operationNotice = ""
    private var providerRows: [(SettingsSchema.Entry, NSView)] = []
    private var configWatch: ConfigWatch.Token?
    private var rows: [Row] = []
    private let modelStorage = ModelStorage()
    private let modelsBox = NSStackView()
    private let modelsTotal = NSTextField(labelWithString: "")
    private var shownModels: [ModelStorage.Model] = []
    private var restartNotice = ""
    private var summaryConnection = [Config.summary().ollamaBaseURL, Config.summary().ollamaModel]

    private struct Row {
        let entry: SettingsSchema.Entry
        let control: NSControl
        let help: NSTextField
    }

    init(hostWindow: NSWindow, calendar: CalendarWatcher = CalendarWatcher()) {
        panel = hostWindow
        self.calendar = calendar
        setup = SetupForm(mode: .settings, calendar: calendar)
        calendarSelection = CalendarSettingsView(calendar: calendar)
        super.init()
        accessibilityAccess.identifier = .init("access.accessibility")
        accessibilityAccess.onAct = { [weak self] in self?.requestAccessibility() }
        serviceNotice.textColor = .systemOrange
        serviceNotice.font = .systemFont(ofSize: 11)
        serviceNotice.lineBreakMode = .byTruncatingTail
        serviceNotice.isHidden = true
        serviceNotice.identifier = .init("settings.notice")
        serviceNotice.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        mcpSettings.onError = { [weak self] message in
            guard let self, mcpNotice != message else { return }
            mcpNotice = message
            refresh()
        }
        buildPages()
        configWatch = ConfigWatch.observe { [weak self] in self?.refresh() }
        setup.onStateChange = { [weak self] in
            self?.refreshModels()
            self?.calendarSelection.refresh()
            self?.updateAccessibility(SetupPermissions.accessibility())
        }
        refresh()
    }

    var representedSettingsPaths: [String] {
        rows.map { $0.entry.path.joined(separator: ".") }
            + ["mcp.enabled", "mcp.allow_event_changes", "mcp.port"]
            + [Config.Key.calendarIDs.rawValue]
            + Array(SetupForm.settingsCoveredPaths.intersection(Set(SettingsSchema.sections.flatMap(\.entries).map { $0.path.joined(separator: ".") })))
    }
    var renderedControls: [NSControl] { rows.map(\.control) + mcpSettings.schemaControls }

    var modelLines: [String] {
        var found = [modelsTotal.stringValue]
        var pending = modelsBox.subviews
        while let next = pending.popLast() {
            pending.append(contentsOf: next.subviews)
            switch next {
            case let field as NSTextField: found.append(field.stringValue)
            case let button as NSButton: found.append(button.title)
            default: break
            }
        }
        return found
    }

    func stopForTermination() -> [Task<Void, Never>] {
        configWatch = nil
        deletionTask?.cancel()
        emailLookupTask?.cancel()
        return setup.stopForTermination() + [deletionTask, emailLookupTask].compactMap { $0 }
    }

    func reload() {
        let summary = Config.summary()
        summaryConnection = [summary.ollamaBaseURL, summary.ollamaModel]
        setup.reload()
        calendarSelection.refresh()
    }

    func content(for destination: ApplicationNavigationState.Destination) -> NSView {
        guard let page = pages[destination] else { preconditionFailure("Not a settings destination") }
        // Config/download observers keep pages current without a full refresh on every tab.
        if destination == .storage { refreshModels() }
        if destination == .eventActions {
            for row in rows { (row.control as? EventActionsControl)?.refresh() }
        }
        if destination == .calendar { calendarSelection.refresh() }
        if destination == .summary && panel.isVisible {
            let summary = Config.summary()
            if [summary.ollamaBaseURL, summary.ollamaModel] != summaryConnection { reload() }
        }
        return page
    }

    private func buildPages() {
        for destination in ApplicationNavigationState.Destination.allCases where !destination.isMeetings && destination != .about {
            let form = setup.settingsPages[destination] ?? FlippedStackView()
            if setup.settingsPages[destination] == nil {
                form.orientation = .vertical
                form.alignment = .leading
                form.spacing = SetupLayout.sectionGap
                form.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 24, right: 24)
            }
            form.spacing = 16
            let heading = NSTextField(labelWithString: destination.title)
            heading.identifier = .init("settings.heading")
            heading.font = StudioStyle.titleFont()
            heading.textColor = JournalStyle.ink
            form.insertArrangedSubview(heading, at: 0)
            heading.widthAnchor.constraint(equalTo: form.widthAnchor, constant: -48).isActive = true
            let scope = NSTextField(wrappingLabelWithString: destination == .storage ? localised(
                "Storage settings apply to this profile. Automatic cleanup affects existing recordings only after you choose an age and enable a mode.",
                "Настройки хранения действуют в этом профиле. Автоматическая очистка затрагивает существующие записи только после выбора срока и включения режима.") : localised(
                "Settings apply to this profile. Recording and processing options apply to future operations. Existing transcripts and summaries stay unchanged.",
                "Настройки действуют в этом профиле. Параметры записи и обработки применяются к будущим операциям. Готовые расшифровки и сводки не меняются."))
            scope.identifier = .init("settings.scope")
            scope.font = SetupLayout.detailFont
            scope.textColor = StudioStyle.muted
            scope.maximumNumberOfLines = 0
            form.insertArrangedSubview(scope, at: 1)
            scope.widthAnchor.constraint(equalTo: form.widthAnchor, constant: -48).isActive = true
            let entries = SettingsSchema.sections.flatMap(\.entries).filter {
                SettingsPage.destination(for: $0.path) == destination
                    && $0.path.first != "mcp"
                    && $0.path != Config.Key.calendarIDs.path
                    && !SetupForm.settingsCoveredPaths.contains($0.path.joined(separator: "."))
            }
            let common: Set<String> = ["event_actions", "event_action_timeout_seconds", "interface_theme", "interface_language", "window", "calendar", "system_audio", "transcription.language", "transcription.model", "summary.language", "summary.template", "user_name", "user_email", "speaker_names.enabled"]
            let rare = NSStackView()
            rare.orientation = .vertical
            rare.alignment = .leading
            rare.spacing = 16
            for entry in entries {
                let content = makeRow(for: entry)
                let row = (destination == .general || destination == .ktalk) ? SetupLayout.box([SetupLayout.row(title: content)]) : content
                if destination == .general || destination == .ktalk { content.widthAnchor.constraint(equalTo: row.widthAnchor, constant: -38).isActive = true }
                providerRows.append((entry, row))
                let container = destination == .ktalk || entry.path.first == "cleanup" || common.contains(entry.path.joined(separator: ".")) ? form : rare
                container.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: container.widthAnchor, constant: container === form ? -48 : 0).isActive = true
                if entry.path == Config.Key.calendar.path {
                    let box = SetupLayout.box([SetupLayout.row(title: calendarSelection)])
                    calendarSelection.widthAnchor.constraint(equalTo: box.widthAnchor, constant: -38).isActive = true
                    let section = SetupLayout.section(localised("Calendars for events", "Календари для событий"), content: box)
                    form.addArrangedSubview(section)
                    section.widthAnchor.constraint(equalTo: form.widthAnchor, constant: -48).isActive = true
                }
            }
            if !rare.arrangedSubviews.isEmpty {
                let disclosure = NSButton(title: localised("More options", "Дополнительные параметры"), target: self, action: #selector(toggleOptions(_:)))
                disclosure.setButtonType(.onOff)
                disclosure.isBordered = false
                disclosure.font = SetupLayout.titleFont
                disclosure.alignment = .left
                disclosure.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
                disclosure.imagePosition = .imageLeading
                disclosure.contentTintColor = JournalStyle.ink
                disclosure.identifier = .init("options.\(destination.rawValue)")
                disclosure.state = .off
                disclosure.setAccessibilityRole(.disclosureTriangle)
                disclosure.setAccessibilityLabel(localised("Show more options", "Показать дополнительные параметры"))
                disclosure.tag = optionGroups.count
                optionGroups.append(rare)
                rare.isHidden = true
                let content = SetupLayout.group([disclosure, rare], spacing: 16)
                let box = SetupLayout.box([SetupLayout.row(title: content)])
                form.addArrangedSubview(box)
                box.widthAnchor.constraint(equalTo: form.widthAnchor, constant: -48).isActive = true
                // Include the row's gap before its trailing spacer.
                content.widthAnchor.constraint(equalTo: box.widthAnchor, constant: -38).isActive = true
            }
            if destination == .ktalk {
                let permission = SetupLayout.box([accessibilityAccess])
                form.addArrangedSubview(permission)
                permission.widthAnchor.constraint(equalTo: form.widthAnchor, constant: -48).isActive = true
                ktalkStatus.identifier = .init("ktalk.status")
                ktalkStatus.font = SetupLayout.titleFont
                ktalkStatus.maximumNumberOfLines = 0
                let fallback = NSTextField(wrappingLabelWithString: localised(
                    "If direct audio is unavailable or disconnects, this recording switches to microphone and system audio until it ends. Your device microphone is recorded independently of mute in KTalk. Verbemo's pause silences all sources. Allow device access in Recording settings to make fallback available.",
                    "Если прямой звук недоступен или связь пропала, до конца записи используются микрофон и системный звук. Микрофон устройства записывается независимо от mute в KTalk. Пауза Verbemo отключает все источники. Для резерва разрешите доступ к устройствам в разделе «Запись»."))
                fallback.font = SetupLayout.detailFont
                fallback.textColor = StudioStyle.muted
                fallback.maximumNumberOfLines = 0
                ktalkAction.target = self
                ktalkAction.action = #selector(launchKTalk)
                ktalkAction.identifier = .init("ktalk.launch")
                ktalkAction.isHidden = true
                let help = SetupLayout.box([SetupLayout.row(title: ktalkStatus), ktalkAction, SetupLayout.row(title: fallback)])
                for view in [ktalkStatus, fallback] { view.widthAnchor.constraint(equalTo: help.widthAnchor, constant: -38).isActive = true }
                form.addArrangedSubview(help)
                help.widthAnchor.constraint(equalTo: form.widthAnchor, constant: -48).isActive = true
            }
            if destination == .mcp {
                let box = SetupLayout.box([mcpSettings])
                form.addArrangedSubview(box)
                box.widthAnchor.constraint(equalTo: form.widthAnchor, constant: -48).isActive = true
            }
            if destination == .storage {
                let help = NSTextField(wrappingLabelWithString: localised(
                    "Trash is never emptied automatically. Space is freed when you empty it. To recover, first turn cleanup off, then use Finder’s Put Back on the recording or audio files. The report lists original and Trash locations. On a partial error, moved files stay in Trash; remaining files and documents stay in place. Retry handles only files still present.",
                    "Корзина не очищается автоматически. Место освободится после её очистки. Для восстановления сначала выключите политику, затем выберите «Вернуть на место» в Корзине Finder для записи или аудиофайлов. Отчёт содержит исходные пути и пути в Корзине. При частичной ошибке перенесённые файлы остаются в Корзине, остальные файлы и документы — на месте. Повтор затрагивает только оставшиеся файлы."))
                help.font = SetupLayout.detailFont
                help.textColor = StudioStyle.muted
                cleanupStatus.font = SetupLayout.detailFont
                cleanupStatus.identifier = .init("cleanup.status")
                cleanupRun.target = self; cleanupRun.action = #selector(runCleanup)
                cleanupRun.identifier = .init("cleanup.run")
                cleanupReport.target = self; cleanupReport.action = #selector(openCleanupReport)
                cleanupReport.identifier = .init("cleanup.report")
                for view in [help, cleanupStatus, cleanupRun, cleanupReport] {
                    form.addArrangedSubview(view)
                    view.widthAnchor.constraint(lessThanOrEqualTo: form.widthAnchor, constant: -48).isActive = true
                }
                for view in [help, cleanupStatus] { view.widthAnchor.constraint(equalTo: form.widthAnchor, constant: -48).isActive = true }
            }
            if destination == .storage && Platform.supportsLocalModels {
                for view in modelsSection() {
                    form.addArrangedSubview(view)
                    view.widthAnchor.constraint(equalTo: form.widthAnchor, constant: -48).isActive = true
                }
            }
            pages[destination] = SetupLayout.scroller(around: form)
        }
    }
    private var optionGroups: [NSView] = []

    func refreshCleanup() {
        cleanupStatus.stringValue = cleanup?.isRunning == true ? localised("Cleaning…", "Очистка…") : cleanup?.status ?? ""
        cleanupStatus.isHidden = cleanupStatus.stringValue.isEmpty
        cleanupRun.isEnabled = cleanup != nil && cleanup?.isRunning == false && (try? RecordingCleanup.policy(in: Config.raw())) != nil
        cleanupReport.isEnabled = cleanup.map { FileManager.default.fileExists(atPath: $0.reportURL.path) } ?? false
    }
    @objc private func runCleanup() { cleanup?.request(); refreshCleanup() }
    @objc private func openCleanupReport() { if let url = cleanup?.reportURL { NSWorkspace.shared.open(url) } }
    @objc private func toggleOptions(_ sender: NSButton) {
        optionGroups[sender.tag].isHidden = sender.state != .on
        sender.image = NSImage(systemSymbolName: sender.state == .on ? "chevron.down" : "chevron.right", accessibilityDescription: nil)
        sender.setAccessibilityLabel(sender.state == .on
            ? localised("Hide more options", "Скрыть дополнительные параметры")
            : localised("Show more options", "Показать дополнительные параметры"))
    }

    /// Storage operations stay beside the downloaded model inventory.
    private func modelsSection() -> [NSView] {
        modelsBox.orientation = .vertical
        modelsBox.alignment = .leading
        modelsBox.spacing = 10

        modelsTotal.font = .systemFont(ofSize: 11)
        modelsTotal.textColor = .secondaryLabelColor
        modelsTotal.lineBreakMode = .byTruncatingMiddle

        return [
            sectionHeader(localised("Model files", "Файлы моделей")),
            modelsTotal,
            modelsBox,
        ]
    }

    /// Rebuild the rows rather than update them. Which models are worth
    /// listing is itself an answer that changes — a parakeet version left
    /// behind by a change on this very tab appears, and goes when it is
    /// deleted — and a list that only ever grew would keep offering to
    /// delete a directory that isn't there any more.
    private func refreshModels() {
        guard Platform.supportsLocalModels else { return }
        for view in modelsBox.arrangedSubviews {
            modelsBox.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        shownModels = modelStorage.all()
        let total = modelStorage.total(shownModels)
        let hasIncompleteModel = shownModels.contains {
            !modelStorage.isReady($0)
                && FileManager.default.fileExists(atPath: $0.directory.path)
        }
        modelsTotal.stringValue = total == 0 && hasIncompleteModel
            ? localised("An incomplete model cache is present.",
                        "Найдена неполная папка модели.")
            : total == 0
            ? localised(
                "No models installed. Download one from the list below.",
                "Модели пока не установлены. Их можно скачать из списка ниже.")
            : localised("\(ModelStorage.describe(bytes: total)) in total · ",
                        "всего \(ModelStorage.describe(bytes: total)) · ")
                + friendlyPath(shownModels[0].directory.deletingLastPathComponent())

        for diarization in [false, true] {
            modelsBox.addArrangedSubview(sectionHeader(diarization
                ? localised("Diarization", "Диаризация")
                : localised("Transcription", "Расшифровка")))
            for (index, model) in shownModels.enumerated() where (model.kind == .diarization) == diarization {
                let row = modelRow(model, tag: index)
                modelsBox.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: modelsBox.widthAnchor).isActive = true
            }
        }
    }

    private func modelRow(_ model: ModelStorage.Model, tag: Int) -> NSView {
        let name = NSTextField(wrappingLabelWithString: model.name)
        name.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        name.setContentHuggingPriority(.defaultLow, for: .horizontal)
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let ready = modelStorage.isReady(model)
        let size = ready ? ModelStorage.describe(bytes: model.bytes)
            : localised("about ", "около ") + ModelStorage.describe(bytes: model.advertisedBytes)
        let controls = setup.modelFilesControl(for: model)
        let action: NSButton
        if ready {
            action = NSButton(title: localised("Delete", "Удалить"), target: self,
                              action: #selector(deleteModelClicked(_:)))
            action.bezelStyle = .rounded
            action.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
            action.imagePosition = .imageLeading
            action.controlSize = .small
            action.tag = tag
            let deletionReason = modelDeletionReason(model)
            action.isEnabled = deletionReason == nil
            action.toolTip = deletionReason
        } else {
            action = controls.button
        }
        action.setContentHuggingPriority(.required, for: .horizontal)
        action.setContentCompressionResistancePriority(.required, for: .horizontal)

        let line = NSStackView(views: [name, action])
        line.orientation = .horizontal
        line.distribution = .fill
        line.alignment = .firstBaseline
        line.spacing = 10

        let help = NSTextField(wrappingLabelWithString: Self.purpose(of: model) + " • " + size)
        help.font = .systemFont(ofSize: 11)
        help.textColor = .secondaryLabelColor
        help.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [line, help, controls.status])
        row.orientation = .vertical
        row.alignment = .leading
        row.spacing = 2
        for view in row.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
        }
        return row
    }

    /// What the model is for, in the words the setup form uses for the switch
    /// that asks for it — so somebody who deletes the wrong one has to have
    /// misread the same sentence twice.
    private static func purpose(of model: ModelStorage.Model) -> String {
        switch model.kind {
        case .parakeet:
            return localised(
                "Transcribes on this Mac, after the meeting.",
                "Расшифровывает на этом маке, после встречи.")
        case .whisper:
            return localised(
                "Local multilingual transcription with whisper.cpp.",
                "Локальная многоязычная расшифровка через whisper.cpp.")
        case .gigaAM:
            return localised(
                "Local Russian transcription with transcribe.cpp.",
                "Локальная русская расшифровка через transcribe.cpp.")
        case .nemotron:
            return localised(
                "Shared files for live and final transcription. Downloaded once.",
                "Общие файлы для живой и итоговой расшифровки. Скачиваются один раз.")
        case .diarization:
            let chosen = model.diarizationModel ?? .community1
            let license = switch chosen {
            case .nemotron3: "OpenMDW 1.1"
            case .lsEendAMI: "MIT"
            case .community1: "CC BY 4.0"
            }
            return localised(chosen.detailEnglish, chosen.detailRussian) + " · " + license
        }
    }

    /// A path as a person would write it, which is also how the setup form
    /// shows the recordings folder.
    private func friendlyPath(_ url: URL) -> String {
        Home.current.abbreviating(url.path)
    }

    /// Ask, then delete, then bring down the switch that wanted it.
    ///
    /// The asking is not ceremony: the download is hundreds of megabytes over
    /// whatever connection the person is on next time, and the alert is the
    /// only place that says the switch is going off with it.
    func modelDeletionReason(_ model: ModelStorage.Model) -> String? {
        if isProcessing?() == true || isRecording?() == true || setup.hasModelDownloads {
            return localised("Wait for recording and processing to finish.", "Дождитесь окончания записи и обработки.")
        }
        let choice = TranscriptionChoice.read(engine: Config.transcriptionEngine(), cloudProvider: Config.transcriptionCloudProvider(), enabled: Config.transcriptionEnabled(), localModels: Platform.supportsLocalModels, localEngine: Config.transcriptionLocalEngine())
        let selected: Bool = switch model.kind {
        case .parakeet: choice.local && choice.localEngine == "parakeet" && model.directory == ParakeetEngine.cacheDirectory(for: ParakeetEngine.configuredVersion())
        case .whisper: choice.local && choice.localEngine == "whisper"
        case .gigaAM: choice.local && choice.localEngine == "gigaam"
        case .nemotron: Config.liveTranscriptionEnabled() || (choice.local && choice.localEngine == "nemotron")
        case .diarization: Config.localDiarizationEnabled() && model.diarizationModel == Config.diarizationModel()
        }
        return selected ? localised("Choose another model or turn this feature off before deleting it.", "Перед удалением выберите другую модель или выключите эту функцию.") : nil
    }

    func requestModelDeletion(_ model: ModelStorage.Model) throws {
        guard panel.attachedSheet == nil, modelStorage.isReady(model), modelDeletionReason(model) == nil,
              deletionTask == nil else { throw MCPFailure(.artifactNotReady) }
        confirmModelDeletion(model)
    }

    @objc private func deleteModelClicked(_ sender: NSButton) {
        guard shownModels.indices.contains(sender.tag), panel.attachedSheet == nil else { return }
        confirmModelDeletion(shownModels[sender.tag])
    }

    private func confirmModelDeletion(_ model: ModelStorage.Model) {
        operationNotice = ""
        if let reason = modelDeletionReason(model) {
            operationNotice = reason
            refresh()
            return
        }
        refresh()
        let previewChoice = TranscriptionChoice.read(
            engine: Config.transcriptionEngine(), cloudProvider: Config.transcriptionCloudProvider(),
            enabled: Config.transcriptionEnabled(), localModels: Platform.supportsLocalModels,
            localEngine: Config.transcriptionLocalEngine())
        let previewUpdates = ModelStorage.updatesAfterDeleting(
            model.kind, choice: previewChoice, liveEnabled: Config.liveTranscriptionEnabled(),
            diarizationEnabled: Config.localDiarizationEnabled(),
            deletedDiarizationModel: model.diarizationModel ?? .community1,
            selectedDiarizationModel: Config.diarizationModel())
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = localised("Delete \(model.name)?", "Удалить \(model.name)?")
        alert.informativeText = Self.consequence(of: model, choice: previewChoice, switchesOff: !previewUpdates.isEmpty)
        alert.addButton(withTitle: localised("Delete", "Удалить"))
        alert.addButton(withTitle: localised("Cancel", "Отмена")).keyEquivalent = "\u{1b}"
        alert.buttons.first?.hasDestructiveAction = true
        deletionTask = Task { @MainActor [self] in
            defer { deletionTask = nil }
            guard panel.attachedSheet == nil,
                  await alert.beginJournalSheetModal(for: panel) == .alertFirstButtonReturn else { return }
            if let reason = modelDeletionReason(model) {
                operationNotice = reason
                refresh()
                return
            }
            do {
                if model.kind == .diarization {
                    try await DiarizationModelStore.shared(for: model.diarizationModel ?? .community1).delete()
                } else if model.kind == .nemotron {
                    try await NemotronModelStore().delete()
                } else {
                    try modelStorage.delete(model)
                }
                // Re-read after confirmation/deletion: configuration can change while a sheet is open.
                let choice = TranscriptionChoice.read(
                    engine: Config.transcriptionEngine(), cloudProvider: Config.transcriptionCloudProvider(),
                    enabled: Config.transcriptionEnabled(), localModels: Platform.supportsLocalModels,
                    localEngine: Config.transcriptionLocalEngine())
                let updates = ModelStorage.updatesAfterDeleting(
                    model.kind, choice: choice, liveEnabled: Config.liveTranscriptionEnabled(),
                    diarizationEnabled: Config.localDiarizationEnabled(),
                    deletedDiarizationModel: model.diarizationModel ?? .community1,
                    selectedDiarizationModel: Config.diarizationModel())
                for update in updates { Config.update(path: update.path, value: update.value) }
            } catch {
                operationNotice = localised("Couldn't delete \(model.name)", "Не удалось удалить \(model.name)")
                    + ": " + error.localizedDescription
                refresh()
            }
            refreshModels()
            setup.refresh()
        }
    }

    /// What the person is about to lose, and what will change because of it.
    private static func consequence(
        of model: ModelStorage.Model,
        choice: TranscriptionChoice,
        switchesOff: Bool
    ) -> String {
        let freed = localised(
            "\(ModelStorage.describe(bytes: model.bytes)) comes back. ",
            "Освободится \(ModelStorage.describe(bytes: model.bytes)). ")
        if model.kind == .diarization {
            return freed + (switchesOff
                ? localised("Diarization turns off. Download the model explicitly to use it later.",
                            "Диаризация отключится. Чтобы включить её снова, скачайте модель отдельно.")
                : localised("Download the model explicitly to use diarization later.",
                            "Чтобы включить диаризацию позже, скачайте модель отдельно."))
        }
        guard switchesOff else {
            return freed + localised(
                "It downloads again if you switch it back on.",
                "Скачается снова, если её опять включить.")
        }
        switch model.kind {
        case .diarization:
            preconditionFailure("handled above")
        case .parakeet, .whisper, .gigaAM:
            if choice.cloud {
                return freed + localised(
                    "Transcribing on this Mac goes off with it, so meetings go to "
                        + "\(TranscriptionChoice.displayName(choice.provider)) instead.",
                    "Расшифровка на этом маке выключится, и встречи пойдут "
                        + "в \(TranscriptionChoice.displayName(choice.provider)).")
            }
            return freed + localised(
                "Nothing else is set up to transcribe, so transcription goes off "
                    + "entirely — otherwise the model comes back at the next meeting.",
                "Расшифровывать больше нечем, поэтому расшифровка выключится совсем — "
                    + "иначе модель вернётся на ближайшей встрече.")
        case .nemotron:
            return freed + localised(
                "Live transcription and final processing with Nemotron will be turned off.",
                "Живая расшифровка и итоговая обработка с Nemotron будут выключены.")
        }
    }

    private func sectionHeader(_ title: String) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        return label
    }

    private func makeRow(for entry: SettingsSchema.Entry) -> NSView {
        let control = makeControl(for: entry)
        // The label beside it is a separate text field, which a screen reader
        // does not connect to the control: every switch on this tab used to
        // be announced as "switch" and nothing else.
        control.setAccessibilityLabel(entry.label)
        control.identifier = NSUserInterfaceItemIdentifier(entry.path.joined(separator: "."))
        control.tag = rows.count

        let label = NSTextField(labelWithString: entry.label)
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 2
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let compact: Bool = switch entry.kind {
        case .toggle, .choice, .number: true
        default: false
        }
        let line = NSStackView(views: compact ? [label, SetupLayout.spacer(), control] : [label, control])
        line.orientation = compact ? .horizontal : .vertical
        line.alignment = compact ? .centerY : .leading
        line.spacing = 10
        if let toggle = control as? NSSwitch {
            label.addGestureRecognizer(NSClickGestureRecognizer(target: toggle, action: #selector(NSSwitch.toggleFromItsLabel)))
        }

        // A toggle is a small thing on the right of a wide label; a text field
        // wants room. Both keep the same column so the window reads as a form.
        let controlWidth: CGFloat
        switch entry.kind {
        case .toggle: controlWidth = 40
        case .number: controlWidth = 110
        // Wide enough for the longest default to be read rather than
        // truncated: the placeholder is the only place some of them appear.
        default: controlWidth = 260
        }
        NSLayoutConstraint.activate([
            label.widthAnchor.constraint(lessThanOrEqualToConstant: 460),
            entry.path == ["user_email"] || entry.path == ["event_actions"]
                ? control.widthAnchor.constraint(equalTo: line.widthAnchor)
                : control.widthAnchor.constraint(equalToConstant: controlWidth),
        ])

        var helpText = entry.help
        if entry.path == ["interface_language"] {
            helpText = localised("System follows macOS. Meeting and summary languages are configured separately.", "Системный язык следует настройке macOS. Язык встреч и сводки настраивается отдельно.")
        } else if entry.path == ["system_audio"] {
            helpText = localised("Choose only call audio, or all audio including music and notifications.", "Можно записывать только звук звонка или весь звук Mac, включая музыку и уведомления.")
        }
        if entry.needsRestart {
            helpText += localised(
                " Takes effect at the next launch.", " Подействует при следующем запуске.")
        }
        let help = NSTextField(labelWithString: helpText)
        help.font = .systemFont(ofSize: 11)
        help.textColor = .secondaryLabelColor
        help.lineBreakMode = .byWordWrapping
        help.maximumNumberOfLines = 0
        help.preferredMaxLayoutWidth = 460
        rows.append(Row(entry: entry, control: control, help: help))

        let row = NSStackView(views: [line, help])
        row.orientation = .vertical
        row.alignment = .leading
        row.spacing = 2
        line.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
        help.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
        help.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return row
    }

    private func makeControl(for entry: SettingsSchema.Entry) -> NSControl {
        if entry.path == ["user_email"] {
            let editor = EmailAddressesEditor()
            editor.onChange = { Config.update(path: entry.path, value: $0.isEmpty ? nil : $0) }
            editor.onLookup = { [weak self, weak editor] in
                guard let self, let editor, self.emailLookupTask == nil else { return }
                editor.setSearching(true)
                self.emailLookupTask = Task { [weak self, weak editor] in
                    defer { self?.emailLookupTask = nil; editor?.setSearching(false) }
                    guard !Task.isCancelled, let watcher = self?.calendar else { return }
                    guard watcher.authorized else {
                        editor?.report(CalendarSelectionError.accessDenied.localizedDescription, error: true)
                        return
                    }
                    let found = watcher.ownEmailAddresses()
                    let current = Config.userEmails()
                    let merged = EmailAddresses.normalize(current + found)
                    guard merged == current || Config.update(path: entry.path, value: merged) else {
                        editor?.report(localised("Could not save the addresses.", "Не удалось сохранить адреса."), error: true)
                        return
                    }
                    SetupState.markCalendarEmailsImported()
                    editor?.show(merged)
                    editor?.report(found.isEmpty
                        ? localised("No addresses found. You can add them manually.", "Адреса не найдены. Их можно добавить вручную.")
                        : localised("Found \(found.count) addresses. The list has been updated.", "Найдено адресов: \(found.count). Список обновлён."))
                }
            }
            return editor
        }
        switch entry.kind {
        case .eventActions: return EventActionsControl()
        case .toggle:
            let toggle = NSSwitch()
            toggle.target = self
            toggle.action = #selector(controlChanged(_:))
            return toggle

        case .choice(let options):
            let popup = NSPopUpButton()
            popup.isBordered = false
            popup.addItems(withTitles: options)
            for item in popup.itemArray {
                let raw = item.title
                item.representedObject = raw
                switch entry.path {
                case ["interface_theme"]:
                    item.title = raw == "system" ? localised("System", "Системная") : raw == "light" ? localised("Light", "Светлая") : localised("Dark", "Тёмная")
                case ["interface_language"]:
                    item.title = raw == "auto" ? localised("System", "Как в системе") : raw == "ru" ? "Русский" : "English"
                case ["system_audio"]:
                    item.title = raw == "app" ? localised("Call application", "Приложение звонка") : localised("All Mac audio", "Весь звук Mac")
                case ["cleanup", "mode"]:
                    item.title = raw == "off" ? localised("Off", "Выключена") : raw == "audio" ? localised("Audio only", "Только аудио") : localised("Entire recording", "Запись целиком")
                default: break
                }
            }
            popup.target = self
            popup.action = #selector(controlChanged(_:))
            return popup

        case .number, .text, .list:
            let field = StudioTextField()
            // The grey text in an empty field is the default itself: where
            // it is a real value it can be read and copied, and where it is a
            // sentence ("the language of the meeting") that sentence is the
            // honest answer to what happens if you leave the field alone.
            field.placeholderString = SettingsSchema.describeDefault(entry)
            field.delegate = self
            field.target = self
            field.action = #selector(controlChanged(_:))
            return field

        case .multilineText:
            let field = NSTextField()
            field.usesSingleLineMode = false
            field.lineBreakMode = .byWordWrapping
            field.maximumNumberOfLines = 14
            field.cell?.wraps = true
            field.cell?.isScrollable = false
            field.delegate = self
            field.target = self
            field.action = #selector(controlChanged(_:))
            field.heightAnchor.constraint(equalToConstant: 210).isActive = true
            return field
        }
    }

    // MARK: - reading and writing

    /// Redraw every control from the config file.
    private func refresh() {
        updateAccessibility(SetupPermissions.accessibility())
        let config = Config.raw()
        for row in rows {
            if let editor = row.control as? EmailAddressesEditor {
                editor.show(Config.userEmails())
                continue
            }
            if (row.control as? NSTextField)?.currentEditor() != nil { continue }
            let stored = value(at: row.entry.path, in: config)
            switch row.entry.kind {
            case .eventActions: (row.control as? EventActionsControl)?.refresh()
            case .toggle:
                let on = stored as? Bool ?? row.entry.defaultValue as? Bool ?? false
                (row.control as? NSSwitch)?.state = on ? .on : .off
            case .choice:
                let selected = stored as? String ?? row.entry.defaultValue as? String
                if let selected, let popup = row.control as? NSPopUpButton {
                    if let index = popup.itemArray.firstIndex(where: { $0.representedObject as? String == selected }) { popup.selectItem(at: index) }
                    else { popup.selectItem(withTitle: selected) }
                }
            case .list:
                let items = stored as? [String] ?? []
                row.control.stringValue = items.joined(separator: ", ")
            case .number, .text:
                row.control.stringValue = stored.map { "\($0)" } ?? ""
                if row.entry.path == Config.Key.eventActionTimeout.path {
                    let high = (stored as? Int ?? 5) > 20
                    (row.control as? NSTextField)?.textColor = high ? .systemOrange : .labelColor
                    row.help.textColor = high ? .systemOrange : .secondaryLabelColor
                }
            case .multilineText:
                row.control.stringValue = stored as? String
                    ?? row.entry.defaultValue as? String ?? ""
            }
        }
        let stray = SettingsSchema.strayKeys(in: config)
        let strayNotice = stray.isEmpty ? ""
            : localised("Not read by this version: ", "Эта версия не читает: ") + stray.joined(separator: ", ")
        let problems = Config.problems().filter {
            if case .unreadable = $0 { return false }
            return true
        }
        hasConfigProblemNotice = !problems.isEmpty
        let notices = (problems.map(\.explanation) + [restartNotice, strayNotice, mcpNotice, operationNotice])
            .filter { !$0.isEmpty }.joined(separator: "\n")
        refreshModels()
        serviceNotice.stringValue = notices.split(whereSeparator: \.isNewline).joined(separator: " · ")
        serviceNotice.toolTip = notices
        serviceNotice.isHidden = notices.isEmpty
        for (entry, view) in providerRows { view.isHidden = !providerIsSelected(entry.path) }
        mcpSettings.refresh()
        refreshCleanup()
    }

    private func providerIsSelected(_ path: [String]) -> Bool {
        if path.first == "transcription", path.count > 2 {
            return Config.transcriptionEnabled() && path[1] == Config.transcriptionCloudProvider()
        }
        guard path.first == "summary", let leaf = path.last else { return true }
        if !Config.summary().enabled || Config.summary().backend == "none" { return false }
        let backend = Config.summary().backend
        if leaf.hasPrefix("ollama_") { return backend == "ollama" || backend == "auto" }
        if leaf.hasPrefix("openai_") { return backend == "openai-api" || backend == "auto" }
        if leaf == "api_key_path" { return backend == "anthropic-api" || backend == "auto" }
        return true
    }

    private func value(at path: [String], in config: [String: Any]) -> Any? {
        var node: Any? = config
        for key in path {
            guard let object = node as? [String: Any] else { return nil }
            node = object[key]
        }
        return node
    }

    @objc private func controlChanged(_ sender: NSControl) {
        commit(rows[sender.tag])
    }

    /// Enter isn't the only way to leave a text field, and a setting that took
    /// effect only when you remembered to press it would be a bug people
    /// blamed on the recorder.
    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, rows.indices.contains(field.tag),
              rows[field.tag].entry.path == Config.Key.eventActionTimeout.path else { return }
        commit(rows[field.tag])
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSControl else { return }
        commit(rows[field.tag])
    }

    /// `NSTextField` normally treats Return as "finish editing", even when
    /// it wraps. The summary prompt is prose, so Return has to remain a real
    /// newline while leaving the field still commits in the usual way.
    func control(
        _ control: NSControl,
        textView: NSTextView,
        doCommandBy commandSelector: Selector
    ) -> Bool {
        guard rows.indices.contains(control.tag),
              rows[control.tag].entry.kind.isMultiline,
              commandSelector == #selector(NSResponder.insertNewline(_:))
        else { return false }
        textView.insertNewlineIgnoringFieldEditor(nil)
        return true
    }

    private func commit(_ row: Row) {
        let entry = row.entry
        let input: SettingsSchema.Input
        switch entry.kind {
        case .eventActions: return
        case .toggle:
            input = .flag((row.control as? NSSwitch)?.state == .on)
        case .choice:
            input = .choice((row.control as? NSPopUpButton)?.selectedItem?.representedObject as? String ?? (row.control as? NSPopUpButton)?.titleOfSelectedItem ?? "")
        case .number, .text, .multilineText, .list:
            input = .text(row.control.stringValue)
        }

        let resolution = SettingsSchema.resolve(input, for: entry)
        if entry.path == Config.Key.eventActionTimeout.path, let field = row.control as? NSTextField {
            if case .invalid = resolution {
                field.textColor = .systemRed
                field.toolTip = localised("Enter a whole number from 1 to 600.", "Введите целое число от 1 до 600.")
                field.setAccessibilityHelp(field.toolTip)
                operationNotice = field.toolTip ?? ""
                refresh()
                return
            }
            let high = (Int(field.stringValue) ?? 5) > 20
            field.textColor = high ? .systemOrange : .labelColor
            row.help.textColor = high ? .systemOrange : .secondaryLabelColor
            field.toolTip = entry.help
            operationNotice = ""
        }
        if case .invalid = resolution {
            if entry.path == ["cleanup", "days"] {
                operationNotice = localised("Enter a positive whole number of days.", "Введите положительное целое число дней.")
            }
            // Letters in a number field: put back what is actually stored
            // rather than writing a guess or leaving the field lying.
            refresh()
            return
        }
        // Leaving a field is not deciding anything. This is reached whenever
        // editing ends — a tab switch, another window, the window closing —
        // and a row still showing what the file already says has nothing to
        // commit.
        guard SettingsSchema.changes(
            resolution, from: value(at: entry.path, in: Config.raw()))
        else { return }

        if entry.path == ["cleanup", "mode"], case .set(let mode) = resolution {
            var candidate = Config.raw()
            var settings = candidate["cleanup"] as? [String: Any] ?? [:]
            settings["mode"] = mode; candidate["cleanup"] = settings
            guard (try? RecordingCleanup.policy(in: candidate)) != nil else {
                operationNotice = localised("Choose an age in days before enabling cleanup.", "Перед включением очистки укажите возраст в днях.")
                refresh(); return
            }
        }
        if entry.path.first == "cleanup" { operationNotice = "" }
        var launchWhenClosed = false
        if entry.path == Config.Key.ktalkEnabled.path, case .set(let value) = resolution, value as? Bool == true {
            let alert = NSAlert()
            alert.messageText = localised("Set up KTalk direct audio?", "Настроить прямой звук Толка?")
            alert.informativeText = diagnosticNotice + "\n" + localised(
                "Verbemo will open KTalk if it is closed. An open KTalk requires a separate restart confirmation.",
                "Verbemo откроет Толк, если он закрыт. Для перезапуска открытого Толка потребуется отдельное подтверждение.")
            alert.addButton(withTitle: localised("Set up direct audio", "Настроить прямой звук"))
            alert.addButton(withTitle: localised("Enable without launching KTalk", "Включить без запуска"))
            alert.addButton(withTitle: localised("Cancel", "Отмена"))
            switch alert.runModal() {
            case .alertFirstButtonReturn: launchWhenClosed = true
            case .alertSecondButtonReturn: break
            default: refresh(); return
            }
        }
        if entry.path == Config.Key.ktalkLaunch.path, case .set(let value) = resolution, value as? Bool == true {
            guard Config.ktalkIntegration().enabled else {
                operationNotice = localised("Enable KTalk integration first.", "Сначала включите интеграцию с Толком.")
                refresh(); return
            }
            guard confirmKTalk(localised("Start KTalk with Verbemo at login?", "Запускать Толк вместе с Verbemo при входе?"), detail: diagnosticNotice + "\n" + localised("This also enables Verbemo’s login item. You can change it under General.", "Будет включён и автозапуск Verbemo. Его можно изменить в основных настройках.")) else { refresh(); return }
            do {
                let status = LoginItem.status() == .notRegistered ? try LoginItem.register() : LoginItem.status()
                if status == .needsApproval { LoginItem.openSettings() }
                if status == .unavailable { throw KTalkSetup.SetupError(localised("Install Verbemo in Applications first.", "Сначала установите Verbemo в Программы.")) }
                operationNotice = ""
            } catch { operationNotice = error.localizedDescription; refresh(); return }
        }


        switch resolution {
        case .set(let value): Config.update(path: entry.path, value: value)
        case .clear: Config.update(path: entry.path, value: nil)
        case .invalid: return
        }

        if launchWhenClosed && Config.ktalkIntegration().enabled { onKTalkEnabledWithLaunchConsent?() }
        if entry.path == Config.Key.ktalkEnabled.path, !Config.ktalkIntegration().enabled {
            Config.update(path: Config.Key.ktalkLaunch.path, value: nil)
            operationNotice = localised("Quit KTalk to close an open diagnostic port.", "Чтобы закрыть открытый диагностический порт, завершите Толк.")
        }

        if entry.needsRestart {
            restartNotice = localised(
                "“\(entry.label)” applies the next time verbemo starts.",
                "«\(entry.label)» подействует при следующем запуске verbemo.")
        }
        // Clearing can change what a field should show — an emptied field goes
        // back to displaying its default as a placeholder — and a nested
        // object may have just disappeared from the file entirely. The write
        // above has already redrawn every other surface, this one included;
        // an invalid entry never reaches it, which is why the guard clause
        // redraws by hand.
        refresh()
    }
}
