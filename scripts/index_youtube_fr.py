#!/usr/bin/env python3
"""
index_youtube_fr.py — Local YouTube French Subtitle Indexer (Zero-Video-Download)

Uses yt-dlp with user-provided browser cookies (--cookies-from-browser chrome/edge/firefox
or --cookies cookies.txt) to download French json3 subtitles (--skip-download) from curated
Francophone channels/queries, matches inflected French forms via the gzipped startup index
(`assets/word_dictionary.json.gz` + `assets/data/lemma_map.json.gz`), and exports a compact
`data_cache/videos_patch.json.gz` patch (plus optional direct SQLite write via --db).

Example usage:
  python scripts/index_youtube_fr.py --cookies-from-browser chrome --max-total-videos 100
"""

import argparse
from collections import defaultdict
from datetime import datetime, timezone
import glob
import gzip
import json
import os
import re
import sqlite3
import subprocess
import sys

DICT_BASE = "assets/word_dictionary"
LEMMA_BASE = "assets/data/lemma_map"
SUB_DIR = "data_cache/yt_subs"
DEFAULT_OUT = "data_cache/videos_patch.json.gz"

TOKEN_RE = re.compile(
    r"[a-zàâäéèêëîïôöùûüÿçœæ]+(?:['’][a-zàâäéèêëîïôöùûüÿçœæ]+)?",
    re.IGNORECASE,
)
NOISE_BRACKET_RE = re.compile(r"\[[^\]]*\]|\(\s*musique\s*\)|♪+", re.IGNORECASE)
ALPHA_RE = re.compile(r"[a-zàâäéèêëîïôöùûüÿçœæ]", re.IGNORECASE)
ELISION_PREFIXES = ("qu'", "l'", "d'", "j'", "n'", "s'", "c'", "m'", "t'")

LANG_PREFERENCE = {"fr": 0, "fr-fr": 1, "fr-ca": 2, "fr-orig": 3}

DEFAULT_SOURCES = [
    "ytsearch15:TEDx Talks en français",
    "ytsearch15:ARTE documentaire français",
    "ytsearch15:Brut interview français",
    "ytsearch15:France 24 reportage français",
    "ytsearch15:InnerFrench podcast français",
    "ytsearch15:Easy French street interview",
    "ytsearch15:TV5MONDE français",
    "ytsearch15:HugoDécrypte actu",
    "ytsearch15:Nota Bene histoire",
    "ytsearch15:ScienceEtonnante",
]

FATAL_COOKIE_MARKERS = (
    "could not copy chrome cookie database",
    "failed to decrypt with dpapi",
    "could not find chrome cookies database",
)
BOT_CHECK_MARKERS = (
    "sign in to confirm you're not a bot",
    "sign in to confirm you’re not a bot",
    "confirm you're not a bot",
)


def sanitize_pipe_field(text: str, max_len: int = 0) -> str:
    cleaned = (
        (text or "")
        .replace("|", "-")
        .replace("■", " ")
        .replace("╣", " ")
        .replace("\r", " ")
        .replace("\n", " ")
    )
    cleaned = re.sub(r"\s+", " ", cleaned).strip()
    if max_len > 0 and len(cleaned) > max_len:
        cleaned = cleaned[:max_len].rstrip()
    return cleaned


def load_json_asset(base_no_ext: str):
    gz_path = f"{base_no_ext}.json.gz"
    plain_path = f"{base_no_ext}.json"
    if os.path.exists(gz_path):
        with gzip.open(gz_path, "rt", encoding="utf-8") as f:
            return json.load(f)
    if os.path.exists(plain_path):
        with open(plain_path, "r", encoding="utf-8") as f:
            return json.load(f)
    raise FileNotFoundError(f"Missing index asset: {gz_path} or {plain_path}")


def load_lexicon(dict_base: str = DICT_BASE, lemma_base: str = LEMMA_BASE):
    dict_entries = load_json_asset(dict_base)
    lemma_map = load_json_asset(lemma_base)

    form_to_wid: dict[str, int] = {}
    if isinstance(lemma_map, dict):
        for form, wid in lemma_map.items():
            if form and wid is not None:
                form_to_wid[str(form).lower()] = int(wid)

    rank_by_wid: dict[int, int] = {}
    for rank_idx, entry in enumerate(dict_entries, 1):
        wid = int(entry["i"])
        word = str(entry.get("w") or "").strip().lower()
        if word:
            form_to_wid[word] = wid
        rank_by_wid[wid] = rank_idx

    return form_to_wid, rank_by_wid


def count_unique_video_ids(sub_dir: str) -> set[str]:
    vids = set()
    for fpath in glob.glob(os.path.join(sub_dir, "*.json3")):
        base = os.path.basename(fpath)
        yt_id = base.split("___", 1)[0] if "___" in base else base.split("|", 1)[0]
        if yt_id:
            vids.add(yt_id)
    return vids


def parse_filename_meta(fpath: str) -> tuple[str, str, int]:
    """Returns (youtube_id, sanitized_title, lang_priority)."""
    base = os.path.basename(fpath)
    if "___" in base:
        yt_id, rest = base.split("___", 1)
    elif "|" in base:
        yt_id, rest = base.split("|", 1)
    else:
        yt_id, rest = base.split(".", 1)[0], base

    # Strip trailing .<lang>.json3 or .json3
    lang_code = ""
    if rest.endswith(".json3"):
        stem = rest[:-6]
        if "." in stem:
            maybe_title, maybe_lang = stem.rsplit(".", 1)
            if re.match(r"^[a-z]{2}(?:-[a-z0-9]+)*$", maybe_lang, re.IGNORECASE):
                rest_title = maybe_title
                lang_code = maybe_lang.lower()
            else:
                rest_title = stem
        else:
            rest_title = stem
    else:
        rest_title = rest

    prio = LANG_PREFERENCE.get(lang_code, 9)
    title = sanitize_pipe_field(rest_title, max_len=120) or yt_id
    return yt_id.strip(), title, prio


def extract_cues(data: dict) -> list[tuple[int, int, str]]:
    cues: list[tuple[int, int, str]] = []
    last_low = ""
    for ev in data.get("events") or []:
        segs = ev.get("segs")
        if not segs:
            continue
        raw = "".join(str(s.get("utf8", "")) for s in segs if isinstance(s, dict))
        cleaned = NOISE_BRACKET_RE.sub(" ", raw)
        cleaned = sanitize_pipe_field(cleaned)
        if not cleaned or len(ALPHA_RE.findall(cleaned)) < 3:
            continue
        low = cleaned.lower()
        if low == last_low:
            continue
        last_low = low
        start_ms = max(0, int(ev.get("tStartMs", 0)))
        dur_ms = max(500, int(ev.get("dDurationMs", 2500)))
        cues.append((start_ms, start_ms + dur_ms, cleaned))
    return cues


def match_word_ids(text: str, form_to_wid: dict[str, int]) -> set[int]:
    matched = set()
    for raw_tok in TOKEN_RE.findall(text):
        tok = raw_tok.lower().replace("’", "'")
        wid = form_to_wid.get(tok)
        if wid is not None:
            matched.add(wid)
        for prefix in ELISION_PREFIXES:
            if tok.startswith(prefix) and len(tok) > len(prefix):
                stem_wid = form_to_wid.get(tok[len(prefix) :])
                if stem_wid is not None:
                    matched.add(stem_wid)
                break
    return matched


def cue_quality_score(start_ms: int, text: str) -> tuple[int, int]:
    """Higher tuple is better: prefers cues past intro (>=5s) and 30..120 chars."""
    past_intro = 1 if start_ms >= 5000 else 0
    length = len(text)
    if 30 <= length <= 120:
        len_score = 100 - abs(length - 70)
    elif length < 30:
        len_score = length
    else:
        len_score = max(0, 100 - (length - 120))
    return (past_intro, len_score)


def build_clip_window(cues: list[tuple[int, int, str]], cue_idx: int) -> tuple[int, int, str]:
    s_ms, e_ms, _ = cues[cue_idx]
    win_start = max(0, s_ms - 3000)
    win_end = e_ms + 12000
    lo = max(0, cue_idx - 2)
    hi = min(len(cues), cue_idx + 6)
    win_cues = [c for c in cues[lo:hi] if c[1] > win_start and c[0] < win_end][:8]
    if not win_cues:
        win_cues = [cues[cue_idx]]
    rel_segs = [
        f"{max(0, c[0] - win_start)}-{max(500, c[1] - win_start)}╣{sanitize_pipe_field(c[2])}"
        for c in win_cues
    ]
    sub_raw = "■".join(rel_segs)
    return win_start, win_end, sub_raw


def fetch_subtitles(args) -> tuple[int, str]:
    """
    Runs yt-dlp across curated sources with polite pacing.
    Returns (new_video_count, fatal_error_message_or_empty).
    """
    os.makedirs(args.sub_dir, exist_ok=True)
    archive_path = os.path.join(args.sub_dir, "archive.txt")
    initial_ids = count_unique_video_ids(args.sub_dir)
    current_ids = set(initial_ids)

    for src in args.sources:
        acquired = len(current_ids - initial_ids)
        remaining = args.max_total_videos - acquired
        if remaining <= 0:
            break
        per_source_budget = min(args.max_videos_per_source, remaining)

        cmd = [
            "yt-dlp",
            src,
            "--write-subs",
            "--write-auto-subs",
            "--sub-langs",
            "fr,fr-FR,fr-CA,fr-orig",
            "--sub-format",
            "json3",
            "--skip-download",
            "--windows-filenames",
            "--ignore-errors",
            "--no-warnings",
            "--download-archive",
            archive_path,
            "--match-filter",
            "duration >= 45 & duration <= 2400",
            "--max-downloads",
            str(per_source_budget),
            "--sleep-subtitles",
            str(args.sleep_subtitles),
            "--sleep-requests",
            str(args.sleep_requests),
            "--sleep-interval",
            str(args.sleep_interval),
            "--max-sleep-interval",
            str(args.max_sleep_interval),
            "-o",
            f"{args.sub_dir}/%(id)s___%(title).80s.%(ext)s",
        ]
        if args.cookies_from_browser:
            cmd.extend(["--cookies-from-browser", args.cookies_from_browser])
        if args.cookies:
            cmd.extend(["--cookies", args.cookies])

        print(f"Fetching (budget={per_source_budget}, remaining={remaining}): {src}")
        proc = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace")
        combined = f"{proc.stdout or ''}\n{proc.stderr or ''}"
        low_out = combined.lower()

        current_ids = count_unique_video_ids(args.sub_dir)
        acquired_now = len(current_ids - initial_ids)
        print(f"  Progress: {acquired_now}/{args.max_total_videos} new video subtitle(s) downloaded.")

        if any(m in low_out for m in FATAL_COOKIE_MARKERS):
            for line in combined.splitlines():
                if any(m in line.lower() for m in FATAL_COOKIE_MARKERS):
                    return acquired_now, line.strip()
            return acquired_now, "Fatal browser cookie error reported by yt-dlp."

        if any(m in low_out for m in BOT_CHECK_MARKERS):
            for line in combined.splitlines():
                if any(m in line.lower() for m in BOT_CHECK_MARKERS):
                    return acquired_now, line.strip()
            return acquired_now, "YouTube bot check triggered; stopping cleanly without bypass."

    return len(current_ids - initial_ids), ""


def write_patch(out_path: str, payload: dict):
    os.makedirs(os.path.dirname(out_path) or ".", exist_ok=True)
    raw = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    if out_path.endswith(".gz"):
        with open(out_path, "wb") as raw_f:
            with gzip.GzipFile(filename="", mode="wb", compresslevel=9, fileobj=raw_f, mtime=0) as gz_f:
                gz_f.write(raw)
    else:
        with open(out_path, "wb") as f:
            f.write(raw)


def write_sqlite_optional(db_path: str, clips: list[dict], max_per_word: int):
    conn = sqlite3.connect(db_path)
    conn.executescript(
        """
        CREATE TABLE IF NOT EXISTS word_videos (
            id            INTEGER PRIMARY KEY AUTOINCREMENT,
            word_id       INTEGER NOT NULL,
            youtube_id    TEXT NOT NULL,
            title         TEXT DEFAULT '',
            start_ms      INTEGER DEFAULT 0,
            end_ms        INTEGER DEFAULT 0,
            subtitles_raw TEXT DEFAULT ''
        );
        CREATE INDEX IF NOT EXISTS idx_wv_word ON word_videos(word_id);
        """
    )
    cur = conn.cursor()
    existing_pairs = {
        (int(w), str(y)) for w, y in cur.execute("SELECT word_id, youtube_id FROM word_videos")
    }
    counts = defaultdict(int)
    for w, _ in existing_pairs:
        counts[w] += 1

    added = 0
    for c in clips:
        wid = int(c["word_id"])
        yt_id = str(c["youtube_id"])
        if (wid, yt_id) in existing_pairs or counts[wid] >= max_per_word:
            continue
        cur.execute(
            """
            INSERT INTO word_videos (word_id, youtube_id, title, start_ms, end_ms, subtitles_raw)
            VALUES (?, ?, ?, ?, ?, ?)
            """,
            (wid, yt_id, c["title"], int(c["start_ms"]), int(c["end_ms"]), c["subtitles_raw"]),
        )
        existing_pairs.add((wid, yt_id))
        counts[wid] += 1
        added += 1
    conn.commit()
    conn.close()
    print(f"Optional SQLite write ({db_path}): inserted {added} clip(s).")


def main():
    parser = argparse.ArgumentParser(description="Local YouTube French subtitle indexer (zero video download).")
    parser.add_argument("--cookies-from-browser", default="", help="e.g. chrome, edge, firefox")
    parser.add_argument("--cookies", default="", help="Path to Netscape cookies.txt")
    parser.add_argument("--sources", nargs="*", default=DEFAULT_SOURCES)
    parser.add_argument("--max-videos-per-source", type=int, default=10)
    parser.add_argument("--max-total-videos", type=int, default=100)
    parser.add_argument("--max-clips-per-word", type=int, default=5)
    parser.add_argument("--sub-dir", default=SUB_DIR)
    parser.add_argument("--out", default=DEFAULT_OUT)
    parser.add_argument("--db", default="", help="Optional SQLite DB path for direct additive insert")
    parser.add_argument("--dict-base", default=DICT_BASE)
    parser.add_argument("--lemma-base", default=LEMMA_BASE)
    parser.add_argument("--skip-fetch", action="store_true", help="Only index existing *.json3 files")
    parser.add_argument("--sleep-subtitles", type=float, default=2.0)
    parser.add_argument("--sleep-requests", type=float, default=1.5)
    parser.add_argument("--sleep-interval", type=int, default=2)
    parser.add_argument("--max-sleep-interval", type=int, default=5)
    args = parser.parse_args()

    fatal_err = ""
    if not args.skip_fetch:
        if not args.cookies_from_browser and not args.cookies:
            print("Note: Pass --cookies-from-browser chrome (or --cookies path) if YouTube requests sign-in.")
        new_count, fatal_err = fetch_subtitles(args)
        if fatal_err:
            print(f"ERROR (stopping fetch cleanly): {fatal_err}", file=sys.stderr)
            if new_count == 0 and not glob.glob(os.path.join(args.sub_dir, "*.json3")):
                sys.exit(2)

    # Group subtitle files by youtube_id, picking best French track per video
    best_file_by_yt: dict[str, tuple[int, str, str]] = {}
    for fpath in sorted(glob.glob(os.path.join(args.sub_dir, "*.json3"))):
        yt_id, title, prio = parse_filename_meta(fpath)
        if not yt_id:
            continue
        prev = best_file_by_yt.get(yt_id)
        if prev is None or prio < prev[0]:
            best_file_by_yt[yt_id] = (prio, title, fpath)

    print(f"Found {len(best_file_by_yt)} unique video subtitle file(s) to index...")
    if not best_file_by_yt:
        if fatal_err:
            sys.exit(2)
        print("No subtitle files available to index.")
        return

    form_to_wid, rank_by_wid = load_lexicon(args.dict_base, args.lemma_base)

    # For each word_id, store best clip per youtube_id (deduped)
    clips_by_word: dict[int, dict[str, tuple[tuple[int, int], dict]]] = defaultdict(dict)
    videos_parsed = 0

    for yt_id, (_, title, fpath) in sorted(best_file_by_yt.items()):
        try:
            with open(fpath, "r", encoding="utf-8") as f:
                data = json.load(f)
        except Exception as e:
            print(f"  Skipping unreadable json3 ({yt_id}): {e}")
            continue

        cues = extract_cues(data)
        if not cues:
            continue
        videos_parsed += 1

        # Select at most 1 best cue per (word_id, yt_id) within this video
        best_cue_by_wid: dict[int, tuple[tuple[int, int], int]] = {}
        for idx, (s_ms, _, text) in enumerate(cues):
            matched_wids = match_word_ids(text, form_to_wid)
            if not matched_wids:
                continue
            score = cue_quality_score(s_ms, text)
            for wid in matched_wids:
                prev_best = best_cue_by_wid.get(wid)
                if prev_best is None or score > prev_best[0]:
                    best_cue_by_wid[wid] = (score, idx)

        for wid, (score, cue_idx) in best_cue_by_wid.items():
            win_start, win_end, sub_raw = build_clip_window(cues, cue_idx)
            clips_by_word[wid][yt_id] = (
                score,
                {
                    "word_id": wid,
                    "youtube_id": yt_id,
                    "title": title,
                    "start_ms": win_start,
                    "end_ms": win_end,
                    "subtitles_raw": sub_raw,
                },
            )

    final_clips: list[dict] = []
    words_matched = 0
    top5k_matched = 0
    for wid in sorted(clips_by_word.keys(), key=lambda w: rank_by_wid.get(w, 999999)):
        ranked_vids = sorted(
            clips_by_word[wid].values(),
            key=lambda pair: pair[0],
            reverse=True,
        )[: args.max_clips_per_word]
        if ranked_vids:
            words_matched += 1
            if rank_by_wid.get(wid, 999999) <= 5000:
                top5k_matched += 1
            for _, clip_obj in ranked_vids:
                final_clips.append(clip_obj)

    payload = {
        "version": 1,
        "generatedAt": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "videosParsed": videos_parsed,
        "wordsMatched": words_matched,
        "top5kMatched": top5k_matched,
        "clipCount": len(final_clips),
        "clips": final_clips,
    }
    write_patch(args.out, payload)
    size_kb = os.path.getsize(args.out) / 1024.0

    print("\n=== YouTube French Subtitle Index Summary ===")
    print(f"Videos parsed       : {videos_parsed}")
    print(f"Unique words matched: {words_matched}")
    print(f"Top 5k matched      : {top5k_matched}")
    print(f"Total clips emitted : {len(final_clips)}")
    print(f"Patch written       : {args.out} ({size_kb:.1f} KB)")

    if args.db:
        write_sqlite_optional(args.db, final_clips, args.max_clips_per_word)

    if fatal_err:
        sys.exit(2)


if __name__ == "__main__":
    main()
