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
            using var model = new BrowserModel(true);
            model.VerifyAsync().GetAwaiter().GetResult();
            return 0;
        }

        return new Application().Run(new BrowserWindow(args.Contains("--mock")));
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

internal sealed class BrowserWindow : Window
{
    private readonly BrowserModel model;
    private readonly StackPanel panel = new() { Margin = new Thickness(20) };
    private readonly TextBox server = new() { Text = "https://" };
    private readonly TextBox username = new();
    private readonly PasswordBox password = new();
    private readonly ComboBox configurations = new() { DisplayMemberPath = "Name" };
    private readonly ComboBox views = new() { DisplayMemberPath = "Name" };
    private readonly ComboBox zones = new() { DisplayMemberPath = "Name" };
    private readonly TextBox id = new();
    private readonly TextBlock status = new() { TextWrapping = TextWrapping.Wrap };
    private readonly TextBox output = new() { IsReadOnly = true, TextWrapping = TextWrapping.Wrap,
        MinHeight = 150, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, MaxHeight = 260 };

    public BrowserWindow(bool mock)
    {
        model = new BrowserModel(mock);
        Title = mock ? "BlueCat DNS Manager — Mock BAM" : "BlueCat DNS Manager — Read only";
        Width = 720;
        Height = 760;
        Content = new ScrollViewer { Content = panel };
        if (!mock)
        {
            Field("BAM HTTPS URL", server);
            Field("Username", username);
            Field("Password", password);
        }
        Button("Connect", async () =>
        {
            configurations.ItemsSource = views.ItemsSource = zones.ItemsSource = null;
            try { configurations.ItemsSource = await model.ConnectAsync(server.Text, username.Text, password.Password); }
            finally { password.Clear(); }
        });
        Button("Disconnect", async () =>
        {
            await model.DisconnectAsync();
            configurations.ItemsSource = views.ItemsSource = zones.ItemsSource = null;
            output.Clear();
        });
        Field("Configuration", configurations);
        Button("Load views", async () =>
        {
            zones.ItemsSource = views.ItemsSource = null;
            views.ItemsSource = await model.ViewsAsync(Selected(configurations));
        });
        Field("View", views);
        Button("Load zones", async () => zones.ItemsSource = await model.ZonesAsync(Selected(views)));
        Field("Zone", zones);
        Button("Open subzones", async () => zones.ItemsSource = await model.SubzonesAsync(Selected(zones)));
        Button("Show records", async () =>
        {
            var records = await model.RecordsAsync(Selected(zones));
            output.Text = records.Count == 0 ? "No records." :
                string.Join(Environment.NewLine, records.Select(r => $"{r.Name}   {r.Type}   ID {r.Id}"));
        });
        id.Text = mock ? "42" : "";
        Field("Deployment ID", id);
        Button("Check status", async () =>
        {
            if (!long.TryParse(id.Text, out var value) || value <= 0)
                throw new ArgumentException("Enter a positive deployment ID.");
            output.Text = JsonSerializer.Serialize(await model.DeploymentAsync(value),
                new JsonSerializerOptions { WriteIndented = true });
        });
        panel.Children.Add(status);
        panel.Children.Add(output);
        Closed += (_, _) => model.Dispose();
    }

    private static long Selected(ComboBox box) => box.SelectedItem is Resource row
        ? row.Id : throw new InvalidOperationException("Select an item first.");

    private void Field(string label, Control control)
    {
        panel.Children.Add(new Label { Content = label, Target = control });
        panel.Children.Add(control);
    }

    private void Button(string label, Func<Task> action)
    {
        var button = new Button { Content = label, Margin = new Thickness(0, 4, 0, 4) };
        button.Click += async (_, _) =>
        {
            panel.IsEnabled = false;
            status.Text = "Working…";
            output.Clear();
            try { await action(); status.Text = "Ready"; }
            catch (Exception error) { status.Text = error.Message; }
            finally { panel.IsEnabled = true; }
        };
        panel.Children.Add(button);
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
