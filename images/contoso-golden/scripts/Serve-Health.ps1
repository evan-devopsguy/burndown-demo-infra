<#
    Serve-Health.ps1 — minimal HTTP health endpoint for the demo service.

    Deliberately boring: an HttpListener that answers /health with 200 once
    the host has its TLS certificate. This process only starts if
    bootstrap.ps1 got through the whole boot chain, so "target healthy"
    means "the boot chain worked".
#>
[CmdletBinding()]
param(
    [int]    $Port = 80,

    [Parameter(Mandatory)]
    [string] $CertPath,

    [string] $LogPath,

    # Test hook: exit after this many requests (0 = serve forever).
    [int]    $MaxRequests = 0
)

function Write-Log([string] $Message) {
    $line = '{0:s}Z  {1}' -f (Get-Date).ToUniversalTime(), $Message
    if ($LogPath) { Add-Content -Path $LogPath -Value $line }
    Write-Host $line
}

$listener = [System.Net.HttpListener]::new()
$listener.Prefixes.Add("http://+:$Port/")
$listener.Start()
Write-Log "health: listening on port $Port (cert: $CertPath)"

$served = 0
try {
    while ($listener.IsListening) {
        $context  = $listener.GetContext()
        $request  = $context.Request
        $response = $context.Response

        if ($request.Url.AbsolutePath -eq '/health') {
            $body = "ok - serving with certificate $([System.IO.Path]::GetFileName($CertPath))`n"
            $response.StatusCode = 200
        }
        else {
            $body = "not found`n"
            $response.StatusCode = 404
        }

        $bytes = [System.Text.Encoding]::UTF8.GetBytes($body)
        $response.ContentType = 'text/plain; charset=utf-8'
        $response.ContentLength64 = $bytes.Length
        $response.OutputStream.Write($bytes, 0, $bytes.Length)
        $response.Close()

        $served++
        if ($MaxRequests -gt 0 -and $served -ge $MaxRequests) { break }
    }
}
finally {
    $listener.Stop()
    Write-Log "health: stopped after $served request(s)"
}
