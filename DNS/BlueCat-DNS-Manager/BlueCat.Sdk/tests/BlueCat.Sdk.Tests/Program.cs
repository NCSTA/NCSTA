using System.Net;
using System.Text;
using System.Text.Json;
using BlueCat.Sdk;

var tests = new (string Name, Func<Task> Run)[]
{
    ("Authentication and pagination", Pagination),
    ("Cross-origin HAL rejected", CrossOrigin),
    ("Record create payload and change-control header", Create),
    ("MX/SRV validation", ValidateRecords),
    ("Quick deployment confirmation", Confirm),
    ("Read-only availability endpoint", Availability),
    ("HTTP failure sanitization", Failure),
    ("CSV quoting and guardrails", Csv),
    ("Logout clears credentials", Logout),
    ("Repeated pagination link rejected", Cycle),
    ("Deployment monitoring reads fresh status", Monitor),
    ("Read-only operator workflow and token fallback", RoadmapTests.ReadOnlyWorkflow),
    ("Deployment monitoring honors cancellation", RoadmapTests.DeploymentCancellation)
};
int failed = 0;
foreach (var test in tests)
{
    try { await test.Run(); Console.WriteLine($"PASS {test.Name}"); }
    catch (Exception e) { failed++; Console.WriteLine($"FAIL {test.Name}: {e.Message}"); }
}
Console.WriteLine($"{tests.Length - failed}/{tests.Length} checks passed.");
return failed == 0 ? 0 : 1;

static void Check(bool condition, string message)
{
    if (!condition) throw new Exception(message);
}
static async Task Throws<T>(Func<Task> action) where T : Exception
{
    try { await action(); } catch (T) { return; }
    throw new Exception($"Expected {typeof(T).Name}");
}
static async Task<BlueCatClient> Connect(Mock handler)
{
    var client = new BlueCatClient(new Uri("https://bam.example.test"), handler);
    handler.Add("{\"basicAuthenticationCredentials\":\"dXNlcjp0b2tlbg==\"}", HttpStatusCode.Created);
    await client.ConnectAsync("user", "synthetic-password");
    Check(handler.Requests[0].Auth is null, "Login should not contain existing auth");
    return client;
}
static async Task Pagination()
{
    var h = new Mock(); using var c = await Connect(h);
    h.Add("""{"data":[{"id":1,"type":"HostRecord"}],"_links":{"next":{"href":"/api/v2/zones/5/resourceRecords?offset=1&limit=1"}}}""");
    h.Add("""{"data":[{"id":2,"type":"TXTRecord"}]}""");
    var records = await c.GetRecordsAsync(5);
    Check(records.Select(r => r.Id).SequenceEqual(new long[] { 1, 2 }), "Lost page");
    Check(h.Requests[1].Auth == "Basic dXNlcjp0b2tlbg==", "Missing auth");
    Check(h.Requests[2].Url.Contains("offset=1"), "Did not follow next");
}
static async Task CrossOrigin()
{
    var h = new Mock(); using var c = await Connect(h);
    h.Add("""{"data":[],"_links":{"next":{"href":"https://other.example.test/api/v2/records"}}}""");
    await Throws<InvalidOperationException>(async () => { await c.GetRecordsAsync(5); });
    Check(h.Requests.Count == 2, "Cross-origin request was sent");
}
static async Task Create()
{
    var h = new Mock(); using var c = await Connect(h);
    h.Add("""{"id":42,"type":"HostRecord"}""", HttpStatusCode.Created);
    var result = await c.CreateRecordAsync(5, new(DnsKind.A, "test", "192.0.2.10", 0, true), "CHG123");
    var req = h.Requests[1];
    using var d = JsonDocument.Parse(req.Body!);
    Check(result.GetProperty("id").GetInt32() == 42 && req.Method == "POST", "Create failed");
    Check(d.RootElement.GetProperty("ttl").GetInt32() == 0, "TTL zero lost");
    Check(d.RootElement.GetProperty("addresses")[0].GetProperty("address").GetString() == "192.0.2.10", "Wrong address");
    Check(req.Comment == "CHG123" && req.Reverse == "true", "Missing change headers");
}
static async Task ValidateRecords()
{
    var h = new Mock(); using var c = await Connect(h);
    await Throws<ArgumentException>(() => c.CreateRecordAsync(5, new(DnsKind.MX, "mail", "65536 target.example"), "CHG"));
    await Throws<ArgumentException>(() => c.CreateRecordAsync(5, new(DnsKind.SRV, "service", "1 2 target"), "CHG"));
    Check(h.Requests.Count == 1, "Invalid record reached server");
    h.Add("""{"id":2}""");
    await c.CreateRecordAsync(5, new(DnsKind.SRV, "_https._tcp", "10 20 443 target.example"), "CHG");
    using var d = JsonDocument.Parse(h.Requests[1].Body!);
    Check(d.RootElement.GetProperty("port").GetInt32() == 443, "Wrong SRV port");
}
static async Task Confirm()
{
    var h = new Mock(); using var c = await Connect(h);
    await Throws<InvalidOperationException>(() => c.QuickDeployZoneAsync(5, false));
    Check(h.Requests.Count == 1, "Unconfirmed deployment sent");
}
static async Task Availability()
{
    var h = new Mock(); using var c = await Connect(h);
    h.Add("""{"data":[{"address":"192.0.2.2"},{"address":"192.0.2.3"}]}""");
    var rows = await c.GetAvailableAddressesAsync(AddressScope.Network, 10, 1);
    Check(rows.Count == 1 && h.Requests[1].Method == "GET" && h.Requests[1].Url.Contains("/networks/10/availableAddresses?limit=1"), "Incorrect availability query");
}
static async Task Failure()
{
    var h = new Mock(); using var c = await Connect(h);
    h.Add("""{"message":"synthetic-token"}""", HttpStatusCode.Unauthorized);
    try { await c.GetRecordAsync(1); throw new Exception("Expected failure"); }
    catch (BlueCatApiException e) { Check(e.StatusCode == HttpStatusCode.Unauthorized && !e.Message.Contains("synthetic-token"), "Sensitive server response leaked"); }
}
static async Task Csv()
{
    var csv = BulkDnsCsv.Export(new[] { new BulkDnsRow(BulkAction.Add, "host.example.", 300, "TXT", "a,b\"c", "CHG") });
    Check(csv == "add,host.example.,300,TXT,\"a,b\"\"c\",CHG\r\n", "CSV escaped incorrectly");
    await Throws<ArgumentException>(() => Task.FromResult(BulkDnsCsv.Export(new[] { new BulkDnsRow(BulkAction.Delete, "host.example.", 300, "A", "*") })));
}
static async Task Logout()
{
    var h = new Mock(); using var c = await Connect(h); h.Add("", HttpStatusCode.NoContent);
    await c.DisconnectAsync(); Check(!c.IsConnected, "Logout did not clear auth");
    await Throws<InvalidOperationException>(() => c.GetRecordAsync(5));
}
static async Task Cycle()
{
    var h = new Mock(); using var c = await Connect(h);
    h.Add("""{"data":[],"_links":{"next":{"href":"/api/v2/zones/5/resourceRecords?limit=100"}}}""");
    await Throws<InvalidOperationException>(async () => { await c.GetRecordsAsync(5); });
}

static async Task Monitor()
{
    var handler = new Mock();
    using var client = await Connect(handler);
    handler.Add("""{"id":42,"state":"QUEUED"}""");
    handler.Add("""{"id":42,"state":"COMPLETED","status":"DONE"}""");
    var result = await client.WaitForDeploymentAsync(42,
        value => value.GetProperty("state").GetString() == "COMPLETED",
        TimeSpan.FromMilliseconds(1), TimeSpan.FromSeconds(5));
    Check(result.GetProperty("status").GetString() == "DONE", "Stale deployment status");
    Check(handler.Requests.Skip(1).All(r => r.Method == "GET" && r.Url.EndsWith("/deployments/42")), "Wrong status endpoint");
}
sealed record Request(string Method, string Url, string? Body, string? Auth, string? Comment, string? Reverse);
sealed class Mock : HttpMessageHandler
{
    readonly Queue<(string Body,HttpStatusCode Status)> responses = new();
    public List<Request> Requests { get; } = [];
    public void Add(string body, HttpStatusCode status = HttpStatusCode.OK) => responses.Enqueue((body,status));
    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        string? Header(string name) => request.Headers.TryGetValues(name, out var values) ? values.FirstOrDefault() : null;
        Requests.Add(new(request.Method.Method, request.RequestUri!.AbsoluteUri,
            request.Content is null ? null : await request.Content.ReadAsStringAsync(cancellationToken),
            request.Headers.Authorization?.ToString(), Header("x-bcn-change-control-comment"), Header("x-bcn-create-reverse-record")));
        var response = responses.Dequeue();
        return new(response.Status) { Content = new StringContent(response.Body, Encoding.UTF8, "application/hal+json") };
    }
}
