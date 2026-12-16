
# ==========================================================
# RUN
# ==========================================================

# Runs in a child scope so StrictMode and the error preference do not stay
# set in the ISE session after the run.
$PfxNoticeResult = & {
    Set-StrictMode -Version 2.0
    $ErrorActionPreference = 'Stop'
    $runArgs = @{ Config = $PfxNoticeSettings; Force = [bool]$ForceResend }
    if ($null -ne $SmtpCredential) { $runArgs.Credential = $SmtpCredential }
    Invoke-PfxRemovalNotice @runArgs
}

$PfxNoticeResult | Format-List
