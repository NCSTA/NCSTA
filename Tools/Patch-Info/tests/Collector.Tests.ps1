# Runs the real collector against a fake Windows folder and stubbed SCCM
# classes. Event logs, the registry and installed updates come from this
# machine, so only the faked parts are asserted. Needs Pester 5.
BeforeAll {
    Import-Module "$PSScriptRoot\..\PatchInfo\PatchInfo.psd1" -Force
    $script:RealWindir = $env:windir
    $fake = Join-Path $TestDrive 'Windows'
    foreach ($folder in 'ccmcache\1', 'ccmcache\2', 'ccmcache\3', 'Logs\CBS', 'WinSxS', 'CCM\Logs', 'System32\GroupPolicy\Machine') { $null = New-Item -ItemType Directory -Force (Join-Path $fake $folder) }

    Set-Content "$fake\ccmcache\1\windows10.0-kb5000001-x64.cab" 'x'
    Set-Content "$fake\ccmcache\2\windows11.0-kb5000002-x64.msu" 'x'
    Set-Content "$fake\ccmcache\3\setup.exe" 'x'
    $old = (Get-Date).AddDays(-60)
    $folder = Get-Item "$fake\ccmcache\2"; $folder.CreationTime = $old; $folder.LastWriteTime = $old
    Set-Content "$fake\WinSxS\pending.xml" '<x/>'
    Set-Content "$fake\System32\GroupPolicy\Machine\Registry.pol" 'garbage'
    Set-Content "$fake\Logs\CBS\CbsPersist_1.cab" 'x'

    $recent = (Get-Date).AddDays(-1); $stamp = $recent.ToString('yyyy-MM-dd HH:mm:ss'); $oldStamp = $old.ToString('yyyy-MM-dd HH:mm:ss')
    Set-Content "$fake\Logs\CBS\CBS.log" @(
        "$oldStamp, Error                 CBS    Too old to report [HRESULT = 0x80073712]"
        "$stamp, Info                  CBS    Failed to OpenPackage using worker session [HRESULT = 0x800f0805]"
        "$stamp, Info                  CBS    Failed to execute installer 12 [HRESULT = 0x800f0922 - CBS_E_INSTALLERS_FAILED]"
        "$stamp, Info                  CBS    Failed to execute installer 13 [HRESULT = 0x800f0922 - CBS_E_INSTALLERS_FAILED]"
        "$stamp, Error                 CSI    00000001 Corrupt manifest found in the store"
        "$stamp, Info                  CBS    Failed to process pending operations [HRESULT = 0x8000ffff - E_UNEXPECTED]"
        "$stamp, Info                  CBS    Appl: detect complete"
    )
    $ccm = { param($Text, $Type) '<![LOG[{0}]LOG]!><time="{1}.123+300" date="{2}" component="WUAHandler" context="" type="{3}" thread="1" file="a.cpp:1">' -f $Text, $recent.ToString('HH:mm:ss'), $recent.ToString('MM-dd-yyyy'), $Type }
    Set-Content "$fake\CCM\Logs\WUAHandler.log" @((& $ccm 'Scan started' 1), (& $ccm "OnSearchComplete - Failed to end search job.`r`nError = 0x80072ee2." 3), (& $ccm 'Group policy settings were overwritten by a higher authority (Domain Controller) to: Server  and Policy NOT CONFIGURED. Error = 0x87d00692' 2))
    Set-Content "$fake\CCM\Logs\DataTransferService.log" (& $ccm 'Job failed (0x80070002)' 3)
    Set-Content "$fake\CCM\Logs\CAS.log" (& $ccm 'Error: DeleteDirectory:- Failed to delete Directory with Error 0x00000003.' 3)
    Set-Content "$fake\CCM\Logs\Unrelated.log" (& $ccm 'Not a patching log' 3)

    # Functions win over cmdlets, so these stand in for the SCCM client.
    function Get-Service { [pscustomobject]@{ Name = 'CcmExec'; Status = 'Running'; StartType = 'Automatic' } }
    function Get-CimInstance {
        [CmdletBinding()] param([Parameter(Position = 0)]$ClassName, $Namespace, $Property, $Filter)
        switch ($ClassName) {
            'CacheConfig' { [pscustomobject]@{ Location = "$env:windir\ccmcache" } }
            'CCM_SoftwareUpdate' { [pscustomobject]@{ ArticleID = '5000001'; Name = 'Title'; EvaluationState = [uint32]13; ComplianceState = [uint32]0; ErrorCode = [uint32]2278557288; Deadline = Get-Date; PercentComplete = [uint32]0; OverrideServiceWindows = $false; MaxExecutionTime = [uint32]3600 }
            [pscustomobject]@{ ArticleID = '5000007'; Name = 'Title'; EvaluationState = [uint32]5; ComplianceState = [uint32]0; ErrorCode = [uint32]0; Deadline = $null; PercentComplete = [uint32]40; OverrideServiceWindows = $true; MaxExecutionTime = [uint32]60 } }
            'CCM_UpdateStatus' { [pscustomobject]@{ Article = '5000001'; Status = 'Missing'; Title = 'Title'; ScanTime = Get-Date } }
            'SMS_Client' { [pscustomobject]@{ ClientVersion = '5.00.9132' } }
            'CCM_ServiceWindow' { [pscustomobject]@{ Type = 1; StartTime = (Get-Date).AddHours(2); EndTime = (Get-Date).AddHours(9) }; [pscustomobject]@{ Type = 6; StartTime = Get-Date; EndTime = (Get-Date).AddDays(1) }; [pscustomobject]@{ Type = 4; StartTime = (Get-Date).AddDays(2); EndTime = (Get-Date).AddDays(3) } }
            default { CimCmdlets\Get-CimInstance @PSBoundParameters }
        }
    }
    function Invoke-CimMethod { [pscustomobject]@{ RebootPending = $true; IsHardRebootPending = $false } }

    # Rebuilt from text, as it would be on a remote server.
    $collector = [scriptblock]::Create((InModuleScope PatchInfo { $script:Collector.ToString() }))
    try {
        $env:windir = $fake
        $script:Data = [System.Management.Automation.PSSerializer]::Deserialize((& $collector 30 @('KB5000009') $false))
    }
    finally { $env:windir = $script:RealWindir }
}

Describe 'CBS excerpt' {
    BeforeAll {
        $folder = Join-Path $TestDrive 'Cbs\Logs\CBS'
        $null = New-Item -ItemType Directory -Force $folder
        $script:At = [datetime]'2026-12-10 22:22:00'
        # The failure sits in a compressed log, as it often does days later.
        $plain = Join-Path $TestDrive 'CbsPersist_1.log'
        Set-Content $plain @(
            '2026-12-10 20:00:00, Error                 CBS    Too early [HRESULT = 0x800f0831]'
            '2026-12-10 22:00:00, Info                  CBS    Nothing to see here, move along please'
            '2026-12-10 22:01:00, Info                  CBS    Failed to open package [HRESULT = 0x800f0805]'
            '2026-12-10 22:02:00, Info                  CBS    Failed to read PendingCurrentBuildNumber from the registry. [HRESULT = 0x80070490 - ERROR_NOT_FOUND]'
            '2026-12-10 22:03:00, Info                  CBS    Failed to notify a listener [HRESULT = 0x80070002]'
            '2026-12-10 22:10:00, Info                  CBS    Failed to process pending operations [HRESULT = 0x8000ffff - E_UNEXPECTED]'
            '2026-12-10 22:11:00, Info                  CBS    Failed to process pending operations [HRESULT = 0x8000ffff - E_UNEXPECTED]'
            '2026-12-10 22:20:00, Error                 CSI    00000012 Later error in the same run'
        )
        $null = & "$env:SystemRoot\System32\makecab.exe" $plain "$folder\CbsPersist_1.cab"
        (Get-Item "$folder\CbsPersist_1.cab").LastWriteTime = [datetime]'2026-12-12'
        Set-Content "$folder\CBS.log" '2026-12-15 10:00:00, Error                 CBS    Unrelated newer problem in the log'
        $before = @(Get-ChildItem ([IO.Path]::GetTempPath()) -Filter 'PatchInfo-*').Count
        $collector = [scriptblock]::Create((InModuleScope PatchInfo { $script:CbsCollector.ToString() }))
        $real = $env:windir
        try {
            $env:windir = Join-Path $TestDrive 'Cbs'
            $script:Detail = [System.Management.Automation.PSSerializer]::Deserialize((& $collector ([string[]]@($At.ToString('s'), '2026-11-01T02:00:00'))))
        }
        finally { $env:windir = $real }
        $script:Leftover = @(Get-ChildItem ([IO.Path]::GetTempPath()) -Filter 'PatchInfo-*').Count - $before
    }
    It 'reads a compressed log, in order, without noise or other times' {
        $entries = @($Detail.Windows[0].Entries)
        $entries.Code | Should -Be '0x80070002', '0x8000ffff', ''
        $entries[1].Count | Should -Be 2
        $entries[2].Message | Should -Match 'Later error'
    }
    It 'marks the first serious error, not the first message' { @($Detail.Windows[0].Entries | Where-Object IsError)[0].Code | Should -Be '0x8000ffff' }
    It 'returns an empty list, not a broken entry, when nothing matched' { @($Detail.Windows[1].Entries).Count | Should -Be 0 }
    It 'says when the log does not reach back far enough' { $Detail.Windows[1].Covered | Should -BeFalse }
    It 'removes its temporary folder' { $Leftover | Should -Be 0 }
    It 'marks the first error in the view' {
        $object = [pscustomobject]@{ PSTypeName = 'PatchInfo.CbsDetail'; ServerName = 'x'; Windows = @($Detail.Windows); Notes = @($Detail.Notes) }
        $text = $object | Out-String -Width 120
        $text | Should -Match '> 22:10:00 x2'
        $text | Should -Match 'No log lines from this time'
    }
}

Describe 'Collector' {
    It 'reads only recent cache folders that contain a KB' {
        @($Data.Cache).Count | Should -Be 1
        $Data.Cache[0].KBs | Should -Be 'KB5000001'
    }
    It 'reads SCCM state, scan time, reboot flag and the update window' {
        $Data.Sccm.Deployed[0].KB | Should -Be 'KB5000001'
        $Data.Sccm.Deployed[0].Code | Should -Be '0x87d00668'
        $Data.Sccm.Scan[0].Status | Should -Be 'Missing'
        $Data.Sccm.LastScan | Should -BeOfType [datetime]
        $Data.Reboot.SccmPending | Should -BeTrue
    }
    It 'uses update windows and ignores the other types' {
        @($Data.Sccm.Windows).Count | Should -Be 1
        $Data.Sccm.Windows[0].Minutes | Should -Be 1440
    }
    It 'reads the maximum run time whether stored in seconds or minutes' {
        $Data.Sccm.Deployed.MaxMinutes | Should -Be 60, 60
    }
    It 'detects a corrupt policy file' { $Data.Sccm.Policy.RegistryPol | Should -Be 'Corrupt' }
    It 'counts what it skipped' {
        $Data.Skipped.Folders | Should -Be 1
        $Data.Skipped.Cabs | Should -Be 1
    }
    It 'reads the installed cumulative update from the servicing registry' {
        $Data.Rollup.Build | Should -Match '^\d+\.\d+$'
        $Data.Rollup.InstalledOn | Should -BeOfType [datetime]
    }
    It 'finds pending.xml' { $Data.Reboot.PendingXml | Should -BeOfType [datetime] }
    It 'groups CBS failures and drops noise and old lines' {
        $cbs = @($Data.LogErrors | Where-Object Source -eq 'CBS.log')
        $cbs.Count | Should -Be 3
        $cbs.Code | Should -Contain '0x8000ffff'
        ($cbs | Where-Object Code -eq '0x800f0922').Count | Should -Be 2
        $cbs.Code | Should -Not -Contain '0x800f0805'
        $cbs.Code | Should -Not -Contain '0x80073712'
    }
    It 'reads multi-line errors from patching logs only' {
        $ccm = @($Data.LogErrors | Where-Object Source -ne 'CBS.log')
        $ccm.Count | Should -Be 3
        ($ccm.Source | Sort-Object -Unique) | Should -Be 'DataTransferService.log', 'WUAHandler.log'
        $ccm.Code | Should -Contain '0x80072ee2'
        $ccm.Code | Should -Contain '0x87d00692'
    }
    It 'produces a report end to end' {
        $report = InModuleScope PatchInfo -Parameters @{ Data = $Data } { param($Data) ConvertTo-PatchReport -ServerName x -Data $Data -Days 30 }
        ($report.Updates | Where-Object KB -eq 'KB5000001').Status | Should -Be 'Failed'
        $report | Out-String | Should -Match 'KB5000001'
    }
    It 'has no commands that are missing or deprecated on Server 2025' {
        $source = Get-Content "$PSScriptRoot\..\PatchInfo\PatchInfo.psm1" -Raw
        $source | Should -Not -Match '(?i)Get-WmiObject|\bwmic\b|Get-EventLog|\bwusa\b|cscript|Invoke-Expression'
    }
}
