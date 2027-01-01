# Settings reference

What VRChat Auto Optimizer reads and writes, what every value means, and **how each meaning was established**.
Values marked *inferred* are educated guesses that have not been confirmed one by one; the optimizer only
writes them where a wrong guess would still be harmless and reversible. Help confirming them is very welcome
(see [How to verify a mapping](#how-to-verify-a-mapping)).

## Where VRChat keeps its settings

| What | Where | Notes |
|---|---|---|
| In-game settings | `HKEY_CURRENT_USER\Software\VRChat\VRChat` | Unity *PlayerPrefs*. VRChat writes them when it exits, so the optimizer refuses to write while VRChat is running. |
| Advanced settings | `%USERPROFILE%\AppData\LocalLow\VRChat\VRChat\config.json` | [Officially documented](https://docs.vrchat.com/docs/configuration-file). VRChat does not create it. |
| Launch options | Steam → VRChat → Properties | [Officially documented](https://docs.vrchat.com/docs/launch-options). The optimizer only suggests them. |

### PlayerPrefs storage format

- Value name: `<key>_h<hash>`, where `hash` is Unity's 32-bit djb2 variant: start at `5381`, then for every
  UTF-8 byte `hash = (hash * 33) XOR byte`. Example: `FPS_LIMIT` → `FPS_LIMIT_h3202401354`.
- `int` → `REG_DWORD` (4 bytes).
- `float` → `REG_DWORD` holding **8 bytes** (an IEEE-754 double). .NET cannot write this, which is why the
  module uses `RegSetValueEx` directly.
- `string` → `REG_BINARY`, UTF-8 followed by a NUL byte.

The optimizer **only changes values that already exist** and always writes them back with the same type and size.
If VRChat has never been started, there is nothing to change and the tool says so.

## PlayerPrefs written by the optimizer

"Verified" means the registry value was matched against the settings VRChat itself prints into
`output_log_*.txt` (the *User Settings Info* block and the `[SettingsManager] ... set to:` lines), VRChat build 2026.4.x.

| Key | In-game setting | Values | Confidence | Written at |
|---|---|---|---|---|
| `VRC_ADVANCED_GRAPHICS_ANTIALIASING` | Graphics → Anti-Aliasing | MSAA sample count: `1` = Disabled, `2` = x2, `4` = x4, `8` = x8 | **Verified** (`1` ↔ log `Antialiasing: x1`; the High preset logs `x4`) | all ranks; in VR capped, see below |
| `SHADOW_QUALITY` | Graphics → Shadows | `0` Low, `1` Medium, `2` High | High = `2` observed under the High preset; Low/Medium *inferred* | all ranks |
| `PIXEL_LIGHT_COUNT` | Advanced → Pixel Light Count | `0` Off, `1` Low, `2` Medium, `3` High | High = `3` observed under the High preset; others *inferred* | all ranks |
| `PARTICLE_PHYSICS_QUALITY` | Advanced → Particle Physics Quality | `0` Low, `1` Medium, `2` High | **Verified** High = `2`; others *inferred* | all ranks |
| `LOD_QUALITY` | Graphics → Level of Detail | `1` = High | **Verified** (log `Lod Quality set to: High` ↔ `1`). The order is *not* 0/1/2 = Low/Medium/High, so the optimizer only ever writes High. | ranks 1–4 |
| `VRC_MIRROR_RESOLUTION` | Graphics → Mirror Resolution | `0` = Full | **Verified** (`0` ↔ log `Mirror resolution: Full`). Other values unknown, so only Full is written. | ranks 3–4 |
| `VRC_LIMIT_PARTICLE_SYSTEMS` | Advanced → Particle Limiter | `0` Off, `1` On | **Verified** (`0` ↔ log `Limit particle systems: False`) | all ranks |
| `FPS_LIMIT` | Graphics → FPS Limit | 10–240 ([wiki](https://wiki.vrchat.com/wiki/Settings)) | Name and range | desktop only |
| `currentShowMaxNumberOfAvatarsEnabled` | Avatars → Avatar Culling → Maximum Shown Avatars (toggle) | `0` / `1` | *inferred* from the name | avatar ranks 0–3 |
| `avatarProxyShowMaxNumber` | Maximum Shown Avatars (count) | 0–80 | *inferred* (default `80` = wiki maximum) | avatar ranks 0–3 |
| `VRC_AVATAR_PERFORMANCE_RATING_MINIMUM_TO_DISPLAY` | Avatars → Block Poorly Optimized Avatars | SDK `PerformanceRating`: `1` Excellent … `4` Poor, `5` Very Poor. `5` shows everything; `4` hides Very Poor. | **Verified** `5` ↔ log `Performance rating minimum to display: VeryPoor` | avatar ranks 0–1 (only tightened, never loosened) |
| `VRC_IMPOSTOR_WHEN_AVAILABLE` | Avatars → Use Impostor as Fallback | `0` / `1` | *inferred* | together with blocking |

### Anti-aliasing in VR

MSAA cost grows with the render resolution, and VR renders two large images, so in VR the rank's
anti-aliasing value is capped:

- **8 GB of VRAM or less → at most x2.**
- **SteamVR render resolution raised by hand to 120 % or more → at most x2, and never above the user's
  current value.** Supersampling already smooths edges; paying for both is the heaviest combination.
  The value is read from `<Steam>\config\steamvr.vrsettings` (`steamvr.supersampleManualOverride` and
  `steamvr.supersampleScale`, a pixel-count multiplier: `1.5` = 150 %). Without the manual override SteamVR
  chooses the resolution itself and the stored scale is ignored.

Why: in testing with an 8 GB card, a Quest-class headset and SteamVR at 150 % by hand, raising anti-aliasing
from off to x4 kept the GPU at 99 % with 7.5 of 8 GB VRAM in use, alone in an empty world. Setting it back to
off brought the GPU to about 60 % and VRAM to 6.9 GB.

### Read but never written

| Key | Why |
|---|---|
| `VRC_ADVANCED_GRAPHICS_QUALITY` (`"Low"`, `"Medium"`, `"High"`, `"Custom"`) | The preset is not re-applied at start-up: VRChat kept a changed anti-aliasing value under the `High` label across restarts, so individual values can be written without touching the preset. Pressing a preset in-game *does* overwrite them. |
| `UnityGraphicsQuality`, `FPSType`, `Screenmanager *` | Meaning of the numbers not confirmed; not needed. |

## config.json keys written

| Key | Rule | Official limits |
|---|---|---|
| `cache_size` | 50 / 80 / 120 GB when the cache drive has ≥ 100 / 200 / 400 GB free. Never lowered. | GB, ≥ 30, default 30 |
| `cache_expiry_delay` | 30 / 60 / 90 days with the same thresholds. Never lowered. | days, ≥ 30, default 30 |
| `screenshot_res_width` / `screenshot_res_height` | 3840 × 2160 at graphics rank 3–4 with ≥ 8 GB VRAM, only if not already set | 1280–3840 / 720–2160 |

All other keys in an existing `config.json` are preserved. The file is written as UTF-8 without BOM.
If the existing file is not valid JSON it is left alone.

## Windows settings written (per-user, reversible)

| Setting | Registry | When |
|---|---|---|
| Background recording | `HKCU\Software\Microsoft\Windows\CurrentVersion\GameDVR\HistoricalCaptureEnabled = 0` | only if it is `1` |
| GPU for VRChat | `HKCU\Software\Microsoft\DirectX\UserGpuPreferences\<path to VRChat.exe> = GpuPreference=2;` | only on PCs with both integrated and dedicated graphics; other flags in the value are kept |

Nothing under `HKEY_LOCAL_MACHINE` is written, so no administrator rights are needed.
Hardware-accelerated GPU scheduling, power plans, BIOS memory profiles, SteamVR resolution and headset streaming
settings are only *reported* as recommendations. The HAGS hint follows
[VRChat's own troubleshooting article](https://help.vrchat.com/hc/en-us/articles/10292084930323-I-m-experiencing-performance-issues-heavy-frame-drops),
which lists turning it off for frame drops.

**Game Mode is never changed.** VRChat's guidance does not mention it, there is no reliable evidence that it
helps VR (it favours the foreground game over the SteamVR and streaming processes VR also depends on), and an
explicit `AutoGameModeEnabled = 0` means the user turned it off on purpose.

## Load measurement

Specs only go so far: two PCs with the same GPU can run VRChat very differently (headset resolution,
SteamVR / Virtual Desktop settings, worlds, drivers). When the tool starts while VRChat is running it offers to
sample the real load once a second for 30 seconds (`-MeasureSeconds`, 10–300).

- **Source**: `Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine` (3D engine utilisation, summed per
  adapter) and `..._GPUAdapterMemory` (`DedicatedUsage`), the WMI classes behind Windows' GPU counters.
  They work for NVIDIA, AMD and Intel and on any Windows language. The adapter with the most VRAM in use is taken.
  3D utilisation covers every process, so SteamVR's compositor and streaming apps are included.
- **Stored** in `%LOCALAPPDATA%\VRChatAutoOptimizer\measurement.json`: time, play mode (VR if SteamVR /
  Oculus server is running), GPU name, average and 90th-percentile GPU %, peak VRAM. Used for 14 days.
- **Rules** (graphics rank only; avatars are CPU-bound and not judged by GPU load):

| Measurement | Effect |
|---|---|
| GPU p90 ≥ 95 % or VRAM ≥ 92 % of the card | rank − 1, and **no graphics setting is raised** above its current value; LOD / mirror are left alone |
| GPU average < 20 % | ignored (headset asleep, menus, alt-tabbed) |
| GPU p90 ≤ 65 % and VRAM ≤ 75 % | rank + 1, never above the hardware rank (GPU rank with VRAM cap, without the VR step) |
| otherwise | no change |
| different play mode or GPU than now | ignored |

The VR anti-aliasing caps above still apply after a rank increase.

## Ranks

- **GPU rank**: relative score from [`src/data/gpus.json`](../src/data/gpus.json) (RTX 4090 = 100; laptop GPUs × 0.75)
  → rank 4 ≥ 65, 3 ≥ 40, 2 ≥ 24, 1 ≥ 12, else 0. Unknown models are estimated from VRAM.
  VRAM caps: < 4.5 GB → max 1, < 6.5 GB → max 2, < 8.5 GB → max 3.
- **CPU rank**: X3D → 4; Intel 12th gen+ i7/i9 and Core Ultra 7/9 → 4, i5 → 3; Ryzen 7000/9000 R7/R9 → 4, R5 → 3;
  Ryzen 5000 → 3; older parts lower; laptop parts (U/H/HS/P/G7) −1. RAM caps: < 12 GB → max 1, < 24 GB → max 2.
- **VR**: both ranks −1 (two eyes, 72–120 Hz frame budget).
- Targets per rank: [`src/data/profiles.json`](../src/data/profiles.json).

## How to verify a mapping

1. Close VRChat. Open PowerShell and dump the values you care about:

   ```powershell
   $k = Get-Item 'HKCU:\Software\VRChat\VRChat'
   $k.GetValueNames() | Where-Object { $_ -match '^(SHADOW_QUALITY|PIXEL_LIGHT_COUNT|LOD_QUALITY|VRC_MIRROR_RESOLUTION)_h' } |
       ForEach-Object { '{0} = {1}' -f $_, $k.GetValue($_) }
   ```

2. Start VRChat, change exactly one setting, close VRChat, and dump again.
3. Open an issue (or a pull request against this file) with the setting, the in-game label and the number.
