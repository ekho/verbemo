using System.Text.Json.Nodes;
using Verbemo.Core.Configuration;
using Verbemo.Core.MCP;
using Xunit;

namespace Verbemo.Core.Tests;

public sealed class WebhookSnapshotTests
{
    [Fact]
    public void TestDeliverySeparatesCalendarFromInvitees()
    {
        var hook = new WebhookSettings(Guid.NewGuid(), "https://example.invalid", Transcript: true, Details: true);
        JsonNode Sample(WebhookSettings settings) => JsonNode.Parse(WebhookSnapshot.Create(settings, "speakers.ready",
            Guid.NewGuid(), Guid.NewGuid(), DateTimeOffset.UtcNow, "", "", true))!["data"]!;
        var calendar = Sample(hook with { Calendar = true });
        Assert.Equal("synthetic", calendar["calendar"]!["event_id_source"]!.ToString());
        Assert.DoesNotContain("alex@example.com", calendar.ToJsonString());
        var people = Sample(hook with { Participants = true });
        Assert.Null(people["calendar"]);
        Assert.Null(people["transcript"]![0]!["speaker_name"]);
        Assert.Equal("mailto:alex@example.com", people["transcript"]![0]!["participant_id"]!.ToString());
    }

    [Fact]
    public void SnapshotUsesSelectedArtifactsAndOnlyConsentedIdentities()
    {
        var root = Directory.CreateTempSubdirectory();
        try
        {
            var old = root.CreateSubdirectory("old");
            var hook = new WebhookSettings(Guid.NewGuid(), "https://example.invalid", Transcript: true);
            JsonNode Snapshot(WebhookSettings settings) => JsonNode.Parse(WebhookSnapshot.Create(settings, "summary.ready",
                Guid.NewGuid(), Guid.NewGuid(), DateTimeOffset.UtcNow, root.FullName, old.FullName))!["data"]!;
            var all = hook with { Details = true, Speakers = true, Participants = true, Calendar = true };
            Assert.Null(Snapshot(all)["calendar"]);
            File.WriteAllText(Path.Combine(root.FullName, "meta.json"), """
                {"stop_reason":"interrupted","calendar":{"recurring":true,"occurrence_date":"2026-01-01T10:00:00Z","agenda":"private",
                "participants":[{"name":"Alex","id":"p","email":"a@example.org"}]}}
                """);
            File.WriteAllText(Path.Combine(old.FullName, "speakers.json"), """
                {"names":{"me":"Alex"},"participantIds":{"me":"p","them ?":"p"}}
                """);
            var path = Path.Combine(old.FullName, "transcript.json");
            File.WriteAllText(path, """
                {"engine":"a","model":"b","created_at":"2026-01-01T10:00:00Z","segments":[
                {"start_ms":0,"end_ms":4,"text":"Hi","speaker":"me"},{"start_ms":4,"end_ms":5,"text":"?","speaker":"them ?"}]}
                """);
            Assert.DoesNotContain("Alex", Snapshot(hook).ToJsonString());
            var data = Snapshot(all);
            Assert.DoesNotContain("private", data.ToJsonString());
            Assert.True(data["metadata"]!["partial"]!.GetValue<bool>());
            Assert.Equal("2026-01-01T10:00:00Z", data["calendar"]!["occurrence_date"]!.ToString());
            Assert.Null(data["calendar"]!["provider_event_id"]);
            Assert.Equal("p", data["transcript"]![0]!["participant_id"]!.ToString());
            Assert.Null(data["transcript"]![1]!["participant_id"]);
            Assert.Equal("incomplete", data["metadata"]!["participant_assignment"]!.ToString());
            Assert.Equal(McpContract.MeetingId(root.Parent!.FullName, root.Name), data["metadata"]!["meeting_id"]!.ToString());
            Assert.Equal(McpContract.VersionId(JsonNode.Parse(File.ReadAllText(path))!.AsObject()), data["metadata"]!["version_id"]!.ToString());
            Assert.Equal(data["metadata"]!["revision"]!.ToString(), Snapshot(all)["metadata"]!["revision"]!.ToString());
        }
        finally { root.Delete(true); }
    }
}
