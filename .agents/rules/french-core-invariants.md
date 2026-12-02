---
trigger: always_on
description: Core linguistic, stable-ID, and dataset invariants for French Core Playground.
---

# French Core Playground — Data & Linguistic Invariants

1. **Stable Word IDs (`master_fr.db`)**:
   - `data_cache/master_fr.db` assigns permanent integer IDs (`1..N`) to French lemmas.
   - When scaling up (`--limit 5000`, `25000`, etc.) in `scripts/build_core_db.py`, NEVER use `--rebuild` on an existing release DB; always append new lemmas at `max(id) + 1` so existing SRS progress (`local_progress.json` / Firestore) never shifts or breaks.
2. **Storage & Git Hygiene**:
   - Never commit `data_cache/`, `*.db`, or raw downloaded dumps (`Lexique383.tsv`, `lemmas.csv`, `forms.csv`, `tatoeba/`).
   - Keep `assets/words/*.json` unencrypted during local development, and only encrypt to `.enc` when deploying to remote GitHub `api` branch or production builds.
3. **French Linguistics**:
   - Search (`DatabaseService`) must fold French diacritics (`é→e`, `ç→c`, `œ→oe`, `æ→ae`) while displaying true accented forms, gender/POS badges (`n.m.`, `n.f.`, `v.`, `adj.`), and IPA.
   - `HighlightText` must support French Unicode letters (`À-ÿœæ`), elisions (`l'`, `d'`, `qu'`, `j'`, `n'`, `s'`, `c'`, `m'`, `t'`), and resolve conjugated/inflected forms via `assets/data/lemma_map.json`.
   - TTS uses Microsoft Edge Neural French voices (`fr-FR-DeniseNeural` / `fr-FR-HenriNeural` and `fr-CA-SylvieNeural` / `fr-CA-JeanNeural`) with Google TTS (`tl=fr`) fallback.
4. **No Anti-Bot Bypass**:
   - Never attempt to bypass YouTube bot checks automatically. Use `scripts/index_youtube_fr.py` only with user-supplied `--cookies-from-browser` or `--cookies`.
