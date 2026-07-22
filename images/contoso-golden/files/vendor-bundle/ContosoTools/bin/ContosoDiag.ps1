<#
    ContosoDiag.ps1 — support bundle collector (Contoso Server Tools 7.4)

    Collects host diagnostics into a support archive. Legacy trace capture
    (-IncludeLegacyTrace) loads the log4net appender from ..\diag\legacy-logging
    and only exists for pre-7.x ContosoTrace agents.
#>
[CmdletBinding()]
param(
    [string] $OutDir = (Join-Path $env:TEMP 'ContosoDiag'),
    [switch] $IncludeLegacyTrace
)

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
Get-ComputerInfo | Out-File (Join-Path $OutDir 'computer-info.txt')

if ($IncludeLegacyTrace) {
    $appender = Join-Path $PSScriptRoot '..\diag\legacy-logging\log4net.dll'
    Add-Type -Path $appender
    Write-Warning 'Legacy trace capture loaded (ContosoTrace 5.x compatibility).'
}

Write-Host "Diagnostics written to $OutDir"
