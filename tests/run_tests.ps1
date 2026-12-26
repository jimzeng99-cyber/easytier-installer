# ==============================================================================
# Automated Self-Verification Test Suite for Windows PowerShell (v2.0.0)
# Compatible with Windows PowerShell 5.1 and PowerShell 7+
# ==============================================================================

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ProjectRoot = Split-Path -Parent $PSScriptRoot
$PassCount = 0

function Pass-Test {
    param([string]$Message)
    $Script:PassCount++
    Write-Host ("[PASS {0:D2}] {1}" -f $Script:PassCount, $Message) -ForegroundColor Green
}

function Fail-Test {
    param([string]$Message)
    Write-Host "[FAIL] $Message" -ForegroundColor Red
    exit 1
}

function Assert-Eq {
    param([string]$Expected, [string]$Actual, [string]$Label)
    if ($Expected -ne $Actual) {
        Fail-Test "${Label}: expected '$Expected', got '$Actual'"
    }
}

$Sandbox = Join-Path ([System.IO.Path]::GetTempPath()) ("et-ps-test-" + [System.Guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $Sandbox -Force | Out-Null

try {
    $env:ET_SKIP_ROOT_CHECK = '1'
    $env:ET_SKIP_BINARY_INSTALL = '1'
    $env:ET_NO_MENU = '1'
    $env:ET_NO_SERVICE_START = '1'

    # 1. PowerShell AST syntax validation across all .ps1 files
    foreach ($scriptPath in @(
        (Join-Path $ProjectRoot 'easytier-manager.ps1'),
        (Join-Path $ProjectRoot 'install.ps1'),
        (Join-Path $ProjectRoot 'tests\run_tests.ps1')
    )) {
        $rawPsBytes = [System.IO.File]::ReadAllBytes($scriptPath)
        foreach ($b in $rawPsBytes) {
            if ($b -gt 127) {
                Fail-Test "Non-ASCII byte ($b) in ${scriptPath} breaks Windows PowerShell 5.1 GBK/ANSI parsing"
            }
        }
        $tokens = $null
        $errors = $null
        [System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$tokens, [ref]$errors) | Out-Null
        if ($errors -and $errors.Count -gt 0) {
            Fail-Test "Syntax error in ${scriptPath}: $($errors[0].Message)"
        }
    }
    Pass-Test 'All PowerShell scripts are pure 7-bit ASCII and pass AST parser validation'

    # 2. Bootstrap install.ps1 in isolated sandbox root
    $RootA = Join-Path $Sandbox 'root_a'
    $env:ET_ROOT_PREFIX = $RootA
    $env:ET_LANG = 'en'
    & (Join-Path $ProjectRoot 'install.ps1') | Out-Null

    $ManagerPs1 = Join-Path $RootA 'ProgramFiles\EasyTier\bin\easytier-manager.ps1'
    $EtCmd      = Join-Path $RootA 'ProgramFiles\EasyTier\bin\et.cmd'
    if (-not (Test-Path -LiteralPath $ManagerPs1)) { Fail-Test 'easytier-manager.ps1 was not installed' }
    if (-not (Test-Path -LiteralPath $EtCmd))      { Fail-Test 'et.cmd shortcut was not created' }

    $verEn = (& $ManagerPs1 version) -join "`n"
    if ($verEn -notmatch 'v2\.2\.2 \(lang=en\)') {
        Fail-Test "Unexpected English version output: $verEn"
    }

    $env:ET_LANG = 'zh_CN'
    $verZh = (& $ManagerPs1 version) -join "`n"
    if ($verZh -notmatch 'v2\.2\.2 \(lang=zh\)') {
        Fail-Test "Unexpected Chinese version output: $verZh"
    }
    $env:ET_LANG = ''
    Pass-Test 'install.ps1 bootstrap and automatic zh/en language detection verified'

    # 3. Persistent language switching (et lang en / zh)
    & $ManagerPs1 lang zh | Out-Null
    $verSavedZh = (& $ManagerPs1 version) -join "`n"
    if ($verSavedZh -notmatch 'lang=zh') { Fail-Test 'Persisted zh language failed' }

    & $ManagerPs1 lang en | Out-Null
    $verSavedEn = (& $ManagerPs1 version) -join "`n"
    if ($verSavedEn -notmatch 'lang=en') { Fail-Test 'Persisted en language failed' }
    Pass-Test 'Persistent language switching (et lang zh / en) verified'

    # 4. Windows CPU architecture asset resolution
    $env:ET_ARCH_OVERRIDE = 'AMD64'
    Assert-Eq 'easytier-windows-x86_64-v2.7.2.zip' ((& $ManagerPs1 resolve-asset v2.7.2) | Select-Object -Last 1) 'AMD64 asset'
    $env:ET_ARCH_OVERRIDE = 'ARM64'
    Assert-Eq 'easytier-windows-arm64-v2.7.2.zip'  ((& $ManagerPs1 resolve-asset v2.7.2) | Select-Object -Last 1) 'ARM64 asset'
    $env:ET_ARCH_OVERRIDE = 'X86'
    Assert-Eq 'easytier-windows-i686-v2.7.2.zip'   ((& $ManagerPs1 resolve-asset v2.7.2) | Select-Object -Last 1) 'X86 asset'
    $env:ET_ARCH_OVERRIDE = ''
    Pass-Test 'Windows CPU architecture asset resolution verified across x86_64, arm64, i686'

    # 5. SHA-256 checksum validation (positive & negative)
    $SampleZip = Join-Path $Sandbox 'easytier-windows-x86_64-v2.7.2.zip'
    [System.IO.File]::WriteAllText($SampleZip, "windows-sample-payload`n")
    $SampleHash = (Get-FileHash -LiteralPath $SampleZip -Algorithm SHA256).Hash.ToLowerInvariant()

    $SumsOk = Join-Path $Sandbox 'SHA256SUMS.ok'
    [System.IO.File]::WriteAllText($SumsOk, "$SampleHash  easytier-windows-x86_64-v2.7.2.zip`n")
    & $ManagerPs1 verify-checksum $SampleZip 'easytier-windows-x86_64-v2.7.2.zip' $SumsOk | Out-Null

    $SumsBad = Join-Path $Sandbox 'SHA256SUMS.bad'
    [System.IO.File]::WriteAllText($SumsBad, "0000000000000000000000000000000000000000000000000000000000000000  easytier-windows-x86_64-v2.7.2.zip`n")
    $badPassed = $false
    $proc = Start-Process -FilePath 'powershell.exe' -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $ManagerPs1,
        'verify-checksum', $SampleZip, 'easytier-windows-x86_64-v2.7.2.zip', $SumsBad
    ) -Wait -PassThru -WindowStyle Hidden
    if ($proc.ExitCode -eq 0) { $badPassed = $true }
    if ($badPassed) { Fail-Test 'Tampered checksum should exit non-zero' }
    Pass-Test 'SHA-256 checksum validation accepts valid archives and rejects tampered ones'

    # 6. Multi-tunnel TOML generation & BOM-free UTF-8 check
    & $ManagerPs1 setup `
        --name 'win-mesh' `
        --secret 'Win"Sec\2026!' `
        --ipv4 '192.168.240.15' `
        --hostname 'win11-workstation' `
        --wg-port '11011' `
        --protocol 'wss' `
        --socks5 '7890' `
        --peer 'wss://et4.example.com:11012' `
        --subnet '192.168.50.0/24' `
        --private-mode `
        --latency-first `
        --no-start | Out-Null

    $CfgFile = Join-Path $RootA 'ProgramData\EasyTier\config.toml'
    if (-not (Test-Path -LiteralPath $CfgFile)) { Fail-Test 'config.toml was not created' }

    $rawBytes = [System.IO.File]::ReadAllBytes($CfgFile)
    if ($rawBytes.Length -ge 3 -and $rawBytes[0] -eq 0xEF -and $rawBytes[1] -eq 0xBB -and $rawBytes[2] -eq 0xBF) {
        Fail-Test 'config.toml must NOT have a UTF-8 BOM'
    }

    $cfgText = [System.IO.File]::ReadAllText($CfgFile)
    foreach ($expectedStr in @(
        'hostname = "win11-workstation"',
        'ipv4 = "192.168.240.15/24"',
        '"wss://0.0.0.0:11012/"',
        '"wg://0.0.0.0:11011"',
        '"wss://[::]:11012/"',
        'socks5_proxy = "socks5://0.0.0.0:7890"',
        'network_secret = "Win\"Sec\\2026!"',
        'uri = "wss://et4.example.com:11012"',
        'cidr = "192.168.50.0/24"'
    )) {
        if (-not $cfgText.Contains($expectedStr)) {
            Fail-Test "Missing '$expectedStr' in Windows config.toml"
        }
    }
    Pass-Test 'BOM-free UTF-8 multi-tunnel TOML config generation and escaping verified'

    # 7. ET-Web managed client mode (join-web) & uninstall
    & $ManagerPs1 join-web --server 'tcp://et4.example.com:22020/admin' --hostname 'win-pc-01' --no-start | Out-Null
    $stateText = [System.IO.File]::ReadAllText((Join-Path $RootA 'ProgramData\EasyTier\manager.env'))
    if (-not $stateText.Contains('NODE_MODE="web"') -or -not $stateText.Contains('tcp://et4.example.com:22020/admin')) {
        Fail-Test 'join-web did not persist managed state'
    }

    & $ManagerPs1 uninstall --yes | Out-Null
    if (Test-Path -LiteralPath $CfgFile) { Fail-Test 'Config directory still exists after uninstall' }
    Pass-Test 'ET-Web join-web state persistence and complete uninstaller verified'

    Write-Host "`nAll $PassCount Windows PowerShell test suites passed!" -ForegroundColor Green
} finally {
    Remove-Item -LiteralPath $Sandbox -Recurse -Force -ErrorAction SilentlyContinue
}
