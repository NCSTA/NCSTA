<#
.SYNOPSIS
    Emails server owners the .pfx / .p12 certificate installation files that
    the monthly SCCM scan found on their servers (Windows Server STIG:
    "software certificate installation files removed").

.NOTES
    Paste-ready script-pane version for the Windows PowerShell 5.1 ISE.
    No param block and no Import-Module are needed: paste the whole file into
    the ISE script pane, edit the SETTINGS block, then press F5.

    GENERATED FILE. Do not edit the functions here. Edit
    modules\PfxRemovalNotice\PfxRemovalNotice.psm1 and run
    build\Build-ScriptPane.ps1 to regenerate this file.

    Mode 'DryRun' (the default) sends nothing. It writes one .html, .eml and
    .csv per owner under OutputRoot\Output\<timestamp>\. Double-click an
    .eml to see the exact email in Outlook before you switch Mode to 'Send'.
#>

# ==========================================================
# SETTINGS - edit these before each run
# ==========================================================

$PfxNoticeSettings = @{
    # Full path to the SCCM export. .csv works everywhere. .xlsx needs the
    # ImportExcel module (Install-Module ImportExcel).
    InputPath           = 'C:\Temp\PfxNotice\pfx_findings.csv'
    WorksheetName       = ''        # .xlsx only. Blank = first worksheet

    # Full path. Logs\ and Output\ folders are created under it.
    OutputRoot          = 'C:\Temp\PfxNotice'

    # 'DryRun' = write .html/.eml/.csv files only (nothing is emailed)
    # 'Send'   = email each owner
    Mode                = 'DryRun'

    # Optional: send every email to this one address instead of the owners.
    # The subject starts with [TEST] and a banner shows the real recipients.
    TestRecipient       = ''

    # SMTP relay
    SmtpServer          = 'smtp.example.com'
    SmtpPort            = 25
    SmtpTimeoutSeconds  = 30        # Per email. The run stops if the relay cannot be reached
    UseSsl              = $false
    From                = 'windows-gpo-team@example.com'
    FromDisplayName     = 'Windows GPO Team'
    ReplyTo             = ''        # Blank = same as From
    Cc                  = @()       # Example: @('compliance@example.com')
    Bcc                 = @()
    DelayBetweenSendsMs = 0

    # Wording
    TeamName            = 'Windows GPO Team'
    ComplianceTeamName  = 'the Compliance team'
    ResponseDays        = 14
    Severity            = 'CAT II'  # Shown in the summary strip
    MaxRowsInBody       = 0         # 0 = list every file in the email body
}

# SMTP credential. Leave $null for an anonymous internal relay, or use:
# $SmtpCredential = Get-Credential -Message 'SMTP relay account'
$SmtpCredential = $null

# $true re-sends to owners who were already emailed this month.
$ForceResend = $false

# ==========================================================
# END SETTINGS
# ==========================================================

