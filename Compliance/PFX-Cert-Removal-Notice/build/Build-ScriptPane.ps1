<#
.SYNOPSIS
    Regenerates Send-PfxRemovalNotice.ScriptPane.ps1 from the module so the
    paste-ready file and the module never drift apart.

.EXAMPLE
    .\build\Build-ScriptPane.ps1
    .\build\Build-ScriptPane.ps1 -OutputPath C:\Temp\check.ps1
#>
[CmdletBinding()]
param(
    [string]$OutputPath
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    $OutputPath = [System.IO.Path]::Combine($projectRoot, 'Send-PfxRemovalNotice.ScriptPane.ps1')
}

$modulePath = [System.IO.Path]::Combine($projectRoot, 'modules', 'PfxRemovalNotice', 'PfxRemovalNotice.psm1')
$moduleText = [System.IO.File]::ReadAllText($modulePath)
$match = [regex]::Match($moduleText, '(?s)#region BUILD:FUNCTIONS\r?\n(.*?)\r?\n#endregion BUILD:FUNCTIONS')
if (-not $match.Success) {
    throw "BUILD:FUNCTIONS region markers were not found in $modulePath."
}

$header = [System.IO.File]::ReadAllText([System.IO.Path]::Combine($PSScriptRoot, 'ScriptPane.Header.ps1'))
$runner = [System.IO.File]::ReadAllText([System.IO.Path]::Combine($PSScriptRoot, 'ScriptPane.Runner.ps1'))

$banner = @(
    '# =========================================================='
    '# FUNCTIONS (generated from modules\PfxRemovalNotice\PfxRemovalNotice.psm1)'
    '# =========================================================='
    ''
) -join "`n"

$text = $header.TrimEnd() + "`n`n" + $banner + $match.Groups[1].Value.Trim() + "`n" + $runner.TrimEnd() + "`n"
# Windows line endings so the file pastes cleanly into the ISE.
$text = ($text -replace "`r`n", "`n") -replace "`n", "`r`n"

foreach ($ch in $text.ToCharArray()) {
    if ([int]$ch -gt 127) { throw 'Non-ASCII character found. Keep every source file ASCII for the Windows PowerShell 5.1 ISE.' }
}

[System.IO.File]::WriteAllText($OutputPath, $text, (New-Object System.Text.ASCIIEncoding))
Write-Output "Wrote $OutputPath"
