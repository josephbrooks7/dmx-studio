# Hair resources reviewed (2026-12-01)

Joseph's direction: use what we need, but build our own systems so DMX Studio doesn't rely on them afterwards.
So: ideas are written fresh in our code; only CC0 material may be used directly. Not legal advice.

| Resource | What it is | Licence | How we use it |
|---|---|---|---|
| Upliner/CharMorph | Blender character creator (MB-Lab based), particle hair, melanin-based hair colour | code GPL-3, character data AGPL-3 | idea: hair colour by melanin + per-strand random colour (our colour recipes) |
| kblood/CharacterCreator | Blender→web character generator: corrective morphs, XPBD cloth, clothing integrity tests | code GPL-3 (MIT up to commit 0d78054); generated assets CC0 | ideas: automated clothing-penetration tests, cloth sim, skeleton follows morphs |
| GixoXYZ/BlenderGBHTool | Blender hair: strands, stylized, cards; braids, curls, rolls; card textures; hair rigging | GPL-2.0-or-later | ideas: braid / curl / roll generators |
| PurgatoryMP/Hair-Card-Generator | standalone hair-card trim-sheet generator (clumps, waves, frizz, tip breakup, root-mid-tip colour, braids) | GPL-3 | ideas → our own `packaging/hair/strand_generator.py` |
| Strands2Cards (Tojo, Hu, Umetani, Li — SIGGRAPH Asia 2025) | strands → hair cards: wisp clustering, per-wisp textures, differentiable card fitting | code has no licence (all rights reserved) | idea: textures shaped per lock |
| DiffHairCard (arXiv 2505.18805) | automatic hair-card extraction with differentiable rendering | paper | idea, as above |
| PERM (c-he/perm) | parametric strand hair model (guide strands + detail), trained on Hair20k | code MIT; data/checkpoints non-commercial | idea only (guides + residual detail) |
| USC-HairSalon, Hair20k | strand hair datasets | research/evaluation only, no redistribution | not usable |
| DiffLocks (MPI) | 40K synthetic hairstyles, single-image hair | non-commercial research/education/artistic; commercial via Meshcapade | not used (ask first) |
| "Hair Alphas For Days" (OwlishMedia, OpenGameArt) | ~85 hair alphas, 2048 px, curly/wavy/straight/clumps/tufts | CC0 | may import as an extra pack (credited) |
| StrandKit, Fiberbake (Superhive) | paid Blender hair tools (1A–4C systems, edge hairs, baked cards) | commercial licences | optional purchase by Joseph |
| wigs.com | wig construction, per-zone lengths, colour recipes | reference | docs/wig-reference.md |
| Joseph's texture reference | texture traits, 1A–4C geometry, zones, acceptance tests | his document | docs/hair-texture-reference.pdf |
