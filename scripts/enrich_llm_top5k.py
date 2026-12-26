#!/usr/bin/env python3
"""
enrich_llm_top5k.py — Deep Multi-Sense Gemini Helium Enrichment (All 21,034 Words)

Batches 12 words per request × 18 requests/day (~216 deeply enriched words/day, ~13s delay),
staying safely within the single-project Gemini Helium free tier (5 RPM / 250K TPM / 20 RPD).
Gracefully exits 0 if `GEMINI_API_KEY` is unset.

Enriches BOTH additive `word_enrichment` AND non-destructively improves core tables:
  - en_meaning        -> Crisp 1-3 word English translation (replaces Google Translate for EN)
  - short_meaning     -> Natural learner-friendly French summary (never touches lemma/gender/rank)
  - ipa               -> Fills ONLY missing IPA entries (22 words)
  - multi-sense       -> Polishes up to 4 existing senses in place (de, ex, reg, sy, op, per-sense gloss)
                         and optionally appends 1 missing major everyday sense
  - homophones        -> Merges authentic French homophones / spelling traps into word_relations
  - compounds         -> French compound words/terms (WordPhrase: do, de, ex, ty='composé')
  - phrases           -> Idioms/expressions with bilingual de + ex
  - usage / collocations / comparisons / wisdom / facts / tips
  - en_gloss          -> Concrete 1-2 word English visual query for stock image search
"""

import argparse
import json
import os
import re
import sqlite3
import time
import uuid
import requests

DB_PATH = "data_cache/master_fr.db"
GEMINI_BASE = "https://generativelanguage.googleapis.com/v1beta"
# 2026-12-23T14:30:00Z — after Dec 23 default-HIGH run (09:51Z) and before commit eb144123 / Dec 24 LOW run (09:49Z)
HELIUM_LOW_START_TS = 1798036200


def ensure_enrichment_tables(conn: sqlite3.Connection):
    conn.execute(
        """
        CREATE TABLE IF NOT EXISTS word_enrichment (
            word_id            INTEGER PRIMARY KEY,
            usage              TEXT DEFAULT '',
            collocations_json  TEXT DEFAULT '[]',
            comparisons_json   TEXT DEFAULT '[]',
            wisdom_json        TEXT DEFAULT '[]',
            facts_json         TEXT DEFAULT '[]',
            tips_json          TEXT DEFAULT '[]',
            en_gloss           TEXT DEFAULT '',
            missing_example    TEXT DEFAULT '',
            en_meaning         TEXT DEFAULT '',
            compounds_json     TEXT DEFAULT '[]',
            phrases_json       TEXT DEFAULT '[]',
            sense_glosses_json TEXT DEFAULT '{}',
            updated_at         INTEGER NOT NULL DEFAULT 0,
            FOREIGN KEY(word_id) REFERENCES words(id)
        )
        """
    )
    # Additive migrations for existing DBs created before these columns existed
    existing_cols = {r[1] for r in conn.execute("PRAGMA table_info(word_enrichment)").fetchall()}
    add_cols = [
        ("en_meaning", "TEXT DEFAULT ''"),
        ("compounds_json", "TEXT DEFAULT '[]'"),
        ("phrases_json", "TEXT DEFAULT '[]'"),
        ("sense_glosses_json", "TEXT DEFAULT '{}'"),
    ]
    for col_name, col_def in add_cols:
        if col_name not in existing_cols:
            conn.execute(f"ALTER TABLE word_enrichment ADD COLUMN {col_name} {col_def}")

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


RESPONSE_SCHEMA = {
    "type": "ARRAY",
    "items": {
        "type": "OBJECT",
        "properties": {
            "id": {"type": "INTEGER"},
            "en_meaning": {"type": "STRING"},
            "short_meaning": {"type": "STRING"},
            "en_gloss": {"type": "STRING"},
            "ipa": {"type": "STRING"},
            "usage": {"type": "STRING"},
            "collocations": {"type": "ARRAY", "items": {"type": "STRING"}},
            "comparisons": {"type": "ARRAY", "items": {"type": "STRING"}},
            "wisdom": {"type": "ARRAY", "items": {"type": "STRING"}},
            "facts": {"type": "ARRAY", "items": {"type": "STRING"}},
            "tips": {
                "type": "ARRAY",
                "items": {
                    "type": "OBJECT",
                    "properties": {
                        "sense_index": {"type": "INTEGER"},
                        "title": {"type": "STRING"},
                        "desc": {"type": "STRING"},
                        "example": {"type": "STRING"},
                    },
                    "required": ["sense_index", "title", "desc", "example"],
                },
            },
            "homophones": {"type": "ARRAY", "items": {"type": "STRING"}},
            "compounds": {
                "type": "ARRAY",
                "items": {
                    "type": "OBJECT",
                    "properties": {
                        "do": {"type": "STRING"},
                        "de": {"type": "STRING"},
                        "ex": {"type": "STRING"},
                    },
                    "required": ["do", "de", "ex"],
                },
            },
            "phrases": {
                "type": "ARRAY",
                "items": {
                    "type": "OBJECT",
                    "properties": {
                        "do": {"type": "STRING"},
                        "de": {"type": "STRING"},
                        "ex": {"type": "STRING"},
                    },
                    "required": ["do", "de", "ex"],
                },
            },
            "senses": {
                "type": "ARRAY",
                "items": {
                    "type": "OBJECT",
                    "properties": {
                        "idx": {"type": "INTEGER"},
                        "de": {"type": "STRING"},
                        "ex": {"type": "STRING"},
                        "reg": {"type": "STRING"},
                        "sy": {"type": "ARRAY", "items": {"type": "STRING"}},
                        "op": {"type": "ARRAY", "items": {"type": "STRING"}},
                        "gloss": {"type": "STRING"},
                    },
                    "required": ["idx", "de", "ex", "reg", "sy", "op", "gloss"],
                },
            },
        },
        "required": [
            "id",
            "en_meaning",
            "short_meaning",
            "en_gloss",
            "ipa",
            "usage",
            "collocations",
            "comparisons",
            "wisdom",
            "facts",
            "tips",
            "homophones",
            "compounds",
            "phrases",
            "senses",
        ],
    },
}


def parse_json_array_resilient(raw_text: str) -> tuple[list[dict], bool]:
    cleaned = strip_json_fences(raw_text)
    first_err = None
    try:
        parsed = json.loads(cleaned)
        if isinstance(parsed, list):
            return (parsed, False)
    except json.JSONDecodeError as e:
        first_err = e

    repaired = re.sub(r'\\(?![\"\\/bfnrtu])', "", cleaned)
    try:
        parsed = json.loads(repaired)
        if isinstance(parsed, list):
            return (parsed, False)
    except json.JSONDecodeError as e:
        first_err = first_err or e

    # Attempt 3: salvage complete top-level word objects from a truncated/partially invalid JSON array
    decoder = json.JSONDecoder()
    salvaged = []
    start_arr = repaired.find("[")
    if start_arr != -1:
        idx = start_arr + 1
        n = len(repaired)
        while idx < n:
            while idx < n and repaired[idx] in " \t\r\n,":
                idx += 1
            if idx >= n or repaired[idx] == "]":
                break
            if repaired[idx] != "{":
                next_brace = repaired.find("{", idx)
                if next_brace == -1:
                    break
                idx = next_brace
            try:
                obj, end = decoder.raw_decode(repaired, idx)
                if isinstance(obj, dict) and "id" in obj:
                    salvaged.append(obj)
                idx = end
            except json.JSONDecodeError:
                idx += 1

    if salvaged:
        return (salvaged, True)
    if first_err is not None:
        raise first_err
    raise ValueError("Expected JSON array")


def build_prompt(batch: list[dict]) -> str:
    return (
        "You are an expert French lexicographer building a deep bilingual learner dictionary "
        "(French primary, concise English hint in parentheses where helpful).\n"
        "For EACH item below, return a JSON array of objects with EXACT keys:\n"
        "  - id (int, must match input id)\n"
        "  - en_meaning (string, 1-3 words: accurate English translation of the main sense, e.g. \"to know\", \"house\", \"however\")\n"
        "  - short_meaning (string, <=100 chars: crisp, natural French learner summary — never circular)\n"
        "  - en_gloss (string: 1-2 English words describing a concrete photo scene for the main sense; \"\" for pure grammar)\n"
        "  - ipa (string: French IPA without slashes ONLY if needs_ipa=true, else \"\")\n"
        "  - usage (string, <=220 chars: grammar/preposition/register note in FR + short EN hint)\n"
        "  - collocations (array of 2-4 natural French pairings)\n"
        "  - comparisons (array of 0-2 strings \"other_word|FR distinction (short EN hint)\", empty if no confusable word)\n"
        "  - wisdom (array of 0-2 REAL French proverbs/sayings with short EN gloss; NEVER invent fake proverbs)\n"
        "  - facts (array of 0-2 concise etymology/cultural facts in FR + short EN hint)\n"
        "  - tips (array of 0-2 objects {\"sense_index\":0,\"title\":\"...\",\"desc\":\"...\",\"example\":\"...\"} for gender/conjugation/memory tricks)\n"
        "  - homophones (array of 0-4 real French homophones or common spelling traps distinct from word)\n"
        "  - compounds (array of 0-3 objects {\"do\":\"...\",\"de\":\"FR (EN)\",\"ex\":\"...\"})\n"
        "  - phrases (array of 0-3 idioms/expressions {\"do\":\"...\",\"de\":\"FR (EN)\",\"ex\":\"...\"})\n"
        "  - senses (array polishing each input sense by its exact idx, plus at most 1 new everyday sense with idx=-1 if clearly missing):\n"
        "      {\"idx\":0, \"de\":\"clear FR definition (short EN hint)\", \"ex\":\"natural modern FR sentence\", \"reg\":\"courant|familier|soutenu|littéraire|technique\", \"sy\":[\"...\"], \"op\":[\"...\"], \"gloss\":\"1-2 EN photo words\"}\n\n"
        "Return ONLY valid JSON array. No markdown fences. No commentary. Do NOT use backslash-apostrophe escapes (\\').\n"
        f"INPUT:\n{json.dumps(batch, ensure_ascii=False)}"
    )


def call_gemini(api_key: str, model: str, prompt: str) -> tuple[str, int, str]:
    url = f"{GEMINI_BASE}/models/{model}:generateContent"
    use_thinking = "2.5" not in model.lower()
    use_schema = True
    transient_codes = (500, 502, 503, 504)
    backoffs = (30.0, 60.0)
    transient_attempt = 0

    while True:
        gen_cfg = {
            "temperature": 0.25,
            "responseMimeType": "application/json",
            "maxOutputTokens": 65536,
        }
        if use_schema:
            gen_cfg["responseSchema"] = RESPONSE_SCHEMA
        if use_thinking:
            gen_cfg["thinkingConfig"] = {"thinkingLevel": "HIGH"}

        payload = {
            "contents": [{"parts": [{"text": prompt}]}],
            "generationConfig": gen_cfg,
        }
        try:
            r = requests.post(
                url,
                headers={"Content-Type": "application/json", "x-goog-api-key": api_key},
                params={"key": api_key},
                json=payload,
                timeout=240,
            )
        except requests.Timeout as exc:
            print(f"  Gemini timeout ({exc.__class__.__name__}); skipping retry to avoid double-spending RPD.")
            return ("", 504, "READ_TIMEOUT")
        except requests.RequestException as exc:
            if transient_attempt < len(backoffs):
                wait = backoffs[transient_attempt]
                transient_attempt += 1
                print(f"  Gemini request error ({exc.__class__.__name__}); retrying in {int(wait)}s...")
                time.sleep(wait)
                continue
            return ("", 503, "REQUEST_ERROR")

        if r.status_code == 400 and (use_thinking or use_schema):
            if use_thinking:
                use_thinking = False
                print("  Gemini HTTP 400 with thinkingConfig; retrying without thinkingConfig.")
                continue
            if use_schema:
                use_schema = False
                print("  Gemini HTTP 400 with responseSchema; retrying without responseSchema.")
                continue

        if r.status_code in transient_codes and transient_attempt < len(backoffs):
            wait = backoffs[transient_attempt]
            transient_attempt += 1
            print(f"  Gemini transient HTTP {r.status_code}; retrying in {int(wait)}s...")
            time.sleep(wait)
            continue

        if r.status_code != 200:
            return ("", r.status_code, "")

        data = r.json()
        cands = data.get("candidates") or []
        if not cands:
            return ("", 200, "")
        cand = cands[0]
        finish_reason = str(cand.get("finishReason") or "")
        parts = (cand.get("content") or {}).get("parts") or []
        text = "".join(p.get("text", "") for p in parts if isinstance(p, dict) and not p.get("thought"))
        return (text, 200, finish_reason)


def sanitize_str(val, max_len: int = 260) -> str:
    if not isinstance(val, str):
        return ""
    return re.sub(r"\s+", " ", val).strip()[:max_len]


def sanitize_str_list(val, limit: int = 4, max_len: int = 220, exclude_low: str = "") -> list[str]:
    if not isinstance(val, list):
        return []
    out = []
    seen = {exclude_low} if exclude_low else set()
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
        try:
            idx = max(0, int(item.get("sense_index", 0)))
        except Exception:
            idx = 0
        out.append({"sense_index": idx, "title": title, "desc": desc, "example": ex})
        if len(out) >= 2:
            break
    return out


def sanitize_phrases(val, ty: str, limit: int = 3) -> list[dict]:
    if not isinstance(val, list):
        return []
    out = []
    seen = set()
    for item in val:
        if not isinstance(item, dict):
            continue
        do_txt = sanitize_str(item.get("do", ""), 80)
        de_txt = sanitize_str(item.get("de", ""), 180)
        ex_txt = sanitize_str(item.get("ex", ""), 200)
        if not do_txt or do_txt.lower() in seen:
            continue
        seen.add(do_txt.lower())
        out.append({"do": do_txt, "de": de_txt, "ex": ex_txt, "ty": ty})
        if len(out) >= limit:
            break
    return out


def merge_json_str_list(old_raw: str, additions: list[str], cap: int = 12) -> str:
    try:
        old_list = json.loads(old_raw) if old_raw else []
        if not isinstance(old_list, list):
            old_list = []
    except Exception:
        old_list = []
    seen = {str(x).strip().lower() for x in old_list if str(x).strip()}
    for x in additions:
        c = x.strip()
        if c and c.lower() not in seen:
            old_list.append(c)
            seen.add(c.lower())
        if len(old_list) >= cap:
            break
    return json.dumps(old_list, ensure_ascii=False)


def main():
    parser = argparse.ArgumentParser(description="Deep multi-sense Gemini Helium enrichment across all 21k words.")
    parser.add_argument("--db", default=DB_PATH)
    parser.add_argument("--max-rank", type=int, default=0, help="0 = all words ordered by rank ASC")
    parser.add_argument("--batch-size", type=int, default=8)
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

    # Preserve words already enriched at default HIGH (before commit eb144123 switched to LOW),
    # while forcing re-enrichment of words modified under LOW (tried_at >= HELIUM_LOW_START_TS).
    cur.execute(
        """
        INSERT OR IGNORE INTO word_enrichment_attempts (word_id, source, status, tried_at)
        SELECT word_id, 'gemini_helium_high', status, tried_at
        FROM word_enrichment_attempts
        WHERE source = 'gemini_helium' AND status = 'ok' AND tried_at < ?
        """,
        (HELIUM_LOW_START_TS,),
    )
    conn.commit()

    source_tag = "gemini_helium_high"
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
            SELECT id, lemma, badge, primary_pos_fr, ipa, short_meaning
            FROM words
            WHERE rank <= ?
            ORDER BY rank ASC
            """,
            (args.max_rank,),
        ).fetchall()
    else:
        rows = cur.execute(
            """
            SELECT id, lemma, badge, primary_pos_fr, ipa, short_meaning
            FROM words
            ORDER BY rank ASC
            """
        ).fetchall()

    pending = [r for r in rows if r[0] not in done_ids]
    if not pending:
        label = f"Top {args.max_rank}" if args.max_rank and args.max_rank > 0 else "all"
        print(f"All {label} words already enriched by Gemini Helium!")
        conn.close()
        return

    model = resolve_gemini_model(api_key, args.model)
    print(
        f"Gemini Helium deep multi-sense active (model={model}, thinking=HIGH, pending={len(pending)}, "
        f"batch={args.batch_size}, budget={args.max_requests} reqs, delay={args.delay}s)..."
    )

    now_ts = int(time.time())
    requests_made = 0
    enriched = 0
    senses_updated = 0
    ipa_filled = 0

    for i in range(0, len(pending), args.batch_size):
        if requests_made >= args.max_requests:
            break
        batch_rows = pending[i : i + args.batch_size]
        prompt_items = []
        meta_by_id = {}
        for wid, lemma, badge, pos_fr, ipa, short_m in batch_rows:
            s_rows = cur.execute(
                "SELECT sense_index, definition FROM word_senses WHERE word_id = ? ORDER BY sense_index ASC LIMIT 4",
                (wid,),
            ).fetchall()
            needs_ipa = not bool((ipa or "").strip())
            prompt_items.append(
                {
                    "id": wid,
                    "word": lemma,
                    "pos": badge,
                    "meaning": (short_m or "")[:95],
                    "needs_ipa": needs_ipa,
                    "senses": [{"idx": int(idx), "de": (d or "")[:90]} for idx, d in s_rows],
                }
            )
            meta_by_id[wid] = {
                "lemma": lemma,
                "pos_fr": pos_fr or "",
                "needs_ipa": needs_ipa,
                "max_idx": max((int(idx) for idx, _ in s_rows), default=-1),
            }

        prompt = build_prompt(prompt_items)
        raw_text, status, finish_reason = call_gemini(api_key, model, prompt)
        requests_made += 1

        if status == 429:
            print(f"  Gemini HTTP 429 hit after {requests_made} req(s) — stopping gracefully until next daily reset.")
            break
        if status != 200 or not raw_text:
            print(f"  Gemini batch failed (HTTP {status}); skipping this batch cleanly.")
            if status in (401, 403, 404):
                break
            time.sleep(args.delay)
            continue

        try:
            parsed, was_salvaged = parse_json_array_resilient(raw_text)
            if was_salvaged:
                print(
                    f"  Salvaged {len(parsed)}/{len(batch_rows)} complete word(s) "
                    f"from partial JSON (finishReason={finish_reason})"
                )
        except Exception as e:
            print(f"  JSON parse error on batch {requests_made} (finishReason={finish_reason}): {e}")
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
            meta = meta_by_id.get(wid)
            if not meta:
                continue

            lemma = meta["lemma"]
            low_lem = lemma.strip().lower()
            en_meaning = sanitize_str(obj.get("en_meaning", ""), 60)
            short_meaning = sanitize_str(obj.get("short_meaning", ""), 120)
            en_gloss = sanitize_str(obj.get("en_gloss", ""), 60)
            ipa_cand = sanitize_str(obj.get("ipa", ""), 60).strip("/")
            usage = sanitize_str(obj.get("usage", ""), 260)
            collocs = sanitize_str_list(obj.get("collocations"), limit=4, max_len=120)
            comps = sanitize_comparisons(obj.get("comparisons"), lemma)
            wisdom = sanitize_str_list(obj.get("wisdom"), limit=2, max_len=200)
            facts = sanitize_str_list(obj.get("facts"), limit=2, max_len=240)
            tips = sanitize_tips(obj.get("tips"))
            homophones = sanitize_str_list(obj.get("homophones"), limit=5, max_len=60, exclude_low=low_lem)
            compounds = sanitize_phrases(obj.get("compounds"), "composé", limit=3)
            phrases = sanitize_phrases(obj.get("phrases"), "expression", limit=3)

            # 1. Update core short_meaning (if crisp non-empty) and missing IPA ONLY
            if short_meaning:
                cur.execute("UPDATE words SET short_meaning = ? WHERE id = ?", (short_meaning, wid))
            if meta["needs_ipa"] and ipa_cand:
                cur.execute(
                    "UPDATE words SET ipa = ? WHERE id = ? AND length(trim(coalesce(ipa, ''))) = 0",
                    (ipa_cand, wid),
                )
                ipa_filled += 1

            # 2. Polish multi-sense definitions, modern examples, register, synonyms/antonyms & sense glosses
            sense_glosses = {}
            all_new_syns = []
            all_new_ants = []
            fallback_ex = ""
            raw_senses = obj.get("senses")
            appended_new_sense = False
            next_idx = meta["max_idx"] + 1
            if isinstance(raw_senses, list):
                for s_obj in raw_senses:
                    if not isinstance(s_obj, dict):
                        continue
                    try:
                        s_idx = int(s_obj.get("idx", -99))
                    except Exception:
                        continue
                    s_de = sanitize_str(s_obj.get("de", ""), 240)
                    s_ex = sanitize_str(s_obj.get("ex", ""), 220)
                    s_reg = sanitize_str(s_obj.get("reg", ""), 40)
                    s_sy = sanitize_str_list(s_obj.get("sy"), limit=6, max_len=50, exclude_low=low_lem)
                    s_op = sanitize_str_list(s_obj.get("op"), limit=6, max_len=50, exclude_low=low_lem)
                    s_gloss = sanitize_str(s_obj.get("gloss", ""), 40)
                    if s_ex and not fallback_ex:
                        fallback_ex = s_ex
                    all_new_syns.extend(s_sy)
                    all_new_ants.extend(s_op)

                    if s_idx >= 0:
                        existing_s = cur.execute(
                            "SELECT id, definition, best_example, register, synonyms_json, antonyms_json FROM word_senses WHERE word_id = ? AND sense_index = ?",
                            (wid, s_idx),
                        ).fetchone()
                        if existing_s:
                            cur.execute(
                                """
                                UPDATE word_senses
                                SET definition = ?,
                                    best_example = ?,
                                    register = ?,
                                    synonyms_json = ?,
                                    antonyms_json = ?
                                WHERE id = ?
                                """,
                                (
                                    s_de or existing_s[1],
                                    s_ex or existing_s[2],
                                    s_reg or existing_s[3],
                                    merge_json_str_list(existing_s[4], s_sy, cap=10),
                                    merge_json_str_list(existing_s[5], s_op, cap=10),
                                    existing_s[0],
                                ),
                            )
                            senses_updated += 1
                            if s_gloss:
                                sense_glosses[str(s_idx)] = s_gloss
                    elif s_idx == -1 and not appended_new_sense and s_de:
                        appended_new_sense = True
                        cur.execute(
                            """
                            INSERT INTO word_senses (
                                word_id, sense_index, pos_fr, definition, examples_json,
                                best_example, register, synonyms_json, antonyms_json
                            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                            """,
                            (
                                wid,
                                next_idx,
                                meta["pos_fr"],
                                s_de,
                                json.dumps([s_ex], ensure_ascii=False) if s_ex else "[]",
                                s_ex,
                                s_reg,
                                json.dumps(s_sy, ensure_ascii=False),
                                json.dumps(s_op, ensure_ascii=False),
                            ),
                        )
                        if s_gloss:
                            sense_glosses[str(next_idx)] = s_gloss
                        senses_updated += 1

            # 3. Merge relations (synonyms, antonyms, homophones) non-destructively
            if all_new_syns or all_new_ants or homophones:
                rel = cur.execute(
                    "SELECT synonyms_json, antonyms_json, homophones_json FROM word_relations WHERE word_id = ?",
                    (wid,),
                ).fetchone()
                if rel:
                    cur.execute(
                        "UPDATE word_relations SET synonyms_json=?, antonyms_json=?, homophones_json=? WHERE word_id=?",
                        (
                            merge_json_str_list(rel[0], all_new_syns, cap=12),
                            merge_json_str_list(rel[1], all_new_ants, cap=12),
                            merge_json_str_list(rel[2], homophones, cap=10),
                            wid,
                        ),
                    )
                else:
                    cur.execute(
                        "INSERT INTO word_relations (word_id, synonyms_json, antonyms_json, homophones_json) VALUES (?, ?, ?, ?)",
                        (
                            wid,
                            json.dumps(all_new_syns[:12], ensure_ascii=False),
                            json.dumps(all_new_ants[:12], ensure_ascii=False),
                            json.dumps(homophones[:10], ensure_ascii=False),
                        ),
                    )

            # 4. Save word_enrichment row (overwriting earlier Flash-Lite outputs when Helium returns non-empty)
            existing_enr = cur.execute(
                """
                SELECT usage, collocations_json, comparisons_json, wisdom_json, facts_json,
                       tips_json, en_gloss, missing_example, en_meaning, compounds_json,
                       phrases_json, sense_glosses_json
                FROM word_enrichment WHERE word_id = ?
                """,
                (wid,),
            ).fetchone()

            if existing_enr:
                cur.execute(
                    """
                    UPDATE word_enrichment
                    SET usage=?, collocations_json=?, comparisons_json=?, wisdom_json=?, facts_json=?,
                        tips_json=?, en_gloss=?, missing_example=?, en_meaning=?, compounds_json=?,
                        phrases_json=?, sense_glosses_json=?, updated_at=?
                    WHERE word_id=?
                    """,
                    (
                        usage or existing_enr[0],
                        json.dumps(collocs, ensure_ascii=False) if collocs else existing_enr[1],
                        json.dumps(comps, ensure_ascii=False) if comps else existing_enr[2],
                        json.dumps(wisdom, ensure_ascii=False) if wisdom else existing_enr[3],
                        json.dumps(facts, ensure_ascii=False) if facts else existing_enr[4],
                        json.dumps(tips, ensure_ascii=False) if tips else existing_enr[5],
                        en_gloss or existing_enr[6],
                        fallback_ex or existing_enr[7],
                        en_meaning or existing_enr[8],
                        json.dumps(compounds, ensure_ascii=False) if compounds else existing_enr[9],
                        json.dumps(phrases, ensure_ascii=False) if phrases else existing_enr[10],
                        json.dumps(sense_glosses, ensure_ascii=False) if sense_glosses else existing_enr[11],
                        now_ts,
                        wid,
                    ),
                )
            else:
                cur.execute(
                    """
                    INSERT INTO word_enrichment (
                        word_id, usage, collocations_json, comparisons_json, wisdom_json, facts_json,
                        tips_json, en_gloss, missing_example, en_meaning, compounds_json,
                        phrases_json, sense_glosses_json, updated_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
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
                        fallback_ex,
                        en_meaning,
                        json.dumps(compounds, ensure_ascii=False),
                        json.dumps(phrases, ensure_ascii=False),
                        json.dumps(sense_glosses, ensure_ascii=False),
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
        print(
            f"  Batch {requests_made}/{args.max_requests}: enriched {batch_ok}/{len(batch_rows)} words "
            f"(total={enriched}, senses={senses_updated}, ipa={ipa_filled})"
        )
        if requests_made < args.max_requests:
            time.sleep(args.delay)

    conn.close()
    print(f"=== Gemini Helium Enrichment Done: {enriched} words, {senses_updated} senses, {ipa_filled} IPAs in {requests_made} request(s) ===")


if __name__ == "__main__":
    main()
