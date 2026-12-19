using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using static Verbemo.Core.Localization.Localized;

namespace Verbemo.Core.Configuration;

/// <summary>Something wrong with config.json that the person needs to hear about.</summary>
/// <param name="Unreadable">
/// True when the file is not JSON at all. Then nothing in it is obeyed, nothing
/// is written over it, and transcription and summaries wait until it is fixed.
/// False for a single value Verbemo cannot use, whose default applies instead.
/// </param>
public sealed record ConfigProblem(bool Unreadable, string Headline, string Explanation)
{
    public static ConfigProblem UnreadableFile(string reason) => new(
        true,
        T("config.json can't be read — transcription and summaries are waiting",
          "config.json не читается — расшифровка и сводка ждут"),
        T($"config.json can't be read ({reason}). Until it is fixed, Verbemo keeps to the settings it last read from it — its defaults, with auto-record off and nothing sent anywhere, if it never could — and keeps recording, but holds transcription and summaries, sends no usage statistics, and saves no changed settings.",
          $"config.json не читается ({reason}). Пока файл не исправлен, Verbemo держится настроек, прочитанных из него в последний раз (а если не смогла прочитать ни разу — настроек по умолчанию с выключенной автозаписью, ничего никуда не отправляя), и продолжает записывать, но расшифровка и сводка ждут, статистика не отправляется, а изменённые настройки не сохраняются."));

    public static ConfigProblem UnusableValue(string key, string found, string expected) => new(
        false,
        T("config.json has a setting Verbemo can't use — see Settings",
          "в config.json есть настройка, которую Verbemo не может использовать, — см. настройки"),
        T($"{key} in config.json is {found}, which Verbemo can't use: it expects {expected}, so the default applies.",
          $"{key} в config.json — {found}, а Verbemo ждёт там {expected}, поэтому действует значение по умолчанию."));
}

public sealed class ConfigUnreadableException(ConfigProblem problem) : InvalidOperationException(problem.Explanation)
{
    public ConfigProblem Problem { get; } = problem;
}

public sealed record SettingsLoad(AppSettings Settings, IReadOnlyList<ConfigProblem> Problems, JsonObject? Raw = null)
{
    public bool IsUnreadable => Problems.Any(problem => problem.Unreadable);
}

/// <summary>
/// Reads and writes config.json. An unparseable file is never replaced and never
/// silently traded for defaults: the last settings read stay in force, and the
/// file waits for the person to fix it.
/// </summary>
public sealed class AppSettingsStore(string configPath, string homeDirectory)
{
    public string ConfigPath => configPath;
    public string HomeDirectory => homeDirectory;

    public AppSettings Defaults => AppSettings.CreateDefault(homeDirectory);

    /// <param name="lastGood">
    /// What was read before, which stays in force if the file cannot be read now.
    /// Null at startup: then an unreadable file means the conservative settings.
    /// </param>
    public SettingsLoad Load(AppSettings? lastGood = null)
    {
        JsonObject raw;
        try { raw = ReadDocument(); }
        catch (ConfigUnreadableException exception) { return new(lastGood?.Clone() ?? AppSettings.CreateConservative(homeDirectory), [exception.Problem]); }
        var document = (JsonObject)raw.DeepClone();

        var problems = RemoveUnusableValues(document);
        AppSettings settings;
        try
        {
            settings = SettingsDocument.FromNode(document);
        }
        catch (JsonException exception)
        {
            return Unreadable(Reason(exception), lastGood);
        }
        settings.EventActions ??= [];
        if (string.IsNullOrWhiteSpace(settings.RecordingsDirectory))
            settings.RecordingsDirectory = AppSettings.DefaultRecordingsDirectory(homeDirectory);
        return new(settings, problems, raw);
    }

    /// <summary>Writes the settings, or refuses when the file on disk cannot be read.</summary>
    /// <exception cref="ConfigUnreadableException">The file is there and is not JSON.</exception>
    public void Save(AppSettings settings)
    {
        _ = ReadDocument();

        var directory = Path.GetDirectoryName(configPath);
        if (!string.IsNullOrEmpty(directory)) Directory.CreateDirectory(directory);
        var changes = SettingsDocument.Changes(settings, Defaults);
        var temporary = configPath + ".tmp-" + Guid.NewGuid().ToString("N");
        try
        {
            File.WriteAllText(temporary, changes.ToJsonString(AppSettings.JsonOptions) + Environment.NewLine);
            // Replace preserves readers of the old snapshot; missing paths are created without overwrite.
            try { File.Replace(temporary,configPath,null); }
            catch (FileNotFoundException) { File.Move(temporary,configPath); }
        }
        finally
        {
            if (File.Exists(temporary)) File.Delete(temporary);
        }
    }

    // A current-config read pins its snapshot without blocking atomic replacement of the path.
    internal StreamReader OpenReader() => new(new FileStream(configPath,FileMode.Open,FileAccess.Read,FileShare.Read|FileShare.Delete),Encoding.UTF8,detectEncodingFromByteOrderMarks:true);

    public JsonObject ReadDocument()
    {
        try
        {
            string text; using(var reader=OpenReader()) text=reader.ReadToEnd();
            var document = JsonNode.Parse(text, documentOptions: new JsonDocumentOptions
            { CommentHandling = JsonCommentHandling.Skip, AllowTrailingCommas = true }) as JsonObject
                ?? throw new ConfigUnreadableException(ConfigProblem.UnreadableFile(T("the top level is not an object", "верхний уровень — не объект")));
            var sections = document.Where(pair => pair.Key.Equals("mcp", StringComparison.OrdinalIgnoreCase)).ToArray();
            if (sections.Length > 1) throw new JsonException("MCP configuration is ambiguous.");
            if (sections.Length == 1)
            {
                if (sections[0].Value is not JsonObject mcp) throw new JsonException("MCP configuration must be an object.");
                foreach (var key in new[] { "enabled", "port", "allow_event_changes" })
                {
                    var entries = mcp.Where(pair => pair.Key.Equals(key, StringComparison.OrdinalIgnoreCase)).ToArray();
                    if (entries.Length > 1) throw new JsonException("MCP configuration is ambiguous.");
                    if (entries.Length == 0) continue;
                    if (entries[0].Value is not JsonValue value || (key != "port"
                        ? !value.TryGetValue<bool>(out _)
                        : !value.TryGetValue<int>(out var port) || port is <1024 or >65535))
                        throw new JsonException("MCP enabled must be boolean and port must be an integer from 1024 to 65535.");
                }
            }
            return document;
        }
        catch (FileNotFoundException) { return new(); }
        catch (DirectoryNotFoundException) { return new(); }
        catch (JsonException exception) { throw new ConfigUnreadableException(ConfigProblem.UnreadableFile(Reason(exception))); }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        { throw new ConfigUnreadableException(ConfigProblem.UnreadableFile(T("file access failed", "ошибка доступа к файлу"))); }
    }

    private SettingsLoad Unreadable(string reason, AppSettings? lastGood) =>
        new(lastGood?.Clone() ?? AppSettings.CreateConservative(homeDirectory), [ConfigProblem.UnreadableFile(reason)]);

    private static string Reason(JsonException exception) =>
        exception.LineNumber is { } line
            ? T($"line {line + 1}", $"строка {line + 1}") + (exception.BytePositionInLine is { } column ? T($", column {column + 1}", $", позиция {column + 1}") : "")
            : exception.Message;

    /// <summary>
    /// Takes out every value of the wrong kind — <c>"enabled": "false"</c>, a
    /// string where a switch belongs — so its default applies, and says so. A
    /// quoted "false" reads as off to anybody but a JSON parser, and it used to
    /// make the whole file unreadable.
    /// </summary>
    private static List<ConfigProblem> RemoveUnusableValues(JsonObject document)
    {
        var problems = new List<ConfigProblem>();
        foreach (var entry in SettingsSchema.Entries)
        {
            var keys = entry.Keys;
            JsonNode? parent = document;
            for (var index = 0; index < keys.Length - 1 && parent is not null; index++)
                parent = parent is JsonObject item && item.TryGetPropertyValue(keys[index], out var next) ? next : null;
            if (parent is not JsonObject container || !container.TryGetPropertyValue(keys[^1], out var value) || value is null)
                continue;
            var expected = Expected(entry, value);
            if (expected is null) continue;
            problems.Add(ConfigProblem.UnusableValue(entry.Path, Describe(value), expected));
            container.Remove(keys[^1]);
        }
        return problems;
    }

    private static string? Expected(SettingEntry entry, JsonNode value)
    {
        var kind = value.GetValueKind();
        if (entry.Path == "event_action_timeout_seconds")
            return kind == JsonValueKind.Number && value.AsValue().TryGetValue<int>(out var seconds) && seconds is >= 1 and <= 600
                ? null : T("1 to 600 seconds", "от 1 до 600 секунд");
        if (entry.Path == "user_email" && kind == JsonValueKind.String) return null;
        return entry.Kind switch
        {
            SettingKind.Toggle => kind is JsonValueKind.True or JsonValueKind.False ? null : T("true or false", "true или false"),
            SettingKind.Number => kind == JsonValueKind.Number && value.AsValue().TryGetValue<int>(out _) ? null : T("a whole number", "целое число"),
            SettingKind.Choice => kind == JsonValueKind.String && entry.Options!.Contains(value.GetValue<string>())
                ? null
                : T("one of ", "одно из: ") + string.Join(", ", entry.Options!),
            SettingKind.List => value is JsonArray array && array.All(item => item?.GetValueKind() == JsonValueKind.String)
                ? null : T("a list of strings", "список строк"),
            SettingKind.EventActions => value is JsonArray actions && actions.All(item =>
                item is JsonObject action && action["script"]?.GetValueKind() == JsonValueKind.String &&
                action["name"]?.GetValueKind() == JsonValueKind.String && action["events"] is JsonArray events &&
                events.All(e => e?.GetValueKind() == JsonValueKind.String) &&
                (action["enabled"] is null || action["enabled"]!.GetValueKind() is JsonValueKind.True or JsonValueKind.False))
                ? null : T("a list of event actions", "список действий по событиям"),
            _ => kind == JsonValueKind.String ? null : T("a string", "строку"),
        };
    }

    private static string Describe(JsonNode value)
    {
        var text = value.ToJsonString();
        return text.Length <= 40 ? text : text[..40] + "…";
    }
}
