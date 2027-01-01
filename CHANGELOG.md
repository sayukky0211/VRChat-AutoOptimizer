# Changelog

## 1.0.0 — 2027-01-01

First release.

- Single-file `VRChatAutoOptimizer.exe`: download and double-click; a menu offers optimize / scan only /
  restore. Built from this source by GitHub Actions on every `v*` tag, with SHA-256 checksums.

- Full device scan: OS, CPU, RAM (size / type / speed), GPUs (exact VRAM, driver date), primary display
  (current and maximum refresh rate), power plan / battery, cache drive (SSD/HDD, free space),
  VR runtimes (SteamVR and its render resolution, Meta Quest Link, Virtual Desktop), headset model and play
  mode from VRChat's log, Windows gaming settings, and VRChat's stored settings.
- GPU and CPU ranks (0–4) with VRAM / RAM caps and a VR adjustment.
- Real load measurement: started while VRChat runs, it samples GPU load and VRAM for 30 seconds and moves
  the graphics rank down (overloaded: nothing is raised) or up (clear headroom) to fit the actual PC.
- Optimizes anti-aliasing, shadows, pixel lights, particle physics, LOD, mirror resolution, particle limiter,
  desktop FPS limit, avatar culling, heavy-avatar blocking, cache size / expiry, F12 screenshot resolution,
  background recording and the GPU used by VRChat on hybrid-graphics PCs.
- In VR, anti-aliasing is capped at x2 on 8 GB GPUs and is never raised while SteamVR's resolution is raised
  by hand. Windows Game Mode is left as the user set it.
- Byte-exact backup and restore, plus a full `.reg` export of VRChat's settings.
- Recommendations for things that should be changed by hand.
- Japanese and English UI. Works on Windows PowerShell 5.1 and PowerShell 7.
