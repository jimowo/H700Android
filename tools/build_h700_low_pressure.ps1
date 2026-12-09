[CmdletBinding()]
param(
    [string]$Distro = 'Ubuntu',
    [string]$SourceRoot = '/home/lpf/h700-android10/android',
[ValidateSet('systemimage', 'vendorimage', 'ramdisk', 'adbd', 'vold', 'services', 'Settings', 'SettingsIntelligence', 'SystemUI', 'MediaProvider', 'LatinIME', 'LeanbackIME', 'Calendar', 'DocumentsUI', 'RGSPLauncher', 'RGSPNavigation', 'H700Apps', 'H700Navigation', 'H700NavigationFix', 'H700Magisk31Card', 'H700BluetoothTF2', 'H700Patch5User', 'H700Patch5UserTF2', 'H700CompleteCard', 'H700Input', 'H700KernelInput', 'H700Lid', 'H700Rotation', 'H700RotationFramework', 'H700ReleaseImage', 'H700ReleaseImageMT', 'H700Arm64Feasibility', 'H700Arm64Isolated', 'H700DualAbiWindow', 'H700DualAbiBoot', 'H700DualAbiImage', 'H700DualAbiAudit', 'H700DualAbiBootEntry', 'H700DualAbiEntryImage', 'H700DualAbiHandoff', 'H700DualAbiHandoffImage', 'H700DualAbiTestNavigation', 'H700DualAbiTestImage', 'H700DualAbiTestAudit', 'H700DualAbiInteraction', 'H700DualAbiParity', 'H700DualAbiParityApps', 'H700DualAbiParityUi', 'H700DualAbiParityServices', 'H700DualAbiParityVold', 'H700DualAbiParityOverlay', 'H700DualAbiParityLinkage', 'H700DualAbiParityVoldAudit', 'H700DualAbiParitySettingsApi', 'H700DualAbiParityPayload', 'H700DualAbiParityStage', 'H700DualAbiParityFinal', 'H700DualAbiParitySeal', 'H700DualAbiParityImage', 'H700DualAbiDefaultsStage', 'H700DualAbiDefaultsImage', 'H700AyaspaceInspect', 'H700AyaspaceCompat', 'H700QsBrightness', 'H700ReadinessBuild', 'H700ReadinessStage', 'H700ReadinessBrandingAudit', 'H700Source64Prepare', 'H700Source64Graph', 'H700Source64Build', 'H700Source64Audit', 'H700Source64Card', 'H700Source64CardAudit', 'H700ReleasePrep', 'H700SourceInventory', 'H700BuildManifest', 'H700ReleaseKeys', 'H700UserPrepare', 'H700UserGraph', 'H700UserBuild', 'H700UserSigningProbe', 'H700FinalizationProbe', 'rgsp_vsync_probe', 'rgsp_egl_import_probe', 'hwcomposer.cupid', 'libsurfaceflinger', 'PermissionController')]
    [string[]]$Targets = @('systemimage', 'vendorimage', 'ramdisk'),
    [switch]$Execute,
    [string]$BaseImage,
    [string]$MagiskApk,
    [string]$PatchedBoot,
    [string]$Patch5Image,
    [switch]$RecoveryBootOnly,
    [string]$BluetoothApk,
    [string]$OutputDirectory,
    [string]$WorkRoot = '/tmp'
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$buildArgs = $Targets
$wslMode = '--'
$systemd = @('systemd-run')
if ($Targets -contains 'H700CompleteCard') {
    if ($Targets.Count -ne 1) { throw 'Run H700CompleteCard alone' }
    $wslMode = '--exec'
    $systemd += '--expand-environment=no'
    $buildArgs = @('H700CompleteCard', $BaseImage, $PatchedBoot, $Patch5Image, $OutputDirectory)
} elseif ($Targets -contains 'H700BluetoothTF2') {
    if ($Targets.Count -ne 1 -or $WorkRoot -notlike '/*' -or $Patch5Image -notlike '/*' -or $OutputDirectory -notlike '/*') { throw 'Supply the user partition stage, patch5 donor and new output directory as WSL paths' }
    $wslMode = '--exec'
    $systemd += '--expand-environment=no'
    $buildArgs = @('H700BluetoothTF2', '--base', $WorkRoot, '--donor', $Patch5Image, '--output', $OutputDirectory)
    if ($BluetoothApk) {
        if ($BluetoothApk -notlike '/*') { throw 'BluetoothApk requires an absolute WSL path' }
        $buildArgs += @('--bluetooth-apk', $BluetoothApk)
    }
} elseif ($Targets -contains 'H700Magisk31Card') {
    if ($Targets.Count -ne 1) { throw 'H700Magisk31Card must be the only target' }
    $paths = [ordered]@{ BaseImage = $BaseImage; MagiskApk = $MagiskApk; PatchedBoot = $PatchedBoot
                         OutputDirectory = $OutputDirectory; WorkRoot = $WorkRoot }
    foreach ($path in $paths.GetEnumerator()) {
        if ($path.Value -notlike '/*') { throw "-$($path.Key) requires an absolute WSL path for H700Magisk31Card" }
    }
    $wslMode = '--exec'
    $systemd += '--expand-environment=no'
    $buildArgs = @('H700Magisk31Card', '--base-image', $BaseImage, '--magisk-apk', $MagiskApk,
                   '--patched-boot', $PatchedBoot, '--output', $OutputDirectory, '--work-root', $WorkRoot)
    if ($RecoveryBootOnly) {
        if (-not $Patch5Image) { throw 'RecoveryBootOnly requires the patch5 donor' }
        $buildArgs += '--boot-only'
    }
    if ($Patch5Image) {
        if ($Patch5Image -notlike '/*') { throw 'Patch5Image requires an absolute WSL path' }
        $buildArgs += @('--patch5-image', $Patch5Image)
    }
} elseif ($PSBoundParameters.Keys -match '^(BaseImage|MagiskApk|PatchedBoot|Patch5Image|OutputDirectory|WorkRoot)$') {
    throw 'Magisk packaging paths are valid only with H700Magisk31Card'
} elseif ($SourceRoot -notmatch '^/home/lpf/[a-zA-Z0-9/_-]+$') { throw 'Unexpected Android source path' }
$os = Get-CimInstance Win32_OperatingSystem
if ($os.FreePhysicalMemory -lt 6GB / 1KB) { throw 'Need at least 6 GiB free host RAM' }
if ((Get-PSDrive D).Free -lt 40GB) { throw 'Need at least 40 GiB free on D:' }
$unit = 'h700-low-pressure-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
$linuxRoot = '/mnt/' + $root.Substring(0,1).ToLowerInvariant() + ($root.Substring(2) -replace '\\','/')
if (($Targets -contains 'H700Patch5User') -or ($Targets -contains 'H700Patch5UserTF2')) {
    if ($Targets.Count -ne 1) { throw 'Run H700Patch5User alone' }
    $wslMode = '--exec'
    $systemd += '--expand-environment=no'
    $base = '/home/lpf/roc-community-work/h700-004'
    $stage = '/home/lpf/roc-community-work/patch5-user-bt-test'
    $SourceRoot = "$base/android"
    foreach ($tree in 'android','android-out') {
        $systemd += "--property=BindPaths=$stage/${tree}:$base/$tree"
    }
}
$argsList = @(
    '-d', $Distro, '-u', 'root', $wslMode
    $systemd
    "--unit=$unit", '--wait', '--pipe', '--collect',
    '--service-type=exec', '--uid=lpf',
    '--property=CPUQuota=100%', '--property=AllowedCPUs=0-1',
    '--property=MemoryHigh=5G', '--property=MemoryMax=6G',
    '--property=MemorySwapMax=512M', '--property=OOMPolicy=stop',
    '--property=Nice=19', '--property=IOSchedulingClass=idle',
    # Old Soong/Go can exceed 512 OS threads while enumerating the source tree.
    # Keep the CPU and memory quotas; permit its I/O-blocked worker threads.
    '--property=TasksMax=2048', '--property=RuntimeMaxSec=3h',
    '--property=KillMode=control-group',
    '/usr/bin/taskset', '-c', '0,1', '/bin/bash',
    "$linuxRoot/tools/build_h700_low_pressure.sh", $SourceRoot
) + $buildArgs
Write-Host "BUILD_UNIT=$unit"
Write-Host 'LIMITS: CPU 0-1; aggregate 1 core; -j1; RAM 6 GiB; swap 512 MiB; nice 19; idle I/O'
if (-not $Execute) {
    Write-Host 'DRY_RUN: pass -Execute to build; no build started'
    return
}
$logDir = Join-Path $root 'out/logs/build'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$log = Join-Path $logDir "$unit.log"
& wsl.exe @argsList 2>&1 | Tee-Object -FilePath $log
$rc = $LASTEXITCODE
Write-Host "BUILD_LOG=$log"
if ($rc -ne 0 -or -not (Select-String -LiteralPath $log -Pattern '^LOW_PRESSURE_COMPLETE=' -Quiet)) {
    throw "Low-pressure build incomplete (exit $rc); completion marker missing or build failed; resource limits were not relaxed"
}
