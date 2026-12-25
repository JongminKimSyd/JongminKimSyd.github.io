param(
    [ValidateSet('Install', 'Uninstall', 'Watch')]
    [string]$Action = 'Install'
)

$ErrorActionPreference = 'Stop'
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '.')).Path
$RepoName = Split-Path $RepoRoot -Leaf
$TaskName = "GitAutoPush-$RepoName"
$LogDirectory = Join-Path $env:LOCALAPPDATA 'GitAutoPush'
$LogPath = Join-Path $LogDirectory "$RepoName.log"

function Write-Log {
    param([string]$Message)

    if (-not (Test-Path $LogDirectory)) {
        New-Item -ItemType Directory -Path $LogDirectory -Force | Out-Null
    }

    $line = '{0} {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
}

function Invoke-Git {
    param([string[]]$GitArguments)

    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $output = & git -C $RepoRoot @GitArguments 2>&1
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }

    if ($exitCode -ne 0) {
        throw "git $($GitArguments -join ' ') failed ($exitCode): $($output -join ' ')"
    }

    return ($output -join "`n")
}

function Test-WorkingTreeChanges {
    $status = Invoke-Git -GitArguments @('status', '--porcelain', '--untracked-files=all')
    return -not [string]::IsNullOrWhiteSpace($status)
}

function Install-Watcher {
    $powerShell = Join-Path $PSHOME 'powershell.exe'
    $arguments = '-NoProfile -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "{0}" -Action Watch' -f $PSCommandPath
    $taskAction = New-ScheduledTaskAction -Execute $powerShell -Argument $arguments -WorkingDirectory $RepoRoot
    $taskTrigger = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
    $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited

    Register-ScheduledTask -TaskName $TaskName -Action $taskAction -Trigger $taskTrigger -Principal $principal -Description "Commit and push changes in $RepoRoot" -Force | Out-Null
    Start-ScheduledTask -TaskName $TaskName
    Write-Log "Installed and started scheduled watcher for $RepoRoot."
    Write-Output "Automatic commit and push is enabled for $RepoRoot. The watcher starts at sign-in."
}

function Remove-Watcher {
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($null -ne $task) {
        Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
        Write-Log "Removed scheduled watcher for $RepoRoot."
        Write-Output "Automatic commit and push has been disabled."
    }
    else {
        Write-Output "No scheduled watcher was installed for $RepoRoot."
    }
}

function Start-Watching {
    $null = Invoke-Git -GitArguments @('rev-parse', '--show-toplevel')
    $null = Invoke-Git -GitArguments @('remote', 'get-url', 'origin')

    $watcher = New-Object System.IO.FileSystemWatcher
    $watcher.Path = $RepoRoot
    $watcher.IncludeSubdirectories = $true
    $watcher.NotifyFilter = [System.IO.NotifyFilters]'FileName, DirectoryName, LastWrite, Size'

    $sourcePrefix = "GitAutoPush-$([guid]::NewGuid().ToString('N'))"
    $eventNames = @('Changed', 'Created', 'Deleted', 'Renamed', 'Error')
    foreach ($eventName in $eventNames) {
        Register-ObjectEvent -InputObject $watcher -EventName $eventName -SourceIdentifier "$sourcePrefix.$eventName" | Out-Null
    }

    $watcher.EnableRaisingEvents = $true
    $pending = Test-WorkingTreeChanges
    $pushNeeded = $false
    $lastChange = [DateTime]::UtcNow
    $retryAfter = [DateTime]::UtcNow
    Write-Log "Watching $RepoRoot."

    try {
        while ($true) {
            $event = Wait-Event -Timeout 1
            if ($null -ne $event) {
                $eventPath = $event.SourceEventArgs.FullPath
                $gitMetadataPath = Join-Path $RepoRoot '.git'
                $gitMetadataPrefix = $gitMetadataPath + [System.IO.Path]::DirectorySeparatorChar
                $isGitMetadataEvent = $eventPath -and (
                    $eventPath.Equals($gitMetadataPath, [StringComparison]::OrdinalIgnoreCase) -or
                    $eventPath.StartsWith($gitMetadataPrefix, [StringComparison]::OrdinalIgnoreCase)
                )

                if ($event.SourceIdentifier -eq "$sourcePrefix.Error" -or ($eventPath -and -not $isGitMetadataEvent)) {
                    $pending = $true
                    $lastChange = [DateTime]::UtcNow
                }
                Remove-Event -EventIdentifier $event.EventIdentifier
            }

            if (-not $pending -or ([DateTime]::UtcNow - $lastChange).TotalSeconds -lt 5 -or [DateTime]::UtcNow -lt $retryAfter) {
                continue
            }

            try {
                if (Test-WorkingTreeChanges) {
                    $null = Invoke-Git -GitArguments @('add', '--all')
                    & git -C $RepoRoot diff --cached --quiet
                    $diffExitCode = $LASTEXITCODE

                    if ($diffExitCode -eq 1) {
                        $message = 'Auto-push: {0}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
                        $null = Invoke-Git -GitArguments @('commit', '-m', $message)
                        $pushNeeded = $true
                        Write-Log "Created commit: $message"
                    }
                    elseif ($diffExitCode -ne 0) {
                        throw "git diff --cached --quiet failed ($diffExitCode)."
                    }
                }

                if ($pushNeeded) {
                    $null = Invoke-Git -GitArguments @('push', '--set-upstream', 'origin', 'HEAD')
                    $pushNeeded = $false
                    Write-Log 'Pushed the current branch to origin.'
                }

                $pending = $false
                $retryAfter = [DateTime]::UtcNow
            }
            catch {
                Write-Log "Automatic commit or push failed: $($_.Exception.Message)"
                $pending = $true
                $retryAfter = [DateTime]::UtcNow.AddSeconds(30)
            }
        }
    }
    finally {
        $watcher.EnableRaisingEvents = $false
        foreach ($eventName in $eventNames) {
            Unregister-Event -SourceIdentifier "$sourcePrefix.$eventName" -ErrorAction SilentlyContinue
        }
        $watcher.Dispose()
    }
}

switch ($Action) {
    'Install' { Install-Watcher }
    'Uninstall' { Remove-Watcher }
    'Watch' { Start-Watching }
}
