@{
    RootModule        = 'Contoso.CertTools.psm1'
    ModuleVersion     = '3.2.1'
    GUID              = '6f1f0c2e-8b3a-4a51-9c1e-2b7d94c0aa41'
    Author            = 'Contoso Ltd.'
    CompanyName       = 'Contoso Ltd.'
    Copyright         = '(c) 2012-2019 Contoso Ltd. All rights reserved.'
    Description       = 'Certificate provisioning helpers for Contoso-managed Windows hosts.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @('Get-ContosoTlsCertificate')
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
