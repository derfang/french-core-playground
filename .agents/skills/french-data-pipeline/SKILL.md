---
name: french-data-pipeline
description: Run, audit, and scale the French Core Playground lexical & media dataset (1,000 -> 30,000 lemmas) locally or via GitHub Actions.
---

# French Data Pipeline Skill

Use this skill whenever extending, repairing, or exporting the French vocabulary dataset in `scripts/`.

## Pipeline Order

Run scripts from the repository root (`c:\Users\PADIDAR\Desktop\task\Franch equivalent of word down`):

1. **Core Registry (`scripts/build_core_db.py`)**
   - Combines `data_cache/Lexique383/Lexique383.tsv` (`0.75 * freqlemfilms2 + 0.25 * freqlemlivres`) and `data_cache/verbarium/lemmas.csv` + `forms.csv`.
   - **Scaling**: Pass `--limit 5000` (or `25000`) **without** `--rebuild` so existing IDs `1..1000` remain permanently locked.
2. **French Wiktionary Enrichment (`scripts/enrich_wiktionary.py`)**
   - Queries `fr.wiktionary.org/w/api.php` in 50-title batches (with `1.5s` delay and 429 retry backoff), caching raw wikitext in `data_cache/wiktionary_1000.json`.
   - Repairs closed-class function words (`je`, `ne`, `la`, `au`, `notre`, `leur`, etc.), fills missing IPAs, and extracts synonyms, antonyms, homophones, and expressions.
3. **Quotes & Images (`scripts/ingest_quotes_images.py`)**
   - Pulls ~135 French/francophone authors from `fr.wikiquote.org` (`data_cache/wikiquote_authors.json`) and matches quotes against `word_forms`.
   - Fetches 500px Wikimedia Commons thumbnails via `fr.wikipedia.org` `pageimages` (`data_cache/wikipedia_images.json`) with `2.2s` batch pacing.
4. **Native Spoken Audio Sentences (`scripts/ingest_tatoeba.py`)**
   - Streams `fra_sentences_with_audio.tsv.bz2` and `fra_sentences.tsv.bz2` from Tatoeba to attach verified native-speaker MP3 sentences (`https://audio.tatoeba.org/sentences/fra/{id}.mp3`).
5. **Optional YouTube Subtitle Indexer (`scripts/index_youtube_fr.py`)**
   - Run locally with user browser cookies (`--cookies-from-browser chrome`) to index timestamped French `json3` subtitles into `word_videos`.
6. **Export Bundle (`scripts/export_bundle.py`)**
   - Generates `assets/word_dictionary.json`, `assets/data/frequency_ranking.json`, `assets/data/lemma_map.json`, `assets/lists/*.json`, and `assets/words/{id}.json`.
   - Verify `Words missing example: 0` in the audit summary.

## Scaling Remotely via GitHub Actions

Once pushed to GitHub, trigger `.github/workflows/build_fr_database.yml` on `ubuntu-latest`:
```powershell
gh workflow run build_fr_database.yml -f limit=5000
gh run watch
```
Download the resulting `master_fr.db` from the `database-latest` release or workflow artifacts.
