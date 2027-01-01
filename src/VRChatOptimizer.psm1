#Requires -Version 5.1
<#
    VRChat Auto Optimizer - core module.

    Scans the PC (hardware, display, VR runtimes, VRChat install and settings),
    builds an optimization plan, backs up everything it is about to touch,
    applies the plan, and can restore any backup.

    Everything stays on this PC: nothing is uploaded anywhere.
    Only user-level settings are changed (HKCU registry + VRChat's config.json),
    so administrator rights are never needed. VRChat game files are never modified.
#>
Set-StrictMode -Version 2.0

$script:Version = '1.0.0'
$script:ModuleRoot = $PSScriptRoot
$script:Text = $null
$script:Lang = 'en'
$script:ScanWarnings = New-Object System.Collections.Generic.List[string]
$script:DataCache = @{}

$script:VRChatAppId = '438100'
$script:SteamVRAppId = '250820'
$script:DefaultPrefsSubKey = 'Software\VRChat\VRChat'

# VRChat PlayerPrefs that the optimizer reads. Names are stored in the registry as
# "<key>_h<djb2-xor hash>"; see docs/SETTINGS.md for what each value means.
$script:PrefKeys = @(
    'VRC_ADVANCED_GRAPHICS_QUALITY',
    'UnityGraphicsQuality',
    'VRC_ADVANCED_GRAPHICS_ANTIALIASING',
    'SHADOW_QUALITY',
    'PIXEL_LIGHT_COUNT',
    'PARTICLE_PHYSICS_QUALITY',
    'LOD_QUALITY',
    'VRC_MIRROR_RESOLUTION',
    'VRC_LIMIT_PARTICLE_SYSTEMS',
    'FPS_LIMIT',
    'FPSType',
    'currentShowMaxNumberOfAvatarsEnabled',
    'avatarProxyShowMaxNumber',
    'avatarProxyAlwaysShowFriends',
    'VRC_AVATAR_PERFORMANCE_RATING_MINIMUM_TO_DISPLAY',
    'VRC_IMPOSTOR_WHEN_AVAILABLE',
    'Screenmanager Resolution Width',
    'Screenmanager Resolution Height'
)

#region ------------------------------------------------------------------ native helpers

$script:NativeSource = @'
using System;
using System.Runtime.InteropServices;

namespace VRChatAutoOptimizer
{
    // Raw access to HKCU values. Needed because Unity stores float PlayerPrefs as
    // REG_DWORD values that hold 8 bytes (a double), which .NET cannot write.
    public static class NativeRegistry
    {
        private static readonly IntPtr HKEY_CURRENT_USER = new IntPtr(unchecked((int)0x80000001));
        private const int KEY_QUERY_VALUE = 0x0001;
        private const int KEY_SET_VALUE = 0x0002;

        [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
        private static extern int RegOpenKeyEx(IntPtr hKey, string subKey, int options, int samDesired, out IntPtr phkResult);

        [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
        private static extern int RegQueryValueEx(IntPtr hKey, string valueName, IntPtr reserved, out int type, byte[] data, ref int dataSize);

        [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
        private static extern int RegSetValueEx(IntPtr hKey, string valueName, int reserved, int type, byte[] data, int dataSize);

        [DllImport("advapi32.dll")]
        private static extern int RegCloseKey(IntPtr hKey);

        public static byte[] GetRaw(string subKey, string valueName, out int type)
        {
            type = 0;
            IntPtr key;
            if (RegOpenKeyEx(HKEY_CURRENT_USER, subKey, 0, KEY_QUERY_VALUE, out key) != 0) return null;
            try
            {
                int size = 0;
                if (RegQueryValueEx(key, valueName, IntPtr.Zero, out type, null, ref size) != 0) return null;
                byte[] data = new byte[size];
                if (RegQueryValueEx(key, valueName, IntPtr.Zero, out type, data, ref size) != 0) return null;
                if (size != data.Length) Array.Resize(ref data, size);
                return data;
            }
            finally { RegCloseKey(key); }
        }

        public static void SetRaw(string subKey, string valueName, int type, byte[] data)
        {
            IntPtr key;
            int rc = RegOpenKeyEx(HKEY_CURRENT_USER, subKey, 0, KEY_SET_VALUE, out key);
            if (rc != 0) throw new System.ComponentModel.Win32Exception(rc);
            try
            {
                rc = RegSetValueEx(key, valueName, 0, type, data, data.Length);
                if (rc != 0) throw new System.ComponentModel.Win32Exception(rc);
            }
            finally { RegCloseKey(key); }
        }
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct DEVMODE
    {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
        public short dmSpecVersion;
        public short dmDriverVersion;
        public short dmSize;
        public short dmDriverExtra;
        public int dmFields;
        public int dmPositionX;
        public int dmPositionY;
        public int dmDisplayOrientation;
        public int dmDisplayFixedOutput;
        public short dmColor;
        public short dmDuplex;
        public short dmYResolution;
        public short dmTTOption;
        public short dmCollate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
        public short dmLogPixels;
        public int dmBitsPerPel;
        public int dmPelsWidth;
        public int dmPelsHeight;
        public int dmDisplayFlags;
        public int dmDisplayFrequency;
        public int dmICMMethod;
        public int dmICMIntent;
        public int dmMediaType;
        public int dmDitherType;
        public int dmReserved1;
        public int dmReserved2;
        public int dmPanningWidth;
        public int dmPanningHeight;
    }

    public class DisplayMode
    {
        public int Width;
        public int Height;
        public int Frequency;
    }

    public static class NativeDisplay
    {
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern bool EnumDisplaySettings(string deviceName, int modeNum, ref DEVMODE devMode);

        private static DEVMODE NewMode()
        {
            DEVMODE dm = new DEVMODE();
            dm.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
            return dm;
        }

        // Current mode of the primary display.
        public static DisplayMode GetCurrent()
        {
            DEVMODE dm = NewMode();
            if (!EnumDisplaySettings(null, -1, ref dm)) return null;
            DisplayMode m = new DisplayMode();
            m.Width = dm.dmPelsWidth;
            m.Height = dm.dmPelsHeight;
            m.Frequency = dm.dmDisplayFrequency;
            return m;
        }

        // Highest refresh rate the primary display supports at the given resolution.
        public static int GetMaxFrequency(int width, int height)
        {
            int max = 0;
            DEVMODE dm = NewMode();
            for (int i = 0; i < 10000 && EnumDisplaySettings(null, i, ref dm); i++)
            {
                if (dm.dmPelsWidth == width && dm.dmPelsHeight == height && dm.dmDisplayFrequency > max)
                    max = dm.dmDisplayFrequency;
            }
            return max;
        }
    }
}
'@

function Initialize-Native {
    if (-not ('VRChatAutoOptimizer.NativeRegistry' -as [type])) {
        Add-Type -TypeDefinition $script:NativeSource -Language CSharp
    }
}

#endregion
#region ------------------------------------------------------------------ small utilities

function Get-Prop {
    # StrictMode-safe property / key lookup.
    param($Object, [string]$Name, $Default = $null)
    if ($null -eq $Object) { return $Default }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $Default
    }
    $p = $Object.PSObject.Properties[$Name]
    if ($null -eq $p) { return $Default }
    return $p.Value
}

function Get-OptimizerVersion { return $script:Version }

function Get-DataFile {
    param([Parameter(Mandatory = $true)][string]$Name)
    if (-not $script:DataCache.ContainsKey($Name)) {
        $path = Join-Path $script:ModuleRoot (Join-Path 'data' $Name)
        $script:DataCache[$Name] = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    return $script:DataCache[$Name]
}

function Invoke-Safe {
    # Runs one scan step; a failure is recorded as a warning instead of aborting the scan.
    param([scriptblock]$Script, $Default = $null, [string]$Context = '')
    try { return (& $Script) }
    catch {
        $script:ScanWarnings.Add(('{0}: {1}' -f $Context, $_.Exception.Message)) | Out-Null
        return $Default
    }
}

function Get-RegValue {
    param([string]$Path, [string]$Name)
    try {
        $k = Get-Item -LiteralPath $Path -ErrorAction Stop
        return $k.GetValue($Name, $null)
    }
    catch { return $null }
}

function Write-Utf8File {
    # UTF-8 without BOM (VRChat's config.json parser and git both prefer it).
    param([string]$Path, [string]$Text)
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}

function Get-DefaultDataDir {
    return (Join-Path $env:LOCALAPPDATA 'VRChatAutoOptimizer')
}

function Get-DefaultVRChatDataDir {
    $localLow = Join-Path (Split-Path -Parent $env:LOCALAPPDATA) 'LocalLow'
    return (Join-Path $localLow 'VRChat\VRChat')
}

function Test-VRChatRunning {
    return (@(Get-Process -Name 'VRChat' -ErrorAction SilentlyContinue).Count -gt 0)
}

#endregion
#region ------------------------------------------------------------------ localization

function Initialize-Language {
    param([string]$Language = 'auto')
    if ($Language -eq 'auto' -or -not $Language) {
        $Language = 'en'
        if ((Get-UICulture).Name -like 'ja*' -or (Get-Culture).Name -like 'ja*') { $Language = 'ja' }
    }
    $path = Join-Path $script:ModuleRoot ('lang\{0}.json' -f $Language)
    if (-not (Test-Path -LiteralPath $path)) {
        $Language = 'en'
        $path = Join-Path $script:ModuleRoot 'lang\en.json'
    }
    $script:Text = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
    $script:Lang = $Language
}

function Get-Msg {
    # Get-Msg <id> [format args...] -> localized, formatted string.
    param([string]$Id)
    if ($null -eq $script:Text) { Initialize-Language }
    $fmt = Get-Prop $script:Text $Id $Id
    if ($args.Count -gt 0) { return ($fmt -f $args) }
    return $fmt
}

#endregion
#region ------------------------------------------------------------------ Unity PlayerPrefs

function Get-UnityPrefsHash {
    # Unity's PlayerPrefs registry suffix: djb2 variant (hash * 33 XOR byte), 32-bit.
    param([Parameter(Mandatory = $true)][string]$Key)
    [uint64]$h = 5381
    $mask = [uint64]4294967295
    foreach ($b in [System.Text.Encoding]::UTF8.GetBytes($Key)) {
        $h = (($h * [uint64]33) -band $mask) -bxor [uint64]$b
    }
    return [uint32]$h
}

function Get-UnityPrefValueName {
    param([Parameter(Mandatory = $true)][string]$Key)
    return ('{0}_h{1}' -f $Key, (Get-UnityPrefsHash -Key $Key))
}

function ConvertFrom-UnityPrefBytes {
    param([int]$Type, [byte[]]$Bytes)
    if ($Type -eq 4 -and $Bytes.Length -eq 4) { return [pscustomobject]@{ Kind = 'Int'; Value = [BitConverter]::ToInt32($Bytes, 0) } }
    if ($Type -eq 4 -and $Bytes.Length -eq 8) { return [pscustomobject]@{ Kind = 'Float'; Value = [BitConverter]::ToDouble($Bytes, 0) } }
    if ($Type -eq 3) {
        $s = [System.Text.Encoding]::UTF8.GetString($Bytes).TrimEnd([char]0)
        return [pscustomobject]@{ Kind = 'String'; Value = $s }
    }
    return [pscustomobject]@{ Kind = 'Unknown'; Value = $null }
}

function ConvertTo-UnityPrefBytes {
    param([Parameter(Mandatory = $true)][string]$Kind, $Value)
    switch ($Kind) {
        'Int' { return , ([BitConverter]::GetBytes([int]$Value)) }
        'Float' { return , ([BitConverter]::GetBytes([double]$Value)) }
        'String' {
            $b = [System.Text.Encoding]::UTF8.GetBytes([string]$Value)
            return , ([byte[]]($b + [byte]0))
        }
        default { throw ('Unsupported PlayerPrefs kind: {0}' -f $Kind) }
    }
}

function Read-UnityPref {
    param([Parameter(Mandatory = $true)][string]$SubKey, [Parameter(Mandatory = $true)][string]$Key)
    Initialize-Native
    $name = Get-UnityPrefValueName -Key $Key
    $type = 0
    $bytes = [VRChatAutoOptimizer.NativeRegistry]::GetRaw($SubKey, $name, [ref]$type)
    $r = [ordered]@{ Key = $Key; Name = $name; Exists = $false; Type = 0; Bytes = $null; Kind = 'None'; Value = $null }
    if ($null -ne $bytes) {
        $d = ConvertFrom-UnityPrefBytes -Type $type -Bytes $bytes
        $r.Exists = $true
        $r.Type = $type
        $r.Bytes = $bytes
        $r.Kind = $d.Kind
        $r.Value = $d.Value
    }
    return [pscustomobject]$r
}

function Write-UnityPref {
    # Writes a value with the same storage kind Unity uses (Int / Float / String).
    param(
        [Parameter(Mandatory = $true)][string]$SubKey,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Kind,
        $Value
    )
    Initialize-Native
    $type = 4
    if ($Kind -eq 'String') { $type = 3 }
    [byte[]]$data = ConvertTo-UnityPrefBytes -Kind $Kind -Value $Value
    [VRChatAutoOptimizer.NativeRegistry]::SetRaw($SubKey, $Name, $type, $data)
}

function Write-RawRegistryValue {
    param([string]$SubKey, [string]$Name, [int]$Type, [byte[]]$Bytes)
    Initialize-Native
    [VRChatAutoOptimizer.NativeRegistry]::SetRaw($SubKey, $Name, $Type, $Bytes)
}

function Read-VRChatPrefs {
    param([Parameter(Mandatory = $true)][string]$SubKey)
    $h = @{}
    foreach ($k in $script:PrefKeys) { $h[$k] = Read-UnityPref -SubKey $SubKey -Key $k }
    return $h
}

#endregion
#region ------------------------------------------------------------------ hardware classification (pure)

function Get-TierFromScore {
    param([double]$Score, $Thresholds)
    foreach ($t in 4, 3, 2, 1) {
        if ($Score -ge [double](Get-Prop $Thresholds ([string]$t) 999)) { return $t }
    }
    return 0
}

function Get-GpuScore {
    param([Parameter(Mandatory = $true)][string]$Name, [double]$VramGB = 0, $Table)
    if (-not $Table) { $Table = Get-DataFile 'gpus.json' }
    $score = $null
    $integrated = $false
    foreach ($g in $Table.gpus) {
        if ($Name -match $g.match) {
            $score = [double]$g.score
            $integrated = [bool](Get-Prop $g 'integrated' $false)
            break
        }
    }
    $known = ($null -ne $score)
    if (-not $known) {
        if ($Name -match $Table.integratedHint) { $integrated = $true; $score = 4 }
        elseif ($VramGB -ge 16) { $score = 45 }
        elseif ($VramGB -ge 12) { $score = 35 }
        elseif ($VramGB -ge 8) { $score = 26 }
        elseif ($VramGB -ge 6) { $score = 18 }
        else { $score = 8 }
    }
    $laptop = (-not $integrated) -and ($Name -match 'Laptop|Max-Q|Mobile')
    if ($laptop) { $score = $score * [double]$Table.laptopMultiplier }
    return [pscustomobject]@{
        Score      = [math]::Round($score, 1)
        Tier       = (Get-TierFromScore -Score $score -Thresholds $Table.thresholds)
        Known      = $known
        Integrated = $integrated
        Laptop     = $laptop
    }
}

function Get-CpuTier {
    # 1..4. VRChat is very main-thread bound, so cache size / IPC matter most (X3D = best).
    param([string]$Name, [int]$Threads = 0)
    $n = [string]$Name
    $tier = 0
    # Laptop suffixes (HX laptop chips are desktop-class, so they are not penalized;
    # Intel G1/G4/G7 are laptop chips, AMD "5600G" without a digit is a desktop APU).
    $mobile = $n -match '\d{3,5}(U|H|HS|HK|P|G\d)\b'
    if ($n -match 'X3D') {
        $tier = 4
    }
    elseif ($n -match 'Ultra\s*([579])') {
        $cls = [int]$Matches[1]
        if ($cls -ge 7) { $tier = 4 } else { $tier = 3 }
    }
    elseif ($n -match 'i([3579])-(\d{4,5})') {
        $cls = [int]$Matches[1]
        $num = $Matches[2]
        # i7-10700K / i5-14400F (5 digits) and laptop i5-1035G1 / i5-1235U (4 digits starting with 1)
        # carry a two-digit generation; i7-8700K / i5-8250U carry a one-digit one.
        if ($num.Length -eq 5 -or ($num.Length -eq 4 -and $num.StartsWith('1'))) { $gen = [int]$num.Substring(0, 2) }
        else { $gen = [int]$num.Substring(0, 1) }
        if ($gen -ge 12) { $map = @{ 3 = 2; 5 = 3; 7 = 4; 9 = 4 } }
        elseif ($gen -ge 10) { $map = @{ 3 = 1; 5 = 2; 7 = 3; 9 = 3 } }
        elseif ($gen -ge 8) { $map = @{ 3 = 1; 5 = 1; 7 = 2; 9 = 2 } }
        else { $map = @{ 3 = 1; 5 = 1; 7 = 1; 9 = 1 } }
        $tier = $map[$cls]
    }
    elseif ($n -match 'Ryzen\s+AI') {
        $tier = 3
    }
    elseif ($n -match 'Ryzen\s+(?:Threadripper\s+)?(?:PRO\s+)?(\d)?\s*(?:PRO\s+)?(\d)(\d{3})') {
        $cls = 0
        if ($Matches[1]) { $cls = [int]$Matches[1] }
        $series = [int]$Matches[2]
        if ($series -ge 7) { if ($cls -ge 7) { $tier = 4 } elseif ($cls -eq 5) { $tier = 3 } else { $tier = 2 } }
        elseif ($series -ge 5) { if ($cls -ge 5) { $tier = 3 } else { $tier = 2 } }
        elseif ($series -ge 3) { if ($cls -ge 5) { $tier = 2 } else { $tier = 1 } }
        else { $tier = 1 }
    }
    if ($tier -eq 0) {
        if ($Threads -ge 16) { $tier = 3 } elseif ($Threads -ge 8) { $tier = 2 } else { $tier = 1 }
    }
    elseif ($mobile) {
        $tier = [Math]::Max(1, $tier - 1)
    }
    return $tier
}

function Get-VramTierCap {
    param([double]$VramGB)
    if ($VramGB -le 0) { return 4 }
    if ($VramGB -lt 4.5) { return 1 }
    if ($VramGB -lt 6.5) { return 2 }
    if ($VramGB -lt 8.5) { return 3 }
    return 4
}

function Get-EffectiveTiers {
    # MeasureAdjust (-1 / 0 / +1) comes from a real load measurement on this PC. Going up is
    # limited to the hardware rank without the VR step, so a measurement never unlocks more
    # than the GPU and its VRAM can do on paper.
    param([int]$GpuTier, [double]$VramGB, [int]$CpuTier, [double]$RamGB, [string]$Mode, [int]$MeasureAdjust = 0)
    $hw = [Math]::Min($GpuTier, (Get-VramTierCap -VramGB $VramGB))
    $g = $hw
    $c = $CpuTier
    if ($RamGB -gt 0 -and $RamGB -lt 12) { $c = [Math]::Min($c, 1) }
    elseif ($RamGB -gt 0 -and $RamGB -lt 24) { $c = [Math]::Min($c, 2) }
    if ($Mode -eq 'VR') { $g = $g - 1; $c = $c - 1 }
    $before = [Math]::Max(0, [Math]::Min(4, $g))
    if ($MeasureAdjust -lt 0) { $g = $g - 1 }
    elseif ($MeasureAdjust -gt 0) { $g = [Math]::Min($hw, $g + 1) }
    $g = [Math]::Max(0, [Math]::Min(4, $g))
    return [pscustomobject]@{
        GpuTier       = $GpuTier
        CpuTier       = $CpuTier
        Graphics      = $g
        Avatars       = [Math]::Max(0, [Math]::Min(4, $c))
        MeasureAdjust = ($g - $before)
    }
}

function Resolve-PlayMode {
    param([string]$Requested = 'Auto', $VR, $Log)
    if ($Requested -eq 'Desktop' -or $Requested -eq 'VR') {
        return [pscustomobject]@{ Mode = $Requested; Reason = 'requested' }
    }
    if ($null -ne $Log) {
        if ([bool](Get-Prop $Log 'VRSession' $false)) { return [pscustomobject]@{ Mode = 'VR'; Reason = 'log' } }
        return [pscustomobject]@{ Mode = 'Desktop'; Reason = 'log' }
    }
    if ([bool](Get-Prop $VR 'SteamVRInstalled' $false) -and ([bool](Get-Prop $VR 'MetaRuntime' $false) -or [bool](Get-Prop $VR 'VirtualDesktop' $false))) {
        return [pscustomobject]@{ Mode = 'VR'; Reason = 'runtime' }
    }
    return [pscustomobject]@{ Mode = 'Desktop'; Reason = 'default' }
}

#endregion
#region ------------------------------------------------------------------ load measurement
# Ranks come from specs; a measurement checks them against reality. While VRChat runs, the
# GPU's 3D load and dedicated VRAM use are sampled through the WMI classes behind Windows'
# "GPU Engine" / "GPU Adapter Memory" counters (any GPU vendor, any Windows language).

$script:MeasurementFile = 'measurement.json'
$script:MeasurementMaxAgeDays = 14

function Get-AdapterLuid {
    param([string]$InstanceName)
    $m = [regex]::Match([string]$InstanceName, 'luid_0x[0-9a-fA-F]+_0x[0-9a-fA-F]+')
    if ($m.Success) { return $m.Value.ToLowerInvariant() }
    return $null
}

function Get-GpuLoadSample {
    # One sample of the adapter with the most VRAM in use (the one VRChat renders on).
    $eng = @(Get-CimInstance -ClassName Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine -ErrorAction Stop |
            Where-Object { $_.Name -match 'engtype_3D' })
    $mem = @(Get-CimInstance -ClassName Win32_PerfFormattedData_GPUPerformanceCounters_GPUAdapterMemory -ErrorAction Stop)
    $util = @{}
    foreach ($e in $eng) {
        $k = Get-AdapterLuid $e.Name
        if (-not $k) { continue }
        if (-not $util.ContainsKey($k)) { $util[$k] = 0.0 }
        $util[$k] += [double]$e.UtilizationPercentage
    }
    $best = $null; $bestBytes = -1.0
    foreach ($m in $mem) {
        $k = Get-AdapterLuid $m.Name
        if ($k -and [double]$m.DedicatedUsage -gt $bestBytes) { $best = $k; $bestBytes = [double]$m.DedicatedUsage }
    }
    if (-not $best) { return $null }
    $u = 0.0
    if ($util.ContainsKey($best)) { $u = [Math]::Min(100.0, $util[$best]) }
    return [pscustomobject]@{ GpuPercent = $u; VramGB = [Math]::Round($bestBytes / 1GB, 2) }
}

function Get-CurrentPlayModeHint {
    # While VRChat runs, a running SteamVR / Oculus server means a VR session.
    $vr = @(Get-Process -Name 'vrserver', 'OVRServer_x64' -ErrorAction SilentlyContinue).Count -gt 0
    if ($vr) { return 'VR' }
    return 'Desktop'
}

function New-LoadMeasurement {
    param([object[]]$Samples, [string]$Mode, [string]$GpuName, [datetime]$Time = (Get-Date))
    $s = @($Samples | Where-Object { $null -ne $_ })
    if ($s.Count -lt 5) { return $null }
    $g = @($s | ForEach-Object { [double]$_.GpuPercent } | Sort-Object)
    $p90 = $g[[Math]::Min($g.Count - 1, [int][Math]::Floor($g.Count * 0.9))]
    return [pscustomobject]@{
        Time       = $Time.ToString('yyyy-MM-dd HH:mm')
        Mode       = $Mode
        GpuName    = $GpuName
        Samples    = $s.Count
        GpuAvg     = [Math]::Round((($g | Measure-Object -Average).Average), 0)
        GpuP90     = [Math]::Round($p90, 0)
        VramPeakGB = [Math]::Round((($s | ForEach-Object { [double]$_.VramGB } | Measure-Object -Maximum).Maximum), 1)
    }
}

function Save-LoadMeasurement {
    param($Measurement, [string]$DataDir)
    if (-not (Test-Path -LiteralPath $DataDir)) { New-Item -ItemType Directory -Path $DataDir -Force | Out-Null }
    $path = Join-Path $DataDir $script:MeasurementFile
    Write-Utf8File -Path $path -Text ($Measurement | ConvertTo-Json -Depth 3)
    return $path
}

function Get-LoadMeasurement {
    param([string]$DataDir)
    if (-not $DataDir) { return $null }
    $path = Join-Path $DataDir $script:MeasurementFile
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $m = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
    $t = [datetime]::ParseExact([string]$m.Time, 'yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture)
    if (((Get-Date) - $t).TotalDays -gt $script:MeasurementMaxAgeDays) { return $null }
    return $m
}

function Get-MeasuredAdjustment {
    # -1 when the PC was overloaded, +1 when it had clear headroom, 0 otherwise.
    # Reason: heavy | light | ok | idle (GPU barely used: headset asleep, menus) | mode | gpu | none
    param($Measurement, [string]$Mode, [string]$GpuName, [double]$VramTotalGB)
    $r = { param($a, $why) [pscustomobject]@{ Adjust = $a; Reason = $why } }
    if ($null -eq $Measurement) { return (& $r 0 'none') }
    if ([string]$Measurement.Mode -ne $Mode) { return (& $r 0 'mode') }
    if ($GpuName -and $Measurement.GpuName -and [string]$Measurement.GpuName -ne $GpuName) { return (& $r 0 'gpu') }
    $ratio = 0.0
    if ($VramTotalGB -gt 0) { $ratio = [double]$Measurement.VramPeakGB / $VramTotalGB }
    if ([double]$Measurement.GpuP90 -ge 95 -or $ratio -ge 0.92) { return (& $r -1 'heavy') }
    if ([double]$Measurement.GpuAvg -lt 20) { return (& $r 0 'idle') }
    if ([double]$Measurement.GpuP90 -le 65 -and $ratio -le 0.75) { return (& $r 1 'light') }
    return (& $r 0 'ok')
}

#endregion
#region ------------------------------------------------------------------ system scan

function Get-OsInfo {
    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    return [pscustomobject]@{ Caption = ([string]$os.Caption).Trim(); Version = [string]$os.Version; Build = [int]$os.BuildNumber }
}

function Get-CpuInfo {
    $cpus = @(Get-CimInstance -ClassName Win32_Processor)
    $name = (([string]$cpus[0].Name) -replace '\s+', ' ').Trim()
    $cores = 0; $threads = 0
    foreach ($c in $cpus) { $cores += [int]$c.NumberOfCores; $threads += [int]$c.NumberOfLogicalProcessors }
    return [pscustomobject]@{
        Name    = $name
        Cores   = $cores
        Threads = $threads
        Tier    = (Get-CpuTier -Name $name -Threads $threads)
    }
}

function Get-MemoryInfo {
    $cs = Get-CimInstance -ClassName Win32_ComputerSystem
    $mods = @(Get-CimInstance -ClassName Win32_PhysicalMemory -ErrorAction SilentlyContinue)
    $speed = 0; $type = 0
    foreach ($m in $mods) {
        $s = [int](Get-Prop $m 'ConfiguredClockSpeed' 0)
        if ($s -gt $speed) { $speed = $s }
        $t = [int](Get-Prop $m 'SMBIOSMemoryType' 0)
        if ($t -gt 0) { $type = $t }
    }
    $typeName = ''
    switch ($type) { 24 { $typeName = 'DDR3' } 26 { $typeName = 'DDR4' } 30 { $typeName = 'LPDDR4' } 34 { $typeName = 'DDR5' } 35 { $typeName = 'LPDDR5' } }
    return [pscustomobject]@{
        TotalGB  = [math]::Round(([double]$cs.TotalPhysicalMemory) / 1GB, 1)
        Modules  = $mods.Count
        SpeedMTs = $speed
        Type     = $typeName
    }
}

function Get-GpuVramMap {
    # Win32_VideoController.AdapterRAM is capped at 4 GB; the driver's registry entry is exact.
    $map = @{}
    $root = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
    foreach ($k in @(Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue)) {
        if ($k.PSChildName -notmatch '^\d{4}$') { continue }
        try { $key = Get-Item -LiteralPath $k.PSPath -ErrorAction Stop } catch { continue }
        $desc = $key.GetValue('DriverDesc', $null)
        if (-not $desc) { continue }
        $bytes = [double]0
        $qw = $key.GetValue('HardwareInformation.qwMemorySize', $null)
        if ($qw -is [byte[]] -and $qw.Length -ge 8) { $bytes = [double][BitConverter]::ToUInt64($qw, 0) }
        elseif ($null -ne $qw) { $bytes = [double]$qw }
        if ($bytes -le 0) {
            $ms = $key.GetValue('HardwareInformation.MemorySize', $null)
            if ($ms -is [byte[]] -and $ms.Length -ge 4) { $bytes = [double][BitConverter]::ToUInt32($ms, 0) }
            elseif ($null -ne $ms) { $bytes = [double]$ms }
        }
        if ($bytes -gt 0 -and (-not $map.ContainsKey($desc) -or $map[$desc] -lt $bytes)) { $map[$desc] = $bytes }
    }
    return $map
}

function Get-GpuInfo {
    param($Table)
    if (-not $Table) { $Table = Get-DataFile 'gpus.json' }
    $vram = Invoke-Safe -Context 'GPU memory' -Default @{} -Script { Get-GpuVramMap }
    $list = New-Object System.Collections.Generic.List[object]
    foreach ($vc in @(Get-CimInstance -ClassName Win32_VideoController)) {
        $name = ([string]$vc.Name).Trim()
        if (-not $name -or $name -match $Table.ignore) { continue }
        $bytes = [double]0
        if ($vram.ContainsKey($name)) { $bytes = $vram[$name] }
        elseif ($vc.AdapterRAM) { $bytes = [double][uint32]$vc.AdapterRAM }
        $vramGB = [math]::Round($bytes / 1GB, 1)
        $s = Get-GpuScore -Name $name -VramGB $vramGB -Table $Table
        $vendor = 'Other'
        if ($name -match 'NVIDIA|GeForce|Quadro|RTX') { $vendor = 'NVIDIA' }
        elseif ($name -match 'AMD|Radeon') { $vendor = 'AMD' }
        elseif ($name -match 'Intel|Arc') { $vendor = 'Intel' }
        $driverDate = $null
        if ($vc.DriverDate) { $driverDate = [datetime]$vc.DriverDate }
        $list.Add([pscustomobject]@{
                Name          = $name
                Vendor        = $vendor
                VramGB        = $vramGB
                DriverVersion = [string]$vc.DriverVersion
                DriverDate    = $driverDate
                Score         = $s.Score
                Tier          = $s.Tier
                Known         = $s.Known
                Integrated    = $s.Integrated
                Laptop        = $s.Laptop
            })
    }
    return , ($list.ToArray() | Sort-Object -Property Score -Descending)
}

function Get-DisplayInfo {
    Initialize-Native
    $cur = [VRChatAutoOptimizer.NativeDisplay]::GetCurrent()
    if ($null -eq $cur) { return $null }
    $max = [VRChatAutoOptimizer.NativeDisplay]::GetMaxFrequency($cur.Width, $cur.Height)
    return [pscustomobject]@{
        Width        = $cur.Width
        Height       = $cur.Height
        RefreshHz    = $cur.Frequency
        MaxRefreshHz = [Math]::Max($max, $cur.Frequency)
    }
}

function Get-PowerInfo {
    $batteries = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue)
    $onBattery = $false
    if ($batteries.Count -gt 0) { $onBattery = ([int]$batteries[0].BatteryStatus -eq 1) }
    $guid = $null
    $out = (& powercfg.exe /getactivescheme 2>$null) -join ' '
    if ($out -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})') { $guid = $Matches[1].ToLowerInvariant() }
    $kind = 'Custom'
    switch ($guid) {
        '381b4222-f694-41f0-9685-ff5bb260df2e' { $kind = 'Balanced' }
        '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c' { $kind = 'HighPerformance' }
        'a1841308-3541-4fab-bc81-f71556f20b4a' { $kind = 'PowerSaver' }
        'e9a42b02-d5df-448d-aa00-03f14749eb61' { $kind = 'Ultimate' }
    }
    return [pscustomobject]@{
        HasBattery = ($batteries.Count -gt 0)
        OnBattery  = $onBattery
        SchemeGuid = $guid
        SchemeKind = $kind
    }
}

function Get-SteamInfo {
    $steamPath = Get-RegValue 'HKCU:\Software\Valve\Steam' 'SteamPath'
    if (-not $steamPath) { $steamPath = Get-RegValue 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam' 'InstallPath' }
    if ($steamPath) { $steamPath = ([string]$steamPath) -replace '/', '\' }
    $libs = @()
    if ($steamPath -and (Test-Path -LiteralPath $steamPath)) {
        $libs += $steamPath
        $vdf = Join-Path $steamPath 'steamapps\libraryfolders.vdf'
        if (Test-Path -LiteralPath $vdf) {
            $text = Get-Content -LiteralPath $vdf -Raw -Encoding UTF8
            foreach ($m in [regex]::Matches($text, '"path"\s+"([^"]+)"')) {
                $libs += ($m.Groups[1].Value -replace '\\\\', '\')
            }
        }
    }
    $libs = @($libs | ForEach-Object { $_.TrimEnd('\') } | Sort-Object -Unique)
    $vrchatExe = $null
    $steamVR = $false
    foreach ($lib in $libs) {
        $exe = Join-Path $lib 'steamapps\common\VRChat\VRChat.exe'
        if (-not $vrchatExe -and (Test-Path -LiteralPath $exe)) { $vrchatExe = $exe }
        if (Test-Path -LiteralPath (Join-Path $lib ('steamapps\appmanifest_{0}.acf' -f $script:SteamVRAppId))) { $steamVR = $true }
    }
    return [pscustomobject]@{
        Installed        = [bool]$steamPath
        Path             = $steamPath
        Libraries        = $libs
        VRChatExe        = $vrchatExe
        SteamVRInstalled = $steamVR
    }
}

function Get-VRChatLogInfo {
    param([string]$DataDir)
    $file = Get-ChildItem -LiteralPath $DataDir -Filter 'output_log_*.txt' -ErrorAction SilentlyContinue |
        Sort-Object -Property LastWriteTime -Descending | Select-Object -First 1
    if (-not $file) { return $null }
    $lines = @(Get-Content -LiteralPath $file.FullName -TotalCount 800 -Encoding UTF8 -ErrorAction Stop)
    $info = [ordered]@{
        File = $file.Name; Time = $file.LastWriteTime; Build = $null; HmdModel = $null; TrackingSystem = $null
        XRDevice = $null; OpenVRControllers = $false; GraphicsMemoryMB = $null
        Quality = $null; Antialiasing = $null; MirrorResolution = $null; VRSession = $false
    }
    foreach ($l in $lines) {
        if ($l -match 'VRChat Build:\s*(.+)$') { $info.Build = $Matches[1].Trim() }
        elseif ($l -match 'STEAMVR HMD Model:\s*(.+)$') { $info.HmdModel = $Matches[1].Trim() }
        elseif ($l -match 'STEAMVR Tracking System:\s*(.+)$') { $info.TrackingSystem = $Matches[1].Trim() }
        elseif ($l -match '^\s*XR Device:\s*(.+)$') { $info.XRDevice = $Matches[1].Trim() }
        elseif ($l -match 'Connected controller: \(OpenVR') { $info.OpenVRControllers = $true }
        elseif ($l -match 'Graphics Memory Size:\s*(\d+)\s*MB') { $info.GraphicsMemoryMB = [int]$Matches[1] }
        elseif ($l -match '^\s*Quality:\s*(.+)$') { $info.Quality = $Matches[1].Trim() }
        elseif ($l -match '^\s*Antialiasing:\s*(.+)$') { $info.Antialiasing = $Matches[1].Trim() }
        elseif ($l -match '^\s*Mirror resolution:\s*(.+)$') { $info.MirrorResolution = $Matches[1].Trim() }
    }
    $xr = [string]$info.XRDevice
    $info.VRSession = [bool]($info.HmdModel -or $info.OpenVRControllers -or ($xr -and $xr -ne 'None'))
    return [pscustomobject]$info
}

function Get-VRChatInfo {
    param([string]$DataDir, [string]$PrefsSubKey, $Steam)
    $exe = Get-Prop $Steam 'VRChatExe'
    $store = $null
    if ($exe) { $store = 'Steam' }
    else {
        $meta = Join-Path $env:ProgramFiles 'Oculus\Software\Software\vrchat-vrchat\VRChat.exe'
        if (Test-Path -LiteralPath $meta) { $exe = $meta; $store = 'Meta' }
    }
    $configPath = Join-Path $DataDir 'config.json'
    $configExists = Test-Path -LiteralPath $configPath
    $config = $null; $configValid = $true; $configError = $null
    if ($configExists) {
        try {
            $raw = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8
            if ($raw -and $raw.Trim()) { $config = $raw | ConvertFrom-Json -ErrorAction Stop }
        }
        catch { $configValid = $false; $configError = $_.Exception.Message }
    }
    $prefsPath = 'HKCU:\' + $PrefsSubKey
    $prefsExist = Test-Path -LiteralPath $prefsPath
    $prefCount = 0
    if ($prefsExist) { $prefCount = (Get-Item -LiteralPath $prefsPath).ValueCount }
    $log = Invoke-Safe -Context 'VRChat log' -Script { Get-VRChatLogInfo -DataDir $DataDir }
    $cacheDir = $DataDir
    $cd = Get-Prop $config 'cache_directory'
    if ($cd) { $cacheDir = [string]$cd }
    return [pscustomobject]@{
        Installed    = ([bool]$exe -or $prefsExist)
        Exe          = $exe
        Store        = $store
        DataDir      = $DataDir
        ConfigPath   = $configPath
        ConfigExists = $configExists
        ConfigValid  = $configValid
        ConfigError  = $configError
        Config       = $config
        PrefsExist   = $prefsExist
        PrefCount    = $prefCount
        Running      = (Test-VRChatRunning)
        Log          = $log
        CacheDir     = $cacheDir
    }
}

function Get-SteamVRVideoSettings {
    # SteamVR > Settings > Video > Render Resolution. A manual value is stored as a
    # pixel-count multiplier (1.5 = 150 %); without the override SteamVR picks it itself
    # and any stored scale is stale.
    param([string]$SteamPath)
    if (-not $SteamPath) { return $null }
    $file = Join-Path $SteamPath 'config\steamvr.vrsettings'
    if (-not (Test-Path -LiteralPath $file)) { return $null }
    $j = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
    $s = Get-Prop $j 'steamvr'
    $manual = [bool](Get-Prop $s 'supersampleManualOverride' $false)
    $scale = $null
    $raw = Get-Prop $s 'supersampleScale'
    if ($manual -and $null -ne $raw) { $scale = [double]$raw }
    return [pscustomobject]@{ Manual = $manual; Scale = $scale }
}

function Test-SteamVRResolutionRaised {
    # True when the user raised SteamVR's render resolution by hand (120 % or more).
    param($VR)
    $scale = Get-Prop $VR 'SteamVRResolutionScale'
    return ([bool](Get-Prop $VR 'SteamVRResolutionManual' $false) -and $null -ne $scale -and [double]$scale -ge 1.2)
}

function Get-VRInfo {
    param($Log, $Steam)
    $video = $null
    try { $video = Get-SteamVRVideoSettings -SteamPath ([string](Get-Prop $Steam 'Path')) }
    catch { $video = $null }
    $openvr = $null
    $vrpath = Join-Path $env:LOCALAPPDATA 'openvr\openvrpaths.vrpath'
    if (Test-Path -LiteralPath $vrpath) {
        try {
            $j = Get-Content -LiteralPath $vrpath -Raw -Encoding UTF8 | ConvertFrom-Json
            $rt = @(Get-Prop $j 'runtime' @())
            if ($rt.Count -gt 0) { $openvr = [string]$rt[0] }
        }
        catch { $openvr = $null }
    }
    $meta = (Test-Path -LiteralPath 'HKLM:\SOFTWARE\WOW6432Node\Oculus VR, LLC\Oculus') -or
        ($null -ne (Get-Service -Name 'OVRService' -ErrorAction SilentlyContinue))
    $vd = (Test-Path -LiteralPath (Join-Path $env:ProgramFiles 'Virtual Desktop Streamer')) -or
        (@(Get-Process -Name 'VirtualDesktop.Streamer' -ErrorAction SilentlyContinue).Count -gt 0)
    return [pscustomobject]@{
        SteamVRInstalled = ([bool](Get-Prop $Steam 'SteamVRInstalled' $false) -or [bool]$openvr)
        OpenVRRuntime    = $openvr
        MetaRuntime      = [bool]$meta
        VirtualDesktop   = [bool]$vd
        HmdModel         = (Get-Prop $Log 'HmdModel')
        LastSessionVR    = [bool](Get-Prop $Log 'VRSession' $false)
        SteamVRVideoKnown       = ($null -ne $video)
        SteamVRResolutionManual = [bool](Get-Prop $video 'Manual' $false)
        SteamVRResolutionScale  = (Get-Prop $video 'Scale')
    }
}

function Get-WindowsGamingInfo {
    param([string]$VRChatExe)
    $pref = $null
    if ($VRChatExe) { $pref = Get-RegValue 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences' $VRChatExe }
    return [pscustomobject]@{
        GameMode            = (Get-RegValue 'HKCU:\Software\Microsoft\GameBar' 'AutoGameModeEnabled')
        BackgroundRecording = (Get-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' 'HistoricalCaptureEnabled')
        HAGS                = (Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' 'HwSchMode')
        GpuPreference       = $pref
    }
}

function Get-DriveInfoForPath {
    param([string]$Path)
    if (-not $Path) { return $null }
    $root = [System.IO.Path]::GetPathRoot($Path)
    if (-not $root) { return $null }
    $di = New-Object System.IO.DriveInfo($root)
    $media = 'Unknown'; $bus = $null
    try {
        $part = Get-Partition -DriveLetter $root.Substring(0, 1) -ErrorAction Stop | Select-Object -First 1
        $pd = Get-PhysicalDisk -ErrorAction Stop | Where-Object { [string]$_.DeviceId -eq [string]$part.DiskNumber } | Select-Object -First 1
        if ($pd) {
            $media = [string]$pd.MediaType
            $bus = [string]$pd.BusType
            if ($bus -eq 'NVMe') { $media = 'SSD' }
        }
    }
    catch { $media = 'Unknown' }
    return [pscustomobject]@{
        Drive     = $root
        FreeGB    = [math]::Round($di.AvailableFreeSpace / 1GB, 1)
        TotalGB   = [math]::Round($di.TotalSize / 1GB, 1)
        MediaType = $media
        BusType   = $bus
    }
}

function Invoke-SystemScan {
    param(
        [string]$PrefsSubKey = $script:DefaultPrefsSubKey,
        [string]$VRChatDataDir = (Get-DefaultVRChatDataDir),
        [string]$RequestedMode = 'Auto',
        [string]$DataDir = $null
    )
    $script:ScanWarnings.Clear()
    $os = Invoke-Safe -Context 'OS' -Script { Get-OsInfo }
    $cpu = Invoke-Safe -Context 'CPU' -Script { Get-CpuInfo } -Default ([pscustomobject]@{ Name = 'Unknown'; Cores = 0; Threads = 0; Tier = 2 })
    $mem = Invoke-Safe -Context 'Memory' -Script { Get-MemoryInfo } -Default ([pscustomobject]@{ TotalGB = 0; Modules = 0; SpeedMTs = 0; Type = '' })
    $gpus = @(Invoke-Safe -Context 'GPU' -Script { Get-GpuInfo } -Default @())
    $gpu = $null
    if ($gpus.Count -gt 0) { $gpu = $gpus[0] }
    $display = Invoke-Safe -Context 'Display' -Script { Get-DisplayInfo }
    $power = Invoke-Safe -Context 'Power' -Script { Get-PowerInfo }
    $steam = Invoke-Safe -Context 'Steam' -Script { Get-SteamInfo }
    $vrchat = Get-VRChatInfo -DataDir $VRChatDataDir -PrefsSubKey $PrefsSubKey -Steam $steam
    $vr = Invoke-Safe -Context 'VR' -Script { Get-VRInfo -Log $vrchat.Log -Steam $steam }
    $windows = Invoke-Safe -Context 'Windows' -Script { Get-WindowsGamingInfo -VRChatExe $vrchat.Exe }
    $cacheDrive = Invoke-Safe -Context 'Storage' -Script { Get-DriveInfoForPath -Path $vrchat.CacheDir }
    $prefs = Invoke-Safe -Context 'VRChat settings' -Default @{} -Script { Read-VRChatPrefs -SubKey $PrefsSubKey }

    # Fall back to VRChat's own report of VRAM when the driver registry had nothing.
    if ($gpu -and $gpu.VramGB -le 0 -and $vrchat.Log -and $vrchat.Log.GraphicsMemoryMB) {
        $gpu.VramGB = [math]::Round($vrchat.Log.GraphicsMemoryMB / 1024, 1)
    }

    $mode = Resolve-PlayMode -Requested $RequestedMode -VR $vr -Log $vrchat.Log
    $gpuTier = 0; $vramGB = 0; $gpuName = $null
    if ($gpu) { $gpuTier = $gpu.Tier; $vramGB = $gpu.VramGB; $gpuName = $gpu.Name }
    $measurement = Invoke-Safe -Context 'Load measurement' -Script { Get-LoadMeasurement -DataDir $DataDir }
    $measured = Get-MeasuredAdjustment -Measurement $measurement -Mode $mode.Mode -GpuName $gpuName -VramTotalGB $vramGB
    $tiers = Get-EffectiveTiers -GpuTier $gpuTier -VramGB $vramGB -CpuTier $cpu.Tier -RamGB $mem.TotalGB -Mode $mode.Mode -MeasureAdjust $measured.Adjust

    return [pscustomobject]@{
        Timestamp   = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        Version     = $script:Version
        Os          = $os
        Cpu         = $cpu
        Memory      = $mem
        Gpus        = $gpus
        Gpu         = $gpu
        Display     = $display
        Power       = $power
        Steam       = $steam
        VRChat      = $vrchat
        VR          = $vr
        Windows     = $windows
        CacheDrive  = $cacheDrive
        Prefs       = $prefs
        PrefsSubKey = $PrefsSubKey
        Mode        = $mode
        Tiers       = $tiers
        Measurement = $measurement
        Measured    = $measured
        Warnings    = @($script:ScanWarnings.ToArray())
    }
}

#endregion
#region ------------------------------------------------------------------ plan

function New-PlanItem {
    param(
        [string]$Id, [string]$Category, [string]$Store, [string]$Key,
        $Current, $Desired, [string]$Format, [string]$Status, [string]$Note = '',
        [string]$Path = $null, [string]$Name = $null, [string]$ValueType = $null
    )
    return [pscustomobject]@{
        Id = $Id; Category = $Category; Store = $Store; Key = $Key
        Current = $Current; Desired = $Desired; Format = $Format; Status = $Status; Note = $Note
        Path = $Path; Name = $Name; ValueType = $ValueType
    }
}

function Get-PrefValue {
    param($Scan, [string]$Key)
    $p = Get-Prop $Scan.Prefs $Key
    if ($null -eq $p -or -not $p.Exists) { return $null }
    return $p.Value
}

function New-PrefPlanItem {
    param($Scan, [string]$Id, [string]$Category, [string]$Key, $Desired, [string]$Format)
    $p = Get-Prop $Scan.Prefs $Key
    if ($null -eq $p -or -not $p.Exists) {
        return New-PlanItem -Id $Id -Category $Category -Store 'Pref' -Key $Key -Current $null -Desired $Desired -Format $Format -Status 'Missing' -Note 'note_missing'
    }
    if ($p.Kind -ne 'Int' -and $p.Kind -ne 'Float') {
        return New-PlanItem -Id $Id -Category $Category -Store 'Pref' -Key $Key -Current $p.Value -Desired $Desired -Format $Format -Status 'Skipped' -Note 'note_type'
    }
    $status = 'Change'
    if ([double]$p.Value -eq [double]$Desired) { $status = 'NoChange' }
    return New-PlanItem -Id $Id -Category $Category -Store 'Pref' -Key $Key -Current $p.Value -Desired $Desired -Format $Format -Status $status
}

function Set-GpuPreferenceString {
    # Keeps other DirectX per-app flags (e.g. SwapEffectUpgradeEnable) intact.
    param([string]$Current, [int]$Preference = 2)
    if (-not $Current) { return ('GpuPreference={0};' -f $Preference) }
    if ($Current -match 'GpuPreference=\d+;?') {
        return ($Current -replace 'GpuPreference=\d+;?', ('GpuPreference={0};' -f $Preference))
    }
    $c = $Current
    if (-not $c.EndsWith(';')) { $c += ';' }
    return ('{0}GpuPreference={1};' -f $c, $Preference)
}

function Get-AntialiasingTarget {
    # MSAA cost grows with render resolution, and VR renders two large images, so in VR
    # the profile value is capped:
    #  - 8 GB VRAM or less: at most x2. Multisampled targets at headset resolution push an
    #    8 GB card to the edge (x4 + 150 % SteamVR filled 7.5 of 8 GB in an empty world).
    #  - SteamVR resolution raised by hand: supersampling already smooths edges, so paying
    #    for both is the heaviest combination. At most x2, and never above the user's value.
    param($Scan, [int]$ProfileValue)
    $target = $ProfileValue
    if ($Scan.Mode.Mode -ne 'VR') { return $target }
    $vram = 0
    if ($Scan.Gpu) { $vram = [double]$Scan.Gpu.VramGB }
    if ($vram -gt 0 -and $vram -lt 8.5) { $target = [Math]::Min($target, 2) }
    if (Test-SteamVRResolutionRaised -VR $Scan.VR) {
        $target = [Math]::Min($target, 2)
        $cur = Get-PrefValue $Scan 'VRC_ADVANCED_GRAPHICS_ANTIALIASING'
        if ($null -ne $cur -and [int]$cur -ge 1) { $target = [Math]::Min($target, [int]$cur) }
    }
    return [int]$target
}

function Get-CacheRule {
    param([double]$FreeGB, $Rules)
    foreach ($r in $Rules) { if ($FreeGB -ge [double]$r.minFreeGB) { return $r } }
    return $null
}

function New-ConfigPlanItem {
    param($Scan, [string]$Id, [string]$Category, [string]$Key, $Desired, $DefaultValue, [string]$Format, [switch]$OnlyIfMissing, [switch]$NeverLower)
    $cfg = $Scan.VRChat.Config
    $raw = Get-Prop $cfg $Key
    $effective = $raw
    if ($null -eq $effective) { $effective = $DefaultValue }
    $target = $Desired
    if ($NeverLower -and $null -ne $effective -and [double]$effective -gt [double]$target) { $target = $effective }
    $status = 'Change'
    if ($OnlyIfMissing -and $null -ne $raw) { $status = 'NoChange'; $target = $raw }
    elseif ($null -ne $effective -and [string]$effective -eq [string]$target) { $status = 'NoChange' }
    return New-PlanItem -Id $Id -Category $Category -Store 'Config' -Key $Key -Current $raw -Desired $target -Format $Format -Status $status
}

function Get-Recommendations {
    param($Scan, $Plan)
    $r = New-Object System.Collections.Generic.List[string]
    $vrc = $Scan.VRChat
    if (-not $vrc.Installed) { $r.Add((Get-Msg 'rec_vrchat_missing')) }
    elseif (-not $vrc.PrefsExist) { $r.Add((Get-Msg 'rec_launch_once')) }
    if (-not $vrc.ConfigValid) { $r.Add((Get-Msg 'rec_config_invalid' $vrc.ConfigPath)) }

    # The monitor only limits FPS in desktop mode; in VR the headset sets the pace.
    $d = $Scan.Display
    if ($Scan.Mode.Mode -eq 'Desktop' -and $d -and $d.MaxRefreshHz -gt $d.RefreshHz + 1) { $r.Add((Get-Msg 'rec_refresh' $d.RefreshHz $d.MaxRefreshHz)) }

    $g = $Scan.Gpu
    if ($g -and $g.DriverDate -and ((Get-Date) - $g.DriverDate).TotalDays -gt 180) {
        $r.Add((Get-Msg 'rec_driver' $g.DriverDate.ToString('yyyy-MM-dd')))
    }
    if ($g -and $g.Integrated) { $r.Add((Get-Msg 'rec_igpu')) }
    $multi = @($Scan.Gpus | Where-Object { -not $_.Integrated }).Count -gt 0 -and @($Scan.Gpus | Where-Object { $_.Integrated }).Count -gt 0
    if ($multi -and -not $vrc.Exe) { $r.Add((Get-Msg 'rec_gpu_pref_manual')) }

    $m = $Scan.Memory
    if ($m.TotalGB -gt 0 -and $m.TotalGB -lt 15.5) { $r.Add((Get-Msg 'rec_ram' $m.TotalGB)) }
    if (($m.Type -eq 'DDR4' -and $m.SpeedMTs -gt 0 -and $m.SpeedMTs -le 2666) -or ($m.Type -eq 'DDR5' -and $m.SpeedMTs -gt 0 -and $m.SpeedMTs -le 4800)) {
        $r.Add((Get-Msg 'rec_xmp' $m.Type $m.SpeedMTs))
    }

    $p = $Scan.Power
    if ($p -and $p.OnBattery) { $r.Add((Get-Msg 'rec_battery')) }
    if ($p -and $p.SchemeKind -eq 'PowerSaver') { $r.Add((Get-Msg 'rec_power_saver')) }

    $cd = $Scan.CacheDrive
    if ($cd -and $cd.MediaType -eq 'HDD') { $r.Add((Get-Msg 'rec_cache_hdd' $cd.Drive)) }
    if ($cd -and $cd.FreeGB -lt 40) { $r.Add((Get-Msg 'rec_low_disk' $cd.Drive $cd.FreeGB)) }

    if ($Scan.Mode.Mode -eq 'VR') {
        $av1 = $g -and ($g.Name -match 'RTX\s*(40|50)\d\d|RX\s*(7|9)\d{3}|Arc')
        $hz = 72
        if ($Scan.Tiers.Graphics -ge 3) { $hz = 120 } elseif ($Scan.Tiers.Graphics -ge 2) { $hz = 90 } elseif ($Scan.Tiers.Graphics -ge 1) { $hz = 80 }
        if ($Scan.VR.VirtualDesktop) {
            if ($av1) { $r.Add((Get-Msg 'rec_vd_av1' $hz)) } else { $r.Add((Get-Msg 'rec_vd_h264' $hz)) }
        }
        if ($Scan.VR.MetaRuntime) { $r.Add((Get-Msg 'rec_link' $hz)) }
        if ($Scan.VR.SteamVRInstalled) {
            if (Test-SteamVRResolutionRaised -VR $Scan.VR) {
                $r.Add((Get-Msg 'rec_steamvr_manual' ([int][Math]::Round([double]$Scan.VR.SteamVRResolutionScale * 100))))
            }
            elseif (-not [bool](Get-Prop $Scan.VR 'SteamVRVideoKnown' $false)) { $r.Add((Get-Msg 'rec_steamvr')) }
        }
    }
    if ($Plan.LaunchOptions) { $r.Add((Get-Msg 'rec_launch_options' $Plan.LaunchOptions)) }
    # VRChat's own troubleshooting article lists turning HAGS off for frame drops.
    # It needs admin rights and a restart, so it is only a suggestion.
    $w = $Scan.Windows
    if ($w -and -not ($null -ne $w.HAGS -and [int]$w.HAGS -eq 1)) { $r.Add((Get-Msg 'rec_hags')) }
    $r.Add((Get-Msg 'rec_preset_note'))
    return , ($r.ToArray())
}

function New-OptimizationPlan {
    param([Parameter(Mandatory = $true)]$Scan, $Profiles, [string[]]$Skip = @())
    if (-not $Profiles) { $Profiles = Get-DataFile 'profiles.json' }
    $items = New-Object System.Collections.Generic.List[object]
    $gp = Get-Prop $Profiles.graphics ([string]$Scan.Tiers.Graphics)
    $ap = Get-Prop $Profiles.avatars ([string]$Scan.Tiers.Avatars)
    $launch = $null

    # --- Graphics (GPU-bound) ---
    if ($Skip -notcontains 'Graphics' -and $gp) {
        # A measurement that found this PC overloaded means: only ever lower, never raise.
        $heavy = ([string](Get-Prop (Get-Prop $Scan 'Measured') 'Reason') -eq 'heavy')
        $noRaise = {
            param([string]$Key, [int]$Desired)
            if ($heavy) {
                $cur = Get-PrefValue $Scan $Key
                if ($null -ne $cur -and [int]$cur -lt $Desired) { return [int]$cur }
            }
            return $Desired
        }
        $aaTarget = & $noRaise 'VRC_ADVANCED_GRAPHICS_ANTIALIASING' (Get-AntialiasingTarget -Scan $Scan -ProfileValue ([int]$gp.antialiasing))
        $items.Add((New-PrefPlanItem -Scan $Scan -Id 'gfx.aa' -Category 'Graphics' -Key 'VRC_ADVANCED_GRAPHICS_ANTIALIASING' -Desired $aaTarget -Format 'aa'))
        $items.Add((New-PrefPlanItem -Scan $Scan -Id 'gfx.shadow' -Category 'Graphics' -Key 'SHADOW_QUALITY' -Desired (& $noRaise 'SHADOW_QUALITY' ([int]$gp.shadowQuality)) -Format 'lmh'))
        $items.Add((New-PrefPlanItem -Scan $Scan -Id 'gfx.pixellight' -Category 'Graphics' -Key 'PIXEL_LIGHT_COUNT' -Desired (& $noRaise 'PIXEL_LIGHT_COUNT' ([int]$gp.pixelLightCount)) -Format 'olmh'))
        $items.Add((New-PrefPlanItem -Scan $Scan -Id 'gfx.particlephysics' -Category 'Graphics' -Key 'PARTICLE_PHYSICS_QUALITY' -Desired (& $noRaise 'PARTICLE_PHYSICS_QUALITY' ([int]$gp.particlePhysicsQuality)) -Format 'lmh'))
        # LOD and mirror are only ever set to their highest value, so they are skipped when heavy.
        if ($gp.lodHigh -and -not $heavy) { $items.Add((New-PrefPlanItem -Scan $Scan -Id 'gfx.lod' -Category 'Graphics' -Key 'LOD_QUALITY' -Desired 1 -Format 'lod')) }
        if ($gp.mirrorFull -and -not $heavy) { $items.Add((New-PrefPlanItem -Scan $Scan -Id 'gfx.mirror' -Category 'Graphics' -Key 'VRC_MIRROR_RESOLUTION' -Desired 0 -Format 'mirror')) }
        $lim = 0
        if ($gp.limitParticleSystems) { $lim = 1 }
        $items.Add((New-PrefPlanItem -Scan $Scan -Id 'gfx.particlelimiter' -Category 'Graphics' -Key 'VRC_LIMIT_PARTICLE_SYSTEMS' -Desired $lim -Format 'bool'))
        if ($gp.screenshot4k -and $Scan.VRChat.ConfigValid -and $Scan.Gpu -and $Scan.Gpu.VramGB -ge 8) {
            $items.Add((New-ConfigPlanItem -Scan $Scan -Id 'cfg.shotw' -Category 'Graphics' -Key 'screenshot_res_width' -Desired 3840 -Format 'raw' -OnlyIfMissing))
            $items.Add((New-ConfigPlanItem -Scan $Scan -Id 'cfg.shoth' -Category 'Graphics' -Key 'screenshot_res_height' -Desired 2160 -Format 'raw' -OnlyIfMissing))
        }
    }

    # --- Frame rate (desktop only; VR always follows the headset refresh rate) ---
    if ($Skip -notcontains 'Fps' -and $Scan.Mode.Mode -eq 'Desktop' -and $Scan.Display -and $Scan.Display.RefreshHz -gt 0) {
        $hz = [Math]::Min(240, [Math]::Max(30, [int]$Scan.Display.RefreshHz))
        $items.Add((New-PrefPlanItem -Scan $Scan -Id 'fps.limit' -Category 'Fps' -Key 'FPS_LIMIT' -Desired $hz -Format 'fps'))
        if ($hz -gt 90) { $launch = ('--fps={0}' -f $hz) }
    }

    # --- Avatars (CPU-bound: animators, PhysBones, skinned meshes) ---
    if ($Skip -notcontains 'Avatars' -and $ap) {
        $maxShown = Get-Prop $ap 'maxShownAvatars'
        if ($null -ne $maxShown) {
            $enabled = Get-PrefValue $Scan 'currentShowMaxNumberOfAvatarsEnabled'
            $num = Get-PrefValue $Scan 'avatarProxyShowMaxNumber'
            $targetNum = [int]$maxShown
            # Respect a stricter limit the user already chose.
            if ($enabled -eq 1 -and $null -ne $num -and [int]$num -le $targetNum) { $targetNum = [int]$num }
            $items.Add((New-PrefPlanItem -Scan $Scan -Id 'ava.limit' -Category 'Avatars' -Key 'currentShowMaxNumberOfAvatarsEnabled' -Desired 1 -Format 'bool'))
            $items.Add((New-PrefPlanItem -Scan $Scan -Id 'ava.limitcount' -Category 'Avatars' -Key 'avatarProxyShowMaxNumber' -Desired $targetNum -Format 'count'))
        }
        if ([bool](Get-Prop $ap 'blockVeryPoor' $false)) {
            $rating = Get-PrefValue $Scan 'VRC_AVATAR_PERFORMANCE_RATING_MINIMUM_TO_DISPLAY'
            $target = 4
            if ($null -ne $rating -and [int]$rating -ge 1 -and [int]$rating -le 4) { $target = [int]$rating }
            $items.Add((New-PrefPlanItem -Scan $Scan -Id 'ava.block' -Category 'Avatars' -Key 'VRC_AVATAR_PERFORMANCE_RATING_MINIMUM_TO_DISPLAY' -Desired $target -Format 'rating'))
            $items.Add((New-PrefPlanItem -Scan $Scan -Id 'ava.impostor' -Category 'Avatars' -Key 'VRC_IMPOSTOR_WHEN_AVAILABLE' -Desired 1 -Format 'bool'))
        }
    }

    # --- Cache (config.json; bigger cache = fewer re-downloads when joining worlds) ---
    if ($Skip -notcontains 'Cache') {
        if (-not $Scan.VRChat.ConfigValid) {
            $items.Add((New-PlanItem -Id 'cfg.cache' -Category 'Cache' -Store 'Config' -Key 'cache_size' -Status 'Skipped' -Note 'note_config_invalid'))
        }
        elseif ($Scan.CacheDrive) {
            $rule = Get-CacheRule -FreeGB $Scan.CacheDrive.FreeGB -Rules $Profiles.cache
            if ($rule) {
                $items.Add((New-ConfigPlanItem -Scan $Scan -Id 'cfg.cachesize' -Category 'Cache' -Key 'cache_size' -Desired ([int]$rule.cacheSizeGB) -DefaultValue 30 -Format 'gb' -NeverLower))
                $items.Add((New-ConfigPlanItem -Scan $Scan -Id 'cfg.cacheexpiry' -Category 'Cache' -Key 'cache_expiry_delay' -Desired ([int]$rule.expiryDays) -DefaultValue 30 -Format 'days' -NeverLower))
            }
        }
    }

    # --- Windows (per-user, reversible) ---
    # Game Mode is deliberately left alone: there is no reliable evidence that it helps
    # VR (it favours the foreground game over SteamVR / streaming processes), and a value
    # of 0 means the user turned it off on purpose.
    if ($Skip -notcontains 'Windows' -and $Scan.Windows) {
        $w = $Scan.Windows
        if ($null -ne $w.BackgroundRecording -and [int]$w.BackgroundRecording -eq 1) {
            $items.Add((New-PlanItem -Id 'win.bgrecord' -Category 'Windows' -Store 'WinReg' -Key 'HistoricalCaptureEnabled' -Current 1 -Desired 0 -Format 'bool' -Status 'Change' `
                        -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' -Name 'HistoricalCaptureEnabled' -ValueType 'DWord'))
        }
        $hasIgpu = @($Scan.Gpus | Where-Object { $_.Integrated }).Count -gt 0
        $hasDgpu = @($Scan.Gpus | Where-Object { -not $_.Integrated }).Count -gt 0
        if ($hasIgpu -and $hasDgpu -and $Scan.VRChat.Exe) {
            $cur = [string]$w.GpuPreference
            $new = Set-GpuPreferenceString -Current $cur -Preference 2
            $st = 'Change'
            if ($cur -eq $new) { $st = 'NoChange' }
            $items.Add((New-PlanItem -Id 'win.gpupref' -Category 'Windows' -Store 'WinReg' -Key 'GpuPreference' -Current $w.GpuPreference -Desired $new -Format 'gpupref' -Status $st `
                        -Path 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences' -Name $Scan.VRChat.Exe -ValueType 'String'))
        }
    }

    $plan = [pscustomobject]@{
        Items           = $items.ToArray()
        LaunchOptions   = $launch
        Recommendations = @()
    }
    $plan.Recommendations = Get-Recommendations -Scan $Scan -Plan $plan
    return $plan
}

#endregion
#region ------------------------------------------------------------------ backup / apply / restore

function New-OptimizationBackup {
    param([object[]]$Changes, [string]$DataDir, [string]$PrefsSubKey, [string]$VRChatDataDir)
    $id = Get-Date -Format 'yyyyMMdd-HHmmss'
    $dir = Join-Path $DataDir (Join-Path 'backups' $id)
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $entries = New-Object System.Collections.Generic.List[object]

    foreach ($c in @($Changes | Where-Object { $_.Store -eq 'Pref' })) {
        $cur = Read-UnityPref -SubKey $PrefsSubKey -Key $c.Key
        if (-not $cur.Exists) { continue }
        $entries.Add([ordered]@{ store = 'Pref'; key = $c.Key; name = $cur.Name; type = $cur.Type; data = [Convert]::ToBase64String($cur.Bytes) })
    }
    if (@($Changes | Where-Object { $_.Store -eq 'Config' }).Count -gt 0) {
        $cfg = Join-Path $VRChatDataDir 'config.json'
        $existed = Test-Path -LiteralPath $cfg
        if ($existed) { Copy-Item -LiteralPath $cfg -Destination (Join-Path $dir 'config.json') -Force }
        $entries.Add([ordered]@{ store = 'Config'; path = $cfg; existed = $existed; file = 'config.json' })
    }
    foreach ($c in @($Changes | Where-Object { $_.Store -eq 'WinReg' })) {
        $existed = $false; $value = $null
        try {
            $k = Get-Item -LiteralPath $c.Path -ErrorAction Stop
            $v = $k.GetValue($c.Name, $null)
            if ($null -ne $v) { $existed = $true; $value = $v }
        }
        catch { $existed = $false }
        $entries.Add([ordered]@{ store = 'WinReg'; path = $c.Path; name = $c.Name; existed = $existed; kind = $c.ValueType; value = $value })
    }

    # A full export of VRChat's settings as an extra safety net (double-click to restore).
    $regFile = Join-Path $dir 'VRChat-settings-full-backup.reg'
    & reg.exe export ('HKCU\' + $PrefsSubKey) $regFile /y 2>&1 | Out-Null

    $manifest = [ordered]@{
        tool          = 'VRChatAutoOptimizer'
        version       = $script:Version
        created       = (Get-Date).ToString('s')
        prefsSubKey   = $PrefsSubKey
        vrchatDataDir = $VRChatDataDir
        entries       = $entries.ToArray()
    }
    Write-Utf8File -Path (Join-Path $dir 'manifest.json') -Text ($manifest | ConvertTo-Json -Depth 6)
    return [pscustomobject]@{ Id = $id; Path = $dir }
}

function Invoke-OptimizationApply {
    param(
        [Parameter(Mandatory = $true)]$Plan,
        [Parameter(Mandatory = $true)][string]$DataDir,
        [string]$PrefsSubKey = $script:DefaultPrefsSubKey,
        [string]$VRChatDataDir = (Get-DefaultVRChatDataDir)
    )
    $changes = @($Plan.Items | Where-Object { $_.Status -eq 'Change' })
    $results = New-Object System.Collections.Generic.List[object]
    if ($changes.Count -eq 0) { return [pscustomobject]@{ Backup = $null; Results = @() } }

    $backup = New-OptimizationBackup -Changes $changes -DataDir $DataDir -PrefsSubKey $PrefsSubKey -VRChatDataDir $VRChatDataDir

    foreach ($c in @($changes | Where-Object { $_.Store -eq 'Pref' })) {
        $ok = $false; $err = $null
        try {
            $cur = Read-UnityPref -SubKey $PrefsSubKey -Key $c.Key
            if (-not $cur.Exists) { throw 'value disappeared' }
            Write-UnityPref -SubKey $PrefsSubKey -Name $cur.Name -Kind $cur.Kind -Value $c.Desired
            $after = Read-UnityPref -SubKey $PrefsSubKey -Key $c.Key
            $ok = ($after.Type -eq $cur.Type -and $after.Bytes.Length -eq $cur.Bytes.Length -and [double]$after.Value -eq [double]$c.Desired)
            if (-not $ok) { $err = 'verify failed' }
        }
        catch { $err = $_.Exception.Message }
        $results.Add([pscustomobject]@{ Item = $c; Ok = $ok; Error = $err })
    }

    $cfgChanges = @($changes | Where-Object { $_.Store -eq 'Config' })
    if ($cfgChanges.Count -gt 0) {
        $cfgPath = Join-Path $VRChatDataDir 'config.json'
        $ok = $false; $err = $null
        try {
            $obj = $null
            if (Test-Path -LiteralPath $cfgPath) {
                $raw = Get-Content -LiteralPath $cfgPath -Raw -Encoding UTF8
                if ($raw -and $raw.Trim()) { $obj = $raw | ConvertFrom-Json -ErrorAction Stop }
            }
            if ($null -eq $obj) { $obj = New-Object PSObject }
            foreach ($c in $cfgChanges) { $obj | Add-Member -NotePropertyName $c.Key -NotePropertyValue $c.Desired -Force }
            if (-not (Test-Path -LiteralPath $VRChatDataDir)) { New-Item -ItemType Directory -Path $VRChatDataDir -Force | Out-Null }
            Write-Utf8File -Path $cfgPath -Text ($obj | ConvertTo-Json -Depth 10)
            $check = Get-Content -LiteralPath $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
            $ok = $true
            foreach ($c in $cfgChanges) { if ([string](Get-Prop $check $c.Key) -ne [string]$c.Desired) { $ok = $false; $err = 'verify failed' } }
        }
        catch { $err = $_.Exception.Message }
        foreach ($c in $cfgChanges) { $results.Add([pscustomobject]@{ Item = $c; Ok = $ok; Error = $err }) }
    }

    foreach ($c in @($changes | Where-Object { $_.Store -eq 'WinReg' })) {
        $ok = $false; $err = $null
        try {
            # RegistryKey API (not Set-ItemProperty) because value names here can be full exe paths.
            $sub = $c.Path -replace '^HKCU:\\', ''
            $kw = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($sub)
            try {
                if ($c.ValueType -eq 'DWord') { $kw.SetValue($c.Name, [int]$c.Desired, [Microsoft.Win32.RegistryValueKind]::DWord) }
                else { $kw.SetValue($c.Name, [string]$c.Desired, [Microsoft.Win32.RegistryValueKind]::String) }
            }
            finally { $kw.Close() }
            $ok = ([string](Get-RegValue $c.Path $c.Name) -eq [string]$c.Desired)
            if (-not $ok) { $err = 'verify failed' }
        }
        catch { $err = $_.Exception.Message }
        $results.Add([pscustomobject]@{ Item = $c; Ok = $ok; Error = $err })
    }

    return [pscustomobject]@{ Backup = $backup; Results = $results.ToArray() }
}

function Get-OptimizationBackups {
    param([Parameter(Mandatory = $true)][string]$DataDir)
    $root = Join-Path $DataDir 'backups'
    if (-not (Test-Path -LiteralPath $root)) { return @() }
    return @(Get-ChildItem -LiteralPath $root -Directory |
            Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'manifest.json') } |
            Sort-Object -Property Name -Descending)
}

function Invoke-OptimizationRestore {
    param([Parameter(Mandatory = $true)][string]$BackupPath)
    $manifest = Get-Content -LiteralPath (Join-Path $BackupPath 'manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $results = New-Object System.Collections.Generic.List[object]
    foreach ($e in @($manifest.entries)) {
        $ok = $false; $err = $null; $label = ''
        try {
            switch ($e.store) {
                'Pref' {
                    $label = $e.key
                    [byte[]]$bytes = [Convert]::FromBase64String([string]$e.data)
                    Write-RawRegistryValue -SubKey ([string]$manifest.prefsSubKey) -Name ([string]$e.name) -Type ([int]$e.type) -Bytes $bytes
                    $ok = $true
                }
                'Config' {
                    $label = 'config.json'
                    if ($e.existed) { Copy-Item -LiteralPath (Join-Path $BackupPath ([string]$e.file)) -Destination ([string]$e.path) -Force }
                    elseif (Test-Path -LiteralPath ([string]$e.path)) { Remove-Item -LiteralPath ([string]$e.path) -Force }
                    $ok = $true
                }
                'WinReg' {
                    $label = $e.name
                    $sub = ([string]$e.path) -replace '^HKCU:\\', ''
                    $k = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($sub)
                    try {
                        if ($e.existed) {
                            if ($e.kind -eq 'DWord') { $k.SetValue([string]$e.name, [int]$e.value, [Microsoft.Win32.RegistryValueKind]::DWord) }
                            else { $k.SetValue([string]$e.name, [string]$e.value, [Microsoft.Win32.RegistryValueKind]::String) }
                        }
                        else { $k.DeleteValue([string]$e.name, $false) }
                    }
                    finally { $k.Close() }
                    $ok = $true
                }
                default { $err = 'unknown entry' }
            }
        }
        catch { $err = $_.Exception.Message }
        $results.Add([pscustomobject]@{ Store = $e.store; Label = $label; Ok = $ok; Error = $err })
    }
    return $results.ToArray()
}

#endregion
#region ------------------------------------------------------------------ presentation

function Get-DisplayWidth {
    param([string]$Text)
    $w = 0
    foreach ($ch in $Text.ToCharArray()) {
        $c = [int]$ch
        if (($c -ge 0x1100 -and $c -le 0x115F) -or ($c -ge 0x2E80 -and $c -le 0xA4CF) -or ($c -ge 0xAC00 -and $c -le 0xD7A3) -or
            ($c -ge 0xF900 -and $c -le 0xFAFF) -or ($c -ge 0xFE30 -and $c -le 0xFE4F) -or ($c -ge 0xFF00 -and $c -le 0xFF60) -or
            ($c -ge 0xFFE0 -and $c -le 0xFFE6)) { $w += 2 } else { $w += 1 }
    }
    return $w
}

function Format-Pad {
    param([string]$Text, [int]$Width)
    $pad = $Width - (Get-DisplayWidth -Text $Text)
    if ($pad -gt 0) { return ($Text + (' ' * $pad)) }
    return $Text
}

function Format-PlanValue {
    param($Item, $Value)
    if ($null -eq $Value) {
        if ($Item.Store -eq 'Config') { return (Get-Msg 'v_unset') }
        if ($Item.Store -eq 'WinReg') { return (Get-Msg 'v_unset') }
        return '-'
    }
    switch ($Item.Format) {
        'aa' { if ([int]$Value -le 1) { return (Get-Msg 'v_aa_off') } return ('x{0}' -f [int]$Value) }
        'lmh' {
            $names = @((Get-Msg 'v_low'), (Get-Msg 'v_medium'), (Get-Msg 'v_high'))
            if ([int]$Value -ge 0 -and [int]$Value -lt 3) { return $names[[int]$Value] }
            return ('({0})' -f $Value)
        }
        'olmh' {
            $names = @((Get-Msg 'v_off'), (Get-Msg 'v_low'), (Get-Msg 'v_medium'), (Get-Msg 'v_high'))
            if ([int]$Value -ge 0 -and [int]$Value -lt 4) { return $names[[int]$Value] }
            return ('({0})' -f $Value)
        }
        'lod' { if ([int]$Value -eq 1) { return (Get-Msg 'v_high') } return (Get-Msg 'v_other' $Value) }
        'mirror' { if ([int]$Value -eq 0) { return (Get-Msg 'v_full') } return (Get-Msg 'v_other' $Value) }
        'bool' { if ([int]$Value -ne 0) { return (Get-Msg 'v_on') } return (Get-Msg 'v_off') }
        'rating' {
            switch ([int]$Value) {
                5 { return (Get-Msg 'v_rating5') }
                4 { return (Get-Msg 'v_rating4') }
                3 { return (Get-Msg 'v_rating3') }
                default { return (Get-Msg 'v_other' $Value) }
            }
        }
        'count' { return (Get-Msg 'v_count' $Value) }
        'fps' { return ('{0} FPS' -f $Value) }
        'gb' { return ('{0} GB' -f $Value) }
        'days' { return (Get-Msg 'v_days' $Value) }
        'gpupref' { if ([string]$Value -match 'GpuPreference=2') { return (Get-Msg 'v_gpu_high') } return [string]$Value }
        default { return [string]$Value }
    }
}

function Get-ItemLabel {
    param($Item)
    return (Get-Msg ('item_' + ($Item.Id -replace '\.', '_')))
}

function Get-ScanSummaryRows {
    param($Scan)
    $rows = New-Object System.Collections.Generic.List[object]
    $add = { param($l, $v) $rows.Add([pscustomobject]@{ Label = $l; Value = $v }) }
    if ($Scan.Os) { & $add (Get-Msg 'lbl_os') ('{0} (build {1})' -f $Scan.Os.Caption, $Scan.Os.Build) }
    $c = $Scan.Cpu
    & $add (Get-Msg 'lbl_cpu') ('{0}  {1}C/{2}T  [{3}]' -f $c.Name, $c.Cores, $c.Threads, (Get-Msg 'rank' $c.Tier))
    $m = $Scan.Memory
    $mtxt = '{0} GB' -f $m.TotalGB
    if ($m.Type) { $mtxt += ' ' + $m.Type }
    if ($m.SpeedMTs -gt 0) { $mtxt += (' {0} MT/s' -f $m.SpeedMTs) }
    & $add (Get-Msg 'lbl_memory') $mtxt
    $i = 0
    foreach ($g in @($Scan.Gpus)) {
        $i++
        $label = Get-Msg 'lbl_gpu'
        if ($i -gt 1) { $label = '{0} {1}' -f (Get-Msg 'lbl_gpu'), $i }
        $date = ''
        if ($g.DriverDate) { $date = $g.DriverDate.ToString('yyyy-MM-dd') }
        $extra = ''
        if ($g.Integrated) { $extra = ' ' + (Get-Msg 'gpu_integrated') }
        elseif (-not $g.Known) { $extra = ' ' + (Get-Msg 'gpu_unknown') }
        & $add $label ('{0}  {1} GB  driver {2} ({3})  [{4}]{5}' -f $g.Name, $g.VramGB, $g.DriverVersion, $date, (Get-Msg 'rank' $g.Tier), $extra)
    }
    if (@($Scan.Gpus).Count -eq 0) { & $add (Get-Msg 'lbl_gpu') (Get-Msg 'not_detected') }
    $d = $Scan.Display
    if ($d) { & $add (Get-Msg 'lbl_display') (Get-Msg 'display_fmt' $d.Width $d.Height $d.RefreshHz $d.MaxRefreshHz) }
    $vr = $Scan.VR
    $vrParts = @()
    if ($vr) {
        if ($vr.HmdModel) { $vrParts += $vr.HmdModel }
        if ($vr.SteamVRInstalled) {
            $sv = 'SteamVR'
            if (Test-SteamVRResolutionRaised -VR $vr) {
                $sv += ' ' + (Get-Msg 'steamvr_res_manual' ([int][Math]::Round([double]$vr.SteamVRResolutionScale * 100)))
            }
            $vrParts += $sv
        }
        if ($vr.MetaRuntime) { $vrParts += 'Meta Quest Link' }
        if ($vr.VirtualDesktop) { $vrParts += 'Virtual Desktop' }
    }
    if ($vrParts.Count -eq 0) { $vrParts = @(Get-Msg 'not_detected') }
    & $add (Get-Msg 'lbl_vr') ($vrParts -join ' / ')
    $v = $Scan.VRChat
    if ($v.Installed) {
        $t = Get-Msg 'vrchat_fmt' $(if ($v.Store) { $v.Store } else { '?' }) $v.PrefCount
        if ($v.Log -and $v.Log.Build) { $t += ('  build {0}' -f $v.Log.Build) }
        & $add (Get-Msg 'lbl_vrchat') $t
    }
    else { & $add (Get-Msg 'lbl_vrchat') (Get-Msg 'not_detected') }
    $cd = $Scan.CacheDrive
    if ($cd) { & $add (Get-Msg 'lbl_storage') (Get-Msg 'storage_fmt' $cd.Drive $cd.MediaType $cd.FreeGB) }
    $p = $Scan.Power
    if ($p) {
        $pt = Get-Msg ('power_' + $p.SchemeKind)
        if ($p.HasBattery) { $pt += ' / ' + (Get-Msg 'power_laptop') }
        & $add (Get-Msg 'lbl_power') $pt
    }
    $w = $Scan.Windows
    if ($w) {
        $gm = Get-Msg 'v_on'
        if ($null -ne $w.GameMode -and [int]$w.GameMode -eq 0) { $gm = Get-Msg 'v_off' }
        $bg = Get-Msg 'v_off'
        if ($null -ne $w.BackgroundRecording -and [int]$w.BackgroundRecording -eq 1) { $bg = Get-Msg 'v_on' }
        $hg = Get-Msg 'v_default'
        if ($null -ne $w.HAGS) { if ([int]$w.HAGS -eq 2) { $hg = Get-Msg 'v_on' } else { $hg = Get-Msg 'v_off' } }
        & $add (Get-Msg 'lbl_windows') (Get-Msg 'windows_fmt' $gm $bg $hg)
    }
    & $add (Get-Msg 'lbl_mode') ('{0} ({1})' -f $Scan.Mode.Mode, (Get-Msg ('mode_reason_' + $Scan.Mode.Reason)))
    $mm = Get-Prop $Scan 'Measurement'
    $md = Get-Prop $Scan 'Measured'
    if ($mm) {
        $total = 0
        if ($Scan.Gpu) { $total = $Scan.Gpu.VramGB }
        $mt = Get-Msg 'measure_fmt' $mm.GpuAvg $mm.GpuP90 $mm.VramPeakGB $total $mm.Time $mm.Mode
        $why = 'none'
        if ($md) { $why = [string]$md.Reason }
        # 'heavy' / 'light' can be clipped by the rank limits; say what really happened.
        if ($why -eq 'heavy' -and (Get-Prop $Scan.Tiers 'MeasureAdjust' 0) -eq 0) { $why = 'limit' }
        if ($why -eq 'light' -and (Get-Prop $Scan.Tiers 'MeasureAdjust' 0) -eq 0) { $why = 'limit' }
        & $add (Get-Msg 'lbl_measure') ($mt + ' ' + (Get-Msg ('measure_adj_' + $why)))
    }
    else { & $add (Get-Msg 'lbl_measure') (Get-Msg 'measure_none') }
    & $add (Get-Msg 'lbl_target') (Get-Msg 'target_fmt' $Scan.Tiers.Graphics $Scan.Tiers.Avatars)
    return , ($rows.ToArray())
}

function Show-ScanSummary {
    param($Scan)
    foreach ($r in (Get-ScanSummaryRows -Scan $Scan)) {
        Write-Host ('  ' + (Format-Pad $r.Label 16) + ': ' + $r.Value)
    }
    if ($Scan.Mode.Mode -eq 'VR') { Write-Host ('  ' + (Get-Msg 'vr_penalty_note')) -ForegroundColor DarkGray }
    foreach ($w in @($Scan.Warnings)) { Write-Host ('  ! ' + $w) -ForegroundColor DarkYellow }
}

function Show-Plan {
    param($Plan)
    $changes = @($Plan.Items | Where-Object { $_.Status -eq 'Change' })
    $same = @($Plan.Items | Where-Object { $_.Status -eq 'NoChange' })
    $missing = @($Plan.Items | Where-Object { $_.Status -eq 'Missing' -or $_.Status -eq 'Skipped' })
    if ($changes.Count -eq 0) {
        Write-Host ('  ' + (Get-Msg 'plan_none')) -ForegroundColor Green
    }
    else {
        Write-Host ('  ' + (Format-Pad (Get-Msg 'col_category') 14) +(Format-Pad (Get-Msg 'col_setting') 34) + (Format-Pad (Get-Msg 'col_current') 22) + '    ' + (Get-Msg 'col_new')) -ForegroundColor DarkGray
        foreach ($i in $changes) {
            $line = '  ' + (Format-Pad ('[' + (Get-Msg ('cat_' + $i.Category)) + ']') 14) + (Format-Pad (Get-ItemLabel $i) 34) + (Format-Pad (Format-PlanValue $i $i.Current) 22) + ' -> '
            Write-Host $line -NoNewline
            Write-Host (Format-PlanValue $i $i.Desired) -ForegroundColor Green
        }
    }
    if ($same.Count -gt 0) { Write-Host ('  ' + (Get-Msg 'plan_same' $same.Count)) -ForegroundColor DarkGray }
    foreach ($i in $missing) {
        Write-Host ('  - ' + (Get-ItemLabel $i) + ': ' + (Get-Msg $i.Note)) -ForegroundColor DarkYellow
    }
}

function Show-ApplyResult {
    param($Result)
    foreach ($r in @($Result.Results)) {
        $label = Get-ItemLabel $r.Item
        if ($r.Ok) { Write-Host ('  [OK] ' + $label + ' -> ' + (Format-PlanValue $r.Item $r.Item.Desired)) -ForegroundColor Green }
        else { Write-Host ('  [NG] ' + $label + ': ' + $r.Error) -ForegroundColor Red }
    }
}

function Show-Recommendations {
    param($Plan)
    $recs = @($Plan.Recommendations)
    if ($recs.Count -eq 0) { return }
    Write-Host ''
    Write-Host (Get-Msg 'recs_title') -ForegroundColor Cyan
    foreach ($r in $recs) { Write-Host ('  * ' + $r) }
}

function Save-OptimizationReport {
    param($Scan, $Plan, $ApplyResult, [string]$DataDir)
    $dir = Join-Path $DataDir 'reports'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('# VRChat Auto Optimizer ' + $script:Version)
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine((Get-Msg 'report_generated' $Scan.Timestamp))
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('## ' + (Get-Msg 'report_scan'))
    [void]$sb.AppendLine('')
    foreach ($r in (Get-ScanSummaryRows -Scan $Scan)) { [void]$sb.AppendLine(('- **{0}**: {1}' -f $r.Label, $r.Value)) }
    foreach ($w in @($Scan.Warnings)) { [void]$sb.AppendLine(('- warning: {0}' -f $w)) }
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('## ' + (Get-Msg 'report_plan'))
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine(('| {0} | {1} | {2} | {3} | {4} |' -f (Get-Msg 'col_category'), (Get-Msg 'col_setting'), (Get-Msg 'col_current'), (Get-Msg 'col_new'), (Get-Msg 'col_status')))
    [void]$sb.AppendLine('|---|---|---|---|---|')
    foreach ($i in @($Plan.Items)) {
        [void]$sb.AppendLine(('| {0} | {1} | {2} | {3} | {4} |' -f (Get-Msg ('cat_' + $i.Category)), (Get-ItemLabel $i), (Format-PlanValue $i $i.Current), (Format-PlanValue $i $i.Desired), (Get-Msg ('status_' + $i.Status))))
    }
    if ($ApplyResult) {
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine('## ' + (Get-Msg 'report_result'))
        [void]$sb.AppendLine('')
        if ($ApplyResult.Backup) { [void]$sb.AppendLine((Get-Msg 'report_backup' $ApplyResult.Backup.Path)) ; [void]$sb.AppendLine('') }
        foreach ($r in @($ApplyResult.Results)) {
            $mark = 'OK'
            if (-not $r.Ok) { $mark = 'NG: ' + $r.Error }
            [void]$sb.AppendLine(('- {0}: {1}' -f (Get-ItemLabel $r.Item), $mark))
        }
    }
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('## ' + (Get-Msg 'recs_title'))
    [void]$sb.AppendLine('')
    foreach ($r in @($Plan.Recommendations)) { [void]$sb.AppendLine('- ' + $r) }
    $path = Join-Path $dir ('report-{0}.md' -f $stamp)
    Write-Utf8File -Path $path -Text $sb.ToString()
    return $path
}

#endregion

Export-ModuleMember -Function *
