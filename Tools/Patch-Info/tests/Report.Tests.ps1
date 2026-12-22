# Verdict logic and output, from constructed evidence. Needs Pester 5.
BeforeAll {
    Import-Module "$PSScriptRoot\..\PatchInfo\PatchInfo.psd1" -Force

    $script:Now = [datetime]'2026-12-20 12:00'
    function New-TestData {
        param([hashtable]$Set = @{}, [hashtable]$Flags = @{}, [hashtable]$Client = @{})
        $reboot = @{
            CbsRebootPending = $false; CbsInProgress = $false; CbsPackages = 0; WuRebootRequired = $false; PendingXml = $null
            FileRenames = @(); ComputerRename = $false; DomainJoin = $false; SccmPending = $false
        }
        foreach ($key in $Flags.Keys) { $reboot[$key] = $Flags[$key] }
        $sccm = @{ Version = '5.00.9132'; LastScan = $Now.AddHours(-5); Deployed = @(); Scan = @(); Windows = @(); Policy = (New-Policy) }
        foreach ($key in $Client.Keys) { $sccm[$key] = $Client[$key] }
        $data = @{
            CollectedAt = $Now
            System = [pscustomobject]@{ OS = 'Windows Server 2025'; Build = '26100.1'; LastBoot = $Now.AddDays(-5); FreeGB = 60; SizeGB = 120 }
            Services = @([pscustomobject]@{ Name = 'CcmExec'; Status = 'Running'; StartType = 'Automatic' })
            Cache = @(New-Cache KB5000001); Installed = @(New-Installed KB5000001); Attempts = @()
            Reboot = [pscustomobject]$reboot; Sccm = [pscustomobject]$sccm; LogErrors = @(); ComponentStore = $null; Gaps = @()
            BootFreeMB = 70; Crashes = @(); Skipped = [pscustomobject]@{ Folders = 0; Cabs = 0 }
            Rollup = [pscustomobject]@{ Build = '26100.1'; State = 112; InstalledOn = $Now.AddDays(-8) }
            NewestRollup = [pscustomobject]@{ Build = '26100.1'; State = 112; InstalledOn = $Now.AddDays(-8) }
            LogsFrom = $Now.AddDays(-30)
        }
        foreach ($key in $Set.Keys) { $data[$key] = $Set[$key] }
        [pscustomobject]$data
    }
    function New-Policy([hashtable]$Set = @{}) {
        $policy = @{ ProvisioningMode = $false; UpdateServer = 'http://sup.domain.com:8530'; UseServer = $true; RegistryPol = 'Valid' }
        foreach ($key in $Set.Keys) { $policy[$key] = $Set[$key] }
        [pscustomobject]$policy
    }
    function New-Window([int]$Minutes) { [pscustomobject]@{ Start = $Now.AddDays(1); End = $Now.AddDays(1).AddMinutes($Minutes); Minutes = $Minutes; Usable = $true } }
    function New-Cache([string[]]$KB) { [pscustomobject]@{ Folder = 'a'; CachedOn = $Now.AddDays(-8); KBs = $KB } }
    function New-Installed([string]$KB, [string]$Title) { [pscustomobject]@{ KB = $KB; Source = 'Windows'; Title = $Title } }
    function New-Attempt([string]$KB, [string]$Outcome, [double]$DaysAgo, [string]$Code, [string]$Title) {
        [pscustomobject]@{ Time = $Now.AddDays(-$DaysAgo); KB = $KB; Source = 'Setup log'; Outcome = $Outcome; Code = $Code; Title = $Title }
    }
    function New-Scan([string]$KB, [string]$Status, [string]$Title) {
        [pscustomobject]@{ KB = $KB; Status = $Status; Title = $Title; ScanTime = $Now.AddHours(-5) }
    }
    function New-Deployed([string]$KB, [int]$State, [string]$Code, [int]$MaxMinutes = 60, [bool]$IgnoresWindow, $Deadline) {
        [pscustomobject]@{ KB = $KB; Title = $null; State = $State; Compliance = 0; Deadline = $Deadline; Code = $Code; Percent = 35; MaxMinutes = $MaxMinutes; IgnoresWindow = $IgnoresWindow }
    }
    function New-LogError([string]$Source, [string]$Code, [double]$DaysAgo) {
        [pscustomobject]@{ Source = $Source; Code = $Code; Message = 'text'; Count = 3; LastSeen = $Now.AddDays(-$DaysAgo) }
    }
    function Get-Report($Data, [string[]]$KB) {
        InModuleScope PatchInfo -Parameters @{ Data = $Data; KB = $KB } { param($Data, $KB) ConvertTo-PatchReport -ServerName 'srv1.domain.com' -Data $Data -Days 30 -KB $KB }
    }
}

Describe 'Update status' {
    It 'is <Expected> when <Case>' -ForEach @(
        @{ Case = 'listed as installed'; Expected = 'Installed'; Set = { @{} } }
        @{ Case = 'the last attempt failed'; Expected = 'Failed'; Set = { @{ Installed = @(); Attempts = @(New-Attempt KB5000001 Failed 2 0x800f0922) } } }
        @{ Case = 'a retry worked after a failure'; Expected = 'Installed'; Set = { @{ Installed = @(); Attempts = @((New-Attempt KB5000001 Failed 3 0x800f0922), (New-Attempt KB5000001 Success 2)) } } }
        @{ Case = 'the update rolled back after a success'; Expected = 'Failed'; Set = { @{ Installed = @(); Attempts = @((New-Attempt KB5000001 Success 3), (New-Attempt KB5000001 Failed 2 0x800f0922)) } } }
        @{ Case = 'a reboot was requested and none happened'; Expected = 'PendingReboot'; Set = { @{ Attempts = @(New-Attempt KB5000001 RebootRequired 1) } } }
        @{ Case = 'a reboot was requested and done'; Expected = 'Installed'; Set = { @{ Attempts = @(New-Attempt KB5000001 RebootRequired 9) } } }
        @{ Case = 'the reboot happened but the install never completed'; Expected = 'Missing'; Set = { @{ Installed = @(); Attempts = @(New-Attempt KB5000001 RebootRequired 9) } } }
        @{ Case = 'Windows Update skipped it'; Expected = 'NotProcessed'; Set = { @{ Installed = @(); Attempts = @(New-Attempt KB5000001 Failed 2 0x80240035) } } }
        @{ Case = 'nothing is known'; Expected = 'Unverified'; Set = { @{ Installed = @() } } }
        @{ Case = 'it shares a folder with an installed update'; Expected = 'Bundled'; Set = { @{ Cache = @(New-Cache KB5000001, KB5000002); Installed = @(New-Installed KB5000002) } } }
    ) {
        (Get-Report (New-TestData (& $Set))).Updates[0].Status | Should -Be $Expected
    }

    It 'is <Expected> when SCCM state is <State>' -ForEach @(
        @{ State = 13; Expected = 'Failed' }, @{ State = 8; Expected = 'PendingReboot' }, @{ State = 14; Expected = 'Missing' }
        @{ State = 5; Expected = 'InProgress' }, @{ State = 21; Expected = 'Missing' }, @{ State = 12; Expected = 'Installed' }, @{ State = 1; Expected = 'Missing' }
    ) {
        $data = New-TestData @{ Installed = @() } -Client @{ Deployed = @(New-Deployed KB5000001 $State 0x87d00668) }
        (Get-Report $data).Updates[0].Status | Should -Be $Expected
    }

    It 'explains what an update is waiting for (state <State>)' -ForEach @(
        @{ State = 5; Text = 'downloading \(35%\)' }, @{ State = 21; Text = 'waiting to retry' }, @{ State = 14; Text = 'maintenance window' }
        @{ State = 1; Text = 'deadline passed' }
    ) {
        $data = New-TestData @{ Installed = @() } -Client @{ Deployed = @(New-Deployed KB5000001 $State -Deadline $Now.AddDays(-2)) }
        (Get-Report $data).Updates[0].Evidence | Should -Match $Text
    }

    It 'treats a success as missing when a later scan disagrees' {
        $data = New-TestData @{ Installed = @(); Attempts = @(New-Attempt KB5000001 Success 2) } -Client @{ Scan = @(New-Scan KB5000001 Missing) }
        (Get-Report $data).Updates[0].Evidence | Should -Match 'rollback'
    }

    It 'treats a failed older cumulative as superseded only within its own family' {
        $os = 'Cumulative Update for Windows Server 2025 for x64-based Systems'
        $data = New-TestData @{
            Cache = @(New-Cache KB5000001); Installed = @(New-Installed KB5000002)
            Attempts = @(New-Attempt KB5000001 Failed 20 0x800f0922 "2026-11 $os (KB5000001) (26100.1)")
        } -Client @{ Scan = @(New-Scan KB5000002 Installed "2026-12 $os (KB5000002) (26100.2)") }
        (Get-Report $data).Updates[0].Status | Should -Be 'Superseded'
        (Get-Report $data).Verdict | Should -Be 'Healthy'

        $data.Sccm.Scan[0].Title = '2026-12 Cumulative Update for .NET Framework 4.8.1 for Windows Server 2025 (KB5000002)'
        (Get-Report $data).Updates[0].Status | Should -Be 'Failed'
    }

    It 'ignores Defender updates' {
        $data = New-TestData @{ Attempts = @(New-Attempt KB2267602 Failed 1 0x80070643) }
        (Get-Report $data).Verdict | Should -Be 'Healthy'
    }

    It 'limits the report to -KB' {
        $report = Get-Report (New-TestData) -KB KB5999999
        $report.Updates.KB | Should -Be 'KB5999999'
    }
}

Describe 'Verdict' {
    It 'is <Expected> when <Case>' -ForEach @(
        @{ Case = 'all is well'; Expected = 'Healthy'; Data = { New-TestData } }
        @{ Case = 'only SCCM reports a reboot'; Expected = 'StaleRebootFlag'; Data = { New-TestData -Flags @{ SccmPending = $true } } }
        @{ Case = 'only file renames are queued'; Expected = 'Healthy'; Data = { New-TestData -Flags @{ FileRenames = @('C:\x.dll') } } }
        @{ Case = 'servicing and SCCM report a reboot'; Expected = 'RebootRequired'; Data = { New-TestData -Flags @{ SccmPending = $true; CbsRebootPending = $true } } }
        @{ Case = 'Windows Update needs a reboot'; Expected = 'RebootRequired'; Data = { New-TestData -Flags @{ WuRebootRequired = $true } } }
        @{ Case = 'pending.xml outlived a boot'; Expected = 'ServerFault'; Data = { New-TestData -Flags @{ PendingXml = [datetime]'2026-12-01' } } }
        @{ Case = 'the client is stopped'; Expected = 'SccmIssue'; Data = { New-TestData @{ Services = @([pscustomobject]@{ Name = 'CcmExec'; Status = 'Stopped'; StartType = 'Automatic' }) } } }
        @{ Case = 'the last scan is old'; Expected = 'SccmIssue'; Data = { New-TestData -Client @{ LastScan = [datetime]'2026-12-01' } } }
        @{ Case = 'scans fail'; Expected = 'SccmIssue'; Data = { New-TestData @{ LogErrors = @(New-LogError WUAHandler.log 0x80072ee2 0.1) } } }
        @{ Case = 'scans failed but have recovered'; Expected = 'Healthy'; Data = { New-TestData @{ LogErrors = @(New-LogError WUAHandler.log 0x80072ee2 2) } } }
        @{ Case = 'corruption was logged after the last install'; Expected = 'Review'; Data = { New-TestData @{ LogErrors = @(New-LogError CBS.log 0x80073712 1) } } }
        @{ Case = 'an install worked after corruption'; Expected = 'Healthy'; Data = { New-TestData @{ LogErrors = @(New-LogError CBS.log 0x80073712 3); Attempts = @(New-Attempt KB5000001 Success 2) } } }
        @{ Case = 'the store is repairable'; Expected = 'ServerFault'; Data = { New-TestData @{ ComponentStore = 'Repairable' } } }
        @{ Case = 'nothing was cached'; Expected = 'Review'; Data = { New-TestData @{ Cache = @() } } }
        @{ Case = 'the event log was denied'; Expected = 'Incomplete'; Data = { New-TestData @{ Gaps = @([pscustomobject]@{ Area = 'Setup event log'; Detail = 'denied' }) } } }
        @{ Case = 'the last cumulative is old'; Expected = 'OutOfDate'; Data = { New-TestData @{ Rollup = [pscustomobject]@{ Build = '1.1'; InstalledOn = $Now.AddDays(-70) } } } }
        @{ Case = 'the last cumulative is a month old'; Expected = 'Healthy'; Data = { New-TestData @{ Rollup = [pscustomobject]@{ Build = '1.1'; InstalledOn = $Now.AddDays(-36) } } } }
        @{ Case = 'it is old and SCCM holds a reboot flag'; Expected = 'OutOfDate'; Data = { New-TestData @{ Rollup = [pscustomobject]@{ Build = '1.1'; InstalledOn = $Now.AddDays(-70) } } -Flags @{ SccmPending = $true } } }
        @{ Case = 'the client is in provisioning mode'; Expected = 'SccmIssue'; Data = { New-TestData -Client @{ Policy = (New-Policy @{ ProvisioningMode = $true }) } } }
        @{ Case = 'Registry.pol is corrupt'; Expected = 'SccmIssue'; Data = { New-TestData -Client @{ Policy = (New-Policy @{ RegistryPol = 'Corrupt' }) } } }
        @{ Case = 'no update server is set'; Expected = 'SccmIssue'; Data = { New-TestData -Client @{ Policy = (New-Policy @{ UpdateServer = '' }) } } }
        @{ Case = 'the boot partition is full'; Expected = 'ServerFault'; Data = { New-TestData @{ BootFreeMB = 6 } } }
        @{ Case = 'the server crashed while patching'; Expected = 'Review'; Data = { New-TestData @{ Crashes = @($Now.AddDays(-2)); Attempts = @(New-Attempt KB5000001 Success 2.05) } } }
        @{ Case = 'the server crashed on another day'; Expected = 'Healthy'; Data = { New-TestData @{ Crashes = @($Now.AddDays(-4)); Attempts = @(New-Attempt KB5000001 Success 2) } } }
        @{ Case = 'packages wait without a reboot flag'; Expected = 'Review'; Data = { New-TestData -Flags @{ CbsPackages = 3 } } }
        @{ Case = 'downloads fail and nothing is cached'; Expected = 'SccmIssue'; Data = { New-TestData @{ Cache = @(); LogErrors = @(New-LogError CAS.log 0x80070002 1) } } }
        @{ Case = 'an old download error has no effect'; Expected = 'Healthy'; Data = { New-TestData @{ LogErrors = @(New-LogError CAS.log 0x80070002 1) } } }
        @{ Case = 'the disk is nearly full'; Expected = 'ServerFault'; Data = { New-TestData @{ System = [pscustomobject]@{ OS = 'x'; Build = '1'; LastBoot = $Now.AddDays(-5); FreeGB = 2; SizeGB = 100 } } } }
    ) {
        (Get-Report (& $Data)).Verdict | Should -Be $Expected
    }
}

Describe 'Maintenance window' {
    It '<Case>' -ForEach @(
        @{ Case = 'flags a window that leaves no 5 minute margin'; Minutes = 64; Ignores = $false; Expected = $true }
        @{ Case = 'accepts a window that just fits'; Minutes = 65; Ignores = $false; Expected = $false }
        @{ Case = 'accepts a deployment that ignores windows'; Minutes = 10; Ignores = $true; Expected = $false }
        @{ Case = 'accepts a server without windows'; Minutes = 0; Ignores = $false; Expected = $false }
    ) {
        $windows = @(if ($Minutes) { New-Window $Minutes })
        $data = New-TestData @{ Installed = @() } -Client @{ Windows = $windows; Deployed = @(New-Deployed KB5000001 14 -MaxMinutes 60 -IgnoresWindow $Ignores) }
        [bool]((Get-Report $data).Findings.Detail -match 'too short') | Should -Be $Expected
    }
}

Describe 'Offline advice' {
    It 'never suggests a repair without a local source' {
        $data = New-TestData @{ Installed = @(); ComponentStore = 'Repairable'; Attempts = @(New-Attempt KB5000001 Failed 2 0x80073712) }
        $repairs = @((Get-Report $data).Findings.Action -match 'RestoreHealth')
        $repairs.Count | Should -Be 2
        $repairs | ForEach-Object { $_ | Should -Match '/Source:.*/LimitAccess' }
    }
    It 'says what was skipped without changing the verdict' {
        $report = Get-Report (New-TestData @{ Skipped = [pscustomobject]@{ Folders = 2; Cabs = 3 } })
        $report.NotChecked.Count | Should -Be 2
        $report.Verdict | Should -Be 'Healthy'
    }
}

Describe 'Stuck servicing without a usable window' {
    # Taken from a real server: servicing stuck since the previous month, one
    # failed update, one skipped with it, and only a placeholder window.
    BeforeAll {
        $stuckAt = $Now.AddDays(-32); $failedAt = $Now.AddDays(-5)
        $placeholder = [pscustomobject]@{ Start = [datetime]'2037-12-31 19:00'; End = [datetime]'2037-12-31 19:00'; Minutes = 0; Usable = $false }
        $cleanup = New-LogError ContentTransferManager.log 0x80070002 1
        $far = New-LogError UpdatesDeployment.log 0x87d00667 0.5
        $cbs = New-LogError CBS.log 0x800f0922 5
        $script:Case = New-TestData @{
            Cache = @(New-Cache KB5000001, KB5000002, KB5000003); Installed = @(); Rollup = $null
            NewestRollup = [pscustomobject]@{ Build = '26100.2'; State = 96; InstalledOn = $null }
            System = [pscustomobject]@{ OS = 'Windows Server 2025'; Build = '26100.2'; LastBoot = $Now.AddDays(-31); FreeGB = 70; SizeGB = 120 }
            LogsFrom = $Now.AddDays(-33); LogErrors = @($cleanup, $far, $cbs)
            Attempts = @(
                [pscustomobject]@{ Time = $stuckAt; KB = 'KB5000009'; Source = 'Setup log'; Outcome = 'RebootRequired'; Code = $null; Title = $null }
                [pscustomobject]@{ Time = $failedAt; KB = 'KB5000001'; Source = 'System log'; Outcome = 'Failed'; Code = '0x8000ffff'; Title = '2026-12 Cumulative Update for .NET Framework 4.8.1 (KB5000001)' }
                [pscustomobject]@{ Time = $failedAt; KB = 'KB5000002'; Source = 'System log'; Outcome = 'Failed'; Code = '0x80240035'; Title = '2026-12 Security Update (KB5000002) (26100.3)' }
            )
        } -Flags @{ CbsRebootPending = $true; PendingXml = $stuckAt; FileRenames = @('C:\a') } -Client @{ Windows = @($placeholder); Scan = @(New-Scan KB5000003 Missing) }
        $script:Report = Get-Report $Case
        $script:Text = $Report | Out-String -Width 120
    }
    It 'counts one failure and one skipped update' {
        $Report.FailedCount | Should -Be 1
        ($Report.Updates | Where-Object KB -eq 'KB5000002').Evidence | Should -Match 'after KB5000001 failed'
    }
    It 'names both likely causes, servicing first' {
        $Report.LikelyCause.Count | Should -Be 2
        $Report.LikelyCause[0] | Should -Match 'stuck since .*KB5000009'
        $Report.LikelyCause[1] | Should -Match 'maintenance window'
    }
    It 'gives one reboot instruction' { @($Report.Findings.Action -match '^Reboot').Count | Should -Be 1 }
    It 'does not blame downloads for cached updates' { $Report.Findings.Detail -match 'download problem' | Should -BeNullOrEmpty }
    It 'does not show the placeholder as the next window' {
        $Text | Should -Match 'Window\s+none usable'
        $Report.NextWindow | Should -BeNullOrEmpty
    }
    It 'explains the missing cumulative update' { $Text | Should -Match 'none fully installed; 26100\.2 is install pending' }
    It 'explains why an update was not tried' { ($Report.Updates | Where-Object KB -eq 'KB5000003').Evidence | Should -Match 'cached, but no install was attempted' }
    It 'labels updates' { ($Report.Updates | Where-Object KB -in 'KB5000001', 'KB5000002').Type | Should -Be '.NET', 'Windows CU' }
    It 'shows CBS lines near the failure and says how far back it looked' {
        $Text | Should -Match 'CBS\.LOG AROUND THE FAILURE'
        $Text | Should -Match 'logs searched from'
    }
    It 'stays quiet about a placeholder window when nothing is outstanding' {
        $quiet = New-TestData -Client @{ Windows = @([pscustomobject]@{ Start = [datetime]'2037-12-31'; End = [datetime]'2037-12-31'; Minutes = 0; Usable = $false }) }
        (Get-Report $quiet).Verdict | Should -Be 'Healthy'
    }
}

Describe 'Color' {
    It 'is absent from plain reports and present only when marked' {
        $report = Get-Report (New-TestData)
        $report | Out-String | Should -Not -Match ([char]27)
        $report.PSObject.TypeNames.Add('PatchInfo.Color')
        InModuleScope PatchInfo -Parameters @{ Report = $report } { param($Report) Format-PatchReport $Report } | Should -Match "$([char]27)\[92mHEALTHY"
    }
}

Describe 'Output' {
    It 'renders every section through the default view within 100 columns' {
        $data = New-TestData @{
            Installed = @(); Attempts = @(New-Attempt KB5000001 Failed 2 0x800f0922)
            LogErrors = @(New-LogError CBS.log 0x800f0922 2); Gaps = @([pscustomobject]@{ Area = 'Component store'; Detail = 'x' * 250 })
        }
        $text = Get-Report $data | Out-String -Width 120
        foreach ($expected in 'PATCH FAILED', 'FINDINGS', 'UPDATES', 'REBOOT FLAGS', 'CBS.LOG AROUND', 'NOT CHECKED', '0x800f0922') { $text | Should -Match $expected }
        ($text -split '\r?\n' | ForEach-Object { $_.TrimEnd().Length } | Measure-Object -Maximum).Maximum | Should -BeLessOrEqual 100
    }
}

Describe 'Get-PatchInfo remoting' {
    BeforeAll {
        $script:Xml = [System.Management.Automation.PSSerializer]::Serialize((New-TestData), 6)
        Mock Invoke-Command -ModuleName PatchInfo {
            foreach ($name in $ComputerName) {
                if ($name -like 'dc*') { Write-Error 'Connecting to remote server failed: Access is denied.' -TargetObject $name; continue }
                [string]$script:Xml | Add-Member -NotePropertyName PSComputerName -NotePropertyValue $name -PassThru
            }
        }
    }

    It 'returns one result per server and keeps going past a failure' {
        $result = 'srv1.domain.com', 'dc01.domain.com' | Get-PatchInfo -View Summary
        $result.Verdict | Should -Be 'Healthy', 'Unreachable'
        $result[1].Findings[0].Action | Should -Match '-Credential'
        Should -Invoke Invoke-Command -ModuleName PatchInfo -Times 1 -Exactly
    }

    It 'passes the credential on, and only when given' {
        $credential = [pscredential]::new('DOMAIN\admin', (New-Object securestring))
        $null = Get-PatchInfo -ServerName srv1.domain.com -Credential $credential
        Should -Invoke Invoke-Command -ModuleName PatchInfo -ParameterFilter { $Credential.UserName -eq 'DOMAIN\admin' }
        $null = Get-PatchInfo -ServerName srv1.domain.com
        Should -Invoke Invoke-Command -ModuleName PatchInfo -ParameterFilter { -not $PesterBoundParameters.ContainsKey('Credential') }
    }

    It 'never colors output that is piped, assigned or saved' {
        $file = Join-Path $TestDrive 'out.txt'
        Get-PatchInfo srv1.domain.com > $file
        $assigned = Get-PatchInfo srv1.domain.com
        Get-Content $file -Raw | Should -Not -Match ([char]27)
        $assigned | Out-String | Should -Not -Match ([char]27)
        Get-PatchInfo srv1.domain.com | Out-String | Should -Not -Match ([char]27)
    }

    It 'makes no second connection unless -CbsDetail is used on a failure' {
        $null = Get-PatchInfo srv1.domain.com -CbsDetail
        Should -Invoke Invoke-Command -ModuleName PatchInfo -Times 1 -Exactly
    }

    It 'adds the server name to exported rows' {
        (Get-PatchInfo srv1.domain.com -View Update)[0].ServerName | Should -Be 'srv1.domain.com'
    }
}
