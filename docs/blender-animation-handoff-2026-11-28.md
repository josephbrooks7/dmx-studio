# Blender animation handoff — 2026-11-28

## Source status
Latest locally listed source is `DMX_Original_Preview_v045.blend` (~392 MB), under `~/DMX-Studio-Assets/Characters/`. Preserve it; use a new version for edits. Earlier conversation reports 18 original clips and a 22-bone rig, but these counts and exact bone/action names must be verified using the Blender audit. No binary assets are included in this commit.

## Integration priority
- Audit armatures, actions, NLA strips, frame ranges, FPS, rest transforms, skin weights and male/female compatibility. Export a machine-readable manifest and actual clips from Blender; record provenance and redistribution rights for every bundled asset (repository is public).
- Use the existing runtime animation/import pipeline where possible. First ship verified neutral idle with natural breathing, then relaxed weight shifts, alert/head glances, stage waiting and optional BPM-driven performance idle. Keep independent deterministic phase offsets per character and smooth crossfades; do not restart animation on appearance edits or view changes.
- Retarget by verified bone mapping, rest orientation and limb proportions. Preserve body morphs and garments; prevent hand/hip/thigh intersections on both male and female variants; test wide hips, muscular builds and fitted clothes. Use foot locking/IK where supported; avoid foot slide and root drift for in-place idles.
- Export individual named clips with explicit duration, sample rate, looping, root-motion policy, rig version, source revision and asset checksum. Choose format supported by the actual DMX runtime after inspection; validate export/import round trip. Keep a static fallback for missing/incompatible clips.
- Keep original .blend files in versioned local backup or approved large-asset storage; do not commit large binaries through normal Git. Only publish assets with verified rights; use an approved private/local workflow for restricted source assets.
- Add tests for clip discovery, looping, crossfades, body retargeting and no audio interruption when switching stage/editor. Capture actual male/female animation previews, including side view and hand clearance; confirm packaged assets load in a clean macOS build. Do not report animations as shipped until verified in the app.

## Next release gate
Coordinate with ongoing character development to avoid competing builds. Start with one verified exported idle and connect it to Character Studio and stage performers, then expand the library. Preserve saved shows and existing character appearance. Documentation alone is not animation implementation.
