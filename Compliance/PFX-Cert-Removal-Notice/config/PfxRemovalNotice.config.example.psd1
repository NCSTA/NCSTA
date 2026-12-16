# Example settings for running from the module instead of the script pane:
#   Import-Module .\modules\PfxRemovalNotice
#   $settings = Import-PowerShellDataFile .\config\PfxRemovalNotice.config.psd1
#   Invoke-PfxRemovalNotice -Config $settings
# Copy this file to PfxRemovalNotice.config.psd1 (ignored by git) and edit it.
# Any setting left out uses the default from Get-PfxNoticeDefaultConfig.
@{
    InputPath          = 'C:\Temp\PfxNotice\pfx_findings.csv'
    OutputRoot         = 'C:\Temp\PfxNotice'
    Mode               = 'DryRun'
    TestRecipient      = ''
    SmtpServer         = 'smtp.example.com'
    SmtpPort           = 25
    UseSsl             = $false
    From               = 'windows-gpo-team@example.com'
    FromDisplayName    = 'Windows GPO Team'
    Cc                 = @()
    ResponseDays       = 14
}
