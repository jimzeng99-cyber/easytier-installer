# ==============================================================================
# EasyTier Manager for Windows (et) v2.0.0
# Clean-room Windows installer, multi-tunnel configurator, and ET-Web client/hub
# Compatible with Windows PowerShell 5.1+ and PowerShell 7+
# Repository: https://github.com/jimzeng99-cyber/easytier-installer
# License: MIT
# ==============================================================================

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
} catch {
}

$Script:ManagerVersion = '2.0.0'
$Script:RepoOwner      = 'jimzeng99-cyber'
$Script:RepoName       = 'easytier-installer'
$Script:RepoBranch     = 'main'
$Script:ManagerRawUrl  = "https://raw.githubusercontent.com/$($Script:RepoOwner)/$($Script:RepoName)/$($Script:RepoBranch)/easytier-manager.ps1"
$Script:UpstreamRepo   = 'EasyTier/EasyTier'
$Script:DefaultPeer    = 'tcp://public.easytier.top:11010'

$Script:RootPrefix = if ($env:ET_ROOT_PREFIX) { $env:ET_ROOT_PREFIX } else { '' }
if ($Script:RootPrefix) {
    $Script:InstallDir = Join-Path $Script:RootPrefix 'ProgramFiles\EasyTier'
    $Script:ConfDir    = Join-Path $Script:RootPrefix 'ProgramData\EasyTier'
} else {
    $Script:InstallDir = if ($env:ET_INSTALL_DIR) { $env:ET_INSTALL_DIR } else { Join-Path $env:ProgramFiles 'EasyTier' }
    $Script:ConfDir    = if ($env:ET_CONF_DIR) { $env:ET_CONF_DIR } else { Join-Path $env:ProgramData 'EasyTier' }
}

$Script:BinDir       = Join-Path $Script:InstallDir 'bin'
$Script:NodeStateDir = Join-Path $Script:ConfDir 'state'
$Script:ConfigFile   = Join-Path $Script:ConfDir 'config.toml'
$Script:StateFile    = Join-Path $Script:ConfDir 'manager.env'
$Script:WebEnvFile   = Join-Path $Script:ConfDir 'web.env'
$Script:WebDbFile    = Join-Path $Script:ConfDir 'et-web.db'

$Script:CoreExe      = Join-Path $Script:BinDir 'easytier-core.exe'
$Script:CliExe       = Join-Path $Script:BinDir 'easytier-cli.exe'
$Script:WebEmbedExe  = Join-Path $Script:BinDir 'easytier-web-embed.exe'
$Script:ManagerDest  = Join-Path $Script:BinDir 'easytier-manager.ps1'
$Script:CmdWrapper   = Join-Path $Script:BinDir 'et.cmd'

$Script:GhProxy         = if ($env:GH_PROXY) { $env:GH_PROXY } else { '' }
$Script:NodeMode        = 'toml'
$Script:WebConfigServer = ''
$Script:WebNodeHostname = ''
$Script:SavedUiLang     = ''
$Script:UiLang          = 'en'

$Script:WebApiPort    = '11211'
$Script:WebCfgPort    = '22020'
$Script:WebCfgProto   = 'tcp'
$Script:WebPublicHost = ''
$Script:WebDisableReg = 'false'

# ------------------------------------------------------------------------------
# UTF-8 (BOM-Free) File Helpers & Localization (zh / en)
# ------------------------------------------------------------------------------

function Write-Utf8NoBom {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Content
    )
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $enc = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Content, $enc)
}

function Get-SystemLang {
    if ($env:ET_LANG) {
        $el = $env:ET_LANG.ToLowerInvariant()
        if ($el.StartsWith('zh')) { return 'zh' }
        if ($el.StartsWith('en')) { return 'en' }
    }
    try {
        $culture = [System.Globalization.CultureInfo]::CurrentUICulture.Name.ToLowerInvariant()
        if ($culture.StartsWith('zh')) { return 'zh' }
    } catch {
    }
    return 'en'
}

function Update-UiLang {
    if ($env:ET_LANG) {
        $Script:UiLang = Get-SystemLang
    } elseif ($Script:SavedUiLang -eq 'zh' -or $Script:SavedUiLang -eq 'en') {
        $Script:UiLang = $Script:SavedUiLang
    } else {
        $Script:UiLang = Get-SystemLang
    }
}

function Select-Text {
    param([string]$Zh, [string]$En)
    if ($Script:UiLang -eq 'zh') { return $Zh }
    return $En
}

function Read-ManagerState {
    if (Test-Path -LiteralPath $Script:StateFile) {
        $lines = Get-Content -LiteralPath $Script:StateFile -Encoding UTF8 -ErrorAction SilentlyContinue
        foreach ($line in $lines) {
            if ([string]::IsNullOrWhiteSpace($line) -or $line.TrimStart().StartsWith('#')) { continue }
            $idx = $line.IndexOf('=')
            if ($idx -lt 1) { continue }
            $k = $line.Substring(0, $idx).Trim()
            $v = $line.Substring($idx + 1).Trim().Trim('"')
            switch ($k) {
                'GH_PROXY'          { if (-not $env:GH_PROXY) { $Script:GhProxy = $v } }
                'NODE_MODE'         { $Script:NodeMode = $v }
                'WEB_CONFIG_SERVER' { $Script:WebConfigServer = $v }
                'WEB_NODE_HOSTNAME' { $Script:WebNodeHostname = $v }
                'UI_LANG'           { $Script:SavedUiLang = $v }
            }
        }
    }
    Update-UiLang
}

function Save-ManagerState {
    $cleanProxy = $Script:GhProxy.TrimEnd('/')
    $body = @(
        '# EasyTier Manager settings'
        "GH_PROXY=`"$cleanProxy`""
        "NODE_MODE=`"$($Script:NodeMode)`""
        "WEB_CONFIG_SERVER=`"$($Script:WebConfigServer)`""
        "WEB_NODE_HOSTNAME=`"$($Script:WebNodeHostname)`""
        "UI_LANG=`"$($Script:SavedUiLang)`""
    ) -join "`r`n"
    Write-Utf8NoBom -Path $Script:StateFile -Content ($body + "`r`n")
}

function Read-WebState {
    if (Test-Path -LiteralPath $Script:WebEnvFile) {
        $lines = Get-Content -LiteralPath $Script:WebEnvFile -Encoding UTF8 -ErrorAction SilentlyContinue
        foreach ($line in $lines) {
            if ([string]::IsNullOrWhiteSpace($line) -or $line.TrimStart().StartsWith('#')) { continue }
            $idx = $line.IndexOf('=')
            if ($idx -lt 1) { continue }
            $k = $line.Substring(0, $idx).Trim()
            $v = $line.Substring($idx + 1).Trim().Trim('"')
            switch ($k) {
                'WEB_API_PORT'    { $Script:WebApiPort = $v }
                'WEB_CFG_PORT'    { $Script:WebCfgPort = $v }
                'WEB_CFG_PROTO'   { $Script:WebCfgProto = $v }
                'WEB_PUBLIC_HOST' { $Script:WebPublicHost = $v }
                'WEB_DISABLE_REG' { $Script:WebDisableReg = $v }
            }
        }
    }
}

function Save-WebState {
    $body = @(
        '# EasyTier Self-Hosted Web Console settings'
        "WEB_API_PORT=`"$($Script:WebApiPort)`""
        "WEB_CFG_PORT=`"$($Script:WebCfgPort)`""
        "WEB_CFG_PROTO=`"$($Script:WebCfgProto)`""
        "WEB_PUBLIC_HOST=`"$($Script:WebPublicHost)`""
        "WEB_DISABLE_REG=`"$($Script:WebDisableReg)`""
    ) -join "`r`n"
    Write-Utf8NoBom -Path $Script:WebEnvFile -Content ($body + "`r`n")
}

Read-ManagerState

# ------------------------------------------------------------------------------
# Logging, Prompts & Privilege Check
# ------------------------------------------------------------------------------

function Write-Info { param([string]$Message) Write-Host "[INFO] $Message" -ForegroundColor Cyan }
function Write-Ok   { param([string]$Message) Write-Host "[ OK ] $Message" -ForegroundColor Green }
function Write-Warn { param([string]$Message) Write-Host "[WARN] $Message" -ForegroundColor Yellow }
function Stop-WithError {
    param([string]$Message)
    Write-Host "[ERR ] $Message" -ForegroundColor Red
    exit 1
}

function Test-IsAdmin {
    if ($env:ET_SKIP_ROOT_CHECK -eq '1') { return $true }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Assert-Admin {
    param([string[]]$ForwardArgs)
    if (Test-IsAdmin) { return }
    if ([Environment]::UserInteractive -and $PSCommandPath) {
        Write-Info (Select-Text '需要管理员权限，正在请求 UAC 提权...' 'Administrator privileges required; requesting UAC elevation...')
        $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
        if ($ForwardArgs -and $ForwardArgs.Count -gt 0) {
            foreach ($a in $ForwardArgs) {
                $argList += "`"$a`""
            }
        }
        Start-Process -FilePath 'powershell.exe' -ArgumentList $argList -Verb RunAs
        exit 0
    }
    Stop-WithError (Select-Text '请以管理员身份运行 PowerShell 后再执行此命令' 'Please run this command from an elevated Administrator PowerShell')
}

function Read-DefaultLine {
    param([string]$Prompt, [string]$DefaultValue = '')
    if ($DefaultValue) {
        $ans = Read-Host "$Prompt [$DefaultValue]"
    } else {
        $ans = Read-Host "$Prompt"
    }
    if ([string]::IsNullOrWhiteSpace($ans)) { return $DefaultValue }
    return $ans.Trim()
}

function Read-YesNo {
    param([string]$Prompt, [bool]$DefaultYes = $true)
    $hint = if ($DefaultYes) { 'Y/n' } else { 'y/N' }
    $ans = Read-Host "$Prompt ($hint)"
    if ([string]::IsNullOrWhiteSpace($ans)) { return $DefaultYes }
    return $ans.Trim().ToLowerInvariant().StartsWith('y')
}

# ------------------------------------------------------------------------------
# Architecture, Checksum & Download Helpers
# ------------------------------------------------------------------------------

function Get-WindowsArch {
    $raw = if ($env:ET_ARCH_OVERRIDE) {
        $env:ET_ARCH_OVERRIDE
    } elseif ($env:PROCESSOR_ARCHITEW6432) {
        $env:PROCESSOR_ARCHITEW6432
    } else {
        $env:PROCESSOR_ARCHITECTURE
    }
    switch ($raw.ToUpperInvariant()) {
        'AMD64'   { return 'x86_64' }
        'X86_64'  { return 'x86_64' }
        'ARM64'   { return 'arm64' }
        'AARCH64' { return 'arm64' }
        'X86'     { return 'i686' }
        'I686'    { return 'i686' }
        default   { Stop-WithError "Unsupported Windows CPU architecture: $raw" }
    }
}

function Resolve-WindowsAssetName {
    param([string]$Version)
    $arch = Get-WindowsArch
    return "easytier-windows-$arch-$Version.zip"
}

function Format-DownloadUrl {
    param([string]$RawUrl)
    $proxy = $Script:GhProxy.TrimEnd('/')
    if ($proxy) { return "$proxy/$RawUrl" }
    return $RawUrl
}

function Get-LatestVersionTag {
    $apiUrl = "https://api.github.com/repos/$($Script:UpstreamRepo)/releases/latest"
    try {
        $resp = Invoke-RestMethod -Uri $apiUrl -Headers @{ 'User-Agent' = 'easytier-installer' } -TimeoutSec 15
        if ($resp -and $resp.tag_name) { return [string]$resp.tag_name }
    } catch {
    }
    Stop-WithError (Select-Text '无法获取 EasyTier 最新版本号，请检查网络或设置代理 (et proxy)' 'Failed to query latest EasyTier version; check network or configure mirror via et proxy')
}

function Test-AssetChecksum {
    param(
        [Parameter(Mandatory = $true)][string]$ArchivePath,
        [Parameter(Mandatory = $true)][string]$AssetName,
        [Parameter(Mandatory = $true)][string]$SumsPath
    )
    $expected = ''
    foreach ($line in (Get-Content -LiteralPath $SumsPath -ErrorAction SilentlyContinue)) {
        $parts = $line.Trim() -split '\s+'
        if ($parts.Count -ge 2) {
            $fname = $parts[1].TrimStart('*')
            if ($fname -eq $AssetName) {
                $expected = $parts[0].ToLowerInvariant()
                break
            }
        }
    }
    if (-not $expected) {
        Write-Warn "Entry for $AssetName not found in SHA256SUMS; skipping check"
        return $true
    }
    $actual = (Get-FileHash -LiteralPath $ArchivePath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -ne $expected) {
        Write-Warn "Expected SHA-256: $expected"
        Write-Warn "Actual   SHA-256: $actual"
        return $false
    }
    Write-Ok ((Select-Text 'SHA-256 完整性校验通过' 'SHA-256 checksum verified') + " ($($actual.Substring(0, 16))...)")
    return $true
}

# ------------------------------------------------------------------------------
# Install Binaries, Shortcuts, PATH & Windows Firewall
# ------------------------------------------------------------------------------

function Register-ShortcutAndPath {
    if (-not (Test-Path -LiteralPath $Script:BinDir)) {
        New-Item -ItemType Directory -Path $Script:BinDir -Force | Out-Null
    }
    $cmdBody = "@echo off`r`npowershell.exe -NoProfile -ExecutionPolicy Bypass -File `"%~dp0easytier-manager.ps1`" %*`r`n"
    Write-Utf8NoBom -Path $Script:CmdWrapper -Content $cmdBody

    if (-not $Script:RootPrefix) {
        $machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
        if (-not $machinePath) { $machinePath = '' }
        $entries = @($machinePath -split ';' | Where-Object { $_ -ne '' })
        $already = $false
        foreach ($e in $entries) {
            if ($e.TrimEnd('\').ToLowerInvariant() -eq $Script:BinDir.TrimEnd('\').ToLowerInvariant()) {
                $already = $true
                break
            }
        }
        if (-not $already) {
            $newPath = ($entries + $Script:BinDir) -join ';'
            [Environment]::SetEnvironmentVariable('Path', $newPath, 'Machine')
        }
        if (($env:Path -split ';') -notcontains $Script:BinDir) {
            $env:Path = "$($Script:BinDir);$($env:Path)"
        }
    }
}

function Ensure-FirewallRule {
    if ($Script:RootPrefix) { return }
    if (-not (Test-Path -LiteralPath $Script:CoreExe)) { return }
    try {
        $ruleName = 'EasyTier Core Inbound'
        $existing = Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue
        if (-not $existing) {
            New-NetFirewallRule -DisplayName $ruleName -Direction Inbound -Program $Script:CoreExe -Action Allow -Profile Any | Out-Null
            Write-Ok (Select-Text '已自动添加 Windows 防火墙放行规则' 'Added Windows Defender Firewall allow rule for EasyTier')
        }
    } catch {
    }
}

function Install-EasyTierCore {
    param([string]$TargetVersion = '')
    Read-ManagerState
    if (-not $TargetVersion) {
        Write-Info (Select-Text '正在查询 EasyTier 官方最新版本...' 'Querying latest official EasyTier release...')
        $TargetVersion = Get-LatestVersionTag
    }
    if (-not $TargetVersion.StartsWith('v')) {
        $TargetVersion = "v$TargetVersion"
    }

    $assetName = Resolve-WindowsAssetName -Version $TargetVersion
    $baseRelease = "https://github.com/$($Script:UpstreamRepo)/releases/download/$TargetVersion"
    $zipUrl  = Format-DownloadUrl "$baseRelease/$assetName"
    $sumsUrl = Format-DownloadUrl "$baseRelease/SHA256SUMS"

    $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("easytier-win-" + [System.Guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $tempDir -Force | Out-Null

    try {
        $zipPath  = Join-Path $tempDir $assetName
        $sumsPath = Join-Path $tempDir 'SHA256SUMS'

        Write-Info ((Select-Text '目标版本' 'Target release') + ": $TargetVersion (windows/$(Get-WindowsArch))")
        Write-Info ((Select-Text '下载地址' 'Download URL') + ": $zipUrl")

        Invoke-WebRequest -Uri $zipUrl -OutFile $zipPath -UseBasicParsing
        try {
            Invoke-WebRequest -Uri $sumsUrl -OutFile $sumsPath -UseBasicParsing
            if (-not (Test-AssetChecksum -ArchivePath $zipPath -AssetName $assetName -SumsPath $sumsPath)) {
                Stop-WithError (Select-Text 'SHA-256 校验未通过，已中止安装' 'SHA-256 verification failed; aborting installation')
            }
        } catch {
            Write-Warn (Select-Text '未能下载 SHA256SUMS，跳过远程校验' 'Could not download SHA256SUMS; skipping checksum')
        }

        $extractDir = Join-Path $tempDir 'extracted'
        Expand-Archive -LiteralPath $zipPath -DestinationPath $extractDir -Force

        $foundCore = Get-ChildItem -Path $extractDir -Filter 'easytier-core.exe' -Recurse | Select-Object -First 1
        if (-not $foundCore) {
            Stop-WithError 'Archive missing easytier-core.exe'
        }
        $payloadDir = $foundCore.Directory.FullName

        $wasRunning = Test-NodeServiceRunning
        if ($wasRunning) {
            Write-Info (Select-Text '升级前暂停正在运行的节点服务...' 'Stopping running EasyTier service before upgrade...')
            Stop-NodeService
            Start-Sleep -Seconds 2
        }

        New-Item -ItemType Directory -Path $Script:BinDir -Force | Out-Null
        Get-ChildItem -Path $payloadDir -File | Where-Object {
            $_.Extension -in @('.exe', '.dll', '.sys')
        } | ForEach-Object {
            Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $Script:BinDir $_.Name) -Force
        }

        Get-ChildItem -Path $Script:BinDir -File | Unblock-File -ErrorAction SilentlyContinue
        Register-ShortcutAndPath
        Ensure-FirewallRule

        Write-Ok "EasyTier $TargetVersion -> $($Script:BinDir)"

        if ($wasRunning) {
            Start-NodeService
        }
    } finally {
        Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ------------------------------------------------------------------------------
# Validation & Multi-Tunnel TOML Config Generation
# ------------------------------------------------------------------------------

function ConvertTo-TomlEscaped {
    param([string]$Value)
    if (-not $Value) { return '' }
    return $Value.Replace('\', '\\').Replace('"', '\"')
}

function ConvertTo-NormalizedIpv4Cidr {
    param([string]$InputValue)
    if ([string]::IsNullOrWhiteSpace($InputValue)) { return $null }
    $parts = $InputValue.Trim() -split '/'
    if ($parts.Count -gt 2) { return $null }
    $ipPart = $parts[0]
    $prefix = if ($parts.Count -eq 2) { $parts[1] } else { '24' }

    $prefixNum = 0
    if (-not [int]::TryParse($prefix, [ref]$prefixNum)) { return $null }
    if ($prefixNum -lt 1 -or $prefixNum -gt 32) { return $null }

    $octets = $ipPart -split '\.'
    if ($octets.Count -ne 4) { return $null }
    foreach ($o in $octets) {
        $n = 0
        if (-not [int]::TryParse($o, [ref]$n)) { return $null }
        if ($n -lt 0 -or $n -gt 255) { return $null }
    }
    return "$ipPart/$prefixNum"
}

function Test-PeerUri {
    param([string]$Uri)
    return ($Uri -match '^(tcp|udp|ws|wss|wg|quic|faketcp)://.+')
}

function ConvertTo-NormalizedSocks5 {
    param([string]$Raw)
    if ($Raw -match '^socks5://.+') { return $Raw }
    $p = 0
    if ([int]::TryParse($Raw, [ref]$p) -and $p -ge 1 -and $p -le 65535) {
        return "socks5://0.0.0.0:$p"
    }
    return $null
}

function Write-TomlConfig {
    param(
        [string]$NetName,
        [string]$NetSecret,
        [bool]$DhcpMode,
        [string]$Ipv4Cidr,
        [string]$NodeHostname,
        [bool]$PrivateMode,
        [bool]$LatencyFirst,
        [bool]$AcceptDns,
        [string[]]$Peers,
        [string[]]$Subnets,
        [bool]$EnableIpv6 = $true,
        [string]$DefaultProto = 'udp',
        [string]$Socks5Uri = '',
        [int]$MainPort = 11010,
        [int]$WgPort = 0
    )
    $wsPort  = $MainPort + 1
    $wssPort = $MainPort + 2
    if ($WgPort -le 0) { $WgPort = $MainPort + 3 }

    if (Test-Path -LiteralPath $Script:ConfigFile) {
        Copy-Item -LiteralPath $Script:ConfigFile -Destination "$($Script:ConfigFile).bak" -Force
    }

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("# Generated by easytier-manager.ps1 (et v$($Script:ManagerVersion))")
    if ($NodeHostname) {
        $lines.Add("hostname = `"$(ConvertTo-TomlEscaped $NodeHostname)`"")
    }
    if ($DhcpMode) {
        $lines.Add('dhcp = true')
    } else {
        $lines.Add('dhcp = false')
        if ($Ipv4Cidr) {
            $lines.Add("ipv4 = `"$(ConvertTo-TomlEscaped $Ipv4Cidr)`"")
        }
    }

    $lines.Add('listeners = [')
    $lines.Add("  `"tcp://0.0.0.0:$MainPort`",")
    $lines.Add("  `"udp://0.0.0.0:$MainPort`",")
    $lines.Add("  `"ws://0.0.0.0:$wsPort/`",")
    $lines.Add("  `"wss://0.0.0.0:$wssPort/`",")
    $lines.Add("  `"wg://0.0.0.0:$WgPort`",")
    if ($EnableIpv6) {
        $lines.Add("  `"tcp://[::]:$MainPort`",")
        $lines.Add("  `"udp://[::]:$MainPort`",")
        $lines.Add("  `"ws://[::]:$wsPort/`",")
        $lines.Add("  `"wss://[::]:$wssPort/`",")
        $lines.Add("  `"wg://[::]:$WgPort`",")
    }
    $lines.Add(']')

    if ($Socks5Uri) {
        $lines.Add("socks5_proxy = `"$(ConvertTo-TomlEscaped $Socks5Uri)`"")
    }

    $lines.Add('')
    $lines.Add('[network_identity]')
    $lines.Add("network_name = `"$(ConvertTo-TomlEscaped $NetName)`"")
    $lines.Add("network_secret = `"$(ConvertTo-TomlEscaped $NetSecret)`"")

    if ($Peers) {
        foreach ($p in $Peers) {
            $pt = $p.Trim()
            if (-not $pt) { continue }
            $lines.Add('')
            $lines.Add('[[peer]]')
            $lines.Add("uri = `"$(ConvertTo-TomlEscaped $pt)`"")
        }
    }

    if ($Subnets) {
        foreach ($s in $Subnets) {
            $st = $s.Trim()
            if (-not $st) { continue }
            $lines.Add('')
            $lines.Add('[[proxy_network]]')
            $lines.Add("cidr = `"$(ConvertTo-TomlEscaped $st)`"")
        }
    }

    $privStr = if ($PrivateMode) { 'true' } else { 'false' }
    $latStr  = if ($LatencyFirst) { 'true' } else { 'false' }
    $v6Str   = if ($EnableIpv6) { 'true' } else { 'false' }

    $lines.Add('')
    $lines.Add('[flags]')
    $lines.Add("default_protocol = `"$(ConvertTo-TomlEscaped $DefaultProto)`"")
    $lines.Add('dev_name = ""')
    $lines.Add('enable_encryption = true')
    $lines.Add("enable_ipv6 = $v6Str")
    $lines.Add('mtu = 1380')
    $lines.Add("private_mode = $privStr")
    $lines.Add("latency_first = $latStr")
    $lines.Add('enable_kcp_proxy = true')
    $lines.Add('enable_quic_proxy = true')
    if ($AcceptDns) {
        $lines.Add('accept_dns = true')
    }

    Write-Utf8NoBom -Path $Script:ConfigFile -Content (($lines -join "`r`n") + "`r`n")
}

# ------------------------------------------------------------------------------
# Native Windows Service Management (via easytier-cli.exe service)
# ------------------------------------------------------------------------------

function Get-NodeCoreArgs {
    Read-ManagerState
    if ($Script:NodeMode -eq 'web') {
        $res = @('-w', $Script:WebConfigServer, '--state-dir', $Script:NodeStateDir)
        if ($Script:WebNodeHostname) {
            $res += @('--hostname', $Script:WebNodeHostname)
        }
        return $res
    }
    return @('-c', $Script:ConfigFile)
}

function Test-NodeServiceRunning {
    if ($Script:RootPrefix) { return $false }
    $svc = Get-Service -Name 'easytier' -ErrorAction SilentlyContinue
    return ($null -ne $svc -and $svc.Status -eq 'Running')
}

function Register-NodeWindowsService {
    if (-not (Test-Path -LiteralPath $Script:CoreExe) -or -not (Test-Path -LiteralPath $Script:CliExe)) {
        Stop-WithError (Select-Text '尚未安装 EasyTier 核心组件，请先运行 et install' 'EasyTier binaries not found; run "et install" first')
    }
    New-Item -ItemType Directory -Path $Script:ConfDir -Force | Out-Null
    New-Item -ItemType Directory -Path $Script:NodeStateDir -Force | Out-Null

    $existing = Get-Service -Name 'easytier' -ErrorAction SilentlyContinue
    if ($existing) {
        if ($existing.Status -eq 'Running') {
            Stop-Service -Name 'easytier' -Force -ErrorAction SilentlyContinue
            Start-Sleep -Seconds 1
        }
        & $Script:CliExe -n easytier service uninstall *> $null
        Start-Sleep -Seconds 1
    }

    $coreArgs = Get-NodeCoreArgs
    $cliArgs = @(
        '-n', 'easytier', 'service', 'install',
        '--display-name', 'EasyTier Mesh VPN Node',
        '--disable-autostart', 'false',
        '--disable-restart-on-failure', 'false',
        '--core-path', $Script:CoreExe,
        '--service-work-dir', $Script:ConfDir,
        '--core-args'
    ) + $coreArgs

    & $Script:CliExe @cliArgs
    Ensure-FirewallRule
}

function Start-NodeService {
    Read-ManagerState
    if ($Script:NodeMode -eq 'web') {
        if (-not $Script:WebConfigServer) {
            Stop-WithError (Select-Text '尚未配置 ET-Web 服务器地址，请先运行 et join-web' 'ET-Web server URI not set; run "et join-web" first')
        }
    } elseif (-not (Test-Path -LiteralPath $Script:ConfigFile)) {
        Stop-WithError (Select-Text '尚未生成 config.toml，请先运行 et setup 或 et join-web' 'config.toml not found; run "et setup" or "et join-web" first')
    }

    Register-NodeWindowsService
    Start-Service -Name 'easytier'
    Write-Ok ((Select-Text 'EasyTier 系统服务已启动并设为开机自启' 'EasyTier Windows service started and set to Automatic') + " (mode: $($Script:NodeMode))")
}

function Stop-NodeService {
    $svc = Get-Service -Name 'easytier' -ErrorAction SilentlyContinue
    if ($svc -and $svc.Status -ne 'Stopped') {
        Stop-Service -Name 'easytier' -Force -ErrorAction SilentlyContinue
    }
    Write-Ok (Select-Text 'EasyTier 系统服务已停止' 'EasyTier Windows service stopped')
}

function Show-NodeStatus {
    $svc = Get-Service -Name 'easytier' -ErrorAction SilentlyContinue
    if (-not $svc) {
        Write-Warn (Select-Text '系统服务 easytier 尚未注册' 'Windows service "easytier" is not registered yet')
        return
    }
    $svc | Format-List Name, DisplayName, Status, StartType
}

# ------------------------------------------------------------------------------
# CLI Setup, Join-Web, Language, Uninstall
# ------------------------------------------------------------------------------

function Invoke-JoinWebCli {
    param([string[]]$CliArgs)
    Read-ManagerState
    $srv = ''
    $hostName = ''
    $noStart = $false
    $i = 0
    while ($i -lt $CliArgs.Count) {
        switch ($CliArgs[$i]) {
            { $_ -in @('--server', '-w') } {
                if ($i + 1 -ge $CliArgs.Count) { Stop-WithError '--server requires a URI' }
                $srv = $CliArgs[$i + 1]
                $i += 2
            }
            '--hostname' {
                if ($i + 1 -ge $CliArgs.Count) { Stop-WithError '--hostname requires a value' }
                $hostName = $CliArgs[$i + 1]
                $i += 2
            }
            '--no-start' {
                $noStart = $true
                $i += 1
            }
            default {
                Stop-WithError "Unknown join-web argument: $($CliArgs[$i])"
            }
        }
    }

    if ([string]::IsNullOrWhiteSpace($srv) -or $srv -match '\s') {
        Stop-WithError (Select-Text '必须指定有效的 --server <URI>' 'Valid --server <URI> is required')
    }

    $Script:NodeMode = 'web'
    $Script:WebConfigServer = $srv
    $Script:WebNodeHostname = $hostName
    Save-ManagerState
    New-Item -ItemType Directory -Path $Script:NodeStateDir -Force | Out-Null

    Write-Ok ((Select-Text '已配置 ET-Web 受管客户端' 'Configured ET-Web managed client') + ": $srv")
    if (-not $noStart -and $env:ET_NO_SERVICE_START -ne '1') {
        if (-not (Test-Path -LiteralPath $Script:CoreExe)) {
            Install-EasyTierCore
        }
        Start-NodeService
    }
}

function Invoke-SetupCli {
    param([string[]]$CliArgs)
    Read-ManagerState
    $netName = ''
    $netSecret = ''
    $dhcp = $true
    $ipv4 = ''
    $hostName = ''
    $priv = $false
    $latFirst = $false
    $acceptDns = $false
    $enableV6 = $true
    $proto = 'udp'
    $socks5 = ''
    $mainPort = 11010
    $wgPort = 0
    $peers = @()
    $subnets = @()
    $noStart = $false

    $i = 0
    while ($i -lt $CliArgs.Count) {
        switch ($CliArgs[$i]) {
            '--name'          { $netName = $CliArgs[$i + 1]; $i += 2 }
            '--secret'        { $netSecret = $CliArgs[$i + 1]; $i += 2 }
            '--dhcp'          { $dhcp = $true; $ipv4 = ''; $i += 1 }
            '--no-ipv4'       { $dhcp = $false; $ipv4 = ''; $i += 1 }
            '--relay-only'    { $dhcp = $false; $ipv4 = ''; $i += 1 }
            '--ipv4'          {
                $norm = ConvertTo-NormalizedIpv4Cidr $CliArgs[$i + 1]
                if (-not $norm) { Stop-WithError "Invalid IPv4/CIDR: $($CliArgs[$i + 1])" }
                $ipv4 = $norm; $dhcp = $false; $i += 2
            }
            '--ipv6'          { $enableV6 = $true; $i += 1 }
            '--no-ipv6'       { $enableV6 = $false; $i += 1 }
            '--protocol'      { $proto = $CliArgs[$i + 1].ToLowerInvariant(); $i += 2 }
            '--socks5'        {
                $s5 = ConvertTo-NormalizedSocks5 $CliArgs[$i + 1]
                if (-not $s5) { Stop-WithError "Invalid SOCKS5: $($CliArgs[$i + 1])" }
                $socks5 = $s5; $i += 2
            }
            '--port'          { $mainPort = [int]$CliArgs[$i + 1]; $i += 2 }
            '--wg-port'       { $wgPort = [int]$CliArgs[$i + 1]; $i += 2 }
            '--hostname'      { $hostName = $CliArgs[$i + 1]; $i += 2 }
            '--peer'          {
                if (-not (Test-PeerUri $CliArgs[$i + 1])) { Stop-WithError "Invalid peer URI: $($CliArgs[$i + 1])" }
                $peers += $CliArgs[$i + 1]; $i += 2
            }
            '--subnet'        {
                $ns = ConvertTo-NormalizedIpv4Cidr $CliArgs[$i + 1]
                if (-not $ns) { Stop-WithError "Invalid subnet: $($CliArgs[$i + 1])" }
                $subnets += $ns; $i += 2
            }
            '--private-mode'  { $priv = $true; $i += 1 }
            '--latency-first' { $latFirst = $true; $i += 1 }
            '--accept-dns'    { $acceptDns = $true; $i += 1 }
            '--no-start'      { $noStart = $true; $i += 1 }
            default           { Stop-WithError "Unknown setup argument: $($CliArgs[$i])" }
        }
    }

    if (-not $netName -or -not $netSecret) {
        Stop-WithError '--name and --secret are required'
    }

    Write-TomlConfig -NetName $netName -NetSecret $netSecret -DhcpMode $dhcp -Ipv4Cidr $ipv4 `
        -NodeHostname $hostName -PrivateMode $priv -LatencyFirst $latFirst -AcceptDns $acceptDns `
        -Peers $peers -Subnets $subnets -EnableIpv6 $enableV6 -DefaultProto $proto `
        -Socks5Uri $socks5 -MainPort $mainPort -WgPort $wgPort

    $Script:NodeMode = 'toml'
    Save-ManagerState
    Write-Ok "Generated: $($Script:ConfigFile)"

    if (-not $noStart -and $env:ET_NO_SERVICE_START -ne '1') {
        if (-not (Test-Path -LiteralPath $Script:CoreExe)) {
            Install-EasyTierCore
        }
        Start-NodeService
    }
}

function Set-ManagerLanguage {
    param([string]$LangArg = '')
    Read-ManagerState
    $l = $LangArg.ToLowerInvariant()
    switch ($l) {
        { $_ -in @('zh', 'cn') } {
            $Script:SavedUiLang = 'zh'; Update-UiLang; Save-ManagerState
            Write-Ok '界面语言已切换为: 简体中文 (zh)'
        }
        'en' {
            $Script:SavedUiLang = 'en'; Update-UiLang; Save-ManagerState
            Write-Ok 'Interface language set to: English (en)'
        }
        'auto' {
            $Script:SavedUiLang = ''; Update-UiLang; Save-ManagerState
            Write-Ok (Select-Text '已恢复自动识别系统语言' 'Restored automatic system language detection')
        }
        '' {
            $Script:SavedUiLang = if ($Script:UiLang -eq 'zh') { 'en' } else { 'zh' }
            Update-UiLang; Save-ManagerState
            Write-Ok (Select-Text '界面语言已切换为: 简体中文' 'Interface language switched to: English')
        }
        default {
            Stop-WithError 'Usage: et lang [zh|en|auto]'
        }
    }
}

function Uninstall-EasyTierAll {
    param([bool]$ForceYes = $false)
    if (-not $ForceYes) {
        if (-not (Read-YesNo (Select-Text '确认彻底卸载本机 EasyTier 服务与配置文件吗？' 'Completely uninstall EasyTier service, binaries, and configs?') $false)) {
            return
        }
    }
    if (-not $Script:RootPrefix) {
        Stop-NodeService
        if (Test-Path -LiteralPath $Script:CliExe) {
            & $Script:CliExe -n easytier service uninstall *> $null
        }
    }
    Remove-Item -LiteralPath $Script:ConfDir -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $Script:InstallDir -Recurse -Force -ErrorAction SilentlyContinue
    Write-Ok (Select-Text 'EasyTier 已彻底卸载干净' 'EasyTier completely uninstalled')
}

function Show-InteractiveMenu {
    Assert-Admin -ForwardArgs @('menu')
    while ($true) {
        Read-ManagerState
        $coreVer = if (Test-Path -LiteralPath $Script:CoreExe) {
            try { (& $Script:CoreExe --version | Select-Object -First 1) } catch { 'installed' }
        } else {
            Select-Text '未安装' 'not installed'
        }
        $runText = if (Test-NodeServiceRunning) { Select-Text '运行中' 'Running' } else { Select-Text '未运行' 'Stopped' }
        $modeDesc = if ($Script:NodeMode -eq 'web') { "ET-Web ($($Script:WebConfigServer))" } else { "TOML ($($Script:ConfigFile))" }

        Write-Host ''
        Write-Host '============================================================' -ForegroundColor Cyan
        Write-Host ("  " + (Select-Text 'EasyTier Windows 管理控制台' 'EasyTier Windows Manager') + " (et v$($Script:ManagerVersion))") -ForegroundColor White
        Write-Host "  Repo     : https://github.com/$($Script:RepoOwner)/$($Script:RepoName)"
        Write-Host '------------------------------------------------------------' -ForegroundColor Cyan
        Write-Host ("  Platform : windows / $(Get-WindowsArch) [Lang: $($Script:UiLang)]")
        Write-Host ("  Core     : $coreVer")
        Write-Host ("  Service  : $runText | $modeDesc")
        Write-Host '============================================================' -ForegroundColor Cyan
        Write-Host ("  1) " + (Select-Text '安装 / 更新官方 EasyTier 核心组件' 'Install / Upgrade Official EasyTier Binaries'))
        Write-Host ("  2) " + (Select-Text '接入 ET-Web 集中管理面板 (推荐)' 'Join ET-Web Console (Managed Client Mode)'))
        Write-Host ("  3) " + (Select-Text '引导配置本地多隧道 config.toml' 'Interactive Local Multi-Tunnel Setup'))
        Write-Host ("  4) " + (Select-Text '启动 / 重启系统服务' 'Start / Restart Windows Service'))
        Write-Host ("  5) " + (Select-Text '停止系统服务' 'Stop Windows Service'))
        Write-Host ("  6) " + (Select-Text '查看组网状态 (节点 / 对端隧道 / 路由表)' 'Inspect Live Mesh Status (Node / Peers / Routes)'))
        Write-Host ("  7) " + (Select-Text '切换语言 / Switch Language (中文 <-> English)' 'Switch Language / 切换语言 (English <-> 中文)'))
        Write-Host ("  8) " + (Select-Text '彻底卸载 EasyTier' 'Complete Uninstall'))
        Write-Host ("  0) " + (Select-Text '退出' 'Exit'))
        Write-Host '------------------------------------------------------------' -ForegroundColor Cyan

        $c = Read-DefaultLine (Select-Text '请输入编号 [0-8]' 'Select option [0-8]') ''
        switch ($c) {
            '1' { Install-EasyTierCore; Read-Host 'Press Enter...' | Out-Null }
            '2' {
                $u = Read-DefaultLine (Select-Text '输入 ET-Web 服务器地址 (如 tcp://et4.example.com:22020/账号)' 'Enter ET-Web server URI (e.g. tcp://et4.example.com:22020/user)') $Script:WebConfigServer
                $h = Read-DefaultLine (Select-Text '自定义主机名 (留空使用系统电脑名)' 'Custom hostname (Enter for system hostname)') $Script:WebNodeHostname
                $jArgs = @('--server', $u)
                if ($h) { $jArgs += @('--hostname', $h) }
                Invoke-JoinWebCli -CliArgs $jArgs
                Read-Host 'Press Enter...' | Out-Null
            }
            '3' {
                $nn = Read-DefaultLine (Select-Text '网络名称 (network_name)' 'Network name') ''
                $ns = Read-DefaultLine (Select-Text '网络密钥 (network_secret)' 'Network secret') ''
                $ip = Read-DefaultLine (Select-Text '固定虚拟 IPv4 (留空自动 DHCP)' 'Static IPv4 (Enter for DHCP)') ''
                $pr = Read-DefaultLine (Select-Text '对端地址 (如 wss://host:11012)' 'Peer URI (e.g. wss://host:11012)') $Script:DefaultPeer
                $sArgs = @('--name', $nn, '--secret', $ns, '--latency-first')
                if ($ip) { $sArgs += @('--ipv4', $ip) } else { $sArgs += '--dhcp' }
                if ($pr -and $pr -ne 'none') { $sArgs += @('--peer', $pr) }
                Invoke-SetupCli -CliArgs $sArgs
                Read-Host 'Press Enter...' | Out-Null
            }
            '4' { Start-NodeService; Read-Host 'Press Enter...' | Out-Null }
            '5' { Stop-NodeService; Read-Host 'Press Enter...' | Out-Null }
            '6' {
                if (Test-Path -LiteralPath $Script:CliExe) {
                    & $Script:CliExe node
                    & $Script:CliExe peer
                    & $Script:CliExe route
                } else {
                    Write-Warn 'easytier-cli.exe not installed'
                }
                Read-Host 'Press Enter...' | Out-Null
            }
            { $_ -in @('7', 'l', 'L') } { Set-ManagerLanguage '' }
            '8' { Uninstall-EasyTierAll $false; exit 0 }
            { $_ -in @('0', 'q', 'exit') } { exit 0 }
        }
    }
}

function Show-Help {
    Write-Host @"
EasyTier Windows Manager (et) v$($Script:ManagerVersion) [Lang: $($Script:UiLang)]

Usage:
  et                                      Launch interactive console
  et install [--version vX.Y.Z]           Download & verify official EasyTier Windows binaries
  et join-web --server <URI> [--hostname <NAME>] [--no-start]
                                          Enroll into ET-Web & start native Windows service
  et setup --name <NET> --secret <SEC> [options]
                                          Generate multi-tunnel config.toml & start Windows service
  et start | stop | restart | status      Control EasyTier Windows service
  et peers | routes | node                Query connected peers, tunnels, and routes
  et lang [zh|en|auto]                    Switch Chinese / English UI language
  et uninstall [--yes]                    Remove service, binaries, and configuration
  et version | help                       Display version or help
"@
}

# ------------------------------------------------------------------------------
# Main Dispatcher
# ------------------------------------------------------------------------------

$remaining = @($args)
if ($remaining.Count -ge 2 -and $remaining[0] -eq '--lang') {
    $env:ET_LANG = $remaining[1]
    Update-UiLang
    if ($remaining.Count -gt 2) {
        $remaining = @($remaining[2..($remaining.Count - 1)])
    } else {
        $remaining = @()
    }
}

$cmd = if ($remaining.Count -gt 0) { $remaining[0] } else { 'menu' }
$subArgs = if ($remaining.Count -gt 1) { @($remaining[1..($remaining.Count - 1)]) } else { @() }

switch ($cmd) {
    'menu'            { Show-InteractiveMenu }
    { $_ -in @('install', 'upgrade', 'update') } {
        Assert-Admin -ForwardArgs (@($cmd) + $subArgs)
        $ver = ''
        if ($subArgs.Count -ge 2 -and $subArgs[0] -in @('--version', '-v')) { $ver = $subArgs[1] }
        Install-EasyTierCore -TargetVersion $ver
    }
    'join-web'        { Assert-Admin -ForwardArgs (@($cmd) + $subArgs); Invoke-JoinWebCli -CliArgs $subArgs }
    'setup'           { Assert-Admin -ForwardArgs (@($cmd) + $subArgs); Invoke-SetupCli -CliArgs $subArgs }
    'start'           { Assert-Admin -ForwardArgs @('start'); Start-NodeService }
    'stop'            { Assert-Admin -ForwardArgs @('stop'); Stop-NodeService }
    'restart'         { Assert-Admin -ForwardArgs @('restart'); Stop-NodeService; Start-Sleep -Seconds 1; Start-NodeService }
    'status'          { Show-NodeStatus }
    { $_ -in @('peers', 'peer') }   { & $Script:CliExe peer }
    { $_ -in @('routes', 'route') } { & $Script:CliExe route }
    'node'            { & $Script:CliExe node }
    { $_ -in @('lang', 'language') } {
        $la = if ($subArgs.Count -gt 0) { $subArgs[0] } else { '' }
        Set-ManagerLanguage -LangArg $la
    }
    { $_ -in @('uninstall', 'remove') } {
        Assert-Admin -ForwardArgs (@($cmd) + $subArgs)
        $yes = ($subArgs -contains '--yes' -or $subArgs -contains '-y')
        Uninstall-EasyTierAll -ForceYes $yes
    }
    'resolve-asset'   {
        $v = if ($subArgs.Count -gt 0) { $subArgs[0] } else { 'v2.7.2' }
        Write-Output (Resolve-WindowsAssetName -Version $v)
    }
    'verify-checksum' {
        if ($subArgs.Count -ne 3) { Stop-WithError 'Usage: et verify-checksum <zip> <asset> <sums>' }
        if (-not (Test-AssetChecksum -ArchivePath $subArgs[0] -AssetName $subArgs[1] -SumsPath $subArgs[2])) { exit 1 }
    }
    { $_ -in @('version', '-v', '--version') } {
        Write-Output "easytier-manager  : v$($Script:ManagerVersion) (lang=$($Script:UiLang))"
    }
    { $_ -in @('help', '-h', '--help') } { Show-Help }
    default           { Show-Help; Stop-WithError "Unknown command: $cmd" }
}
