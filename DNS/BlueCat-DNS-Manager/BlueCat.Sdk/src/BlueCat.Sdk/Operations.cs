using System.Net;
using System.Text.Json;

namespace BlueCat.Sdk;

public sealed partial class BlueCatClient
{
    public Task<IReadOnlyList<Resource>> GetConfigurationsAsync(CancellationToken ct = default) => ListAsync("configurations", ct: ct);
    public Task<IReadOnlyList<Resource>> GetViewsAsync(long config, CancellationToken ct = default) => ListAsync($"configurations/{Id(config)}/views", ct: ct);
    public Task<IReadOnlyList<Resource>> GetZonesAsync(long view, CancellationToken ct = default) => ListAsync($"views/{Id(view)}/zones", ct: ct);
    public Task<IReadOnlyList<Resource>> GetSubZonesAsync(long zone, CancellationToken ct = default) => ListAsync($"zones/{Id(zone)}/zones", ct: ct);
    public Task<IReadOnlyList<Resource>> GetRecordsAsync(long zone, string? filter = null, CancellationToken ct = default) => ListAsync($"zones/{Id(zone)}/resourceRecords", filter, ct: ct);
    public Task<IReadOnlyList<Resource>> FindZonesAsync(string filter, CancellationToken ct = default) => ListAsync("zones", filter, ct: ct);
    public Task<JsonElement> GetRecordAsync(long record, CancellationToken ct = default) => GetAsync($"resourceRecords/{Id(record)}", ct);
    public Task<IReadOnlyList<Resource>> GetRecordAddressesAsync(long record, CancellationToken ct = default) => ListAsync($"resourceRecords/{Id(record)}/addresses", ct: ct);
    public Task<IReadOnlyList<Resource>> GetServersAsync(long config, CancellationToken ct = default) => ListAsync($"configurations/{Id(config)}/servers", ct: ct);
    public Task<JsonElement> GetCurrentSessionAsync(CancellationToken ct = default) => GetAsync("sessions/current", ct);

    public Task<JsonElement> CreateRecordAsync(long zone, DnsRecordInput input, string changeComment, CancellationToken ct = default)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(changeComment);
        return SendAsync(HttpMethod.Post, $"zones/{Id(zone)}/resourceRecords", input.Payload(), changeComment,
            input.ReverseRecord, ct);
    }

    /// <summary>Explicit full DNS data replacement; refuses a record type conversion. Check the target schema before use.</summary>
    public async Task<JsonElement> ReplaceRecordAsync(long record, DnsRecordInput input, string changeComment, CancellationToken ct = default)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(changeComment);
        var payload = input.Payload(update: true);
        var current = await GetRecordAsync(record, ct);
        if (current.GetProperty("type").GetString() != input.ApiType)
            throw new InvalidOperationException("Record type conversion is not supported.");
        // Do not use a generic PUT for every extended property or multi-address record:
        // fail closed rather than silently discard multiple addresses.
        if (input.Kind is DnsKind.A or DnsKind.AAAA)
        {
            var addresses = await GetRecordAddressesAsync(record, ct);
            if (addresses.Count > 1) throw new InvalidOperationException("Multi-address replacement requires a version-specific payload.");
        }
        return await SendAsync(HttpMethod.Put, $"resourceRecords/{Id(record)}", payload, changeComment, ct: ct);
    }

    public Task<JsonElement> DeleteRecordAsync(long record, string changeComment, CancellationToken ct = default)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(changeComment);
        return SendAsync(HttpMethod.Delete, $"resourceRecords/{Id(record)}", comment: changeComment, ct: ct);
    }

    // Reads are separate from mutation; never automatically quick-deploy after deleting a record.
    public async Task<JsonElement> SelectiveDeployAsync(long record, DeploymentScope scope = DeploymentScope.Specific,
        CancellationToken ct = default)
    {
        var resource = await GetRecordAsync(record, ct);
        var mode = scope switch
        {
            DeploymentScope.Specific => "specific", DeploymentScope.Related => "related",
            _ => throw new ArgumentOutOfRangeException(nameof(scope))
        };
        return await SendAsync(HttpMethod.Post, "deployments", new
        {
            resources = new[] { resource },
            properties = new { scope = mode, batchMode = "disabled", continueOnFailure = false }
        }, ct: ct);
    }

    public Task<JsonElement> QuickDeployZoneAsync(long zone, bool confirmAllPendingZoneChanges, CancellationToken ct = default)
    {
        if (!confirmAllPendingZoneChanges) throw new InvalidOperationException("Confirm deployment of ALL pending changes in this zone.");
        return SendAsync(HttpMethod.Post, $"zones/{Id(zone)}/deployments", new Dictionary<string, object>(), ct: ct);
    }

    public Task<JsonElement> DeployServerAsync(long server, string service, bool confirmServerDeployment, CancellationToken ct = default)
    {
        if (!confirmServerDeployment) throw new InvalidOperationException("Confirm server-wide deployment.");
        if (service is not ("dns" or "dhcp" or "dhcpv6" or "tftp")) throw new ArgumentException("Unsupported service.");
        return SendAsync(HttpMethod.Post, $"servers/{Id(server)}/deployments", new { service }, ct: ct);
    }

    public Task<JsonElement> GetDeploymentAsync(long deployment, CancellationToken ct = default) => GetAsync($"deployments/{Id(deployment)}", ct);
    public Task<IReadOnlyList<Resource>> GetDeploymentsAsync(string? filter = null, CancellationToken ct = default) => ListAsync("deployments", filter, ct: ct);
    public Task<IReadOnlyList<Resource>> GetEventsAsync(string? filter = null, CancellationToken ct = default) => ListAsync("events", filter, ct: ct);
    public Task<JsonElement> GetEventAsync(long id, CancellationToken ct = default) => GetAsync($"events/{Id(id)}", ct);

    /// <summary>Poll with caller-provided terminal-state predicate; avoids assuming BAM version-specific status enums.</summary>
    public async Task<JsonElement> WaitForDeploymentAsync(long deployment, Func<JsonElement, bool> isTerminal,
        TimeSpan interval, TimeSpan timeout, CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(isTerminal);
        if (interval <= TimeSpan.Zero || timeout <= TimeSpan.Zero) throw new ArgumentOutOfRangeException(nameof(interval));
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(ct);
        deadline.CancelAfter(timeout);
        while (true)
        {
            var status = await GetDeploymentAsync(deployment, deadline.Token);
            if (isTerminal(status)) return status;
            await Task.Delay(interval, deadline.Token);
        }
    }

    // New, documented read-only operations.
    public Task<IReadOnlyList<Resource>> GetDependentRecordsAsync(long record, CancellationToken ct = default) => ListAsync($"resourceRecords/{Id(record)}/dependentRecords", ct: ct);
    public Task<IReadOnlyList<Resource>> GetNetworksAsync(long block, CancellationToken ct = default) => ListAsync($"blocks/{Id(block)}/networks", ct: ct);
    public Task<IReadOnlyList<Resource>> GetBlocksAsync(AddressScope scope, long parent, CancellationToken ct = default)
    {
        if (scope == AddressScope.Network) throw new ArgumentException("A network is not a block container.");
        return ListAsync($"{Scope(scope)}/{Id(parent)}/blocks", ct: ct);
    }

    public Task<IReadOnlyList<Resource>> FindAddressAsync(string address, CancellationToken ct = default)
    {
        if (!IPAddress.TryParse(address, out var ip)) throw new ArgumentException("Invalid IP address.");
        return ListAsync("addresses", $"address:'{ip}'", ct: ct);
    }

    public Task<IReadOnlyList<Resource>> GetNetworkAddressesAsync(long network, CancellationToken ct = default) =>
        ListAsync($"networks/{Id(network)}/addresses", ct: ct);

    // Availability is not a reservation. Return raw JSON because availability entries need not have IDs.
    public async Task<IReadOnlyList<JsonElement>> GetAvailableAddressesAsync(AddressScope scope, long parent, int count = 10, CancellationToken ct = default)
    {
        if (count is < 1 or > 1000) throw new ArgumentOutOfRangeException(nameof(count));
        List<JsonElement> result = [];
        await foreach (var row in EnumerateAsync($"{Scope(scope)}/{Id(parent)}/availableAddresses", pageSize: count, ct: ct))
        {
            result.Add(row);
            if (result.Count == count) break;
        }
        return result;
    }

    public Task<IReadOnlyList<Resource>> GetDataCheckerIssuesAsync(string? filter = null, CancellationToken ct = default) => ListAsync("issues", filter, ct: ct);
    public Task<JsonElement> GetDataCheckerIssueAsync(long issue, CancellationToken ct = default) => GetAsync($"issues/{Id(issue)}", ct);
}
