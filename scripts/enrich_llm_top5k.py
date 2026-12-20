#!/usr/bin/env python3
"""
enrich_llm_top5k.py — Free-Tier Gemini Bilingual Enrichment for Top 5,000 Words

Batches 30 words per request × 18 requests/day (~540 words/day, ~13s delay),
staying safely within the single-project Gemini free tier (5 RPM / 250K TPM / 20 RPD).
Gracefully exits 0 if `GEMINI_API_KEY` is unset.

Populates additive `word_enrichment` columns matching `WordData`:
  - usage             -> Bilingual note (FR primary + short EN hint)
  - collocations_json -> Common natural French pairings
  - comparisons_json  -> ["confusable_word|FR distinction (EN hint)"]
  - wisdom_json       -> French proverbs / idioms with short EN gloss
  - facts_json        -> Etymology / cultural notes (FR + short EN hint)
  - tips_json         -> [{"sense_index":0,"title":...,"desc":...,"example":...}]
  - en_gloss          -> 1-3 word English visual keyword for stock image search
  - missing_example   -> Fallback natural French example if word has none
"""

import argparse
import json
import os
import re
import sqlite3
import sys
import time
import requests

DB_PATH = "data_cache/master_fr.db"
GEMINI_BASE = "https://generativelanguage.googleapis.com/v1beta"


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


def resolve_gemini_model(api_key: str, override: str) -> str:
    if override.strip():
        return override.strip().removeprefix("models/")
    # Discover available Helium / flagship Flash text model on this API key
    try:
        r = requests.get(
            f"{GEMINI_BASE}/models",
            params={"key": api_key},
            timeout=15,
        )
        if r.status_code == 200:
            models = r.json().get("models") or []
            supported = [
                m["name"].removeprefix("models/")
                for m in models
                if "generateContent" in (m.get("supportedGenerationMethods") or [])
            ]
            skip_tokens = (
                "flash-lite",
                "image",
                "tts",
                "audio",
                "embed",
                "live",
                "transcribe",
                "decision",
                "robotics",
                "computer-use",
                "lyria",
                "genie",
                "banana",
            )
            for needle in ("helium", "4-hydrogen", "3.8-flash", "3.6-flash", "3-flash", "2.5-flash", "flash"):
                for name in supported:
                    low = name.lower()
                    if needle in low and not any(tok in low for tok in skip_tokens):
                        return name
            # Print available names for visibility if no preferred match found
            print(f"  Available Gemini text models: {supported[:20]}")
    except Exception:
        pass
    return "gemini-helium"


def strip_json_fences(text: str) -> str:
    t = (text or "").strip()
    if t.startswith("```"):
        t = re.sub(r"^```[a-zA-Z0-9_-]*\s*", "", t)
        t = re.sub(r"\s*```$", "", t)
    return t.strip()


def parse_json_array_resilient(raw_text: str):
    cleaned = strip_json_fences(raw_text)
    try:
        return json.loads(cleaned)
    except json.JSONDecodeError:
        # Repair stray unescaped backslashes (e.g., French \' escapes inside JSON strings)
        repaired = re.sub(r'\\(?![\"\\/bfnrtu])', "", cleaned)
        return json.loads(repaired)


def build_prompt(batch: list[tuple]) -> str:
    items = [
        {
            "id": wid,
            "word": lemma,
            "pos": badge,
            "meaning": (short_m or "")[:100],
            "needs_example": not bool(has_ex),
        }
        for wid, lemma, badge, short_m, has_ex in batch
    ]
    return (
        "You are an expert French lexicographer building a bilingual learner dictionary "
        "(French primary, concise English hint in parentheses where helpful).\n"
        "For EACH item below, return a JSON array of objects with EXACT keys:\n"
        "  - id (int, must match input id)\n"
        "  - en_gloss (string: 1-2 English words describing a concrete visual scene for stock photos, empty if pure grammar)\n"
        "  - usage (string, <=220 chars: grammar/preposition/register note in French + short EN hint)\n"
        "  - collocations (array of 2-4 natural French pairings, e.g. [\"prendre une décision\", \"faire attention\"])\n"
        "  - comparisons (array of 0-2 strings formatted \"other_word|FR distinction (short EN hint)\", empty if no confusable word)\n"
        "  - wisdom (array of 0-2 real French proverbs/sayings with short EN gloss, empty if none truly fit)\n"
        "  - facts (array of 0-2 concise etymology/culture facts in FR + short EN hint)\n"
        "  - tips (array of 0-2 objects {\"sense_index\":0,\"title\":\"...\",\"desc\":\"...\",\"example\":\"...\"} for gender/conjugation/memory tricks)\n"
        "  - example (string: natural French example sentence ONLY if needs_example=true, else \"\")\n\n"
        "Do NOT invent fake proverbs. Return ONLY valid JSON array, no markdown fences, no commentary.\n"
        f"INPUT:\n{json.dumps(items, ensure_ascii=False)}"
    )


def call_gemini(api_key: str, model: str, prompt: str) -> tuple[str, int]:
    url = f"{GEMINI_BASE}/models/{model}:generateContent"
    payload = {
        "contents": [{"parts": [{"text": prompt}]}],
        "generationConfig": {
            "temperature": 0.3,
            "responseMimeType": "application/json",
        },
    }
    r = requests.post(
        url,
        headers={"Content-Type": "application/json", "x-goog-api-key": api_key},
        params={"key": api_key},
        json=payload,
        timeout=90,
    )
    if r.status_code != 200:
        return ("", r.status_code)
    data = r.json()
    cands = data.get("candidates") or []
    if not cands:
        return ("", 200)
    parts = (cands[0].get("content") or {}).get("parts") or []
    text = "".join(p.get("text", "") for p in parts if isinstance(p, dict))
    return (text, 200)


def sanitize_str(val, max_len: int = 260) -> str:
    if not isinstance(val, str):
        return ""
    return re.sub(r"\s+", " ", val).strip()[:max_len]


def sanitize_str_list(val, limit: int = 4, max_len: int = 220) -> list[str]:
    if not isinstance(val, list):
        return []
    out = []
    seen = set()
    for item in val:
        s = sanitize_str(item, max_len=max_len)
        if s and s.lower() not in seen:
            out.append(s)
            seen.add(s.lower())
        if len(out) >= limit:
            break
    return out


def sanitize_comparisons(val, lemma: str) -> list[str]:
    if not isinstance(val, list):
        return []
    out = []
    low_lem = lemma.strip().lower()
    for item in val:
        s = sanitize_str(item, max_len=240)
        if "|" not in s:
            continue
        other, expl = s.split("|", 1)
        other = other.strip()
        expl = expl.strip()
        if not other or not expl or other.lower() == low_lem:
            continue
        out.append(f"{other}|{expl}")
        if len(out) >= 2:
            break
    return out


def sanitize_tips(val) -> list[dict]:
    if not isinstance(val, list):
        return []
    out = []
    for item in val:
        if not isinstance(item, dict):
            continue
        title = sanitize_str(item.get("title", ""), 80).replace("|", "/")
        desc = sanitize_str(item.get("desc", ""), 220).replace("|", "/")
        ex = sanitize_str(item.get("example", ""), 180).replace("|", "/")
        if not title and not desc:
            continue
        idx = item.get("sense_index", 0)
        try:
            idx = max(0, int(idx))
        except Exception:
            idx = 0
        out.append({"sense_index": idx, "title": title, "desc": desc, "example": ex})
        if len(out) >= 2:
            break
    return out


def main():
    parser = argparse.ArgumentParser(description="Free-tier Gemini bilingual enrichment for Top 5k words.")
    parser.add_argument("--db", default=DB_PATH)
    parser.add_argument("--max-rank", type=int, default=0, help="0 = all words ordered by rank ASC")
    parser.add_argument("--batch-size", type=int, default=30)
    parser.add_argument("--max-requests", type=int, default=18)
    parser.add_argument("--delay", type=float, default=13.0)
    parser.add_argument("--model", default=os.environ.get("GEMINI_MODEL", ""))
    args = parser.parse_args()

    api_key = (os.environ.get("GEMINI_API_KEY") or "").strip()
    if not api_key:
        print("Skipping Gemini enrichment: GEMINI_API_KEY not set.")
        return

    conn = sqlite3.connect(args.db)
    ensure_enrichment_tables(conn)
    cur = conn.cursor()

    source_tag = "gemini_helium"
    done_ids = {
        r[0]
        for r in cur.execute(
            "SELECT word_id FROM word_enrichment_attempts WHERE source = ? AND status = 'ok'",
            (source_tag,),
        )
    }

    if args.max_rank and args.max_rank > 0:
        rows = cur.execute(
            """
            SELECT w.id, w.lemma, w.badge, w.short_meaning,
                   (EXISTS(SELECT 1 FROM word_senses s WHERE s.word_id = w.id AND length(trim(coalesce(s.best_example, ''))) > 0)
                    OR EXISTS(SELECT 1 FROM word_audio_sentences a WHERE a.word_id = w.id)) AS has_ex
            FROM words w
            WHERE w.rank <= ?
            ORDER BY w.rank ASC
            """,
            (args.max_rank,),
        ).fetchall()
    else:
        rows = cur.execute(
            """
            SELECT w.id, w.lemma, w.badge, w.short_meaning,
                   (EXISTS(SELECT 1 FROM word_senses s WHERE s.word_id = w.id AND length(trim(coalesce(s.best_example, ''))) > 0)
                    OR EXISTS(SELECT 1 FROM word_audio_sentences a WHERE a.word_id = w.id)) AS has_ex
            FROM words w
            ORDER BY w.rank ASC
            """
        ).fetchall()

    pending = [r for r in rows if r[0] not in done_ids]
    if not pending:
        label = f"Top {args.max_rank}" if args.max_rank and args.max_rank > 0 else "all"
        print(f"All {label} words already enriched by Gemini!")
        conn.close()
        return

    model = resolve_gemini_model(api_key, args.model)
    print(f"Gemini enrichment active (model={model}, pending={len(pending)}, batch={args.batch_size}, budget={args.max_requests} reqs, delay={args.delay}s)...")

    now_ts = int(time.time())
    requests_made = 0
    enriched = 0

    for i in range(0, len(pending), args.batch_size):
        if requests_made >= args.max_requests:
            break
        batch = pending[i : i + args.batch_size]
        lemma_by_id = {r[0]: r[1] for r in batch}
        needs_ex_by_id = {r[0]: (not bool(r[4])) for r in batch}
        prompt = build_prompt(batch)

        raw_text, status = call_gemini(api_key, model, prompt)
        requests_made += 1

        if status == 429:
            print(f"  Gemini HTTP 429 hit after {requests_made} req(s) — stopping gracefully until next daily reset.")
            break
        if status != 200 or not raw_text:
            print(f"  Gemini batch failed (HTTP {status}); stopping this batch cleanly.")
            if status in (401, 403, 404):
                break
            time.sleep(args.delay)
            continue

        try:
            parsed = parse_json_array_resilient(raw_text)
            if not isinstance(parsed, list):
                raise ValueError("Expected JSON array")
        except Exception as e:
            print(f"  JSON parse error on batch {requests_made}: {e}")
            time.sleep(args.delay)
            continue

        batch_ok = 0
        for obj in parsed:
            if not isinstance(obj, dict):
                continue
            try:
                wid = int(obj.get("id"))
            except Exception:
                continue
            if wid not in lemma_by_id:
                continue

            lemma = lemma_by_id[wid]
            usage = sanitize_str(obj.get("usage", ""), 260)
            collocs = sanitize_str_list(obj.get("collocations"), limit=4, max_len=120)
            comps = sanitize_comparisons(obj.get("comparisons"), lemma)
            wisdom = sanitize_str_list(obj.get("wisdom"), limit=2, max_len=200)
            facts = sanitize_str_list(obj.get("facts"), limit=2, max_len=240)
            tips = sanitize_tips(obj.get("tips"))
            en_gloss = sanitize_str(obj.get("en_gloss", ""), 60)
            missing_ex = sanitize_str(obj.get("example", ""), 220) if needs_ex_by_id.get(wid) else ""

            existing = cur.execute(
                "SELECT usage, collocations_json, comparisons_json, wisdom_json, facts_json, tips_json, en_gloss, missing_example FROM word_enrichment WHERE word_id = ?",
                (wid,),
            ).fetchone()

            if existing:
                # Replace earlier Flash-Lite outputs with Gemini Helium results when non-empty,
                # preserving any open-data fallback fields only if Helium returned empty.
                cur.execute(
                    """
                    UPDATE word_enrichment
                    SET usage=?, collocations_json=?, comparisons_json=?, wisdom_json=?, facts_json=?,
                        tips_json=?, en_gloss=?, missing_example=?, updated_at=?
                    WHERE word_id=?
                    """,
                    (
                        usage or existing[0],
                        json.dumps(collocs, ensure_ascii=False) if collocs else existing[1],
                        json.dumps(comps, ensure_ascii=False) if comps else existing[2],
                        json.dumps(wisdom, ensure_ascii=False) if wisdom else existing[3],
                        json.dumps(facts, ensure_ascii=False) if facts else existing[4],
                        json.dumps(tips, ensure_ascii=False) if tips else existing[5],
                        en_gloss or existing[6],
                        missing_ex or existing[7],
                        now_ts,
                        wid,
                    ),
                )
            else:
                cur.execute(
                    """
                    INSERT INTO word_enrichment (
                        word_id, usage, collocations_json, comparisons_json,
                        wisdom_json, facts_json, tips_json, en_gloss, missing_example, updated_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    (
                        wid,
                        usage,
                        json.dumps(collocs, ensure_ascii=False),
                        json.dumps(comps, ensure_ascii=False),
                        json.dumps(wisdom, ensure_ascii=False),
                        json.dumps(facts, ensure_ascii=False),
                        json.dumps(tips, ensure_ascii=False),
                        en_gloss,
                        missing_ex,
                        now_ts,
                    ),
                )

            cur.execute(
                """
                INSERT INTO word_enrichment_attempts (word_id, source, status, tried_at)
                VALUES (?, ?, 'ok', ?)
                ON CONFLICT(word_id, source) DO UPDATE SET status='ok', tried_at=excluded.tried_at
                """,
                (wid, source_tag, now_ts),
            )
            batch_ok += 1
            enriched += 1

        conn.commit()
        print(f"  Batch {requests_made}/{args.max_requests}: enriched {batch_ok}/{len(batch)} words (total={enriched})")
        if requests_made < args.max_requests:
            time.sleep(args.delay)

    conn.close()
    print(f"=== Gemini Enrichment Done: {enriched} words in {requests_made} request(s) ===")


if __name__ == "__main__":
    main()
