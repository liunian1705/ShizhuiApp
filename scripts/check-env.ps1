<#
  拾缀 · 本地开发环境自检
  用法（在工程根目录）： powershell -ExecutionPolicy Bypass -File .\scripts\check-env.ps1
  说明：只读检查，不安装任何东西。缺少依赖时退出码为 1。
#>

$ErrorActionPreference = 'SilentlyContinue'
$script:failed = 0

function Write-Check {
    param([string]$Name, [bool]$Ok, [string]$Detail)
    if ($Ok) {
        $mark = '[ OK ]'
    } else {
        $mark = '[MISS]'
        $script:failed++
    }
    Write-Host ('{0} {1,-20} {2}' -f $mark, $Name, $Detail)
}

$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

Write-Host '拾缀 · HarmonyOS 环境自检' -ForegroundColor Cyan
Write-Host ('工程目录: ' + $root)
Write-Host ''

# ---------- DevEco Studio / SDK ----------
$candidates = @(
    (Join-Path $env:ProgramFiles 'Huawei\DevEco Studio'),
    (Join-Path ${env:ProgramFiles(x86)} 'Huawei\DevEco Studio'),
    (Join-Path $env:LOCALAPPDATA 'Huawei\DevEco Studio'),
    'D:\DevEco Studio',
    'D:\devecostudio-windows-26.0.1.290\DevEco Studio'
) | Where-Object { $_ -and (Test-Path $_) }

$deveco = $candidates | Where-Object { Test-Path (Join-Path $_ 'sdk\default\openharmony\toolchains') } | Select-Object -First 1
if (-not $deveco) {
    $deveco = $candidates | Where-Object { Test-Path (Join-Path $_ 'sdk') } | Select-Object -First 1
}

if ($deveco) {
    Write-Check 'DevEco Studio' $true $deveco
    $sdk = Join-Path $deveco 'sdk'
    Write-Check 'HarmonyOS SDK' (Test-Path $sdk) $sdk
} else {
    Write-Check 'DevEco Studio' $false '未找到，请安装 DevEco Studio 26.0.1'
    Write-Check 'HarmonyOS SDK' $false '随 DevEco Studio 的 SDK Manager 安装（API 26）'
}

# ---------- 构建工具链 ----------
$node = Get-Command node -ErrorAction SilentlyContinue
if ($node) {
    $nodeVer = (& node --version) 2>$null
    Write-Check 'Node.js' $true ($nodeVer + '  ' + $node.Source)
} else {
    Write-Check 'Node.js' $false '未在 PATH 中（DevEco 安装后通常自带）'
}

$ohpm = Get-Command ohpm -ErrorAction SilentlyContinue
if (-not $ohpm -and $deveco) {
    $ohpmBat = Join-Path $deveco 'tools\ohpm\bin\ohpm.bat'
    if (Test-Path $ohpmBat) { $ohpm = $ohpmBat }
}
if ($ohpm) {
    $ohpmPath = if ($ohpm.Source) { $ohpm.Source } else { [string]$ohpm }
    Write-Check 'ohpm' $true $ohpmPath
} else {
    Write-Check 'ohpm' $false '未找到（随 DevEco 安装）'
}

$hvigorOk = $false
$hvigorDetail = '未找到 hvigorw（DevEco 自带，通常无需单独安装）'
$hvigorCmd = Get-Command hvigorw -ErrorAction SilentlyContinue
if ($hvigorCmd) {
    $hvigorOk = $true
    $hvigorDetail = $hvigorCmd.Source
} elseif ($deveco -and (Test-Path (Join-Path $deveco 'tools\hvigor'))) {
    $hvigorOk = $true
    $hvigorDetail = Join-Path $deveco 'tools\hvigor'
}
Write-Check 'hvigor' $hvigorOk $hvigorDetail

# ---------- 工程文件 ----------
foreach ($f in @(
    'oh-package.json5',
    'build-profile.json5',
    'entry\src\main\ets\pages\ResultPage.ets',
    'entry\src\main\resources\rawfile\mock\candidates_P03.json'
)) {
    Write-Check ('文件 ' + $f) (Test-Path $f) $f
}

# ---------- 签名 ----------
Write-Host ''
if (Test-Path '.sign\sign-config.json5') {
    Write-Host '[INFO] 检测到本机签名配置 .sign\（已被 .gitignore 忽略，不会提交）' -ForegroundColor Yellow
} else {
    Write-Host '[INFO] 尚未配置签名：在 DevEco 中开启自动签名后再 Run' -ForegroundColor Yellow
}

# ---------- 结论 ----------
Write-Host ''
if ($script:failed -eq 0) {
    Write-Host '环境检查通过。' -ForegroundColor Green
    exit 0
}
Write-Host ('有 {0} 项未满足，请参考 docs/ENVIRONMENT.md。' -f $script:failed) -ForegroundColor Red
exit 1
