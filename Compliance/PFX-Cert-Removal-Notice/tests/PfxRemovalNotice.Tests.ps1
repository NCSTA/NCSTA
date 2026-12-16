#Requires -Modules Pester
<#
    Pester 5 tests. Run from the project folder:
        Invoke-Pester .\tests -Output Detailed
    Works on Windows PowerShell 5.1 and PowerShell 7.
#>

BeforeAll {
    $script:ProjectRoot = Split-Path -Parent $PSScriptRoot
    $script:SampleCsv = [System.IO.Path]::Combine($ProjectRoot, 'samples', 'Sample-Findings.csv')
    $script:LargeCsv = [System.IO.Path]::Combine($ProjectRoot, 'samples', 'Sample-LargeOwner.csv')
    Import-Module ([System.IO.Path]::Combine($ProjectRoot, 'modules', 'PfxRemovalNotice', 'PfxRemovalNotice.psd1')) -Force
    $script:Now = [datetime]::new(2026, 12, 16, 10, 0, 0)

    function New-TestFolder {
        $path = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), 'pfxtest_' + [guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($path)
        return $path
    }
}

Describe 'Import-PfxFinding' {
    BeforeAll {
        $script:Findings = @(Import-PfxFinding -Path $SampleCsv)
    }

    It 'skips the duplicate row and the blank row' {
        $Findings.Count | Should -Be 16
    }

    It 'parses the SCCM date format' {
        $row = $Findings | Where-Object { $_.FileName -eq 'CERT_001.pfx' }
        $row.ModifiedDate | Should -Be ([datetime]::new(2026, 10, 16, 15, 49, 0))
        $row.ModifiedText | Should -Be '10/16/2026 3:49 PM'
    }

    It 'keeps an unreadable date as its raw text' {
        ($Findings | Where-Object { $_.FileName -eq 'iis.pfx' }).ModifiedText | Should -Be 'not a date'
    }

    It 'builds the full path from folder and file name' {
        ($Findings | Where-Object { $_.FileName -eq 'abc.pfx' }).FullPath | Should -Be 'C:\Temp\abc.pfx'
    }

    It 'flags rows with a blank or invalid owner' {
        ($Findings | Where-Object { $_.FileName -eq 'orphan.pfx' }).Issue | Should -Match 'blank'
        ($Findings | Where-Object { $_.FileName -eq 'bad-owner.pfx' }).Issue | Should -Match 'not valid'
    }

    It 'splits a distro list on semicolons and commas' {
        $row = $Findings | Where-Object { $_.Name -eq 'SERVER_03' } | Select-Object -First 1
        @($row.Recipients) | Should -Be @('app-team-a@example.com', 'app-team-b@example.com')
    }

    It 'accepts header variants, a semicolon delimiter and a UTF-8 BOM' {
        $folder = New-TestFolder
        $path = [System.IO.Path]::Combine($folder, 'variant.csv')
        $text = "server_name;Owner Email;OS;Path;File Name;Last Modified`r`nSRV9;o@example.com;Windows Server 2019;C:\x;k.pfx;1/2/2026 3:04`r`n"
        [System.IO.File]::WriteAllText($path, $text, (New-Object System.Text.UTF8Encoding($true)))
        $rows = @(Import-PfxFinding -Path $path)
        $rows.Count | Should -Be 1
        $rows[0].Name | Should -Be 'SRV9'
        $rows[0].FullPath | Should -Be 'C:\x\k.pfx'
    }

    It 'reads an ANSI (Windows-1252) file with accented characters' {
        $folder = New-TestFolder
        $path = [System.IO.Path]::Combine($folder, 'ansi.csv')
        $bytes = [byte[]](@([System.Text.Encoding]::ASCII.GetBytes("Name,Server Owner Email,FilePath,FileName`r`nSRV1,o@example.com,C:\caf")) + @([byte]0xE9) + @([System.Text.Encoding]::ASCII.GetBytes(",a.pfx`r`n")))
        [System.IO.File]::WriteAllBytes($path, $bytes)
        (@(Import-PfxFinding -Path $path))[0].FilePath | Should -Be ('C:\caf' + [char]0xE9)
    }

    It 'fails with a clear message when a required column is missing' {
        $folder = New-TestFolder
        $path = [System.IO.Path]::Combine($folder, 'missing.csv')
        [System.IO.File]::WriteAllText($path, "Name,FileName`r`nS1,a.pfx`r`n")
        { Import-PfxFinding -Path $path } | Should -Throw '*Server Owner Email*'
    }

    It 'reads addresses pasted from Outlook with display names' {
        @(Split-PfxAddressList -Value 'Smith, Bob <Bob@Example.com>; Team <team@example.com>') | Should -Be @('bob@example.com', 'team@example.com')
    }

    It 'prefers the Server Owner Email column over a Server Owner name column' {
        $folder = New-TestFolder
        $path = [System.IO.Path]::Combine($folder, 'ownername.csv')
        [System.IO.File]::WriteAllText($path, "Name,Server Owner,Server Owner Email,FilePath,FileName`r`nS1,Bob Smith,bob@example.com,C:\x,a.pfx`r`n")
        $row = @(Import-PfxFinding -Path $path)[0]
        $row.Issue | Should -BeNullOrEmpty
        $row.Recipients | Should -Be @('bob@example.com')
    }

    It 'flags a blank folder and keeps the same file listed for two owners' {
        $folder = New-TestFolder
        $path = [System.IO.Path]::Combine($folder, 'owners.csv')
        [System.IO.File]::WriteAllText($path, "Name,Server Owner Email,FilePath,FileName`r`nS1,d@example.com,C:\a,dup.pfx`r`nS1,e@example.com,C:\a,dup.pfx`r`nS2,d@example.com,,nofolder.pfx`r`n")
        $rows = @(Import-PfxFinding -Path $path)
        @($rows | Where-Object { $_.FileName -eq 'dup.pfx' }).Count | Should -Be 2
        ($rows | Where-Object { $_.FileName -eq 'nofolder.pfx' }).Issue | Should -Match 'Folder'
    }

    It 'converts an Excel serial date' {
        (ConvertTo-PfxDate -Value ([double]46311.6590277778)).Date | Should -Be ([datetime]::new(2026, 10, 16))
    }
}

Describe 'Get-PfxStigRule' {
    It 'maps <Caption> to <Expected>' -TestCases @(
        @{ Caption = 'Microsoft Windows Server 2025 Datacenter'; Expected = 'WN25-00-000240 (V-278008)' }
        @{ Caption = 'Microsoft Windows Server 2022 Standard Evaluation'; Expected = 'WN22-00-000240 (V-254261)' }
        @{ Caption = 'Microsoft Windows Server 2019 Standard'; Expected = 'WN19-00-000240 (V-205852)' }
        @{ Caption = 'Microsoft Windows Server 2016 Datacenter'; Expected = 'V-224842' }
        @{ Caption = 'Microsoft Windows Server 2012 R2 Standard'; Expected = 'Applicable Windows Server STIG' }
        @{ Caption = ''; Expected = 'Applicable Windows Server STIG' }
    ) {
        param($Caption, $Expected)
        (Get-PfxStigRule -Caption $Caption).Label | Should -Be $Expected
    }
}

Describe 'Group-PfxFindingByOwner' {
    BeforeAll {
        $script:Groups = @(Group-PfxFindingByOwner -Finding @(Import-PfxFinding -Path $SampleCsv))
    }

    It 'creates one email per owner or distro set' {
        $Groups.Count | Should -Be 4
    }

    It 'treats differently ordered distro lists as the same owner' {
        $team = $Groups | Where-Object { $_.RecipientKey -eq 'app-team-a@example.com;app-team-b@example.com' }
        $team.FileCount | Should -Be 2
    }

    It 'merges owner email case differences and groups servers under one owner' {
        $owner = $Groups | Where-Object { $_.RecipientKey -eq 'owner01@example.com' }
        $owner.ServerCount | Should -Be 2
        $owner.FileCount | Should -Be 10
    }

    It 'leaves unrouted rows out of every group' {
        @($Groups | ForEach-Object { $_.Findings } | Where-Object { $_.FileName -in @('orphan.pfx', 'bad-owner.pfx') }).Count | Should -Be 0
    }
}

Describe 'New-PfxNoticeHtml' {
    BeforeAll {
        $script:Config = Merge-PfxNoticeConfig -Config @{ InputPath = $SampleCsv; OutputRoot = (New-TestFolder) }
        $script:Groups = @(Group-PfxFindingByOwner -Finding @(Import-PfxFinding -Path $SampleCsv))
        $script:ReplyBy = $Now.Date.AddDays(14)
        $script:Html = @{}
        foreach ($g in $Groups) {
            $Html[$g.RecipientKey] = New-PfxNoticeHtml -Group $g -Config $Config -ReplyBy $ReplyBy -AttachmentName 'PFX-Findings_2026-12.csv'
        }
    }

    It 'lists every file for every owner' {
        foreach ($g in $Groups) {
            foreach ($f in $g.Findings) {
                $encoded = ConvertTo-PfxHtmlText -Text $f.FileName -AllowBreaks
                $Html[$g.RecipientKey] | Should -BeLike ('*' + $encoded + '*')
            }
        }
    }

    It 'uses only the house colors' {
        foreach ($text in $Html.Values) {
            $colors = @([regex]::Matches($text, '#[0-9a-fA-F]{6}\b') | ForEach-Object { $_.Value.ToLowerInvariant() } | Sort-Object -Unique)
            foreach ($c in $colors) { $c | Should -BeIn @('#007b86', '#f4f4f4', '#ffffff') }
        }
    }

    It 'HTML-encodes file names' {
        $Html['app-team-a@example.com;app-team-b@example.com'] | Should -Match '&amp;'
        $Html['app-team-a@example.com;app-team-b@example.com'] | Should -Match '&lt;old&gt;'
        $Html['app-team-a@example.com;app-team-b@example.com'] | Should -Not -Match '<old>'
    }

    It 'lets long paths wrap with <wbr> and never uses zero-width spaces or soft hyphens' {
        foreach ($text in $Html.Values) {
            $text | Should -Not -Match ([string][char]0x200B)
            $text | Should -Not -Match '&shy;|&#8203;'
        }
        $Html['owner01@example.com'] | Should -Match 'C:\\<wbr>ProgramData\\<wbr>'
    }

    It 'leads with the ask, the reply-by date and the three answers' {
        $text = $Html['owner01@example.com']
        $text | Should -Match 'ACTION REQUIRED BY WEDNESDAY, DECEMBER 30, 2026'
        $text | Should -Match 'Remove 10 certificate files from 2 servers'
        $text | Should -Match 'A - Files removed'
        $text | Should -Match 'B - Keep: an app needs them'
        $text | Should -Match 'C - Not sure'
        $text | Should -Match 'Acceptable Business Risk Justification'
        $text | Should -Match 'We will not delete anything for you'
        $text.IndexOf('A - Files removed') | Should -BeLessThan $text.IndexOf('CERT_<wbr>001')
    }

    It 'has a pre-filled mailto reply link per answer, addressed to ReplyTo' {
        $text = $Html['owner01@example.com']
        $links = @([regex]::Matches($text, 'href="(mailto:[^"]+)"') | ForEach-Object { [System.Net.WebUtility]::HtmlDecode($_.Groups[1].Value) })
        $links.Count | Should -Be 3
        foreach ($link in $links) { $link | Should -BeLike 'mailto:windows-gpo-team@example.com?subject=PFX-RESPONSE*' }
        [System.Uri]::UnescapeDataString($links[1]) | Should -Match 'Application name:'
        [System.Uri]::UnescapeDataString($links[0]) | Should -Match 'Servers: SERVER_01, SERVER_02'
    }

    It 'shows the STIG per server OS' {
        $text = $Html['owner01@example.com']
        $text | Should -Match 'WN22-00-000240'
        $text | Should -Match 'WN19-00-000240'
    }

    It 'shows a banner with the real recipients in test mode' {
        $g = $Groups[0]
        $text = New-PfxNoticeHtml -Group $g -Config $Config -ReplyBy $ReplyBy -TestRecipients $g.Recipients
        $text | Should -Match 'TEST MESSAGE'
    }

    It 'honors MaxRowsInBody' {
        $limited = $Config.Clone()
        $limited.MaxRowsInBody = 3
        $g = $Groups | Where-Object { $_.RecipientKey -eq 'owner01@example.com' }
        $text = New-PfxNoticeHtml -Group $g -Config $limited -ReplyBy $ReplyBy -AttachmentName 'x.csv'
        $text | Should -Match 'Showing the first 3 of 10 files'
        $text | Should -Not -Match 'CERT_<wbr>004'
    }
}

Describe 'ConvertTo-PfxAttachmentCsv' {
    BeforeAll {
        $script:Groups = @(Group-PfxFindingByOwner -Finding @(Import-PfxFinding -Path $SampleCsv))
    }

    It 'has the reply columns and no #TYPE line' {
        $csv = ConvertTo-PfxAttachmentCsv -Group $Groups[0]
        $csv | Should -Not -Match '#TYPE'
        $csv | Should -Match 'Owner Action \(A, B or C\)'
        $csv | Should -Match 'Application Name \(for B\)'
    }

    It 'round-trips the exact full path' {
        $g = $Groups | Where-Object { $_.RecipientKey -like 'app-team-a*' }
        $rows = @((ConvertTo-PfxAttachmentCsv -Group $g) | ConvertFrom-Csv)
        $rows.'Full Path' | Should -Contain ($g.Findings | Where-Object { $_.FileName -like 'ThisIs*' }).FullPath
    }

    It 'neutralizes spreadsheet formulas' {
        $g = $Groups | Where-Object { $_.RecipientKey -eq 'owner04@example.com' }
        ((ConvertTo-PfxAttachmentCsv -Group $g) | ConvertFrom-Csv).'File Name' | Should -Be "'=cmd.p12"
    }
}

Describe 'Invoke-PfxRemovalNotice' {
    It 'DryRun writes .html, .eml and .csv per owner and an Unrouted.csv' {
        $root = New-TestFolder
        $result = Invoke-PfxRemovalNotice -Config @{ InputPath = $SampleCsv; OutputRoot = $root } -Now $Now -WarningAction SilentlyContinue
        $result.Status | Should -Be 'Warning'
        $result.Saved | Should -Be 4
        $result.Unrouted | Should -Be 2
        $result.Sent | Should -Be 0
        @(Get-ChildItem -LiteralPath $result.OutputFolder -Filter *.eml).Count | Should -Be 4
        @(Get-ChildItem -LiteralPath $result.OutputFolder -Filter *.html).Count | Should -Be 4
        Test-Path -LiteralPath ([System.IO.Path]::Combine($result.OutputFolder, 'Unrouted.csv')) | Should -BeTrue
        Test-Path -LiteralPath ([System.IO.Path]::Combine($root, 'Logs', 'SentLog_2026-12.csv')) | Should -BeFalse
    }

    It 'writes .eml files with To, Reply-To, X-Unsent and the CSV attachment' {
        $root = New-TestFolder
        $result = Invoke-PfxRemovalNotice -Config @{ InputPath = $SampleCsv; OutputRoot = $root } -Now $Now -WarningAction SilentlyContinue
        $eml = [System.IO.File]::ReadAllText((Get-ChildItem -LiteralPath $result.OutputFolder -Filter '*owner01*.eml').FullName)
        $eml | Should -Match '(?m)^To: owner01@example.com'
        $eml | Should -Match '(?m)^Reply-To: .*windows-gpo-team@example.com'
        $eml | Should -Match '(?m)^X-Unsent: 1'
        $eml | Should -Match 'PFX-Findings_2026-12.csv'
        $eml | Should -Not -Match '(?m)^X-Sender:'
    }

    It 'rejects a relative path' {
        { Invoke-PfxRemovalNotice -Config @{ InputPath = 'pfx.csv'; OutputRoot = 'out' } } | Should -Throw '*full path*'
    }

    It 'rejects an unknown setting name' {
        { Invoke-PfxRemovalNotice -Config @{ InputPath = $SampleCsv; OutputRoot = (New-TestFolder); SmtpSever = 'x' } } | Should -Throw '*Unknown setting*'
    }

    It 'handles 150 files for one owner' {
        $root = New-TestFolder
        $result = Invoke-PfxRemovalNotice -Config @{ InputPath = $LargeCsv; OutputRoot = $root } -Now $Now -WarningAction SilentlyContinue
        $result.Saved | Should -Be 1
        $html = [System.IO.File]::ReadAllText((Get-ChildItem -LiteralPath $result.OutputFolder -Filter *.html).FullName)
        ([regex]::Matches($html, 'client_<wbr>')).Count | Should -Be 150
    }
}

Describe 'Send mode' -Tag 'Smtp' {
    BeforeAll {
        # Set PFX_TEST_SMTP_PORT to a local SMTP sink (for example
        # python -m aiosmtpd -n -l 127.0.0.1:2525) to run these tests.
        $script:SmtpPort = [int]('0' + $env:PFX_TEST_SMTP_PORT)
    }

    It 'sends one email per owner, logs it, and skips owners already emailed this month' -Skip:([string]::IsNullOrEmpty($env:PFX_TEST_SMTP_PORT)) {
        $root = New-TestFolder
        $config = @{ InputPath = $SampleCsv; OutputRoot = $root; Mode = 'Send'; SmtpServer = '127.0.0.1'; SmtpPort = $SmtpPort }
        $first = Invoke-PfxRemovalNotice -Config $config -Now $Now -WarningAction SilentlyContinue
        $first.Sent | Should -Be 4
        $second = Invoke-PfxRemovalNotice -Config $config -Now $Now.AddMinutes(1) -WarningAction SilentlyContinue
        $second.Sent | Should -Be 0
        $second.AlreadySent | Should -Be 4
        $third = Invoke-PfxRemovalNotice -Config $config -Now $Now.AddMinutes(2) -Force -WarningAction SilentlyContinue
        $third.Sent | Should -Be 4
    }

    It 'sends everything to TestRecipient without writing the sent log' -Skip:([string]::IsNullOrEmpty($env:PFX_TEST_SMTP_PORT)) {
        $root = New-TestFolder
        $config = @{ InputPath = $SampleCsv; OutputRoot = $root; Mode = 'Send'; SmtpServer = '127.0.0.1'; SmtpPort = $SmtpPort; TestRecipient = 'admin@example.com' }
        $result = Invoke-PfxRemovalNotice -Config $config -Now $Now -WarningAction SilentlyContinue
        $result.Sent | Should -Be 4
        Test-Path -LiteralPath ([System.IO.Path]::Combine($root, 'Logs', 'SentLog_2026-12.csv')) | Should -BeFalse
    }

    It 'reports Failed when the SMTP server cannot be reached' {
        $root = New-TestFolder
        $config = @{ InputPath = $SampleCsv; OutputRoot = $root; Mode = 'Send'; SmtpServer = '127.0.0.1'; SmtpPort = 1 }
        $result = Invoke-PfxRemovalNotice -Config $config -Now $Now -WarningAction SilentlyContinue
        $result.Status | Should -Be 'Failed'
        $result.Errors | Should -Be 1
        $result.NotAttempted | Should -Be 3
    }
}

Describe 'Script pane file' {
    BeforeAll {
        $script:ScriptPanePath = [System.IO.Path]::Combine($ProjectRoot, 'Send-PfxRemovalNotice.ScriptPane.ps1')
    }

    It 'is in sync with the module (run build\Build-ScriptPane.ps1 after editing the module)' {
        $temp = [System.IO.Path]::Combine((New-TestFolder), 'check.ps1')
        & ([System.IO.Path]::Combine($ProjectRoot, 'build', 'Build-ScriptPane.ps1')) -OutputPath $temp | Out-Null
        [System.IO.File]::ReadAllText($temp) | Should -BeExactly ([System.IO.File]::ReadAllText($ScriptPanePath))
    }

    It 'parses without errors' {
        $tokens = $null
        $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($ScriptPanePath, [ref]$tokens, [ref]$errors)
        @($errors).Count | Should -Be 0
    }

    It 'has no exit, $PSScriptRoot, Write-Host or Read-Host (unsafe in the ISE script pane)' {
        $tokens = $null
        $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($ScriptPanePath, [ref]$tokens, [ref]$errors)
        @($tokens | Where-Object { $_.Kind -eq 'Exit' }).Count | Should -Be 0
        @($tokens | Where-Object { $_.Kind -eq 'Variable' -and $_.Text -eq '$PSScriptRoot' }).Count | Should -Be 0
        @($tokens | Where-Object { $_.TokenFlags -band [System.Management.Automation.Language.TokenFlags]::CommandName -and $_.Text -in @('Write-Host', 'Read-Host') }).Count | Should -Be 0
    }

    It 'has no PowerShell 7 only operators' {
        $tokens = $null
        $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($ScriptPanePath, [ref]$tokens, [ref]$errors)
        $kinds = @('QuestionMark', 'QuestionQuestion', 'QuestionQuestionEquals', 'QuestionDot', 'QuestionLBracket', 'AndAnd', 'OrOr')
        @($tokens | Where-Object { $kinds -contains [string]$_.Kind }).Count | Should -Be 0
    }

    It 'runs end to end when pasted (settings pointed at the sample)' {
        $root = New-TestFolder
        $text = [System.IO.File]::ReadAllText($ScriptPanePath)
        $text = $text.Replace("'C:\Temp\PfxNotice\pfx_findings.csv'", "'" + $SampleCsv + "'").Replace("= 'C:\Temp\PfxNotice'", "= '" + $root + "'")
        $text = $text.Replace('$PfxNoticeResult | Format-List', '')
        $scriptBlock = [scriptblock]::Create($text)
        . $scriptBlock 3>$null
        $PfxNoticeResult.Saved | Should -Be 4
    }
}

Describe 'Repository hygiene' {
    It 'every source file is ASCII (Windows PowerShell 5.1 ISE reads BOM-less files as ANSI)' {
        $files = Get-ChildItem -LiteralPath $ProjectRoot -Recurse -File -Include *.ps1, *.psm1, *.psd1, *.md, *.csv, *.html
        foreach ($file in $files) {
            $bad = @([System.IO.File]::ReadAllBytes($file.FullName) | Where-Object { $_ -gt 127 })
            if ($bad.Count -gt 0) { throw "Non-ASCII bytes in $($file.FullName)" }
        }
    }
}
