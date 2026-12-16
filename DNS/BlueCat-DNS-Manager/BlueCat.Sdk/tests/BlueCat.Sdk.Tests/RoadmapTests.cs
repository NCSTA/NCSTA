using System.Net;
using System.Text.Json;
using BlueCat.Sdk;

internal static class RoadmapTests
{
    public static async Task ReadOnlyWorkflow()
    {
        var handler = new Mock();
        using var client = new BlueCatClient(new Uri("https://bam.example.test"), handler);
        handler.Add("""{"apiToken":"fixture-token"}""", HttpStatusCode.Created);
        await client.ConnectAsync("fixture-user", "fixture-password");
        handler.Add("""{"data":[{"id":5,"type":"Zone","name":"example.test"}]}""");
        handler.Add("""{"data":[{"id":6,"type":"AliasRecord"}]}""");
        handler.Add("""{"id":7,"type":"IP4Network"}""");
        handler.Add("""{"data":[{"id":8,"type":"HostRecord"}]}""");
        handler.Add("""{"id":9,"type":"DataCheckerIssue"}""");

        Require((await client.GetZonesAsync(4)).Single().Id == 5, "Zone inventory");
        Require((await client.GetDependentRecordsAsync(10)).Single().Id == 6, "Dependent record");
        Require((await client.GetNetworkAsync(7)).GetProperty("id").GetInt64() == 7, "IPAM detail");
        Require((await client.GetDeploymentAddedResourcesAsync(11)).Single().Id == 8, "Deployment resources");
        Require((await client.GetDataCheckerIssueAsync(9)).GetProperty("id").GetInt64() == 9, "Data Checker issue");

        string[] expected = [
            "/api/v2/views/4/zones",
            "/api/v2/resourceRecords/10/dependentRecords",
            "/api/v2/networks/7",
            "/api/v2/deployments/11/addedResources",
            "/api/v2/issues/9"
        ];
        var requests = handler.Requests.Skip(1).ToArray();
        Require(requests.Select(r => new Uri(r.Url).AbsolutePath).SequenceEqual(expected), "Read endpoint paths");
        Require(requests.All(r => r.Method == "GET" && r.Body is null), "Read-only workload");
        string expectedAuth = "Basic " + Convert.ToBase64String("fixture-user:fixture-token"u8);
        Require(requests.All(r => r.Auth == expectedAuth), "API token fallback");
    }

    public static async Task DeploymentCancellation()
    {
        var handler = new Mock();
        using var client = new BlueCatClient(new Uri("https://bam.example.test"), handler);
        handler.Add("""{"apiToken":"fixture-token"}""", HttpStatusCode.Created);
        await client.ConnectAsync("fixture-user", "fixture-password");
        using var stop = new CancellationTokenSource();
        handler.Add("""{"id":42,"state":"QUEUED"}""");
        try
        {
            await client.WaitForDeploymentAsync(42, _ =>
            {
                stop.Cancel();
                return false;
            }, TimeSpan.FromSeconds(1), TimeSpan.FromSeconds(10), stop.Token);
            throw new InvalidOperationException("Polling ignored cancellation.");
        }
        catch (OperationCanceledException)
        {
            Require(handler.Requests.Count == 2, "Polling issued a request after cancellation");
        }
    }

    private static void Require(bool condition, string check)
    {
        if (!condition) throw new InvalidOperationException(check);
    }
}
