function Get-ContosoTlsCertificate {
    <#
    .SYNOPSIS
        Fetches this host's TLS certificate material from the configured
        secret store and writes it to the local certificate drop path.
    .NOTES
        Ships inside the Contoso Server Tools bundle. Provisioning scripts
        import this module by path from the bundle install location.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $SecretId,

        [string] $OutFile = (Join-Path $env:ProgramData 'Contoso\tls\server.pem'),

        [string] $AwsCli = 'aws'
    )

    $dir = Split-Path -Parent $OutFile
    New-Item -ItemType Directory -Force -Path $dir | Out-Null

    $pem = & $AwsCli secretsmanager get-secret-value --secret-id $SecretId --query SecretString --output text
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace(($pem | Out-String))) {
        throw "Get-ContosoTlsCertificate: failed to fetch secret '$SecretId' (aws exit code $LASTEXITCODE)"
    }

    Set-Content -Path $OutFile -Value $pem -Encoding ascii
    return $OutFile
}

Export-ModuleMember -Function Get-ContosoTlsCertificate
