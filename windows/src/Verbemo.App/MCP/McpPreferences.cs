using System.Globalization;
using System.Net.Http;
using System.Text.Json;
using System.Text.Json.Nodes;
using Verbemo.Core.Configuration;
using Verbemo.Core.MCP;

namespace Verbemo.App.MCP;

internal static class McpPreferences
{
    internal static readonly HashSet<string> Editable = [
        "interface_language", "interface_theme", "user_email", "user_name", "menu_bar_icon", "dock_icon", "taskbar_icon", "tray_icon",
        "auto_record.enabled", "auto_record.apps", "auto_record.ignore_apps", "auto_record.any_app", "auto_record.calendar", "auto_record.mic_activity",
        "auto_record.start_delay_seconds", "auto_record.stop_delay_seconds", "auto_record.min_duration_seconds", "auto_record.max_duration_minutes", "auto_record.silence_stop_minutes",
        "system_audio", "mic_voice_processing", "offline_echo_cancellation", "live_transcription.enabled", "keep_audio", "transcript_echo_filter",
        "transcription.enabled", "transcription.language", "transcription.engine", "transcription.local_engine", "transcription.cloud", "transcription.local_diarization",
        "transcription.diarization_model", "transcription.diarization_threshold", "transcription.model", "transcription.openai.model", "transcription.assemblyai.speech_model",
        "summary.enabled", "summary.template", "summary.language", "summary.backend", "summary.model", "summary.ollama_model", "summary.openai_model",
        "speaker_names.enabled", "speaker_names.model", "speaker_names.backend",
    ];

    internal static async Task<JsonObject> CheckProvider(McpArguments args, CancellationToken token)
    {
        var invalid = new McpFailure("invalid_params");
        var slot = args.String("provider") switch
        {
            "openai" => SecretNames.OpenAi, "anthropic" => SecretNames.Anthropic,
            "assemblyai" => SecretNames.AssemblyAi, "elevenlabs" => SecretNames.ElevenLabs,
            _ => throw invalid
        };
        var secret = args.String("secret");
        if (string.IsNullOrWhiteSpace(secret) || secret.Any(char.IsControl)) throw invalid;
        using var client = new HttpClient(new HttpClientHandler { AllowAutoRedirect = false, UseCookies = false });
        var result = await KeyCheck.CheckAsync(client, slot, secret, token);
        return new() { ["verdict"] = result.Verdict.ToString().ToLowerInvariant() };
    }

    internal static JsonObject Apply(VerbemoRuntime app, string name, McpArguments args)
    {
        var invalid = new McpFailure("invalid_params");
        if (name == "set_provider_secret")
        {
            var slot = args.String("provider") switch
            {
                "openai-compatible" when app.Settings.Summary.UsesCompatibleOpenAi => SecretNames.OpenAiCompatible,
                "openai" => SecretNames.OpenAi, "anthropic" => SecretNames.Anthropic,
                "assemblyai" => SecretNames.AssemblyAi, "elevenlabs" => SecretNames.ElevenLabs,
                _ => throw invalid
            };
            var secret = args.String("secret");
            if (string.IsNullOrWhiteSpace(secret) || secret.Contains('\r') || secret.Contains('\n')) throw invalid;
            app.SetSecret(slot, secret);
            return new() { ["configured"] = true };
        }
        if (name == "describe_settings")
        {
            var items = SettingsSchema.Entries.Where(x => Editable.Contains(x.Path)).Select(x => new
            {
                key = x.Path, needs_restart = x.NeedsRestart, choices = x.Options ?? [],
                kind = x.Kind switch { SettingKind.Toggle => "boolean", SettingKind.Choice => "choice",
                    SettingKind.Number => "number", SettingKind.List => "list", _ => "text" }
            });
            return new() { ["items"] = JsonSerializer.SerializeToNode(items) };
        }
        var key = args.String("key") ?? throw invalid;
        var text = args.String("value") ?? throw invalid;
        if (!Editable.Contains(key) || SettingsSchema.Find(key) is not { } entry) throw invalid;
        JsonNode? value = entry.Kind switch
        {
            SettingKind.Toggle => text switch { "true" => JsonValue.Create(true), "false" => JsonValue.Create(false), _ => throw invalid },
            SettingKind.Choice => entry.Options?.Contains(text) == true ? JsonValue.Create(text) : throw invalid,
            SettingKind.Number => int.TryParse(text, NumberStyles.None, CultureInfo.InvariantCulture, out var n)
                && n is >= 0 and <= 86400 ? JsonValue.Create(n) : throw invalid,
            SettingKind.List => JsonSerializer.SerializeToNode(text.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)),
            SettingKind.Text or SettingKind.MultilineText => JsonValue.Create(text.Trim()),
            _ => throw invalid
        };
        if (name == "update_settings") app.SetMcpPreference(key, value);
        return new() { ["valid"] = true, ["saved"] = name == "update_settings", ["needs_restart"] = entry.NeedsRestart };
    }
}
