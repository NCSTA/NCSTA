# BlueCat DNS Manager v2 roadmap

The C# SDK and future WPF app live alongside the existing PowerShell GUI.

| Phase | Deliverable | Acceptance |
| --- | --- | --- |
| 1 | Production-quality SDK | Validate request/response contracts, session lifecycle, timeouts, permissions, and safe diagnostics. |
| 2 | Automated checks and CI/CD | Run offline checks on pull requests and Windows builds for the future WPF app. Keep publishing separate from CI. |
| 3 | Expanded REST v2 coverage | Validate DNS, IPAM, dependencies, bulk workflows, deployment reads and Data Checker against 25.1.3 Swagger. |
| 4 | C# WPF with MVVM | Start with connection, read-only navigation, and deployment ID status. Keep HTTP calls cancellable and off the UI thread. |
| 5 | PowerShell parity | Compare each operator workflow with the working GUI before adopting the WPF app. |
| 6 | New DNS and IPAM workflows | Validate permissions and scope, preview planned writes, and handle partial failures. |
| 7 | Signed enterprise package | Agree on the approved signing identity, distribution channel, upgrade behavior, and rollback procedure. |

## Validation environments

- Offline tests use a scripted HTTP handler and synthetic data. They check exact paths and payloads, model queued-to-completed deployment transitions, and can run without credentials or a deployment server.
- Lower BAM can validate real login, permissions, inventory, and safe record operations in a designated test scope. Capture sanitized responses and Swagger definitions to turn appliance differences into regression fixtures.
- Successful deployment to DNS/DHCP servers requires an environment with configured deployment roles. Use offline tests for monitoring and errors until such an environment is available. Production BAM is outside the validation scope.
