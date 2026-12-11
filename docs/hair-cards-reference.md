# Hair cards — references Joseph shared (2026-11-30)

1. Conan Exiles modding wiki, "creating hair textures" (https://www.conanexiles.com/wp-content/wiki/1441726568.html)
   - Strands grown and styled in clumps on a planned sheet; baked to normal / height / AO / colour-ID maps.
   - _D map: R base colour overlay, G root mask (blend into scalp), B height, A opacity; _Shift map: per-strand
     colour ID driving the hair shader's tangent shift (per-strand highlight variation).
   - Card layers: primary, secondary, tertiary; wider frizz cards break the silhouette; small root cards blend
     the hairline; plan sheets for reuse (short cards on long sheets for fringes).
   - Strand thickness: too thick reads cartoonish, too thin disappears / looks wiry.
2. gamesartist.co.uk "Realistic hairstyle" (https://gamesartist.co.uk/realistic-hairstyle/)
   - Sheet dense on one side, sparse on the other: dense strands for base layers, sparse/single hairs for detail.
   - 3 cards per set, 2 per flyaway; stacked sets avoid the helmet look; big shapes first, silhouette breakup and
     flyaways last; avoid cards crossing.
   - Diffuse greyscale, low contrast; specular = noise with a vertical directional blur.
   - Anisotropic primary and secondary highlights: first lighter, second darker and shifted toward the roots;
     change highlight colours with the hair colour. Consistent strand direction in the texture (vertical).
   - Fit cards tightly to the texture (little transparent waste); early layers need little transparency.
   - AO and a slight top-down gradient in vertex colours (cards reuse texture, so gradients live in the mesh).

The example images on those pages belong to their authors; DMX Studio ships only its own generated sheet
(packaging/hair/gen_hair_sheet.py).
3. Polycount wiki / threads on hair technique: bend hair-card vertex normals toward a smooth volume so cards shade
   as one mass; alpha sorting needs cut-out / alpha-to-coverage / careful ordering; keep alpha to where needed.
4. 80.lv, CGMA student project "voluminous hair" (Jeff Hindsbøl Hansen): build inside-out — fully opaque base
   planes first, then lighter intertwined cards; locks as tent-shaped clusters of 3–5 cards (opaque base + two
   lighter on top); 2 cards per transparency level; ~3 clumping passes (large clumps, then sub-clumps); root map
   black at the root to white a little further down; ID map in 5 grey levels; a final near-single-strand layer
   of flyaways.
5. Marcin Cecot, "Behind-the-ear tuck hairstyle – hair for games" (ArtStation, artstation.com/kar), shared
   2026-12-11 with the note that DMX Studio's hair "is not at an acceptable or usable level". Technique only:
   - Strand atlas as a ladder: single strands → small wisps → medium locks → dense clumps → a solid base block;
     every card tapers to soft, broken tips (never a straight cut or a hard card edge). Maps: normal/flow, root
     (dark at the scalp end), ID/variation, alpha.
   - Cards are many narrow ribbons following curved guides, dense underneath and sparse on top, all lying close
     to the head; silhouette broken by flyaways and stray single strands.
   - Vertex colour holds baked AO, hand-adjusted and kept subtle: under-layers and roots darker, top layers lighter
     (adds depth without darkening the whole mass).
   - Result to aim for: visible roots darker than lengths, a clean part, lighter ends, soft highlights that follow
     the strands, no scalp showing except at the part.
   (Images belong to the artist; not copied into the app.)
6. realtimehair.com, "Textures for real-time hair" and a hair-for-games walkthrough (shared 2026-12-11), plus a
   short-men's-hair breakdown (artstation.com/marizatorska) with front/back/side/top photo refs and a quality bar:
   - Full map set per strand sheet: Alpha, Depth/Height, Unique ID (per-strand colour variation), Root gradient
     ramp (root colour), plus Mask, Normal, AO, Depth Profile (vertical streak noise driving specular) and Flow
     (strand direction in R/G: 50/50 = no movement). DMX Studio's sheet covers alpha, root, height, variation,
     shift and AO; Flow and Normal are the missing ones.
   - Sheet layout: one big dense block (base layer) beside progressively sparser clumps, single strands, and a row
     of short wispy cards (hairline, flyaways, nape fuzz).
   - Plan the silhouette first with a quick low sculpt (hair volume), then lay cards on and along it; the sculpt
     also fixes strand flow and card widths. Cards near the scalp are many and narrow; a ~9k-triangle card mesh
     can reach a convincing medium-length style.
   - Short men's styles: check front, back, side AND top views; the nape and the area around the ears have to
     taper into short fuzz, never a hard edge or bare painted cap.
   - Cards vs strands (EA sports comparison): strand hair reads lighter and softer at the edges; cards must fake
     that with soft alpha tips and lighter, sparser outer layers.
7. Andrew Giovannini, "Tips & Tricks on Hair for Games" (80.lv / Medium, CGMA Hair Creation for Games; shared
   2026-12-11). Pipeline and order of layers:
   - Clump textures: groomed clumps (density, clumping, length variation, noise, curl, waviness), splines turned
     into thin tube geometry and baked flat onto a plane to make the card maps; strands taper and have uneven,
     cut tips.
   - Each lock = 2–3 cards together (a small tent / V in cross-section, not one flat ribbon); edge loops only where a
     card bends or twists.
   - Layers in order: BASE (opaque, blocks the whole flow, full scalp coverage) → BREAKUP 1, BREAKUP 2 (less opaque
     each, following the base flow but breaking it up) → TRANSITION & FLYAWAY (hairline transitions, stray hairs).
     The same order works for short men's slick-backs: base, breakup, then a soft hairline/temple transition.
   - Stacked layers inflate the volume: check the silhouette after each layer and pull it back in (lattice).
   - AO baked into card vertices layer by layer for depth.
8. Short men's cut turnaround and strand-atlas sheets (shared 2026-12-11):
   - Target cut: volume on top swept up and back from the front, sides and back tight and tapered round the ears,
     a soft short fuzz at the nape (no hard line), a crown whorl seen from above, darker roots and lighter tips.
   - Atlas laid out as a ladder: dense base blocks → sparser clumps → single strands, plus a bottom row of short
     wispy cards for hairlines and nape. Maps: Alpha, Diffuse, Id, Depth, Root, Flow, Mask, AO, Normal. Card grids
     fitted tightly to the scalp in Maya.

## How HairCore builds short cuts (`shortLock`, fix/character-audit-454)
- Each lock: a flat BASE card on the path (dense tile, narrow at the root, tapered) → BREAKUP 1, a 2-card tent
  lifted 1.2 mm → BREAKUP 2, a smaller tent from a jittered root → a fine FLYAWAY card a few mm above. Very short
  paths get no base card (a short dense card is an opaque dark chip).
- Hairline locks: no base or tents (each lock's dense root read as a separate wedge: a comb), just a sparse tuft
  card plus fine transition strands. Nape: short transition cards, locks stop at the nape line and at the ears.
- Back and sides flow down and out from the crown; the volume tapers to the skin below the temples and toward the
  tips. Long nape wisps are off for short cuts and afros.
- The scalp cap under the hair is a smooth alpha fade starting ~8 mm inside the hairline (the old dither read as a
  dark speckled band). The downy nape fuzz stays within 1.5 cm of the hairline.
