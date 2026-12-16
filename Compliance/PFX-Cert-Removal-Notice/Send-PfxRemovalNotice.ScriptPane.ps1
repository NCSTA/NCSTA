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

# ==========================================================
# FUNCTIONS (generated from modules\PfxRemovalNotice\PfxRemovalNotice.psm1)
# ==========================================================
function Get-PfxNoticeDefaultConfig {
    <#
    .SYNOPSIS
        Returns the default settings. Any key can be overridden by the
        settings block at the top of the script pane or by a config .psd1.
    #>
    [CmdletBinding()]
    param()

    return @{
        # Input and output
        InputPath           = ''          # Absolute path to the SCCM export (.csv or .xlsx)
        WorksheetName       = ''          # .xlsx only. Blank = first worksheet
        OutputRoot          = ''          # Absolute folder. Logs\ and Output\ are created under it

        # Run mode: 'DryRun' writes .html and .eml files only. 'Send' emails owners.
        Mode                = 'DryRun'

        # Optional safety net: when set, every email goes to this one address
        # instead of the owners. The subject starts with [TEST] and a banner
        # lists the real recipients.
        TestRecipient       = ''

        # SMTP
        SmtpServer          = 'smtp.example.com'
        SmtpPort            = 25
        SmtpTimeoutSeconds  = 30
        UseSsl              = $false
        From                = 'windows-gpo-team@example.com'
        FromDisplayName     = 'Windows GPO Team'
        ReplyTo             = ''          # Blank = same as From
        Cc                  = @()
        Bcc                 = @()
        DelayBetweenSendsMs = 0

        # Wording
        TeamName            = 'Windows GPO Team'
        ComplianceTeamName  = 'the Compliance team'
        ResponseDays        = 14
        Severity            = 'CAT II'    # Shown in the summary strip
        MaxRowsInBody       = 0           # 0 = list every file in the email body
        AttachmentPrefix    = 'PFX-Findings'

        # Windows Server STIG rule for "software certificate installation
        # files removed", by OS version found in the Caption column.
        StigMap             = @(
            @{ Match = '2025'; RuleId = 'WN25-00-000240'; VulnId = 'V-278008' },
            @{ Match = '2022'; RuleId = 'WN22-00-000240'; VulnId = 'V-254261' },
            @{ Match = '2019'; RuleId = 'WN19-00-000240'; VulnId = 'V-205852' },
            @{ Match = '2016'; RuleId = '';               VulnId = 'V-224842' }
        )
    }
}

function Merge-PfxNoticeConfig {
    <#
    .SYNOPSIS
        Overlays user settings on the defaults and validates the result.
    #>
    [CmdletBinding()]
    param(
        [hashtable]$Config
    )

    $merged = Get-PfxNoticeDefaultConfig
    if ($null -ne $Config) {
        foreach ($key in @($Config.Keys)) {
            if (-not $merged.ContainsKey($key)) {
                throw "Unknown setting '$key'. Check the spelling in the settings block."
            }
            $merged[$key] = $Config[$key]
        }
    }

    $merged.Cc  = @(Split-PfxAddressList -Value $merged.Cc)
    $merged.Bcc = @(Split-PfxAddressList -Value $merged.Bcc)
    if ([string]::IsNullOrWhiteSpace([string]$merged.ReplyTo)) {
        $merged.ReplyTo = $merged.From
    }

    Test-PfxNoticeConfig -Config $merged
    return $merged
}

function Test-PfxNoticeConfig {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$Config
    )

    $problems = New-Object System.Collections.Generic.List[string]

    foreach ($pathKey in @('InputPath', 'OutputRoot')) {
        $value = [string]$Config[$pathKey]
        if ([string]::IsNullOrWhiteSpace($value)) {
            $problems.Add("$pathKey is blank. Use a full path such as C:\Temp\PfxNotice.")
        }
        elseif (-not [System.IO.Path]::IsPathRooted($value)) {
            $problems.Add("$pathKey must be a full path (the ISE script pane has no script folder to resolve '$value' against).")
        }
    }

    if (-not [string]::IsNullOrWhiteSpace([string]$Config.InputPath) -and
        [System.IO.Path]::IsPathRooted([string]$Config.InputPath) -and
        -not (Test-Path -LiteralPath $Config.InputPath -PathType Leaf)) {
        $problems.Add("InputPath was not found: $($Config.InputPath)")
    }

    if (@('DryRun', 'Send') -notcontains [string]$Config.Mode) {
        $problems.Add("Mode must be 'DryRun' or 'Send' (was '$($Config.Mode)').")
    }

    foreach ($addressKey in @('From', 'ReplyTo')) {
        if (-not (Test-PfxEmailAddress -Address ([string]$Config[$addressKey]))) {
            $problems.Add("$addressKey is not a valid email address: '$($Config[$addressKey])'")
        }
    }

    foreach ($address in @($Config.Cc) + @($Config.Bcc)) {
        if (-not (Test-PfxEmailAddress -Address $address)) {
            $problems.Add("Cc/Bcc contains an invalid email address: '$address'")
        }
    }

    if (-not [string]::IsNullOrWhiteSpace([string]$Config.TestRecipient) -and
        -not (Test-PfxEmailAddress -Address ([string]$Config.TestRecipient))) {
        $problems.Add("TestRecipient is not a valid email address: '$($Config.TestRecipient)'")
    }

    if ($Config.Mode -eq 'Send' -and [string]::IsNullOrWhiteSpace([string]$Config.SmtpServer)) {
        $problems.Add('SmtpServer is blank. It is required when Mode is Send.')
    }

    $timeout = 0
    if (-not [int]::TryParse([string]$Config.SmtpTimeoutSeconds, [ref]$timeout) -or $timeout -lt 1) {
        $problems.Add('SmtpTimeoutSeconds must be a whole number of 1 or more.')
    }

    $days = 0
    if (-not [int]::TryParse([string]$Config.ResponseDays, [ref]$days) -or $days -lt 1) {
        $problems.Add('ResponseDays must be a whole number of 1 or more.')
    }

    if ($problems.Count -gt 0) {
        throw ("Settings are not valid:`r`n - " + ($problems -join "`r`n - "))
    }
}

function Test-PfxEmailAddress {
    [CmdletBinding()]
    param(
        [AllowEmptyString()]
        [AllowNull()]
        [string]$Address
    )

    if ([string]::IsNullOrWhiteSpace($Address)) { return $false }
    if ($Address -notmatch '^[^@\s<>"]+@[^@\s<>"]+\.[^@\s<>"]+$') { return $false }
    try {
        $parsed = New-Object System.Net.Mail.MailAddress($Address)
        return ($parsed.Address -eq $Address)
    }
    catch {
        return $false
    }
}

function Split-PfxAddressList {
    <#
    .SYNOPSIS
        Splits "a@x.com; b@x.com, c@x.com" into trimmed, lower-case addresses.
    #>
    [CmdletBinding()]
    param(
        [AllowNull()]
        [object]$Value
    )

    $result = New-Object System.Collections.Generic.List[string]
    foreach ($item in @($Value)) {
        if ($null -eq $item) { continue }
        $text = [string]$item
        # Addresses copied from Outlook or ServiceNow look like
        # "Smith, Bob <bob@example.com>; Team <team@example.com>". When angle
        # brackets are present, use only what is inside them.
        $parts = @($text -split '[;,]')
        if ($text.Contains('<')) {
            $parts = @([regex]::Matches($text, '<([^<>]*)>') | ForEach-Object { $_.Groups[1].Value })
        }
        foreach ($part in $parts) {
            $address = $part.Trim().ToLowerInvariant()
            if ($address.Length -gt 0 -and -not $result.Contains($address)) {
                $result.Add($address)
            }
        }
    }
    return $result.ToArray()
}

function Write-PfxNoticeLog {
    [CmdletBinding()]
    param(
        [AllowEmptyString()]
        [string]$LogPath,

        [Parameter(Mandatory = $true)]
        [string]$Message,

        [ValidateSet('INFO', 'WARN', 'ERROR')]
        [string]$Level = 'INFO'
    )

    $line = '{0} [{1}] {2}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Level, $Message
    Write-Verbose $line
    if ($Level -ne 'INFO') { Write-Warning ('{0}: {1}' -f $Level, $Message) }
    if (-not [string]::IsNullOrWhiteSpace($LogPath)) {
        [System.IO.File]::AppendAllText($LogPath, $line + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
    }
}

function Read-PfxTextFile {
    <#
    .SYNOPSIS
        Reads a text file and picks the right encoding. Excel "CSV" saves
        as ANSI, "CSV UTF-8" saves with a BOM; Import-Csv in Windows
        PowerShell 5.1 gets the ANSI case wrong for accented characters.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    $bytes = [System.IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        return [System.Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3)
    }
    if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
        return [System.Text.Encoding]::Unicode.GetString($bytes, 2, $bytes.Length - 2)
    }
    try {
        $strictUtf8 = New-Object System.Text.UTF8Encoding($false, $true)
        return $strictUtf8.GetString($bytes)
    }
    catch {
        try {
            return [System.Text.Encoding]::GetEncoding(1252).GetString($bytes)
        }
        catch {
            return [System.Text.Encoding]::Default.GetString($bytes)
        }
    }
}

function Get-PfxColumnMap {
    <#
    .SYNOPSIS
        Header spellings that are accepted for each column. Comparison
        ignores case, spaces, underscores and dashes.
    #>
    [CmdletBinding()]
    param()

    return [ordered]@{
        Name         = @('name', 'servername', 'server', 'computername', 'hostname', 'netbiosname')
        Domain       = @('domain', 'domainname', 'fulldomainname')
        OwnerEmail   = @('serverowneremail', 'owneremail', 'email', 'emailaddress', 'distro', 'distributionlist')
        Caption      = @('caption', 'os', 'operatingsystem', 'osname', 'oscaption')
        FilePath     = @('filepath', 'path', 'folder', 'folderpath', 'directory')
        FileName     = @('filename', 'file')
        ModifiedDate = @('modifieddate', 'modified', 'datemodified', 'lastmodified', 'filemodifieddate', 'lastwritetime')
    }
}

function ConvertTo-PfxColumnKey {
    [CmdletBinding()]
    param(
        [AllowEmptyString()]
        [string]$Header
    )

    $clean = $Header.Replace([string][char]0xFEFF, '').Trim().ToLowerInvariant()
    return ($clean -replace '[\s_\-\.]', '')
}

function ConvertTo-PfxDate {
    <#
    .SYNOPSIS
        Parses the SCCM ModifiedDate. Returns $null when it cannot be read;
        the caller keeps the raw text so nothing is dropped.
    #>
    [CmdletBinding()]
    param(
        [AllowNull()]
        [object]$Value
    )

    if ($null -eq $Value) { return $null }
    if ($Value -is [datetime]) { return $Value }
    if ($Value -is [double] -or $Value -is [int]) {
        try { return [DateTime]::FromOADate([double]$Value) } catch { return $null }
    }

    $text = ([string]$Value).Trim()
    if ($text.Length -eq 0) { return $null }

    $formats = [string[]]@(
        'M/d/yyyy H:mm', 'M/d/yyyy H:mm:ss', 'M/d/yyyy h:mm tt', 'M/d/yyyy h:mm:ss tt',
        'M/d/yyyy', 'yyyy-MM-dd HH:mm:ss', 'yyyy-MM-dd HH:mm', 'yyyy-MM-ddTHH:mm:ss', 'yyyy-MM-dd'
    )
    $parsed = [datetime]::MinValue
    if ([datetime]::TryParseExact($text, $formats, [System.Globalization.CultureInfo]::InvariantCulture,
            [System.Globalization.DateTimeStyles]::AllowWhiteSpaces, [ref]$parsed)) {
        return $parsed
    }
    return $null
}

function Import-PfxFinding {
    <#
    .SYNOPSIS
        Reads the SCCM export (.csv, or .xlsx when the ImportExcel module is
        installed) and returns one clean object per file found.
    .OUTPUTS
        PSCustomObject with Name, Domain, OwnerEmail, Recipients, Caption,
        FilePath, FileName, FullPath, ModifiedDate, ModifiedText, Issue.
        Issue is blank for a usable row and explains the problem otherwise.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [string]$WorksheetName = ''
    )

    $extension = [System.IO.Path]::GetExtension($Path).ToLowerInvariant()
    if ($extension -eq '.xlsx') {
        if (-not (Get-Command -Name Import-Excel -ErrorAction SilentlyContinue)) {
            if (Get-Module -ListAvailable -Name ImportExcel) {
                Import-Module ImportExcel -ErrorAction Stop
            }
            else {
                throw 'The input is .xlsx but the ImportExcel module is not installed. Install it (Install-Module ImportExcel) or save the sheet as CSV.'
            }
        }
        $excelArgs = @{ Path = $Path; ErrorAction = 'Stop' }
        if (-not [string]::IsNullOrWhiteSpace($WorksheetName)) { $excelArgs.WorksheetName = $WorksheetName }
        $rawRows = @(Import-Excel @excelArgs)
    }
    else {
        $text = Read-PfxTextFile -Path $Path
        $firstLine = ($text -split "`r?`n", 2)[0]
        $delimiter = ','
        if (($firstLine.Split(';').Count) -gt ($firstLine.Split(',').Count)) { $delimiter = ';' }
        try {
            $rawRows = @($text | ConvertFrom-Csv -Delimiter $delimiter)
        }
        catch {
            throw "Could not read $Path as CSV. Check for duplicate or blank column headers. Details: $($_.Exception.Message)"
        }
    }

    if ($rawRows.Count -eq 0) {
        throw "No rows were found in $Path."
    }

    # Map the file's headers to the canonical column names.
    $columnMap = Get-PfxColumnMap
    $headerLookup = @{}
    foreach ($header in @($rawRows[0].PSObject.Properties | ForEach-Object { $_.Name })) {
        $key = ConvertTo-PfxColumnKey -Header $header
        foreach ($canonical in $columnMap.Keys) {
            if ($columnMap[$canonical] -contains $key -and -not $headerLookup.ContainsKey($canonical)) {
                $headerLookup[$canonical] = $header
            }
        }
    }

    $missing = @(@('Name', 'OwnerEmail', 'FilePath', 'FileName') | Where-Object { -not $headerLookup.ContainsKey($_) })
    if ($missing.Count -gt 0) {
        throw ("The input is missing required column(s): {0}. Expected headers: Name, Domain, Server Owner Email, Caption, FilePath, FileName, ModifiedDate." -f ($missing -join ', '))
    }

    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $rowNumber = 1
    foreach ($row in $rawRows) {
        $rowNumber++
        $values = @{}
        foreach ($canonical in $columnMap.Keys) {
            $cell = $null
            if ($headerLookup.ContainsKey($canonical)) {
                $cell = $row.($headerLookup[$canonical])
            }
            if ($canonical -eq 'ModifiedDate') {
                $values[$canonical] = $cell
            }
            elseif ($null -eq $cell) {
                $values[$canonical] = ''
            }
            else {
                $values[$canonical] = ([string]$cell).Trim()
            }
        }

        $allBlank = $true
        foreach ($key in @('Name', 'OwnerEmail', 'FilePath', 'FileName')) {
            if ($values[$key].Length -gt 0) { $allBlank = $false }
        }
        if ($allBlank) { continue }

        $folder = $values.FilePath.TrimEnd('\')
        $fullPath = $values.FileName
        if ($folder.Length -gt 0) { $fullPath = $folder + '\' + $values.FileName }

        $recipients = @(Split-PfxAddressList -Value $values.OwnerEmail)

        # The same file listed again for the same owner is a duplicate. The
        # same file listed for a different owner is kept, so both are told.
        $dedupeKey = '{0}|{1}|{2}' -f $values.Name, $fullPath, ((@($recipients) | Sort-Object) -join ';')
        if (-not $seen.Add($dedupeKey)) {
            Write-Verbose "Skipping duplicate row $rowNumber ($dedupeKey)."
            continue
        }

        $issues = New-Object System.Collections.Generic.List[string]
        if ($values.Name.Length -eq 0) { $issues.Add('Server name is blank') }
        if ($values.FileName.Length -eq 0) { $issues.Add('File name is blank') }
        if ($folder.Length -eq 0) { $issues.Add('Folder (FilePath) is blank') }
        if ($recipients.Count -eq 0) { $issues.Add('Server owner email is blank') }
        foreach ($address in $recipients) {
            if (-not (Test-PfxEmailAddress -Address $address)) {
                $issues.Add("Owner email is not valid: $address")
            }
        }

        $modified = ConvertTo-PfxDate -Value $values.ModifiedDate
        $modifiedText = ''
        if ($null -ne $modified) {
            $modifiedText = $modified.ToString('MM/dd/yyyy h:mm tt', [System.Globalization.CultureInfo]::InvariantCulture)
        }
        elseif ($null -ne $values.ModifiedDate) {
            $modifiedText = ([string]$values.ModifiedDate).Trim()
        }

        [pscustomobject]@{
            RowNumber    = $rowNumber
            Name         = $values.Name
            Domain       = $values.Domain
            OwnerEmail   = $values.OwnerEmail
            Recipients   = $recipients
            Caption      = $values.Caption
            FilePath     = $folder
            FileName     = $values.FileName
            FullPath     = $fullPath
            ModifiedDate = $modified
            ModifiedText = $modifiedText
            Issue        = ($issues -join '; ')
        }
    }
}

function Get-PfxStigRule {
    <#
    .SYNOPSIS
        Returns the STIG rule for the OS in the Caption column.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()]
        [AllowNull()]
        [string]$Caption,

        [object[]]$StigMap = (Get-PfxNoticeDefaultConfig).StigMap
    )

    $version = ''
    if (-not [string]::IsNullOrWhiteSpace($Caption) -and $Caption -match '\b(20\d\d)\b') {
        $version = $Matches[1]
    }

    foreach ($entry in $StigMap) {
        if ($version -ne '' -and $version -eq [string]$entry.Match) {
            $label = [string]$entry.RuleId
            if ([string]::IsNullOrWhiteSpace($label)) {
                $label = [string]$entry.VulnId
            }
            elseif (-not [string]::IsNullOrWhiteSpace([string]$entry.VulnId)) {
                $label = '{0} ({1})' -f $entry.RuleId, $entry.VulnId
            }
            return [pscustomobject]@{
                OsVersion = "Windows Server $version"
                RuleId    = [string]$entry.RuleId
                VulnId    = [string]$entry.VulnId
                Label     = $label
                Matched   = $true
            }
        }
    }

    $osText = 'Windows Server'
    if ($version -ne '') { $osText = "Windows Server $version" }
    return [pscustomobject]@{
        OsVersion = $osText
        RuleId    = ''
        VulnId    = ''
        Label     = 'Applicable Windows Server STIG'
        Matched   = $false
    }
}

function Group-PfxFindingByOwner {
    <#
    .SYNOPSIS
        Groups findings so each owner address (or set of addresses) gets
        one email that covers all of their servers.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [object[]]$Finding,

        [object[]]$StigMap = (Get-PfxNoticeDefaultConfig).StigMap
    )

    $groups = [ordered]@{}
    foreach ($item in ($Finding | Where-Object { [string]::IsNullOrEmpty($_.Issue) })) {
        $sorted = @($item.Recipients | Sort-Object)
        $key = $sorted -join ';'
        if (-not $groups.Contains($key)) {
            $groups[$key] = New-Object System.Collections.Generic.List[object]
        }
        $groups[$key].Add($item)
    }

    foreach ($key in ($groups.Keys | Sort-Object)) {
        $items = $groups[$key].ToArray()
        $servers = foreach ($serverGroup in ($items | Group-Object -Property Name | Sort-Object -Property Name)) {
            $first = $serverGroup.Group[0]
            [pscustomobject]@{
                Name     = $first.Name
                Domain   = $first.Domain
                Caption  = $first.Caption
                Stig     = Get-PfxStigRule -Caption $first.Caption -StigMap $StigMap
                Files    = @($serverGroup.Group | Sort-Object -Property FilePath, FileName)
            }
        }

        [pscustomobject]@{
            RecipientKey = $key
            Recipients   = @($key -split ';')
            Servers      = @($servers)
            ServerCount  = @($servers).Count
            FileCount    = $items.Count
            Findings     = @($items)
        }
    }
}

function ConvertTo-PfxHtmlText {
    <#
    .SYNOPSIS
        HTML-encodes text. With -AllowBreaks, adds <wbr> after \ _ - . so long
        paths and file names wrap in browsers, OWA, new Outlook and mobile
        instead of being cut off. <wbr> is not copied with the text, so
        pasted paths stay exact (zero-width spaces would not).
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()]
        [AllowNull()]
        [string]$Text,

        [switch]$AllowBreaks
    )

    if ($null -eq $Text) { return '' }
    $encoded = [System.Net.WebUtility]::HtmlEncode($Text)
    if ($AllowBreaks) {
        $encoded = [regex]::Replace($encoded, '([\\_\-\.])', '$1<wbr>')
    }
    return $encoded
}

function Get-PfxReplyByText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [datetime]$ReplyBy,

        [ValidateSet('Long', 'Short')]
        [string]$Format = 'Long'
    )

    $culture = [System.Globalization.CultureInfo]::GetCultureInfo('en-US')
    if ($Format -eq 'Short') { return $ReplyBy.ToString('MM/dd/yyyy', $culture) }
    return $ReplyBy.ToString('dddd, MMMM d, yyyy', $culture)
}

function New-PfxNoticeSubject {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [object]$Group,

        [Parameter(Mandatory = $true)]
        [datetime]$ReplyBy,

        [switch]$Test
    )

    $fileWord = 'files'
    if ($Group.FileCount -eq 1) { $fileWord = 'file' }
    $target = $Group.Servers[0].Name
    if ($Group.ServerCount -gt 1) { $target = '{0} servers' -f $Group.ServerCount }
    $subject = 'Action required by {0}: remove {1} certificate {2} (.pfx/.p12) from {3}' -f (Get-PfxReplyByText -ReplyBy $ReplyBy -Format Short), $Group.FileCount, $fileWord, $target
    if ($Test) { $subject = '[TEST] ' + $subject }
    return $subject
}

function Get-PfxNoticeStyle {
    <#
    .SYNOPSIS
        Colors and fonts for the "alert card" email style. Change them here
        and every part of the email follows.
    #>
    [CmdletBinding()]
    param()

    return @{
        Page    = '#eef0f3'   # outer background
        Card    = '#ffffff'   # card background
        Ink     = '#1f2328'   # main text
        Muted   = '#5f6b7a'   # secondary text
        Rule    = '#e3e6ea'   # borders and dividers
        Accent  = '#d97706'   # amber stripe and finding label
        Dark    = '#111827'   # table header
        Tint    = '#f9fafb'   # summary strip and alternate rows
        Group   = '#f3f4f6'   # server rows in the file table
        Font    = "font-family:'Segoe UI',Arial,sans-serif;mso-line-height-rule:exactly;"
        Mono    = "font-family:Consolas,'Courier New',monospace;mso-line-height-rule:exactly;"
    }
}

function New-PfxNoticeHtml {
    <#
    .SYNOPSIS
        Builds the Outlook-safe HTML email for one owner group.
    .NOTES
        "Alert card" layout, modeled on security-finding notifications:
          1. amber stripe, finding label, title and the STIG rule
          2. summary strip: Due, Servers, Files, Severity
          3. what to do, in three short lines, and "reply to this email"
          4. file table: File name | Folder | Modified, grouped by server
          5. small print: deletion warning, why, and the ABRJ path

        Table layout with inline styles, a 680px MSO ghost table, spacer
        rows instead of margins (Outlook classic ignores table margins),
        bgcolor on every shaded cell. Folder paths wrap only at \ (<wbr>),
        file names at \ _ - . so nothing is cut off.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [object]$Group,

        [Parameter(Mandatory = $true)]
        [hashtable]$Config,

        [Parameter(Mandatory = $true)]
        [datetime]$ReplyBy,

        [string]$AttachmentName = '',

        [string[]]$TestRecipients = @()
    )

    $s = Get-PfxNoticeStyle
    $font = $s.Font
    $table = '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="width:100%;border-collapse:collapse;">'

    $replyByLong = ConvertTo-PfxHtmlText -Text (Get-PfxReplyByText -ReplyBy $ReplyBy -Format Long)
    $culture = [System.Globalization.CultureInfo]::GetCultureInfo('en-US')
    $dueShort = $ReplyBy.ToString('MMM d, yyyy', $culture)
    $compliance = ConvertTo-PfxHtmlText -Text ([string]$Config.ComplianceTeamName)
    $team = ConvertTo-PfxHtmlText -Text ([string]$Config.TeamName)
    $serverWord = 'servers'
    if ($Group.ServerCount -eq 1) { $serverWord = 'server' }

    $stigIds = @($Group.Servers | ForEach-Object {
            if ($_.Stig.Matched -and -not [string]::IsNullOrWhiteSpace($_.Stig.RuleId)) { $_.Stig.RuleId }
            elseif ($_.Stig.Matched) { $_.Stig.VulnId }
        } | Where-Object { $_ } | Sort-Object -Unique)
    $ruleText = 'Windows Server must have software certificate installation files removed'
    if ($stigIds.Count -gt 0) { $ruleText += ' (' + ($stigIds -join ', ') + ')' }

    $sb = New-Object System.Text.StringBuilder
    function Add-Line([string]$Line) { [void]$sb.AppendLine($Line) }
    function Add-Spacer([int]$Height) {
        [void]$sb.AppendLine(('{1}<tr><td height="{0}" style="height:{0}px;font-size:1px;line-height:{0}px;mso-line-height-rule:exactly;">&nbsp;</td></tr></table>' -f $Height, $table))
    }
    function Add-Text([string]$Html, [string]$Style) {
        [void]$sb.AppendLine(('<p style="Margin:0;margin:0;{0}{1}">{2}</p>' -f $font, $Style, $Html))
    }

    Add-Line '<!DOCTYPE html>'
    Add-Line '<html lang="en" xmlns="http://www.w3.org/1999/xhtml" xmlns:o="urn:schemas-microsoft-com:office:office">'
    Add-Line '<head>'
    Add-Line '<meta charset="utf-8" />'
    Add-Line '<meta name="viewport" content="width=device-width, initial-scale=1.0" />'
    Add-Line '<meta http-equiv="x-ua-compatible" content="ie=edge" />'
    Add-Line '<meta name="x-apple-disable-message-reformatting" />'
    Add-Line '<meta name="color-scheme" content="light" />'
    Add-Line '<meta name="supported-color-schemes" content="light" />'
    Add-Line '<title>Certificate installation files found on your servers</title>'
    Add-Line '<!--[if mso]><noscript><xml><o:OfficeDocumentSettings><o:PixelsPerInch>96</o:PixelsPerInch></o:OfficeDocumentSettings></xml></noscript><![endif]-->'
    Add-Line '</head>'
    Add-Line ('<body style="Margin:0;margin:0;padding:0;background-color:{0};word-spacing:normal;">' -f $s.Page)
    Add-Line ('<div style="display:none;font-size:1px;line-height:1px;max-height:0;max-width:0;opacity:0;overflow:hidden;mso-hide:all;">Compliance finding: {0} certificate file(s) on {1} {2}. Please respond by {3}.</div>' -f $Group.FileCount, $Group.ServerCount, $serverWord, $replyByLong)
    Add-Line ('<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="width:100%;border-collapse:collapse;background-color:{0};"><tr><td align="center" bgcolor="{0}" style="background-color:{0};padding:20px 10px;">' -f $s.Page)
    Add-Line '<!--[if mso]><table role="presentation" align="center" width="680" cellpadding="0" cellspacing="0" border="0"><tr><td><![endif]-->'
    Add-Line '<table role="presentation" align="center" width="100%" cellpadding="0" cellspacing="0" border="0" style="width:100%;max-width:680px;border-collapse:collapse;">'

    if (@($TestRecipients).Count -gt 0) {
        $realTo = ConvertTo-PfxHtmlText -Text ($Group.Recipients -join '; ')
        Add-Line ('<tr><td bgcolor="{0}" style="background-color:{0};padding:10px 22px;border:2px dashed {1};{2}font-size:13px;line-height:18px;color:{3};"><strong>TEST MESSAGE.</strong> In a real run this email goes to: {4}</td></tr>' -f $s.Card, $s.Accent, $font, $s.Ink, $realTo)
        Add-Line '<tr><td height="10" style="height:10px;font-size:1px;line-height:10px;">&nbsp;</td></tr>'
    }

    Add-Line ('<tr><td bgcolor="{0}" style="background-color:{0};border:1px solid {1};border-top:4px solid {2};padding:20px 22px;">' -f $s.Card, $s.Rule, $s.Accent)

    # 1. Finding header
    Add-Text '&#9650; COMPLIANCE FINDING &middot; ACTION REQUIRED' ('font-size:11px;line-height:15px;color:{0};font-weight:700;letter-spacing:1px;' -f $s.Accent)
    Add-Spacer 6
    Add-Text ('Certificate installation files found on your {0}' -f $serverWord) ('font-size:19px;line-height:25px;color:{0};font-weight:700;' -f $s.Ink)
    Add-Spacer 6
    Add-Text ('Rule: ' + (ConvertTo-PfxHtmlText -Text $ruleText)) ('font-size:13px;line-height:19px;color:{0};' -f $s.Muted)
    Add-Spacer 16

    # 2. Summary strip
    $cells = @(
        @('Due', $dueShort),
        @('Servers', [string]$Group.ServerCount),
        @('Files', [string]$Group.FileCount),
        @('Severity', [string]$Config.Severity)
    )
    Add-Line ('<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="width:100%;border-collapse:collapse;border:1px solid {0};"><tr>' -f $s.Rule)
    $cellIndex = 0
    foreach ($cell in $cells) {
        $cellIndex++
        $divider = 'border-right:1px solid {0};' -f $s.Rule
        if ($cellIndex -eq $cells.Count) { $divider = '' }
        Add-Line ('<td width="25%" valign="top" bgcolor="{0}" style="width:25%;background-color:{0};padding:10px 12px;{1}{2}"><span style="font-size:11px;line-height:15px;color:{3};text-transform:uppercase;letter-spacing:0.5px;">{4}</span><br /><span style="font-size:17px;line-height:23px;color:{5};font-weight:700;">{6}</span></td>' -f $s.Tint, $divider, $font, $s.Muted, $cell[0], $s.Ink, (ConvertTo-PfxHtmlText -Text $cell[1]))
    }
    Add-Line '</tr></table>'
    Add-Spacer 16

    # 3. What to do
    Add-Text ('<strong>Please reply to this email by {0}.</strong> We will not delete anything for you.' -f $replyByLong) ('font-size:14px;line-height:21px;color:{0};' -f $s.Ink)
    Add-Spacer 8
    $todo = @(
        '<strong>Not needed?</strong> Delete the files and reply to let us know.',
        '<strong>An application needs them?</strong> Do not delete them. Reply with the application name.',
        '<strong>Not sure, or have questions?</strong> Do not delete anything. Just reply and we will help.'
    )
    Add-Line $table
    foreach ($item in $todo) {
        Add-Line ('<tr><td width="18" valign="top" style="width:18px;padding:2px 0 4px 2px;{0}font-size:14px;line-height:20px;color:{1};font-weight:700;">&#8250;</td><td valign="top" style="padding:2px 0 4px 0;{0}font-size:14px;line-height:20px;color:{2};">{3}</td></tr>' -f $font, $s.Accent, $s.Ink, $item)
    }
    Add-Line '</table>'
    Add-Spacer 20

    # 4. File table
    $limit = 0
    [void][int]::TryParse([string]$Config.MaxRowsInBody, [ref]$limit)
    $tableTitle = 'AFFECTED FILES'
    if ($limit -gt 0 -and $Group.FileCount -gt $limit) {
        $tableTitle = 'AFFECTED FILES (FIRST {0} OF {1}; ALL ARE IN THE ATTACHMENT)' -f $limit, $Group.FileCount
    }
    Add-Text $tableTitle ('font-size:12px;line-height:16px;color:{0};font-weight:700;letter-spacing:0.5px;' -f $s.Muted)
    Add-Spacer 8

    $th = 'bgcolor="{0}" style="background-color:{0};padding:7px 8px;{1}font-size:11px;line-height:15px;font-weight:700;color:#ffffff;text-align:left;text-transform:uppercase;letter-spacing:0.5px;"' -f $s.Dark, $font
    Add-Line ('<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="width:100%;border-collapse:collapse;border:1px solid {0};">' -f $s.Rule)
    Add-Line ('<tr><td width="34%" {0}>File name</td><td width="50%" {0}>Folder</td><td width="16%" {0}>Modified</td></tr>' -f $th)

    $shown = 0
    foreach ($server in $Group.Servers) {
        if ($limit -gt 0 -and $shown -ge $limit) { break }
        $serverFiles = @($server.Files)
        $serverName = ConvertTo-PfxHtmlText -Text $server.Name -AllowBreaks
        if (-not [string]::IsNullOrWhiteSpace($server.Domain) -and $server.Name -notlike '*.*') {
            $serverName += '.' + (ConvertTo-PfxHtmlText -Text $server.Domain -AllowBreaks)
        }
        $meta = New-Object System.Collections.Generic.List[string]
        if (-not [string]::IsNullOrWhiteSpace($server.Caption)) { $meta.Add((ConvertTo-PfxHtmlText -Text ($server.Caption -replace '^Microsoft\s+', ''))) }
        $meta.Add('STIG <span style="white-space:nowrap;">' + (ConvertTo-PfxHtmlText -Text $server.Stig.Label) + '</span>')
        $countText = '{0} file' -f $serverFiles.Count
        if ($serverFiles.Count -ne 1) { $countText += 's' }
        $meta.Add($countText)

        Add-Line ('<tr><td colspan="3" bgcolor="{0}" style="background-color:{0};padding:8px 8px 6px 8px;border-top:1px solid {1};{2}font-size:13px;line-height:18px;color:{3};"><strong>{4}</strong> <span style="font-size:12px;color:{5};">&nbsp;{6}</span></td></tr>' -f $s.Group, $s.Rule, $font, $s.Ink, $serverName, $s.Muted, ($meta -join ' &middot; '))

        $row = 0
        foreach ($file in $serverFiles) {
            if ($limit -gt 0 -and $shown -ge $limit) { break }
            $shown++
            $row++
            $bg = $s.Card
            if ($row % 2 -eq 0) { $bg = $s.Tint }
            $td = 'valign="top" bgcolor="{0}" style="background-color:{0};padding:6px 8px;border-top:1px solid {1};{2}font-size:12px;line-height:17px;color:{3};word-break:break-word;overflow-wrap:anywhere;"' -f $bg, $s.Rule, $font, $s.Ink
            $folder = [System.Net.WebUtility]::HtmlEncode([string]$file.FilePath).Replace('\', '\<wbr>')
            $modified = $file.ModifiedText
            if ($null -ne $file.ModifiedDate) {
                $modified = ([datetime]$file.ModifiedDate).ToString('MM/dd/yyyy', [System.Globalization.CultureInfo]::InvariantCulture)
            }
            if ([string]::IsNullOrWhiteSpace($modified)) { $modified = '-' }
            Add-Line ('<tr><td {0}><strong>{1}</strong></td><td {0}><span style="{2}font-size:11px;line-height:16px;">{3}</span></td><td {0} nowrap="nowrap">{4}</td></tr>' -f $td, (ConvertTo-PfxHtmlText -Text $file.FileName -AllowBreaks), $s.Mono, $folder, (ConvertTo-PfxHtmlText -Text $modified))
        }
    }
    Add-Line '</table>'
    Add-Spacer 18

    # 5. Small print
    $attachmentText = ''
    if (-not [string]::IsNullOrWhiteSpace($AttachmentName)) {
        $attachmentText = ' The attached {0} lists every file with its exact full path.' -f (ConvertTo-PfxHtmlText -Text $AttachmentName)
    }
    Add-Line ('<p style="Margin:0;margin:0;padding-top:12px;border-top:1px solid {0};{1}font-size:11px;line-height:16px;color:{2};">' -f $s.Rule, $font, $s.Muted)
    Add-Line '<strong>Before deleting:</strong> removing a .pfx or .p12 file does not uninstall a certificate already installed in Windows, but an application that loads the file from disk will break. If you are not sure, ask us first.'
    Add-Line ('<strong>Why:</strong> these files can contain a private key, so a copy can be used to impersonate the server. The STIG allows a file to stay only when an application on the server needs it; we document that with {0}. A file that uses these extensions but is not a certificate is documented instead of removed.' -f $compliance)
    Add-Line ('<strong>If the vendor cannot confirm:</strong> the file needs an ABRJ (Acceptable Business Risk Justification) through {0}, and we will help you start it.{1}' -f $compliance, $attachmentText)
    Add-Line '</p>'

    Add-Line '</td></tr>'
    Add-Line ('<tr><td style="padding:12px 4px;{0}font-size:11px;line-height:16px;color:{1};" align="center">Sent by the {2} from the monthly SCCM certificate file scan. Reply to this email with questions.</td></tr>' -f $font, $s.Muted, $team)
    Add-Line '</table>'
    Add-Line '<!--[if mso]></td></tr></table><![endif]-->'
    Add-Line '</td></tr></table>'
    Add-Line '</body>'
    Add-Line '</html>'

    return $sb.ToString()
}

function ConvertTo-PfxCsvCell {
    [CmdletBinding()]
    param(
        [AllowEmptyString()]
        [AllowNull()]
        [string]$Value
    )

    if ($null -eq $Value) { return '' }
    # Keep Excel from treating a cell as a formula.
    if ($Value -match '^[=+\-@]') { return "'" + $Value }
    return $Value
}

function ConvertTo-PfxCsvLine {
    <#
    .SYNOPSIS
        ConvertTo-Csv without the #TYPE line on Windows PowerShell 5.1 and
        without the obsolete-parameter warning on PowerShell 7.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()]
        [object[]]$InputObject
    )

    if (@($InputObject).Count -eq 0) { return @() }
    if ($PSVersionTable.PSVersion.Major -lt 6) {
        return @($InputObject | ConvertTo-Csv -NoTypeInformation)
    }
    return @($InputObject | ConvertTo-Csv)
}

function ConvertTo-PfxAttachmentCsv {
    <#
    .SYNOPSIS
        Returns the CSV text for an owner's attachment, with blank columns
        the owner fills in and sends back.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [object]$Group
    )

    $rows = foreach ($server in $Group.Servers) {
        foreach ($file in @($server.Files)) {
            [pscustomobject][ordered]@{
                'Server'                    = ConvertTo-PfxCsvCell $server.Name
                'Domain'                    = ConvertTo-PfxCsvCell $server.Domain
                'Operating System'          = ConvertTo-PfxCsvCell $server.Caption
                'STIG'                      = ConvertTo-PfxCsvCell $server.Stig.Label
                'Folder'                    = ConvertTo-PfxCsvCell $file.FilePath
                'File Name'                 = ConvertTo-PfxCsvCell $file.FileName
                'Full Path'                 = [string]$file.FullPath
                'Last Modified'             = ConvertTo-PfxCsvCell $file.ModifiedText
                'Owner Response'            = ''
                'Application Name'          = ''
                'Notes'                     = ''
            }
        }
    }
    return ((ConvertTo-PfxCsvLine -InputObject @($rows)) -join "`r`n") + "`r`n"
}

function Get-PfxAttachmentName {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$Config,

        [Parameter(Mandatory = $true)]
        [datetime]$Now
    )

    $prefix = ([string]$Config.AttachmentPrefix) -replace '[^A-Za-z0-9\-_]', ''
    if ($prefix.Length -eq 0) { $prefix = 'PFX-Findings' }
    return '{0}_{1}.csv' -f $prefix, $Now.ToString('yyyy-MM', [System.Globalization.CultureInfo]::InvariantCulture)
}

function New-PfxMailMessage {
    <#
    .SYNOPSIS
        Builds a System.Net.Mail.MailMessage with the HTML body and the CSV
        attachment. The caller disposes it.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$Config,

        [Parameter(Mandatory = $true)]
        [string[]]$To,

        [Parameter(Mandatory = $true)]
        [string]$Subject,

        [Parameter(Mandatory = $true)]
        [string]$HtmlBody,

        [string]$AttachmentName = '',

        [string]$AttachmentCsv = '',

        [switch]$Draft
    )

    $message = New-Object System.Net.Mail.MailMessage
    $message.From = New-Object System.Net.Mail.MailAddress($Config.From, $Config.FromDisplayName)
    foreach ($address in $To) { $message.To.Add($address) }
    foreach ($address in @($Config.Cc)) { $message.CC.Add($address) }
    foreach ($address in @($Config.Bcc)) { $message.Bcc.Add($address) }
    $message.ReplyToList.Add((New-Object System.Net.Mail.MailAddress($Config.ReplyTo, $Config.FromDisplayName)))
    $message.Subject = $Subject
    $message.SubjectEncoding = [System.Text.Encoding]::UTF8
    $message.IsBodyHtml = $true
    $message.BodyEncoding = [System.Text.Encoding]::UTF8
    $message.Body = $HtmlBody
    $message.Priority = [System.Net.Mail.MailPriority]::High
    $message.Headers.Add('X-PfxRemovalNotice', '1')
    if ($Draft) {
        # Outlook classic opens an .eml with this header as an unsent draft,
        # so the dry-run file can be previewed exactly as it will render.
        $message.Headers.Add('X-Unsent', '1')
    }

    if (-not [string]::IsNullOrWhiteSpace($AttachmentName) -and -not [string]::IsNullOrEmpty($AttachmentCsv)) {
        # UTF-8 with BOM so Excel opens accented characters correctly.
        $encoding = New-Object System.Text.UTF8Encoding($true)
        $bytes = $encoding.GetPreamble() + $encoding.GetBytes($AttachmentCsv)
        $stream = New-Object System.IO.MemoryStream(, [byte[]]$bytes)
        $attachment = New-Object System.Net.Mail.Attachment($stream, $AttachmentName, 'text/csv')
        $message.Attachments.Add($attachment)
    }

    return $message
}

function Save-PfxMailMessageAsEml {
    <#
    .SYNOPSIS
        Writes the message to an .eml file through the SMTP pickup directory
        (no SMTP server needed).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [System.Net.Mail.MailMessage]$Message,

        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    $folder = [System.IO.Path]::GetDirectoryName($Path)
    $pickup = [System.IO.Path]::Combine($folder, 'pickup_' + [guid]::NewGuid().ToString('N'))
    [void][System.IO.Directory]::CreateDirectory($pickup)
    $client = New-Object System.Net.Mail.SmtpClient('localhost')
    try {
        $client.DeliveryMethod = [System.Net.Mail.SmtpDeliveryMethod]::SpecifiedPickupDirectory
        $client.PickupDirectoryLocation = $pickup
        $client.Send($Message)
    }
    finally {
        $client.Dispose()
    }

    $written = @([System.IO.Directory]::GetFiles($pickup, '*.eml'))
    if ($written.Count -ne 1) { throw "Expected one .eml in $pickup but found $($written.Count)." }

    # Drop the X-Sender / X-Receiver envelope lines the pickup writer adds.
    $lines = [System.IO.File]::ReadAllLines($written[0])
    $kept = New-Object System.Collections.Generic.List[string]
    $inHeader = $true
    foreach ($line in $lines) {
        if ($inHeader -and ($line -like 'X-Sender:*' -or $line -like 'X-Receiver:*')) { continue }
        if ($line -eq '') { $inHeader = $false }
        $kept.Add($line)
    }
    [System.IO.File]::WriteAllText($Path, (($kept.ToArray()) -join "`r`n") + "`r`n", (New-Object System.Text.ASCIIEncoding))
    [System.IO.File]::Delete($written[0])
    [System.IO.Directory]::Delete($pickup)
    return $Path
}

function Get-PfxSentLogPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$LogFolder,

        [Parameter(Mandatory = $true)]
        [datetime]$Now
    )

    return [System.IO.Path]::Combine($LogFolder, ('SentLog_{0}.csv' -f $Now.ToString('yyyy-MM', [System.Globalization.CultureInfo]::InvariantCulture)))
}

function Get-PfxSentRecipientKey {
    <#
    .SYNOPSIS
        Returns the recipient keys already emailed this month.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$SentLogPath
    )

    $keys = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    if (Test-Path -LiteralPath $SentLogPath -PathType Leaf) {
        foreach ($row in @(Import-Csv -LiteralPath $SentLogPath)) {
            [void]$keys.Add([string]$row.RecipientKey)
        }
    }
    return , $keys
}

function Add-PfxSentLogEntry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$SentLogPath,

        [Parameter(Mandatory = $true)]
        [object]$Group,

        [Parameter(Mandatory = $true)]
        [string]$Subject
    )

    $entry = [pscustomobject][ordered]@{
        SentAt       = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        RecipientKey = $Group.RecipientKey
        Servers      = (@($Group.Servers | ForEach-Object { $_.Name }) -join ';')
        FileCount    = $Group.FileCount
        Subject      = $Subject
    }
    $lines = @(ConvertTo-PfxCsvLine -InputObject @($entry))
    if (Test-Path -LiteralPath $SentLogPath -PathType Leaf) {
        $lines = @($lines | Select-Object -Skip 1)
    }
    [System.IO.File]::AppendAllText($SentLogPath, (($lines -join "`r`n") + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
}

function Invoke-PfxRemovalNotice {
    <#
    .SYNOPSIS
        Runs the whole workflow: import, group by owner, build each email,
        then save it (DryRun) or send it (Send).
    .PARAMETER Config
        Hashtable of settings. Unlisted keys use Get-PfxNoticeDefaultConfig.
    .PARAMETER Credential
        Optional SMTP credential. Leave empty for an anonymous relay.
    .PARAMETER Force
        Send again to owners who were already emailed this month.
    .PARAMETER Now
        Overrides the current time (used by tests).
    .OUTPUTS
        Summary object with Status (Success, Warning, Failed) and counts.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$Config,

        [System.Management.Automation.PSCredential]$Credential,

        [switch]$Force,

        [datetime]$Now = (Get-Date)
    )

    $settings = Merge-PfxNoticeConfig -Config $Config
    $isDryRun = ($settings.Mode -eq 'DryRun')
    $testRecipient = ([string]$settings.TestRecipient).Trim().ToLowerInvariant()

    $stamp = $Now.ToString('yyyyMMdd_HHmmss', [System.Globalization.CultureInfo]::InvariantCulture)
    $logFolder = [System.IO.Path]::Combine($settings.OutputRoot, 'Logs')
    $runFolder = [System.IO.Path]::Combine([System.IO.Path]::Combine($settings.OutputRoot, 'Output'), $stamp)
    [void][System.IO.Directory]::CreateDirectory($logFolder)
    [void][System.IO.Directory]::CreateDirectory($runFolder)
    $logPath = [System.IO.Path]::Combine($logFolder, "Run_$stamp.log")
    $sentLogPath = Get-PfxSentLogPath -LogFolder $logFolder -Now $Now

    $summary = [ordered]@{
        Status       = 'Success'
        Mode         = $settings.Mode
        TestRecipient = $testRecipient
        InputRows    = 0
        OwnerEmails  = 0
        Sent         = 0
        Saved        = 0
        AlreadySent  = 0
        NotAttempted = 0
        Unrouted     = 0
        Errors       = 0
        ReplyBy      = ''
        OutputFolder = $runFolder
        LogPath      = $logPath
    }

    Write-PfxNoticeLog -LogPath $logPath -Message ("Start. Mode={0}; Input={1}" -f $settings.Mode, $settings.InputPath)

    $findings = @(Import-PfxFinding -Path $settings.InputPath -WorksheetName ([string]$settings.WorksheetName))
    $summary.InputRows = $findings.Count
    Write-PfxNoticeLog -LogPath $logPath -Message ("Imported {0} unique file row(s)." -f $findings.Count)

    $unrouted = @($findings | Where-Object { -not [string]::IsNullOrEmpty($_.Issue) })
    if ($unrouted.Count -gt 0) {
        $summary.Unrouted = $unrouted.Count
        $summary.Status = 'Warning'
        $unroutedPath = [System.IO.Path]::Combine($runFolder, 'Unrouted.csv')
        $unroutedCsv = @(ConvertTo-PfxCsvLine -InputObject @($unrouted | Select-Object RowNumber, Issue, Name, Domain, OwnerEmail, Caption, FilePath, FileName, ModifiedText)) -join "`r`n"
        [System.IO.File]::WriteAllText($unroutedPath, $unroutedCsv + "`r`n", (New-Object System.Text.UTF8Encoding($true)))
        Write-PfxNoticeLog -LogPath $logPath -Level WARN -Message ("{0} row(s) could not be routed and were not emailed. See {1}" -f $unrouted.Count, $unroutedPath)
    }

    $groups = @(Group-PfxFindingByOwner -Finding $findings -StigMap $settings.StigMap)
    foreach ($serverOwners in @($findings | Where-Object { [string]::IsNullOrEmpty($_.Issue) } |
            Group-Object -Property Name | Where-Object { @($_.Group | ForEach-Object { (@($_.Recipients) | Sort-Object) -join ';' } | Sort-Object -Unique).Count -gt 1 })) {
        $owners = @($serverOwners.Group | ForEach-Object { (@($_.Recipients) | Sort-Object) -join ';' } | Sort-Object -Unique)
        Write-PfxNoticeLog -LogPath $logPath -Level WARN -Message ("Server {0} is listed with more than one owner ({1}). Each owner gets only the rows listed for them. Check the owner column." -f $serverOwners.Name, ($owners -join ' / '))
    }
    $summary.OwnerEmails = $groups.Count
    foreach ($server in @($groups | ForEach-Object { $_.Servers } | Where-Object { -not $_.Stig.Matched })) {
        Write-PfxNoticeLog -LogPath $logPath -Level WARN -Message ("No STIG rule mapped for {0} ('{1}'). The email uses the generic STIG wording." -f $server.Name, $server.Caption)
    }

    $replyBy = $Now.Date.AddDays([int]$settings.ResponseDays)
    $summary.ReplyBy = Get-PfxReplyByText -ReplyBy $replyBy -Format Short
    $attachmentName = Get-PfxAttachmentName -Config $settings -Now $Now

    $alreadySent = Get-PfxSentRecipientKey -SentLogPath $sentLogPath

    $client = $null
    if (-not $isDryRun) {
        if ($settings.UseSsl) {
            [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
        }
        $client = New-Object System.Net.Mail.SmtpClient($settings.SmtpServer, [int]$settings.SmtpPort)
        $client.EnableSsl = [bool]$settings.UseSsl
        $client.Timeout = 1000 * [int]$settings.SmtpTimeoutSeconds
        if ($null -ne $Credential) {
            $client.Credentials = $Credential.GetNetworkCredential()
        }
        else {
            $client.UseDefaultCredentials = $false
        }
    }

    $index = 0
    $stopRun = $false
    try {
        foreach ($group in $groups) {
            $index++
            $isTest = ($testRecipient.Length -gt 0)
            $to = @($group.Recipients)
            $testBanner = @()
            if ($isTest) {
                $to = @($testRecipient)
                $testBanner = @($group.Recipients)
            }

            if (-not $isDryRun -and -not $isTest -and -not $Force -and $alreadySent.Contains($group.RecipientKey)) {
                $summary.AlreadySent++
                Write-PfxNoticeLog -LogPath $logPath -Level WARN -Message ("Skipped {0}: already emailed this month (see {1}). Use -Force to send again." -f $group.RecipientKey, $sentLogPath)
                continue
            }

            $subject = New-PfxNoticeSubject -Group $group -ReplyBy $replyBy -Test:$isTest
            $html = New-PfxNoticeHtml -Group $group -Config $settings -ReplyBy $replyBy -AttachmentName $attachmentName -TestRecipients $testBanner
            $csv = ConvertTo-PfxAttachmentCsv -Group $group

            $baseName = '{0:D3}_{1}' -f $index, (($group.Recipients[0]) -replace '[^A-Za-z0-9@\.\-_]', '_')
            [System.IO.File]::WriteAllText([System.IO.Path]::Combine($runFolder, "$baseName.html"), $html, (New-Object System.Text.UTF8Encoding($false)))
            [System.IO.File]::WriteAllText([System.IO.Path]::Combine($runFolder, "$baseName.csv"), $csv, (New-Object System.Text.UTF8Encoding($true)))

            if ($html.Length -gt 100000) {
                Write-PfxNoticeLog -LogPath $logPath -Level WARN -Message ("The email for {0} is {1:N0} characters. Gmail clips messages over about 100 KB; consider setting MaxRowsInBody." -f $group.RecipientKey, $html.Length)
            }

            $message = $null
            try {
                $message = New-PfxMailMessage -Config $settings -To $to -Subject $subject -HtmlBody $html -AttachmentName $attachmentName -AttachmentCsv $csv -Draft:$isDryRun
                if ($isDryRun) {
                    [void](Save-PfxMailMessageAsEml -Message $message -Path ([System.IO.Path]::Combine($runFolder, "$baseName.eml")))
                    $summary.Saved++
                    Write-PfxNoticeLog -LogPath $logPath -Message ("DryRun: saved {0}.eml/.html for {1} ({2} server(s), {3} file(s))." -f $baseName, $group.RecipientKey, $group.ServerCount, $group.FileCount)
                }
                else {
                    $client.Send($message)
                    $summary.Sent++
                    if (-not $isTest) {
                        Add-PfxSentLogEntry -SentLogPath $sentLogPath -Group $group -Subject $subject
                    }
                    Write-PfxNoticeLog -LogPath $logPath -Message ("Sent to {0} ({1} server(s), {2} file(s)). Subject: {3}" -f ($to -join ';'), $group.ServerCount, $group.FileCount, $subject)
                    if ([int]$settings.DelayBetweenSendsMs -gt 0) {
                        Start-Sleep -Milliseconds ([int]$settings.DelayBetweenSendsMs)
                    }
                }
            }
            catch {
                $summary.Errors++
                $failure = $_.Exception
                while ($failure -is [System.Management.Automation.MethodInvocationException] -and $null -ne $failure.InnerException) {
                    $failure = $failure.InnerException
                }
                Write-PfxNoticeLog -LogPath $logPath -Level ERROR -Message ("Failed for {0}: {1}" -f $group.RecipientKey, $failure.Message)
                # A refused recipient only affects that owner. A relay that
                # cannot be reached at all would fail (slowly) for every
                # owner, so stop instead of waiting out each timeout.
                if (-not $isDryRun -and
                    $failure -is [System.Net.Mail.SmtpException] -and
                    -not ($failure -is [System.Net.Mail.SmtpFailedRecipientException]) -and
                    $failure.StatusCode -eq [System.Net.Mail.SmtpStatusCode]::GeneralFailure) {
                    $stopRun = $true
                }
            }
            finally {
                if ($null -ne $message) { $message.Dispose() }
            }

            if ($stopRun) {
                $summary.NotAttempted = $groups.Count - $index
                Write-PfxNoticeLog -LogPath $logPath -Level ERROR -Message ("Stopped: the SMTP relay {0}:{1} could not be reached. {2} owner email(s) were not attempted. Fix SmtpServer/SmtpPort and run again; owners already emailed are skipped." -f $settings.SmtpServer, $settings.SmtpPort, $summary.NotAttempted)
                break
            }
        }
    }
    finally {
        if ($null -ne $client) { $client.Dispose() }
    }

    if ($summary.Errors -gt 0) {
        $summary.Status = 'Failed'
        if (($summary.Sent + $summary.Saved) -gt 0) { $summary.Status = 'Warning' }
    }

    if ($summary.NotAttempted -gt 0) { $summary.Status = 'Failed' }
    $result = [pscustomobject]$summary
    [System.IO.File]::WriteAllText([System.IO.Path]::Combine($runFolder, 'Summary.json'), ($result | ConvertTo-Json), (New-Object System.Text.UTF8Encoding($false)))
    Write-PfxNoticeLog -LogPath $logPath -Message ("Done. Status={0}; Sent={1}; Saved={2}; AlreadySent={3}; Unrouted={4}; Errors={5}; NotAttempted={6}" -f $result.Status, $result.Sent, $result.Saved, $result.AlreadySent, $result.Unrouted, $result.Errors, $result.NotAttempted)
    return $result
}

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
