# DMX Studio 4K Hair Source Atlas

## Five layer roles

| Layer | Place it |
| --- | --- |
| Base Layer | Closest to the scalp. Use the most opaque cards to establish coverage. |
| Primary Layer | Build the main locks and establish the direction of the hairstyle. |
| Secondary Layer | Add narrower, overlapping locks and break up repeated shapes. |
| Tertiary Layer | Soften the hairline and refine the ends with lightweight tufts. |
| Flyaways | Place isolated strands sparingly at the silhouette. The edge atlas also supplies short wisps and hooks. |

Use the role and tile bounds in `manifest.json`. All five layers share one atlas and can use one material. See `Layer_Map_Preview.png` for the matching map channels on representative cards.

## Maps

The 16-bit height map stores normalized strand microrelief from the same height field as the normal map. Keep displacement disabled for real-time cards. If a close-up shader uses height, start with subtle relief and mask it with coverage. The occlusion map approximates strand-local shadowing from overlapping and nearby fibers. It does not include occlusion cast by the head or neighboring cards. Apply it lightly to ambient lighting and keep it out of base color where the renderer supports separate AO.

## Atlas layout

Sixteen original fiber swatches arranged in eight columns by two rows. The 4096 × 4096 maps were rendered from procedural fiber paths at source resolution. The palette is espresso, copper, warm blonde, silver gray, rose, and teal.

Each color PNG has straight alpha. Normal, roughness, root-to-tip, and flow maps share the same layout. Use sRGB for RGB color and linear sampling for alpha and data maps. Normal is tangent-space +Y. The manifest gives top-left PNG rectangles and bottom-left UV bounds. Roots are at the top of each tile.

The thicker opacity option expands the width of the same strands. Use it in place of embedded alpha for fuller strands. The existing normal map follows the baseline fiber edges.

The separate 2048 × 1024 edge-opacity atlas supplies temple sweeps, nape wisps, hooks, hairline curls, S-curves, crossing loops, split ends, and a single flyaway. Pair its alpha with a tinted material on small cards and use sparingly near the silhouette. This atlas has its own UV rectangles in the manifest.

These source maps are for authoring and close-up review. The app patch uses a lighter 2K atlas with a reserved scalp UV region. Preserve that region and the shipped UVs if integrating a new map. The turntable shows the separate Layered Brunette prototype under Blender lighting.

The color, normal, height, and occlusion maps come from original procedural fibers generated for DMX Studio.
