using System.Diagnostics;
using System.Text.Json;

namespace BlueCat.Sdk;

public sealed partial class BlueCatClient
{
    /// <summary>Request metadata only. Does not include URLs, credentials or payloads.</summary>
    public static readonly ActivitySource Diagnostics = new("BlueCat.Sdk");

    public Task<JsonElement> GetZoneAsync(long zone, CancellationToken ct = default) =>
        GetAsync($"zones/{Id(zone)}", ct);

    public Task<JsonElement> GetNetworkAsync(long network, CancellationToken ct = default) =>
        GetAsync($"networks/{Id(network)}", ct);

    public Task<JsonElement> GetBlockAsync(long block, CancellationToken ct = default) =>
        GetAsync($"blocks/{Id(block)}", ct);

    public Task<IReadOnlyList<Resource>> GetDeploymentAddedResourcesAsync(long deployment, CancellationToken ct = default) =>
        ListAsync($"deployments/{Id(deployment)}/addedResources", ct: ct);

    public Task<IReadOnlyList<Resource>> GetDeploymentUpdatedResourcesAsync(long deployment, CancellationToken ct = default) =>
        ListAsync($"deployments/{Id(deployment)}/updatedResources", ct: ct);
}
