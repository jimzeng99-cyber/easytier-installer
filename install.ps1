# ==============================================================================
# EasyTier Windows One-Click Bootstrap Installer (install.ps1) v2.0.1
# Usage (Run in elevated Administrator PowerShell):
#   irm https://raw.githubusercontent.com/jimzeng99-cyber/easytier-installer/main/install.ps1 | iex
# Optional one-line ET-Web enrollment:
#   $env:ET_SERVER="tcp://et4.example.com:22020/user"; irm .../install.ps1 | iex
# License: MIT
# ==============================================================================

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
} catch {
}

$RepoOwner   = 'jimzeng99-cyber'
$RepoName    = 'easytier-installer'
$RepoBranch  = if ($env:REPO_BRANCH) { $env:REPO_BRANCH } else { 'main' }
$DefaultUrl  = "https://raw.githubusercontent.com/$RepoOwner/$RepoName/$RepoBranch/easytier-manager.ps1"
$ApiFallback = "https://api.github.com/repos/$RepoOwner/$RepoName/contents/easytier-manager.ps1?ref=$RepoBranch"

$RootPrefix = if ($env:ET_ROOT_PREFIX) { $env:ET_ROOT_PREFIX } else { '' }
$InstallDir = if ($RootPrefix) {
    Join-Path $RootPrefix 'ProgramFiles\EasyTier'
} elseif ($env:ET_INSTALL_DIR) {
    $env:ET_INSTALL_DIR
} else {
    Join-Path $env:ProgramFiles 'EasyTier'
}

$BinDir      = Join-Path $InstallDir 'bin'
$ManagerDest = Join-Path $BinDir 'easytier-manager.ps1'
$CmdWrapper  = Join-Path $BinDir 'et.cmd'

if ($env:ET_SKIP_ROOT_CHECK -ne '1') {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $pr = New-Object Security.Principal.WindowsPrincipal($id)
    if (-not $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Write-Host '[easytier-installer] ERROR: Please run PowerShell as Administrator!' -ForegroundColor Red
        exit 1
    }
}

New-Item -ItemType Directory -Path $BinDir -Force | Out-Null

$localManager = $null
if ($PSScriptRoot) {
    $candidate = Join-Path $PSScriptRoot 'easytier-manager.ps1'
    if (Test-Path -LiteralPath $candidate) { $localManager = $candidate }
}

if ($localManager) {
    Write-Host "[easytier-installer] Installing easytier-manager.ps1 from local path: $localManager" -ForegroundColor Cyan
    Copy-Item -LiteralPath $localManager -Destination $ManagerDest -Force
} else {
    $dlUrl = if ($env:GH_PROXY) { "$($env:GH_PROXY.TrimEnd('/'))/$DefaultUrl" } else { $DefaultUrl }
    Write-Host "[easytier-installer] Downloading $dlUrl ..." -ForegroundColor Cyan
    try {
        Invoke-WebRequest -Uri $dlUrl -OutFile $ManagerDest -UseBasicParsing
    } catch {
        Write-Host '[easytier-installer] Primary raw CDN failed; trying GitHub API fallback...' -ForegroundColor Yellow
        Invoke-WebRequest -Uri $ApiFallback -Headers @{ 'Accept' = 'application/vnd.github.raw'; 'User-Agent' = 'easytier-installer' } -OutFile $ManagerDest -UseBasicParsing
    }
}

$enc = New-Object System.Text.UTF8Encoding($false)
$cmdContent = "@echo off`r`npowershell.exe -NoProfile -ExecutionPolicy Bypass -File `"%~dp0easytier-manager.ps1`" %*`r`n"
[System.IO.File]::WriteAllText($CmdWrapper, $cmdContent, $enc)

if (-not $RootPrefix) {
    $machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    if (-not $machinePath) { $machinePath = '' }
    $entries = @($machinePath -split ';' | Where-Object { $_ -ne '' })
    $exists = $false
    foreach ($e in $entries) {
        if ($e.TrimEnd('\').ToLowerInvariant() -eq $BinDir.TrimEnd('\').ToLowerInvariant()) {
            $exists = $true
            break
        }
    }
    if (-not $exists) {
        [Environment]::SetEnvironmentVariable('Path', (($entries + $BinDir) -join ';'), 'Machine')
    }
    if (($env:Path -split ';') -notcontains $BinDir) {
        $env:Path = "$BinDir;$($env:Path)"
    }
}

Write-Host "[easytier-installer] Installed manager : $ManagerDest" -ForegroundColor Green
Write-Host "[easytier-installer] Global command    : et (added to PATH)" -ForegroundColor Green

if ($env:ET_SKIP_BINARY_INSTALL -ne '1' -and -not $RootPrefix) {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ManagerDest install
}

$serverTarget = if ($env:ET_SERVER) { $env:ET_SERVER.Trim() } else { '' }
if ($serverTarget -and ($serverTarget -match 'your-et-web\.example\.com' -or $serverTarget -match 'your_username')) {
    Write-Host '[easytier-installer] WARN: Ignoring placeholder ET_SERVER value; launching interactive menu instead.' -ForegroundColor Yellow
    $serverTarget = ''
    $env:ET_SERVER = ''
}

if ($serverTarget) {
    $joinArgs = @('join-web', '--server', $serverTarget)
    if ($env:ET_HOSTNAME) { $joinArgs += @('--hostname', $env:ET_HOSTNAME) }
    if ($RootPrefix) { $joinArgs += '--no-start' }
    $env:ET_SERVER = ''
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ManagerDest @joinArgs
} elseif ($env:ET_NO_MENU -ne '1' -and -not $RootPrefix -and [Environment]::UserInteractive) {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ManagerDest menu
}
