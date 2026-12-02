#!/usr/bin/env python3
"""
ingest_tatoeba.py — Phase 1 Step 4: Tatoeba French Spoken Sentences + Native Audio

Downloads `fra_sentences.tsv.bz2` and `fra_sentences_with_audio.tsv.bz2` from
Tatoeba's French export directory, matches natural everyday French sentences
with native-speaker MP3 recordings (`https://audio.tatoeba.org/sentences/fra/{id}.mp3`)
to our 1,000 lemmas, and stores them in `master_fr.db` (`word_audio_sentences`).
"""

import bz2
import os
import re
import sqlite3
from collections import defaultdict
import requests

DB_PATH = "data_cache/master_fr.db"
TATOEBA_DIR = "data_cache/tatoeba"
BASE_URL = "https://downloads.tatoeba.org/exports/per_language/fra"
TOKEN_RE = re.compile(r"[a-zàâäéèêëîïôöùûüÿçœæ]+", re.IGNORECASE)


def download_if_needed(filename: str) -> str:
    os.makedirs(TATOEBA_DIR, exist_ok=True)
    path = os.path.join(TATOEBA_DIR, filename)
    if os.path.exists(path) and os.path.getsize(path) > 1000:
        return path
    url = f"{BASE_URL}/{filename}"
    print(f"Downloading {url}...")
    r = requests.get(url, stream=True, timeout=30)
    r.raise_for_status()
    with open(path, "wb") as f:
        for chunk in r.iter_content(chunk_size=1024 * 256):
            f.write(chunk)
    print(f"  Saved {path} ({os.path.getsize(path)} B)")
    return path


def main():
    audio_bz2 = download_if_needed("fra_sentences_with_audio.tsv.bz2")
    sent_bz2 = download_if_needed("fra_sentences.tsv.bz2")

    audio_ids = {}
    with bz2.open(audio_bz2, "rt", encoding="utf-8") as f:
        for line in f:
            parts = line.rstrip("\n").split("\t")
            if parts and parts[0].isdigit():
                sid = int(parts[0])
                username = parts[1] if len(parts) > 1 else ""
                # Tatoeba stores audio under sentence id when username != '\N'
                if username and username != r"\N":
                    audio_ids[sid] = username
    print(f"Found {len(audio_ids)} French sentences with native audio.")

    conn = sqlite3.connect(DB_PATH)
    conn.executescript(
        """
        CREATE TABLE IF NOT EXISTS word_audio_sentences (
            id          INTEGER PRIMARY KEY AUTOINCREMENT,
            word_id     INTEGER NOT NULL,
            tatoeba_id  INTEGER NOT NULL,
            text        TEXT NOT NULL,
            audio_url   TEXT NOT NULL,
            speaker     TEXT DEFAULT '',
            FOREIGN KEY(word_id) REFERENCES words(id)
        );
        CREATE INDEX IF NOT EXISTS idx_was_word ON word_audio_sentences(word_id);
        """
    )

    form_to_wids = defaultdict(set)
    for form, wid in conn.execute("SELECT form, word_id FROM word_forms"):
        form_to_wids[form.lower()].add(wid)
    for wid, lem in conn.execute("SELECT id, lemma FROM words"):
        form_to_wids[lem.lower()].add(wid)

    # Collect clean, everyday-length (20..100 chars) spoken sentences per word
    matched = defaultdict(list)
    seen_text = defaultdict(set)

    with bz2.open(sent_bz2, "rt", encoding="utf-8") as f:
        for line in f:
            parts = line.rstrip("\n").split("\t")
            if len(parts) < 3 or not parts[0].isdigit():
                continue
            sid = int(parts[0])
            if sid not in audio_ids:
                continue
            text = parts[2].strip()
            if not (18 <= len(text) <= 105):
                continue
            tokens = {t.lower() for t in TOKEN_RE.findall(text)}
            for tok in tokens:
                wids = form_to_wids.get(tok)
                if not wids:
                    continue
                for wid in wids:
                    if len(matched[wid]) >= 4:
                        continue
                    key = text.lower()
                    if key in seen_text[wid]:
                        continue
                    seen_text[wid].add(key)
                    matched[wid].append(
                        (sid, text, f"https://audio.tatoeba.org/sentences/fra/{sid}.mp3", audio_ids[sid])
                    )

    cur = conn.cursor()
    cur.execute("DELETE FROM word_audio_sentences")
    total_rows = 0
    for wid, items in matched.items():
        for sid, text, url, speaker in items:
            cur.execute(
                """
                INSERT INTO word_audio_sentences (word_id, tatoeba_id, text, audio_url, speaker)
                VALUES (?, ?, ?, ?, ?)
                """,
                (wid, sid, text, url, speaker),
            )
            total_rows += 1
    conn.commit()

    total_words = cur.execute("SELECT COUNT(*) FROM words").fetchone()[0]
    print(f"\n=== Tatoeba Native Audio Summary ===")
    print(f"Words with native audio sentences : {len(matched)}/{total_words}")
    print(f"Total audio sentence rows         : {total_rows}")

    # Verify one actual MP3 URL returns 200
    sample = cur.execute(
        "SELECT w.lemma, a.text, a.audio_url FROM word_audio_sentences a JOIN words w ON w.id=a.word_id LIMIT 3"
    ).fetchall()
    for lem, txt, url in sample:
        try:
            hr = requests.head(url, allow_redirects=True, timeout=10)
            print(f"  [{lem}] ({hr.status_code}) {txt} -> {url}")
        except Exception as e:
            print(f"  [{lem}] ERR {e}")
    conn.close()


if __name__ == "__main__":
    main()
