# DMX Studio Original Hair Texture Pack 1.0

These are original, procedurally drawn hair fibers for DMX Studio character hair cards. The atlases contain visible individual strands, thinner tips, loose fibers, and pigment variation. Use the swatches as material inputs for a hairstyle built from meshes or curves. The curl and coil tiles represent flattened locks, so the silhouette and volume of a finished curled hairstyle come from the shape and placement of its cards.

## Files

The six base-color atlases are soft black, espresso, chestnut, copper, warm blonde, and silver gray. Each is a 2048 × 2048 straight-alpha RGBA PNG. All share one 4-column × 2-row layout. Each tile is 512 × 1024 pixels.

| Map | Import | Use |
| --- | --- | --- |
| `*_basecolor.png` | sRGB RGB, linear alpha | Connect RGB to base color and alpha to coverage. Swap this texture to change hair color. |
| `opacity.png` | Non-Color | Exact standalone copy of base-color alpha, for pipelines that require their own opacity input. Use one alpha source. |
| `fiber_normal.png` | Non-Color | Subtle tangent-space detail in OpenGL/glTF +Y convention. |
| `roughness.png` | Non-Color | Optional starting roughness. Tune reflection under the actual stage lights. Metallic stays 0. |
| `strand_flow.png` | Non-Color | Optional two-channel direction for shaders that support variable anisotropy. Decode RG as `normalize(2 * RG - 1)` in local UV tangent and bitangent space. Blue is unused. |
| `root_tip.png` | Non-Color | Approximate position along the lock. Black is the root and white is the tip. Use it for optional tint blending or a root fade. Multiply by coverage if you use it outside the hair shader. |

Read `manifest.json` for stable names, map paths, and each tile’s rectangle. `rect_px_top_left` uses PNG row coordinates. `uv_min_max_bottom_left` uses Blender-style UV coordinates. The roots are near the top of each tile and strands run toward the bottom. For a local Blender UV `(s,t)` with `t=1` at the roots, map it to `u=uMin+s*(uMax-uMin)` and `v=vMin+t*(vMax-vMin)`. The exact tile bounds are in the manifest. Keep the UV rectangle slightly inset, typically two pixels per edge, and preserve the transparent gutters when resizing or repacking.

| Atlas row | Left to right |
| --- | --- |
| Top | Straight dense, loose wave, defined curl, tight coil |
| Bottom | Tapered straight, wispy hairline, curl edge, flyaways |

## Blender and DMX Studio integration

1. Inspect the project’s current hair mesh, material, export, and runtime loader paths. Preserve existing saved hairstyles and use the pack as an input to that pipeline.
2. Fit a scalp cap to the character. Build coverage with overlapping dense cards, placing their root ends inside the scalp outline. Curve card geometry over the head and along loose waves, curls, or coils. Overlap layers to show depth from front, profile, rear, and above. Keep hairline wisps and flyaways on separate, sparse cards.
3. In Blender, connect Base Color RGB and Alpha to Principled BSDF. Load the roughness and normal PNGs as Non-Color. Wire the normal through a Tangent Space Normal Map node and start at strength 0.35. Enable two-sided display for cards. In Blender 3.6, try Alpha Hashed for layered hair cards and set a matching shadow mode for preview.
4. For GLB export, keep alpha in the same RGBA image as base color. Inspect the exported glTF material's alphaMode, alphaCutoff when applicable, and doubleSided flag. Use a low starting cutoff around 0.25 for masked main cards if blend sorting is a problem. Confirm that sparse cards still retain fine ends at normal viewing distance. Use blending or dither for sparse cards if the runtime handles overlapping transparencies reliably. glTF metallic-roughness uses its green channel for roughness and blue for metallic. If packing the supplied grayscale roughness, copy it into green and set blue to zero.
5. Treat flow and root-tip maps as optional shader inputs. Standard glTF anisotropy textures use different channel semantics from this pack. Convert explicitly if using an extension or decode in a custom shader, then verify the direction of the highlight under a moving light. A runtime that only supports base color, alpha, normal, and roughness can omit the optional maps.
6. Test on the target Mac under warm front light, bright colored backlight, and low stage light. Check scalp coverage, alpha fringes, overlapping layers, visibility of thin ends at distance, and head motion. Preview the silver and blonde colors as well as black, since alpha artifacts can look different across colors.

The atlas uses straight alpha and extends near-edge RGB into the transparent area, which helps prevent dark fringes after filtering. Keep transparency during texture conversion. For lower-resolution copies, verify coverage after mipmapping. Test on a hairstyle mesh before committing performance or visual settings to the app.

## Provenance

Generated specifically for this pack from seeded procedural strand paths and authored color ramps. The textures do not incorporate stock hair images, photographs, scanned hair, or textures from another game.
