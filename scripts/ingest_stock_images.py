#!/usr/bin/env python3
"""
ingest_stock_images.py — Plan B Visual Media Enrichment

Fills missing or non-noun images in `master_fr.db` (`word_images`) using:
  1. Free Stock Photo APIs (if PIXABAY_API_KEY / PEXELS_API_KEY are configured in env)
     - Great for verbs, adjectives, emotions, and modern everyday photography.
     - Note: Pixabay URLs are cached locally only during the CI run and immediately
       mirrored encrypted to Hugging Face (`mirror_media_hf.py`).
  2. Free, zero-key Wikimedia Commons `filetype:bitmap` search fallback for remaining
     top concrete nouns (`pos_fr == 'nom'`, `rank <= 5000`).

Caches API responses incrementally to `data_cache/stock_images_cache.json`.
"""

import argparse
import json
import os
import sqlite3
import time
import requests

DB_PATH = "data_cache/master_fr.db"
CACHE_PATH = "data_cache/stock_images_cache.json"
HEADERS = {
    "User-Agent": "FrenchCorePlayground/1.0 (https://github.com/derfang/french-core-playground)"
}


def load_cache() -> dict:
    if os.path.exists(CACHE_PATH):
        with open(CACHE_PATH, "r", encoding="utf-8") as f:
            return json.load(f)
    return {}


def save_cache(cache: dict):
    os.makedirs(os.path.dirname(CACHE_PATH), exist_ok=True)
    with open(CACHE_PATH, "w", encoding="utf-8") as f:
        json.dump(cache, f, ensure_ascii=False)


def fetch_pixabay(query: str, api_key: str) -> str:
    try:
        r = requests.get(
            "https://pixabay.com/api/",
            params={
                "key": api_key,
                "q": query,
                "lang": "fr",
                "image_type": "photo",
                "safesearch": "true",
                "per_page": 3,
            },
            timeout=15,
        )
        if r.status_code == 429:
            time.sleep(10)
            return ""
        if r.status_code == 200:
            hits = r.json().get("hits") or []
            if hits:
                return hits[0].get("webformatURL") or hits[0].get("previewURL") or ""
    except Exception:
        pass
    return ""


def fetch_pexels(query: str, api_key: str) -> str:
    try:
        r = requests.get(
            "https://api.pexels.com/v1/search",
            headers={"Authorization": api_key, **HEADERS},
            params={"query": query, "locale": "fr-FR", "per_page": 2},
            timeout=15,
        )
        if r.status_code == 429:
            time.sleep(15)
            return ""
        if r.status_code == 200:
            photos = r.json().get("photos") or []
            if photos:
                src = photos[0].get("src") or {}
                return src.get("medium") or src.get("small") or ""
    except Exception:
        pass
    return ""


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


def main():
    parser = argparse.ArgumentParser(description="Enrich missing word images via Stock APIs / Commons.")
    parser.add_argument("--db", default=DB_PATH)
    parser.add_argument("--commons-limit", type=int, default=1200, help="Max top nouns to query on Commons if no stock key")
    parser.add_argument("--stock-limit", type=int, default=2000, help="Max missing words to query via Pixabay/Pexels per run")
    args = parser.parse_args()

    pixabay_key = (os.environ.get("PIXABAY_API_KEY") or "").strip()
    pexels_key = (os.environ.get("PEXELS_API_KEY") or "").strip()

    conn = sqlite3.connect(args.db)
    cur = conn.cursor()

    existing_wids = {
        r[0]
        for r in cur.execute(
            "SELECT DISTINCT word_id FROM word_images WHERE length(trim(coalesce(original_url, ''))) > 0"
        )
    }

    words = cur.execute(
        "SELECT id, lemma, primary_pos_fr, rank FROM words ORDER BY rank ASC"
    ).fetchall()

    cache = load_cache()
    added = 0
    queries_done = 0

    if pixabay_key or pexels_key:
        print(f"Plan B Stock Photos active (pixabay={bool(pixabay_key)}, pexels={bool(pexels_key)})...")
        candidates = [
            (wid, lem, pos_fr, rank)
            for wid, lem, pos_fr, rank in words
            if wid not in existing_wids and pos_fr in ("nom", "verbe", "adjectif")
        ][: args.stock_limit]

        for idx, (wid, lem, pos_fr, rank) in enumerate(candidates, 1):
            ck = f"stock:{lem}"
            if ck in cache:
                url = cache[ck].get("url", "")
                src = cache[ck].get("source", "stock")
            else:
                url = ""
                src = ""
                if pixabay_key:
                    url = fetch_pixabay(lem, pixabay_key)
                    if url:
                        src = "pixabay"
                    time.sleep(0.65)  # stay safely under 100/min
                if not url and pexels_key and queries_done < 180:
                    url = fetch_pexels(lem, pexels_key)
                    if url:
                        src = "pexels"
                    time.sleep(1.0)
                cache[ck] = {"url": url, "source": src}
                queries_done += 1
                if queries_done % 25 == 0:
                    save_cache(cache)

            if url:
                cur.execute(
                    "INSERT INTO word_images (word_id, original_url, source) VALUES (?, ?, ?)",
                    (wid, url, src),
                )
                existing_wids.add(wid)
                added += 1
    else:
        print("No PIXABAY_API_KEY/PEXELS_API_KEY set — running zero-key Wikimedia Commons concrete noun fallback...")
        candidates = [
            (wid, lem, pos_fr, rank)
            for wid, lem, pos_fr, rank in words
            if wid not in existing_wids and pos_fr == "nom"
        ][: args.commons_limit]

        for idx, (wid, lem, pos_fr, rank) in enumerate(candidates, 1):
            ck = f"commons:{lem}"
            if ck in cache:
                url = cache[ck].get("url", "")
            else:
                url = fetch_commons_photo(lem)
                cache[ck] = {"url": url, "source": "commons_search"}
                queries_done += 1
                if queries_done % 25 == 0:
                    save_cache(cache)
                    print(f"  Commons fallback {idx}/{len(candidates)} (added={added})")
                time.sleep(0.8)

            if url:
                cur.execute(
                    "INSERT INTO word_images (word_id, original_url, source) VALUES (?, ?, 'commons_search')",
                    (wid, url),
                )
                existing_wids.add(wid)
                added += 1

    save_cache(cache)
    conn.commit()
    conn.close()
    print(f"=== Plan B Stock/Commons Images Added: {added} (new API queries: {queries_done}) ===")


if __name__ == "__main__":
    main()
