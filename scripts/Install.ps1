param(
    [string]$Workspace = (Join-Path $HOME 'Projects'),
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'Run installer with PowerShell 7 (pwsh).' }

$runtimeDirectory = Join-Path $PSScriptRoot '..\runtime'
$configPath = Join-Path $runtimeDirectory 'config.json'
$workspacePath = [IO.Path]::GetFullPath($Workspace)
$root = [IO.Path]::GetPathRoot($workspacePath)
if ($workspacePath.TrimEnd('\','/') -eq $root.TrimEnd('\','/')) {
    throw 'Do not grant PhatAgent access to a drive root. Choose a dedicated project folder.'
}
if ((Test-Path -LiteralPath $configPath) -and -not $Force) {
    throw "Config already exists at $configPath. Use -Force to replace it (a new token will be generated)."
}
New-Item -ItemType Directory -Path $runtimeDirectory -Force | Out-Null
New-Item -ItemType Directory -Path $workspacePath -Force | Out-Null

$random = [Security.Cryptography.RandomNumberGenerator]::GetBytes(48)
$token = [Convert]::ToBase64String($random).TrimEnd('=').Replace('+','-').Replace('/','_')
$config = [ordered]@{
    BindAddress = '127.0.0.1'
    Port = 8765
    Token = $token
    Workspace = $workspacePath
    AllowedCommands = @('git','python','py','uv','node','dotnet','cargo','rustc','go','pytest','ruff')
    MaxSteps = 20
    CommandTimeoutSeconds = 120
    MaxFileReadBytes = 500000
    MaxFileWriteBytes = 1000000
}
[IO.File]::WriteAllText($configPath,(ConvertTo-Json -InputObject $config -Depth 5)+[Environment]::NewLine,[Text.UTF8Encoding]::new($false))

Write-Host ''
Write-Host 'PhatAgent configuration created.' -ForegroundColor Green
Write-Host "Workspace: $workspacePath"
Write-Host "Config   : $configPath"
Write-Host ''
Write-Host 'Copy this token into the browser extension Options page:' -ForegroundColor Yellow
Write-Host $token -ForegroundColor Cyan
Write-Host ''
Write-Host 'Keep config.json and this token private. Never commit the config file.'
