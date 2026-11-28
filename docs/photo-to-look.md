# Photo → character look

How a reference photo becomes a character look in DMX Studio. Looks live in
`packaging/character-reference/looks.json`. They appear in Character Studio under **Choose starter → From photos**
and in the stage's **Choose a character** menu.

## What is taken from a photo

| Taken | Not taken |
|---|---|
| Garment types and how they're worn (cap forward/backwards, tucked, open jacket…) | The person's face or identity: looks are never a likeness |
| Exact colours of each piece, hair colour | Logos, text, brand marks, prints |
| Skin tone (nearest swatch on the 44-tone scale), eye colour (nearest of 26 iris colours) | The photo itself (nothing from it is stored) |
| General face traits: a mix of the three heritage face shapes | Names: looks get generic names ("Teal Beanie Tweed") |
| Build and approximate height, hair length/texture, accessories, pose/energy | Anyone under 18 (adults only) |

## Method

1. **Read the photo top to bottom.** Note headwear, hair (length, texture, bangs, colour), eyewear, top layer(s),
   bottom, footwear, gloves and jewellery, then body build, stance and expression. Write a one-line `source` note.
2. **Sample colours** with the tool. Use small boxes on evenly lit areas, never on a highlight, shadow, logo, seam,
   lips, brows or makeup:
   ```
   python3 packaging/character-reference/look_tool.py sample PHOTO skin=x0,y0,x1,y1 skin_arm=… hat=… top=… --out /tmp/look
   ```
   Boxes are fractions of the image. **Always open the saved `-regions.png`** to confirm each box landed where intended.
   - Skin: use a lit cheek or forehead *and* a second area (forearm, neck). Skin under a cap brim or hat is in shadow
     and reads far too deep. Heavy makeup reads too pink. When two samples disagree, trust the lit, makeup-free one.
   - The tool reports the nearest 3 skin swatches: use the first unless it is clearly off.
   - Dark fabrics in low light read near-black; that is usually right for black garments.
3. **Find pieces** in the 297-piece library:
   ```
   python3 packaging/character-reference/look_tool.py find catalog.json top cardigan sweater
   ```
   Slots: `hat, hair, glasses, top, bottom, outfit, shoes, gloves, socks, wings`. One piece per slot. An `outfit`
   (suit, dress, jumpsuit) replaces both `top` and `bottom`. The app's fitted hats are better than library hats for
   these two: use `"accessory": "Top Hat"`, `"Baseball Cap"` or `"Baseball Cap (backwards)"` rather than a hat item.
   When a garment's texture has a white shirt front or collar, add ` keep-whites` to its tint so those stay white,
   but not when the garment fabric itself is white in the texture (e.g. *Suit Dinner Jacket*): it would stay white.
   Avoid *male casualsuit*/*caucasian male detailed* skin assumptions: check full-figure renders for bare arms.
4. **Face traits** (`ancestry`): weights for `african`, `asian`, `caucasian` MakeHuman face/body shapes, normalised
   by the app. They describe general shape only. Keep them approximate (0.1 steps).
5. **Write the look** into `looks.json` (full field list below), then check it:
   ```
   python3 packaging/character-reference/look_tool.py check catalog.json
   ```
6. **Render and compare** side by side with the photo: push to a branch; *Character renders (macOS)* renders every look
   (full figure + face) into `packaging/makehuman/app-review/look-*.png`. Fix what reads wrong (usually a colour that
   came out too dark under the studio light, or a piece that doesn't drape like the photo) and re-render.

## Look fields

```json
{
  "name": "Teal Beanie Tweed",
  "source": "one-line description of the reference",
  "appearance": {
    "bodyStyle": "Masculine | Feminine | Androgynous",
    "clothingStyle": "Casual | Rock Jacket | Punk | Glam | Formal | Fantasy | Base",
    "accessory": "None | Top Hat | Baseball Cap | Baseball Cap (backwards) | Glasses | Choker | Wings",
    "pose": "Performance", "role": "Vocalist | Guitarist | Bassist | Drummer | Keyboardist | Dancer",
    "skin": 2, "outfit": 0, "hairColor": 0, "hair": "Short | Long | Shaved | Swept | Spiked | Ponytail | Curly | Bald",
    "height": 1.82, "build": 1.0,
    "items": ["library piece names or ids; each replaces the automatic choice in its slot"],
    "tints": {"hat": "#066284", "top": "#8A7C74", "hair": "#1A1818"},
    "skinHex": "#854B37",
    "eyeHex": "#4E363B",
    "ancestry": {"african": 0.9, "caucasian": 0.1}
  }
}
```

`tints` keys are a slot name or a specific item id. The colour is multiplied into a neutralised copy of the fabric
texture, so weave and folds stay. `skinHex` should be a swatch from `skin-tones.json` (see `docs/skin-tones.md`).
