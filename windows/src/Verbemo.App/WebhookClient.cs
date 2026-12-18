using System.Net.Http;
using System.IO;
using System.Text;
using Verbemo.Core.Configuration;

namespace Verbemo.App;

internal static class WebhookClient
{
    private static readonly HttpClient Client = new(new HttpClientHandler { AllowAutoRedirect = false, UseCookies = false })
        { Timeout = TimeSpan.FromSeconds(30) };

    internal static string Snapshot(WebhookSettings hook, string code, Guid occurrence, Guid delivery,
        DateTimeOffset occurred, string root, string artifacts, bool test = false, BackfillItem? archive = null)
    {
        var snapshot = WebhookSnapshot.Create(hook, code, occurrence, delivery, occurred, root, artifacts, test);
        if (archive is null) return snapshot;
        var body = System.Text.Json.Nodes.JsonNode.Parse(snapshot)!.AsObject();
        body["backfill"] = true;
        body["backfill_id"] = archive.RunId;
        body["meeting_recorded_at"] = archive.RecordedAt?.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", System.Globalization.CultureInfo.InvariantCulture);
        return body.ToJsonString();
    }

    internal static bool ValidAuth(WebhookSettings hook) => hook.Auth switch
    {
        "none" => true,
        "basic" => !string.IsNullOrEmpty(hook.Field) && hook.Field.IndexOfAny([':', '\r', '\n']) < 0,
        "header" => !string.IsNullOrEmpty(hook.Field) && hook.Field.All(c => char.IsAsciiLetterOrDigit(c) || c is '-' or '_') &&
            hook.Field.ToLowerInvariant() is not ("host" or "content-length" or "content-type" or "connection" or "transfer-encoding"),
        _ => false
    };

    internal static string Key(Guid id) => "Webhook." + id;
    internal static async Task<(int Code, string Preview)> Post(WebhookSettings hook, string body, string? secret = null, bool preview = false)
    {
        var response = await Send(hook, body, secret, preview).ConfigureAwait(false);
        return (response.Code, response.Preview);
    }

    internal static async Task<(int Code, TimeSpan Delay)> PostArchive(WebhookSettings hook, string body)
    {
        var result = await Send(hook, body, null, false).ConfigureAwait(false);
        return (result.Code, result.Delay);
    }

    private static async Task<(int Code, string Preview, TimeSpan Delay)> Send(WebhookSettings hook, string body, string? secret, bool preview)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, hook.Endpoint ?? throw new InvalidOperationException())
            { Content = new StringContent(body, Encoding.UTF8, "application/json") };
        if (!ValidAuth(hook)) throw new InvalidOperationException();
        if (hook.Auth != "none")
        {
            secret ??= hook.Credential is Guid id ? new SecretStore(MCP.McpProfile.Current().CredentialPrefix).Get(Key(id)) : null;
            if (string.IsNullOrEmpty(secret) || secret.IndexOfAny(['\r', '\n']) >= 0) throw new InvalidOperationException();
            var basic = hook.Auth == "basic";
            request.Headers.Add(basic ? "Authorization" : hook.Field, basic
                ? "Basic " + Convert.ToBase64String(Encoding.UTF8.GetBytes(hook.Field + ":" + secret)) : secret);
        }
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(30));
        using var response = await Client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, timeout.Token).ConfigureAwait(false);
        var code = (int)response.StatusCode;
        if (!preview)
        {
            var retry = response.Headers.RetryAfter;
            return (code, "", retry?.Delta ?? (retry?.Date - DateTimeOffset.UtcNow) ?? TimeSpan.Zero);
        }
        var buffer = new byte[1024];
        using var stream = await response.Content.ReadAsStreamAsync(timeout.Token).ConfigureAwait(false);
        var count = await stream.ReadAtLeastAsync(buffer, buffer.Length, false, timeout.Token).ConfigureAwait(false);
        var text = Encoding.UTF8.GetString(buffer, 0, count);
        if (!string.IsNullOrEmpty(secret))
        {
            text = text.Replace(secret, "•••");
            foreach (var part in request.Headers.SelectMany(p => p.Value).SelectMany(v => v.Split(' ', StringSplitOptions.RemoveEmptyEntries)))
                text = text.Replace(part, "•••");
        }
        return (code, text, TimeSpan.Zero);
    }
}
