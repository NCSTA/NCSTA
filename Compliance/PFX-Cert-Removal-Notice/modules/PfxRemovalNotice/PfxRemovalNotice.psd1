@{
    RootModule        = 'PfxRemovalNotice.psm1'
    ModuleVersion     = '0.1.0'
    GUID              = '6b0e2f43-8f0c-4a52-9d3e-2c1f7a5b9e14'
    Author            = 'Windows GPO Team'
    Description       = 'Emails server owners the .pfx/.p12 certificate installation files found by the SCCM scan (STIG: software certificate installation files removed).'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'Get-PfxNoticeDefaultConfig',
        'Merge-PfxNoticeConfig',
        'Test-PfxNoticeConfig',
        'Test-PfxEmailAddress',
        'Split-PfxAddressList',
        'Read-PfxTextFile',
        'ConvertTo-PfxDate',
        'Import-PfxFinding',
        'Get-PfxStigRule',
        'Group-PfxFindingByOwner',
        'ConvertTo-PfxHtmlText',
        'New-PfxNoticeSubject',
        'Get-PfxReplyOption',
        'New-PfxReplyLink',
        'New-PfxNoticeHtml',
        'ConvertTo-PfxAttachmentCsv',
        'New-PfxMailMessage',
        'Save-PfxMailMessageAsEml',
        'Invoke-PfxRemovalNotice'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
