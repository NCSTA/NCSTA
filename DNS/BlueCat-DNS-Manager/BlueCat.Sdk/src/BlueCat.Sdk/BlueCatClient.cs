using System.Globalization;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;

namespace BlueCat.Sdk;

/// <summary>One instance per BAM user session. Do not overlap connect/disconnect/dispose with requests.</summary>
public sealed partial class BlueCatClient : IDisposable
{
    private readonly HttpClient http;
    private readonly Uri root;
    private string? credentials;
    private bool disposed;
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);
    public bool IsConnected => credentials is not null;

    public BlueCatClient(Uri server, HttpMessageHandler? handler = null)
    {
        ArgumentNullException.ThrowIfNull(server);
        if (!server.IsAbsoluteUri || server.Scheme != "https" ||
            !string.IsNullOrEmpty(server.UserInfo) || server.AbsolutePath != "/" ||
            !string.IsNullOrEmpty(server.Query) || !string.IsNullOrEmpty(server.Fragment))
            throw new ArgumentException("Use an HTTPS BAM origin, without a path or credentials.", nameof(server));
        root = new Uri(server, "/api/v2/");
        // A custom handler is for trusted callers/tests; default validates certificates and never redirects.
        http = new HttpClient(handler ?? new HttpClientHandler { AllowAutoRedirect = false, UseCookies = false })
        { Timeout = TimeSpan.FromSeconds(60) };
    }

    public async Task ConnectAsync(string username, string password, CancellationToken ct = default)
    {
        if (IsConnected) throw new InvalidOperationException("Disconnect before creating another session.");
        ArgumentException.ThrowIfNullOrWhiteSpace(username);
        ArgumentException.ThrowIfNullOrEmpty(password);
        if (username.Contains(':')) throw new ArgumentException("Invalid Basic authentication username.");
        var session = await SendAsync(HttpMethod.Post, "sessions", new { username, password }, ct: ct, authenticated: false);
        if (session.TryGetProperty("basicAuthenticationCredentials", out var basic))
            credentials = basic.GetString();
        if (string.IsNullOrWhiteSpace(credentials) && session.TryGetProperty("apiToken", out var token)
            && token.GetString() is { Length: > 0 } value)
            credentials = Convert.ToBase64String(Encoding.UTF8.GetBytes(username + ":" + value));
        if (string.IsNullOrWhiteSpace(credentials))
        {
            credentials = null;
            throw new InvalidOperationException("BAM did not return session credentials.");
        }
    }

    public async Task DisconnectAsync(CancellationToken ct = default)
    {
        if (!IsConnected) return;
        try { await SendAsync(HttpMethod.Patch, "sessions/current", new { state = "LOGGED_OUT" }, ct: ct); }
        finally { credentials = null; }
    }

    private Uri Resolve(string endpoint)
    {
        if (!Uri.TryCreate(root, endpoint, out var uri) ||
            uri.Scheme != root.Scheme || uri.IdnHost != root.IdnHost || uri.Port != root.Port ||
            uri.UserInfo.Length != 0 || !uri.AbsolutePath.StartsWith(root.AbsolutePath, StringComparison.Ordinal) ||
            uri.Fragment.Length != 0)
            throw new InvalidOperationException("Rejected a link outside the BAM REST v2 origin.");
        return uri;
    }

    private async Task<JsonElement> SendAsync(HttpMethod method, string endpoint, object? body = null,
        string? comment = null, bool reverse = false, CancellationToken ct = default, bool authenticated = true)
    {
        ObjectDisposedException.ThrowIf(disposed, this);
        using var request = new HttpRequestMessage(method, Resolve(endpoint));
        if (authenticated)
        {
            var token = credentials ?? throw new InvalidOperationException("Connect to BAM first.");
            request.Headers.Authorization = new AuthenticationHeaderValue("Basic", token);
        }
        request.Headers.Accept.ParseAdd("application/hal+json");
        if (body is not null) request.Content = JsonContent.Create(body, options: Json);
        if (!string.IsNullOrWhiteSpace(comment))
        {
            if (comment.Any(char.IsControl)) throw new ArgumentException("Invalid change-control comment.");
            request.Headers.Add("x-bcn-change-control-comment", comment);
        }
        if (reverse) request.Headers.Add("x-bcn-create-reverse-record", "true");
        using var activity = Diagnostics.StartActivity("BAM REST request");
        activity?.SetTag("http.request.method", method.Method);
        using var response = await http.SendAsync(request, HttpCompletionOption.ResponseContentRead, ct);
        activity?.SetTag("http.response.status_code", (int)response.StatusCode);
        if (!response.IsSuccessStatusCode)
            activity?.SetStatus(System.Diagnostics.ActivityStatusCode.Error);
        if (!response.IsSuccessStatusCode)
            // Do not expose credentials, record data, or arbitrary server text in exception/log messages.
            throw new BlueCatApiException(response.StatusCode, method.Method, request.RequestUri!.AbsolutePath);
        using var stream = await response.Content.ReadAsStreamAsync(ct);
        using var buffer = new MemoryStream();
        await stream.CopyToAsync(buffer, ct);
        if (buffer.Length == 0) return JsonSerializer.SerializeToElement<object?>(null);
        buffer.Position = 0;
        using var document = await JsonDocument.ParseAsync(buffer, cancellationToken: ct);
        return document.RootElement.Clone();
    }

    static string Query(string path, string? filter = null, int? limit = null)
    {
        if (limit is < 1 or > 100000) throw new ArgumentOutOfRangeException(nameof(limit));
        List<string> q = [];
        if (!string.IsNullOrWhiteSpace(filter)) q.Add("filter=" + Uri.EscapeDataString(filter));
        if (limit.HasValue) q.Add("limit=" + limit.Value.ToString(CultureInfo.InvariantCulture));
        return q.Count == 0 ? path : path + "?" + string.Join("&", q);
    }

    static long Id(long id) => id > 0 ? id : throw new ArgumentOutOfRangeException(nameof(id));
    static string Scope(AddressScope scope) => scope switch
    {
        AddressScope.Configuration => "configurations", AddressScope.Block => "blocks",
        AddressScope.Network => "networks", _ => throw new ArgumentOutOfRangeException(nameof(scope))
    };

    public Task<JsonElement> GetAsync(string endpoint, CancellationToken ct = default) =>
        SendAsync(HttpMethod.Get, endpoint, ct: ct);

    /// <summary>Follow documented HAL next links; never silently truncate or send auth to another origin.</summary>
    public async IAsyncEnumerable<JsonElement> EnumerateAsync(string endpoint, string? filter = null,
        int pageSize = 100, [EnumeratorCancellation] CancellationToken ct = default)
    {
        string? next = Query(endpoint, filter, pageSize);
        HashSet<string> visited = new(StringComparer.Ordinal);
        while (next != null)
        {
            var uri = Resolve(next);
            if (!visited.Add(uri.AbsoluteUri)) throw new InvalidOperationException("Repeated pagination link.");
            var page = await GetAsync(uri.AbsoluteUri, ct);
            if (page.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in page.EnumerateArray()) { ct.ThrowIfCancellationRequested(); yield return item.Clone(); }
                yield break;
            }
            if (page.ValueKind != JsonValueKind.Object || !page.TryGetProperty("data", out var data) ||
                data.ValueKind != JsonValueKind.Array) throw new JsonException("Expected BAM collection data.");
            foreach (var item in data.EnumerateArray()) { ct.ThrowIfCancellationRequested(); yield return item.Clone(); }
            next = null;
            if (page.TryGetProperty("_links", out var links) && links.ValueKind == JsonValueKind.Object &&
                links.TryGetProperty("next", out var n) && n.ValueKind == JsonValueKind.Object &&
                n.TryGetProperty("href", out var href)) next = href.GetString();
        }
    }

    public async Task<IReadOnlyList<Resource>> ListAsync(string endpoint, string? filter = null,
        int pageSize = 100, CancellationToken ct = default)
    {
        List<Resource> records = [];
        await foreach (var row in EnumerateAsync(endpoint, filter, pageSize, ct))
            records.Add(row.Deserialize<Resource>(Json) ?? throw new JsonException("Null resource."));
        return records;
    }

    public void Dispose()
    {
        if (disposed) return;
        credentials = null; disposed = true; http.Dispose();
    }
}
