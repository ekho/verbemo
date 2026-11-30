import AppKit
import KTalkIntegration

extension KTalkConnection {
    var detail: String {
        switch self {
        case .checking: localised("Checking KTalk…", "Проверяем связь с Толком…")
        case .missingSpace: localised("Enter a valid KTalk space URL.", "Укажите корректный адрес пространства Толка.")
        case .notInstalled: localised("KTalk is not installed.", "Толк не установлен.")
        case .notRunning: localised("KTalk is closed.", "Толк закрыт.")
        case .portClosed: localised("KTalk port 9333 is closed. Recording will use microphone and system audio.", "Порт Толка 9333 закрыт. Запись пойдёт с микрофона и системного звука.")
        case .portConflict: localised("Port 9333 has a different owner or is exposed outside loopback.", "Порт 9333 занят другим процессом или доступен за пределами этого компьютера.")
        case .inspectionFailed: localised("Could not verify the KTalk listener.", "Не удалось проверить владельца порта Толка.")
        case .unavailable: localised("KTalk is not answering the direct connection.", "Толк не отвечает на запрос прямого подключения.")
        case .waitingForSpace: localised("Port available. Open your configured KTalk space.", "Порт доступен. Откройте настроенное пространство Толка.")
        case .unsupported: localised("KTalk replied with unsupported call data.", "Толк вернул неподдерживаемые данные звонка.")
        case .connected: localised("KTalk connected. Verbemo can read the call data.", "Толк подключён. Verbemo получает данные через порт.")
        }
    }
}

@MainActor
enum KTalkSetup {
    static let bundleID = "kontur.talk"

    static func launch(restart: Bool, allowed: @escaping @MainActor () -> Bool,
                       inspect: @MainActor () async -> KTalkConnection = { await KTalkListener().inspect(beforeLaunch: true) },
                       quit: @MainActor () async throws -> Void = quitKTalk,
                       open: @MainActor () async throws -> Void = openKTalk) async throws {
        let state = await inspect()
        guard allowed() else { throw CancellationError() }
        if state == .portClosed && restart {
            try await quit()
        } else if state != .notRunning {
            throw SetupError(state.detail)
        }
        guard allowed(), await inspect() == .notRunning, allowed() else {
            throw SetupError(localised("KTalk launch conditions changed. Check again.", "Условия запуска Толка изменились. Повторите проверку."))
        }
        try await open()
    }

    private static func quitKTalk() async throws {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        guard running.count == 1, let app = running.first, app.terminate() else {
            throw SetupError(localised("Quit KTalk and try again.", "Завершите Толк и повторите попытку."))
        }
        for _ in 0..<50 where !app.isTerminated { try await Task.sleep(for: .milliseconds(200)) }
        guard app.isTerminated else { throw SetupError(localised("KTalk is still running.", "Толк ещё работает.")) }
    }

    private static func openKTalk() async throws {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            throw SetupError(KTalkConnection.notInstalled.detail)
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = ["--remote-debugging-address=127.0.0.1", "--remote-debugging-port=9333"]
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    struct SetupError: LocalizedError {
        let errorDescription: String?
        init(_ description: String) { errorDescription = description }
    }
}
