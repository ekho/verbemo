using System.Text.Json.Nodes;
using Verbemo.Core.Localization;
using static Verbemo.Core.Localization.Localized;

namespace Verbemo.Core.Configuration;

public enum SettingKind
{
    Toggle,
    Choice,
    Number,
    Text,
    MultilineText,
    /// <summary>A list of strings, edited one per line.</summary>
    List,
    EventActions,
}

/// <summary>One setting: where it lives in the file, what it does, and how it is edited.</summary>
/// <param name="Path">The keys from the file's root, e.g. <c>auto_record.start_delay_seconds</c>.</param>
/// <param name="DescribedAs">
/// For a setting whose absence is a behaviour rather than a value, the words for
/// that behaviour, shown in the grey of an empty field.
/// </param>
/// <param name="AskedInSetup">
/// True when the setup form already asks this fully. Those are left out of the
/// Advanced tab, which is the tab's premise: it is what setup does not ask. Asked
/// twice in one window, in two vocabularies, they were two controls a person had
/// to work out were the same control.
/// </param>
public sealed record SettingEntry(
    string Path,
    string Label,
    string Help,
    SettingKind Kind,
    IReadOnlyList<string>? Options = null,
    string? Unit = null,
    string? DescribedAs = null,
    bool AskedInSetup = false,
    bool NeedsRestart = false)
{
    public string[] Keys => Path.Split('.');
}

public sealed record SettingSection(string Title, IReadOnlyList<SettingEntry> Entries);

/// <summary>
/// Every setting Verbemo has, described once. The Advanced tab renders it, the
/// config reader checks values against it, and the README is written against it.
/// A setting that exists but appears in no window is a setting nobody finds.
/// </summary>
/// <remarks>
/// Built on each use rather than once: the words depend on the interface
/// language, which is settled at startup after anything static might have run.
/// Defaults are not written here — they are the initializers of
/// <see cref="AppSettings"/>, read through <see cref="DefaultFor"/>, so there is
/// one place a default lives.
/// </remarks>
public static class SettingsSchema
{
    public static IReadOnlyList<SettingSection> Sections =>
    [
        new("MCP", [
            new("mcp.enabled", T("Enable local MCP", "Включить локальный MCP"), T("Allow authorized local clients to read saved meetings.", "Разрешить авторизованным локальным клиентам читать сохранённые встречи."), SettingKind.Toggle),
            new("mcp.allow_event_changes", T("Allow handler and delivery changes", "Разрешить изменение обработчиков и доставок"), T("Clients can run scripts and send meeting data.", "Клиенты смогут запускать скрипты и отправлять данные встреч."), SettingKind.Toggle),
            new("mcp.port", T("Local MCP port", "Порт локального MCP"), T("Loopback port, from 1024 to 65535.", "Локальный порт от 1024 до 65535."), SettingKind.Number),
        ]),
        new(T("Recording by itself", "Запись сама по себе"),
        [
            new("auto_record.enabled",
                T("Record meetings automatically", "Записывать встречи автоматически"),
                T("Start and stop on their own when a call begins and ends.",
                  "Запись начинается и заканчивается сама, вместе со звонком."),
                SettingKind.Toggle, AskedInSetup: true),
            new("auto_record.mic_activity",
                T("Watch which app holds the microphone", "Следить, какое приложение держит микрофон"),
                T("How recording by itself notices a call: an app from the list below opening the mic — Zoom, Teams, Telegram, a meeting in a browser. Off, there is nothing for it to start from.",
                  "Так запись сама по себе замечает звонок: микрофон открывает приложение из списка ниже — Zoom, Teams, Telegram, встреча в браузере. Выключено — начинать ей не от чего."),
                SettingKind.Toggle),
            new("auto_record.start_delay_seconds",
                T("Wait before starting", "Ждать перед началом"),
                T("How long a call app must hold the microphone before this counts as a meeting.",
                  "Сколько приложение звонка должно держать микрофон, чтобы это считалось встречей."),
                SettingKind.Number, Unit: T("seconds", "с")),
            new("auto_record.stop_delay_seconds",
                T("Wait before stopping", "Ждать перед остановкой"),
                T("How long nobody may hold the mic before the meeting ends.",
                  "Сколько никто не держит микрофон, прежде чем встреча кончится."),
                SettingKind.Number, Unit: T("seconds", "с")),
            new("auto_record.min_duration_seconds",
                T("Discard meetings shorter than", "Выбрасывать встречи короче"),
                T("Applies when you stop recording manually, too. The automatic stop delay is excluded.",
                  "Порог действует и при ручной остановке. Время ожидания автоостановки не учитывается."),
                SettingKind.Number, Unit: T("seconds", "с")),
            new("auto_record.silence_stop_minutes",
                T("Stop after silence on both tracks", "Останавливать после тишины на обеих дорожках"),
                T("The backstop against an app that never releases the microphone.",
                  "Страховка от приложения, которое так и не отпускает микрофон."),
                SettingKind.Number, Unit: T("minutes", "мин")),
            new("auto_record.max_duration_minutes",
                T("Hard duration ceiling", "Жёсткий предел длительности"),
                T("Applies to manual recordings too — whatever this is, it stopped being a meeting.",
                  "Касается и ручных записей: что бы это ни было, встречей оно быть перестало."),
                SettingKind.Number, Unit: T("minutes", "мин")),
            new("auto_record.apps",
                T("Call apps", "Приложения для звонков"),
                T("Process names that count as a call, one per line. Clearing the field brings back the built-in list of call apps and browsers.",
                  "Имена процессов, которые считаются звонком, по одному в строке. Очищенное поле возвращает встроенный список звонилок и браузеров."),
                SettingKind.List),
            new("auto_record.ignore_apps",
                T("Never count these", "Никогда не считать звонком"),
                T("Process names that never start a recording, whatever they do with the mic.",
                  "Имена процессов, которые не начинают запись, что бы они ни делали с микрофоном."),
                SettingKind.List, DescribedAs: T("empty", "пусто")),
        ]),

        new(T("Audio", "Звук"),
        [
            new("system_audio",
                T("Record system audio from", "Записывать звук системы"),
                T("app: only the call app and the processes it started. all: everything Windows plays, music and notifications included.",
                  "app — только приложение звонка и запущенные им процессы. all — всё, что играет Windows, вместе с музыкой и уведомлениями."),
                SettingKind.Choice, Options: ["app", "all"]),
            new("keep_audio",
                T("Keep the audio after transcribing", "Оставлять звук после расшифровки"),
                T("Saves one stereo M4A: your mic on the left, the other side on the right. A recording that never got a transcript is kept either way.",
                  "Сохраняет один стереофайл M4A: ваш микрофон слева, дальняя сторона справа. Запись, которая так и не получила расшифровку, остаётся в любом случае."),
                SettingKind.Toggle, AskedInSetup: true),
            new("recordings_dir",
                T("Recordings folder", "Папка записей"),
                T("Where sessions land.", "Куда складываются встречи."),
                SettingKind.Text, AskedInSetup: true),
        ]),

        new(T("Transcription", "Расшифровка"),
        [
            new("transcription.enabled",
                T("Transcribe recordings", "Расшифровывать записи"),
                T("Off means record only.",
                  "Выключено — только запись."),
                SettingKind.Toggle, AskedInSetup: true),
            new("live_transcription.enabled",
                T("Show a live transcript", "Показывать расшифровку по ходу встречи"),
                T("Transcribes the meeting in 20-second pieces while it records, with the same engine as the final transcript.",
                  "Пока идёт запись, расшифровывает встречу кусками по 20 секунд тем же движком, что и итоговую расшифровку."),
                SettingKind.Toggle, AskedInSetup: true),
            new("transcription.engine",
                T("Engine", "Движок"),
                T("auto: the cloud engine when there's a key and the network answers, the local model otherwise.",
                  "auto — облачный движок, когда есть ключ и отвечает сеть, иначе локальная модель."),
                SettingKind.Choice, Options: ["auto", .. TranscriptionSettings.CloudEngines, .. TranscriptionSettings.LocalEngines],
                AskedInSetup: true),
            new("transcription.cloud",
                T("Cloud engine", "Облачный движок"),
                T("Which service auto uploads to when a key is available.",
                  "В какой сервис auto отправляет запись, когда есть ключ."),
                SettingKind.Choice, Options: TranscriptionSettings.CloudEngines, AskedInSetup: true),
            new("transcription.local_engine",
                T("Local engine", "Локальный движок"),
                T("Which private model auto uses when the cloud is unavailable.",
                  "Какую локальную модель auto использует, когда облако недоступно."),
                SettingKind.Choice, Options: TranscriptionSettings.LocalEngines, AskedInSetup: true),
            new("transcription.language",
                T("Meeting language", "Язык встреч"),
                T("Two-letter code for what meetings are mostly in. English is expected alongside it; the engines still decide which they heard.",
                  "Двухбуквенный код языка, на котором в основном идут встречи. Вместе с ним ожидается английский, а какой язык прозвучал, решают сами движки."),
                SettingKind.Text, DescribedAs: T("detected from any language", "определяется, язык любой")),
            new("transcript_echo_filter",
                T("Drop echoed speech", "Убирать отражённую речь"),
                T("Removes mic segments duplicating system audio — the far end coming back through the speakers.",
                  "Убирает куски с микрофона, повторяющие звук системы, — дальнюю сторону, вернувшуюся через колонки."),
                SettingKind.Toggle),
            new("transcription.assemblyai.speech_model",
                T("AssemblyAI speech model", "Модель речи AssemblyAI"),
                T("Empty sends nothing and lets the API pick its own default.",
                  "Пусто — ничего не отправляется, и API выбирает сам."),
                SettingKind.Text, DescribedAs: T("the API's own default", "выбор самого API")),
            new("transcription.openai.model",
                T("OpenAI model", "Модель OpenAI"),
                T("The default is the only OpenAI model that returns both timings and speakers.",
                  "По умолчанию стоит единственная модель OpenAI, которая возвращает и время, и говорящих."),
                SettingKind.Text),
        ]),

        new(T("Summaries", "Сводка"),
        [
            new("summary.enabled",
                T("Write a summary", "Создавать сводку"),
                T("Topic, key points, decisions, action items, open questions.",
                  "Тема, главное, решения, задачи, открытые вопросы."),
                SettingKind.Toggle, AskedInSetup: true),
            new("summary.backend",
                T("Which model to ask", "У какой модели спрашивать"),
                T("auto walks the chain: claude CLI, Anthropic API, codex CLI, OpenAI API, ollama — subscriptions before metered keys. none skips summarizing without turning off the rest.",
                  "auto идёт по цепочке: claude CLI, Anthropic API, codex CLI, OpenAI API, ollama — сначала подписки, потом платные ключи. none пропускает сводка, не выключая всего остального."),
                SettingKind.Choice, Options: SummarySettings.Backends),
            new("summary.model",
                T("Anthropic model", "Модель Anthropic"),
                T("Used on the API path, and by the claude CLI once it is set here; left empty, the CLI uses whatever model Claude Code is set to.",
                  "Для пути через API, а если задана здесь, то и для claude CLI; пусто — CLI берёт ту модель, на которую настроен Claude Code."),
                SettingKind.Text, DescribedAs: T($"{SummarySettings.DefaultAnthropicModel} for the API; Claude Code’s own for the CLI",
                    $"{SummarySettings.DefaultAnthropicModel} для API; для CLI — модель Claude Code")),
            new("summary.openai_model",
                T("OpenAI model", "Модель OpenAI"),
                T("Used by the codex CLI and the OpenAI API.", "Для codex CLI и для OpenAI API."),
                SettingKind.Text),
            new("summary.openai_base_url",
                T("OpenAI-compatible Base URL", "Base URL OpenAI-compatible API"),
                T("The API root, including /v1. Leave the default for OpenAI itself. Anything not on this computer must be https.",
                  "Корень API вместе с /v1. Для самого OpenAI оставьте значение по умолчанию. Всё, что не на этом компьютере, — только https."),
                SettingKind.Text),
            new("summary.openai_compatible",
                T("OpenAI-compatible service", "OpenAI-compatible сервис"),
                T("Use the custom server URL and its own key.", "Использовать URL сервера и его собственный ключ."),
                SettingKind.Toggle, AskedInSetup: true),
            new("summary.ollama_model",
                T("Local model", "Местная модель"),
                T("The fully-offline fallback.", "Запасной вариант, целиком без сети."),
                SettingKind.Text),
            new("summary.ollama_base_url",
                T("Ollama Base URL", "Base URL Ollama"),
                T("Where Verbemo reaches Ollama. Another machine sees the meeting, and must be reached over https — plain http is only accepted on this computer.",
                  "Где Verbemo находит Ollama. Другая машина увидит содержимое встречи, и адрес у неё должен быть https — простой http принимается только на этом компьютере."),
                SettingKind.Text),
            new("summary.language",
                T("Summary language", "Язык сводки"),
                T("Leave empty to write in whichever language the meeting was held in.",
                  "Пусто — сводка создаётся на языке самой встречи."),
                SettingKind.Text, DescribedAs: T("the language of the meeting", "язык встречи")),
            new("summary.template",
                T("Summary template", "Шаблон сводки"),
                T("Instructions sent to the model. Clear the field to restore the built-in template.",
                  "Инструкции для модели. Очистите поле, чтобы вернуть встроенный шаблон."),
                SettingKind.MultilineText, DescribedAs: T("the built-in template", "встроенный шаблон")),
        ]),

        new(T("Naming", "Имена"),
        [
            new("speaker_names.enabled",
                T("Put names to speakers", "Подставлять имена говорящих"),
                T("Works out who \"them A\" was from people addressing each other, and applies it only when the transcript proves it.",
                  "Догадывается, кто такой «them A», по тому, как люди обращаются друг к другу, и подставляет имя, только когда расшифровка это подтверждает."),
                SettingKind.Toggle),
            new("user_name",
                T("Your name", "Ваше имя"),
                T("Used instead of \"me\". Empty falls back to the Windows account's name.",
                  "Ставится вместо «me». Пусто — берётся имя учётной записи Windows."),
                SettingKind.Text, DescribedAs: T("the account's name", "имя учётной записи")),
            new("user_email",
                T("Your email addresses", "Ваши email-адреса"),
                T("Addresses you use in different calendars. Matches your microphone voice to a unique invitee locally; never sent to models.",
                  "Ваши адреса в разных календарях. Связывает голос с микрофона с единственным подходящим участником локально, без отправки моделям."),
                SettingKind.List),
            new("speaker_names.backend",
                T("Which model to ask", "У какой модели спрашивать"),
                T("summary sends the transcript wherever summaries go, and nowhere when they are off — only your own name is filled in then. Anything else is a choice for naming alone; none asks no model.",
                  "summary отправляет расшифровку туда же, куда и сводка, а если создание сводки выключено — никуда, и подставляется только ваше имя. Любой другой вариант — выбор только для имён; none — не спрашивать никакую модель."),
                SettingKind.Choice, Options: SpeakerNameSettings.Backends),
            new("speaker_names.model",
                T("Anthropic model for naming", "Модель Anthropic для имён"),
                T("Naming is an easier job than summarizing; empty uses the summary's model.",
                  "Имена — работа проще сводки; пусто — та же модель, что у сводки."),
                SettingKind.Text, DescribedAs: T("the summary's model", "модель сводки")),
        ]),

        new(T("Interface", "Интерфейс"),
        [
            new("interface_theme", T("Theme", "Тема"), T("System follows Windows appearance.", "Системная тема следует оформлению Windows."),
                SettingKind.Choice, Options: ["system", "light", "dark"]),
            new("interface_language",
                T("Language of Verbemo's own windows", "Язык окон Verbemo"),
                T("auto follows Windows. Not the language of your meetings, and not the one summaries are written in — those are settings of their own.",
                  "auto — как в Windows. Это не язык встреч и не язык сводки: у тех есть собственные настройки."),
                SettingKind.Choice, Options: Localized.ConfiguredValues, NeedsRestart: true),
            new("start_at_login",
                T("Start when you sign in", "Запускать при входе в Windows"),
                T("So a meeting is never missed because nobody opened Verbemo.",
                  "Чтобы встреча не пропала из-за того, что Verbemo никто не открыл."),
                SettingKind.Toggle, AskedInSetup: true),
            new("tray_icon",
                T("Show in the notification area", "Показывать в области уведомлений"),
                T("Off with the taskbar button too leaves Verbemo with no icon anywhere: open Verbemo again to bring its window back.",
                  "Выключено вместе с кнопкой на панели задач — Verbemo нигде не видно: чтобы вернуть окно, откройте Verbemo ещё раз."),
                SettingKind.Toggle, AskedInSetup: true),
            new("taskbar_icon",
                T("Show on the taskbar", "Показывать на панели задач"),
                T("The window's taskbar button and Alt+Tab.", "Кнопка окна на панели задач и в Alt+Tab."),
                SettingKind.Toggle, AskedInSetup: true),
            new("event_action_timeout_seconds", T("Script time limit (seconds)", "Лимит времени для скриптов (с)"),
                T("Scripts run in parallel. Only deletion waits. Above 20 seconds Verbemo may become unstable.",
                  "Скрипты работают параллельно. Только удаление ждёт их завершения. При лимите свыше 20 секунд Verbemo может работать нестабильно."), SettingKind.Number),
            new("event_actions",
                T("Event actions", "Действия по событиям"),
                T("Run scripts after a meeting event.", "Запускайте скрипты при событиях встречи."),
                SettingKind.EventActions, DescribedAs: T("nothing", "ничего")),
        ]),

    ];

    /// <summary><see cref="Sections"/> minus what setup already asks; an emptied section goes with it.</summary>
    public static IReadOnlyList<SettingSection> AdvancedSections =>
        Sections.Select(section => section with { Entries = section.Entries.Where(entry => !entry.AskedInSetup).ToArray() })
            .Where(section => section.Entries.Count > 0)
            .ToArray();

    public static IEnumerable<SettingEntry> Entries => Sections.SelectMany(section => section.Entries);

    public static SettingEntry? Find(string path) => Entries.FirstOrDefault(entry => entry.Path == path);

    /// <summary>What a setting is when the file does not say.</summary>
    public static JsonNode? DefaultFor(string path, string homeDirectory) =>
        SettingsDocument.Get(SettingsDocument.ToNode(AppSettings.CreateDefault(homeDirectory)), path);

    /// <summary>The default in words, for the grey of an empty field.</summary>
    public static string DescribeDefault(SettingEntry entry, string homeDirectory)
    {
        if (entry.DescribedAs is { } words) return words;
        var value = DefaultFor(entry.Path, homeDirectory);
        return entry.Kind switch
        {
            SettingKind.Toggle => value?.GetValue<bool>() == true ? T("on", "включено") : T("off", "выключено"),
            SettingKind.Number => $"{value} {entry.Unit}",
            SettingKind.List => value is JsonArray array && array.Count > 0
                ? T("known call apps and browsers", "известные звонилки и браузеры")
                : T("empty", "пусто"),
            _ => value?.ToString() ?? "",
        };
    }
}
