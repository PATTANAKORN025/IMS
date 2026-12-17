<#
.SYNOPSIS
    Generate a local self-signed TLS certificate for ims-proxy.
.DESCRIPTION
    Creates proxy/certs/ims.crt and proxy/certs/ims.key with localhost/127.0.0.1
    subjectAltNames. For production, replace these files with certificates from
    your trusted CA. The proxy/certs/ directory is gitignored.
#>
[CmdletBinding()]
param (
    [string]$CertDir = ".\proxy\certs",
    [string]$CommonName = "localhost",
    [int]$Days = 825
)

$ErrorActionPreference = "Stop"
$rootDir = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
Set-Location $rootDir

$openssl = $null
$cmd = Get-Command openssl -ErrorAction SilentlyContinue
if ($cmd) { $openssl = $cmd.Source }
if (-not $openssl) {
    foreach ($candidate in @(
        "C:\Program Files\Git\usr\bin\openssl.exe",
        "C:\Program Files\Git\mingw64\bin\openssl.exe"
    )) {
        if (Test-Path $candidate) { $openssl = $candidate; break }
    }
}
if (-not $openssl) { throw "openssl.exe not found. Install Git for Windows or OpenSSL." }

if (-not (Test-Path $CertDir)) {
    New-Item -ItemType Directory -Path $CertDir -Force | Out-Null
}
$keyPath = Join-Path $CertDir "ims.key"
$certPath = Join-Path $CertDir "ims.crt"

$previousErrorAction = $ErrorActionPreference
$ErrorActionPreference = "Continue"
try {
    & $openssl req -x509 -nodes -newkey rsa:2048 -days $Days `
        -keyout $keyPath -out $certPath `
        -subj "/CN=$CommonName" `
        -addext "subjectAltName=DNS:$CommonName,DNS:ims-proxy,IP:127.0.0.1" 2>$null | Out-Null
    $exitCode = $LASTEXITCODE
} finally {
    $ErrorActionPreference = $previousErrorAction
}
if ($exitCode -ne 0) { throw "openssl failed with exit $exitCode" }

Write-Host "Generated $certPath and $keyPath"
