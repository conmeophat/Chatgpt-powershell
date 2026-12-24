param([string]$ConfigPath = (Join-Path $PSScriptRoot 'config.json'))
$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'PowerShell 7 or later is required.' }
if (-not $IsWindows) { throw 'PhatAgent currently requires Windows 10/11.' }
if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) { throw "Missing config file: $ConfigPath. Run scripts\Install.ps1 first." }

$config = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json -AsHashtable
$script:Workspace = [IO.Path]::GetFullPath([string]$config.Workspace).TrimEnd([char[]]@('\', '/'))
$script:Port = [int]$config.Port
$script:Token = [string]$config.Token
$script:AllowedCommands = @($config.AllowedCommands | ForEach-Object { ([string]$_).ToLowerInvariant() })
$script:MaxSteps = [Math]::Min([Math]::Max([int]$config.MaxSteps, 1), 30)
$script:CommandTimeout = [Math]::Min([Math]::Max([int]$config.CommandTimeoutSeconds, 1), 600)
$script:MaxReadBytes = [Math]::Min([Math]::Max([int]$config.MaxFileReadBytes, 1024), 2000000)
$script:MaxWriteBytes = [Math]::Min([Math]::Max([int]$config.MaxFileWriteBytes, 1024), 5000000)
$script:WorkspacePrefix = $script:Workspace + [IO.Path]::DirectorySeparatorChar
if ($script:Token.Length -lt 32) { throw 'Bridge token is missing or too short. Run scripts\Install.ps1 again.' }
if (-not (Test-Path -LiteralPath $script:Workspace -PathType Container)) { New-Item -ItemType Directory -Path $script:Workspace -Force | Out-Null }
if ((Get-Item -LiteralPath $script:Workspace -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Workspace root must not be a symbolic link or reparse point.' }

function Resolve-WorkspacePath {
    param([string]$RelativePath)
    if ([string]::IsNullOrWhiteSpace($RelativePath)) { $RelativePath = '.' }
    if ([IO.Path]::IsPathRooted($RelativePath)) { throw 'Only workspace-relative paths are allowed.' }
    $resolved = [IO.Path]::GetFullPath([IO.Path]::Combine($script:Workspace, $RelativePath))
    $inside = $resolved.Equals($script:Workspace, [StringComparison]::OrdinalIgnoreCase) -or $resolved.StartsWith($script:WorkspacePrefix, [StringComparison]::OrdinalIgnoreCase)
    if (-not $inside) { throw 'Path traversal outside the configured workspace was blocked.' }
    $relative = [IO.Path]::GetRelativePath($script:Workspace, $resolved)
    $cursor = $script:Workspace
    if ($relative -ne '.') {
        foreach ($part in ($relative -split '[\\/]')) {
            $cursor = Join-Path $cursor $part
            if (Test-Path -LiteralPath $cursor) {
                if ((Get-Item -LiteralPath $cursor -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Symbolic links and junctions are not allowed: $relative" }
            }
        }
    }
    return $resolved
}

function Add-PhatNativeType {
    if (-not ('PhatAgentNative' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class PhatAgentNative {
 [DllImport("user32.dll", SetLastError=true)] public static extern bool SetCursorPos(int x, int y);
 [DllImport("user32.dll", SetLastError=true)] public static extern void mouse_event(uint flags, uint dx, uint dy, uint data, UIntPtr extraInfo);
}
'@
    }
}

function Invoke-TaskStep {
    param([System.Collections.IDictionary]$Step)
    switch ([string]$Step.type) {
        'file.list' {
            $path = Resolve-WorkspacePath ([string]$Step.path)
            if (-not (Test-Path -LiteralPath $path -PathType Container)) { throw "Directory not found: $($Step.path)" }
            $items = if ([bool]$Step.recursive) { Get-ChildItem -LiteralPath $path -Force -Recurse -ErrorAction Stop } else { Get-ChildItem -LiteralPath $path -Force -ErrorAction Stop }
            return @($items | Select-Object -First 500 | ForEach-Object {
                [ordered]@{ name=$_.Name; path=[IO.Path]::GetRelativePath($script:Workspace,$_.FullName); kind=$(if ($_.PSIsContainer) {'directory'} else {'file'}); bytes=$(if ($_.PSIsContainer) {$null} else {$_.Length}) }
            })
        }
        'file.read' {
            $path = Resolve-WorkspacePath ([string]$Step.path)
            if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "File not found: $($Step.path)" }
            if ((Get-Item -LiteralPath $path).Length -gt $script:MaxReadBytes) { throw "File exceeds MaxFileReadBytes ($script:MaxReadBytes)." }
            return [ordered]@{ path=[IO.Path]::GetRelativePath($script:Workspace,$path); content=(Get-Content -LiteralPath $path -Raw -Encoding UTF8) }
        }
        'file.write' {
            $relative = [string]$Step.path
            $path = Resolve-WorkspacePath $relative
            if (Test-Path -LiteralPath $path -PathType Container) { throw 'file.write cannot replace a directory.' }
            $content = [string]$Step.content
            $bytes = [Text.Encoding]::UTF8.GetByteCount($content)
            if ($bytes -gt $script:MaxWriteBytes) { throw "Content exceeds MaxFileWriteBytes ($script:MaxWriteBytes)." }
            $parent = Split-Path -Parent $path
            if (-not (Test-Path -LiteralPath $parent -PathType Container)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
            $backupPath = $null
            if (Test-Path -LiteralPath $path -PathType Leaf) {
                $backupDirectory = Join-Path $script:Workspace '.phatagent-backups'
                New-Item -ItemType Directory -Path $backupDirectory -Force | Out-Null
                $safeName = $relative -replace '[\\/:]', '_'
                $backupPath = Join-Path $backupDirectory ($safeName + '.' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff') + '.bak')
                Copy-Item -LiteralPath $path -Destination $backupPath -Force
            }
            $temporaryPath = $path + '.phatagent-tmp'
            [IO.File]::WriteAllText($temporaryPath,$content,[Text.UTF8Encoding]::new($false))
            Move-Item -LiteralPath $temporaryPath -Destination $path -Force
            return [ordered]@{ path=[IO.Path]::GetRelativePath($script:Workspace,$path); bytes=$bytes; backup=$(if ($backupPath) {[IO.Path]::GetRelativePath($script:Workspace,$backupPath)} else {$null}) }
        }
        'process.run' {
            $executable = ([string]$Step.executable).ToLowerInvariant()
            if ($executable -notin $script:AllowedCommands) { throw "Executable '$executable' is not in AllowedCommands." }
            $command = Get-Command -Name $executable -CommandType Application -ErrorAction Stop | Select-Object -First 1
            $arguments = @($Step.arguments | ForEach-Object { [string]$_ })
            if ($arguments.Count -gt 80) { throw 'A process step may contain at most 80 arguments.' }
            if ($executable -eq 'git') {
                $joined = $arguments -join ' '
                if ($joined -match '(?i)(^|\s)(reset\s+--hard|clean\s+-[a-z]*f|push\s+.*--force|push\s+-f|branch\s+-D|checkout\s+--|restore\s+--worktree)(\s|$)') { throw 'A destructive Git command was blocked by the runtime policy.' }
            }
            $cwdRelative = if ($Step.Contains('cwd')) { [string]$Step.cwd } else { '.' }
            $cwd = Resolve-WorkspacePath $cwdRelative
            if (-not (Test-Path -LiteralPath $cwd -PathType Container)) { throw "Working directory not found: $cwdRelative" }
            $startInfo = [Diagnostics.ProcessStartInfo]::new()
            $startInfo.FileName = $command.Source; $startInfo.WorkingDirectory = $cwd
            $startInfo.UseShellExecute = $false; $startInfo.RedirectStandardOutput = $true; $startInfo.RedirectStandardError = $true; $startInfo.CreateNoWindow = $true
            foreach ($argument in $arguments) { [void]$startInfo.ArgumentList.Add($argument) }
            $process = [Diagnostics.Process]::new(); $process.StartInfo = $startInfo; [void]$process.Start()
            $stdoutTask = $process.StandardOutput.ReadToEndAsync(); $stderrTask = $process.StandardError.ReadToEndAsync()
            if (-not $process.WaitForExit($script:CommandTimeout * 1000)) { try {$process.Kill($true)} catch {}; throw "Process timed out after $script:CommandTimeout seconds." }
            $stdout = $stdoutTask.GetAwaiter().GetResult(); $stderr = $stderrTask.GetAwaiter().GetResult()
            return [ordered]@{ executable=$executable; exit_code=$process.ExitCode; stdout=$stdout.Substring(0,[Math]::Min($stdout.Length,30000)); stderr=$stderr.Substring(0,[Math]::Min($stderr.Length,15000)) }
        }
        'browser.open' {
            $uri = [Uri]([string]$Step.url)
            if ($uri.Scheme -notin @('http','https')) { throw 'Only HTTP and HTTPS URLs may be opened.' }
            Start-Process -FilePath $uri.AbsoluteUri | Out-Null
            return [ordered]@{ opened=$uri.AbsoluteUri }
        }
        'computer.click' {
            $x=[int]$Step.x; $y=[int]$Step.y
            if ($x -lt 0 -or $y -lt 0 -or $x -gt 32767 -or $y -gt 32767) { throw 'Coordinates must be in range 0..32767.' }
            $button = if ($Step.button) {[string]$Step.button} else {'left'}
            $flags = switch ($button) { 'left' { @(0x0002,0x0004) } 'right' { @(0x0008,0x0010) } 'middle' { @(0x0020,0x0040) } default { throw 'Mouse button must be left, right, or middle.' } }
            Add-PhatNativeType
            if (-not [PhatAgentNative]::SetCursorPos($x,$y)) { throw 'SetCursorPos failed.' }
            [PhatAgentNative]::mouse_event([uint32]$flags[0],0,0,0,[UIntPtr]::Zero); Start-Sleep -Milliseconds 60
            [PhatAgentNative]::mouse_event([uint32]$flags[1],0,0,0,[UIntPtr]::Zero)
            return [ordered]@{ clicked=$button; x=$x; y=$y }
        }
        'computer.type' {
            $text = [string]$Step.text
            if ($text.Length -gt 10000) { throw 'Text input is limited to 10000 characters.' }
            Add-Type -AssemblyName System.Windows.Forms
            $builder = [Text.StringBuilder]::new()
            foreach ($character in $text.ToCharArray()) {
                if ('+^%~(){}'.Contains([string]$character)) { [void]$builder.Append('{').Append($character).Append('}') } else { [void]$builder.Append($character) }
            }
            [Windows.Forms.SendKeys]::SendWait($builder.ToString())
            return [ordered]@{ typed_characters=$text.Length }
        }
        'computer.key' {
            $keys=[string]$Step.keys
            if ($keys.Length -gt 100) { throw 'Key sequence is limited to 100 characters.' }
            Add-Type -AssemblyName System.Windows.Forms
            [Windows.Forms.SendKeys]::SendWait($keys)
            return [ordered]@{ sent_keys=$keys }
        }
        default { throw "Unsupported step type '$($Step.type)'." }
    }
}

function Read-TcpRequest {
    param([System.Net.Sockets.TcpClient]$Client)
    $stream=$Client.GetStream(); $headerBytes=[Collections.Generic.List[byte]]::new(); $single=[byte[]]::new(1); $foundEnd=$false
    while ($headerBytes.Count -lt 16384) {
        if ($stream.Read($single,0,1) -eq 0) { throw 'Client disconnected before HTTP headers.' }
        $headerBytes.Add($single[0]); $count=$headerBytes.Count
        if ($count -ge 4 -and $headerBytes[$count-4] -eq 13 -and $headerBytes[$count-3] -eq 10 -and $headerBytes[$count-2] -eq 13 -and $headerBytes[$count-1] -eq 10) { $foundEnd=$true; break }
    }
    if (-not $foundEnd) { throw 'HTTP headers exceed 16 KB.' }
    $lines=[Text.Encoding]::ASCII.GetString($headerBytes.ToArray()) -split "\r\n"; $parts=$lines[0].Split(' ')
    if ($parts.Count -lt 2) { throw 'Malformed HTTP request line.' }
    $headers=@{}
    foreach ($line in ($lines | Select-Object -Skip 1)) {
        if (-not $line) { continue }; $separator=$line.IndexOf(':')
        if ($separator -gt 0) { $headers[$line.Substring(0,$separator).Trim()]=$line.Substring($separator+1).Trim() }
    }
    $length=if ($headers.ContainsKey('Content-Length')) {[int]$headers['Content-Length']} else {0}
    if ($length -lt 0 -or $length -gt 2500000) { throw 'Request body exceeds 2.5 MB.' }
    $bodyBytes=[byte[]]::new($length); $offset=0
    while ($offset -lt $length) { $read=$stream.Read($bodyBytes,$offset,$length-$offset); if ($read -le 0) {throw 'Client disconnected while sending body.'}; $offset+=$read }
    return @{ Method=$parts[0].ToUpperInvariant(); Path=([Uri]::new('http://127.0.0.1'+$parts[1])).AbsolutePath.TrimEnd('/'); Headers=$headers; Body=[Text.Encoding]::UTF8.GetString($bodyBytes) }
}

function Write-TcpResponse {
    param([System.Net.Sockets.TcpClient]$Client,[int]$Status,[object]$Body,[string]$Origin)
    $statusText=switch ($Status) { 200 {'OK'} 204 {'No Content'} 400 {'Bad Request'} 401 {'Unauthorized'} 404 {'Not Found'} 413 {'Payload Too Large'} default {'Internal Server Error'} }
    $payload=if ($null -eq $Body) {[byte[]]::new(0)} else {[Text.UTF8Encoding]::new($false).GetBytes((ConvertTo-Json -InputObject $Body -Depth 12 -Compress))}
    $crlf=[string][char]13+[string][char]10
    $header="HTTP/1.1 $Status $statusText"+$crlf+"Content-Type: application/json; charset=utf-8"+$crlf+"Content-Length: $($payload.Length)"+$crlf+"Connection: close"+$crlf+"Cache-Control: no-store"+$crlf
    if ($Origin -and ($Origin.StartsWith('chrome-extension://') -or $Origin.StartsWith('moz-extension://'))) {
        $header+="Access-Control-Allow-Origin: $Origin"+$crlf+"Vary: Origin"+$crlf+"Access-Control-Allow-Methods: GET, POST, OPTIONS"+$crlf+"Access-Control-Allow-Headers: Content-Type, X-PhatAgent-Token"+$crlf+"Access-Control-Max-Age: 600"+$crlf
    }
    $header+=$crlf; $headBytes=[Text.Encoding]::ASCII.GetBytes($header); $stream=$Client.GetStream()
    $stream.Write($headBytes,0,$headBytes.Length); if ($payload.Length -gt 0) {$stream.Write($payload,0,$payload.Length)}; $stream.Flush()
}

$tcp=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,$script:Port)
try {$tcp.Start()} catch {throw "Cannot bind 127.0.0.1:$script:Port. Is PhatAgent already running? $($_.Exception.Message)"}
Write-Host ''; Write-Host 'PhatAgent PowerShell Runtime 0.2.0' -ForegroundColor Cyan
Write-Host "Listening : http://127.0.0.1:$script:Port/" -ForegroundColor Green; Write-Host "Workspace : $script:Workspace"; Write-Host 'Press Ctrl+C to stop.'
try {
    while ($true) {
        $client=$tcp.AcceptTcpClient(); $origin=''
        try {
            $request=Read-TcpRequest -Client $client; $origin=[string]$request.Headers['Origin']
            if ($request.Method -eq 'OPTIONS') {Write-TcpResponse -Client $client -Status 204 -Body $null -Origin $origin; continue}
            if ($request.Method -eq 'GET' -and $request.Path -eq '/health') {
                Write-TcpResponse -Client $client -Status 200 -Origin $origin -Body ([ordered]@{status='ok';name='PhatAgent';version='0.2.0';workspace=$script:Workspace;port=$script:Port}); continue
            }
            if ($request.Method -ne 'POST' -or $request.Path -ne '/v1/execute') {Write-TcpResponse -Client $client -Status 404 -Body @{error='not_found'} -Origin $origin; continue}
            $supplied=[string]$request.Headers['X-PhatAgent-Token']; $expectedBytes=[Text.Encoding]::UTF8.GetBytes($script:Token); $suppliedBytes=[Text.Encoding]::UTF8.GetBytes($supplied)
            if (-not [Security.Cryptography.CryptographicOperations]::FixedTimeEquals($expectedBytes,$suppliedBytes)) {Write-TcpResponse -Client $client -Status 401 -Body @{error='unauthorized'} -Origin $origin; continue}
            $task=ConvertFrom-Json -InputObject $request.Body -AsHashtable
            if ($task.protocol -ne 'phatagent/v1') {throw 'Expected protocol phatagent/v1.'}
            if ([string]::IsNullOrWhiteSpace([string]$task.title)) {throw 'Task title is required.'}
            if ($null -eq $task.steps -or @($task.steps).Count -lt 1 -or @($task.steps).Count -gt $script:MaxSteps) {throw "Task must contain 1..$script:MaxSteps steps."}
            $results=[Collections.Generic.List[object]]::new(); $failed=$false
            for ($index=0; $index -lt @($task.steps).Count; $index++) {
                try {
                    $result=Invoke-TaskStep -Step $task.steps[$index]
                    $stepSuccess = -not ([string]$task.steps[$index].type -eq 'process.run' -and [int]$result.exit_code -ne 0)
                    if (-not $stepSuccess) { $failed=$true }
                    $results.Add([ordered]@{index=$index;type=[string]$task.steps[$index].type;success=$stepSuccess;result=$result})
                    if (-not $stepSuccess) { break }
                } catch {
                    $failed=$true
                    $results.Add([ordered]@{index=$index;type=[string]$task.steps[$index].type;success=$false;error=$_.Exception.Message})
                    break
                }
            }
            $response=[ordered]@{protocol='phatagent/v1';task_id=[string]$task.task_id;title=[string]$task.title;success=(-not $failed);completed_steps=$results.Count;results=@($results);executed_at=(Get-Date).ToString('o')}
            Write-TcpResponse -Client $client -Status 200 -Body $response -Origin $origin
        } catch {
            Write-Host "[ERROR] $($_.Exception.Message)" -ForegroundColor Red
            try {Write-TcpResponse -Client $client -Status 400 -Body @{error='task_failed';message=$_.Exception.Message} -Origin $origin} catch {}
        } finally {$client.Close()}
    }
} finally {$tcp.Stop(); Write-Host 'PhatAgent stopped.' -ForegroundColor Yellow}
