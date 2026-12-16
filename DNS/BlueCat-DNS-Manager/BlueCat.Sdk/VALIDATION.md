# SDK validation

Install .NET 10, then run these commands from the BlueCat.Sdk directory:

```sh
dotnet build tests/BlueCat.Sdk.Tests -c Release
dotnet run --project tests/BlueCat.Sdk.Tests -c Release --no-build
```

CI runs the same offline checks without BAM credentials.

| Capability | Validation |
| --- | --- |
| Authentication | Mocked session creation, Basic authorization and logout. See the BlueCat 25.1 Basic authentication guide linked in FEATURE-MATRIX.md. |
| DNS | Zone detail and existing record CRUD. Mock checks cover selected create payloads. Extended PUT payloads still require instance-specific validation. |
| IPAM | Block and network detail, inventory, and read-only address availability. No allocations are performed by tests. |
| Dependencies | Existing dependentRecords API. Confirm supported record types on the target appliance. |
| Bulk | Offline CSV generation and validation. Native submission remains deferred pending its exact OpenAPI schema. |
| Deployments | Offline QUEUED-to-COMPLETED polling test. Added and updated resources can be read by deployment ID. Confirm relation availability for each deployment type. |
| Data integrity | Existing Data Checker issue retrieval and guarded record replacement. |
| Diagnostics | Subscribe to the BlueCat.Sdk ActivitySource to collect method, HTTP status and elapsed time. SDK activities omit URLs, query values, credentials and bodies. |

The public 25.1 guide is a baseline. Validate the exact contracts using the
25.1.3 appliance's /api/docs OpenAPI export and a nonproduction environment
before enabling write operations. See FEATURE-MATRIX.md for the acceptance checklist.
