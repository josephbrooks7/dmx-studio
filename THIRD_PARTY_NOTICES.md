# Third-party models and assets in DMX Studio

DMX Studio runs these on your Mac (nothing is sent anywhere). Each is used under its own licence.

## Stem splitting (High Quality)
- **Demucs** (htdemucs_6s and the htdemucs_ft drums, bass and vocals specialists) by Meta AI Research
  (Alexandre Défossez et al.). MIT licence. https://github.com/facebookresearch/demucs
  Converted to Core ML by DMX Studio's build (packaging/export_demucs.py).
- **UVR-MDX-NET Karaoke 2** (lead vs backing vocals) by the Ultimate Vocal Remover developers,
  Anjok07 and aufr33. Released under the MIT licence with a request to credit UVR and its developers.
  https://github.com/Anjok07/ultimatevocalremovergui — model file from https://github.com/TRvlvr/model_repo,
  checked against python-audio-separator (MIT, nomadkaraoke) as the reference implementation.
  Converted to Core ML by packaging/export_karaoke.py.

Ideas (not code) were also taken from python-audio-separator, Ultimate Vocal Remover, StemDeck,
StemRoller and the StemSplit projects: per-part specialist models, overlapping windows and
"Min Spec / Max Spec" ensembling (measured in packaging/eval_stems.py before being used).

## Lyrics
- **whisper.cpp** (ggml models of OpenAI Whisper) by Georgi Gerganov and contributors. MIT licence.
  https://github.com/ggerganov/whisper.cpp

## Characters
- **MakeHuman Community assets** (base body, skins, clothes, hair, shoes, accessories): each pack is
  CC0 or CC-BY 4.0 as listed in packaging/makehuman/packs.txt; CC-BY items keep their author credits
  in the character library. https://static.makehumancommunity.org/assets/assetpacks.html

## DMX Studio Original Hair Texture Pack 1.0
Provided by Joseph Brooks for DMX Studio (2026-11-30): original, procedurally drawn hair fibres; no stock, scanned
or third-party textures (pack provenance note). Bundled at CharacterReference/hair-packs/dmx-original-1.
