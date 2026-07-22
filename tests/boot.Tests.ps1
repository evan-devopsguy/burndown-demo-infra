<#
    boot.Tests.ps1 — proves the boot chain's behavior in all three image
    modes without AWS: a stubbed `aws` CLI stands in for Secrets Manager.

    full      -> boot succeeds, cert lands, health endpoint answers 200
    deleted   -> boot fails loudly at Import-Module, no cert, no server
    surgical  -> boot succeeds exactly like full, flagged DLL gone

    Runs on windows-latest in CI (HttpListener needs admin for the http://+
    prefix, which runners have). Requires Pester 5.
#>

BeforeAll {
    $repoRoot   = Split-Path $PSScriptRoot -Parent
    $imgScripts = Join-Path $repoRoot 'images/contoso-golden/scripts'
    $payload    = Join-Path $repoRoot 'images/contoso-golden/files/vendor-bundle'

    # Stub `aws`: answers any invocation with a fake PEM on stdout, exit 0.
    $stubDir = Join-Path $TestDrive 'stub'
    New-Item -ItemType Directory -Force -Path $stubDir | Out-Null
    @(
        '@echo off'
        'echo -----BEGIN CERTIFICATE-----'
        'echo ZmFrZS1kZW1vLWNlcnQtZm9yLXRlc3Rz'
        'echo -----END CERTIFICATE-----'
    ) | Set-Content -Path (Join-Path $stubDir 'aws.cmd') -Encoding ascii
    $env:PATH = "$stubDir;$env:PATH"

    function Install-DemoImage {
        param([string] $Mode)
        $root = Join-Path $TestDrive $Mode
        $dest  = Join-Path $root 'Program Files\Contoso Tools'
        $state = Join-Path $root 'ProgramData\Contoso'
        & (Join-Path $imgScripts 'install-vendor-bundle.ps1') `
            -Mode $Mode -Source $payload -ScriptSource $imgScripts `
            -Dest $dest -StateDir $state | Out-Null
        [pscustomobject]@{ Bundle = $dest; State = $state }
    }

    function Invoke-Boot {
        param([pscustomobject] $Image)
        pwsh -NoProfile -File (Join-Path $Image.State 'bootstrap.ps1') `
            -SecretId 'demo-secret' -BundleRoot $Image.Bundle `
            -StateDir $Image.State -NoServe *> $null
        $LASTEXITCODE
    }
}

Describe 'full bundle (baseline golden image)' {
    BeforeAll {
        $img  = Install-DemoImage -Mode full
        $exit = Invoke-Boot -Image $img
    }

    It 'boots successfully' {
        $exit | Should -Be 0
    }

    It 'fetches the TLS certificate through the bundle module' {
        $cert = Join-Path $img.State 'tls\server.pem'
        $cert | Should -Exist
        Get-Content $cert -Raw | Should -Match 'BEGIN CERTIFICATE'
    }

    It 'ships the flagged legacy DLL (the finding is real)' {
        Join-Path $img.Bundle 'diag\legacy-logging\log4net.dll' | Should -Exist
    }

    It 'serves 200 on /health once booted' {
        $cert   = Join-Path $img.State 'tls\server.pem'
        $server = Start-Process pwsh -PassThru -WindowStyle Hidden -ArgumentList @(
            '-NoProfile', '-File', (Join-Path $img.State 'Serve-Health.ps1'),
            '-Port', '18080', '-CertPath', $cert, '-MaxRequests', '1'
        )
        try {
            $response = $null
            foreach ($i in 1..20) {
                try {
                    $response = Invoke-WebRequest -Uri 'http://localhost:18080/health' -UseBasicParsing -TimeoutSec 2
                    break
                } catch { Start-Sleep -Milliseconds 500 }
            }
            $response.StatusCode | Should -Be 200
            $response.Content | Should -Match 'ok - serving with certificate'
        }
        finally {
            if (-not $server.HasExited) { $server | Stop-Process -Force }
        }
    }
}

Describe 'deleted bundle (the confident delete)' {
    BeforeAll {
        $img  = Install-DemoImage -Mode deleted
        $exit = Invoke-Boot -Image $img
    }

    It 'fails the boot chain' {
        $exit | Should -Be 1
    }

    It 'never writes a certificate' {
        Join-Path $img.State 'tls\server.pem' | Should -Not -Exist
    }

    It 'says exactly why in the boot log' {
        $log = Get-Content (Join-Path $img.State 'bootstrap.log') -Raw
        $log | Should -Match 'boot FAILED'
        $log | Should -Match 'health server will NOT start'
    }
}

Describe 'surgical fix (remove only the flagged corner)' {
    BeforeAll {
        $img  = Install-DemoImage -Mode surgical
        $exit = Invoke-Boot -Image $img
    }

    It 'boots successfully' {
        $exit | Should -Be 0
    }

    It 'still fetches the certificate — the module survived' {
        Join-Path $img.State 'tls\server.pem' | Should -Exist
    }

    It 'no longer ships the flagged DLL' {
        Join-Path $img.Bundle 'diag\legacy-logging' | Should -Not -Exist
    }
}
