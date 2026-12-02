#!/usr/bin/env python3
"""
index_youtube_fr.py — Optional Local YouTube French Subtitle Indexer

Uses yt-dlp with user-provided browser cookies (--cookies-from-browser chrome/edge/firefox
or --cookies cookies.txt) to download French json3 subtitles from curated French channels
and index matching 15-25s clips into `master_fr.db` (`word_videos`).

Example usage (run locally when logged into Chrome/Edge):
  python scripts/index_youtube_fr.py --cookies-from-browser chrome --max-videos 50
"""

import argparse
import glob
import json
import os
import re
import sqlite3
import subprocess
from collections import defaultdict

DB_PATH = "data_cache/master_fr.db"
SUB_DIR = "data_cache/yt_subs"
TOKEN_RE = re.compile(r"[a-zàâäéèêëîïôöùûüÿçœæ]+", re.IGNORECASE)

# Curated French channels / playlists with clear spoken French & reliable captions
DEFAULT_SOURCES = [
    "ytsearch20:TEDx Talks en français",
    "ytsearch20:Brut interview français",
    "ytsearch20:ARTE reportage français",
]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--cookies-from-browser", default="", help="e.g. chrome, edge, firefox")
    parser.add_argument("--cookies", default="", help="Path to Netscape cookies.txt")
    parser.add_argument("--sources", nargs="*", default=DEFAULT_SOURCES)
    parser.add_argument("--max-videos", type=int, default=40)
    args = parser.parse_args()

    if not args.cookies_from_browser and not args.cookies:
        print("Note: Pass --cookies-from-browser chrome (or --cookies path) to avoid YouTube bot checks.")

    os.makedirs(SUB_DIR, exist_ok=True)
    for src in args.sources:
        cmd = [
            "yt-dlp",
            src,
            "--write-subs",
            "--write-auto-subs",
            "--sub-langs",
            "fr",
            "--sub-format",
            "json3",
            "--skip-download",
            "--max-downloads",
            str(args.max_videos),
            "-o",
            f"{SUB_DIR}/%(id)s|%(title).60s.%(ext)s",
            "--no-warnings",
        ]
        if args.cookies_from_browser:
            cmd.extend(["--cookies-from-browser", args.cookies_from_browser])
        if args.cookies:
            cmd.extend(["--cookies", args.cookies])
        print("Running:", " ".join(cmd))
        subprocess.run(cmd, check=False)

    conn = sqlite3.connect(DB_PATH)
    form_to_wids = defaultdict(set)
    for form, wid in conn.execute("SELECT form, word_id FROM word_forms"):
        form_to_wids[form.lower()].add(wid)
    for wid, lem in conn.execute("SELECT id, lemma FROM words"):
        form_to_wids[lem.lower()].add(wid)

    cur = conn.cursor()
    files = glob.glob(f"{SUB_DIR}/*.json3")
    print(f"Found {len(files)} subtitle files to index...")

    added = 0
    for fpath in files:
        base = os.path.basename(fpath)
        yt_id = base.split("|", 1)[0]
        title = base.split("|", 1)[1].rsplit(".", 2)[0] if "|" in base else yt_id
        with open(fpath, "r", encoding="utf-8") as f:
            data = json.load(f)

        cues = []
        for ev in data.get("events", []):
            segs = ev.get("segs")
            if not segs:
                continue
            txt = re.sub(r"\s+", " ", "".join(s.get("utf8", "") for s in segs)).strip()
            if not txt:
                continue
            start_ms = int(ev.get("tStartMs", 0))
            end_ms = start_ms + int(ev.get("dDurationMs", 2500))
            cues.append((start_ms, end_ms, txt))

        for i, (s_ms, e_ms, txt) in enumerate(cues):
            tokens = {t.lower() for t in TOKEN_RE.findall(txt)}
            matched_wids = set()
            for tok in tokens:
                if tok in form_to_wids:
                    matched_wids.update(form_to_wids[tok])
            if not matched_wids:
                continue

            # Build ~18s context window around this cue
            win_start = max(0, s_ms - 3000)
            win_end = e_ms + 12000
            win_cues = [c for c in cues[max(0, i - 2) : i + 6] if c[0] >= win_start and c[0] <= win_end]
            rel_segs = [f"{max(0, c[0]-win_start)}-{max(500, c[1]-win_start)}╣{c[2]}" for c in win_cues]
            sub_raw = "■".join(rel_segs)

            for wid in matched_wids:
                existing = cur.execute("SELECT COUNT(*) FROM word_videos WHERE word_id=?", (wid,)).fetchone()[0]
                if existing >= 5:
                    continue
                cur.execute(
                    """
                    INSERT INTO word_videos (word_id, youtube_id, title, start_ms, end_ms, subtitles_raw)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                    (wid, yt_id, title, win_start, win_end, sub_raw),
                )
                added += 1

    conn.commit()
    print(f"Indexed {added} video clip matches into master_fr.db.")
    conn.close()


if __name__ == "__main__":
    main()
