using System.Net.Http;
using System.IO;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text;
using Verbemo.Core.Configuration;

namespace Verbemo.App;

internal static class WebhookClient
{
    private static readonly HttpClient Client = new(new HttpClientHandler { AllowAutoRedirect = false, UseCookies = false })
        { Timeout = TimeSpan.FromSeconds(30) };

    internal static string Snapshot(WebhookSettings hook, string code, Guid occurrence, Guid delivery,
        DateTimeOffset occurred, string root, string artifacts, bool test = false)
    {
        string? Read(string folder, string name)
        {
            if (test) return null;
            try
            {
                var file = new FileInfo(Path.Combine(folder, name));
                return file.Exists && file.LinkTarget is null ? File.ReadAllText(file.FullName) : null;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return null; }
        }
        JsonObject? Document(string folder, string name)
        {
            try { return JsonNode.Parse(Read(folder, name) ?? "null") as JsonObject; }
            catch (JsonException) { return null; }
        }
        var data = new Dictionary<string, object?>();
        if (hook.Metadata)
        {
            var id = test ? "demo" : Path.GetFileName(root);
            var title = Document(root, "meta.json")?["title"];
            data["metadata"] = new { id, title = test ? "Demo" : title?.GetValueKind() == JsonValueKind.String ? title.ToString() : id };
        }
        if (hook.Transcript)
        {
            var segments = Document(artifacts, "transcript.json")?["segments"] as JsonArray;
            data["transcript"] = test ? new[] { new { start_ms = 0, end_ms = 1000, text = "Hello", speaker = "me" } } :
                segments?.OfType<JsonObject>().Select(s => s.Where(p => p.Key is "start_ms" or "end_ms" or "text" or "speaker")
                    .ToDictionary(p => p.Key, p => p.Value));
        }
        if (hook.Summary) data["summary"] = test ? "Demo summary" : Read(artifacts, "summary.md");
        if (hook.Speakers) data["speakers"] = test ? new { me = "Alex" } :
            (Document(artifacts, "speakers.json")?["names"] as JsonObject)?.Where(p => p.Value?.GetValueKind() == JsonValueKind.String)
                .ToDictionary(p => p.Key, p => p.Value);
        return JsonSerializer.Serialize(new { schema_version = 1, event_id = occurrence, delivery_id = delivery,
            @event = code, occurred_at = occurred.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", System.Globalization.CultureInfo.InvariantCulture), test, data });
    }

    internal static async Task<int> Post(WebhookSettings hook, string body)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, hook.Endpoint ?? throw new InvalidOperationException())
            { Content = new StringContent(body, Encoding.UTF8, "application/json") };
        using var response = await Client.SendAsync(request).ConfigureAwait(false);
        return (int)response.StatusCode;
    }
}
