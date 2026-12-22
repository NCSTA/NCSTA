@{
    RootModule        = 'PatchInfo.psm1'
    FormatsToProcess  = @('PatchInfo.Format.ps1xml')
    ModuleVersion     = '1.0.0'
    GUID              = '7c0f4c0e-5b0c-4c5e-9a53-3f5b1a0b6d21'
    Author            = 'Infrastructure Operations'
    CompanyName       = ''
    Copyright         = '(c) Infrastructure Operations. All rights reserved.'
    Description       = 'Read-only triage of Windows servers reported as unable to patch: ccmcache vs installed KBs, reboot flags, SCCM client state and servicing errors.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @('Get-PatchInfo')
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
    PrivateData       = @{
        PSData = @{
            Tags = @('Patching', 'SCCM', 'ConfigMgr', 'WindowsUpdate', 'CBS', 'WindowsServer')
        }
    }
}
