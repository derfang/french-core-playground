#!/usr/bin/env python3
"""
ingest_stock_images.py — Plan B Multi-Sense Visual Media Enrichment

Populates per-sense photos in `master_fr.db` (`word_images.sense_index`) using:
  1. Pixabay API (`PIXABAY_API_KEYS` comma-separated or `PIXABAY_API_KEY`)
     - Gentle pacing (`--delay 1.8`s = ~33 req/min, safely under 100 req/min).
     - Hard request budget (`--max-requests 1100`) for safe cron execution.
     - Sense-aware queries: `lemma` for sense 0 (`per_page=6`), and
       `lemma + keyword` extracted from each sense definition for senses 1..4,
       with fallback to unused distinct hits from sense 0.
     - Immediately mirrored to Hugging Face by `mirror_media_hf.py` in CI.
  2. Zero-key Wikimedia Commons `filetype:bitmap` fallback for top concrete nouns
     when no Pixabay/Pexels key is present.
"""

import argparse
import json
import os
import re
import sqlite3
import time
import requests

DB_PATH = "data_cache/master_fr.db"
CACHE_PATH = "data_cache/stock_images_cache.json"
HEADERS = {
    "User-Agent": "FrenchCorePlayground/1.0 (https://github.com/derfang/french-core-playground)"
}

FR_STOPWORDS = {
    "alors", "après", "aussi", "autre", "autres", "avant", "avec", "avoir",
    "beaucoup", "bien", "celle", "celui", "ceux", "comme", "contre", "dans",
    "depuis", "deux", "donc", "dont", "elle", "elles", "encore", "entre",
    "être", "faire", "fait", "faits", "faut", "forme", "genre", "grand",
    "grande", "hors", "ici", "leur", "leurs", "lors", "mais", "même",
    "moins", "nous", "parce", "parmi", "part", "partie", "pendant", "peut",
    "peuvent", "plus", "plusieurs", "pour", "pourquoi", "près", "propre",
    "quand", "quel", "quelle", "quelles", "quels", "quelque", "quelques",
    "sans", "sauf", "selon", "sera", "seront", "soit", "sont", "sous",
    "souvent", "suis", "sur", "tandis", "temps", "tous", "tout", "toute",
    "toutes", "très", "trois", "vers", "vous", "chose", "choses", "action",
    "état", "personne", "personnes", "objet", "objets", "manière", "façon",
    "ensemble", "relatif", "relative", "désigne", "signifie", "utilise",
    "utilisé", "utilisée", "parlant", "quelqu", "quelquun",
}
TOKEN_RE = re.compile(r"[a-zàâäéèêëîïôöùûüÿçœæ]{4,}", re.IGNORECASE)


def ensure_sense_index_column(conn: sqlite3.Connection):
    cols = {r[1] for r in conn.execute("PRAGMA table_info(word_images)").fetchall()}
    if "sense_index" not in cols:
        conn.execute("ALTER TABLE word_images ADD COLUMN sense_index INTEGER DEFAULT 0")
        conn.commit()


def extract_sense_keyword(lemma: str, definition: str) -> str:
    low_lem = lemma.lower()
    for tok in TOKEN_RE.findall(definition or ""):
        low = tok.lower()
        if low == low_lem or low in FR_STOPWORDS:
            continue
        return low
    return ""


def fetch_pixabay_hits(query: str, api_key: str, per_page: int = 6) -> list[str]:
    try:
        r = requests.get(
            "https://pixabay.com/api/",
            params={
                "key": api_key,
                "q": query,
                "lang": "fr",
                "image_type": "photo",
                "safesearch": "true",
                "per_page": per_page,
            },
            timeout=15,
        )
        if r.status_code == 429:
            print("  Pixabay 429 rate limit hit; backing off 20s...")
            time.sleep(20)
            return []
        if r.status_code == 200:
            hits = r.json().get("hits") or []
            urls = []
            for h in hits:
                u = h.get("webformatURL") or h.get("previewURL") or ""
                if u:
                    urls.append(u)
            return urls
    except Exception:
        pass
    return []


def fetch_commons_photo(lemma: str) -> str:
    """Zero-key Wikimedia Commons bitmap search for concrete nouns."""
    try:
        r = requests.get(
            "https://commons.wikimedia.org/w/api.php",
            headers=HEADERS,
            params={
                "action": "query",
                "generator": "search",
                "gsrnamespace": 6,
                "gsrsearch": f'intitle:"{lemma}" filetype:bitmap',
                "gsrlimit": 3,
                "prop": "imageinfo",
                "iiprop": "url|mime",
                "iiurlwidth": 500,
                "format": "json",
                "formatversion": 2,
            },
            timeout=15,
        )
        if r.status_code == 429:
            time.sleep(6)
            return ""
        if r.status_code != 200:
            return ""
        for page in r.json().get("query", {}).get("pages", []):
            title = (page.get("title") or "").lower()
            if any(bad in title for bad in ("logo", "icon", "flag", "map", "carte", "blason", "armoiries", "signature")):
                continue
            infos = page.get("imageinfo") or []
            if infos:
                info = infos[0]
                mime = (info.get("mime") or "").lower()
                if mime in ("image/jpeg", "image/png", "image/webp"):
                    return info.get("thumburl") or info.get("url") or ""
    except Exception:
        pass
    return ""


def get_pixabay_keys() -> list[str]:
    keys = []
    multi = (os.environ.get("PIXABAY_API_KEYS") or "").strip()
    single = (os.environ.get("PIXABAY_API_KEY") or "").strip()
    for raw in multi.split(",") + [single]:
        k = raw.strip()
        if k and k not in keys:
            keys.append(k)
    return keys


def main():
    parser = argparse.ArgumentParser(description="Multi-sense Plan B image enrichment.")
    parser.add_argument("--db", default=DB_PATH)
    parser.add_argument("--commons-limit", type=int, default=1200)
    parser.add_argument("--stock-limit", type=int, default=350, help="Max words to enrich per run")
    parser.add_argument("--max-requests", type=int, default=1100, help="Hard API request cap per run")
    parser.add_argument("--max-senses", type=int, default=4, help="Max senses per word to attach images to")
    parser.add_argument("--delay", type=float, default=1.8, help="Seconds between Pixabay calls")
    args = parser.parse_args()

    pixabay_keys = get_pixabay_keys()
    conn = sqlite3.connect(args.db)
    ensure_sense_index_column(conn)
    cur = conn.cursor()

    existing_pairs = set()
    existing_urls_by_word = {}
    for wid, s_idx, url in cur.execute(
        "SELECT word_id, coalesce(sense_index, 0), original_url FROM word_images WHERE length(trim(coalesce(original_url, ''))) > 0"
    ):
        existing_pairs.add((wid, int(s_idx)))
        existing_urls_by_word.setdefault(wid, set()).add(url)

    words = cur.execute(
        "SELECT id, lemma, primary_pos_fr, rank FROM words ORDER BY rank ASC"
    ).fetchall()

    added = 0
    requests_made = 0

    if pixabay_keys:
        print(f"Pixabay Multi-Sense Enrichment active ({len(pixabay_keys)} key(s), delay={args.delay}s, budget={args.max_requests} reqs)...")
        words_processed = 0
        for wid, lem, pos_fr, rank in words:
            if pos_fr not in ("nom", "verbe", "adjectif"):
                continue
            senses = cur.execute(
                "SELECT sense_index, definition FROM word_senses WHERE word_id = ? ORDER BY sense_index ASC LIMIT ?",
                (wid, args.max_senses),
            ).fetchall()
            missing_senses = [(s_idx, defn) for s_idx, defn in senses if (wid, int(s_idx)) not in existing_pairs]
            if not missing_senses:
                continue
            if words_processed >= args.stock_limit or requests_made >= args.max_requests:
                break

            words_processed += 1
            used_urls = existing_urls_by_word.setdefault(wid, set())
            fallback_pool = []

            for s_idx, defn in missing_senses:
                if requests_made >= args.max_requests:
                    break
                key = pixabay_keys[requests_made % len(pixabay_keys)]
                if s_idx == 0:
                    hits = fetch_pixabay_hits(lem, key, per_page=6)
                    requests_made += 1
                    time.sleep(args.delay)
                    fallback_pool.extend(hits)
                else:
                    kw = extract_sense_keyword(lem, defn)
                    query = f"{lem} {kw}" if kw else lem
                    hits = fetch_pixabay_hits(query, key, per_page=3)
                    requests_made += 1
                    time.sleep(args.delay)
                    if not hits and not fallback_pool and requests_made < args.max_requests:
                        key2 = pixabay_keys[requests_made % len(pixabay_keys)]
                        fallback_pool.extend(fetch_pixabay_hits(lem, key2, per_page=6))
                        requests_made += 1
                        time.sleep(args.delay)

                chosen = next((u for u in hits if u not in used_urls), None)
                if not chosen:
                    chosen = next((u for u in fallback_pool if u not in used_urls), None)
                if chosen:
                    cur.execute(
                        "INSERT INTO word_images (word_id, sense_index, original_url, source) VALUES (?, ?, ?, 'pixabay')",
                        (wid, int(s_idx), chosen),
                    )
                    used_urls.add(chosen)
                    existing_pairs.add((wid, int(s_idx)))
                    added += 1

            if words_processed % 25 == 0:
                conn.commit()
                print(f"  Words={words_processed}/{args.stock_limit} | ImagesAdded={added} | Reqs={requests_made}/{args.max_requests}")

        conn.commit()
    else:
        print("No PIXABAY_API_KEY set — running zero-key Wikimedia Commons concrete noun fallback...")
        existing_wids = {wid for wid, _ in existing_pairs}
        candidates = [
            (wid, lem, pos_fr, rank)
            for wid, lem, pos_fr, rank in words
            if wid not in existing_wids and pos_fr == "nom"
        ][: args.commons_limit]

        for idx, (wid, lem, pos_fr, rank) in enumerate(candidates, 1):
            url = fetch_commons_photo(lem)
            requests_made += 1
            time.sleep(0.8)
            if url:
                cur.execute(
                    "INSERT INTO word_images (word_id, sense_index, original_url, source) VALUES (?, 0, ?, 'commons_search')",
                    (wid, url),
                )
                added += 1
            if idx % 25 == 0:
                conn.commit()
                print(f"  Commons fallback {idx}/{len(candidates)} (added={added})")
        conn.commit()

    conn.close()
    print(f"=== Plan B Images Added: {added} (API requests: {requests_made}) ===")


if __name__ == "__main__":
    main()
