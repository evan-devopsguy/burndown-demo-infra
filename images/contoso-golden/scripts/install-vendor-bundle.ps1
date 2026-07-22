<#
    install-vendor-bundle.ps1 — image-bake step that lays down the vendor
    bundle and the boot scripts. Run by Packer; also runs standalone in CI
    and local tests against any target directory.

    Modes (the three AMIs this scenario bakes):
      full      the baseline golden image: whole vendor bundle installed,
                including the flagged legacy-logging DLL
      deleted   "the confident delete": the whole bundle removed as
                remediation — including the module the boot chain needs
      surgical  the correct fix: only diag\legacy-logging removed; the
                Contoso.CertTools module survives
#>
[CmdletBinding()]
param(
    [ValidateSet('full', 'deleted', 'surgical')]
    [string] $Mode = 'full',

    # Directory containing the ContosoTools payload (i.e. files/vendor-bundle).
    [Parameter(Mandatory)]
    [string] $Source,

    # Directory containing bootstrap.ps1 and Serve-Health.ps1.
    [Parameter(Mandatory)]
    [string] $ScriptSource,

    [string] $Dest     = 'C:\Program Files\Contoso Tools',
    [string] $StateDir = 'C:\ProgramData\Contoso'
)

$ErrorActionPreference = 'Stop'

New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
Copy-Item (Join-Path $ScriptSource 'bootstrap.ps1')    $StateDir -Force
Copy-Item (Join-Path $ScriptSource 'Serve-Health.ps1') $StateDir -Force
Write-Host "installed boot scripts to $StateDir"

switch ($Mode) {
    'full' {
        New-Item -ItemType Directory -Force -Path $Dest | Out-Null
        Copy-Item -Recurse -Force (Join-Path $Source 'ContosoTools\*') $Dest
        Write-Host "installed full vendor bundle to $Dest"
    }
    'surgical' {
        New-Item -ItemType Directory -Force -Path $Dest | Out-Null
        Copy-Item -Recurse -Force (Join-Path $Source 'ContosoTools\*') $Dest
        Remove-Item -Recurse -Force (Join-Path $Dest 'diag\legacy-logging')
        Write-Host "installed vendor bundle to $Dest, removed diag\legacy-logging (surgical remediation)"
    }
    'deleted' {
        # The remediation this episode is about: the whole bundle is gone.
        Write-Host "vendor bundle NOT installed (mode=deleted simulates removing it from the bake)"
    }
}

Set-Content -Path (Join-Path $StateDir 'image-mode.txt') -Value $Mode
