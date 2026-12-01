# Graphics settings & performance (plan and status)

Joseph's brief (2026-11-30): a Settings window with graphics presets so DMX Studio runs on older Macs (2015 iMac,
Intel Iris Pro 6200, macOS Monterey) and looks its best on newer ones. Built in stages; every control in the window
is tagged **Implemented**, **Partial** or **Planned** — nothing planned is shown as working.

Rules kept throughout: visual settings never change DMX values sent to real lights, audio, MIDI or song timing
(audio and DMX run on their own clocks, not the frame rate); lowering quality never changes a character's body,
face, hairstyle or clothing, or a venue's dimensions and positions; settings are stored per computer (UserDefaults
`graphicsSettings.v1`) and are never put in sessions or synced; profiles can be exported/imported by hand.

## Stage status

| Stage | Status |
| --- | --- |
| 1. Settings window and local preferences | **Done**: gear icon in the top bar and ⌘, ; categories General, Graphics & Performance, Characters & Animation, Audio, DMX & Lighting, Display, Asset Library & Storage, Remote Devices, Advanced, Diagnostics (several are placeholders, tagged Planned); saved automatically; Reset to Defaults, Restore Recommended, export/import profile |
| 2. Hardware detection and presets | **Done**: model, CPU/architecture/cores, memory, GPU (Metal device, unified memory, working set), macOS, display, free storage; presets Very Low … Cinematic, Custom, Automatic (recommended from the hardware; Intel integrated GPUs → Low / Very Low); changing a setting switches to Custom |
| 3. Texture resolution and caching | Planned (hair packs already ship a 2K copy of 4K sources) |
| 4. Mesh LOD and asset metadata | Planned |
| 5. Character, hair and clothing optimisation | **Partial**: hair card density, soft hair edges, flyaways/hairline fibres, idle animation |
| 6. Venue and lighting optimisation | **Partial**: bloom/HDR, ambient occlusion, environment reflections, dynamic light pools |
| 7. Benchmark and adaptive mode | Planned (locks are stored already) |
| 8. Mode-specific profiles | Planned |
| 9. Live performance protection | **Partial**: "lighter rendering during a show" (effects drop while a song plays); audio/DMX were already independent of the frame rate |
| 10. Compatibility testing and release | Ongoing per release |

Display: maximum frame rate (15–120, Unlimited), anti-aliasing (Off / 2× / 4×) and the performance overlay
(SceneKit statistics: FPS, frame time, draw calls, triangles) are implemented. Diagnostics shows the hardware report and
exports it with the settings in force.

Code: `Sources/DMXStudio/GraphicsSettings.swift` (store, presets, hardware, window); the stage applies settings in
`Stage3D.Coordinator.applyQuality`; hair reads them in `HairCards.swift` / `HairRealism.swift`.
