# Skin tones

Character Studio offers 44 skin tone swatches, light to deep (`packaging/character-reference/skin-tones.json`, also
compiled into `MHCharacter.monkTones` / `moreTones`).

- **Monk Skin Tone Scale (10 tones)**: by Dr. Ellis Monk with Google (skintone.google), CC BY 4.0. Credited in the
  app's character credits. Hex values: F6EDE4, F3E7DB, F7EAD0, EADABA, D7BD96, A07E56, 825C43, 604134, 3A312A, 292420.
- **More tones (34)**: colour values sampled from the solid backgrounds of skin-matched portrait grids (each portrait's
  background is set to that person's sampled skin colour). Only the median background colour of each square was
  taken; near-duplicates (ΔE < 3.5 in CIELAB) were merged and the rest sorted by lightness. No images are stored.

## How a swatch becomes skin

The app keeps the MakeHuman skin texture (pores, shading, lips) and scales its red/green/blue channels so the
texture's average colour lands on the swatch, with the same 0.8 studio exposure used for every skin (so light tones
don't read white under the key light). The texture is chosen by the swatch's depth (light, medium or deep) unless a
look sets `ancestry`, in which case the strongest heritage chooses it.

Skin tone is independent of face shape: `ancestry` (general face traits) and `skinHex` are separate fields.
