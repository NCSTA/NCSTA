using System.Net;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using BlueCat.Sdk;

namespace BlueCat.ReadOnly;

internal static class Program
{
    [STAThread]
    public static int Main(string[] args)
    {
        if (args.Contains("--smoke-test"))
        {
            var window = ManagerWindow.Create(true);
            window.Close();
            using var model = new BrowserModel(true);
            model.VerifyAsync().GetAwaiter().GetResult();
            return 0;
        }

        return new Application().Run(ManagerWindow.Create(args.Contains("--mock")));
    }
}

internal sealed class BrowserModel(bool mock) : IDisposable
{
    private BlueCatClient? client;
    private BlueCatClient Client => client ?? throw new InvalidOperationException("Connect first.");

    public async Task<IReadOnlyList<Resource>> ConnectAsync(string server, string username, string password)
    {
        if (client is not null) await client.DisconnectAsync();
        client?.Dispose();
        client = new BlueCatClient(new Uri(mock ? "https://bam.example.test" : server),
            mock ? new MockBam() : null);
        await client.ConnectAsync(mock ? "demo" : username, mock ? "demo" : password);
        return await client.GetConfigurationsAsync();
    }

    public Task<IReadOnlyList<Resource>> ViewsAsync(long id) => Client.GetViewsAsync(id);
    public Task<IReadOnlyList<Resource>> ZonesAsync(long id) => Client.GetZonesAsync(id);
    public Task<IReadOnlyList<Resource>> SubzonesAsync(long id) => Client.GetSubZonesAsync(id);
    public Task<IReadOnlyList<Resource>> RecordsAsync(long id) => Client.GetRecordsAsync(id);
    public Task<JsonElement> DeploymentAsync(long id) => Client.GetDeploymentAsync(id);
    public Task DisconnectAsync() => client?.DisconnectAsync() ?? Task.CompletedTask;
    public void Dispose() => client?.Dispose();

    public async Task VerifyAsync()
    {
        var config = (await ConnectAsync("", "", "")).Single();
        var view = (await ViewsAsync(config.Id)).Single();
        var zone = (await ZonesAsync(view.Id)).Single();
        var child = (await SubzonesAsync(zone.Id)).Single();
        if ((await RecordsAsync(child.Id)).Single().Name != "www")
            throw new InvalidOperationException("Mock DNS navigation failed.");
        if ((await DeploymentAsync(42)).GetProperty("state").GetString() != "QUEUED" ||
            (await DeploymentAsync(42)).GetProperty("state").GetString() != "COMPLETED")
            throw new InvalidOperationException("Mock deployment refresh failed.");
        await DisconnectAsync();
    }
}

internal sealed class MockBam : HttpMessageHandler
{
    private int statusChecks;

    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
    {
        ct.ThrowIfCancellationRequested();
        var route = (request.Method.Method, request.RequestUri!.AbsolutePath);
        bool login = route == ("POST", "/api/v2/sessions");
        if (!login && request.Headers.Authorization?.ToString() != "Basic ZGVtbzpmaXh0dXJl")
            return Reply(HttpStatusCode.Unauthorized, "{}");

        var json = route switch
        {
            ("POST", "/api/v2/sessions") => """{"basicAuthenticationCredentials":"ZGVtbzpmaXh0dXJl"}""",
            ("PATCH", "/api/v2/sessions/current") => "{}",
            ("GET", "/api/v2/configurations") => """{"data":[{"id":1,"type":"Configuration","name":"Demo"}]}""",
            ("GET", "/api/v2/configurations/1/views") => """{"data":[{"id":2,"type":"View","name":"Internal"}]}""",
            ("GET", "/api/v2/views/2/zones") => """{"data":[{"id":3,"type":"Zone","name":"example.test"}]}""",
            ("GET", "/api/v2/zones/4/zones") => """{"data":[]}""",
            ("GET", "/api/v2/zones/3/zones") => """{"data":[{"id":4,"type":"Zone","name":"lab.example.test"}]}""",
            ("GET", "/api/v2/zones/3/resourceRecords") or ("GET", "/api/v2/zones/4/resourceRecords") =>
                """{"data":[{"id":5,"type":"HostRecord","name":"www"}]}""",
            ("GET", "/api/v2/deployments/42") => ++statusChecks == 1
                ? """{"id":42,"state":"QUEUED","percentComplete":0}"""
                : """{"id":42,"state":"COMPLETED","status":"DONE","percentComplete":100,"user":{"name":"demo"}}""",
            _ => null
        };
        return Reply(json is null ? HttpStatusCode.NotFound : login ? HttpStatusCode.Created : HttpStatusCode.OK, json ?? "{}");
    }

    private static Task<HttpResponseMessage> Reply(HttpStatusCode code, string json) =>
        Task.FromResult(new HttpResponseMessage(code)
        {
            Content = new StringContent(json, Encoding.UTF8, "application/hal+json")
        });
}
