#!/usr/bin/env python3
"""
verify_dataset.py — Strict Dataset Verification & Media Audit Report

Enforces zero null/empty core lexical fields in `data_cache/master_fr.db` and
exported bundle/API payloads, while flagging missing optional media/examples into
`data_cache/audit_report.json`, `data_cache/audit_report.md`, and `$GITHUB_STEP_SUMMARY`.
"""

import argparse
import base64
import gzip
import json
import os
import sqlite3
import struct
import sys


def load_json_asset(base_no_ext: str):
    gz_path = f"{base_no_ext}.json.gz"
    plain_path = f"{base_no_ext}.json"
    if os.path.exists(gz_path):
        with gzip.open(gz_path, "rt", encoding="utf-8") as f:
            return json.load(f), gz_path
    if os.path.exists(plain_path):
        with open(plain_path, "r", encoding="utf-8") as f:
            return json.load(f), plain_path
    return None, None

DB_PATH = "data_cache/master_fr.db"
ASSETS_DIR = "assets"


def decrypt_aes_cbc(data: bytes, key_b64: str, iv_b64: str) -> bytes:
    from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
    from cryptography.hazmat.primitives import padding

    key = base64.b64decode(key_b64.strip().lstrip("\ufeff"))
    iv = base64.b64decode(iv_b64.strip().lstrip("\ufeff"))
    decryptor = Cipher(algorithms.AES(key), modes.CBC(iv)).decryptor()
    padded = decryptor.update(data) + decryptor.finalize()
    unpadder = padding.PKCS7(128).unpadder()
    return unpadder.update(padded) + unpadder.finalize()


def is_blank(val) -> bool:
    return val is None or (isinstance(val, str) and not val.strip())


def main():
    parser = argparse.ArgumentParser(description="Verify master_fr.db & exported assets.")
    parser.add_argument("--db", default=DB_PATH)
    parser.add_argument("--assets-dir", default=ASSETS_DIR)
    parser.add_argument("--api-dir", default=None, help="Directory with encrypted words/{id}.enc")
    parser.add_argument("--decrypt-key", default=os.environ.get("API_ENC_KEY"))
    parser.add_argument("--decrypt-iv", default=os.environ.get("API_ENC_IV"))
    parser.add_argument("--report-json", default="data_cache/audit_report.json")
    parser.add_argument("--report-md", default="data_cache/audit_report.md")
    args = parser.parse_args()

    if not os.path.exists(args.db):
        print(f"ERROR: Database not found: {args.db}", file=sys.stderr)
        sys.exit(1)

    conn = sqlite3.connect(args.db)
    cur = conn.cursor()

    critical_errors = []
    flagged = {
        "missing_example": [],
        "missing_ipa": [],
        "missing_image": [],
        "missing_tatoeba_audio": [],
        "missing_quote": [],
    }

    words = cur.execute(
        """
        SELECT id, lemma, folded, rank, badge, ipa, short_meaning
        FROM words
        ORDER BY id ASC
        """
    ).fetchall()

    if not words:
        critical_errors.append("words table is empty")

    seen_ids = set()
    seen_lemmas = set()

    # Preload aggregates to avoid O(N^2) queries on 21k rows
    senses_by_word = {}
    for wid, defn, best_ex in cur.execute(
        "SELECT word_id, definition, best_example FROM word_senses ORDER BY word_id, sense_index"
    ):
        senses_by_word.setdefault(wid, []).append((defn, best_ex))

    audio_wids = {r[0] for r in cur.execute("SELECT DISTINCT word_id FROM word_audio_sentences")}
    image_counts = {}
    for wid_img, cnt_img in cur.execute(
        "SELECT word_id, COUNT(DISTINCT original_url) FROM word_images WHERE length(trim(coalesce(original_url, ''))) > 0 GROUP BY word_id"
    ):
        image_counts[wid_img] = int(cnt_img)
    image_wids = set(image_counts.keys())
    multi_image_wids = {wid_img for wid_img, cnt_img in image_counts.items() if cnt_img >= 2}
    quote_wids = {r[0] for r in cur.execute("SELECT DISTINCT word_id FROM word_quotes")}
    video_wids = {r[0] for r in cur.execute("SELECT DISTINCT word_id FROM word_videos")}
    concept_only_wids = set()
    stock_wids = {
        r[0]
        for r in cur.execute(
            "SELECT DISTINCT word_id FROM word_images WHERE length(trim(coalesce(original_url, ''))) > 0 AND coalesce(source, '') != 'concept_card'"
        )
    }
    concept_all_wids = {
        r[0]
        for r in cur.execute(
            "SELECT DISTINCT word_id FROM word_images WHERE source = 'concept_card'"
        )
    }
    concept_only_wids = concept_all_wids - stock_wids

    cols_img = {r[1] for r in cur.execute("PRAGMA table_info(word_images)").fetchall()}
    multi_sense_image_words = 0
    gloss_matched_sense_images = 0
    if "sense_index" in cols_img and "source" in cols_img:
        multi_sense_image_words = int(
            cur.execute(
                """
                SELECT COUNT(*) FROM (
                    SELECT word_id
                    FROM word_images
                    WHERE length(trim(coalesce(original_url, ''))) > 0
                      AND coalesce(source, '') != 'concept_card'
                      AND coalesce(sense_index, 0) >= 0
                    GROUP BY word_id
                    HAVING COUNT(DISTINCT coalesce(sense_index, 0)) >= 2
                )
                """
            ).fetchone()[0]
        )
        gloss_matched_sense_images = int(
            cur.execute(
                """
                SELECT COUNT(*) FROM word_images
                WHERE length(trim(coalesce(original_url, ''))) > 0
                  AND coalesce(source, '') LIKE '%_sense'
                """
            ).fetchone()[0]
        )
    elif "sense_index" in cols_img:
        multi_sense_image_words = int(
            cur.execute(
                """
                SELECT COUNT(*) FROM (
                    SELECT word_id
                    FROM word_images
                    WHERE length(trim(coalesce(original_url, ''))) > 0
                      AND coalesce(sense_index, 0) >= 0
                    GROUP BY word_id
                    HAVING COUNT(DISTINCT coalesce(sense_index, 0)) >= 2
                )
                """
            ).fetchone()[0]
        )

    top5k_ids = {r[0] for r in cur.execute("SELECT id FROM words WHERE rank <= 5000")}

    enr_usage = set()
    enr_colloc = set()
    enr_comp = set()
    enr_wisdom = set()
    enr_facts = set()
    enr_tips = set()
    enr_en_meaning = set()
    enr_compounds = set()
    enr_phrases = set()
    if cur.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='word_enrichment'").fetchone():
        enr_cols = {r[1] for r in cur.execute("PRAGMA table_info(word_enrichment)").fetchall()}
        has_ext = all(c in enr_cols for c in ("en_meaning", "compounds_json", "phrases_json"))
        q_sql = (
            "SELECT word_id, usage, collocations_json, comparisons_json, wisdom_json, facts_json, tips_json, en_meaning, compounds_json, phrases_json FROM word_enrichment"
            if has_ext
            else "SELECT word_id, usage, collocations_json, comparisons_json, wisdom_json, facts_json, tips_json, '', '[]', '[]' FROM word_enrichment"
        )
        for ew, eu, ec, ecmp, ewis, ef, et, e_en, e_cpd, e_phr in cur.execute(q_sql):
            if eu and eu.strip():
                enr_usage.add(ew)
            if ec and len(ec.strip()) > 2:
                enr_colloc.add(ew)
            if ecmp and len(ecmp.strip()) > 2:
                enr_comp.add(ew)
            if ewis and len(ewis.strip()) > 2:
                enr_wisdom.add(ew)
            if ef and len(ef.strip()) > 2:
                enr_facts.add(ew)
            if et and len(et.strip()) > 2:
                enr_tips.add(ew)
            if e_en and e_en.strip():
                enr_en_meaning.add(ew)
            if e_cpd and len(e_cpd.strip()) > 2:
                enr_compounds.add(ew)
            if e_phr and len(e_phr.strip()) > 2:
                enr_phrases.add(ew)

    syn_wids = set()
    ant_wids = set()
    homo_wids = set()
    expr_wids = set()
    derived_wids = set()
    for r_wid, r_syn, r_ant, r_homo, r_expr, r_der in cur.execute(
        "SELECT word_id, synonyms_json, antonyms_json, homophones_json, expressions_json, derived_json FROM word_relations"
    ):
        if r_syn and len(r_syn.strip()) > 2:
            syn_wids.add(r_wid)
        if r_ant and len(r_ant.strip()) > 2:
            ant_wids.add(r_wid)
        if r_homo and len(r_homo.strip()) > 2:
            homo_wids.add(r_wid)
        if r_expr and len(r_expr.strip()) > 2:
            expr_wids.add(r_wid)
        if r_der and len(r_der.strip()) > 2:
            derived_wids.add(r_wid)

    for wid, lemma, folded, rank, badge, ipa, short_meaning in words:
        if wid in seen_ids:
            critical_errors.append(f"Duplicate word ID: {wid}")
        seen_ids.add(wid)

        if is_blank(lemma):
            critical_errors.append(f"Word ID {wid}: null/empty lemma")
        else:
            low = lemma.strip().lower()
            if low in seen_lemmas:
                critical_errors.append(f"Duplicate lemma '{lemma}' at ID {wid}")
            seen_lemmas.add(low)

        if is_blank(folded):
            critical_errors.append(f"Word ID {wid} ({lemma}): null/empty folded form")
        if rank is None or int(rank) <= 0:
            critical_errors.append(f"Word ID {wid} ({lemma}): invalid rank {rank}")
        if is_blank(badge):
            critical_errors.append(f"Word ID {wid} ({lemma}): null/empty badge")
        if is_blank(short_meaning):
            critical_errors.append(f"Word ID {wid} ({lemma}): null/empty short_meaning")

        senses = senses_by_word.get(wid, [])
        if not senses:
            critical_errors.append(f"Word ID {wid} ({lemma}): zero word_senses")
        else:
            has_example = wid in audio_wids
            for idx, (defn, best_ex) in enumerate(senses):
                if is_blank(defn):
                    critical_errors.append(f"Word ID {wid} ({lemma}): empty definition at sense {idx}")
                if not is_blank(best_ex):
                    has_example = True
            if not has_example:
                flagged["missing_example"].append({"id": wid, "lemma": lemma})

        if is_blank(ipa):
            flagged["missing_ipa"].append({"id": wid, "lemma": lemma})
        if wid not in image_wids:
            flagged["missing_image"].append({"id": wid, "lemma": lemma})
        if wid not in audio_wids:
            flagged["missing_tatoeba_audio"].append({"id": wid, "lemma": lemma})
        if wid not in quote_wids:
            flagged["missing_quote"].append({"id": wid, "lemma": lemma})

    # Verify exported Flutter index assets (.json.gz preferred, .json fallback)
    dict_entries, dict_found = load_json_asset(os.path.join(args.assets_dir, "word_dictionary"))
    freq_ids, freq_found = load_json_asset(os.path.join(args.assets_dir, "data", "frequency_ranking"))
    lemma_map, lemma_found = load_json_asset(os.path.join(args.assets_dir, "data", "lemma_map"))

    for label, found in (
        ("word_dictionary(.json.gz|.json)", dict_found),
        ("data/frequency_ranking(.json.gz|.json)", freq_found),
        ("data/lemma_map(.json.gz|.json)", lemma_found),
    ):
        if found is None:
            critical_errors.append(f"Missing exported asset: {label}")

    if dict_entries is not None:
        if len(dict_entries) != len(words):
            critical_errors.append(
                f"word_dictionary count ({len(dict_entries)}) != DB count ({len(words)})"
            )
        for entry in dict_entries:
            if not entry.get("i") or is_blank(entry.get("w")) or is_blank(entry.get("f")) or is_blank(entry.get("m")):
                critical_errors.append(f"Invalid dict entry: {entry}")
                break

    if freq_ids is not None:
        if len(freq_ids) != len(words):
            critical_errors.append(
                f"frequency_ranking count ({len(freq_ids)}) != DB count ({len(words)})"
            )

    if lemma_map is not None and len(lemma_map) == 0:
        critical_errors.append("lemma_map is empty")

    # Verify bundled assets/words/*.json (and optional api-dir *.enc)
    words_dir = os.path.join(args.assets_dir, "words")
    bundled_checked = 0
    if os.path.isdir(words_dir):
        for fname in sorted(os.listdir(words_dir)):
            if not fname.endswith(".json"):
                continue
            fpath = os.path.join(words_dir, fname)
            try:
                with open(fpath, "r", encoding="utf-8") as f:
                    payload = json.load(f)
                if not payload.get("WordId") or is_blank(payload.get("Word")) or not payload.get("Senses"):
                    critical_errors.append(f"Invalid bundled JSON payload: {fname}")
                bundled_checked += 1
            except Exception as e:
                critical_errors.append(f"Corrupt bundled JSON {fname}: {e}")

    api_checked = 0
    if args.api_dir:
        api_words_dir = os.path.join(args.api_dir, "words")
        manifest_path = os.path.join(args.api_dir, "manifest.json")
        versions_path = os.path.join(args.api_dir, "versions.bin")
        versions_bytes = None
        versions_max_id = 0

        if not os.path.exists(manifest_path):
            critical_errors.append(f"Missing API manifest: {manifest_path}")
        else:
            try:
                manifest = json.load(open(manifest_path, "r", encoding="utf-8"))
                if manifest.get("wordCount") != len(words):
                    critical_errors.append(
                        f"manifest.json wordCount ({manifest.get('wordCount')}) != DB count ({len(words)})"
                    )
            except Exception as e:
                critical_errors.append(f"Invalid manifest.json: {e}")

        if not os.path.exists(versions_path):
            critical_errors.append(f"Missing API versions index: {versions_path}")
        else:
            vbytes = open(versions_path, "rb").read()
            if len(vbytes) < 8 or vbytes[:4] != b"FCV1":
                critical_errors.append("versions.bin missing valid FCV1 header")
            else:
                versions_max_id = struct.unpack_from("<I", vbytes, 4)[0]
                expected_len = 8 + versions_max_id * 2
                if len(vbytes) != expected_len:
                    critical_errors.append(
                        f"versions.bin length ({len(vbytes)}) != expected ({expected_len})"
                    )
                else:
                    versions_bytes = vbytes

        if not os.path.isdir(api_words_dir):
            critical_errors.append(f"Missing API words directory: {api_words_dir}")
        else:
            enc_files = [f for f in os.listdir(api_words_dir) if f.endswith(".enc")]
            api_checked = len(enc_files)
            if api_checked < len(words):
                critical_errors.append(
                    f"API .enc count ({api_checked}) < DB word count ({len(words)})"
                )
            # Sample check (first, middle, last + up to 50 evenly spaced) decryption, JSON & Rev integrity
            if enc_files:
                step = max(1, len(enc_files) // 50)
                sample = enc_files[::step]
                for fname in sample:
                    raw = open(os.path.join(api_words_dir, fname), "rb").read()
                    if not raw:
                        critical_errors.append(f"Empty API file: {fname}")
                        continue
                    try:
                        if args.decrypt_key and args.decrypt_iv:
                            raw = decrypt_aes_cbc(raw, args.decrypt_key, args.decrypt_iv)
                        payload = json.loads(raw.decode("utf-8"))
                        wid_p = payload.get("WordId")
                        if not wid_p or is_blank(payload.get("Word")) or not payload.get("Senses"):
                            critical_errors.append(f"Invalid API payload content: {fname}")
                        elif versions_bytes is not None and 1 <= int(wid_p) <= versions_max_id:
                            slot_rev = struct.unpack_from("<H", versions_bytes, 8 + (int(wid_p) - 1) * 2)[0]
                            if payload.get("Rev") != slot_rev:
                                critical_errors.append(
                                    f"Rev mismatch for {fname}: payload={payload.get('Rev')} versions.bin={slot_rev}"
                                )
                    except Exception as e:
                        critical_errors.append(f"Failed decrypt/parse {fname}: {e}")

    conn.close()

    total = len(words)
    zero_img = total - len(image_wids)
    single_img = len(image_wids) - len(multi_image_wids)
    multi_img = len(multi_image_wids)
    report = {
        "total_words": total,
        "bundled_json_checked": bundled_checked,
        "api_enc_checked": api_checked,
        "critical_error_count": len(critical_errors),
        "critical_errors": critical_errors[:200],
        "flagged_counts": {k: len(v) for k, v in flagged.items()},
        "image_distribution": {
            "0_images": zero_img,
            "1_image": single_img,
            "2_plus_images": multi_img,
            "stock_or_wiki_words": len(stock_wids),
            "concept_card_only_words": len(concept_only_wids),
            "words_with_multi_sense_images": multi_sense_image_words,
            "gloss_matched_sense_images": gloss_matched_sense_images,
        },
        "field_coverage": {
            "synonyms": len(syn_wids),
            "antonyms": len(ant_wids),
            "homophones": len(homo_wids),
            "expressions": len(expr_wids),
            "derived": len(derived_wids),
            "quotes": len(quote_wids),
            "tatoeba_audio": len(audio_wids),
            "videos": len(video_wids),
            "usage": len(enr_usage),
            "collocations": len(enr_colloc),
            "comparisons": len(enr_comp),
            "wisdom": len(enr_wisdom),
            "facts": len(enr_facts),
            "tips": len(enr_tips),
            "en_meaning": len(enr_en_meaning),
            "compounds": len(enr_compounds),
            "enriched_phrases": len(enr_phrases),
        },
        "top5k_coverage": {
            "total": len(top5k_ids),
            "with_any_image": len(image_wids & top5k_ids),
            "with_stock_image": len(stock_wids & top5k_ids),
            "with_concept_only": len(concept_only_wids & top5k_ids),
            "usage": len(enr_usage & top5k_ids),
            "collocations": len(enr_colloc & top5k_ids),
            "comparisons": len(enr_comp & top5k_ids),
            "wisdom": len(enr_wisdom & top5k_ids),
            "facts": len(enr_facts & top5k_ids),
            "tips": len(enr_tips & top5k_ids),
            "en_meaning": len(enr_en_meaning & top5k_ids),
            "compounds": len(enr_compounds & top5k_ids),
        },
        "flagged_samples": {k: v[:100] for k, v in flagged.items()},
    }

    os.makedirs(os.path.dirname(args.report_json), exist_ok=True)
    with open(args.report_json, "w", encoding="utf-8") as f:
        json.dump(report, f, ensure_ascii=False, indent=2)

    md_lines = [
        "## French Core Dataset Verification Report",
        "",
        f"- **Total Lemmas**: {total}",
        f"- **Bundled JSONs Checked**: {bundled_checked}",
        f"- **API `.enc` Files Checked**: {api_checked}",
        f"- **Critical Core Errors**: {len(critical_errors)}",
        "",
        "### Image Gallery Coverage",
        f"- 0 Images: **{zero_img}** / {total}",
        f"- 1 Image: **{single_img}** / {total}",
        f"- 2+ Images: **{multi_img}** / {total}",
        f"- Stock/Wiki Photos: **{len(stock_wids)}** | Concept-Card-Only: **{len(concept_only_wids)}**",
        f"- Multi-Sense Image Words: **{multi_sense_image_words}** | Gloss-Matched Sense Images: **{gloss_matched_sense_images}**",
        "",
        "### Top 5,000 Core Enrichment",
        f"- Images: **{len(image_wids & top5k_ids)}** / {len(top5k_ids)} (`{len(stock_wids & top5k_ids)}` photo, `{len(concept_only_wids & top5k_ids)}` concept card)",
        f"- Usage: **{len(enr_usage & top5k_ids)}** | Collocations: **{len(enr_colloc & top5k_ids)}** | Comparisons: **{len(enr_comp & top5k_ids)}**",
        f"- Wisdom: **{len(enr_wisdom & top5k_ids)}** | Facts: **{len(enr_facts & top5k_ids)}** | Tips: **{len(enr_tips & top5k_ids)}**",
        f"- English Meaning: **{len(enr_en_meaning & top5k_ids)}** | Compounds: **{len(enr_compounds & top5k_ids)}**",
        "",
        "### Rich Lexical Coverage (All 21k)",
        f"- Synonyms: **{len(syn_wids)}** / {total}",
        f"- Antonyms: **{len(ant_wids)}** / {total}",
        f"- Homophones: **{len(homo_wids)}** / {total}",
        f"- Expressions: **{len(expr_wids)}** / {total} | Derived: **{len(derived_wids)}** / {total}",
        f"- Wikiquotes: **{len(quote_wids)}** / {total} | Tatoeba Audio: **{len(audio_wids)}** / {total} | Videos: **{len(video_wids)}** / {total}",
        f"- Usage: **{len(enr_usage)}** | Collocations: **{len(enr_colloc)}** | Comparisons: **{len(enr_comp)}** | Wisdom: **{len(enr_wisdom)}** | Facts: **{len(enr_facts)}** | Tips: **{len(enr_tips)}**",
        "",
        "### Flagged Coverage Gaps (Non-Fatal)",
        f"- Missing Example: **{len(flagged['missing_example'])}** / {total}",
        f"- Missing IPA: **{len(flagged['missing_ipa'])}** / {total}",
        f"- Missing Image URL: **{len(flagged['missing_image'])}** / {total}",
        f"- Missing Tatoeba Audio: **{len(flagged['missing_tatoeba_audio'])}** / {total}",
        f"- Missing Wikiquote: **{len(flagged['missing_quote'])}** / {total}",
    ]
    if critical_errors:
        md_lines.extend(["", "### Critical Errors (First 20)"])
        for err in critical_errors[:20]:
            md_lines.append(f"- {err}")

    md_text = "\n".join(md_lines) + "\n"
    with open(args.report_md, "w", encoding="utf-8") as f:
        f.write(md_text)

    summary_path = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary_path:
        with open(summary_path, "a", encoding="utf-8") as sf:
            sf.write(md_text)

    print(md_text)

    if critical_errors:
        sys.exit(1)


if __name__ == "__main__":
    main()
