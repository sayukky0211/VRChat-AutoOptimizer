#Requires -Version 5.1
<#
    Dependency-free test runner (works on Windows PowerShell 5.1 and PowerShell 7).
    The integration test uses a throwaway registry key and a temp folder, never the
    real VRChat settings.

    Usage:  powershell -ExecutionPolicy Bypass -File tests\Run-Tests.ps1
#>
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $repo 'src\VRChatOptimizer.psm1') -Force -DisableNameChecking
Initialize-Language -Language 'en'

$script:Passed = 0
$script:Failed = 0

function Test-Case {
    param([string]$Name, [scriptblock]$Body)
    try {
        & $Body
        $script:Passed++
        Write-Host ('  PASS  ' + $Name) -ForegroundColor Green
    }
    catch {
        $script:Failed++
        Write-Host ('  FAIL  ' + $Name + ' :: ' + $_.Exception.Message) -ForegroundColor Red
    }
}

function Assert-Equal {
    param($Expected, $Actual, [string]$What = '')
    if ([string]$Expected -ne [string]$Actual) { throw ('{0} expected <{1}> but got <{2}>' -f $What, $Expected, $Actual) }
}

function Assert-True {
    param($Condition, [string]$What = '')
    if (-not $Condition) { throw ('expected true: {0}' -f $What) }
}

function New-TestScan {
    param([hashtable]$Prefs, [int]$Graphics = 2, [int]$Avatars = 2, [string]$Mode = 'VR', $Config = $null, [double]$FreeGB = 250, [int]$Hz = 60,
        [int]$MaxHz = 0, [double]$VramGB = 12, [switch]$SteamVR, $SteamVRScale = $null, $GameMode = $null, $HAGS = $null)
    if ($MaxHz -le 0) { $MaxHz = $Hz }
    $gpu = [pscustomobject]@{ Name = 'NVIDIA GeForce RTX 4070'; Vendor = 'NVIDIA'; VramGB = $VramGB; DriverVersion = '1'; DriverDate = (Get-Date); Score = 50; Tier = 3; Known = $true; Integrated = $false; Laptop = $false }
    return [pscustomobject]@{
        Timestamp   = '2026-01-01 00:00:00'
        Os          = [pscustomobject]@{ Caption = 'Windows'; Version = '10'; Build = 26100 }
        Cpu         = [pscustomobject]@{ Name = 'Test CPU'; Cores = 8; Threads = 16; Tier = 3 }
        Memory      = [pscustomobject]@{ TotalGB = 32; Modules = 2; SpeedMTs = 6000; Type = 'DDR5' }
        Gpus        = @($gpu)
        Gpu         = $gpu
        Display     = [pscustomobject]@{ Width = 1920; Height = 1080; RefreshHz = $Hz; MaxRefreshHz = $MaxHz }
        Power       = [pscustomobject]@{ HasBattery = $false; OnBattery = $false; SchemeGuid = $null; SchemeKind = 'Balanced' }
        Steam       = $null
        VRChat      = [pscustomobject]@{ Installed = $true; Exe = $null; Store = 'Steam'; DataDir = ''; ConfigPath = ''; ConfigExists = ($null -ne $Config); ConfigValid = $true; ConfigError = $null; Config = $Config; PrefsExist = $true; PrefCount = 10; Running = $false; Log = $null; CacheDir = 'C:\' }
        VR          = [pscustomobject]@{ SteamVRInstalled = [bool]$SteamVR; OpenVRRuntime = $null; MetaRuntime = $false; VirtualDesktop = $false; HmdModel = $null; LastSessionVR = ($Mode -eq 'VR')
                                         SteamVRVideoKnown = [bool]$SteamVR; SteamVRResolutionManual = ($null -ne $SteamVRScale); SteamVRResolutionScale = $SteamVRScale }
        Windows     = [pscustomobject]@{ GameMode = $GameMode; BackgroundRecording = $null; HAGS = $HAGS; GpuPreference = $null }
        CacheDrive  = [pscustomobject]@{ Drive = 'C:\'; FreeGB = $FreeGB; TotalGB = 1000; MediaType = 'SSD'; BusType = 'NVMe' }
        Prefs       = $Prefs
        PrefsSubKey = 'Software\VRChatAutoOptimizerTest\VRChat'
        Mode        = [pscustomobject]@{ Mode = $Mode; Reason = 'requested' }
        Tiers       = [pscustomobject]@{ GpuTier = 3; CpuTier = 3; Graphics = $Graphics; Avatars = $Avatars }
        Warnings    = @()
    }
}

function New-FakePref {
    param([string]$Key, $Value, [string]$Kind = 'Int')
    return [pscustomobject]@{ Key = $Key; Name = (Get-UnityPrefValueName $Key); Exists = $true; Type = 4; Bytes = $null; Kind = $Kind; Value = $Value }
}

Write-Host 'Unit tests' -ForegroundColor Cyan

Test-Case 'Unity PlayerPrefs hash matches names VRChat really writes' {
    Assert-Equal 3202401354 (Get-UnityPrefsHash 'FPS_LIMIT') 'FPS_LIMIT'
    Assert-Equal 182942802 (Get-UnityPrefsHash 'Screenmanager Resolution Width') 'Screenmanager'
    Assert-Equal 4197584722 (Get-UnityPrefsHash 'VRC_ADVANCED_GRAPHICS_ANTIALIASING') 'AA'
    Assert-Equal 864053611 (Get-UnityPrefsHash 'PersonalMirror.FaceMirrorOpacity') 'mirror opacity'
    Assert-Equal 2860313905 (Get-UnityPrefsHash 'SHADOW_QUALITY') 'shadow'
    Assert-Equal 'LOD_QUALITY_h4091515664' (Get-UnityPrefValueName 'LOD_QUALITY') 'value name'
}

Test-Case 'PlayerPrefs bytes round-trip (int / float-as-8-byte-DWORD / string)' {
    [byte[]]$i = ConvertTo-UnityPrefBytes -Kind 'Int' -Value 4
    Assert-Equal 4 $i.Length 'int length'
    Assert-Equal 4 (ConvertFrom-UnityPrefBytes -Type 4 -Bytes $i).Value 'int value'
    [byte[]]$f = ConvertTo-UnityPrefBytes -Kind 'Float' -Value 1.0
    Assert-Equal 8 $f.Length 'float length'
    Assert-Equal 'Float' (ConvertFrom-UnityPrefBytes -Type 4 -Bytes $f).Kind 'float kind'
    Assert-Equal 4607182418800017408 ([BitConverter]::ToInt64($f, 0)) 'float bits (VRChat stores 1.0 like this)'
    [byte[]]$s = ConvertTo-UnityPrefBytes -Kind 'String' -Value 'High'
    Assert-Equal '72,105,103,104,0' ($s -join ',') 'string bytes (UTF-8 + NUL)'
    Assert-Equal 'High' (ConvertFrom-UnityPrefBytes -Type 3 -Bytes $s).Value 'string value'
}

Test-Case 'GPU ranking' {
    $cases = @(
        @('NVIDIA GeForce RTX 5060 Ti', 3), @('NVIDIA GeForce RTX 4090', 4), @('NVIDIA GeForce RTX 4070 Ti SUPER', 4),
        @('NVIDIA GeForce RTX 4070 Ti', 3), @('NVIDIA GeForce RTX 4060', 2), @('NVIDIA GeForce RTX 4060 Laptop GPU', 2), @('NVIDIA GeForce RTX 4050 Laptop GPU', 1),
        @('NVIDIA GeForce RTX 3060', 2), @('NVIDIA GeForce GTX 1060 6GB', 1), @('NVIDIA GeForce GTX 1650', 0),
        @('AMD Radeon RX 7900 XTX', 4), @('AMD Radeon RX 7800 XT', 3), @('AMD Radeon RX 6600', 2), @('AMD Radeon RX 580 2048SP', 1),
        @('Intel(R) Arc(TM) B580 Graphics', 2), @('Intel(R) UHD Graphics 770', 0), @('AMD Radeon(TM) Graphics', 0)
    )
    foreach ($c in $cases) { Assert-Equal $c[1] (Get-GpuScore -Name $c[0]).Tier $c[0] }
    Assert-True (Get-GpuScore -Name 'Intel(R) UHD Graphics 770').Integrated 'UHD is integrated'
    Assert-True (-not (Get-GpuScore -Name 'NVIDIA GeForce RTX 3080').Integrated) 'RTX is discrete'
    Assert-Equal 2 (Get-GpuScore -Name 'Some Future GPU 9000' -VramGB 8).Tier 'unknown GPU uses VRAM'
    $t = Get-DataFile 'gpus.json'
    Assert-True ('Virtual Desktop Monitor' -match $t.ignore) 'virtual monitors are ignored'
    Assert-True (-not ('NVIDIA GeForce RTX 5060 Ti' -match $t.ignore)) 'real GPUs are not ignored'
}

Test-Case 'CPU ranking' {
    $cases = @(
        @('Intel(R) Core(TM) i5-14400F', 3), @('Intel(R) Core(TM) i9-13900K', 4), @('Intel(R) Core(TM) i7-8700K CPU @ 3.70GHz', 2),
        @('Intel(R) Core(TM) i5-1235U', 2), @('Intel(R) Core(TM) i7-1165G7 @ 2.80GHz', 2), @('Intel(R) Core(TM) i5-8250U CPU @ 1.60GHz', 1),
        @('Intel(R) Core(TM) i5-10400F CPU @ 2.90GHz', 2), @('Intel(R) Core(TM) i7-12700H', 3),
        @('AMD Ryzen 7 5800X3D 8-Core Processor', 4), @('AMD Ryzen 7 9800X3D 8-Core Processor', 4), @('AMD Ryzen 5 3600 6-Core Processor', 2),
        @('AMD Ryzen 5 5600X 6-Core Processor', 3), @('AMD Ryzen 7 7700X 8-Core Processor', 4), @('AMD Ryzen 7 7840HS w/ Radeon 780M Graphics', 3),
        @('AMD Ryzen AI 9 HX 370 w/ Radeon 890M', 3), @('Intel(R) Core(TM) Ultra 7 155H', 3), @('Intel(R) Core(TM) Ultra 9 285K', 4)
    )
    foreach ($c in $cases) { Assert-Equal $c[1] (Get-CpuTier -Name $c[0]) $c[0] }
    Assert-Equal 3 (Get-CpuTier -Name 'Mystery CPU' -Threads 16) 'unknown CPU uses thread count'
}

Test-Case 'Effective ranks (VR penalty, VRAM and RAM caps)' {
    $t = Get-EffectiveTiers -GpuTier 3 -VramGB 8 -CpuTier 3 -RamGB 32 -Mode 'VR'
    Assert-Equal 2 $t.Graphics 'VR graphics'; Assert-Equal 2 $t.Avatars 'VR avatars'
    $t = Get-EffectiveTiers -GpuTier 4 -VramGB 24 -CpuTier 4 -RamGB 64 -Mode 'Desktop'
    Assert-Equal 4 $t.Graphics 'desktop graphics'; Assert-Equal 4 $t.Avatars 'desktop avatars'
    $t = Get-EffectiveTiers -GpuTier 4 -VramGB 6 -CpuTier 3 -RamGB 8 -Mode 'Desktop'
    Assert-Equal 2 $t.Graphics '6 GB VRAM cap'; Assert-Equal 1 $t.Avatars '8 GB RAM cap'
    $t = Get-EffectiveTiers -GpuTier 0 -VramGB 2 -CpuTier 1 -RamGB 16 -Mode 'VR'
    Assert-Equal 0 $t.Graphics 'never below 0'; Assert-Equal 0 $t.Avatars 'never below 0'
}

Test-Case 'Load measurement: summary, adjustment and rank limits' {
    $samples = @(1..10 | ForEach-Object { [pscustomobject]@{ GpuPercent = ($_ * 10); VramGB = (4 + $_ / 10) } })
    $m = New-LoadMeasurement -Samples $samples -Mode 'VR' -GpuName 'GPU X'
    Assert-Equal 55 $m.GpuAvg 'average'; Assert-Equal 100 $m.GpuP90 'p90'; Assert-Equal 5 $m.VramPeakGB 'VRAM peak'
    Assert-True ($null -eq (New-LoadMeasurement -Samples @($samples[0..2]) -Mode 'VR')) 'too few samples'

    $mk = { param($avg, $p90, $vram, $mode = 'VR', $gpu = 'GPU X') [pscustomobject]@{ GpuAvg = $avg; GpuP90 = $p90; VramPeakGB = $vram; Mode = $mode; GpuName = $gpu } }
    Assert-Equal 'heavy' (Get-MeasuredAdjustment -Measurement (& $mk 90 99 6 ) -Mode 'VR' -GpuName 'GPU X' -VramTotalGB 8).Reason 'GPU pegged'
    Assert-Equal 'heavy' (Get-MeasuredAdjustment -Measurement (& $mk 70 80 7.5) -Mode 'VR' -GpuName 'GPU X' -VramTotalGB 8).Reason 'VRAM nearly full'
    Assert-Equal 'light' (Get-MeasuredAdjustment -Measurement (& $mk 45 60 5 ) -Mode 'VR' -GpuName 'GPU X' -VramTotalGB 12).Reason 'headroom'
    Assert-Equal 'ok' (Get-MeasuredAdjustment -Measurement (& $mk 70 85 6 ) -Mode 'VR' -GpuName 'GPU X' -VramTotalGB 12).Reason 'about right'
    Assert-Equal 'idle' (Get-MeasuredAdjustment -Measurement (& $mk 5 10 2 ) -Mode 'VR' -GpuName 'GPU X' -VramTotalGB 12).Reason 'idle GPU is not headroom'
    Assert-Equal 'mode' (Get-MeasuredAdjustment -Measurement (& $mk 90 99 6 'Desktop') -Mode 'VR' -GpuName 'GPU X' -VramTotalGB 8).Reason 'other mode ignored'
    Assert-Equal 'gpu' (Get-MeasuredAdjustment -Measurement (& $mk 90 99 6 'VR' 'GPU Y') -Mode 'VR' -GpuName 'GPU X' -VramTotalGB 8).Reason 'other GPU ignored'

    $t = Get-EffectiveTiers -GpuTier 3 -VramGB 8 -CpuTier 3 -RamGB 32 -Mode 'VR' -MeasureAdjust -1
    Assert-Equal 1 $t.Graphics 'heavy lowers VR 2 -> 1'; Assert-Equal -1 $t.MeasureAdjust 'reported'
    $t = Get-EffectiveTiers -GpuTier 3 -VramGB 8 -CpuTier 3 -RamGB 32 -Mode 'VR' -MeasureAdjust 1
    Assert-Equal 3 $t.Graphics 'headroom raises VR 2 -> 3'
    $t = Get-EffectiveTiers -GpuTier 3 -VramGB 12 -CpuTier 3 -RamGB 32 -Mode 'Desktop' -MeasureAdjust 1
    Assert-Equal 3 $t.Graphics 'never above the hardware rank'; Assert-Equal 0 $t.MeasureAdjust 'clipped'
    Assert-Equal 2 (Get-EffectiveTiers -GpuTier 3 -VramGB 8 -CpuTier 3 -RamGB 32 -Mode 'VR').Avatars 'avatars untouched'

    $dir = Join-Path ([IO.Path]::GetTempPath()) ('vao-measure-' + [guid]::NewGuid().ToString('N'))
    try {
        $null = Save-LoadMeasurement -Measurement $m -DataDir $dir
        $back = Get-LoadMeasurement -DataDir $dir
        Assert-Equal 100 $back.GpuP90 'round trip'
        $old = New-LoadMeasurement -Samples $samples -Mode 'VR' -GpuName 'GPU X' -Time ((Get-Date).AddDays(-20))
        $null = Save-LoadMeasurement -Measurement $old -DataDir $dir
        Assert-True ($null -eq (Get-LoadMeasurement -DataDir $dir)) 'older than 14 days is ignored'
    }
    finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}

Test-Case 'Plan: a heavy measurement never raises a graphics setting' {
    $prefs = @{
        'VRC_ADVANCED_GRAPHICS_ANTIALIASING' = (New-FakePref 'VRC_ADVANCED_GRAPHICS_ANTIALIASING' 1)
        'SHADOW_QUALITY'                     = (New-FakePref 'SHADOW_QUALITY' 2)
        'PIXEL_LIGHT_COUNT'                  = (New-FakePref 'PIXEL_LIGHT_COUNT' 3)
    }
    $scan = New-TestScan -Prefs $prefs -Graphics 1
    $scan | Add-Member -NotePropertyName Measured -NotePropertyValue ([pscustomobject]@{ Adjust = -1; Reason = 'heavy' })
    $plan = New-OptimizationPlan -Scan $scan -Skip @('Avatars', 'Cache', 'Windows')
    Assert-Equal 'NoChange' ($plan.Items | Where-Object { $_.Id -eq 'gfx.aa' }).Status 'AA stays off'
    Assert-Equal 1 ($plan.Items | Where-Object { $_.Id -eq 'gfx.shadow' }).Desired 'shadow still lowered'
    Assert-Equal 1 ($plan.Items | Where-Object { $_.Id -eq 'gfx.pixellight' }).Desired 'pixel lights still lowered'
    Assert-True (-not ($plan.Items | Where-Object { $_.Id -eq 'gfx.lod' })) 'LOD not forced to High'
}

Test-Case 'Play mode detection' {
    Assert-Equal 'VR' (Resolve-PlayMode -Requested 'VR').Mode 'requested'
    Assert-Equal 'VR' (Resolve-PlayMode -Log ([pscustomobject]@{ VRSession = $true })).Mode 'log VR'
    Assert-Equal 'Desktop' (Resolve-PlayMode -Log ([pscustomobject]@{ VRSession = $false })).Mode 'log desktop'
    Assert-Equal 'VR' (Resolve-PlayMode -VR ([pscustomobject]@{ SteamVRInstalled = $true; MetaRuntime = $true; VirtualDesktop = $false })).Mode 'runtime'
    Assert-Equal 'Desktop' (Resolve-PlayMode).Mode 'default'
}

Test-Case 'Plan: changes, no-ops and missing values' {
    $prefs = @{
        'VRC_ADVANCED_GRAPHICS_ANTIALIASING' = (New-FakePref 'VRC_ADVANCED_GRAPHICS_ANTIALIASING' 1)
        'SHADOW_QUALITY'                     = (New-FakePref 'SHADOW_QUALITY' 2)
        'LOD_QUALITY'                        = (New-FakePref 'LOD_QUALITY' 1)
    }
    $plan = New-OptimizationPlan -Scan (New-TestScan -Prefs $prefs -Graphics 2) -Skip @('Avatars', 'Cache', 'Windows')
    $aa = $plan.Items | Where-Object { $_.Id -eq 'gfx.aa' }
    Assert-Equal 'Change' $aa.Status 'AA status'; Assert-Equal 4 $aa.Desired 'AA x4 at rank 2'
    Assert-Equal 'NoChange' ($plan.Items | Where-Object { $_.Id -eq 'gfx.shadow' }).Status 'shadow already high'
    Assert-Equal 'NoChange' ($plan.Items | Where-Object { $_.Id -eq 'gfx.lod' }).Status 'lod already high'
    Assert-Equal 'Missing' ($plan.Items | Where-Object { $_.Id -eq 'gfx.pixellight' }).Status 'pixel light missing'
    Assert-True (-not ($plan.Items | Where-Object { $_.Id -eq 'gfx.mirror' })) 'mirror untouched below rank 3'
    Assert-True (-not ($plan.Items | Where-Object { $_.Category -eq 'Fps' })) 'no FPS cap in VR'
}

Test-Case 'Plan: VR anti-aliasing respects VRAM and a raised SteamVR resolution' {
    $aaOf = {
        param($Scan)
        $p = New-OptimizationPlan -Scan $Scan -Skip @('Avatars', 'Cache', 'Windows')
        return ($p.Items | Where-Object { $_.Id -eq 'gfx.aa' })
    }
    $off = @{ 'VRC_ADVANCED_GRAPHICS_ANTIALIASING' = (New-FakePref 'VRC_ADVANCED_GRAPHICS_ANTIALIASING' 1) }
    $x4 = @{ 'VRC_ADVANCED_GRAPHICS_ANTIALIASING' = (New-FakePref 'VRC_ADVANCED_GRAPHICS_ANTIALIASING' 4) }
    Assert-Equal 4 (& $aaOf (New-TestScan -Prefs $off -VramGB 12)).Desired '12 GB VR keeps the profile x4'
    Assert-Equal 2 (& $aaOf (New-TestScan -Prefs $off -VramGB 8)).Desired '8 GB VR is capped at x2'
    Assert-Equal 4 (& $aaOf (New-TestScan -Prefs $off -VramGB 8 -Mode 'Desktop')).Desired 'desktop is not capped'
    # The case that made a real PC heavy: 8 GB, SteamVR at 150 % by hand, AA off.
    $i = & $aaOf (New-TestScan -Prefs $off -VramGB 8 -SteamVR -SteamVRScale 1.5)
    Assert-Equal 'NoChange' $i.Status 'AA stays off while SteamVR supersamples'
    $i = & $aaOf (New-TestScan -Prefs $x4 -VramGB 12 -SteamVR -SteamVRScale 1.5)
    Assert-Equal 2 $i.Desired 'x4 on top of 150 % is lowered to x2'
    Assert-Equal 4 (& $aaOf (New-TestScan -Prefs $off -VramGB 12 -SteamVR -SteamVRScale 1.1)).Desired 'small manual scale is ignored'
}

Test-Case 'Plan: Windows Game Mode is never changed' {
    $plan = New-OptimizationPlan -Scan (New-TestScan -Prefs @{} -GameMode 0) -Skip @('Graphics', 'Avatars', 'Cache')
    Assert-True (-not ($plan.Items | Where-Object { $_.Key -eq 'AutoGameModeEnabled' })) 'Game Mode off is left off'
}

Test-Case 'Recommendations depend on the play mode and SteamVR / HAGS state' {
    $recs = (New-OptimizationPlan -Scan (New-TestScan -Prefs @{} -Mode 'VR' -Hz 60 -MaxHz 144)).Recommendations
    Assert-True ($recs -notcontains (Get-Msg 'rec_refresh' 60 144)) 'no monitor advice in VR'
    $recs = (New-OptimizationPlan -Scan (New-TestScan -Prefs @{} -Mode 'Desktop' -Hz 60 -MaxHz 144)).Recommendations
    Assert-True ($recs -contains (Get-Msg 'rec_refresh' 60 144)) 'monitor advice on desktop'
    $recs = (New-OptimizationPlan -Scan (New-TestScan -Prefs @{} -SteamVR -SteamVRScale 1.5)).Recommendations
    Assert-True ($recs -contains (Get-Msg 'rec_steamvr_manual' 150)) 'names the manual 150 %'
    Assert-True ($recs -notcontains (Get-Msg 'rec_steamvr')) 'no generic SteamVR advice when the value is known'
    $recs = (New-OptimizationPlan -Scan (New-TestScan -Prefs @{} -SteamVR)).Recommendations
    Assert-True ($recs -notcontains (Get-Msg 'rec_steamvr')) 'nothing to say when SteamVR is already on Auto'
    Assert-True ($recs -contains (Get-Msg 'rec_hags')) 'HAGS hint when HAGS is on or default'
    $recs = (New-OptimizationPlan -Scan (New-TestScan -Prefs @{} -HAGS 1)).Recommendations
    Assert-True ($recs -notcontains (Get-Msg 'rec_hags')) 'no HAGS hint when it is already off'
}

Test-Case 'Plan: desktop FPS cap follows the monitor' {
    $prefs = @{ 'FPS_LIMIT' = (New-FakePref 'FPS_LIMIT' 60) }
    $plan = New-OptimizationPlan -Scan (New-TestScan -Prefs $prefs -Mode 'Desktop' -Hz 144) -Skip @('Graphics', 'Avatars', 'Cache', 'Windows')
    $fps = $plan.Items | Where-Object { $_.Id -eq 'fps.limit' }
    Assert-Equal 144 $fps.Desired 'fps'
    Assert-Equal '--fps=144' $plan.LaunchOptions 'launch options'
}

Test-Case 'Plan: avatar limit respects a stricter user choice' {
    $prefs = @{
        'currentShowMaxNumberOfAvatarsEnabled' = (New-FakePref 'currentShowMaxNumberOfAvatarsEnabled' 1)
        'avatarProxyShowMaxNumber'             = (New-FakePref 'avatarProxyShowMaxNumber' 15)
    }
    $plan = New-OptimizationPlan -Scan (New-TestScan -Prefs $prefs -Avatars 2) -Skip @('Graphics', 'Cache', 'Windows')
    Assert-Equal 'NoChange' ($plan.Items | Where-Object { $_.Id -eq 'ava.limitcount' }).Status 'keeps 15'
    $prefs['avatarProxyShowMaxNumber'] = New-FakePref 'avatarProxyShowMaxNumber' 80
    $prefs['currentShowMaxNumberOfAvatarsEnabled'] = New-FakePref 'currentShowMaxNumberOfAvatarsEnabled' 0
    $plan = New-OptimizationPlan -Scan (New-TestScan -Prefs $prefs -Avatars 2) -Skip @('Graphics', 'Cache', 'Windows')
    Assert-Equal 30 ($plan.Items | Where-Object { $_.Id -eq 'ava.limitcount' }).Desired 'limits to 30'
    Assert-Equal 1 ($plan.Items | Where-Object { $_.Id -eq 'ava.limit' }).Desired 'enables limit'
}

Test-Case 'Plan: heavy-avatar blocking only tightens' {
    $prefs = @{ 'VRC_AVATAR_PERFORMANCE_RATING_MINIMUM_TO_DISPLAY' = (New-FakePref 'VRC_AVATAR_PERFORMANCE_RATING_MINIMUM_TO_DISPLAY' 5) }
    $plan = New-OptimizationPlan -Scan (New-TestScan -Prefs $prefs -Avatars 1) -Skip @('Graphics', 'Cache', 'Windows')
    Assert-Equal 4 ($plan.Items | Where-Object { $_.Id -eq 'ava.block' }).Desired 'block very poor'
    $prefs['VRC_AVATAR_PERFORMANCE_RATING_MINIMUM_TO_DISPLAY'] = New-FakePref 'VRC_AVATAR_PERFORMANCE_RATING_MINIMUM_TO_DISPLAY' 3
    $plan = New-OptimizationPlan -Scan (New-TestScan -Prefs $prefs -Avatars 1) -Skip @('Graphics', 'Cache', 'Windows')
    Assert-Equal 'NoChange' ($plan.Items | Where-Object { $_.Id -eq 'ava.block' }).Status 'keeps stricter user setting'
}

Test-Case 'Plan: cache never shrinks' {
    $plan = New-OptimizationPlan -Scan (New-TestScan -Prefs @{} -FreeGB 250 -Config ([pscustomobject]@{ cache_size = 200 })) -Skip @('Graphics', 'Avatars', 'Windows')
    Assert-Equal 'NoChange' ($plan.Items | Where-Object { $_.Id -eq 'cfg.cachesize' }).Status 'keeps 200 GB'
    $plan = New-OptimizationPlan -Scan (New-TestScan -Prefs @{} -FreeGB 250) -Skip @('Graphics', 'Avatars', 'Windows')
    $i = $plan.Items | Where-Object { $_.Id -eq 'cfg.cachesize' }
    Assert-Equal 80 $i.Desired 'grows to 80 GB with 250 GB free'
    $plan = New-OptimizationPlan -Scan (New-TestScan -Prefs @{} -FreeGB 50) -Skip @('Graphics', 'Avatars', 'Windows')
    Assert-True (-not ($plan.Items | Where-Object { $_.Id -eq 'cfg.cachesize' })) 'no change when disk is nearly full'
}

Test-Case 'GPU preference string keeps other flags' {
    Assert-Equal 'GpuPreference=2;' (Set-GpuPreferenceString -Current $null)
    Assert-Equal 'GpuPreference=2;' (Set-GpuPreferenceString -Current 'GpuPreference=1;')
    Assert-Equal 'SwapEffectUpgradeEnable=1;GpuPreference=2;' (Set-GpuPreferenceString -Current 'SwapEffectUpgradeEnable=1;')
}

Test-Case 'Language files have the same keys, and every key the code uses exists' {
    $ja = Get-Content (Join-Path $repo 'src\lang\ja.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $en = Get-Content (Join-Path $repo 'src\lang\en.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $jaKeys = @($ja.PSObject.Properties.Name | Sort-Object)
    $enKeys = @($en.PSObject.Properties.Name | Sort-Object)
    $diff = Compare-Object $jaKeys $enKeys
    if ($diff) { throw ('ja/en differ: ' + (($diff | ForEach-Object { $_.InputObject + $_.SideIndicator }) -join ', ')) }
    $code = (Get-Content (Join-Path $repo 'src\VRChatOptimizer.psm1') -Raw) + (Get-Content (Join-Path $repo 'src\VRChatOptimizer.ps1') -Raw)
    $used = @([regex]::Matches($code, "Get-Msg '([a-z0-9_]+)'") | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
    $dynamic = @('item_gfx_aa', 'item_gfx_shadow', 'item_gfx_pixellight', 'item_gfx_particlephysics', 'item_gfx_lod', 'item_gfx_mirror',
        'item_gfx_particlelimiter', 'item_cfg_shotw', 'item_cfg_shoth', 'item_fps_limit', 'item_ava_limit', 'item_ava_limitcount',
        'item_ava_block', 'item_ava_impostor', 'item_cfg_cache', 'item_cfg_cachesize', 'item_cfg_cacheexpiry',
        'item_win_bgrecord', 'item_win_gpupref', 'cat_Graphics', 'cat_Fps', 'cat_Avatars', 'cat_Cache', 'cat_Windows',
        'status_Change', 'status_NoChange', 'status_Missing', 'status_Skipped', 'power_Balanced', 'power_HighPerformance',
        'power_PowerSaver', 'power_Ultimate', 'power_Custom', 'mode_reason_requested', 'mode_reason_log', 'mode_reason_runtime',
        'mode_reason_default', 'measure_adj_heavy', 'measure_adj_light', 'measure_adj_ok', 'measure_adj_limit',
        'measure_adj_idle', 'measure_adj_mode', 'measure_adj_gpu', 'measure_adj_none', 'note_missing', 'note_type', 'note_config_invalid')
    $missing = @(($used + $dynamic) | Where-Object { $enKeys -notcontains $_ })
    if ($missing.Count) { throw ('missing keys: ' + ($missing -join ', ')) }
    # Every plan item id must have a label.
    $ids = @([regex]::Matches($code, "-Id '([a-z]+\.[a-z0-9]+)'") | ForEach-Object { 'item_' + ($_.Groups[1].Value -replace '\.', '_') } | Sort-Object -Unique)
    $noLabel = @($ids | Where-Object { $enKeys -notcontains $_ })
    if ($noLabel.Count) { throw ('plan items without a label: ' + ($noLabel -join ', ')) }
}

Write-Host ''
Write-Host 'Integration test (throwaway registry key + temp folder)' -ForegroundColor Cyan

$testRoot = 'Software\VRChatAutoOptimizerTest'
$testSub = $testRoot + '\VRChat'
$tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('vao-test-' + [guid]::NewGuid().ToString('N'))
$vrcDir = Join-Path $tmp 'VRChat'
$dataDir = Join-Path $tmp 'data'

try {
    New-Item -ItemType Directory -Path $vrcDir -Force | Out-Null
    [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($testSub).Close()
    # Values shaped exactly like VRChat's: ints as 4-byte DWORD, floats as 8-byte DWORD, strings as binary.
    $seed = @(
        @('VRC_ADVANCED_GRAPHICS_ANTIALIASING', 'Int', 1), @('SHADOW_QUALITY', 'Int', 0), @('PIXEL_LIGHT_COUNT', 'Int', 3),
        @('PARTICLE_PHYSICS_QUALITY', 'Int', 2), @('LOD_QUALITY', 'Int', 1), @('VRC_MIRROR_RESOLUTION', 'Int', 0),
        @('VRC_LIMIT_PARTICLE_SYSTEMS', 'Int', 0), @('FPS_LIMIT', 'Int', 60), @('currentShowMaxNumberOfAvatarsEnabled', 'Int', 0),
        @('avatarProxyShowMaxNumber', 'Int', 80), @('VRC_AVATAR_PERFORMANCE_RATING_MINIMUM_TO_DISPLAY', 'Int', 5),
        @('VRC_IMPOSTOR_WHEN_AVAILABLE', 'Int', 1), @('VRC_ADVANCED_GRAPHICS_QUALITY', 'String', 'High')
    )
    foreach ($s in $seed) { Write-UnityPref -SubKey $testSub -Name (Get-UnityPrefValueName $s[0]) -Kind $s[1] -Value $s[2] }
    # A float pref that must survive untouched.
    Write-UnityPref -SubKey $testSub -Name (Get-UnityPrefValueName 'VRC_BLOOM_INTENSITY') -Kind 'Float' -Value 1.0
    Write-Utf8File -Path (Join-Path $vrcDir 'config.json') -Text '{ "cache_size": 40, "picture_output_split_by_date": false }'

    $before = @{}
    foreach ($s in $seed) { $before[$s[0]] = (Read-UnityPref -SubKey $testSub -Key $s[0]).Bytes -join ',' }
    $configBefore = Get-Content (Join-Path $vrcDir 'config.json') -Raw

    $prefs = Read-VRChatPrefs -SubKey $testSub
    $config = Get-Content (Join-Path $vrcDir 'config.json') -Raw | ConvertFrom-Json
    $scan = New-TestScan -Prefs $prefs -Graphics 3 -Avatars 1 -Mode 'Desktop' -Config $config -FreeGB 250 -Hz 144
    $plan = New-OptimizationPlan -Scan $scan -Skip @('Windows')
    $result = $null

    Test-Case 'Apply writes every planned change and verifies it' {
        $script:result = Invoke-OptimizationApply -Plan $plan -DataDir $dataDir -PrefsSubKey $testSub -VRChatDataDir $vrcDir
        $bad = @($script:result.Results | Where-Object { -not $_.Ok })
        if ($bad.Count) { throw ('failed: ' + (($bad | ForEach-Object { $_.Item.Id + '=' + $_.Error }) -join '; ')) }
        Assert-True ($script:result.Results.Count -ge 8) 'several changes applied'
    }

    Test-Case 'Applied registry values have the right value and the original storage type' {
        $aa = Read-UnityPref -SubKey $testSub -Key 'VRC_ADVANCED_GRAPHICS_ANTIALIASING'
        Assert-Equal 4 $aa.Value 'AA'; Assert-Equal 4 $aa.Type 'REG_DWORD'; Assert-Equal 4 $aa.Bytes.Length '4 bytes'
        Assert-Equal 2 (Read-UnityPref -SubKey $testSub -Key 'SHADOW_QUALITY').Value 'shadow'
        Assert-Equal 144 (Read-UnityPref -SubKey $testSub -Key 'FPS_LIMIT').Value 'fps'
        Assert-Equal 0 (Read-UnityPref -SubKey $testSub -Key 'VRC_LIMIT_PARTICLE_SYSTEMS').Value 'particle limiter stays off at graphics rank 3'
        Assert-Equal 20 (Read-UnityPref -SubKey $testSub -Key 'avatarProxyShowMaxNumber').Value 'avatar limit at avatar rank 1'
        Assert-Equal 4 (Read-UnityPref -SubKey $testSub -Key 'VRC_AVATAR_PERFORMANCE_RATING_MINIMUM_TO_DISPLAY').Value 'block very poor'
    }

    Test-Case 'Unrelated values (float bloom, preset string) are untouched' {
        $bloom = Read-UnityPref -SubKey $testSub -Key 'VRC_BLOOM_INTENSITY'
        Assert-Equal 'Float' $bloom.Kind 'bloom kind'; Assert-Equal 1 $bloom.Value 'bloom value'
        Assert-Equal 'High' (Read-UnityPref -SubKey $testSub -Key 'VRC_ADVANCED_GRAPHICS_QUALITY').Value 'preset'
    }

    Test-Case 'config.json keeps unknown keys and gains the new ones' {
        $cfg = Get-Content (Join-Path $vrcDir 'config.json') -Raw | ConvertFrom-Json
        Assert-Equal 80 $cfg.cache_size 'cache size'
        Assert-Equal 60 $cfg.cache_expiry_delay 'expiry'
        Assert-Equal 3840 $cfg.screenshot_res_width 'screenshot'
        Assert-Equal 'False' $cfg.picture_output_split_by_date 'unknown key kept'
        $bytes = [System.IO.File]::ReadAllBytes((Join-Path $vrcDir 'config.json'))
        Assert-True (-not ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB)) 'no BOM'
    }

    Test-Case 'Backup folder has a manifest and a full .reg export' {
        Assert-True (Test-Path (Join-Path $script:result.Backup.Path 'manifest.json')) 'manifest'
        Assert-True (Test-Path (Join-Path $script:result.Backup.Path 'VRChat-settings-full-backup.reg')) '.reg export'
        Assert-Equal 1 @(Get-OptimizationBackups -DataDir $dataDir).Count 'listed'
    }

    Test-Case 'Restore puts back the exact original bytes and config.json' {
        $res = @(Invoke-OptimizationRestore -BackupPath $script:result.Backup.Path)
        $bad = @($res | Where-Object { -not $_.Ok })
        if ($bad.Count) { throw ('restore failed: ' + (($bad | ForEach-Object { $_.Label + '=' + $_.Error }) -join '; ')) }
        foreach ($s in $seed) {
            Assert-Equal $before[$s[0]] ((Read-UnityPref -SubKey $testSub -Key $s[0]).Bytes -join ',') $s[0]
        }
        Assert-Equal $configBefore (Get-Content (Join-Path $vrcDir 'config.json') -Raw) 'config.json'
    }

    Test-Case 'Entry script never applies without an explicit yes (no keyboard input)' {
        $exe = (Get-Process -Id $PID).Path
        $entry = Join-Path $repo 'src\VRChatOptimizer.ps1'
        Write-UnityPref -SubKey $testSub -Name (Get-UnityPrefValueName 'VRC_ADVANCED_GRAPHICS_ANTIALIASING') -Kind 'Int' -Value 1
        $out = $null | & $exe -NoProfile -ExecutionPolicy Bypass -File $entry -Mode VR -Skip 'Windows,Cache,Avatars' -Language en `
            -PrefsSubKey $testSub -VRChatDataDir $vrcDir -DataDir (Join-Path $tmp 'data-noinput') 2>&1
        $code = $LASTEXITCODE
        # 3 = cancelled at the prompt. If VRChat happens to be open on the test machine the
        # script stops even earlier with 2, which is just as safe.
        $expected = 3
        if (Test-VRChatRunning) { $expected = 2 }
        Assert-Equal $expected $code ('exit code (not applied); output: ' + (($out | Select-Object -Last 3) -join ' | '))
        Assert-Equal 1 (Read-UnityPref -SubKey $testSub -Key 'VRC_ADVANCED_GRAPHICS_ANTIALIASING').Value 'value untouched'
        Assert-True (-not (Test-Path (Join-Path $tmp 'data-noinput\backups'))) 'no backup created'
    }

    Test-Case 'Report is written' {
        $p = Save-OptimizationReport -Scan $scan -Plan $plan -ApplyResult $script:result -DataDir $dataDir
        Assert-True (Test-Path $p) 'report exists'
        Assert-True ((Get-Content $p -Raw) -match 'Anti-aliasing') 'report content'
    }
}
finally {
    try { [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($testRoot, $false) } catch { }
    if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
}

Write-Host ''
$color = 'Green'
if ($script:Failed -gt 0) { $color = 'Red' }
Write-Host ('{0} passed, {1} failed' -f $script:Passed, $script:Failed) -ForegroundColor $color
if ($script:Failed -gt 0) { exit 1 }
exit 0
