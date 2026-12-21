# BlueCat.Sdk — 0.1.0-preview.1

Unofficial C# client for BlueCat Address Manager RESTful v2. Designed as a
reusable replacement for the API layer of NCSTA's BlueCat DNS Manager,
not as a replacement for its existing WPF application. No external NuGet
dependencies, no local database, no credentials in configuration files.
Targets .NET 10.

**Preview, not production-certified.** The mock test suite is provided but
was not compiled or run in the authoring environment (no .NET SDK installed).
No live BAM calls were made. Review and validate in development BAM first.

## Build and run the offline checks

Install the .NET 10 SDK, then from this directory:

```powershell
dotnet build src/BlueCat.Sdk/BlueCat.Sdk.csproj
dotnet run --project tests/BlueCat.Sdk.Tests/BlueCat.Sdk.Tests.csproj
dotnet pack src/BlueCat.Sdk/BlueCat.Sdk.csproj -c Release -o artifacts
```

The checks use an in-memory HTTP handler, require no BAM credentials or network,
and exit nonzero on failure. Run them in CI before deploying.

## Example (.NET 10)

```csharp
using BlueCat.Sdk;
using var bam = new BlueCatClient(new Uri("https://bam.example.com"));
// Obtain these values from an approved interactive credential prompt.
await bam.ConnectAsync(username, password);
try
{
    var configurations = await bam.GetConfigurationsAsync();
    var views = await bam.GetViewsAsync(configurations[0].Id);
    var zones = await bam.GetZonesAsync(views[0].Id);
    var records = await bam.GetRecordsAsync(zones[0].Id);
    // Verify scope and chosen record before using any mutation.
    var dependents = await bam.GetDependentRecordsAsync(records[0].Id);
    var address = await bam.FindAddressAsync("192.0.2.10");
}
finally
{
    await bam.DisconnectAsync();
}
```

One client per BAM user/session; don't overlap login, logout or disposal with
other operations. Dispose clears local credentials; explicitly disconnect to
close the remote session. Normal certificate and hostname validation is
mandatory; install your enterprise CA in the OS trust store. Never store or
log tokens, passwords or raw response bodies.

## Existing application parity

| Capability | SDK |
|---|---|
| Basic API token login/logout | Yes |
| Configurations, views, zones and subzones | Yes, async/paginated |
| Record list, fetch, addresses | Yes |
| Create A, CNAME, MX, TXT, SRV, Generic | Yes, preview |
| Modify DNS record | Explicit replacement of supported fields; preview |
| Delete specific record | Yes; no automatic deployment |
| Selective/zone/server deployment | Yes; broad actions require explicit bool |
| Deployment ID status, deployment history, events | Yes |
| Task/change comment and optional PTR creation | Yes |
| JSONL UI logging | Caller-owned; not added to library |

## New functionality

- HAL pagination with configurable page size, repeated-link/origin guard,
  cancellation and a streaming enumerator for large collections.
- Lazy zone selection via asynchronous child lookups rather than mandatory
  recursive discovery; UI can implement bounded parallel reads if needed.
- IPv6 host record input and stronger numeric/address validation.
- DNS dependency lookup (CNAME and other linked resource records).
- IPAM blocks, networks, network addresses and exact IP search.
- Available-address read-only lookup. **Results are not reservations.**
- Data Checker issue retrieval (25.1+).
- Deployment polling with caller-selected terminal statuses and deadline.
  Submission is distinct from successful deployment.
- Offline preparation of BAM bulk DNS CSV, with absolute names, quoting and
  IP/MX/SRV checks. Review before using BAM's bulk-update interface.
- Independent per-user session instances; no process-global TLS bypass.

## Deliberate limitations / production acceptance gates

* Target version: documentation baseline 25.1.0, expected environment 25.1.3.
  Existing API behavior was taken from the current PowerShell module as a
  compatibility reference. This does not establish compatibility with every
  version from 9.5 onwards. Export the target BAM's OpenAPI schema at
  `https://BAM/api/docs` and validate all payloads and enums.
* This SDK uses explicit record payloads; BAM PUT may require fields that
  differ across releases. Verify alias, MX, SRV, Generic, apex, PTR, IPv6,
  TTL zero, inherited TTL and extended metadata against a test zone.
  Replacement rejects multi-address host records and type conversions.
  For other record metadata, validate preservation before enabling updates.
* Native bulk update endpoints exist in 25.1 but request schemas aren't
  fully specified in the public companion guide. CSV is prepared offline;
  native POST submission is deferred until the instance OpenAPI contract is
  available. CSV validation is intentionally partial (not an RFC DNS parser).
* Data-checker and extended dependent record support is version/permission
  dependent. No silent fallback on 403/404. No automatic availability allocation.
* No automatically retried writes. On ambiguous timeout, reconcile against
  BAM before retrying. No generic mutation or server cancellation method.
* No authoritative pending record queue, deployment cancellation, scheduled
  deployment, cross-record atomic transaction, or automatic rollback.
* SDK errors expose method/status/path, not arbitrary response bodies; callers
  may correlate with BAM diagnostics logs. Audit at application boundary.
* The SDK does not treat HTTP submission as deployed; status polling requires
  a release-specific terminal-state predicate.
* Existing PowerShell 5.1 cannot load this net10 assembly in-process.
  A compatible .NET host is needed; legacy integration would need a CLI bridge
  or a separately tested multi-target build.

See FEATURE-MATRIX.md for API research and next actions.
