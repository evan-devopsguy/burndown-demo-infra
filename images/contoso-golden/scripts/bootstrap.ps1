<#
    bootstrap.ps1 — boot-time provisioning for the golden image.

    Invoked by the launch template's user_data on every instance launch.
    Fetches this host's TLS certificate from Secrets Manager (via the
    Contoso.CertTools module that ships in the vendor bundle), then starts
    the health endpoint the load balancer probes.

    The dependency chain this scenario is about:
        user_data -> bootstrap.ps1 -> Import-Module (vendor bundle)
                  -> Get-ContosoTlsCertificate -> Serve-Health.ps1
    Remove the bundle and the chain snaps at Import-Module: no cert, no
    health server, and the ASG replaces the instance forever.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $SecretId,

    [string] $BundleRoot = 'C:\Program Files\Contoso Tools',
    [string] $StateDir   = 'C:\ProgramData\Contoso',
    [int]    $Port       = 80,

    # Test hook: run the full boot chain but do not block on the listener.
    [switch] $NoServe
)

New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
$log = Join-Path $StateDir 'bootstrap.log'

function Write-Log([string] $Message) {
    $line = '{0:s}Z  {1}' -f (Get-Date).ToUniversalTime(), $Message
    Add-Content -Path $log -Value $line
    Write-Host $line
}

try {
    $modulePath = Join-Path $BundleRoot 'Modules\Contoso.CertTools'
    Write-Log "boot: importing Contoso.CertTools from '$modulePath'"
    Import-Module $modulePath -ErrorAction Stop

    $certPath = Join-Path $StateDir 'tls\server.pem'
    Write-Log "boot: fetching TLS certificate from secret '$SecretId'"
    $certPath = Get-ContosoTlsCertificate -SecretId $SecretId -OutFile $certPath
    Write-Log "boot: certificate written to '$certPath'"
}
catch {
    Write-Log "boot FAILED: $($_.Exception.Message)"
    Write-Log 'boot: health server will NOT start; this instance will fail its target-group health check and be replaced'
    exit 1
}

Write-Log "boot: starting health server on port $Port"
if (-not $NoServe) {
    & (Join-Path $PSScriptRoot 'Serve-Health.ps1') -Port $Port -CertPath $certPath -LogPath $log
}
