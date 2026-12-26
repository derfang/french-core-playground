#!/usr/bin/env python3
"""
merge_videos_patch.py — Additive Cloud Merge for YouTube French Context Clips

Safely merges `videos_patch.json.gz` (or `.json`) into `master_fr.db` (`word_videos`)
without modifying `words.id` or any Gemini/Pixabay enrichment tables.
Deduplicates on `(word_id, youtube_id)` and enforces `--max-per-word` (default 5).
"""

import argparse
from collections import defaultdict
import gzip
import json
import os
import re
import sqlite3
import sys

DB_PATH = "data_cache/master_fr.db"
DEFAULT_PATCH = "data_cache/videos_patch.json.gz"


def sanitize_text(text: str, max_len: int = 0) -> str:
    cleaned = (text or "").replace("|", "-").replace("\r", " ").replace("\n", " ")
    cleaned = re.sub(r"\s+", " ", cleaned).strip()
    if max_len > 0 and len(cleaned) > max_len:
        cleaned = cleaned[:max_len].rstrip()
    return cleaned


def load_patch(patch_path: str) -> dict:
    if patch_path.endswith(".gz"):
        with gzip.open(patch_path, "rt", encoding="utf-8") as f:
            return json.load(f)
    with open(patch_path, "r", encoding="utf-8") as f:
        return json.load(f)


def main():
    parser = argparse.ArgumentParser(description="Merge videos_patch.json.gz additively into master_fr.db.")
    parser.add_argument("--db", default=DB_PATH)
    parser.add_argument("--patch", default=DEFAULT_PATCH)
    parser.add_argument("--max-per-word", type=int, default=5)
    args = parser.parse_args()

    if not os.path.exists(args.db):
        print(f"ERROR: Database not found: {args.db}", file=sys.stderr)
        sys.exit(1)
    if not os.path.exists(args.patch):
        print(f"ERROR: Patch file not found: {args.patch}", file=sys.stderr)
        sys.exit(1)

    patch_data = load_patch(args.patch)
    clips = patch_data.get("clips") or []
    if not isinstance(clips, list):
        print("ERROR: Patch JSON 'clips' must be a list.", file=sys.stderr)
        sys.exit(1)

    conn = sqlite3.connect(args.db)
    conn.executescript(
        """
        CREATE TABLE IF NOT EXISTS word_videos (
            id            INTEGER PRIMARY KEY AUTOINCREMENT,
            word_id       INTEGER NOT NULL,
            youtube_id    TEXT NOT NULL,
            title         TEXT DEFAULT '',
            start_ms      INTEGER DEFAULT 0,
            end_ms        INTEGER DEFAULT 0,
            subtitles_raw TEXT DEFAULT '',
            FOREIGN KEY(word_id) REFERENCES words(id)
        );
        CREATE INDEX IF NOT EXISTS idx_wv_word ON word_videos(word_id);
        """
    )
    cur = conn.cursor()

    valid_word_ids = {int(r[0]) for r in cur.execute("SELECT id FROM words")}
    existing_pairs = {
        (int(w), str(y)) for w, y in cur.execute("SELECT word_id, youtube_id FROM word_videos")
    }
    counts: dict[int, int] = defaultdict(int)
    for w, _ in existing_pairs:
        counts[w] += 1

    inserted = 0
    skipped_duplicate = 0
    skipped_cap = 0
    skipped_invalid = 0

    for item in clips:
        if not isinstance(item, dict):
            skipped_invalid += 1
            continue
        try:
            wid = int(item.get("word_id"))
        except Exception:
            skipped_invalid += 1
            continue
        yt_id = sanitize_text(str(item.get("youtube_id") or ""), max_len=32)
        sub_raw = sanitize_text(str(item.get("subtitles_raw") or ""))
        title = sanitize_text(str(item.get("title") or ""), max_len=120) or yt_id
        if wid not in valid_word_ids or not yt_id or not sub_raw:
            skipped_invalid += 1
            continue
        if (wid, yt_id) in existing_pairs:
            skipped_duplicate += 1
            continue
        if counts[wid] >= args.max_per_word:
            skipped_cap += 1
            continue

        start_ms = max(0, int(item.get("start_ms") or 0))
        end_ms = max(start_ms, int(item.get("end_ms") or start_ms))
        cur.execute(
            """
            INSERT INTO word_videos (word_id, youtube_id, title, start_ms, end_ms, subtitles_raw)
            VALUES (?, ?, ?, ?, ?, ?)
            """,
            (wid, yt_id, title, start_ms, end_ms, sub_raw),
        )
        existing_pairs.add((wid, yt_id))
        counts[wid] += 1
        inserted += 1

    conn.commit()
    total_words_with_videos = int(cur.execute("SELECT COUNT(DISTINCT word_id) FROM word_videos").fetchone()[0])
    total_rows = int(cur.execute("SELECT COUNT(*) FROM word_videos").fetchone()[0])
    conn.close()

    print("=== Merge YouTube Videos Patch Summary ===")
    print(f"Inserted          : {inserted}")
    print(f"Skipped duplicate : {skipped_duplicate}")
    print(f"Skipped cap (>={args.max_per_word}) : {skipped_cap}")
    print(f"Skipped invalid   : {skipped_invalid}")
    print(f"Words with videos : {total_words_with_videos}")
    print(f"Total video rows  : {total_rows}")


if __name__ == "__main__":
    main()
