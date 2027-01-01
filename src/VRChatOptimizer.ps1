#Requires -Version 5.1
<#
.SYNOPSIS
    VRChat Auto Optimizer: scans this PC and tunes VRChat for the best picture at a stable, high frame rate.

.DESCRIPTION
    1. Scans the hardware (CPU, GPU, VRAM, RAM, display, storage, power), VR runtimes and the VRChat install.
    2. Ranks the PC and builds a plan: the prettiest settings the hardware can hold at full frame rate.
    3. Shows the plan, asks for confirmation, backs up everything it touches, then applies it.
    Nothing is sent over the network. Only per-user settings are changed; no admin rights needed.

.PARAMETER Mode
    Auto (default) picks VR or Desktop from your last VRChat session. Use VR if you play both.

.PARAMETER ScanOnly
    Scan and show the plan without changing anything.

.PARAMETER Yes
    Apply without asking (VRChat must already be closed).

.PARAMETER Restore
    Restore a backup (the latest one unless -BackupId is given).

.PARAMETER Skip
    Categories to leave alone: Graphics, Fps, Avatars, Cache, Windows (comma separated).

.PARAMETER Measure
    While VRChat is running, measure the real GPU load / VRAM use for -MeasureSeconds (default 30)
    without asking first. The result is saved and adjusts the graphics rank for 14 days.
    Without this switch the tool offers the measurement whenever it starts while VRChat is running.

.EXAMPLE
    .\VRChatOptimizer.ps1
.EXAMPLE
    .\VRChatOptimizer.ps1 -Mode VR -Skip Avatars,Windows
.EXAMPLE
    .\VRChatOptimizer.ps1 -Restore
#>
[CmdletBinding()]
param(
    [ValidateSet('Auto', 'Desktop', 'VR')][string]$Mode = 'Auto',
    [switch]$ScanOnly,
    [switch]$Yes,
    [switch]$Restore,
    [string]$BackupId,
    [string[]]$Skip = @(),
    [switch]$Measure,
    [ValidateRange(10, 300)][int]$MeasureSeconds = 30,
    [ValidateSet('auto', 'ja', 'en')][string]$Language = 'auto',
    [string]$DataDir,
    [string]$VRChatDataDir,
    [string]$PrefsSubKey = 'Software\VRChat\VRChat'
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'VRChatOptimizer.psm1') -Force -DisableNameChecking
Initialize-Language -Language $Language

if (-not $DataDir) { $DataDir = Get-DefaultDataDir }
if (-not $VRChatDataDir) { $VRChatDataDir = Get-DefaultVRChatDataDir }

# "-Skip a,b" arrives as one string when started through powershell.exe -File.
$validSkip = @('Graphics', 'Fps', 'Avatars', 'Cache', 'Windows')
$skipList = @()
foreach ($s in $Skip) { foreach ($part in ([string]$s -split '[,;\s]+')) { if ($part) { $skipList += $part } } }
foreach ($s in $skipList) {
    if ($validSkip -notcontains $s) { Write-Host (Get-Msg 'invalid_skip' $s ($validSkip -join ', ')) -ForegroundColor Red; exit 1 }
}

function Write-Step {
    param([int]$N, [int]$Of, [string]$Text)
    Write-Host ''
    Write-Host ('[{0}/{1}] {2}' -f $N, $Of, $Text) -ForegroundColor Cyan
}

function Test-InteractiveInput {
    try { return (-not [Console]::IsInputRedirected) } catch { return $true }
}

function Read-Answer {
    # Always returns a single string. Without a keyboard (redirected / empty input) the answer
    # is '' so every question defaults to "no": nothing is ever applied without an explicit yes.
    param([string]$Prompt)
    if (-not (Test-InteractiveInput)) { return '' }
    $a = Read-Host $Prompt
    if ($null -eq $a) { return '' }
    return ([string]($a | Select-Object -First 1))
}

function Test-YesAnswer {
    param([string]$Answer)
    return [bool]([regex]::IsMatch([string]$Answer, '^\s*(y|yes)\s*$', 'IgnoreCase'))
}

function Wait-VRChatClosed {
    # Returns $true once VRChat is closed, $false if the user gave up (or cannot answer).
    while (Test-VRChatRunning) {
        if ($Yes -or -not (Test-InteractiveInput)) { Write-Host (Get-Msg 'vrchat_running_yes_error') -ForegroundColor Red; return $false }
        Write-Host (Get-Msg 'vrchat_running') -ForegroundColor Yellow
        $a = Read-Answer (Get-Msg 'vrchat_running_prompt')
        if ([regex]::IsMatch($a, '^\s*q', 'IgnoreCase')) { return $false }
    }
    return $true
}

function Invoke-LoadMeasurement {
    # Samples the GPU once a second while VRChat runs, then saves the result for the next scan.
    param([int]$Seconds)
    Write-Host ''
    Write-Host (Get-Msg 'measure_hint') -ForegroundColor Yellow
    $mode = Get-CurrentPlayModeHint
    $samples = New-Object System.Collections.Generic.List[object]
    for ($i = 1; $i -le $Seconds; $i++) {
        if (-not (Test-VRChatRunning)) { break }
        try {
            $s = Get-GpuLoadSample
            if ($s) { $samples.Add($s) }
        }
        catch {
            Write-Host ''
            Write-Host (Get-Msg 'measure_failed' $_.Exception.Message) -ForegroundColor Red
            return
        }
        Write-Host -NoNewline ("`r" + (Get-Msg 'measure_progress' $i $Seconds))
        Start-Sleep -Milliseconds 1000
    }
    Write-Host ''
    $gpuName = $null
    $gpus = @(Invoke-Safe -Context 'GPU' -Script { Get-GpuInfo } -Default @())
    if ($gpus.Count -gt 0) { $gpuName = $gpus[0].Name }
    $m = New-LoadMeasurement -Samples $samples.ToArray() -Mode $mode -GpuName $gpuName
    if (-not $m) { Write-Host (Get-Msg 'measure_too_short') -ForegroundColor Yellow; return }
    $null = Save-LoadMeasurement -Measurement $m -DataDir $DataDir
    Write-Host (Get-Msg 'measure_done' $m.GpuAvg $m.GpuP90 $m.VramPeakGB $m.Mode) -ForegroundColor Green
}

Write-Host '=================================================================' -ForegroundColor Magenta
Write-Host ('  VRChat Auto Optimizer {0}' -f (Get-OptimizerVersion)) -ForegroundColor Magenta
Write-Host ('  ' + (Get-Msg 'banner_sub'))
Write-Host '=================================================================' -ForegroundColor Magenta

try {
    # ------------------------------------------------------------------ restore
    if ($Restore) {
        Write-Host ''
        Write-Host (Get-Msg 'restore_title') -ForegroundColor Cyan
        $backups = @(Get-OptimizationBackups -DataDir $DataDir)
        if ($backups.Count -eq 0) { Write-Host (Get-Msg 'restore_none'); exit 0 }
        $target = $backups[0]
        if ($BackupId) {
            $target = $backups | Where-Object { $_.Name -eq $BackupId } | Select-Object -First 1
            if (-not $target) { Write-Host (Get-Msg 'restore_not_found' $BackupId) -ForegroundColor Red; exit 1 }
        }
        elseif (-not $Yes -and $backups.Count -gt 1) {
            for ($i = 0; $i -lt [Math]::Min(10, $backups.Count); $i++) { Write-Host ('  {0}) {1}' -f ($i + 1), $backups[$i].Name) }
            $sel = Read-Answer (Get-Msg 'restore_pick')
            if ([regex]::IsMatch($sel, '^\s*\d+\s*$') -and [int]$sel -ge 1 -and [int]$sel -le $backups.Count) { $target = $backups[[int]$sel - 1] }
        }
        Write-Host (Get-Msg 'restore_target' $target.Name)
        if (-not (Wait-VRChatClosed)) { Write-Host (Get-Msg 'cancelled'); exit 3 }
        if (-not $Yes) {
            if (-not (Test-YesAnswer (Read-Answer (Get-Msg 'restore_prompt')))) { Write-Host (Get-Msg 'cancelled'); exit 3 }
        }
        $res = @(Invoke-OptimizationRestore -BackupPath $target.FullName)
        foreach ($r in $res) {
            if ($r.Ok) { Write-Host ('  [OK] ' + $r.Label) -ForegroundColor Green } else { Write-Host ('  [NG] ' + $r.Label + ': ' + $r.Error) -ForegroundColor Red }
        }
        Write-Host ''
        Write-Host (Get-Msg 'restore_done') -ForegroundColor Green
        exit 0
    }

    # ------------------------------------------------------------------ scan
    # While VRChat runs we can check the spec-based ranks against the real load on this PC.
    # Without a keyboard the question is answered "no", so unattended runs behave as before.
    if (Test-VRChatRunning) {
        Write-Host ''
        $doMeasure = [bool]$Measure
        if (-not $doMeasure -and -not $Yes) { $doMeasure = Test-YesAnswer (Read-Answer (Get-Msg 'measure_prompt' $MeasureSeconds)) }
        if ($doMeasure) {
            Invoke-LoadMeasurement -Seconds $MeasureSeconds
            if (-not $ScanOnly) { Write-Host (Get-Msg 'measure_close') -ForegroundColor Yellow }
        }
        if (-not $ScanOnly) {
            if (-not (Wait-VRChatClosed)) { Write-Host (Get-Msg 'cancelled'); exit 2 }
        }
    }
    elseif ($Measure) { Write-Host (Get-Msg 'measure_needs_vrchat') -ForegroundColor Yellow }

    Write-Step 1 4 (Get-Msg 'step_scan')
    $scan = Invoke-SystemScan -PrefsSubKey $PrefsSubKey -VRChatDataDir $VRChatDataDir -RequestedMode $Mode -DataDir $DataDir
    Show-ScanSummary -Scan $scan

    Write-Step 2 4 (Get-Msg 'step_plan')
    $plan = New-OptimizationPlan -Scan $scan -Skip $skipList
    Show-Plan -Plan $plan
    $changes = @($plan.Items | Where-Object { $_.Status -eq 'Change' })

    if ($ScanOnly -or $changes.Count -eq 0) {
        Show-Recommendations -Plan $plan
        $report = Save-OptimizationReport -Scan $scan -Plan $plan -ApplyResult $null -DataDir $DataDir
        Write-Host ''
        if ($ScanOnly) { Write-Host (Get-Msg 'scanonly_done') -ForegroundColor Green } else { Write-Host (Get-Msg 'nothing_to_do') -ForegroundColor Green }
        Write-Host (Get-Msg 'report_saved' $report)
        exit 0
    }

    Write-Step 3 4 (Get-Msg 'step_confirm')
    if (-not $Yes) {
        if (-not (Test-YesAnswer (Read-Answer (Get-Msg 'prompt_apply' $changes.Count)))) { Write-Host (Get-Msg 'cancelled'); exit 3 }
    }
    if (-not (Wait-VRChatClosed)) { Write-Host (Get-Msg 'cancelled'); exit 2 }

    Write-Step 4 4 (Get-Msg 'step_apply')
    $result = Invoke-OptimizationApply -Plan $plan -DataDir $DataDir -PrefsSubKey $PrefsSubKey -VRChatDataDir $VRChatDataDir
    Show-ApplyResult -Result $result
    Show-Recommendations -Plan $plan

    if ($plan.LaunchOptions) {
        try { Set-Clipboard -Value $plan.LaunchOptions; Write-Host ('  ' + (Get-Msg 'launch_copied')) -ForegroundColor DarkGray } catch { }
    }

    $report = Save-OptimizationReport -Scan $scan -Plan $plan -ApplyResult $result -DataDir $DataDir
    $failed = @($result.Results | Where-Object { -not $_.Ok }).Count
    Write-Host ''
    if ($failed -eq 0) { Write-Host (Get-Msg 'applied_done') -ForegroundColor Green }
    else { Write-Host (Get-Msg 'applied_partial' $failed) -ForegroundColor Yellow }
    if ($result.Backup) { Write-Host (Get-Msg 'backup_saved' $result.Backup.Path) }
    Write-Host (Get-Msg 'report_saved' $report)
    Write-Host (Get-Msg 'restore_hint')
    if ($failed -gt 0) { exit 1 }
    exit 0
}
catch {
    Write-Host ''
    Write-Host ('ERROR: ' + $_.Exception.Message) -ForegroundColor Red
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    exit 1
}
