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
