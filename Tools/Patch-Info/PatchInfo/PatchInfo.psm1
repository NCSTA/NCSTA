Set-StrictMode -Version Latest

# Defender definition/platform updates fail and retry all day long and say
# nothing about whether the server can take its monthly patches.
$script:IgnoredKBs = 'KB2267602', 'KB4052623', 'KB2461484', 'KB890830'

# The servers have no internet access, so a repair needs a local source.
$script:RepairAdvice = 'Run DISM /Online /Cleanup-Image /RestoreHealth /Source:<path> /LimitAccess, using media or a healthy server of the same OS at the same or a newer patch level.'

# A server patched every month never gets this old between cumulative updates.
$script:MaxRollupAgeDays = 40

# CCM_SoftwareUpdate.EvaluationState values where the client is still working.
$script:ActiveStates = @{
    2 = 'submitted'; 3 = 'detecting'; 4 = 'preparing download'; 5 = 'downloading'; 6 = 'waiting to install'; 7 = 'installing'; 11 = 'verifying'
}
$script:WaitingStates = @{
    14 = 'Waiting for a maintenance window'; 15 = 'Waiting for a user to log on'; 16 = 'Waiting for users to log off'; 17 = 'Waiting for a user to log on'
    18 = 'Waiting for a user to reconnect'; 19 = 'Waiting for users to log off'; 20 = 'Waiting for another update'; 21 = 'Failed earlier and waiting to retry'
    22 = 'Waiting for presentation mode to end'; 23 = 'Waiting for orchestration'
}

$script:ErrorCatalog = @{
    '0x800f0922' = 'CBS_E_INSTALLERS_FAILED: an installer step failed', 'Check CBS.log around the failure, and free space on the EFI/System Reserved partition.'
    '0x800f0831' = 'CBS_E_STORE_CORRUPTION: component store is corrupt', $script:RepairAdvice
    '0x80073712' = 'ERROR_SXS_COMPONENT_STORE_CORRUPT: component store is corrupt', $script:RepairAdvice
    '0x800f081f' = 'CBS_E_SOURCE_MISSING: files needed for the update were not found', $script:RepairAdvice
    '0x800f0823' = 'CBS_E_NEW_SERVICING_STACK_REQUIRED: servicing stack is too old', 'Install the current servicing stack update first.'
    '0x80070070' = 'ERROR_DISK_FULL: not enough disk space', 'Free space on the system drive and retry.'
    '0x80070005' = 'Access denied', 'Check security software and permissions on the servicing folders.'
    '0x800705b4' = 'The operation timed out', 'Reboot and retry; check load and the maintenance window length.'
    '0x80070bc9' = 'A reboot is required before the update can continue', 'Reboot, then retry the update.'
    '0x80070bc2' = 'Installed, reboot required', 'Reboot to finish the installation.'
    '0x8024200b' = 'WU_E_UH_INSTALLERFAILURE: the installer failed', 'Check CBS.log for the underlying error.'
    '0x80242014' = 'WU_E_UH_POSTREBOOTSTILLPENDING: still pending after a reboot', 'Reboot again and check for pending.xml.'
    '0x80240022' = 'WU_E_ALL_UPDATES_FAILED: every update in the batch failed', 'Check CBS.log for the underlying error.'
    '0x8024402c' = 'Update server name could not be resolved', 'Check DNS, proxy and the WSUS policy URL.'
    '0x80072ee2' = 'Connection to the update server timed out', 'Check network and firewall to the software update point.'
    '0x80240438' = 'Update server endpoint is unreachable', 'Check network and proxy to the software update point.'
    '0x80244022' = 'Update server returned HTTP 503', 'Check the WSUS application pool on the software update point.'
    '0x87d00664' = 'SCCM update handler job was cancelled', 'Re-run the software update deployment evaluation cycle.'
    '0x87d00692' = 'Group Policy overrides the update server set by SCCM', 'Find the domain GPO that sets the WSUS server and remove or align it. If there is none, rename Registry.pol, restart CcmExec and rescan.'
    '0x87d00668' = 'SCCM still detects the update as needed after installing it', 'Reboot, then run a software update scan.'
}

# Runs on the target server. It must stay self-contained: nothing from this
# module is available there. Read-only, Windows PowerShell 5.1, no modules.
$script:Collector = {
    param([int]$Days, [string[]]$RequestedKB, [bool]$CheckComponentStore)

    $ProgressPreference = 'SilentlyContinue'
    $now = Get-Date
    $cutoff = $now.AddDays(-$Days)
    $gaps = New-Object System.Collections.Generic.List[object]
    $cbsKey = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing'
    $hklm = [Microsoft.Win32.Registry]::LocalMachine

    # Dates leave here without a time zone so the report shows the server's own
    # clock, matching its logs, and not the workstation's.
    function ConvertTo-ServerTime($Value) {
        if ($Value -is [datetime]) {
            if ($Value.Kind -eq 'Utc') { $Value = $Value.ToLocalTime() }
            return [datetime]::SpecifyKind($Value, 'Unspecified')
        }
        $null
    }
    function Invoke-Section([string]$Area, [scriptblock]$Script) {
        try { & $Script }
        catch { $gaps.Add([pscustomobject]@{ Area = $Area; Detail = $_.Exception.Message }) }
    }
    function Get-Property($InputObject, [string]$Name) {
        $property = $InputObject.PSObject.Properties[$Name]
        if ($property) { $property.Value }
    }
    function Get-KB([string]$Text) {
        if ($Text -match '(?i)(?<![a-z])KB(\d{6,8})') { 'KB' + $Matches[1] }
    }
    function Get-PatchEvent([hashtable]$Filter) {
        try { Get-WinEvent -FilterHashtable $Filter -ErrorAction Stop }
        catch { if ($_.FullyQualifiedErrorId -notlike 'NoMatchingEventsFound*') { throw } }
    }
    function Add-LogError([hashtable]$Table, [string]$Source, [datetime]$Time, [string]$Code, [string]$Message) {
        $text = ($Message -replace '\s+', ' ').Trim()
        $key = $Source + $Code + ($text -replace '\{?[0-9a-fA-F]{8}-[0-9a-fA-F-]{27}\}?', '#' -replace '\d+', '#')
        if ($Table.ContainsKey($key)) {
            $entry = $Table[$key]
            $entry.Count++
            if ($Time -ge $entry.LastSeen) { $entry.LastSeen = $Time }
        }
        else {
            if ($text.Length -gt 300) { $text = $text.Substring(0, 300) + '...' }
            $Table[$key] = [pscustomobject]@{ Source = $Source; LastSeen = $Time; Count = 1; Code = $Code; Message = $text }
        }
    }
    # Opens logs that are still being written, reading at most the last 64 MB.
    function Open-LogReader([string]$Path) {
        $stream = New-Object System.IO.FileStream($Path, 'Open', 'Read', 'ReadWrite, Delete')
        $limit = 64MB
        $skip = $stream.Length -gt $limit
        if ($skip) { [void]$stream.Seek(-$limit, 'End') }
        $reader = New-Object System.IO.StreamReader($stream)
        if ($skip) { [void]$reader.ReadLine() }
        # The comma stops PowerShell enumerating the reader on output.
        , $reader
    }

    # --- System -----------------------------------------------------------
    $system = Invoke-Section 'System' {
        $os = Get-CimInstance Win32_OperatingSystem -Property Caption, LastBootUpTime -ErrorAction Stop
        $disk = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$env:SystemDrive'" -Property FreeSpace, Size -ErrorAction Stop
        $version = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
        [pscustomobject]@{
            OS       = $os.Caption
            Build    = '{0}.{1}' -f $version.CurrentBuild, $version.UBR
            LastBoot = ConvertTo-ServerTime $os.LastBootUpTime
            FreeGB   = [math]::Round($disk.FreeSpace / 1GB, 1)
            SizeGB   = [math]::Round($disk.Size / 1GB, 1)
        }
    }
    # "No output" survives serialization as an empty object, so make it a real null.
    if ($null -eq $system) { $system = $null }
    $services = @(Invoke-Section 'Services' {
            Get-Service -Name CcmExec, wuauserv, BITS, TrustedInstaller, CryptSvc -ErrorAction SilentlyContinue |
                ForEach-Object { [pscustomobject]@{ Name = $_.Name; Status = [string]$_.Status; StartType = [string]$_.StartType } }
        })
    $hasSccm = @($services | Where-Object Name -eq 'CcmExec').Count -gt 0

    # --- Boot partition -----------------------------------------------------
    $bootFreeMB = Invoke-Section 'Boot partition' {
        $partition = Get-Partition -ErrorAction Stop | Where-Object IsSystem | Select-Object -First 1
        if ($partition) {
            $volume = $partition | Get-Volume -ErrorAction Stop
            if (-not $volume -or -not $volume.FileSystem) { throw 'Free space could not be read; this needs administrator rights.' }
            [math]::Round($volume.SizeRemaining / 1MB, 1)
        }
    }
    if ($null -eq $bootFreeMB) { $bootFreeMB = $null }

    # --- ccmcache ---------------------------------------------------------
    $cachePath = Join-Path $env:windir 'ccmcache'
    if ($hasSccm) {
        $config = Get-CimInstance -Namespace root\ccm\SoftMgmtAgent -ClassName CacheConfig -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if ($config -and $config.Location) { $cachePath = $config.Location }
    }
    $skipped = @{ Folders = 0; Cabs = 0 }
    $cache = @(Invoke-Section 'ccmcache' {
            if (-not (Test-Path -LiteralPath $cachePath -ErrorAction Stop)) {
                if ($hasSccm) { throw "Cache folder $cachePath was not found." }
                return
            }
            foreach ($folder in Get-ChildItem -LiteralPath $cachePath -Directory -ErrorAction Stop) {
                $cachedOn = if ($folder.LastWriteTime -gt $folder.CreationTime) { $folder.LastWriteTime } else { $folder.CreationTime }
                if ($cachedOn -lt $cutoff) { continue }
                $files = @(Get-ChildItem -LiteralPath $folder.FullName -File -Recurse -ErrorAction Stop |
                        Where-Object { $_.Extension -in '.msu', '.cab', '.exe', '.msp', '.msi', '.psf', '.wim' })
                $kbs = @($files | ForEach-Object { Get-KB $_.Name } | Sort-Object -Unique)
                if ($kbs.Count) {
                    [pscustomobject]@{ Folder = $folder.Name; CachedOn = ConvertTo-ServerTime $cachedOn; KBs = $kbs }
                }
                else { $skipped.Folders++ }
            }
        })

    # --- Installed updates --------------------------------------------------
    $installed = @(Invoke-Section 'Installed updates' {
            Get-CimInstance Win32_QuickFixEngineering -Property HotFixID, InstalledOn -ErrorAction Stop | ForEach-Object {
                $kb = Get-KB $_.HotFixID
                if ($kb) { [pscustomobject]@{ KB = $kb; Source = 'Windows'; Title = $null } }
            }
            # SQL Server, Office and other products register outside of CBS.
            foreach ($path in 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall') {
                $root = $hklm.OpenSubKey($path)
                if (-not $root) { continue }
                foreach ($name in $root.GetSubKeyNames()) {
                    $key = $root.OpenSubKey($name)
                    if (-not $key) { continue }
                    $title = [string]$key.GetValue('DisplayName')
                    $key.Close()
                    $kb = Get-KB "$title $name"
                    if ($kb) { [pscustomobject]@{ KB = $kb; Source = 'Programs'; Title = $title } }
                }
                $root.Close()
            }
            # Exchange security updates and other MSI patches.
            $products = $hklm.OpenSubKey('SOFTWARE\Microsoft\Windows\CurrentVersion\Installer\UserData\S-1-5-18\Products')
            if ($products) {
                foreach ($product in $products.GetSubKeyNames()) {
                    $patches = $products.OpenSubKey("$product\Patches")
                    if (-not $patches) { continue }
                    foreach ($patch in $patches.GetSubKeyNames()) {
                        $key = $patches.OpenSubKey($patch)
                        if (-not $key) { continue }
                        $title = [string]$key.GetValue('DisplayName')
                        $state = $key.GetValue('State')
                        $key.Close()
                        $kb = Get-KB $title
                        if ($kb -and $state -eq 1) { [pscustomobject]@{ KB = $kb; Source = 'MSI patch'; Title = $title } }
                    }
                    $patches.Close()
                }
                $products.Close()
            }
        })

    # --- Install attempts ---------------------------------------------------
    $attempts = @(
        Invoke-Section 'Setup event log' {
            Get-PatchEvent @{ LogName = 'Setup'; ProviderName = 'Microsoft-Windows-Servicing'; Id = 2, 3, 4; StartTime = $cutoff } | ForEach-Object {
                $data = ([xml]$_.ToXml()).Event.UserData.FirstChild
                $kb = Get-KB $data.PackageIdentifier
                # Servicing also logs removal of old staged packages. Only
                # changes towards Installed (5112) are install attempts.
                $target = $data.IntendedPackageStateTextized
                if ($kb -and ($target -eq 'Installed' -or $data.IntendedPackageState -eq '5112')) {
                    [pscustomobject]@{
                        Time = ConvertTo-ServerTime $_.TimeCreated; KB = $kb; Source = 'Setup log'; Title = $null
                        Outcome = switch ($_.Id) { 2 { 'Success' } 3 { 'Failed' } 4 { 'RebootRequired' } }
                        Code = if ($_.Id -eq 3) { ([string]$data.ErrorCode).ToLower() } else { $null }
                    }
                }
            }
        }
        Invoke-Section 'System event log' {
            Get-PatchEvent @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WindowsUpdateClient'; Id = 19, 20; StartTime = $cutoff } | ForEach-Object {
                $data = @{}
                foreach ($node in ([xml]$_.ToXml()).Event.EventData.Data) { $data[$node.Name] = $node.'#text' }
                $kb = Get-KB $data.updateTitle
                if ($kb) {
                    [pscustomobject]@{
                        Time = ConvertTo-ServerTime $_.TimeCreated; KB = $kb; Source = 'System log'; Title = $data.updateTitle
                        Outcome = if ($_.Id -eq 19) { 'Success' } else { 'Failed' }
                        Code = if ($_.Id -eq 20) { ([string]$data.errorCode).ToLower() } else { $null }
                    }
                }
            }
        }
        Invoke-Section 'Windows Update history' {
            $searcher = (New-Object -ComObject Microsoft.Update.Session).CreateUpdateSearcher()
            $total = $searcher.GetTotalHistoryCount()
            if ($total -gt 0) {
                foreach ($entry in $searcher.QueryHistory(0, [math]::Min($total, 500))) {
                    $time = ConvertTo-ServerTime ([datetime]::SpecifyKind($entry.Date, 'Utc'))
                    if ($time -lt $cutoff) { break }
                    $kb = Get-KB $entry.Title
                    # Operation 1 = install. Results: 2 ok, 3 ok with errors, 4 failed, 5 aborted.
                    if ($kb -and $entry.Operation -eq 1 -and $entry.ResultCode -in 2, 3, 4, 5) {
                        $ok = $entry.ResultCode -in 2, 3
                        [pscustomobject]@{
                            Time = $time; KB = $kb; Source = 'WU history'; Title = $entry.Title
                            Outcome = if ($ok) { 'Success' } else { 'Failed' }
                            Code = if (-not $ok) { '0x{0:x8}' -f $entry.HResult } else { $null }
                        }
                    }
                }
            }
        }
    )

    # Logged at the boot that follows a crash, reset or power loss.
    $crashes = @(Invoke-Section 'Unexpected shutdowns' {
            Get-PatchEvent @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 41; StartTime = $cutoff } |
                ForEach-Object { ConvertTo-ServerTime $_.TimeCreated }
        })

    # --- Reboot state -------------------------------------------------------
    $rollups = New-Object System.Collections.Generic.List[object]
    $reboot = Invoke-Section 'Reboot flags' {
        $session = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -ErrorAction Stop
        $renames = @(Get-Property $session 'PendingFileRenameOperations')
        $sources = @(for ($i = 0; $i -lt $renames.Count; $i += 2) { if ($renames[$i]) { $renames[$i] -replace '^\*?\d*\\\?\?\\', '' } })
        $names = 'HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName'
        $active = (Get-ItemProperty "$names\ActiveComputerName" -ErrorAction Stop).ComputerName
        $next = (Get-ItemProperty "$names\ComputerName" -ErrorAction Stop).ComputerName
        $netlogon = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\Netlogon' -ErrorAction SilentlyContinue
        $pendingXml = Get-Item -LiteralPath (Join-Path $env:windir 'WinSxS\pending.xml') -ErrorAction SilentlyContinue
        $pendingSince = if ($pendingXml) { ConvertTo-ServerTime $pendingXml.LastWriteTime } else { $null }
        # CurrentState 96 (0x60) = install pending, 112 (0x70) = installed.
        $waiting = 0
        $packages = $hklm.OpenSubKey("$cbsKey\Packages")
        if ($packages) {
            foreach ($name in $packages.GetSubKeyNames()) {
                $key = $packages.OpenSubKey($name)
                if ($key) {
                    $state = $key.GetValue('CurrentState')
                    if ($state -eq 96) { $waiting++ }
                    # The OS cumulative update, with its build and install date.
                    if ($state -eq 112 -and $name -match '^Package_for_RollupFix~.*~~(\d+\.\d+)') {
                        $ticks = ([int64]$key.GetValue('InstallTimeHigh') -shl 32) -bor ([int64]$key.GetValue('InstallTimeLow') -band 0xffffffffL)
                        if ($ticks -gt 0) {
                            $rollups.Add([pscustomobject]@{ Build = $Matches[1]; InstalledOn = ConvertTo-ServerTime ([datetime]::FromFileTime($ticks)) })
                        }
                    }
                    $key.Close()
                }
            }
            $packages.Close()
        }
        [pscustomobject]@{
            CbsRebootPending  = Test-Path "HKLM:\$cbsKey\RebootPending"
            CbsInProgress     = Test-Path "HKLM:\$cbsKey\RebootInProgress"
            CbsPackages       = $waiting
            WuRebootRequired  = Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'
            PendingXml        = $pendingSince
            FileRenames       = $sources
            ComputerRename    = $active -ne $next
            DomainJoin        = [bool]((Get-Property $netlogon 'JoinDomain') -or (Get-Property $netlogon 'AvoidSpnSet'))
            SccmPending       = $null
        }
    }

    if ($null -eq $reboot) { $reboot = $null }
    $rollup = $rollups | Sort-Object InstalledOn -Descending | Select-Object -First 1
    if ($null -eq $rollup) { $rollup = $null }

    # --- SCCM client --------------------------------------------------------
    $sccm = $null
    if ($hasSccm) {
        $deployed = @(Invoke-Section 'SCCM deployed updates' {
                Get-CimInstance -Namespace root\ccm\ClientSDK -ClassName CCM_SoftwareUpdate -ErrorAction Stop | ForEach-Object {
                    if ($_.ArticleID) {
                        [pscustomobject]@{
                            KB = 'KB' + ($_.ArticleID -replace '\D'); Title = $_.Name; State = [int]$_.EvaluationState
                            Compliance = [int]$_.ComplianceState; Deadline = ConvertTo-ServerTime $_.Deadline
                            Percent = [int]$_.PercentComplete; IgnoresWindow = [bool]$_.OverrideServiceWindows
                            # The unit is undocumented. Windows are at most 1440
                            # minutes, and run times are at least 5 minutes, so
                            # 300 or more can only sensibly be seconds.
                            MaxMinutes = if ($_.MaxExecutionTime -ge 300) { [int]($_.MaxExecutionTime / 60) } else { [int]$_.MaxExecutionTime }
                            Code = if ($_.ErrorCode) { '0x{0:x8}' -f $_.ErrorCode } else { $null }
                        }
                    }
                }
            })
        $interesting = @($RequestedKB) + @($cache | ForEach-Object KBs) + @($attempts | ForEach-Object KB) + @($deployed | ForEach-Object KB)
        $lastScan = $null
        $scan = @(Invoke-Section 'SCCM scan results' {
                Get-CimInstance -Namespace root\ccm\SoftwareUpdates\UpdatesStore -ClassName CCM_UpdateStatus -ErrorAction Stop | ForEach-Object {
                    [pscustomobject]@{
                        KB = 'KB' + $_.Article; Status = $_.Status; Title = $_.Title
                        ScanTime = ConvertTo-ServerTime (Get-Property $_ 'ScanTime')
                    }
                }
            })
        $lastScan = $scan | Where-Object ScanTime | Sort-Object ScanTime -Descending | Select-Object -First 1 -ExpandProperty ScanTime
        if ($null -eq $lastScan) { $lastScan = $null }
        $scan = @($scan | Where-Object { $_.KB -in $interesting -or $_.Status -eq 'Installed' })
        $flag = Invoke-Section 'SCCM reboot state' {
            Invoke-CimMethod -Namespace root\ccm\ClientSDK -ClassName CCM_ClientUtilities -MethodName DetermineIfRebootPending -ErrorAction Stop
        }
        if ($flag -and $reboot) { $reboot.SccmPending = [bool]($flag.RebootPending -or $flag.IsHardRebootPending) }
        # Type 1 = all deployments, 4 = software updates. By default the client
        # ignores type 1 for updates as soon as a type 4 window exists.
        $windows = @(Invoke-Section 'Maintenance windows' {
                $all = @(Get-CimInstance -Namespace root\ccm\ClientSDK -ClassName CCM_ServiceWindow -ErrorAction Stop | Where-Object { $_.Type -in 1, 4 })
                $type = if (@($all | Where-Object Type -eq 4).Count) { 4 } else { 1 }
                $all | Where-Object { $_.Type -eq $type -and $_.EndTime -gt $now } | Sort-Object StartTime | ForEach-Object {
                    [pscustomobject]@{
                        Start = ConvertTo-ServerTime $_.StartTime; End = ConvertTo-ServerTime $_.EndTime
                        Minutes = [int]($_.EndTime - $_.StartTime).TotalMinutes
                    }
                }
            })
        $policy = Invoke-Section 'Update policy' {
            $client = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\CCM\CcmExec' -ErrorAction SilentlyContinue
            $wu = Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' -ErrorAction SilentlyContinue
            $au = Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' -ErrorAction SilentlyContinue
            # A readable policy file starts with "PReg".
            $polState = 'Absent'
            $polPath = Join-Path $env:windir 'System32\GroupPolicy\Machine\Registry.pol'
            if (Test-Path -LiteralPath $polPath) {
                $stream = New-Object System.IO.FileStream($polPath, 'Open', 'Read', 'ReadWrite, Delete')
                try {
                    $bytes = New-Object byte[] 4
                    $read = $stream.Read($bytes, 0, 4)
                    $polState = if ($read -eq 4 -and [System.Text.Encoding]::ASCII.GetString($bytes) -ceq 'PReg') { 'Valid' } else { 'Corrupt' }
                }
                finally { $stream.Dispose() }
            }
            [pscustomobject]@{
                ProvisioningMode = [string]$(if ($client) { Get-Property $client 'ProvisioningMode' }) -eq 'true'
                UpdateServer     = [string]$(if ($wu) { Get-Property $wu 'WUServer' })
                UseServer        = [bool]$(if ($au) { Get-Property $au 'UseWUServer' })
                RegistryPol      = $polState
            }
        }
        if ($null -eq $policy) { $policy = $null }
        $sccm = [pscustomobject]@{
            Version    = (Get-CimInstance -Namespace root\ccm -ClassName SMS_Client -ErrorAction SilentlyContinue).ClientVersion
            LastScan   = $lastScan
            Deployed   = $deployed
            Scan       = $scan
            Windows    = $windows
            Policy     = $policy
        }
    }

    # --- Logs -----------------------------------------------------------------
    $logErrors = @{}
    Invoke-Section 'CBS log' {
        $since = $cutoff.ToString('yyyy-MM-dd HH:mm:ss')
        # Codes that show up constantly on healthy servers: invalid package,
        # unknown feature name, and a benign unpack state.
        $noise = '0x800f0805', '0x800f080c', '0x800f0816'
        $all = @(Get-ChildItem -LiteralPath (Join-Path $env:windir 'Logs\CBS') -Filter 'CBS*' -File -ErrorAction Stop |
                Where-Object { $_.LastWriteTime -ge $cutoff })
        $skipped.Cabs = @($all | Where-Object Extension -eq '.cab').Count
        $files = @($all | Where-Object Extension -eq '.log')
        foreach ($file in $files) {
            $reader = Open-LogReader $file.FullName
            try {
                while ($null -ne ($line = $reader.ReadLine())) {
                    # Real failures are often logged at Info level, so match on
                    # the code as well as the level.
                    $isError = $line.IndexOf(', Error ', [StringComparison]::Ordinal) -eq 19
                    if (-not $isError -and $line.IndexOf('0x80', [StringComparison]::Ordinal) -lt 0) { continue }
                    if ($line.Length -lt 60 -or $line[4] -ne '-' -or [string]::CompareOrdinal($line, 0, $since, 0, 19) -lt 0) { continue }
                    $code = if ($line -match '(?i)\b0x80[0-9a-f]{6}\b') { $Matches[0].ToLower() } else { '' }
                    if ($code -in $noise) { continue }
                    if (-not $isError -and $code -notmatch '^0x(800f0[89]..|8007371.|80070070|800705b4|80070bc9)$') { continue }
                    $time = [datetime]::MinValue
                    if (-not [datetime]::TryParseExact($line.Substring(0, 19), 'yyyy-MM-dd HH:mm:ss', [cultureinfo]::InvariantCulture, 'None', [ref]$time)) { continue }
                    Add-LogError $logErrors 'CBS.log' $time $code ($line.Substring(20) -replace '^\s*\w+\s+', '')
                }
            }
            finally { $reader.Dispose() }
        }
    }
    if ($hasSccm) {
        Invoke-Section 'SCCM client logs' {
            $logPath = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\CCM\Logging\@Global' -ErrorAction SilentlyContinue).LogDirectory
            if (-not $logPath) { $logPath = Join-Path $env:windir 'CCM\Logs' }
            $pattern = New-Object regex '<!\[LOG\[(?<m>.*?)\]LOG\]!><time="(?<t>\d\d:\d\d:\d\d)[^"]*" date="(?<d>[\d-]+)"[^>]*? type="(?<k>\d)"', 'Singleline, Compiled'
            $files = Get-ChildItem -LiteralPath $logPath -Filter '*.log' -File -ErrorAction Stop | Where-Object {
                $_.LastWriteTime -ge $cutoff -and $_.Name -match '^(WUAHandler|UpdatesHandler|UpdatesDeployment|ScanAgent|CAS|ContentTransferManager|DataTransferService|LocationServices|RebootCoordinator)(-\d.*)?\.log$'
            }
            foreach ($file in $files) {
                $reader = Open-LogReader $file.FullName
                try {
                    # One entry at a time: a lazy match over the whole file
                    # could start in one entry and end in a later one.
                    foreach ($entry in ($reader.ReadToEnd() -split '(?=<!\[LOG\[)')) {
                        $match = $pattern.Match($entry)
                        if (-not $match.Success) { continue }
                        # Type 3 = error. Policy conflicts can be logged lower.
                        if ($match.Groups['k'].Value -ne '3' -and $match.Groups['m'].Value -notmatch 'overwritten by a higher authority|Unable to read existing WUA Group Policy') { continue }
                        $time = [datetime]::MinValue
                        if (-not [datetime]::TryParseExact($match.Groups['d'].Value + ' ' + $match.Groups['t'].Value, 'M-d-yyyy HH:mm:ss', [cultureinfo]::InvariantCulture, 'None', [ref]$time)) { continue }
                        if ($time -lt $cutoff) { continue }
                        $message = $match.Groups['m'].Value
                        $code = if ($message -match '(?i)\b0x8[0-9a-f]{7}\b') { $Matches[0].ToLower() } else { '' }
                        Add-LogError $logErrors ($file.Name -replace '-\d.*$', '.log') $time $code $message
                    }
                }
                finally { $reader.Dispose() }
            }
        }
    }

    $store = $null
    if ($CheckComponentStore) {
        $store = Invoke-Section 'Component store' { [string](Repair-WindowsImage -Online -CheckHealth -ErrorAction Stop).ImageHealthState }
    }

    if ($null -eq $store) { $store = $null }

    # Remoting flattens nested objects, so send one CLIXML string instead.
    [System.Management.Automation.PSSerializer]::Serialize([pscustomobject]@{
            CollectedAt    = ConvertTo-ServerTime $now
            System         = $system
            Services       = $services
            BootFreeMB     = $bootFreeMB
            Rollup         = $rollup
            Crashes        = $crashes
            Skipped        = [pscustomobject]$skipped
            Cache          = $cache
            Installed      = $installed
            Attempts       = $attempts
            Reboot         = $reboot
            Sccm           = $sccm
            LogErrors      = @($logErrors.Values | Sort-Object LastSeen -Descending | Select-Object -First 100)
            ComponentStore = $store
            Gaps           = $gaps.ToArray()
        }, 6)
}

function Get-PatchErrorText {
    param([string]$Code)

    if (-not $Code) { return '' }
    if ($script:ErrorCatalog.ContainsKey($Code)) { return $script:ErrorCatalog[$Code][0] }
    $message = ([System.ComponentModel.Win32Exception][Convert]::ToInt32($Code, 16)).Message
    if ($message -like 'Unknown error*') { 'No description available; look the code up' } else { $message }
}

function Get-PatchErrorAction {
    param([string]$Code)

    if ($Code -and $script:ErrorCatalog.ContainsKey($Code)) { $script:ErrorCatalog[$Code][1] }
    else { 'Look up the code and check CBS.log around the time of the failure.' }
}

function Get-UpdateFamily {
    # "2026-11 Cumulative Update for X (KB123) (1.2)" -> month + "Cumulative Update for X".
    # Two updates of one family replace each other month by month.
    param([string]$Title)

    if ($Title -match '^(\d{4}-\d{2})\s+(.+?)\s*\(KB\d+\)') {
        [pscustomobject]@{ Month = $Matches[1]; Name = ($Matches[2] -replace '\s*\bPreview\b', '' -replace '\s+', ' ').Trim() }
    }
}

function Resolve-PatchUpdate {
    # Decides one status per KB from all collected evidence.
    param($Data, [string[]]$KB)

    $lastBoot = if ($Data.System) { $Data.System.LastBoot } else { $null }
    $scan = @(if ($Data.Sccm) { $Data.Sccm.Scan })
    $deployed = @(if ($Data.Sccm) { $Data.Sccm.Deployed })
    $attempts = @($Data.Attempts | Sort-Object Time)
    $installedKBs = @($Data.Installed | ForEach-Object KB)

    $titles = @{}
    foreach ($item in @($scan) + @($deployed) + @($attempts) + @($Data.Installed)) {
        if ($item.Title -and -not $titles.ContainsKey($item.KB)) { $titles[$item.KB] = $item.Title }
    }

    $wanted = if ($KB) { $KB } else {
        @($Data.Cache | ForEach-Object KBs) + @($deployed | ForEach-Object KB) + @($attempts | Where-Object Outcome -ne 'Success' | ForEach-Object KB)
    }
    $wanted = @($wanted | Where-Object { $_ -and ($KB -or $_ -notin $script:IgnoredKBs) } | Sort-Object -Unique)

    $rows = foreach ($id in $wanted) {
        $mine = @($attempts | Where-Object KB -eq $id)
        $last = $mine | Select-Object -Last 1
        $lastFailure = $mine | Where-Object Outcome -eq 'Failed' | Select-Object -Last 1
        $scanRow = $scan | Where-Object KB -eq $id | Sort-Object ScanTime -Descending | Select-Object -First 1
        $deployRow = $deployed | Where-Object KB -eq $id | Select-Object -First 1
        $cacheRows = @($Data.Cache | Where-Object { $_.KBs -contains $id } | Sort-Object CachedOn -Descending)
        $rebootEvent = $mine | Where-Object { $_.Outcome -eq 'RebootRequired' -and $lastBoot -and $_.Time -gt $lastBoot } | Select-Object -Last 1

        $code = $null
        $scanIsNewer = $scanRow -and $last -and $scanRow.ScanTime -and $scanRow.ScanTime -gt $last.Time
        if ($rebootEvent -and -not ($lastFailure -and $lastFailure.Time -gt $rebootEvent.Time)) {
            $status = 'PendingReboot'; $evidence = "Setup log asked for a reboot $($rebootEvent.Time.ToString('yyyy-MM-dd HH:mm')); no boot since"
        }
        elseif ($id -in $installedKBs) {
            $status = 'Installed'; $evidence = 'Listed as installed (' + (@($Data.Installed | Where-Object KB -eq $id | ForEach-Object Source | Sort-Object -Unique) -join ', ') + ')'
        }
        elseif ($scanRow -and $scanRow.Status -eq 'Installed' -and ($scanIsNewer -or -not $last -or $last.Outcome -ne 'Failed')) {
            $status = 'Installed'; $evidence = 'SCCM scan reports installed'
        }
        elseif ($last -and $last.Outcome -eq 'Failed') {
            $status = 'Failed'; $code = $last.Code
            $evidence = "$($last.Source) $($last.Time.ToString('yyyy-MM-dd HH:mm')): $(Get-PatchErrorText $code)"
        }
        elseif ($last -and $scanIsNewer -and $scanRow.Status -eq 'Missing') {
            $status = 'Missing'; $evidence = 'Install was logged as successful, but a later scan says missing (possible rollback)'
        }
        elseif ($last) {
            $status = 'Installed'; $evidence = "$($last.Source) logged success $($last.Time.ToString('yyyy-MM-dd HH:mm'))"
        }
        elseif ($deployRow -and $deployRow.State -in 8, 9, 10) {
            $status = 'PendingReboot'; $evidence = 'SCCM reports it is waiting for a reboot'
        }
        elseif ($deployRow -and $deployRow.State -eq 12) {
            $status = 'Installed'; $evidence = 'SCCM reports the install is complete'
        }
        elseif ($deployRow -and $script:ActiveStates.ContainsKey([int]$deployRow.State)) {
            $status = 'InProgress'; $evidence = "SCCM is $($script:ActiveStates[[int]$deployRow.State])" + $(if ($deployRow.Percent) { " ($($deployRow.Percent)%)" })
        }
        elseif ($deployRow -and $deployRow.State -eq 13) {
            $status = 'Failed'; $code = $deployRow.Code; $evidence = "SCCM: $(Get-PatchErrorText $code)"
        }
        elseif (($deployRow -and $deployRow.Compliance -eq 0) -or ($scanRow -and $scanRow.Status -eq 'Missing')) {
            $status = 'Missing'
            $evidence = if ($deployRow -and $script:WaitingStates.ContainsKey([int]$deployRow.State)) { $script:WaitingStates[[int]$deployRow.State] }
            elseif ($deployRow -and $deployRow.Deadline -and $deployRow.Deadline -gt $Data.CollectedAt) { "Deployed, not started; deadline $($deployRow.Deadline.ToString('yyyy-MM-dd HH:mm'))" }
            elseif ($deployRow -and $deployRow.Deadline) { "Deployed, not started although the deadline passed $($deployRow.Deadline.ToString('yyyy-MM-dd HH:mm'))" }
            elseif ($deployRow) { 'Deployed by SCCM, not started; no deadline set' }
            else { 'SCCM scan says it is needed' }
        }
        else {
            $status = 'Unverified'; $evidence = 'No install, failure or scan record found'
        }

        [pscustomobject]@{
            PSTypeName  = 'PatchInfo.Update'
            KB          = $id
            Status      = $status
            CachedOn    = if ($cacheRows.Count) { $cacheRows[0].CachedOn } else { $null }
            LastAttempt = if ($last) { $last.Time } else { $null }
            ErrorCode   = $code
            Evidence    = $evidence
            Title       = $titles[$id]
        }
    }
    $rows = @($rows)

    # A failed or missing older cumulative no longer matters once a later one
    # of the same family is on the server.
    $done = @($rows | Where-Object Status -eq 'Installed' | ForEach-Object KB) + $installedKBs +
        @($scan | Where-Object Status -eq 'Installed' | ForEach-Object KB) + @($attempts | Where-Object Outcome -eq 'Success' | ForEach-Object KB)
    $done = @($done | Sort-Object -Unique | Where-Object { $_ -notin @($rows | Where-Object Status -ne 'Installed' | ForEach-Object KB) })
    foreach ($row in $rows | Where-Object Status -in 'Failed', 'Missing', 'Unverified') {
        $family = Get-UpdateFamily $row.Title
        $newer = if ($family) {
            $done | Where-Object {
                $other = Get-UpdateFamily $titles[$_]
                $other -and $other.Name -eq $family.Name -and $other.Month -gt $family.Month
            } | Select-Object -First 1
        }
        if ($newer) {
            $row.Status = 'Superseded'; $row.Evidence = "Replaced by $newer, which is installed"; $row.ErrorCode = $null
        }
        elseif ($row.Status -eq 'Unverified') {
            # Checkpoint updates and per-version .NET packages share a folder
            # with the update that was actually needed.
            $partner = $Data.Cache | Where-Object { $_.KBs -contains $row.KB } | ForEach-Object KBs | Where-Object { $_ -in $done } | Select-Object -First 1
            if ($partner) { $row.Status = 'Bundled'; $row.Evidence = "Shipped with $partner, which is installed" }
        }
    }
    $rows
}

function ConvertTo-PatchFinding {
    param([string]$Level, [string]$Detail, [string]$Action)
    [pscustomobject]@{ Level = $Level; Detail = $Detail; Action = $Action }
}

function ConvertTo-PatchReport {
    # Turns collected data into a verdict. Pure logic, no remote calls.
    param([string]$ServerName, $Data, [int]$Days, [string[]]$KB)

    $now = $Data.CollectedAt
    $lastBoot = if ($Data.System) { $Data.System.LastBoot } else { $null }
    $updates = @(Resolve-PatchUpdate -Data $Data -KB $KB)
    $failed = @($updates | Where-Object Status -eq 'Failed')
    $missing = @($updates | Where-Object Status -in 'Missing', 'InProgress')
    $pending = @($updates | Where-Object Status -eq 'PendingReboot')
    $unverified = @($updates | Where-Object Status -eq 'Unverified')
    $findings = [System.Collections.Generic.List[object]]::new()
    $state = @{ Reboot = $false; Stale = $false; Sccm = $false; Fault = $false; Review = $false; Behind = $false }

    foreach ($row in $failed) {
        $findings.Add((ConvertTo-PatchFinding FAIL "$($row.KB) failed to install $($row.ErrorCode) - $($row.Evidence)" (Get-PatchErrorAction $row.ErrorCode)))
    }

    if ($Data.Reboot) {
        $flags = $Data.Reboot
        $reasons = @(
            if ($flags.CbsRebootPending -or $flags.CbsInProgress) { 'Windows servicing (CBS)' }
            if ($flags.WuRebootRequired) { 'Windows Update' }
            if ($pending.Count) { 'updates waiting: ' + (@($pending | ForEach-Object KB) -join ', ') }
            if ($flags.ComputerRename) { 'computer rename' }
            if ($flags.DomainJoin) { 'domain join' }
        )
        if ($flags.CbsPackages -and -not $reasons.Count) {
            $state.Review = $true
            $findings.Add((ConvertTo-PatchFinding WARN "$($flags.CbsPackages) package(s) are still waiting to install, but Windows is not asking for a reboot" 'Reboot once. If the count stays, servicing may be stuck.'))
        }
        if ($flags.PendingXml -and $lastBoot -and $flags.PendingXml -lt $lastBoot) {
            $state.Fault = $true
            $findings.Add((ConvertTo-PatchFinding FAIL "pending.xml from $($flags.PendingXml.ToString('yyyy-MM-dd HH:mm')) survived the last boot; servicing may be stuck" 'Reboot once more. If it is still there, repair servicing before patching; do not delete the file.'))
        }
        if ($reasons.Count) {
            $state.Reboot = $true
            $findings.Add((ConvertTo-PatchFinding WARN "Reboot genuinely required: $($reasons -join '; ')" 'Reboot the server, then run an SCCM software update scan.'))
        }
        elseif ($flags.SccmPending) {
            $state.Stale = $true
            $findings.Add((ConvertTo-PatchFinding WARN 'Only the SCCM client says a reboot is pending; Windows does not' 'Likely a stale flag. Restart the CcmExec service and rescan; reboot if it returns.'))
        }
        if (@($flags.FileRenames).Count -and -not $reasons.Count) {
            $findings.Add((ConvertTo-PatchFinding INFO "$(@($flags.FileRenames).Count) file rename(s) queued for next boot, e.g. $(@($flags.FileRenames)[0])" 'Common and usually harmless, but some tools report it as a pending reboot.'))
        }
    }

    if ($missing.Count) {
        $findings.Add((ConvertTo-PatchFinding WARN "Not installed: $(@($missing | ForEach-Object KB) -join ', ')" 'The Evidence column shows what each one is waiting for.'))

        # An update only starts if its run time plus 5 minutes fits the window.
        $windows = @(if ($Data.Sccm) { $Data.Sccm.Windows })
        $tooLong = @(if ($windows.Count) {
                $longest = ($windows | Measure-Object Minutes -Maximum).Maximum
                $Data.Sccm.Deployed | Where-Object { $_.KB -in @($missing | ForEach-Object KB) -and -not $_.IgnoresWindow -and $_.MaxMinutes + 5 -gt $longest }
            })
        if ($tooLong.Count) {
            $names = @($tooLong | ForEach-Object { "$($_.KB) ($($_.MaxMinutes) min)" }) -join ', '
            $findings.Add((ConvertTo-PatchFinding FAIL "Maintenance window is too short: longest is $longest min, but SCCM reserves the maximum run time plus 5 min for $names" 'Extend the window or lower the maximum run time of the update in SCCM.'))
        }
    }

    # Download errors matter only while there is something left to download.
    $outstanding = $missing.Count -or -not @($Data.Cache).Count
    $contentError = $Data.LogErrors | Where-Object { $_.Source -in 'CAS.log', 'ContentTransferManager.log', 'DataTransferService.log', 'LocationServices.log' } |
        Sort-Object LastSeen -Descending | Select-Object -First 1
    if ($outstanding -and $contentError -and ($now - $contentError.LastSeen).TotalDays -le 7) {
        $state.Sccm = $true
        $findings.Add((ConvertTo-PatchFinding WARN "Content download problem in $($contentError.Source) $($contentError.LastSeen.ToString('yyyy-MM-dd HH:mm')): $($contentError.Code) $($contentError.Message)" 'Check that the content is on the distribution point and the server is in a boundary group.'))
    }

    # Judged from this server alone, since there is no catalog to compare with.
    if ($Data.Rollup) {
        $age = [int][math]::Floor(($now - $Data.Rollup.InstalledOn).TotalDays)
        if ($age -gt $script:MaxRollupAgeDays) {
            $state.Behind = $true
            $findings.Add((ConvertTo-PatchFinding WARN "Last Windows cumulative update ($($Data.Rollup.Build)) was installed $age days ago, on $($Data.Rollup.InstalledOn.ToString('yyyy-MM-dd'))" 'At least one monthly update was probably missed. Check that the server is in the right collection and the deployment is active.'))
        }
    }

    foreach ($crash in $Data.Crashes) {
        $nearby = $Data.Attempts | Where-Object { $_.KB -notin $script:IgnoredKBs -and [math]::Abs(($_.Time - $crash).TotalHours) -le 2 } | Select-Object -First 1
        if ($nearby) {
            $state.Review = $true
            $findings.Add((ConvertTo-PatchFinding WARN "Unexpected shutdown or reset around $($crash.ToString('yyyy-MM-dd HH:mm')), within 2 hours of patching ($($nearby.KB))" 'Check whether the VM was reset or its host failed. Use -CheckComponentStore to rule out corruption.'))
        }
    }
    if ($null -ne $Data.BootFreeMB -and $Data.BootFreeMB -lt 15) {
        $state.Fault = $true
        $findings.Add((ConvertTo-PatchFinding FAIL "Boot (EFI/System Reserved) partition has only $($Data.BootFreeMB) MB free" 'Updates can fail with 0x800f0922 below about 15 MB. Free up or extend the partition.'))
    }
    if ($unverified.Count) {
        $state.Review = $true
        $findings.Add((ConvertTo-PatchFinding WARN "Could not confirm: $(@($unverified | ForEach-Object KB) -join ', ')" 'May not apply to this server. Check its applicability in the SCCM console.'))
    }

    $ccmExec = $Data.Services | Where-Object Name -eq 'CcmExec' | Select-Object -First 1
    if (-not $ccmExec) {
        $state.Sccm = $true
        $findings.Add((ConvertTo-PatchFinding WARN 'SCCM client is not installed' 'Install the client, or confirm the server is patched another way.'))
    }
    elseif ($ccmExec.Status -ne 'Running') {
        $state.Sccm = $true
        $findings.Add((ConvertTo-PatchFinding FAIL "SCCM client service is $($ccmExec.Status)" 'Start CcmExec and check why it stopped.'))
    }
    elseif ($Data.Sccm.LastScan -and ($now - $Data.Sccm.LastScan).TotalDays -gt 7) {
        $state.Sccm = $true
        $findings.Add((ConvertTo-PatchFinding WARN "Last SCCM update scan was $($Data.Sccm.LastScan.ToString('yyyy-MM-dd')), more than 7 days ago" 'Run the software update scan cycle and check WUAHandler.log.'))
    }
    $policy = if ($Data.Sccm) { $Data.Sccm.Policy } else { $null }
    if ($policy) {
        if ($policy.ProvisioningMode) {
            $state.Sccm = $true
            $findings.Add((ConvertTo-PatchFinding FAIL 'SCCM client is stuck in provisioning mode, so it may not receive policy' 'Run the SMS_Client method SetClientProvisioningMode with false. Changing the registry value alone is not enough.'))
        }
        if ($policy.RegistryPol -eq 'Corrupt') {
            $state.Sccm = $true
            $findings.Add((ConvertTo-PatchFinding FAIL 'Local Group Policy file Registry.pol is corrupt, which breaks update scans' 'Rename C:\Windows\System32\GroupPolicy\Machine\Registry.pol, restart CcmExec, then rescan.'))
        }
        if (-not $policy.UpdateServer -or -not $policy.UseServer) {
            $state.Sccm = $true
            $findings.Add((ConvertTo-PatchFinding WARN 'Windows Update is not pointed at a software update point' 'Run a software update scan. If the policy does not come back, check for a conflicting GPO.'))
        }
    }
    foreach ($service in $Data.Services | Where-Object { $_.StartType -eq 'Disabled' }) {
        $state.Fault = $true
        $findings.Add((ConvertTo-PatchFinding FAIL "Service $($service.Name) is disabled" 'Set it back to its default start type; patching depends on it.'))
    }

    # A scan error only matters if nothing has scanned successfully since.
    $scanError = $Data.LogErrors | Where-Object { $_.Source -in 'WUAHandler.log', 'ScanAgent.log' } | Sort-Object LastSeen -Descending | Select-Object -First 1
    if ($scanError -and ($now - $scanError.LastSeen).TotalDays -le 7 -and -not ($Data.Sccm -and $Data.Sccm.LastScan -and $Data.Sccm.LastScan -gt $scanError.LastSeen)) {
        $state.Sccm = $true
        $findings.Add((ConvertTo-PatchFinding WARN "SCCM update scan is failing $($scanError.Code) - $(if ($scanError.Code) { Get-PatchErrorText $scanError.Code } else { $scanError.Message })" $(if ($script:ErrorCatalog.ContainsKey([string]$scanError.Code)) { Get-PatchErrorAction $scanError.Code } else { 'Check WUAHandler.log and WSUS policy settings.' })))
    }

    # Corruption errors only matter if no update has installed since.
    $lastSuccess = $Data.Attempts | Where-Object { $_.Outcome -eq 'Success' -and $_.KB -notin $script:IgnoredKBs } | Sort-Object Time | Select-Object -Last 1
    $corruption = $Data.LogErrors | Where-Object { $_.Source -eq 'CBS.log' -and $_.Code -in '0x80073712', '0x800f0831', '0x800f081f' } | Sort-Object LastSeen -Descending | Select-Object -First 1
    if ($corruption -and (-not $lastSuccess -or $corruption.LastSeen -gt $lastSuccess.Time)) {
        $state.Review = $true
        $findings.Add((ConvertTo-PatchFinding WARN "CBS.log $($corruption.LastSeen.ToString('yyyy-MM-dd HH:mm')) $($corruption.Code) - $(Get-PatchErrorText $corruption.Code)" 'Confirm with -CheckComponentStore before repairing.'))
    }
    if ($Data.ComponentStore -and $Data.ComponentStore -ne 'Healthy') {
        $state.Fault = $true
        $findings.Add((ConvertTo-PatchFinding FAIL "Component store is $($Data.ComponentStore)" $script:RepairAdvice))
    }
    if ($Data.System -and $Data.System.FreeGB -lt 10) {
        $low = $Data.System.FreeGB -lt 5
        if ($low) { $state.Fault = $true }
        $findings.Add((ConvertTo-PatchFinding $(if ($low) { 'FAIL' } else { 'WARN' }) "System drive has $($Data.System.FreeGB) GB free" 'Cumulative updates need several GB. Free up space.'))
    }
    $nothingCached = -not $KB -and -not @($Data.Cache).Count -and 'ccmcache' -notin @($Data.Gaps | ForEach-Object Area)
    if ($nothingCached -and $ccmExec) {
        $state.Review = $true
        $findings.Add((ConvertTo-PatchFinding WARN "No update content reached ccmcache in the last $Days days" 'Check collection membership, the deployment and distribution point content.'))
    }

    $notes = @(
        if ($Data.Skipped.Folders) { [pscustomobject]@{ Area = 'Cached content'; Detail = "$($Data.Skipped.Folders) recent folder(s) have no KB number in any file name (usually applications)" } }
        if ($Data.Skipped.Cabs) { [pscustomobject]@{ Area = 'Older CBS logs'; Detail = "$($Data.Skipped.Cabs) compressed .cab file(s) were not read" } }
    )

    # Without these, "no problem found" would only mean "could not look".
    $essential = @($Data.Gaps | Where-Object Area -in 'System', 'ccmcache', 'Installed updates', 'Setup event log', 'System event log', 'Reboot flags')

    $verdict, $summary = if ($failed.Count) { 'PatchFailed', "$($failed.Count) update(s) failed to install" }
    elseif ($state.Fault) { 'ServerFault', 'A server-side problem can block patching' }
    elseif ($state.Reboot) { 'RebootRequired', 'Server needs a reboot to finish' }
    elseif ($missing.Count) { 'UpdatesMissing', "$($missing.Count) update(s) not installed, no failure logged" }
    elseif ($essential.Count) { 'Incomplete', 'Some checks could not run; see Not checked' }
    elseif ($state.Sccm) { 'SccmIssue', 'No failed updates on the server; the SCCM client needs attention' }
    elseif ($state.Behind) { 'OutOfDate', 'No failure logged, but the server is behind on Windows updates' }
    elseif ($state.Stale) { 'StaleRebootFlag', 'Server is fine; SCCM is holding an old reboot flag' }
    elseif ($state.Review) { 'Review', 'No failure found, but something needs a look' }
    else { 'Healthy', 'No patching problem found on this server' }

    [pscustomobject]@{
        PSTypeName   = 'PatchInfo.Report'
        ServerName   = $ServerName
        Verdict      = $verdict
        Summary      = $summary
        OS           = if ($Data.System) { $Data.System.OS } else { $null }
        Build        = if ($Data.System) { $Data.System.Build } else { $null }
        LastBoot     = $lastBoot
        FreeGB       = if ($Data.System) { $Data.System.FreeGB } else { $null }
        SccmVersion  = if ($Data.Sccm) { $Data.Sccm.Version } else { $null }
        LastScan     = if ($Data.Sccm) { $Data.Sccm.LastScan } else { $null }
        NextWindow   = if ($Data.Sccm) { $Data.Sccm.Windows | Select-Object -First 1 } else { $null }
        UpdateServer = if ($policy) { $policy.UpdateServer } else { $null }
        LastRollup   = $Data.Rollup
        Days         = $Days
        CachedCount  = @($updates | Where-Object CachedOn).Count
        FailedCount  = $failed.Count
        MissingCount = $missing.Count
        Findings     = $findings.ToArray()
        Updates      = $updates
        RebootFlags  = $Data.Reboot
        LogErrors    = @($Data.LogErrors)
        NotChecked   = @($Data.Gaps) + $notes
        CollectedAt  = $now
    }
}

function ConvertTo-UnreachableReport {
    param([string]$ServerName, [string]$Message, [bool]$UsedCredential)

    $denied = $Message -match 'Access is denied'
    # WinRM appends a paragraph of generic help to every error.
    $Message = ($Message -replace "\s+", " " -replace "^Connecting to remote server .*? failed with the following error message : ", "" -replace " (Use winrm\.cmd|You can get more|For more information).*$", "").Trim()
    $action = if ($denied -and -not $UsedCredential) { 'Retry with -Credential. Domain controllers need a domain admin level account.' }
    elseif ($denied) { 'The supplied account has no remote admin rights on this server.' }
    else { 'Check that the server is up, the name resolves, and WinRM (TCP 5985) is open from here.' }
    [pscustomobject]@{
        PSTypeName = 'PatchInfo.Report'; ServerName = $ServerName; Verdict = 'Unreachable'
        Summary = if ($denied) { 'Access denied' } else { 'Could not connect' }
        OS = $null; Build = $null; LastBoot = $null; FreeGB = $null; SccmVersion = $null; LastScan = $null; NextWindow = $null; UpdateServer = $null; LastRollup = $null; Days = $null
        CachedCount = $null; FailedCount = $null; MissingCount = $null
        Findings = @(ConvertTo-PatchFinding FAIL $Message $action)
        Updates = @(); RebootFlags = $null; LogErrors = @(); NotChecked = @(); CollectedAt = $null
    }
}

function Split-Text {
    param([string]$Text, [int]$Width)

    $line = ''
    foreach ($word in $Text -split '\s+') {
        while ($word.Length -gt $Width) {
            if ($line) { $line; $line = '' }
            $word.Substring(0, $Width)
            $word = $word.Substring($Width)
        }
        if ($line -and $line.Length + 1 + $word.Length -gt $Width) { $line; $line = $word }
        else { $line = "$line $word".Trim() }
    }
    if ($line) { $line }
}

function Format-PatchReport {
    # Builds the console view. Plain text so it can be pasted into a ticket.
    param($Report)

    $width = 100
    $out = [System.Collections.Generic.List[string]]::new()
    $rule = '=' * $width
    $verdict = $Report.Verdict -creplace '(?<=[a-z])(?=[A-Z])', ' '
    $out.Add($rule)
    $out.Add(" $($Report.ServerName)".PadRight($width - $verdict.Length - 1) + $verdict.ToUpper())
    $out.Add(" $($Report.Summary)")
    $out.Add($rule)

    if ($Report.OS) {
        $out.Add(" OS         $($Report.OS) ($($Report.Build))")
        $age = [int][math]::Floor(($Report.CollectedAt - $Report.LastBoot).TotalDays)
        $out.Add(" Last boot  $($Report.LastBoot.ToString('yyyy-MM-dd HH:mm')) ($age days ago)    C: free  $($Report.FreeGB) GB")
        if ($Report.LastRollup) { $out.Add(" Last CU    $($Report.LastRollup.Build) installed $($Report.LastRollup.InstalledOn.ToString('yyyy-MM-dd HH:mm'))") }
    }
    if ($Report.SccmVersion) {
        $scan = if ($Report.LastScan) { $Report.LastScan.ToString('yyyy-MM-dd HH:mm') } else { 'unknown' }
        $window = if ($Report.NextWindow) { $Report.NextWindow.Start.ToString('yyyy-MM-dd HH:mm') } else { 'none set' }
        $out.Add(" SCCM       client $($Report.SccmVersion)    last scan $scan    next window $window")
    }

    if ($Report.Findings.Count) {
        $out.Add(''); $out.Add(' FINDINGS')
        $rank = @{ FAIL = 0; WARN = 1; INFO = 2 }
        foreach ($finding in $Report.Findings | Sort-Object { $rank[$_.Level] }) {
            $lines = @(Split-Text $finding.Detail ($width - 9))
            $out.Add("  [$($finding.Level)] $($lines[0])")
            foreach ($line in $lines | Select-Object -Skip 1) { $out.Add("         $line") }
            $first = $true
            foreach ($line in Split-Text $finding.Action ($width - 12)) {
                $out.Add($(if ($first) { "         -> $line" } else { "            $line" })); $first = $false
            }
        }
    }

    if ($Report.Updates.Count) {
        $out.Add(''); $out.Add(" UPDATES (last $($Report.Days) days)")
        $out.Add(('  {0,-10} {1,-14} {2,-11} {3}' -f 'KB', 'Status', 'Cached', 'Evidence'))
        $rank = @{ Failed = 0; PendingReboot = 1; Missing = 2; InProgress = 3; Unverified = 4 }
        $sorted = $Report.Updates | Sort-Object { if ($rank.ContainsKey($_.Status)) { $rank[$_.Status] } else { 9 } }, KB
        foreach ($row in $sorted) {
            $cached = if ($row.CachedOn) { $row.CachedOn.ToString('yyyy-MM-dd') } else { '-' }
            $lines = @(Split-Text "$($row.ErrorCode) $($row.Evidence)".Trim() ($width - 40))
            $out.Add(('  {0,-10} {1,-14} {2,-11} {3}' -f $row.KB, $row.Status, $cached, $lines[0]))
            foreach ($line in $lines | Select-Object -Skip 1) { $out.Add((' ' * 40) + $line) }
        }
    }

    if ($Report.RebootFlags) {
        $flags = $Report.RebootFlags
        $mark = { param($Value) if ($null -eq $Value) { 'n/a' } elseif ($Value) { 'YES' } else { 'no' } }
        $out.Add(''); $out.Add(' REBOOT FLAGS')
        $out.Add(('  Servicing {0} | Windows Update {1} | SCCM {2} | pending.xml {3} | File renames {4} | Rename/join {5}' -f
                (& $mark ($flags.CbsRebootPending -or $flags.CbsInProgress)), (& $mark $flags.WuRebootRequired), (& $mark $flags.SccmPending),
                (& $mark ([bool]$flags.PendingXml)), @($flags.FileRenames).Count, (& $mark ($flags.ComputerRename -or $flags.DomainJoin))))
    }

    if ($Report.LogErrors.Count) {
        $shown = @($Report.LogErrors | Sort-Object LastSeen -Descending | Select-Object -First 5)
        $out.Add(''); $out.Add(" RECENT LOG ERRORS ($($shown.Count) of $($Report.LogErrors.Count); use -View LogError for all)")
        foreach ($entry in $shown) {
            $text = "$($entry.Code) $($entry.Message)".Trim()
            $head = '  {0}  {1,-18} x{2,-4} ' -f $entry.LastSeen.ToString('MM-dd HH:mm'), $entry.Source, $entry.Count
            $room = $width - $head.Length
            if ($text.Length -gt $room) { $text = $text.Substring(0, $room - 3) + '...' }
            $out.Add($head + $text)
        }
    }

    if ($Report.NotChecked.Count) {
        $out.Add(''); $out.Add(' NOT CHECKED')
        foreach ($gap in $Report.NotChecked) {
            $lines = @(Split-Text "$($gap.Area): $($gap.Detail)" ($width - 4))
            foreach ($line in $lines) { $out.Add("  $line") }
        }
    }
    $out.Add('')
    $out -join [Environment]::NewLine
}

function Get-PatchInfo {
    <#
    .SYNOPSIS
    Shows why a server was reported as unable to patch, and whether the report is real.

    .DESCRIPTION
    Finds the KBs that SCCM downloaded to ccmcache recently and compares them with
    what is installed, then checks install failures, reboot flags, SCCM client
    state, update policy, maintenance windows, servicing logs and disk space. Each
    server gets one verdict, the findings behind it and a suggested next step.

    Everything is read from the server itself. No internet access is needed on
    either side, so "out of date" is judged by age, not against a catalog.

    The command is read-only. It runs over PowerShell remoting (WinRM), and
    several servers are queried in parallel.

    Verdicts:
    Healthy          No patching problem found.
    StaleRebootFlag  Only the SCCM client thinks a reboot is pending.
    SccmIssue        The SCCM client is stopped, missing or not scanning.
    RebootRequired   Windows itself is waiting for a reboot.
    UpdatesMissing   Updates are not installed, but no failure was logged.
    PatchFailed      One or more updates failed to install.
    ServerFault      Low disk, disabled service, corrupt store or stuck servicing.
    OutOfDate        No failure, but no Windows cumulative update for over 40 days.
    Review           No failure found, but something could not be confirmed.
    Incomplete       Key checks could not run, usually because of permissions.
    Unreachable      Could not connect.

    .PARAMETER ServerName
    One or more server names. Accepts pipeline input. Defaults to this computer.

    .PARAMETER Credential
    Alternate account for the connection, for example for domain controllers.

    .PARAMETER Days
    How far back to look in ccmcache, events and logs. Default 30.

    .PARAMETER KB
    Report on these KBs only, whether or not they are in ccmcache.

    .PARAMETER View
    Report    Readable report per server. This is the default.
    Summary   One table row per server.
    Update    One row per KB.
    LogError  One row per distinct log error.

    .PARAMETER CheckComponentStore
    Also asks DISM whether the component store is flagged as corrupt.

    .PARAMETER ThrottleLimit
    How many servers to query at the same time. Default 32.

    .EXAMPLE
    Get-PatchInfo -ServerName server.domain.com

    .EXAMPLE
    Get-PatchInfo -ServerName dc01.domain.com -Credential (Get-Credential)

    .EXAMPLE
    Get-Content .\servers.txt | Get-PatchInfo -View Summary

    .EXAMPLE
    Get-PatchInfo server.domain.com -KB KB5031364

    .EXAMPLE
    Get-PatchInfo server1, server2 -View Update | Export-Csv .\updates.csv -NoTypeInformation

    .OUTPUTS
    PatchInfo.Report, PatchInfo.Summary, PatchInfo.Update or PatchInfo.LogError
    #>
    [CmdletBinding()]
    param(
        [Parameter(Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('ComputerName', 'CN', 'Name')]
        [ValidateNotNullOrEmpty()]
        [string[]]$ServerName = @($env:COMPUTERNAME),

        [System.Management.Automation.Credential()]
        [pscredential]$Credential = [pscredential]::Empty,

        [ValidateRange(1, 365)]
        [int]$Days = 30,

        [ValidatePattern('^(?i)(KB)?\d{6,8}$')]
        [string[]]$KB,

        [ValidateSet('Report', 'Summary', 'Update', 'LogError')]
        [string]$View = 'Report',

        [switch]$CheckComponentStore,

        [ValidateRange(1, 256)]
        [int]$ThrottleLimit = 32
    )

    begin {
        $targets = [System.Collections.Generic.List[string]]::new()
    }

    process {
        foreach ($name in $ServerName) {
            $name = $name.Trim()
            if ($name -and $name -notin $targets) { $targets.Add($name) }
        }
    }

    end {
        $kbList = @($KB | Where-Object { $_ } | ForEach-Object { 'KB' + ($_ -replace '\D') })
        $useCredential = $Credential -ne [pscredential]::Empty
        $arguments = @($Days, $kbList, [bool]$CheckComponentStore)

        $local = @($targets | Where-Object { -not $useCredential -and $_ -in '.', 'localhost', $env:COMPUTERNAME })
        $remote = @($targets | Where-Object { $_ -notin $local })

        $reports = @(
            foreach ($name in $local) {
                $data = [System.Management.Automation.PSSerializer]::Deserialize((& $script:Collector @arguments))
                ConvertTo-PatchReport -ServerName $env:COMPUTERNAME -Data $data -Days $Days -KB $kbList
            }
            if ($remote.Count) {
                $parameters = @{
                    ComputerName  = $remote
                    ScriptBlock   = $script:Collector
                    ArgumentList  = $arguments
                    ThrottleLimit = $ThrottleLimit
                    SessionOption = New-PSSessionOption -OpenTimeout 30000 -OperationTimeout 300000
                    ErrorAction   = 'SilentlyContinue'
                    ErrorVariable = 'remoteErrors'
                }
                if ($useCredential) { $parameters.Credential = $Credential }
                $remoteErrors = @()
                $results = @{}
                foreach ($result in Invoke-Command @parameters) { $results[$result.PSComputerName] = $result }

                foreach ($name in $remote) {
                    if ($results.ContainsKey($name)) {
                        $data = [System.Management.Automation.PSSerializer]::Deserialize([string]$results[$name])
                        ConvertTo-PatchReport -ServerName $name -Data $data -Days $Days -KB $kbList
                    }
                    else {
                        $problem = $remoteErrors | Where-Object {
                            "$($_.TargetObject)" -eq $name -or ($_.PSObject.Properties['OriginInfo'] -and $_.OriginInfo.PSComputerName -eq $name)
                        } | Select-Object -First 1
                        $message = if ($problem) { $problem.Exception.Message } else { 'No data was returned.' }
                        ConvertTo-UnreachableReport -ServerName $name -Message $message -UsedCredential $useCredential
                    }
                }
            }
        )

        foreach ($report in $reports) {
            switch ($View) {
                'Report' { $report }
                'Summary' { $report.PSObject.TypeNames.Insert(0, 'PatchInfo.Summary'); $report }
                default {
                    if ($report.Verdict -eq 'Unreachable') {
                        Write-Error "$($report.ServerName): $($report.Findings[0].Detail)" -TargetObject $report.ServerName
                        continue
                    }
                    $items = if ($View -eq 'Update') { $report.Updates } else { $report.LogErrors }
                    foreach ($item in $items) {
                        $row = $item | Select-Object @{ Name = 'ServerName'; Expression = { $report.ServerName } }, *
                        $row.PSObject.TypeNames.Insert(0, "PatchInfo.$View")
                        $row
                    }
                }
            }
        }
    }
}

Export-ModuleMember -Function Get-PatchInfo
