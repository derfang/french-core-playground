#!/usr/bin/env python3
"""
enrich_wiktionary.py — Phase 1 Step 2: Wiktionary Batch Enrichment

Fetches French Wiktionary wikitext in 50-title batches (20 requests for 1,000 words),
caches raw responses to `data_cache/wiktionary_1000.json`, and enriches `master_fr.db`:
  1. Fixes the ~19 closed-class function words (je, ne, la, au, notre, leur, etc.)
     where Verbarium dropped the pronoun/article/adverb POS.
  2. Fills missing IPA (and fixes homograph IPA like 'ne').
  3. Extracts synonyms, antonyms, homophones (useful for Misspellings/traps),
     and derived/expressions per word.
"""

import json
import os
import re
import sqlite3
import time
import requests

DB_PATH = "data_cache/master_fr.db"
CACHE_PATH = "data_cache/wiktionary_1000.json"
HEADERS = {"User-Agent": "FrenchCorePlayground/1.0 (educational vocabulary builder)"}

# Words where Lexique dominant POS is closed-class (pronoun, article, adv, prep, poss)
# while Verbarium only kept an obscure homonym noun.
FUNCTION_WORD_REPAIR = {
    "je": ("pronom personnel", "pron."),
    "ne": ("particule", "adv."),
    "la": ("article défini", "art."),
    "une": ("article indéfini", "art."),
    "au": ("article défini", "art."),
    "moi": ("pronom personnel", "pron."),
    "son": ("adjectif possessif", "dét."),
    "toi": ("pronom personnel", "pron."),
    "sa": ("adjectif possessif", "dét."),
    "pourquoi": ("adverbe", "adv."),
    "ton": ("adjectif possessif", "dét."),
    "ses": ("adjectif possessif", "dét."),
    "ces": ("adjectif démonstratif", "dét."),
    "mes": ("adjectif possessif", "dét."),
    "ta": ("adjectif possessif", "dét."),
    "notre": ("adjectif possessif", "dét."),
    "leur": ("pronom personnel", "pron."),
    "cet": ("adjectif démonstratif", "dét."),
    "grâce": ("nom", "n.f."),
}


def ensure_tables(conn: sqlite3.Connection):
    conn.executescript(
        """
        CREATE TABLE IF NOT EXISTS word_relations (
            word_id         INTEGER PRIMARY KEY,
            synonyms_json   TEXT DEFAULT '[]',
            antonyms_json   TEXT DEFAULT '[]',
            homophones_json TEXT DEFAULT '[]',
            expressions_json TEXT DEFAULT '[]',
            derived_json    TEXT DEFAULT '[]',
            FOREIGN KEY(word_id) REFERENCES words(id)
        );
        """
    )
    conn.commit()


def fetch_wiktionary_batches(words: list[str]) -> dict[str, str]:
    if os.path.exists(CACHE_PATH):
        with open(CACHE_PATH, "r", encoding="utf-8") as f:
            cache = json.load(f)
    else:
        cache = {}

    missing = [w for w in words if w not in cache]
    if missing:
        print(f"Fetching {len(missing)} pages from fr.wiktionary.org in batches of 50...")
        total_batches = (len(missing) + 49) // 50
        for i in range(0, len(missing), 50):
            batch = missing[i : i + 50]
            batch_num = i // 50 + 1
            for attempt in range(4):
                try:
                    r = requests.get(
                        "https://fr.wiktionary.org/w/api.php",
                        params={
                            "action": "query",
                            "prop": "revisions",
                            "rvprop": "content",
                            "rvslots": "main",
                            "titles": "|".join(batch),
                            "format": "json",
                            "formatversion": 2,
                        },
                        headers=HEADERS,
                        timeout=25,
                    )
                    if r.status_code == 429:
                        wait = int(r.headers.get("Retry-After", 5 * (attempt + 1)))
                        print(f"  Batch {batch_num} 429, sleeping {wait}s...")
                        time.sleep(wait)
                        continue
                    r.raise_for_status()
                    pages = r.json().get("query", {}).get("pages", [])
                    for p in pages:
                        title = p.get("title", "")
                        revs = p.get("revisions") or []
                        wt = ""
                        if revs:
                            wt = revs[0].get("slots", {}).get("main", {}).get("content", "")
                        cache[title] = wt
                    for orig in batch:
                        cache.setdefault(orig, "")
                    if batch_num == 1 or batch_num % 25 == 0 or batch_num == total_batches:
                        print(f"  Batch {batch_num}/{total_batches} fetched ({len(pages)} pages)")
                    break
                except Exception as e:
                    wait = 3 * (attempt + 1)
                    print(f"  Batch {batch_num} retry {attempt+1} error: {e} (sleeping {wait}s)")
                    time.sleep(wait)
            for orig in batch:
                cache.setdefault(orig, "")
            if batch_num % 25 == 0:
                with open(CACHE_PATH, "w", encoding="utf-8") as f:
                    json.dump(cache, f, ensure_ascii=False)
            time.sleep(1.5)

        with open(CACHE_PATH, "w", encoding="utf-8") as f:
            json.dump(cache, f, ensure_ascii=False)
    else:
        print(f"Loaded all {len(words)} pages from {CACHE_PATH}.")
    return cache


def extract_fr_section(wt: str) -> str:
    if not wt:
        return ""
    m = re.search(r"==\s*\{\{langue\|fr\}\}\s*==([\s\S]*?)(?:\n==\s*\{\{langue\|(?!fr)|\Z)", wt)
    return m.group(1) if m else ""


def clean_wikitext(txt: str) -> str:
    # Remove HTML comments and refs
    txt = re.sub(r"<!--[\s\S]*?-->", "", txt)
    txt = re.sub(r"<ref[^>]*>[\s\S]*?</ref>", "", txt)
    txt = re.sub(r"<ref[^/>]*/>", "", txt)
    # Replace wiki links [[target|display]] -> display, [[target]] -> target
    txt = re.sub(r"\[\[([^|\]]+)\|([^\]]+)\]\]", r"\2", txt)
    txt = re.sub(r"\[\[([^\]]+)\]\]", r"\1", txt)
    # Remove {{lexique|...|fr}}, {{term|...}} etc. nicely or replace simple templates
    txt = re.sub(r"\{\{(?:lexique|term|emploi|région|figuré|familier|soutenu|littéraire|populaire|argot|vieilli|vx|p-ê|càd|etc\.)[^}]*\}\}", "", txt)
    # Replace {{lien|mot|fr}} or {{w|mot}}
    txt = re.sub(r"\{\{(?:lien|m|l)\|([^|}]+)[^}]*\}\}", r"\1", txt)
    txt = re.sub(r"\{\{[^}]+\}\}", "", txt)
    # Strip bold/italic quotes
    txt = txt.replace("'''", "").replace("''", "")
    txt = re.sub(r"\s+", " ", txt).strip()
    return txt


def parse_links_from_section(fr_sec: str, section_names: list[str], limit: int = 12) -> list[str]:
    results = []
    seen = set()
    pattern_names = "|".join(re.escape(s) for s in section_names)
    for m in re.finditer(rf"\{{\{{S\|(?:{pattern_names})\}}\}}[^\n]*\n([\s\S]*?)(?=\n===|\n====|\n\{{\{{S\||\Z)", fr_sec):
        block = m.group(1)
        for line in block.splitlines():
            if not line.strip().startswith("*"):
                continue
            for link in re.findall(r"\[\[([^\]|#]+)", line):
                w = link.strip()
                if not w or ":" in w or len(w) > 45:
                    continue
                low = w.lower()
                if low not in seen:
                    seen.add(low)
                    results.append(w)
                    if len(results) >= limit:
                        return results
    return results


def parse_pos_senses(fr_sec: str, target_pos_keywords: list[str]) -> list[tuple[str, list[str]]]:
    """Parses # definitions and #* examples from the matching === {{S|<pos>|fr}} === block."""
    senses = []
    # Split on level-3 === headings
    parts = re.split(r"\n===\s*\{\{S\|([^}]+)\}\}\s*===", "\n" + fr_sec)
    for idx in range(1, len(parts), 2):
        header = parts[idx].lower()
        body = parts[idx + 1] if idx + 1 < len(parts) else ""
        if "|fr" not in header and "fr|" not in header:
            # Skip non-French sections like {{S|nom|fro}}
            if re.search(r"\|[a-z]{2,3}\b", header):
                continue
        if not any(kw in header for kw in target_pos_keywords):
            continue

        # Stop before ==== subheadings
        def_block = re.split(r"\n====", body, maxsplit=1)[0]
        # Collapse multiline {{exemple ...}} blocks onto single lines
        def_block = re.sub(r"\n(?=[|}])", " ", def_block)
        cur_def = None
        cur_exs = []
        for line in def_block.splitlines():
            s = line.strip()
            if s.startswith("# ") or (s.startswith("#") and len(s) > 1 and s[1] not in "*:#"):
                if cur_def:
                    senses.append((cur_def, cur_exs))
                raw_def = s.lstrip("#").strip()
                cur_def = clean_wikitext(raw_def)
                cur_exs = []
            elif s.startswith("#*") and cur_def:
                # Extract {{exemple|lang=fr|TEXT}} or plain italic quote
                m_ex = re.search(r"\{\{exemple\s*\|([^}]+)\}\}", s)
                if m_ex:
                    parts_ex = [p.strip() for p in m_ex.group(1).split("|") if p.strip()]
                    cand = [p for p in parts_ex if not re.match(r"^(lang|sens|pas|trier|nocat|source|tr|lien)=", p)]
                    ex_txt = clean_wikitext(cand[0]) if cand else ""
                else:
                    ex_txt = clean_wikitext(s[2:].strip())
                if ex_txt and len(ex_txt) >= 8 and "{{" not in ex_txt:
                    cur_exs.append(ex_txt)
        if cur_def:
            senses.append((cur_def, cur_exs))
        if senses:
            break
    return senses


def main():
    conn = sqlite3.connect(DB_PATH)
    ensure_tables(conn)
    cur = conn.cursor()

    rows = cur.execute("SELECT id, lemma, ipa, short_meaning FROM words ORDER BY rank").fetchall()
    lemmas = [r[1] for r in rows]
    cache = fetch_wiktionary_batches(lemmas)

    ipa_filled = 0
    func_fixed = 0
    with_syns = 0
    with_ants = 0
    with_homophones = 0
    with_expr = 0

    for wid, lemma, cur_ipa, cur_meaning in rows:
        wt = cache.get(lemma, "")
        fr_sec = extract_fr_section(wt)
        if not fr_sec:
            continue

        # 1. IPA extraction (prefer {{pron|...|fr}})
        ipas = [i.strip() for i in re.findall(r"\{\{pron\|([^|}]+)\|fr\}\}", fr_sec) if i.strip() and i.strip() != "?"]
        if (not cur_ipa or lemma in FUNCTION_WORD_REPAIR) and ipas:
            # For 'ne', avoid 'nɔ.ʁ‿ɛst' (nord-est); pick 'nə'
            best_ipa = ipas[0]
            if lemma == "ne":
                best_ipa = next((x for x in ipas if "nə" in x), ipas[0])
            cur.execute("UPDATE words SET ipa = ? WHERE id = ?", (best_ipa, wid))
            if not cur_ipa:
                ipa_filled += 1

        # 2. Relations
        syns = parse_links_from_section(fr_sec, ["synonymes", "quasi-synonymes"], limit=10)
        ants = parse_links_from_section(fr_sec, ["antonymes"], limit=10)
        homophones = parse_links_from_section(fr_sec, ["homophones|fr", "homophones"], limit=8)
        exprs = parse_links_from_section(fr_sec, ["phrases", "expressions"], limit=8)
        derived = parse_links_from_section(fr_sec, ["dérivés"], limit=10)

        # Exclude self-word from synonyms/homophones
        syns = [s for s in syns if s.lower() != lemma]
        ants = [a for a in ants if a.lower() != lemma]
        homophones = [h for h in homophones if h.lower() != lemma]

        if syns:
            with_syns += 1
        if ants:
            with_ants += 1
        if homophones:
            with_homophones += 1
        if exprs or derived:
            with_expr += 1

        cur.execute(
            """
            INSERT OR REPLACE INTO word_relations
            (word_id, synonyms_json, antonyms_json, homophones_json, expressions_json, derived_json)
            VALUES (?, ?, ?, ?, ?, ?)
            """,
            (
                wid,
                json.dumps(syns, ensure_ascii=False),
                json.dumps(ants, ensure_ascii=False),
                json.dumps(homophones, ensure_ascii=False),
                json.dumps(exprs, ensure_ascii=False),
                json.dumps(derived, ensure_ascii=False),
            ),
        )

        # Propagate synonyms & antonyms onto the first sense too for WordSense parity
        if syns or ants:
            first_sense = cur.execute(
                "SELECT id FROM word_senses WHERE word_id = ? ORDER BY sense_index LIMIT 1", (wid,)
            ).fetchone()
            if first_sense:
                cur.execute(
                    "UPDATE word_senses SET synonyms_json = ?, antonyms_json = ? WHERE id = ?",
                    (json.dumps(syns, ensure_ascii=False), json.dumps(ants, ensure_ascii=False), first_sense[0]),
                )

        # 3. Repair the 19 closed-class function words
        if lemma in FUNCTION_WORD_REPAIR:
            pos_label, badge = FUNCTION_WORD_REPAIR[lemma]
            kw_map = {
                "pronom personnel": ["pronom personnel"],
                "particule": ["particule", "adverbe"],
                "article défini": ["article défini"],
                "article indéfini": ["article indéfini"],
                "adjectif possessif": ["déterminant possessif", "adjectif possessif"],
                "adjectif démonstratif": ["déterminant démonstratif", "adjectif démonstratif"],
                "adverbe": ["adverbe"],
                "nom": ["nom"],
            }
            parsed = parse_pos_senses(fr_sec, kw_map.get(pos_label, [pos_label]))
            if parsed:
                # For 'grâce', drop the interjection if needed or keep noun; for others replace primary
                if lemma != "grâce":
                    cur.execute("DELETE FROM word_senses WHERE word_id = ?", (wid,))
                for idx_s, (d_txt, ex_list) in enumerate(parsed[:4]):
                    if not d_txt:
                        continue
                    best_ex = min(ex_list, key=len) if ex_list else ""
                    cur.execute(
                        """
                        INSERT INTO word_senses
                        (word_id, sense_index, pos, pos_fr, gender, definition, examples_json,
                         best_example, synonyms_json, antonyms_json, source)
                        VALUES (?, ?, ?, ?, '', ?, ?, ?, ?, ?, 'wiktionary')
                        """,
                        (
                            wid,
                            idx_s if lemma != "grâce" else -10 + idx_s,
                            pos_label,
                            pos_label,
                            d_txt,
                            json.dumps(ex_list[:3], ensure_ascii=False),
                            best_ex,
                            json.dumps(syns, ensure_ascii=False),
                            json.dumps(ants, ensure_ascii=False),
                        ),
                    )
                first_def = parsed[0][0]
                short_m = first_def if len(first_def) <= 110 else first_def[:110].rsplit(" ", 1)[0] + "…"
                cur.execute(
                    "UPDATE words SET primary_pos = ?, primary_pos_fr = ?, badge = ?, short_meaning = ? WHERE id = ?",
                    (pos_label, pos_label, badge, short_m, wid),
                )
                func_fixed += 1

    conn.commit()
    print("\n=== Wiktionary Enrichment Summary ===")
    print(f"Function words repaired : {func_fixed}/{len(FUNCTION_WORD_REPAIR)}")
    print(f"Missing IPAs filled     : {ipa_filled}")
    print(f"Words with synonyms     : {with_syns}/{len(rows)}")
    print(f"Words with antonyms     : {with_ants}/{len(rows)}")
    print(f"Words with homophones   : {with_homophones}/{len(rows)}")
    print(f"Words with expr/derived : {with_expr}/{len(rows)}")

    print("\n=== Sample Repaired Function Words ===")
    for lem in ["je", "ne", "la", "au", "notre", "leur", "histoire", "hasard"]:
        r = cur.execute("SELECT id, lemma, badge, ipa, short_meaning FROM words WHERE lemma = ?", (lem,)).fetchone()
        if not r:
            continue
        ex = cur.execute("SELECT best_example FROM word_senses WHERE word_id = ? ORDER BY sense_index LIMIT 1", (r[0],)).fetchone()
        print(r, "| ex:", ex[0] if ex else "")

    conn.close()


if __name__ == "__main__":
    main()
