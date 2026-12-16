# API review and integration plan

Public API documentation for Integrity 25.1.0, compared with the NCSTA GUI
and module on main. The public guide is a companion to the BAM-hosted
OpenAPI document. No assumption is made that 26 endpoints are present.

| Capability | SDK method / feature | Evidence / gate |
|---|---|---|
| Collection pagination | EnumerateAsync, ListAsync | Pagination guide, follows HAL next |
| DNS dependencies | GetDependentRecordsAsync | What's New 25.1 extends MX/SRV/HTTPS/SVCB |
| Exact IP lookup | FindAddressAsync | v1 migration guide |
| Next available IP | GetAvailableAddressesAsync | v1 migration guide; no reservation |
| IPAM block/network and address inventory | GetBlocksAsync, GetNetworksAsync, GetNetworkAddressesAsync | v1 migration guide |
| Data checker | GetDataCheckerIssuesAsync, GetDataCheckerIssueAsync | What's New 25.1 |
| Bulk import | BulkDnsCsv.Export | Native CSV reference; no direct POST yet |
| Deployment monitor | WaitForDeploymentAsync | Existing deployment endpoint; predicate must match instance schema |
| Server deployment | DeployServerAsync | Existing backend module, previously not exposed in GUI |
| Direct native bulk POST | Deferred | Confirm exact schema for zones/{id}/bulkUpdates and views/{id}/bulkUpdates |
| Pending deployments / cancellation | Deferred | Verify Integrity v26 OpenAPI, permissions and semantics before development |

## Sources

- [REST API introduction and OpenAPI access](https://docs.bluecatnetworks.com/r/Address-Manager-RESTful-v2-API-Guide/Introduction/25.1.0)
- [Basic authentication](https://docs.bluecatnetworks.com/r/Address-Manager-RESTful-v2-API-Guide/Basic-authentication/25.1.0)
- [Pagination](https://docs.bluecatnetworks.com/r/Address-Manager-RESTful-v2-API-Guide/Pagination/25.1.0)
- [v25.1 API changes](https://docs.bluecatnetworks.com/r/Address-Manager-RESTful-v2-API-Guide/What-s-New-in-v25.1.0/25.1.0)
- [v1 to v2 migration mapping](https://docs.bluecatnetworks.com/r/Address-Manager-RESTful-v2-API-Guide/v1-REST-API-to-RESTful-v2-API-migration-guide/25.1.0)
- [Bulk DNS CSV reference](https://docs.bluecatnetworks.com/r/Address-Manager-Administration-Guide/Reference-Bulk-DNS-update-CSV-file/25.1.0)
- [Existing project](https://github.com/NCSTA/NCSTA/tree/main/DNS/BlueCat-DNS-Manager)

## Acceptance checklist

1. Build and run offline test suite; add CI on an approved runner.
2. Obtain the version-specific OpenAPI JSON via BAM's Swagger interface,
   without exporting credentials or real production records.
3. Verify TLS trust and restricted users; session logout and expiration.
4. Read configurations/views/zones; use a collection with over 100 entries
   and verify no duplicates or omissions for a stable snapshot.
5. Validate DNS read and dependency operations in two separate views.
6. Use a dedicated nonproduction zone to test all record types, zero TTL,
   PTR settings, change comments, extended fields, and type mismatch rejection.
7. Confirm record create/update is distinct from deploying the change.
8. Test selective deployment only where a valid test DNS role is configured.
9. Review zone-wide quick and server-wide confirmation; test only when
   all pending changes in that scope are known and approved.
10. Compare IPAM available-address results with BAM without allocating.
11. Verify data-checker visibility via read-only account.
12. Validate CSV in BAM's review interface without applying changes.
13. Check actual status enum/terminal states before using deployment polling.
14. Add a WPF frontend only after API contract and tests have passed.

## Proposed repository integration

Add this directory under DNS/BlueCat-DNS-Manager/sdk/ on a dedicated branch.
Leave current PowerShell scripts and operator guides unaffected until the SDK
has passed the acceptance gates. No production environment changes are
required to build the preview.
