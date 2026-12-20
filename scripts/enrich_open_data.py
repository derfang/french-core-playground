#!/usr/bin/env python3
"""
enrich_open_data.py — Zero-Key Open-Data Enrichment Across All 21,034 Lemmas

Uses polite batched requests to French Wiktionary MediaWiki API (`fr.wiktionary.org`)
to fill remaining gaps additively without altering existing word IDs:
  - Missing IPA (`words.ipa`)
  - Missing example sentences (`word_senses.best_example`)
  - Additional synonyms, antonyms, homophones/paronyms (`word_relations`)
  - Etymology -> `word_enrichment.facts_json`
  - Proverbs / sayings -> `word_enrichment.wisdom_json`
  - Usage notes -> `word_enrichment.usage`
  - Locutions / collocations -> `word_enrichment.collocations_json`

Tracks attempted words in `word_enrichment_attempts` (`source='wiktionary_open'`)
so scheduled daily runs never waste requests repeating already-checked words.
"""

import argparse
import json
import re
import sqlite3
import time
import requests

DB_PATH = "data_cache/master_fr.db"
API_URL = "https://fr.wiktionary.org/w/api.php"
HEADERS = {
    "User-Agent": "FrenchCorePlayground/1.0 (https://github.com/derfang/french-core-playground)"
}

WIKI_LINK_RE = re.compile(r"\[\[([^|\]]+)(?:\|[^\]]+)?\]\]")
TEMPLATE_STRIP_RE = re.compile(r"\{\{[^{}]*\}\}")
REF_STRIP_RE = re.compile(r"<ref[^>]*>.*?</ref>|<ref[^/>]*/>", re.DOTALL | re.IGNORECASE)
TAG_STRIP_RE = re.compile(r"<[^>]+>")
PRON_RE = re.compile(r"\{\{pron\|([^|}]+)\|fr", re.IGNORECASE)


def ensure_enrichment_tables(conn: sqlite3.Connection):
    conn.execute(
        """
        CREATE TABLE IF NOT EXISTS word_enrichment (
            word_id           INTEGER PRIMARY KEY,
            usage             TEXT DEFAULT '',
            collocations_json TEXT DEFAULT '[]',
            comparisons_json  TEXT DEFAULT '[]',
            wisdom_json       TEXT DEFAULT '[]',
            facts_json        TEXT DEFAULT '[]',
            tips_json         TEXT DEFAULT '[]',
            en_gloss          TEXT DEFAULT '',
            missing_example   TEXT DEFAULT '',
            updated_at        INTEGER NOT NULL DEFAULT 0,
            FOREIGN KEY(word_id) REFERENCES words(id)
        )
        """
    )
    conn.execute(
        """
        CREATE TABLE IF NOT EXISTS word_enrichment_attempts (
            word_id   INTEGER NOT NULL,
            source    TEXT NOT NULL,
            status    TEXT NOT NULL DEFAULT 'ok',
            tried_at  INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (word_id, source)
        )
        """
    )
    conn.commit()


def clean_wikitext(raw: str) -> str:
    s = REF_STRIP_RE.sub("", raw or "")
    # Replace wiki links [[target|display]] or [[target]] with display text
    s = re.sub(r"\[\[(?:[^|\]]+\|)?([^\]]+)\]\]", r"\1", s)
    # Unwrap simple French etymology templates like {{étyl|la|fr|mot=...}}
    s = re.sub(r"\{\{langue\|fr\}\}", "français", s)
    s = TEMPLATE_STRIP_RE.sub("", s)
    s = TAG_STRIP_RE.sub("", s)
    s = s.replace("'''", "").replace("''", "")
    s = re.sub(r"\s+", " ", s).strip(" :-•\t\n\r")
    return s


def extract_french_section(wikitext: str) -> str:
    if not wikitext:
        return ""
    m = re.search(r"==\s*\{\{langue\|fr\}\}\s*==(.*?)(?=\n==\s*\{\{langue\||\Z)", wikitext, re.DOTALL)
    return m.group(1) if m else ""


def extract_subsection(fr_sec: str, headers: list[str]) -> str:
    if not fr_sec:
        return ""
    for hdr in headers:
        pattern = rf"===\s*\{{\{{S\|{hdr}[^}}]*\}}\}}\s*===(.*?)(?=\n===\s*\{{{{S\||\n==[^=]|\Z)"
        m = re.search(pattern, fr_sec, re.DOTALL | re.IGNORECASE)
        if m:
            return m.group(1)
    return ""


def parse_links(block: str, limit: int = 8) -> list[str]:
    if not block:
        return []
    out = []
    seen = set()
    for m in WIKI_LINK_RE.findall(block):
        t = m.strip()
        if not t or ":" in t or t.startswith("#") or len(t) > 60:
            continue
        low = t.lower()
        if low not in seen:
            seen.add(low)
            out.append(t)
        if len(out) >= limit:
            break
    return out


def parse_bullet_lines(block: str, limit: int = 4, min_len: int = 12, max_len: int = 220) -> list[str]:
    if not block:
        return []
    out = []
    seen = set()
    for line in block.splitlines():
        line = line.strip()
        if not line.startswith("*"):
            continue
        cleaned = clean_wikitext(line.lstrip("*").strip())
        if len(cleaned) < min_len or len(cleaned) > max_len:
            continue
        if cleaned.lower() not in seen:
            seen.add(cleaned.lower())
            out.append(cleaned)
        if len(out) >= limit:
            break
    return out


def extract_example_from_fr(fr_sec: str) -> str:
    for line in fr_sec.splitlines():
        if line.strip().startswith("#*"):
            cleaned = clean_wikitext(line.strip()[2:])
            if 15 <= len(cleaned) <= 220 and not cleaned.startswith("{"):
                return cleaned
    return ""


def fetch_wiktionary_batch(session: requests.Session, titles: list[str]) -> dict[str, str]:
    try:
        r = session.get(
            API_URL,
            params={
                "action": "query",
                "prop": "revisions",
                "rvprop": "content",
                "rvslots": "main",
                "format": "json",
                "formatversion": 2,
                "titles": "|".join(titles),
            },
            timeout=25,
        )
        if r.status_code != 200:
            return {}
        pages = r.json().get("query", {}).get("pages", [])
        result = {}
        for p in pages:
            title = p.get("title") or ""
            revs = p.get("revisions") or []
            if title and revs:
                content = revs[0].get("slots", {}).get("main", {}).get("content", "")
                if content:
                    result[title] = content
        return result
    except Exception:
        return {}


def merge_json_list(existing_raw: str, additions: list[str], limit: int = 12) -> str:
    try:
        cur_list = json.loads(existing_raw) if existing_raw else []
        if not isinstance(cur_list, list):
            cur_list = []
    except Exception:
        cur_list = []
    seen = {str(x).strip().lower() for x in cur_list if str(x).strip()}
    for item in additions:
        c = item.strip()
        if c and c.lower() not in seen:
            cur_list.append(c)
            seen.add(c.lower())
        if len(cur_list) >= limit:
            break
    return json.dumps(cur_list, ensure_ascii=False)


def main():
    parser = argparse.ArgumentParser(description="Zero-key French Wiktionary open-data enrichment.")
    parser.add_argument("--db", default=DB_PATH)
    parser.add_argument("--max-words", type=int, default=800, help="Max words to inspect per run")
    parser.add_argument("--batch-size", type=int, default=40, help="Titles per MediaWiki API batch (<=50)")
    parser.add_argument("--delay", type=float, default=0.8, help="Polite seconds between batches")
    parser.add_argument("--retry-after-days", type=int, default=45)
    args = parser.parse_args()

    conn = sqlite3.connect(args.db)
    ensure_enrichment_tables(conn)
    cur = conn.cursor()

    now_ts = int(time.time())
    cutoff_ts = now_ts - max(1, args.retry_after_days) * 86400

    attempted = {
        r[0]
        for r in cur.execute(
            "SELECT word_id FROM word_enrichment_attempts WHERE source = 'wiktionary_open' AND tried_at >= ?",
            (cutoff_ts,),
        )
    }

    # Always prioritize words missing IPA/example first, then by rank ascending
    rows = cur.execute(
        """
        SELECT w.id, w.lemma, w.ipa, w.rank,
               EXISTS(SELECT 1 FROM word_senses s WHERE s.word_id = w.id AND length(trim(coalesce(s.best_example, ''))) > 0) AS has_ex,
               EXISTS(SELECT 1 FROM word_audio_sentences a WHERE a.word_id = w.id) AS has_aud
        FROM words w
        ORDER BY
          CASE WHEN length(trim(coalesce(w.ipa, ''))) = 0 THEN 0
               WHEN has_ex = 0 AND has_aud = 0 THEN 1
               ELSE 2 END ASC,
          w.rank ASC
        """
    ).fetchall()

    targets = [r for r in rows if r[0] not in attempted][: args.max_words]
    if not targets:
        print("Open-data backfill: no un-attempted words left.")
        conn.close()
        return

    print(f"Open-data Wiktionary backfill: inspecting {len(targets)} word(s) in batches of {args.batch_size}...")
    session = requests.Session()
    session.headers.update(HEADERS)

    ipa_filled = 0
    ex_filled = 0
    rel_boosted = 0
    enrich_updated = 0

    for i in range(0, len(targets), args.batch_size):
        batch = targets[i : i + args.batch_size]
        titles = [r[1] for r in batch]
        pages = fetch_wiktionary_batch(session, titles)
        time.sleep(args.delay)

        for wid, lemma, ipa, rank, has_ex, has_aud in batch:
            wikitext = pages.get(lemma, "")
            fr_sec = extract_french_section(wikitext)
            if not fr_sec:
                cur.execute(
                    """
                    INSERT INTO word_enrichment_attempts (word_id, source, status, tried_at)
                    VALUES (?, 'wiktionary_open', 'missing', ?)
                    ON CONFLICT(word_id, source) DO UPDATE SET status='missing', tried_at=excluded.tried_at
                    """,
                    (wid, now_ts),
                )
                continue

            # 1. Missing IPA
            if not (ipa or "").strip():
                pm = PRON_RE.search(fr_sec)
                if pm:
                    clean_ipa = pm.group(1).strip().strip("/")
                    if clean_ipa:
                        cur.execute("UPDATE words SET ipa = ? WHERE id = ?", (clean_ipa, wid))
                        ipa_filled += 1

            # 2. Missing example sentence
            if not has_ex and not has_aud:
                ex_cand = extract_example_from_fr(fr_sec)
                if ex_cand:
                    first_sense = cur.execute(
                        "SELECT id FROM word_senses WHERE word_id = ? ORDER BY sense_index ASC LIMIT 1",
                        (wid,),
                    ).fetchone()
                    if first_sense:
                        cur.execute(
                            "UPDATE word_senses SET best_example = ? WHERE id = ? AND length(trim(coalesce(best_example, ''))) = 0",
                            (ex_cand, first_sense[0]),
                        )
                        ex_filled += 1

            # 3. Extra synonyms / antonyms / homophones / paronyms
            syns = parse_links(extract_subsection(fr_sec, ["synonymes", "quasi-synonymes"]), limit=10)
            ants = parse_links(extract_subsection(fr_sec, ["antonymes"]), limit=10)
            paros = parse_links(extract_subsection(fr_sec, ["homophones", "paronymes"]), limit=8)
            syns = [x for x in syns if x.lower() != lemma.lower()]
            ants = [x for x in ants if x.lower() != lemma.lower()]
            paros = [x for x in paros if x.lower() != lemma.lower()]

            if syns or ants or paros:
                rel = cur.execute(
                    "SELECT synonyms_json, antonyms_json, homophones_json FROM word_relations WHERE word_id = ?",
                    (wid,),
                ).fetchone()
                if rel:
                    new_sy = merge_json_list(rel[0], syns, limit=12)
                    new_an = merge_json_list(rel[1], ants, limit=12)
                    new_hm = merge_json_list(rel[2], paros, limit=10)
                    if (new_sy, new_an, new_hm) != (rel[0], rel[1], rel[2]):
                        cur.execute(
                            "UPDATE word_relations SET synonyms_json=?, antonyms_json=?, homophones_json=? WHERE word_id=?",
                            (new_sy, new_an, new_hm, wid),
                        )
                        rel_boosted += 1

            # 4. Etymology -> facts_json, Proverbs -> wisdom_json, Usage note -> usage, Locutions -> collocations_json
            ety_block = extract_subsection(fr_sec, ["étymologie"])
            ety_lines = parse_bullet_lines(ety_block, limit=2, min_len=20, max_len=240)
            note_block = extract_subsection(fr_sec, ["notes?", "remarques?"])
            note_lines = parse_bullet_lines(note_block, limit=1, min_len=20, max_len=260)
            proverbs = parse_bullet_lines(extract_subsection(fr_sec, ["proverbes", "dictons"]), limit=3, min_len=10, max_len=160)
            collocs = parse_links(extract_subsection(fr_sec, ["locutions", "expressions", "vocabulaire"]), limit=6)
            collocs = [c for c in collocs if " " in c and c.lower() != lemma.lower()]

            if ety_lines or note_lines or proverbs or collocs:
                cur_enr = cur.execute(
                    "SELECT usage, collocations_json, wisdom_json, facts_json FROM word_enrichment WHERE word_id = ?",
                    (wid,),
                ).fetchone()
                if cur_enr:
                    usage_val = cur_enr[0] or (note_lines[0] if note_lines else "")
                    col_val = merge_json_list(cur_enr[1], collocs, limit=8)
                    wis_val = merge_json_list(cur_enr[2], proverbs, limit=4)
                    fac_val = merge_json_list(cur_enr[3], ety_lines, limit=4)
                    cur.execute(
                        """
                        UPDATE word_enrichment
                        SET usage=?, collocations_json=?, wisdom_json=?, facts_json=?, updated_at=?
                        WHERE word_id=?
                        """,
                        (usage_val, col_val, wis_val, fac_val, now_ts, wid),
                    )
                else:
                    cur.execute(
                        """
                        INSERT INTO word_enrichment (word_id, usage, collocations_json, wisdom_json, facts_json, updated_at)
                        VALUES (?, ?, ?, ?, ?, ?)
                        """,
                        (
                            wid,
                            note_lines[0] if note_lines else "",
                            json.dumps(collocs, ensure_ascii=False),
                            json.dumps(proverbs, ensure_ascii=False),
                            json.dumps(ety_lines, ensure_ascii=False),
                            now_ts,
                        ),
                    )
                enrich_updated += 1

            cur.execute(
                """
                INSERT INTO word_enrichment_attempts (word_id, source, status, tried_at)
                VALUES (?, 'wiktionary_open', 'ok', ?)
                ON CONFLICT(word_id, source) DO UPDATE SET status='ok', tried_at=excluded.tried_at
                """,
                (wid, now_ts),
            )

        conn.commit()
        if (i // args.batch_size + 1) % 5 == 0:
            print(f"  Processed {min(i + args.batch_size, len(targets))}/{len(targets)} | ipa={ipa_filled} ex={ex_filled} rel={rel_boosted} enr={enrich_updated}")

    conn.close()
    print(f"=== Open-Data Backfill Done: ipa={ipa_filled}, ex={ex_filled}, relations={rel_boosted}, enrichment={enrich_updated} ===")


if __name__ == "__main__":
    main()
