using System.Text.Json;
using System.Text.Json.Nodes;
using Verbemo.Core.MCP;
using Verbemo.Core.Recording;

namespace Verbemo.App.MCP;

internal static class McpStatus
{
    internal static string Automation(AutoRecordPhase phase, bool enabled, bool monitorFailed) => phase switch
    {
        AutoRecordPhase.Recording => "recording",
        _ when !enabled => "disabled",
        _ when monitorFailed => "monitor_failed",
        AutoRecordPhase.StandingDown => "waiting_for_call_end",
        AutoRecordPhase.BackingOff => "retrying",
        AutoRecordPhase.Watching => "watching",
        _ => "unknown"
    };

    internal static bool Supports(string name) => name is "get_capabilities" or "get_app_status" or "get_recording_status" or "list_jobs" or "get_job";

    internal static JsonObject Call(string name, McpArguments args, McpLibrary.Runtime runtime, bool allowChanges, bool setup, string[] grants)
    {
        runtime.Check();
        if (name == "get_capabilities")
            return new() { ["platform"] = "windows", ["version"] = VerbemoRuntime.AppVersion,
                ["build"] = typeof(McpStatus).Assembly.GetName().Version?.ToString(),
                ["required_grants"] = JsonSerializer.SerializeToNode(McpWorkspace.Scopes), ["tools"] = JsonSerializer.SerializeToNode(McpContract.Tools),
                ["session_grants"] = JsonSerializer.SerializeToNode(grants), ["allow_event_changes"] = allowChanges };

        string Meeting(string relative) => McpContract.MeetingId(runtime.Root, relative);
        if (name is "get_app_status" or "get_recording_status")
        {
            var active = runtime.Recording.FirstOrDefault();
            var access = MicrophoneAccess.Read() switch
            {
                MicrophoneAccess.State.Allowed => "granted",
                MicrophoneAccess.State.Unknown => "unknown",
                _ => "denied"
            };
            return new() { ["setup_complete"] = setup, ["microphone"] = access,
                ["meeting_id"] = active.Key == null ? null : Meeting(active.Key),
                ["recording_state"] = active.Value ?? "idle", ["job_count"] = runtime.Processing.Values.Sum(s => s.Count) };
        }

        var jobs = runtime.Processing.SelectMany(row => row.Value.Select(stage =>
            new { meeting_id = Meeting(row.Key), stage = stage.Key, state = stage.Value }))
            .OrderBy(x => x.meeting_id, StringComparer.Ordinal).ThenBy(x => x.stage, StringComparer.Ordinal)
            .Select(x => new JsonObject { ["meeting_id"] = x.meeting_id, ["stage"] = x.stage, ["state"] = x.state,
                ["job_id"] = x.meeting_id + "." + x.stage }).ToArray();
        if (name == "get_job")
        {
            var id = args.String("job_id") ?? throw new McpFailure("invalid_params");
            return jobs.FirstOrDefault(j => j["job_id"]?.GetValue<string>() == id) ?? throw new McpFailure("content_changed");
        }
        var offset = (int)(args.Integer("offset", null, 0, int.MaxValue) ?? 0);
        var limit = (int)(args.Integer("limit", null, 1, 100) ?? 20);
        return new() { ["items"] = new JsonArray(jobs.Skip(offset).Take(limit).ToArray()), ["total"] = jobs.Length };
    }
}
