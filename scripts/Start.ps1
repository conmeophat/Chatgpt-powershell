$ErrorActionPreference = 'Stop'
$runtime = Join-Path $PSScriptRoot '..\runtime\PhatAgent.ps1'
if (-not (Test-Path -LiteralPath $runtime -PathType Leaf)) { throw "Runtime not found: $runtime" }
& $runtime
