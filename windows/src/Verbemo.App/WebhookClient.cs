using System.Net.Http;
using System.Text;
using Verbemo.Core.Configuration;

namespace Verbemo.App;

internal static class WebhookClient
{
    private static readonly HttpClient Client = new(new HttpClientHandler { AllowAutoRedirect = false, UseCookies = false })
        { Timeout = TimeSpan.FromSeconds(30) };

    internal static async Task<int> Post(WebhookSettings hook, string body)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, hook.Endpoint ?? throw new InvalidOperationException())
            { Content = new StringContent(body, Encoding.UTF8, "application/json") };
        using var response = await Client.SendAsync(request).ConfigureAwait(false);
        return (int)response.StatusCode;
    }
}
