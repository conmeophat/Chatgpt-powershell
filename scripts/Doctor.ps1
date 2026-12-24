$ErrorActionPreference = 'Stop'
Write-Host 'PhatAgent Doctor' -ForegroundColor Cyan
if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'PowerShell 7+ is required.' }
Write-Host "[OK] PowerShell $($PSVersionTable.PSVersion)"
if (-not $IsWindows) { throw 'Windows 10/11 is required.' }
Write-Host '[OK] Windows platform'
$runtime = Join-Path $PSScriptRoot '..\runtime\PhatAgent.ps1'
$manifest = Join-Path $PSScriptRoot '..\extension\manifest.json'
$config = Join-Path $PSScriptRoot '..\runtime\config.json'
foreach ($file in @($runtime,$manifest)) {
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw "Missing required file: $file" }
    Write-Host "[OK] $file"
}
try {
    $null = Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json
    Write-Host '[OK] Extension manifest JSON'
} catch { throw "Invalid extension manifest: $($_.Exception.Message)" }
if (Test-Path -LiteralPath $config) {
    $settings = Get-Content -LiteralPath $config -Raw | ConvertFrom-Json
    if ($settings.Token.Length -lt 32) { throw 'Bridge token is invalid.' }
    if ($settings.BindAddress -ne '127.0.0.1') { throw 'BindAddress must remain 127.0.0.1.' }
    Write-Host "[OK] Config found; workspace = $($settings.Workspace)"
    try {
        $health = Invoke-RestMethod -Uri "http://127.0.0.1:$($settings.Port)/health" -TimeoutSec 3
        Write-Host "[OK] Runtime responds: $($health.name) $($health.version)"
    } catch {
        Write-Host '[INFO] Runtime is not running. Start with scripts\Start.ps1.'
    }
} else {
    Write-Host '[INFO] Config not found. Run scripts\Install.ps1.'
}
Write-Host 'Doctor completed.'
