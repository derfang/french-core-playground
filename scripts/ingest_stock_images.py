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


def ensure_tables(conn: sqlite3.Connection):
    cols = {r[1] for r in conn.execute("PRAGMA table_info(word_images)").fetchall()}
    if "sense_index" not in cols:
        conn.execute("ALTER TABLE word_images ADD COLUMN sense_index INTEGER DEFAULT 0")
    conn.execute(
        """
        CREATE TABLE IF NOT EXISTS word_image_attempts (
            word_id     INTEGER NOT NULL,
            sense_index INTEGER NOT NULL DEFAULT 0,
            status      TEXT NOT NULL DEFAULT 'empty',
            tried_at    INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (word_id, sense_index)
        )
        """
    )
    conn.commit()


def extract_sense_keyword(lemma: str, definition: str) -> str:
    low_lem = lemma.lower()
    for tok in TOKEN_RE.findall(definition or ""):
        low = tok.lower()
        if low == low_lem or low in FR_STOPWORDS:
            continue
        return low
    return ""


def fetch_pixabay_hits(
    query: str,
    api_key: str,
    per_page: int = 8,
    image_type: str = "photo",
    lang: str = "fr",
) -> list[str]:
    try:
        r = requests.get(
            "https://pixabay.com/api/",
            params={
                "key": api_key,
                "q": query,
                "lang": lang,
                "image_type": image_type,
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


def fetch_unsplash_hits(query: str, access_key: str, per_page: int = 4) -> list[str]:
    try:
        r = requests.get(
            "https://api.unsplash.com/search/photos",
            headers={**HEADERS, "Authorization": f"Client-ID {access_key}"},
            params={
                "query": query,
                "per_page": per_page,
                "content_filter": "high",
            },
            timeout=15,
        )
        if r.status_code == 429:
            print("  Unsplash 429 rate limit hit; skipping remaining Unsplash calls this run.")
            return ["__RATE_LIMIT__"]
        if r.status_code == 200:
            results = r.json().get("results") or []
            urls = []
            for item in results:
                u = (item.get("urls") or {}).get("small") or (item.get("urls") or {}).get("regular") or ""
                if u:
                    urls.append(u)
            return urls
    except Exception:
        pass
    return []


def fetch_pexels_hits(query: str, api_key: str, per_page: int = 4) -> list[str]:
    try:
        r = requests.get(
            "https://api.pexels.com/v1/search",
            headers={**HEADERS, "Authorization": api_key},
            params={"query": query, "per_page": per_page},
            timeout=15,
        )
        if r.status_code == 429:
            print("  Pexels 429 rate limit hit; skipping remaining Pexels calls this run.")
            return ["__RATE_LIMIT__"]
        if r.status_code == 200:
            photos = r.json().get("photos") or []
            urls = []
            for p in photos:
                u = (p.get("src") or {}).get("medium") or (p.get("src") or {}).get("small") or ""
                if u:
                    urls.append(u)
            return urls
    except Exception:
        pass
    return []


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
    parser.add_argument("--stock-limit", type=int, default=600, help="Max words to enrich per run")
    parser.add_argument("--max-requests", type=int, default=1100, help="Hard API request cap per run")
    parser.add_argument("--max-senses", type=int, default=4, help="Max senses per word to attach images to")
    parser.add_argument("--images-per-word", type=int, default=4, help="Target gallery images per word")
    parser.add_argument("--retry-after-days", type=int, default=30, help="Skip recently empty searches for N days")
    parser.add_argument("--retry-empty", action="store_true", help="Ignore cached empty attempts")
    parser.add_argument("--delay", type=float, default=1.8, help="Seconds between Pixabay calls")
    parser.add_argument("--unsplash-max", type=int, default=45, help="Max Unsplash demo requests per run")
    parser.add_argument("--pexels-max", type=int, default=150, help="Max Pexels requests per run")
    args = parser.parse_args()

    pixabay_keys = get_pixabay_keys()
    unsplash_key = (os.environ.get("UNSPLASH_ACCESS_KEY") or "").strip()
    pexels_key = (os.environ.get("PEXELS_API_KEY") or "").strip()
    conn = sqlite3.connect(args.db)
    ensure_tables(conn)
    cur = conn.cursor()

    # Load optional English visual glosses (word-level + per-sense) from word_enrichment
    en_gloss_by_word = {}
    sense_glosses_by_word = {}
    has_enr = cur.execute(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name='word_enrichment'"
    ).fetchone()
    if has_enr:
        enr_cols = {r[1] for r in cur.execute("PRAGMA table_info(word_enrichment)").fetchall()}
        if "sense_glosses_json" in enr_cols:
            for wid_g, gloss, sg_raw in cur.execute(
                "SELECT word_id, en_gloss, sense_glosses_json FROM word_enrichment"
            ):
                if gloss and gloss.strip():
                    en_gloss_by_word[wid_g] = gloss.strip()
                if sg_raw and len(sg_raw.strip()) > 2:
                    try:
                        parsed_sg = json.loads(sg_raw)
                        if isinstance(parsed_sg, dict):
                            sense_glosses_by_word[wid_g] = {
                                str(k): str(v).strip()
                                for k, v in parsed_sg.items()
                                if str(v).strip()
                            }
                    except Exception:
                        pass
        else:
            for wid_g, gloss in cur.execute(
                "SELECT word_id, en_gloss FROM word_enrichment WHERE length(trim(coalesce(en_gloss, ''))) > 0"
            ):
                en_gloss_by_word[wid_g] = gloss.strip()

    now_ts = int(time.time())
    cutoff_ts = now_ts - max(1, args.retry_after_days) * 86400

    existing_pairs = set()
    existing_urls_by_word = {}
    existing_urls_by_sense = {}
    for wid, s_idx, url in cur.execute(
        "SELECT word_id, coalesce(sense_index, 0), original_url FROM word_images WHERE length(trim(coalesce(original_url, ''))) > 0"
    ):
        s_i = int(s_idx)
        if s_i >= 0:
            existing_pairs.add((wid, s_i))
            existing_urls_by_sense.setdefault((wid, s_i), set()).add(url)
        existing_urls_by_word.setdefault(wid, set()).add(url)

    gloss_done_pairs = {
        (wid, int(s_idx))
        for wid, s_idx in cur.execute(
            "SELECT word_id, sense_index FROM word_image_attempts WHERE status = 'found_gloss'"
        )
    }
    recent_empty_gloss_pairs = set()
    recent_empty_pairs = set()
    if not args.retry_empty:
        for wid, s_idx in cur.execute(
            "SELECT word_id, sense_index FROM word_image_attempts WHERE status = 'empty_gloss' AND tried_at >= ?",
            (cutoff_ts,),
        ):
            recent_empty_gloss_pairs.add((wid, int(s_idx)))
        for wid, s_idx in cur.execute(
            "SELECT word_id, sense_index FROM word_image_attempts WHERE status != 'empty_gloss' AND tried_at >= ?",
            (cutoff_ts,),
        ):
            recent_empty_pairs.add((wid, int(s_idx)))

    words = cur.execute(
        "SELECT id, lemma, primary_pos_fr, rank FROM words ORDER BY rank ASC"
    ).fetchall()

    added = 0
    gloss_upgraded_words = 0
    requests_made = 0
    unsplash_reqs = 0
    unsplash_blocked = False
    pexels_reqs = 0
    pexels_blocked = False
    skipped_recent = 0

    def record_attempt(wid: int, s_idx: int, status: str):
        cur.execute(
            """
            INSERT INTO word_image_attempts (word_id, sense_index, status, tried_at)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(word_id, sense_index) DO UPDATE SET
                status = excluded.status,
                tried_at = excluded.tried_at
            """,
            (wid, int(s_idx), status, now_ts),
        )

    def fetch_en_gloss_urls(gloss_query: str, max_pick: int, used_urls: set[str]) -> list[tuple[str, str]]:
        """Query Pixabay (lang='en'), then Unsplash, then Pexels for an English visual gloss."""
        nonlocal requests_made, unsplash_reqs, unsplash_blocked, pexels_reqs, pexels_blocked
        picked: list[tuple[str, str]] = []
        picked_set = set()

        def add_hits(urls: list[str], src_label: str):
            for u in urls:
                if len(picked) >= max_pick:
                    return
                if u and u not in used_urls and u not in picked_set:
                    picked.append((u, src_label))
                    picked_set.add(u)

        if requests_made < args.max_requests:
            key_en = pixabay_keys[requests_made % len(pixabay_keys)]
            en_hits = fetch_pixabay_hits(gloss_query, key_en, per_page=6, image_type="photo", lang="en")
            requests_made += 1
            time.sleep(args.delay)
            add_hits(en_hits, "pixabay_sense")
            if not en_hits and not picked and requests_made < args.max_requests:
                key_en2 = pixabay_keys[requests_made % len(pixabay_keys)]
                en_hits_all = fetch_pixabay_hits(gloss_query, key_en2, per_page=6, image_type="all", lang="en")
                requests_made += 1
                time.sleep(args.delay)
                add_hits(en_hits_all, "pixabay_sense")

        if not picked and unsplash_key and not unsplash_blocked and unsplash_reqs < args.unsplash_max:
            u_hits = fetch_unsplash_hits(gloss_query, unsplash_key, per_page=4)
            unsplash_reqs += 1
            if u_hits == ["__RATE_LIMIT__"]:
                unsplash_blocked = True
            else:
                add_hits(u_hits, "unsplash_sense")

        if not picked and pexels_key and not pexels_blocked and pexels_reqs < args.pexels_max:
            p_hits = fetch_pexels_hits(gloss_query, pexels_key, per_page=4)
            pexels_reqs += 1
            if p_hits == ["__RATE_LIMIT__"]:
                pexels_blocked = True
            else:
                add_hits(p_hits, "pexels_sense")

        return picked

    if pixabay_keys:
        print(
            f"Pixabay Multi-Sense Enrichment active ({len(pixabay_keys)} key(s), "
            f"delay={args.delay}s, budget={args.max_requests} reqs, target={args.images_per_word} imgs/word)..."
        )
        words_processed = 0

        # Priority A — Gemini Gloss-Upgrade Pass (highest rank first)
        # Upgrades words with new Gemini per-sense glosses even if they already have 4 generic photos.
        for wid, lem, pos_fr, rank in words:
            if pos_fr not in ("nom", "verbe", "adjectif", "adverbe"):
                continue
            sg_map = sense_glosses_by_word.get(wid)
            if not sg_map:
                continue
            if words_processed >= args.stock_limit or requests_made >= args.max_requests:
                break

            senses = cur.execute(
                "SELECT sense_index, definition FROM word_senses WHERE word_id = ? ORDER BY sense_index ASC LIMIT ?",
                (wid, args.max_senses),
            ).fetchall()
            if not senses:
                continue

            pending_gloss_senses = []
            for s_idx, _ in senses:
                s_i = int(s_idx)
                gloss = sg_map.get(str(s_i), "").strip()
                if (
                    gloss
                    and (wid, s_i) not in gloss_done_pairs
                    and (wid, s_i) not in recent_empty_gloss_pairs
                ):
                    pending_gloss_senses.append((s_i, gloss))

            if not pending_gloss_senses:
                continue

            words_processed += 1
            gloss_upgraded_words += 1
            used_urls = existing_urls_by_word.setdefault(wid, set())
            for s_i, gloss in pending_gloss_senses:
                if requests_made >= args.max_requests:
                    break
                picked = fetch_en_gloss_urls(gloss, max_pick=2, used_urls=used_urls)
                if picked:
                    for chosen_u, src_label in picked:
                        cur.execute(
                            "INSERT INTO word_images (word_id, sense_index, original_url, source) VALUES (?, ?, ?, ?)",
                            (wid, s_i, chosen_u, src_label),
                        )
                        used_urls.add(chosen_u)
                        existing_urls_by_sense.setdefault((wid, s_i), set()).add(chosen_u)
                        existing_pairs.add((wid, s_i))
                        added += 1
                    record_attempt(wid, s_i, "found_gloss")
                    gloss_done_pairs.add((wid, s_i))
                else:
                    record_attempt(wid, s_i, "empty_gloss")
                    recent_empty_gloss_pairs.add((wid, s_i))

            if words_processed % 25 == 0:
                conn.commit()
                print(
                    f"  [GlossUpgrade] Words={words_processed}/{args.stock_limit} | ImagesAdded={added} "
                    f"| Reqs={requests_made}/{args.max_requests} | Upgraded={gloss_upgraded_words}"
                )

        conn.commit()

        # Priority B — Standard Multi-Sense Fill & General Gallery Backfill (highest rank first)
        for wid, lem, pos_fr, rank in words:
            if pos_fr not in ("nom", "verbe", "adjectif", "adverbe"):
                continue
            used_urls = existing_urls_by_word.setdefault(wid, set())
            if len(used_urls) >= args.images_per_word:
                continue

            senses = cur.execute(
                "SELECT sense_index, definition FROM word_senses WHERE word_id = ? ORDER BY sense_index ASC LIMIT ?",
                (wid, args.max_senses),
            ).fetchall()
            if not senses:
                continue

            missing_senses = [
                (int(s_idx), defn)
                for s_idx, defn in senses
                if (wid, int(s_idx)) not in existing_pairs
                and (wid, int(s_idx)) not in recent_empty_pairs
            ]
            # Even if all senses already have 1 image, fetch extra gallery images up to images_per_word
            # if we have not tried gallery backfill (-1 sentinel) recently.
            needs_gallery_backfill = (
                not missing_senses
                and len(used_urls) < args.images_per_word
                and (wid, -1) not in recent_empty_pairs
            )
            if not missing_senses and not needs_gallery_backfill:
                if (wid, 0) in recent_empty_pairs:
                    skipped_recent += 1
                continue
            if words_processed >= args.stock_limit or requests_made >= args.max_requests:
                break

            words_processed += 1
            fallback_pool = []

            target_slots = missing_senses if missing_senses else [(-1, senses[0][1])]
            for s_idx, defn in target_slots:
                if requests_made >= args.max_requests or len(used_urls) >= args.images_per_word:
                    break

                # Gallery-only backfill queries lemma and stores extras with sense_index = -1
                if s_idx == -1:
                    key = pixabay_keys[requests_made % len(pixabay_keys)]
                    hits = fetch_pixabay_hits(lem, key, per_page=8, image_type="photo", lang="fr")
                    requests_made += 1
                    time.sleep(args.delay)
                    if not hits and requests_made < args.max_requests:
                        key_vec = pixabay_keys[requests_made % len(pixabay_keys)]
                        hits = fetch_pixabay_hits(lem, key_vec, per_page=6, image_type="all", lang="fr")
                        requests_made += 1
                        time.sleep(args.delay)
                    for u in hits:
                        if u not in fallback_pool:
                            fallback_pool.append(u)
                    if not any(u not in used_urls for u in fallback_pool):
                        record_attempt(wid, -1, "empty")
                    continue

                sense_gloss = (sense_glosses_by_word.get(wid) or {}).get(str(s_idx), "").strip()
                word_en_gloss = en_gloss_by_word.get(wid, "").strip()
                query_gloss = sense_gloss or (word_en_gloss if s_idx == 0 else "")

                chosen = None
                src_label = "pixabay"
                matched_from_sense_gloss = False

                # 1. If Gemini visual gloss exists, query with lang="en" FIRST
                if query_gloss and requests_made < args.max_requests:
                    picked_gloss = fetch_en_gloss_urls(query_gloss, max_pick=1, used_urls=used_urls)
                    if picked_gloss:
                        chosen, src_label = picked_gloss[0]
                        if sense_gloss:
                            matched_from_sense_gloss = True
                        else:
                            # Word-level en_gloss fallback for sense 0 uses non-_sense label
                            src_label = src_label.removesuffix("_sense")

                # 2. Fall back to French lemma / lemma+keyword search if no gloss match
                if not chosen and requests_made < args.max_requests:
                    key = pixabay_keys[requests_made % len(pixabay_keys)]
                    if s_idx == 0:
                        hits = fetch_pixabay_hits(lem, key, per_page=8, image_type="photo", lang="fr")
                        requests_made += 1
                        time.sleep(args.delay)
                        if not hits and requests_made < args.max_requests:
                            key_vec = pixabay_keys[requests_made % len(pixabay_keys)]
                            hits = fetch_pixabay_hits(lem, key_vec, per_page=6, image_type="all", lang="fr")
                            requests_made += 1
                            time.sleep(args.delay)
                        for u in hits:
                            if u not in fallback_pool:
                                fallback_pool.append(u)
                        chosen = next((u for u in hits if u not in used_urls), None)
                    else:
                        kw = extract_sense_keyword(lem, defn)
                        if kw:
                            query = f"{lem} {kw}"
                            hits = fetch_pixabay_hits(query, key, per_page=4, image_type="photo", lang="fr")
                            requests_made += 1
                            time.sleep(args.delay)
                            # Do NOT copy sense 0's fallback_pool onto sense_index >= 1!
                            chosen = next((u for u in hits if u not in used_urls), None)

                # 3. Wikimedia Commons fallback for concrete nouns on sense 0
                if not chosen and s_idx == 0 and pos_fr == "nom":
                    commons_url = fetch_commons_photo(lem)
                    if commons_url and commons_url not in used_urls:
                        chosen = commons_url
                        src_label = "commons_search"

                # 4. Unsplash / Pexels fallback when no gloss was tried above
                if not chosen and not query_gloss:
                    query_backup = lem if s_idx == 0 else ""
                    if query_backup:
                        if unsplash_key and not unsplash_blocked and unsplash_reqs < args.unsplash_max:
                            u_hits = fetch_unsplash_hits(query_backup, unsplash_key, per_page=4)
                            unsplash_reqs += 1
                            if u_hits == ["__RATE_LIMIT__"]:
                                unsplash_blocked = True
                            else:
                                for u in u_hits:
                                    if u not in fallback_pool:
                                        fallback_pool.append(u)
                                chosen = next((u for u in u_hits if u not in used_urls), None)
                                if chosen:
                                    src_label = "unsplash"

                        if not chosen and pexels_key and not pexels_blocked and pexels_reqs < args.pexels_max:
                            p_hits = fetch_pexels_hits(query_backup, pexels_key, per_page=4)
                            pexels_reqs += 1
                            if p_hits == ["__RATE_LIMIT__"]:
                                pexels_blocked = True
                            else:
                                for u in p_hits:
                                    if u not in fallback_pool:
                                        fallback_pool.append(u)
                                chosen = next((u for u in p_hits if u not in used_urls), None)
                                if chosen:
                                    src_label = "pexels"

                if chosen:
                    if src_label == "pixabay" and "wikimedia.org" in chosen:
                        src_label = "commons_search"
                    cur.execute(
                        "INSERT INTO word_images (word_id, sense_index, original_url, source) VALUES (?, ?, ?, ?)",
                        (wid, int(s_idx), chosen, src_label),
                    )
                    used_urls.add(chosen)
                    existing_urls_by_sense.setdefault((wid, int(s_idx)), set()).add(chosen)
                    existing_pairs.add((wid, int(s_idx)))
                    if matched_from_sense_gloss:
                        record_attempt(wid, int(s_idx), "found_gloss")
                        gloss_done_pairs.add((wid, int(s_idx)))
                    else:
                        record_attempt(wid, int(s_idx), "found")
                    added += 1
                else:
                    record_attempt(wid, int(s_idx), "empty_gloss" if sense_gloss else "empty")

            # Attach extra unused hits from fallback_pool directly into general gallery
            # with sense_index = -1 (NOT 0!) and ZERO extra Pixabay API requests.
            if fallback_pool and len(used_urls) < args.images_per_word:
                backfill_added = 0
                for extra_u in fallback_pool:
                    if len(used_urls) >= args.images_per_word:
                        break
                    if extra_u not in used_urls:
                        cur.execute(
                            "INSERT INTO word_images (word_id, sense_index, original_url, source) VALUES (?, -1, ?, 'pixabay')",
                            (wid, extra_u),
                        )
                        used_urls.add(extra_u)
                        added += 1
                        backfill_added += 1
                if needs_gallery_backfill and backfill_added > 0:
                    record_attempt(wid, -1, "found")

            if words_processed % 25 == 0:
                conn.commit()
                print(
                    f"  Words={words_processed}/{args.stock_limit} | ImagesAdded={added} "
                    f"| Reqs={requests_made}/{args.max_requests} | SkippedCached={skipped_recent}"
                )

        conn.commit()
    else:
        print("No PIXABAY_API_KEY set — running zero-key Wikimedia Commons concrete noun fallback...")
        existing_wids = {wid for wid, _ in existing_pairs}
        candidates = [
            (wid, lem, pos_fr, rank)
            for wid, lem, pos_fr, rank in words
            if wid not in existing_wids
            and pos_fr == "nom"
            and (wid, 0) not in recent_empty_pairs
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
                record_attempt(wid, 0, "found")
                added += 1
            else:
                record_attempt(wid, 0, "empty")
            if idx % 25 == 0:
                conn.commit()
                print(f"  Commons fallback {idx}/{len(candidates)} (added={added})")
        conn.commit()

    conn.close()
    print(f"=== Plan B Images Added: {added} (API requests: {requests_made}, skipped cached: {skipped_recent}) ===")


if __name__ == "__main__":
    main()
