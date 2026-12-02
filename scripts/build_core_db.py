#!/usr/bin/env python3
"""
build_core_db.py — Phase 1 Step 1: Core French Dictionary & Stable-ID Registry

Combines Lexique 3.83 (spoken/book frequency & full inflections) with
verbarium/french-dictionary-clean-enriched (French Wiktionary senses, examples, IPA, gender)
to build `data_cache/master_fr.db` with permanent word IDs 1..N.

Adding more words later appends at IDs > N without shifting existing IDs or breaking SRS progress.
"""

import argparse
import csv
import json
import os
import re
import sqlite3
import unicodedata
from collections import defaultdict

LEXIQUE_TSV = "data_cache/Lexique383/Lexique383.tsv"
VERBARIUM_LEMMAS = "data_cache/verbarium/lemmas.csv"
VERBARIUM_FORMS = "data_cache/verbarium/forms.csv"
DEFAULT_DB = "data_cache/master_fr.db"

# Abbreviations / subtitle noise / letter names to exclude from the top learner vocabulary
EXCLUDED_LEMMAS = {
    "mme", "mr", "mm", "dr", "st", "ste", "etc", "ok", "oh", "ah", "eh", "hm",
    "hmm", "uh", "euh", "ben", "bah", "hein", "ouais", "allo", "allô",
    "a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m",
    "n", "o", "p", "q", "r", "s", "t", "u", "v", "w", "x", "y", "z",
}
# Keep essential single-letter real French words: 'à' (to/at) and 'y' (there)
ALLOWED_SINGLE_CHAR = {"à", "y"}

VALID_WORD_RE = re.compile(r"^[a-zàâäéèêëîïôöùûüÿçœæ-]+$")


def fold_accents(text: str) -> str:
    nfkd = unicodedata.normalize("NFKD", text.lower())
    return "".join(ch for ch in nfkd if not unicodedata.combining(ch)).replace("œ", "oe").replace("æ", "ae")


def pos_badge(pos_fr: str, gender: str) -> str:
    p = (pos_fr or "").strip().lower()
    g = (gender or "").strip().lower()
    if p == "nom":
        if g == "m":
            return "n.m."
        if g == "f":
            return "n.f."
        if g == "mf":
            return "n.m./f."
        return "n."
    mapping = {
        "verbe": "v.",
        "auxiliaire": "aux.",
        "adjectif": "adj.",
        "adverbe": "adv.",
        "préposition": "prép.",
        "conjonction": "conj.",
        "pronom": "pron.",
        "pronom personnel": "pron.",
        "article défini": "art.",
        "article indéfini": "art.",
        "article partitif": "art.",
        "déterminant": "dét.",
        "interjection": "interj.",
        "locution": "loc.",
    }
    return mapping.get(p, p or "")


def init_db(db_path: str) -> sqlite3.Connection:
    os.makedirs(os.path.dirname(db_path), exist_ok=True)
    conn = sqlite3.connect(db_path)
    cur = conn.cursor()
    cur.executescript(
        """
        CREATE TABLE IF NOT EXISTS words (
            id              INTEGER PRIMARY KEY,
            lemma           TEXT NOT NULL UNIQUE,
            folded          TEXT NOT NULL,
            rank            INTEGER NOT NULL,
            freq_score      REAL NOT NULL,
            freq_films      REAL NOT NULL,
            freq_books      REAL NOT NULL,
            zipf            REAL,
            primary_pos     TEXT,
            primary_pos_fr  TEXT,
            gender          TEXT,
            badge           TEXT,
            ipa             TEXT,
            short_meaning   TEXT
        );

        CREATE INDEX IF NOT EXISTS idx_words_rank ON words(rank);
        CREATE INDEX IF NOT EXISTS idx_words_folded ON words(folded);

        CREATE TABLE IF NOT EXISTS word_senses (
            id              INTEGER PRIMARY KEY AUTOINCREMENT,
            word_id         INTEGER NOT NULL,
            sense_index     INTEGER NOT NULL,
            pos             TEXT,
            pos_fr          TEXT,
            gender          TEXT,
            definition      TEXT NOT NULL,
            examples_json   TEXT NOT NULL,
            best_example    TEXT,
            register        TEXT,
            domain          TEXT,
            region          TEXT,
            synonyms_json   TEXT DEFAULT '[]',
            antonyms_json   TEXT DEFAULT '[]',
            collocations_json TEXT DEFAULT '[]',
            source          TEXT DEFAULT 'verbarium',
            FOREIGN KEY(word_id) REFERENCES words(id)
        );

        CREATE INDEX IF NOT EXISTS idx_senses_word ON word_senses(word_id);

        CREATE TABLE IF NOT EXISTS word_forms (
            form            TEXT NOT NULL,
            folded_form     TEXT NOT NULL,
            word_id         INTEGER NOT NULL,
            pos             TEXT,
            mood            TEXT,
            tense           TEXT,
            person          TEXT,
            PRIMARY KEY (form, word_id),
            FOREIGN KEY(word_id) REFERENCES words(id)
        );

        CREATE INDEX IF NOT EXISTS idx_forms_form ON word_forms(form);

        CREATE TABLE IF NOT EXISTS word_quotes (
            id              INTEGER PRIMARY KEY AUTOINCREMENT,
            word_id         INTEGER NOT NULL,
            author_name     TEXT NOT NULL,
            author_role     TEXT DEFAULT '',
            text            TEXT NOT NULL,
            image_url       TEXT DEFAULT '',
            source          TEXT DEFAULT 'wikiquote',
            FOREIGN KEY(word_id) REFERENCES words(id)
        );

        CREATE TABLE IF NOT EXISTS word_videos (
            id              INTEGER PRIMARY KEY AUTOINCREMENT,
            word_id         INTEGER NOT NULL,
            youtube_id      TEXT NOT NULL,
            title           TEXT NOT NULL,
            start_ms        INTEGER NOT NULL,
            end_ms          INTEGER NOT NULL,
            subtitles_raw   TEXT NOT NULL,
            FOREIGN KEY(word_id) REFERENCES words(id)
        );

        CREATE TABLE IF NOT EXISTS word_images (
            id              INTEGER PRIMARY KEY AUTOINCREMENT,
            word_id         INTEGER NOT NULL,
            original_url    TEXT NOT NULL,
            local_path      TEXT DEFAULT '',
            hf_path         TEXT DEFAULT '',
            source          TEXT DEFAULT '',
            FOREIGN KEY(word_id) REFERENCES words(id)
        );
        """
    )
    conn.commit()
    return conn


def load_verbarium_lemmas():
    """Returns dict: lemma -> list of row dicts from verbarium lemmas.csv."""
    by_lemma = defaultdict(list)
    with open(VERBARIUM_LEMMAS, "r", encoding="utf-8") as f:
        reader = csv.DictReader(f)
        for row in reader:
            lem = (row.get("lemma") or "").strip().lower()
            if not lem:
                continue
            by_lemma[lem].append(row)
    return by_lemma


def load_lexique_ranking():
    """Aggregates Lexique 3.83 frequencies and forms per clean lemma."""
    stats = defaultdict(lambda: {"film": 0.0, "book": 0.0, "forms": set()})
    with open(LEXIQUE_TSV, "r", encoding="utf-8") as f:
        reader = csv.DictReader(f, delimiter="\t")
        for row in reader:
            lem = (row.get("lemme") or "").strip().lower()
            ortho = (row.get("ortho") or "").strip().lower()
            if not lem or lem.endswith("'") or lem.endswith("’"):
                continue
            if len(lem) == 1 and lem not in ALLOWED_SINGLE_CHAR:
                continue
            if lem in EXCLUDED_LEMMAS and lem not in ALLOWED_SINGLE_CHAR:
                continue
            if not VALID_WORD_RE.match(lem):
                continue

            if ortho and not ortho.endswith("'") and not ortho.endswith("’"):
                stats[lem]["forms"].add(ortho)

            if row.get("islem") == "1":
                stats[lem]["film"] += float(row.get("freqlemfilms2") or 0.0)
                stats[lem]["book"] += float(row.get("freqlemlivres") or 0.0)
    return stats


def pick_best_example(examples_list):
    """Prefer concise, complete, learner-readable sentences (< 140 chars if available)."""
    cleaned = [re.sub(r"\s+", " ", ex).strip() for ex in examples_list if ex and ex.strip()]
    if not cleaned:
        return ""
    # Prefer sentences without '[…]' and between 20 and 130 characters
    ideal = [ex for ex in cleaned if "[…]" not in ex and 18 <= len(ex) <= 130]
    if ideal:
        return min(ideal, key=len)
    no_ellipsis = [ex for ex in cleaned if "[…]" not in ex]
    if no_ellipsis:
        return min(no_ellipsis, key=len)
    return min(cleaned, key=len)


def shorten_definition(defn: str, max_len: int = 110) -> str:
    d = re.sub(r"\s+", " ", (defn or "")).strip()
    if len(d) <= max_len:
        return d
    cut = d[:max_len].rsplit(" ", 1)[0].rstrip(",;:")
    return cut + "…"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--limit", type=int, default=1000, help="Number of top lemmas to build")
    parser.add_argument("--db", default=DEFAULT_DB, help="Output SQLite DB path")
    parser.add_argument("--rebuild", action="store_true", help="Recreate DB from scratch")
    args = parser.parse_args()

    if args.rebuild and os.path.exists(args.db):
        os.remove(args.db)

    print("Loading Verbarium lemmas...")
    verbarium = load_verbarium_lemmas()
    print(f"Loaded {len(verbarium)} distinct lemmas from Verbarium.")

    print("Loading Lexique 3.83 frequencies & inflections...")
    lex_stats = load_lexique_ranking()
    print(f"Loaded {len(lex_stats)} candidate lemmas from Lexique.")

    # Rank lemmas that exist in BOTH Lexique (with real book+film presence) and Verbarium (with definitions)
    candidates = []
    for lem, st in lex_stats.items():
        if st["film"] <= 0 or st["book"] < 0.5:
            continue
        v_rows = verbarium.get(lem)
        if not v_rows:
            continue
        # Ensure at least one valid definition
        has_def = any((r.get("definition") or "").strip() for r in v_rows)
        if not has_def:
            continue
        score = 0.75 * st["film"] + 0.25 * st["book"]
        candidates.append((score, st["film"], st["book"], lem))

    candidates.sort(reverse=True)
    selected = candidates[: args.limit]
    print(f"Selected top {len(selected)} lemmas (score range: {selected[0][0]:.2f} .. {selected[-1][0]:.2f}).")

    conn = init_db(args.db)
    cur = conn.cursor()

    # Load existing lemma -> id mapping to preserve stable IDs if extending
    existing_ids = dict(cur.execute("SELECT lemma, id FROM words").fetchall())
    next_id = (max(existing_ids.values()) + 1) if existing_ids else 1

    selected_lemma_to_id = {}

    for rank_idx, (score, freq_films, freq_books, lem) in enumerate(selected, start=1):
        v_rows = verbarium[lem]

        # Sort POS rows by Lexique film frequency descending so primary POS comes first
        def row_priority(r):
            ff = float(r.get("lexique_freq_films") or 0.0)
            fb = float(r.get("lexique_freq_books") or 0.0)
            sc = int(r.get("sense_count") or 0)
            return (ff + 0.2 * fb, sc)

        v_rows_sorted = sorted(v_rows, key=row_priority, reverse=True)
        primary = v_rows_sorted[0]

        word_id = existing_ids.get(lem)
        if word_id is None:
            word_id = next_id
            next_id += 1
        selected_lemma_to_id[lem] = word_id

        primary_pos = primary.get("pos") or ""
        primary_pos_fr = primary.get("pos_fr") or ""
        gender = primary.get("gender") or ""
        badge = pos_badge(primary_pos_fr, gender)
        ipa = primary.get("ipa") or ""
        zipf = float(primary["zipf_frequency"]) if primary.get("zipf_frequency") else None
        short_meaning = shorten_definition(primary.get("definition") or "")

        cur.execute(
            """
            INSERT OR REPLACE INTO words
            (id, lemma, folded, rank, freq_score, freq_films, freq_books, zipf,
             primary_pos, primary_pos_fr, gender, badge, ipa, short_meaning)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            (
                word_id,
                lem,
                fold_accents(lem),
                rank_idx,
                round(score, 4),
                round(freq_films, 4),
                round(freq_books, 4),
                zipf,
                primary_pos,
                primary_pos_fr,
                gender,
                badge,
                ipa,
                short_meaning,
            ),
        )

        # Refresh senses for this word_id
        cur.execute("DELETE FROM word_senses WHERE word_id = ?", (word_id,))
        sense_idx = 0
        for r in v_rows_sorted:
            try:
                defs = json.loads(r.get("definitions") or "[]")
            except json.JSONDecodeError:
                defs = [r["definition"]] if r.get("definition") else []
            try:
                exs_per_sense = json.loads(r.get("examples") or "[]")
            except json.JSONDecodeError:
                exs_per_sense = []

            pos_val = r.get("pos") or ""
            pos_fr_val = r.get("pos_fr") or ""
            g_val = r.get("gender") or ""
            reg = r.get("register") or ""
            dom = r.get("domain") or ""
            region = r.get("region") or ""

            # Cap to top 5 senses per POS group to keep cards focused
            for i, d_text in enumerate(defs[:5]):
                d_clean = re.sub(r"\s+", " ", (d_text or "")).strip()
                if not d_clean:
                    continue
                ex_list = exs_per_sense[i] if i < len(exs_per_sense) and isinstance(exs_per_sense[i], list) else []
                best_ex = pick_best_example(ex_list)
                cur.execute(
                    """
                    INSERT INTO word_senses
                    (word_id, sense_index, pos, pos_fr, gender, definition, examples_json,
                     best_example, register, domain, region, source)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'verbarium')
                    """,
                    (
                        word_id,
                        sense_idx,
                        pos_val,
                        pos_fr_val,
                        g_val,
                        d_clean,
                        json.dumps(ex_list, ensure_ascii=False),
                        best_ex,
                        reg,
                        dom,
                        region,
                    ),
                )
                sense_idx += 1

        # Insert Lexique surface forms for this lemma
        for form in lex_stats[lem]["forms"]:
            cur.execute(
                """
                INSERT OR IGNORE INTO word_forms (form, folded_form, word_id)
                VALUES (?, ?, ?)
                """,
                (form, fold_accents(form), word_id),
            )

    # Enrich word_forms with Verbarium forms.csv (mood, tense, person)
    print("Enriching inflected forms from Verbarium forms.csv...")
    with open(VERBARIUM_FORMS, "r", encoding="utf-8") as f:
        reader = csv.DictReader(f)
        for row in reader:
            lem = (row.get("lemma") or "").strip().lower()
            word_id = selected_lemma_to_id.get(lem)
            if not word_id:
                continue
            form = (row.get("form") or "").strip().lower()
            if not form or form.endswith("'") or form.endswith("’"):
                continue
            cur.execute(
                """
                INSERT OR REPLACE INTO word_forms (form, folded_form, word_id, pos, mood, tense, person)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    form,
                    fold_accents(form),
                    word_id,
                    row.get("pos") or "",
                    row.get("mood") or "",
                    row.get("tense") or "",
                    row.get("person") or "",
                ),
            )

    conn.commit()
    total_words = cur.execute("SELECT COUNT(*) FROM words").fetchone()[0]
    total_senses = cur.execute("SELECT COUNT(*) FROM word_senses").fetchone()[0]
    total_forms = cur.execute("SELECT COUNT(*) FROM word_forms").fetchone()[0]
    with_ex = cur.execute(
        "SELECT COUNT(DISTINCT word_id) FROM word_senses WHERE best_example != ''"
    ).fetchone()[0]
    with_ipa = cur.execute("SELECT COUNT(*) FROM words WHERE ipa != ''").fetchone()[0]

    print("\n=== Core DB Summary ===")
    print(f"DB path      : {args.db}")
    print(f"Words        : {total_words}")
    print(f"Senses       : {total_senses} (avg {total_senses/max(total_words,1):.2f}/word)")
    print(f"Words w/ ex  : {with_ex}/{total_words}")
    print(f"Words w/ IPA : {with_ipa}/{total_words}")
    print(f"Forms mapped : {total_forms}")
    conn.close()


if __name__ == "__main__":
    main()
