# Patch Info

`Get-PatchInfo` answers one question: a server was reported as unable to patch, so is something actually wrong with it? It compares the KBs SCCM downloaded to `ccmcache` with what is installed, checks the usual causes, and gives one verdict with a suggested next step.

The command is read-only. It never clears flags, restarts services or repairs anything. The one time it writes to a server is with `-CbsDetail`, which may unpack compressed CBS logs to a temporary folder and removes it afterwards. Everything is read from the server itself, so neither side needs internet access.

## Usage

```powershell
Import-Module .\PatchInfo\PatchInfo.psd1

Get-PatchInfo -ServerName server.domain.com
Get-PatchInfo -ServerName dc01.domain.com -Credential (Get-Credential)
Get-Content .\servers.txt | Get-PatchInfo -View Summary
Get-PatchInfo server.domain.com -KB KB5031364
Get-PatchInfo server1, server2 -View Update | Export-Csv .\updates.csv -NoTypeInformation
```

| Parameter | Purpose |
|---|---|
| `-ServerName` | One or more servers, also from the pipeline. Defaults to this computer |
| `-Credential` | Alternate account, for example for domain controllers |
| `-Days` | How far back to look. Default 30 |
| `-KB` | Report on specific KBs, whether or not they are in `ccmcache` |
| `-View` | `Report` (default), `Summary` (one row per server), `Update` (one row per KB), `LogError` |
| `-CheckComponentStore` | Also ask DISM whether the component store is flagged as corrupt |
| `-CbsDetail` | Also show the full CBS.log errors from 45 minutes before to 15 minutes after each failure, including compressed logs |
| `-ThrottleLimit` | Servers queried at the same time. Default 32 |

To call it by name from any session on the management VDI, copy the module once from an elevated prompt:

```powershell
Copy-Item .\PatchInfo "$env:ProgramFiles\WindowsPowerShell\Modules\PatchInfo" -Recurse
```

## Example

```text
====================================================================================================
 server.domain.com                                                                     PATCH FAILED
 1 update(s) failed to install
====================================================================================================
 Likely cause
  1. Servicing looks stuck since 2026-11-20 02:01; later updates probably fail because of it
  2. SCCM has no usable maintenance window, so it will not install updates by itself

 OS         Microsoft Windows Server 2025 Datacenter (26100.33822)
 Last boot  2026-11-20 21:32 (30 days ago)    C: free  70.7 GB
 Last CU    none fully installed; 26100.33822 is install pending
 SCCM       client 5.00.9152.1006    last scan 2026-12-21 17:15
 Window     none usable

-- FINDINGS ----------------------------------------------------------------------------------------
  [FAIL] pending.xml from 2026-11-20 02:01 survived the last boot, and Windows servicing is asking
         for another reboot
         -> Reboot once, then run this again. If pending.xml is still there, repair servicing before
            patching; do not just delete the file.

  [FAIL] KB5000001 failed to install 0x8000ffff - System log 2026-12-17 22:22: E_UNEXPECTED:
         unexpected failure
         -> Use -CbsDetail to see the first error in CBS.log around the failure.

-- UPDATES (last 30 days; logs searched from 2026-11-19) -------------------------------------------
  KB         Type        Status         Cached      Evidence
  KB5000001  .NET        Failed         2026-12-08  0x8000ffff System log 2026-12-17 22:22:
                                                    E_UNEXPECTED: unexpected failure
  KB5000002  Windows CU  NotProcessed   2026-12-10  0x80240035 Skipped 2026-12-17 22:22 after
                                                    KB5000001 failed in the same run
```

The full report also lists the reboot flags, the CBS.log lines closest to the failure and other recent log errors. The verdict and the FAIL/WARN tags are colored when the report goes straight to the console. Output that is piped, assigned or redirected stays plain text. Set the environment variable `NO_COLOR` to switch color off completely, for example when a whole script is redirected to a file.

## Verdicts

| Verdict | Meaning |
|---|---|
| `Healthy` | No patching problem found |
| `StaleRebootFlag` | Only the SCCM client thinks a reboot is pending |
| `SccmIssue` | SCCM client is missing, stopped, not scanning, not downloading, stuck in provisioning mode, or has a policy problem |
| `OutOfDate` | No failure logged, but no Windows cumulative update was installed for more than 40 days |
| `RebootRequired` | Windows itself is waiting for a reboot |
| `UpdatesMissing` | Updates are not installed yet, but no failure was logged. The Evidence column says what each one is waiting for |
| `PatchFailed` | One or more updates failed to install |
| `ServerFault` | Low disk or boot partition space, disabled service, corrupt component store or stuck servicing |
| `Review` | No failure found, but something could not be confirmed |
| `Incomplete` | Key checks could not run, usually because of permissions |
| `Unreachable` | Could not connect |

## Where the information comes from

| Question | Source |
|---|---|
| What did SCCM download? | KB numbers in the file names under `ccmcache` |
| What is installed? | `Win32_QuickFixEngineering`, plus the uninstall and MSI patch registry keys for SQL Server, Office and Exchange |
| What happened to each install? | Setup and System event logs, Windows Update history |
| What does SCCM think? | `CCM_SoftwareUpdate`, `CCM_UpdateStatus`, `CCM_ServiceWindow`, `DetermineIfRebootPending` |
| Is a reboot really pending? | CBS and Windows Update registry keys, `pending.xml`, file renames, computer rename and domain join |
| Is the server falling behind? | Build and install date of the last cumulative update in the CBS registry |
| Can the update start? | Deadline, maximum run time and maintenance windows |
| Is the client able to work? | Provisioning mode, WSUS policy, `Registry.pol`, scan and content download logs |
| Did the VM go down mid-patch? | Kernel-Power event 41 within 2 hours of an install attempt |
| What went wrong? | `CBS.log`, `WUAHandler.log`, `UpdatesHandler.log`, `UpdatesDeployment.log` and related client logs |

## Good to know

- Without a catalog to compare with, `OutOfDate` is judged by age only. A server that skipped one month is caught about 40 days after its last update, not on patch day.
- Repair advice always uses a local `/Source` with `/LimitAccess`, because the servers cannot download repair files.
- SCCM normally ignores "all deployments" maintenance windows for updates once an update window exists, so only the windows that count are shown.
- Microsoft does not document the unit of the maximum run time on the client. Values of 300 or more are read as seconds, smaller ones as minutes.
- If servicing got stuck before the requested period, event and CBS logs are searched back to that day, up to 180 days.
- `NotProcessed` means Windows Update skipped the update, usually because another one failed first. Fix that one.
- A maintenance window in 2037 or later, or one with no length, is a placeholder and not counted as a window. It is only a warning if updates are outstanding.
- An older cumulative update that failed is shown as `Superseded` once a later one is installed.
- `Unverified` means no trace of an install, failure or scan was found. Often the update does not apply to that server.
- CBS.log contains harmless "failures" even on healthy servers. Known noise such as `0x800f0805` is left out. Defender definition updates are ignored too.
- Older CBS logs that Windows has compressed to `.cab` are only read with `-CbsDetail`, and cached content without a KB number in any file name is skipped. The report lists how many of each under Not checked.
- The SCCM site itself is not queried. If a server is `Healthy` here but SCCM shows it as non-compliant, the site data may be out of date.
- Times are the server's local time.

## Requirements

- Windows Server 2019, 2022 or 2025 as targets.
- Windows PowerShell 5.1 or PowerShell 7 on the management machine, Windows PowerShell 5.1 on the servers. No extra modules.
- WinRM access and local administrator rights on the servers. Domain controllers need an account with administrator rights there.
- When run locally, use an elevated prompt.

## Tests

```powershell
Invoke-Pester .\tests
```

Requires Pester 5. The tests need no SCCM client, domain or elevation.
