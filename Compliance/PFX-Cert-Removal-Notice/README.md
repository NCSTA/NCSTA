# PFX Certificate File Removal Notice

## Use Case

The monthly SCCM scan finds software certificate installation files (`.pfx` and `.p12`) on Windows servers. The DISA Windows Server STIG, which CMS requires, says these files must be removed unless an application on the server needs them.

This project turns the SCCM export into one clear, Outlook-safe HTML email per server owner. Each email:

- groups all of that owner's servers and files, so an owner or distro gets one email instead of one per server
- names the STIG rule that applies to each server's OS
- gives the owner exactly three choices for each file (A remove, B keep because it is needed, C not sure)
- states that our team will not delete the files and asks for a reply within 14 days
- attaches a CSV of the owner's files, with blank Owner Action, Application Name and Notes columns, that the owner can fill in and send back

Server owners come from the CSV for now (pulled by hand from ServiceNow). The ServiceNow CMDB API and a System Center Orchestrator runbook are planned for later. See [Roadmap](#roadmap).

## STIG Reference

The rule title is "Windows Server must have software certificate installation files removed." The rule ID depends on the OS. The script reads it from the `Caption` column:

| OS | STIG ID | Vuln ID |
|---|---|---|
| Windows Server 2025 | WN25-00-000240 | V-278008 |
| Windows Server 2022 | WN22-00-000240 | V-254261 |
| Windows Server 2019 | WN19-00-000240 | V-205852 |
| Windows Server 2016 | *to confirm* | V-224842 |
| Anything else (for example 2012 R2) | "Applicable Windows Server STIG" (a warning is logged) | |

The check says that any `*.p12` or `*.pfx` file is a finding unless a server-based application requires it. Files that use these extensions but are not certificate installation files do not have to be removed, but they must be documented with the ISSO.

TODO: confirm the Windows Server 2016 STIG ID (WN16-00-...) for V-224842 and add it to `StigMap` in `Get-PfxNoticeDefaultConfig`.

## Files

| Path | Purpose |
|---|---|
| `Send-PfxRemovalNotice.ScriptPane.ps1` | **Paste-ready file for the PowerShell ISE.** Settings block at the top, then all functions, then the run. Generated from the module; do not edit its functions by hand. |
| `modules/PfxRemovalNotice/` | The module (`.psm1` / `.psd1`). All logic lives here. |
| `build/Build-ScriptPane.ps1` | Regenerates the ScriptPane file from the module (header + functions + runner). |
| `build/ScriptPane.Header.ps1`, `build/ScriptPane.Runner.ps1` | The settings block and the run section used by the build. |
| `config/PfxRemovalNotice.config.example.psd1` | Example settings for running from the module. |
| `samples/Sample-Findings.csv` | Test input with edge cases: 3 to 26+ character file names, a 200+ character folder, a distro list, mixed OS versions, a duplicate, a blank row, a blank owner, an invalid owner, special characters and a formula-like file name. |
| `samples/Sample-LargeOwner.csv` | 150 files for one owner across 5 servers. |
| `samples/Sample-PfxRemovalEmail.html` | Rendered email for `owner01@example.com` from the sample input. Open it in a browser to preview. |
| `tests/PfxRemovalNotice.Tests.ps1` | Pester 5 tests. |

## Input

The SCCM export, saved as `.csv`, or `.xlsx` when the [ImportExcel](https://www.powershellgallery.com/packages/ImportExcel) module is installed:

```csv
Name,Domain,Server Owner Email,Caption,FilePath,FileName,ModifiedDate
SERVER_01,DOMAIN_01.example.com,owner01@example.com,Microsoft Windows Server 2022 Datacenter,C:\ProgramData\Citrix\Storefront Install\3.32.20.100\Certificates,CERT_001.pfx,10/16/2026 15:49
```

| Column | Required | Notes |
|---|---|---|
| `Name` | Yes | Server name |
| `Domain` | No | Shown under the server name |
| `Server Owner Email` | Yes | One address, or several separated by `;` or `,` (a distro list). Addresses pasted from Outlook or ServiceNow (`Smith, Bob <bob@example.com>`) also work. Rows with the same set of addresses, in any order or case, share one email. |
| `Caption` | No | OS name. Picks the STIG ID. |
| `FilePath` | Yes | Folder that holds the file |
| `FileName` | Yes | File name |
| `ModifiedDate` | No | `M/d/yyyy H:mm` from SCCM. Other common formats and Excel dates also work. Anything unreadable is shown as-is. |

Header matching ignores case, spaces and underscores, and accepts common variants (`ServerName`, `Owner Email`, `OS`, `Path`, `Last Modified`, ...). The CSV may be ANSI (Excel "CSV") or UTF-8 (Excel "CSV UTF-8"), comma or semicolon separated.

Rows are de-duplicated on server + full path + owner. The same file listed for two different owners is kept, so both owners hear about it, and a warning is logged when a server has more than one owner. Rows with a blank server name, folder, file name or owner, or an invalid owner address, are **not emailed**. They are written to `Unrouted.csv` in the run folder and the run status becomes `Warning`.

## Running It (PowerShell ISE script pane)

1. Open `Send-PfxRemovalNotice.ScriptPane.ps1`, copy all of it, and paste it into a new ISE script pane.
2. Edit the **SETTINGS** block at the top:
   ```powershell
   $PfxNoticeSettings = @{
       InputPath  = 'C:\Temp\PfxNotice\pfx_findings.csv'
       OutputRoot = 'C:\Temp\PfxNotice'
       Mode       = 'DryRun'
       SmtpServer = 'smtp.example.com'
       SmtpPort   = 25
       From       = 'windows-gpo-team@example.com'
       ...
   }
   $SmtpCredential = $null
   $ForceResend    = $false
   ```
   Paths must be full paths; the ISE has no script folder to resolve relative paths against.
3. Press **F5** with `Mode = 'DryRun'`. Nothing is emailed. Open `OutputRoot\Output\<timestamp>\`:
   - `NNN_<owner>.eml`: double-click to open it in Outlook exactly as the owner will see it, with the attachment.
   - `NNN_<owner>.html`: the email body, for a browser.
   - `NNN_<owner>.csv`: the attachment.
   - `Unrouted.csv`: rows that could not be emailed, with the reason.
   - `Summary.json`: the run summary.
4. Optional: set `TestRecipient = 'you@example.com'` and `Mode = 'Send'`. Every email goes to you, the subject starts with `[TEST]`, and a banner lists the real recipients.
5. Set `TestRecipient = ''` and `Mode = 'Send'`, then press F5 to email the owners.

### Settings

| Setting | Default | Meaning |
|---|---|---|
| `InputPath` | | Full path to the `.csv` or `.xlsx` export |
| `WorksheetName` | first sheet | `.xlsx` only |
| `OutputRoot` | | Full path. `Logs\` and `Output\` are created under it |
| `Mode` | `DryRun` | `DryRun` writes files only. `Send` emails owners |
| `TestRecipient` | blank | Send every email to this one address instead |
| `SmtpServer` / `SmtpPort` / `UseSsl` | `smtp.example.com` / `25` / `$false` | SMTP relay. TLS 1.2 is enabled when `UseSsl` is `$true` |
| `SmtpTimeoutSeconds` | `30` | Per email. If the relay cannot be reached at all, the run stops after the first failure instead of waiting out a timeout for every owner |
| `From` / `FromDisplayName` | `windows-gpo-team@example.com` / `Windows GPO Team` | Sender |
| `ReplyTo` | same as `From` | Where owner replies go |
| `Cc` / `Bcc` | none | Extra recipients on every email |
| `DelayBetweenSendsMs` | `0` | Pause between emails for relays with rate limits |
| `TeamName` / `ComplianceTeamName` | `Windows GPO Team` / `the Compliance team` | Names used in the wording |
| `ResponseDays` | `14` | Reply-by date = run date + this many days |
| `MaxRowsInBody` | `0` (all) | Cap the files listed in the body. The attachment always has every file |

`$SmtpCredential`: leave `$null` for an anonymous relay, or set `Get-Credential`. Credentials are never written to disk.

### Re-runs

After each successful send, the owner's address set is appended to `Logs\SentLog_yyyy-MM.csv`. Running again in the same month skips owners who were already emailed (a warning lists each one), so a re-run after a failure only retries the owners who did not get their email. The log is keyed on the owner, not on the file list: if you correct the CSV mid-month and an owner who was already emailed needs the new list, set `$ForceResend = $true`, which re-sends to every owner in the input, so trim the CSV to just those owners first. DryRun and TestRecipient runs never write the sent log.

## Running It From the Module

```powershell
Import-Module .\modules\PfxRemovalNotice
$settings = Import-PowerShellDataFile .\config\PfxRemovalNotice.config.psd1
$result = Invoke-PfxRemovalNotice -Config $settings -Credential $cred
$result
```

`Invoke-PfxRemovalNotice` returns a summary object:

| Field | Meaning |
|---|---|
| `Status` | `Success`, `Warning` (unrouted rows, or some emails failed) or `Failed` (no email could be sent or saved) |
| `Mode`, `TestRecipient` | How the run was configured |
| `InputRows` | Unique file rows read |
| `OwnerEmails` | Number of owner emails built |
| `Sent` / `Saved` | Emails sent (Send) or written as files (DryRun) |
| `AlreadySent` | Owners skipped because they were emailed earlier this month |
| `Unrouted` | Rows not emailed (see `Unrouted.csv`) |
| `Errors` | Emails that failed (also shown as warnings in the ISE) |
| `NotAttempted` | Owners not tried because the relay could not be reached |
| `ReplyBy`, `OutputFolder`, `LogPath` | Run details |

## Email Design

The email is written for a busy engineer who will read the first few lines and nothing else:

1. **Headline:** the action and the deadline, for example "ACTION REQUIRED BY WEDNESDAY, DECEMBER 30, 2026 / Remove 10 certificate files from 2 servers".
2. **Two sentences:** what was found, which STIG it fails, the reply-by date, and that we will not delete anything for them.
3. **Three one-click answers:** A Files removed, B Keep: an app needs them, C Not sure. Each is a `mailto:` link to `ReplyTo` that opens a pre-filled reply. The subject is tagged `PFX-RESPONSE yyyy-MM <letter>: <owner>` so replies can be sorted with an Outlook rule now and parsed later. For a mix of answers, owners fill in the Owner Action column of the attached CSV. Plain "reply with A, B or C" always works as a fallback.
4. **Files found:** a compact list grouped by server (name, OS, STIG), one line per file with its folder below.
5. **Small print:** the deletion warning, the STIG reason and the ABRJ path for C.

Layout rules:

- **Table-based layout with inline styles.** The same approach as [Server-Retirement](../../Tools/Server-Retirement/README.md).
  - A 700px MSO ghost table, so the email fits the Outlook classic reading pane.
  - Vertical gaps are spacer rows, because Outlook classic ignores `margin` on tables.
  - Every shaded cell carries a `bgcolor` attribute.
  - Colors are only `#007b86`, `#f4f4f4` and `#ffffff`, in Segoe UI.
- **Buttons** are full-width table cells with a link, which works in Outlook classic without VML and stacks cleanly on phones.
- **No file table with columns.** Outlook classic ignores `table-layout:fixed`, so long paths would push or squash columns. Long text wraps inside full-width cells instead.
- **Wrapping long text.** `<wbr>` after `\`, `_`, `-` and `.` gives browsers, Outlook on the web, new Outlook and phones clean wrap points, and it is not copied with the text. Zero-width spaces are never used because they break copy and paste.
- **No scrolling box.** `overflow:auto` boxes are ignored by Outlook classic and Gmail. Use `MaxRowsInBody` if an owner has hundreds of files. The log warns when an email is over about 100 KB.
- **The CSV attachment** is UTF-8 with BOM. Values that start with `=`, `+`, `-` or `@` are prefixed with `'` so Excel does not run them as formulas. The Full Path column is left exact.
- **Importance.** The email is marked High importance.

Research behind the layout:

- [Vulnerability Disclosure or Notification? Best Practices for Reaching Stakeholders at Scale](https://arxiv.org/html/2506.14323v2) recommends short notices with the facts needed to act, a clear way to respond, and details kept out of the opening lines.
- [You've Got Vulnerability](https://usenix.org/conference/usenixsecurity16/technical-sessions/presentation/li) found that direct notices with the specific details in the message got the most remediation.
- [Outlook Actionable Messages](https://learn.microsoft.com/en-us/outlook/actionable-messages/) (true in-email buttons) need Exchange Online and Entra ID registration, so `mailto:` buttons are used for now. ServiceNow can embed approvals in Outlook later.

## Testing

Everything is tested without a mail server or Outlook:

```powershell
Invoke-Pester .\tests -Output Detailed
```

The suite covers:

- **Import:** header variants, BOM, ANSI, `;` delimiter, de-duplication, dates.
- **STIG mapping:** each supported OS and the fallback.
- **Grouping:** owners and distro lists.
- **Email HTML:** every file listed, only the three colors, encoding, `<wbr>`, reply-by date and wording.
- **Attachment:** reply columns, exact paths and formula protection.
- **DryRun:** `.eml` headers and the attachment.
- **Error handling:** relative paths and unknown setting names are rejected.
- **Large owner:** 150 files for one owner.
- **ScriptPane file:** in sync with the module, parses cleanly, no `exit`, `$PSScriptRoot`, `Write-Host` or PowerShell 7 only syntax, and runs end to end when pasted.
- **Encoding:** every source file is ASCII.

To include real SMTP sends, start a local sink and point the tests at it:

```bash
python -m aiosmtpd -n -l 127.0.0.1:2525        # prints every message it receives
PFX_TEST_SMTP_PORT=2525 pwsh -c 'Invoke-Pester ./tests'
```

Rendering was checked in headless Chromium at desktop and phone widths. Outlook classic (Word engine) cannot run in CI. Before the first real send, open a DryRun `.eml` in Outlook classic and in Outlook on the web to confirm.

## Development

1. Edit `modules/PfxRemovalNotice/PfxRemovalNotice.psm1`. Only code between `#region BUILD:FUNCTIONS` and `#endregion BUILD:FUNCTIONS` goes into the ScriptPane file.
2. Keep it Windows PowerShell 5.1 safe and ASCII only:
   - no `?.`, `??`, ternary, `&&` or `-Parallel`
   - no `exit`, `$PSScriptRoot`, `Write-Host` or `Read-Host` in the functions
3. Run `.\build\Build-ScriptPane.ps1`.
4. Run `Invoke-Pester .\tests`. A test fails if the ScriptPane file is out of date.

## Roadmap

- **ServiceNow CMDB:** look up `Server Owner Email` from the CMDB API instead of the CSV. Add an owner-lookup function that fills `OwnerEmail` before `Group-PfxFindingByOwner`; nothing downstream changes.
- **System Center Orchestrator / ServiceNow pipeline:** the functions avoid host-only calls and return a flat summary object, and settings are a plain hashtable. Add a parameterized `Start-PfxRemovalNotice.ps1` wrapper that maps `Status` to exit codes `0` (Success), `2` (Warning) and `1` (Failed), and pass the SMTP credential from the Orchestrator credential store.
- **Reply tracking:** read the returned CSVs to record each owner's A/B/C answers.
