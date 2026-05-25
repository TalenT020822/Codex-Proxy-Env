[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('status', 'enable', 'disable', 'restore', 'verify')]
    [string]$Action,

    [string]$Proxy,

    [string]$NoProxy = 'localhost,127.0.0.1,::1,*.localhost,*.local,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,169.254.0.0/16,fe80::/10',

    [switch]$Force,

    [switch]$NoDoctor
)

$ErrorActionPreference = 'Stop'

$ProxyNames = @('HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY')
$ManagedNames = @('HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NO_PROXY')
$CleanupNames = @('HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NO_PROXY', 'http_proxy', 'https_proxy', 'all_proxy', 'no_proxy')

function Get-CodexHome {
    if ($env:CODEX_HOME) {
        return $env:CODEX_HOME
    }
    return Join-Path $HOME '.codex'
}

function Get-BackupPath {
    $codexHome = Get-CodexHome
    New-Item -ItemType Directory -Force -Path $codexHome | Out-Null
    return Join-Path $codexHome 'codex-proxy-env.backup.json'
}

function Get-UserEnv {
    param([Parameter(Mandatory = $true)][string]$Name)
    return [Environment]::GetEnvironmentVariable($Name, 'User')
}

function Set-ManagedEnv {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [AllowNull()][string]$Value
    )

    [Environment]::SetEnvironmentVariable($Name, $Value, 'User')
    $processPath = 'Env:\' + $Name
    if ([string]::IsNullOrEmpty($Value)) {
        Remove-Item -Path $processPath -ErrorAction SilentlyContinue
    } else {
        Set-Item -Path $processPath -Value $Value
    }
}

function Sync-ProcessEnvFromUser {
    foreach ($name in $CleanupNames) {
        $value = Get-UserEnv -Name $name
        $processPath = 'Env:\' + $name
        if ([string]::IsNullOrEmpty($value)) {
            Remove-Item -Path $processPath -ErrorAction SilentlyContinue
        } else {
            Set-Item -Path $processPath -Value $value
        }
    }
}

function Send-EnvironmentChanged {
    $type = 'Win32.NativeMethods'
    if (-not ($type -as [type])) {
        $signature = @'
[DllImport("user32.dll", SetLastError=true, CharSet=CharSet.Auto)]
public static extern IntPtr SendMessageTimeout(
    IntPtr hWnd,
    uint Msg,
    UIntPtr wParam,
    string lParam,
    uint fuFlags,
    uint uTimeout,
    out UIntPtr lpdwResult);
'@
        Add-Type -MemberDefinition $signature -Name NativeMethods -Namespace Win32
    }

    $result = [UIntPtr]::Zero
    [Win32.NativeMethods]::SendMessageTimeout([IntPtr]0xffff, 0x1A, [UIntPtr]::Zero, 'Environment', 2, 5000, [ref]$result) | Out-Null
}

function Test-LocalPort {
    param(
        [Parameter(Mandatory = $true)][int]$Port,
        [int]$TimeoutMs = 300
    )

    $client = [System.Net.Sockets.TcpClient]::new()
    try {
        $async = $client.BeginConnect('127.0.0.1', $Port, $null, $null)
        if (-not $async.AsyncWaitHandle.WaitOne($TimeoutMs, $false)) {
            return $false
        }
        $client.EndConnect($async)
        return $true
    } catch {
        return $false
    } finally {
        $client.Close()
    }
}

function Resolve-Proxy {
    param([string]$RequestedProxy)

    if (-not [string]::IsNullOrWhiteSpace($RequestedProxy)) {
        if ($RequestedProxy -notmatch '^[a-zA-Z][a-zA-Z0-9+.-]*://') {
            return 'http://' + $RequestedProxy
        }
        return $RequestedProxy
    }

    $ports = @(7897, 7890, 7891, 7892, 1080, 10808, 8080, 8118, 8888)
    $openPorts = @()
    foreach ($port in $ports) {
        if (Test-LocalPort -Port $port) {
            $openPorts += $port
        }
    }

    if ($openPorts.Count -eq 0) {
        throw 'No common local proxy port was detected. Re-run with -Proxy, for example -Proxy http://127.0.0.1:7897.'
    }

    if ($openPorts.Count -gt 1 -and -not $Force) {
        $list = ($openPorts | ForEach-Object { 'http://127.0.0.1:' + $_ }) -join ', '
        throw "Multiple local proxy ports were detected: $list. Re-run with -Proxy to choose one, or use -Force to pick the first preferred port."
    }

    return 'http://127.0.0.1:' + $openPorts[0]
}

function Backup-CurrentEnv {
    $backupPath = Get-BackupPath
    if ((Test-Path -LiteralPath $backupPath) -and -not $Force) {
        Write-Host "Backup already exists: $backupPath"
        return
    }

    $values = [ordered]@{}
    foreach ($name in $CleanupNames) {
        $values[$name] = Get-UserEnv -Name $name
    }

    $backup = [ordered]@{
        created_at = (Get-Date).ToString('o')
        values = $values
    }
    $backup | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $backupPath -Encoding UTF8
    Write-Host "Saved backup: $backupPath"
}

function Assert-NoUnexpectedOverwrite {
    param(
        [Parameter(Mandatory = $true)][string]$TargetProxy,
        [Parameter(Mandatory = $true)][string]$TargetNoProxy
    )

    $desired = @{
        HTTP_PROXY = $TargetProxy
        HTTPS_PROXY = $TargetProxy
        ALL_PROXY = $TargetProxy
        NO_PROXY = $TargetNoProxy
    }

    $conflicts = @()
    foreach ($name in $ManagedNames) {
        $current = Get-UserEnv -Name $name
        if (-not [string]::IsNullOrEmpty($current) -and $current -ne $desired[$name]) {
            $conflicts += "$name=$current"
        }
    }

    if ($conflicts.Count -gt 0 -and -not $Force) {
        throw "Refusing to overwrite existing user env values without -Force: $($conflicts -join '; ')"
    }
}

function Show-Status {
    Write-Host 'User-level proxy environment values:'
    foreach ($name in $ManagedNames) {
        $value = Get-UserEnv -Name $name
        if ([string]::IsNullOrEmpty($value)) {
            $value = '<unset>'
        }
        Write-Host ("  {0}={1}" -f $name, $value)
    }

    $backupPath = Get-BackupPath
    if (Test-Path -LiteralPath $backupPath) {
        Write-Host "Backup: $backupPath"
    } else {
        Write-Host 'Backup: <none>'
    }
}

function Invoke-CodexDoctor {
    Sync-ProcessEnvFromUser
    $codex = Get-Command codex.exe -ErrorAction SilentlyContinue
    if (-not $codex) {
        Write-Warning 'codex.exe was not found on PATH; skipping codex doctor.'
        return
    }

    & $codex.Source doctor --ascii --no-color --all
}

switch ($Action) {
    'status' {
        Show-Status
    }

    'enable' {
        $resolvedProxy = Resolve-Proxy -RequestedProxy $Proxy
        Assert-NoUnexpectedOverwrite -TargetProxy $resolvedProxy -TargetNoProxy $NoProxy
        Backup-CurrentEnv

        foreach ($name in $ProxyNames) {
            Set-ManagedEnv -Name $name -Value $resolvedProxy
        }
        Set-ManagedEnv -Name 'NO_PROXY' -Value $NoProxy
        Send-EnvironmentChanged

        Write-Host "Enabled Codex proxy env vars with proxy: $resolvedProxy"
        if (-not $NoDoctor) {
            Invoke-CodexDoctor
        }
    }

    'disable' {
        foreach ($name in $CleanupNames) {
            Set-ManagedEnv -Name $name -Value $null
        }
        Send-EnvironmentChanged

        Write-Host 'Removed managed proxy env vars.'
        if (-not $NoDoctor) {
            Invoke-CodexDoctor
        }
    }

    'restore' {
        $backupPath = Get-BackupPath
        if (-not (Test-Path -LiteralPath $backupPath)) {
            throw "No backup exists at: $backupPath"
        }

        $backup = Get-Content -Raw -LiteralPath $backupPath | ConvertFrom-Json
        foreach ($name in $CleanupNames) {
            $property = $backup.values.PSObject.Properties[$name]
            if ($property) {
                Set-ManagedEnv -Name $name -Value $property.Value
            } else {
                Set-ManagedEnv -Name $name -Value $null
            }
        }
        Send-EnvironmentChanged

        Write-Host "Restored proxy env vars from backup: $backupPath"
        if (-not $NoDoctor) {
            Invoke-CodexDoctor
        }
    }

    'verify' {
        Invoke-CodexDoctor
    }
}
