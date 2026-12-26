#!/usr/bin/env python3
"""
export_bundle.py — Phase 1 Step 5: Export Local Flutter Assets & Audit

Exports `data_cache/master_fr.db` into `assets/` for local-first Flutter development:
  - assets/word_dictionary.json         (startup dictionary index)
  - assets/data/frequency_ranking.json  (ordered word IDs by frequency)
  - assets/data/lemma_map.json          (inflected form -> word ID for HighlightText)
  - assets/lists/*.json                 (starter French curriculums)
  - assets/words/{id}.json              (1,000 per-word rich JSONs matching WordData)
"""

import argparse
import base64
from datetime import datetime, timezone
import gzip
import hashlib
import json
import os
import shutil
import sqlite3
import struct
import uuid
import zlib

DB_PATH = "data_cache/master_fr.db"
ASSETS_DIR = "assets"


def write_json_gz(path_gz: str, obj):
    raw = json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    with open(path_gz, "wb") as raw_f:
        with gzip.GzipFile(filename="", mode="wb", compresslevel=9, fileobj=raw_f, mtime=0) as gz_f:
            gz_f.write(raw)


def encrypt_aes_cbc(raw_bytes: bytes, key_b64: str, iv_b64: str) -> bytes:
    from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
    from cryptography.hazmat.primitives import padding

    key = base64.b64decode(key_b64.strip().lstrip("\ufeff"))
    iv = base64.b64decode(iv_b64.strip().lstrip("\ufeff"))
    padder = padding.PKCS7(128).padder()
    padded = padder.update(raw_bytes) + padder.finalize()
    encryptor = Cipher(algorithms.AES(key), modes.CBC(iv)).encryptor()
    return encryptor.update(padded) + encryptor.finalize()


def main():
    parser = argparse.ArgumentParser(description="Export Flutter assets & optional encrypted API payloads.")
    parser.add_argument("--db", default=DB_PATH)
    parser.add_argument("--assets-dir", default=ASSETS_DIR)
    parser.add_argument("--bundled-limit", type=int, default=0, help="Max rank to keep bundled in assets/words/ (0 = cloud-first)")
    parser.add_argument("--no-gzip-index", action="store_true", help="Write uncompressed startup index JSONs instead of .json.gz")
    parser.add_argument("--api-out-dir", default=None, help="Optional dir to write {id}.enc, manifest.json, and versions.bin for remote api branch")
    parser.add_argument("--encrypt-key", default=os.environ.get("API_ENC_KEY"))
    parser.add_argument("--encrypt-iv", default=os.environ.get("API_ENC_IV"))
    args = parser.parse_args()

    assets_dir = args.assets_dir
    os.makedirs(f"{assets_dir}/data", exist_ok=True)
    os.makedirs(f"{assets_dir}/lists", exist_ok=True)
    if args.bundled_limit > 0:
        os.makedirs(f"{assets_dir}/words", exist_ok=True)

    api_words_dir = None
    if args.api_out_dir:
        api_words_dir = os.path.join(args.api_out_dir, "words")
        os.makedirs(api_words_dir, exist_ok=True)
        if not args.encrypt_key or not args.encrypt_iv:
            raise SystemExit("ERROR: --api-out-dir requires --encrypt-key and --encrypt-iv (or API_ENC_KEY/API_ENC_IV)")

    conn = sqlite3.connect(args.db)
    cur = conn.cursor()

    words = cur.execute(
        """
        SELECT id, lemma, folded, rank, primary_pos, primary_pos_fr, gender, badge, ipa, short_meaning
        FROM words
        ORDER BY rank
        """
    ).fetchall()

    dict_entries = []
    freq_ids = []

    verb_ids = []
    noun_ids = []
    homophone_ids = []
    rev_by_id = {}

    words_without_examples = 0
    total_senses_exported = 0

    has_enrichment_table = bool(
        cur.execute(
            "SELECT 1 FROM sqlite_master WHERE type='table' AND name='word_enrichment'"
        ).fetchone()
    )
    enrichment_by_word = {}
    if has_enrichment_table:
        enr_cols = {r[1] for r in cur.execute("PRAGMA table_info(word_enrichment)").fetchall()}
        has_ext = all(c in enr_cols for c in ("en_meaning", "compounds_json", "phrases_json"))
        if has_ext:
            for row in cur.execute(
                """
                SELECT word_id, usage, collocations_json, comparisons_json,
                       wisdom_json, facts_json, tips_json, missing_example,
                       en_meaning, compounds_json, phrases_json
                FROM word_enrichment
                """
            ):
                enrichment_by_word[row[0]] = {
                    "usage": row[1] or "",
                    "collocations": json.loads(row[2]) if row[2] else [],
                    "comparisons": json.loads(row[3]) if row[3] else [],
                    "wisdom": json.loads(row[4]) if row[4] else [],
                    "facts": json.loads(row[5]) if row[5] else [],
                    "tips": json.loads(row[6]) if row[6] else [],
                    "missing_example": row[7] or "",
                    "en_meaning": row[8] or "",
                    "compounds": json.loads(row[9]) if row[9] else [],
                    "phrases": json.loads(row[10]) if row[10] else [],
                }
        else:
            for row in cur.execute(
                """
                SELECT word_id, usage, collocations_json, comparisons_json,
                       wisdom_json, facts_json, tips_json, missing_example
                FROM word_enrichment
                """
            ):
                enrichment_by_word[row[0]] = {
                    "usage": row[1] or "",
                    "collocations": json.loads(row[2]) if row[2] else [],
                    "comparisons": json.loads(row[3]) if row[3] else [],
                    "wisdom": json.loads(row[4]) if row[4] else [],
                    "facts": json.loads(row[5]) if row[5] else [],
                    "tips": json.loads(row[6]) if row[6] else [],
                    "missing_example": row[7] or "",
                    "en_meaning": "",
                    "compounds": [],
                    "phrases": [],
                }

    for wid, lemma, folded, rank, p_pos, p_pos_fr, gender, badge, ipa, short_m in words:
        dict_entries.append(
            {
                "i": wid,
                "w": lemma,
                "f": folded,
                "m": short_m,
                "g": badge,
                "ipa": ipa,
            }
        )
        freq_ids.append(wid)

        if p_pos_fr == "verbe":
            verb_ids.append(wid)
        if p_pos_fr == "nom" and gender in ("m", "f", "mf"):
            noun_ids.append(wid)

        # Fetch senses
        senses_rows = cur.execute(
            """
            SELECT sense_index, pos_fr, gender, definition, examples_json, best_example,
                   register, domain, region, synonyms_json, antonyms_json
            FROM word_senses
            WHERE word_id = ?
            ORDER BY sense_index
            """,
            (wid,),
        ).fetchall()

        # Fetch relations
        rel = cur.execute(
            """
            SELECT synonyms_json, antonyms_json, homophones_json, expressions_json, derived_json
            FROM word_relations WHERE word_id = ?
            """,
            (wid,),
        ).fetchone()
        syns_rel = json.loads(rel[0]) if rel and rel[0] else []
        ants_rel = json.loads(rel[1]) if rel and rel[1] else []
        homophones = json.loads(rel[2]) if rel and rel[2] else []
        exprs = json.loads(rel[3]) if rel and rel[3] else []
        derived = json.loads(rel[4]) if rel and rel[4] else []

        if homophones:
            homophone_ids.append(wid)

        # Fetch Tatoeba audio sentences
        audio_rows = cur.execute(
            """
            SELECT tatoeba_id, text, audio_url, speaker
            FROM word_audio_sentences WHERE word_id = ?
            """,
            (wid,),
        ).fetchall()

        enr = enrichment_by_word.get(wid) or {}
        tips_by_sense = {}
        for t in enr.get("tips") or []:
            if isinstance(t, dict):
                s_i = int(t.get("sense_index", 0) or 0)
                t_line = f"{t.get('title', '').strip()}|{t.get('desc', '').strip()}|{t.get('example', '').strip()}"
                if t_line.replace("|", "").strip():
                    tips_by_sense.setdefault(s_i, []).append(t_line)

        senses_json = []
        has_any_example = False
        for s_idx, pos_fr, g, defn, exs_str, best_ex, reg, dom, region, s_syns, s_ants in senses_rows:
            ex_text = best_ex or ""
            if not ex_text and audio_rows and s_idx == 0:
                ex_text = audio_rows[0][1]
            if not ex_text and s_idx == 0 and enr.get("missing_example"):
                ex_text = enr["missing_example"]
            if ex_text:
                has_any_example = True

            ty_label = pos_fr or ""
            if pos_fr == "nom" and g in ("m", "f", "mf"):
                ty_label = f"nom ({'masculin' if g=='m' else 'féminin' if g=='f' else 'm./f.'})"

            sy_list = json.loads(s_syns) if s_syns else []
            op_list = json.loads(s_ants) if s_ants else []
            if s_idx == 0:
                if not sy_list:
                    sy_list = syns_rel
                if not op_list:
                    op_list = ants_rel

            senses_json.append(
                {
                    "id": str(uuid.uuid5(uuid.NAMESPACE_DNS, f"fr-{wid}-{s_idx}")),
                    "de": defn,
                    "ty": ty_label,
                    "ex": ex_text,
                    "use": reg or dom or region or "Courant",
                    "sy": ", ".join(sy_list[:8]),
                    "op": ", ".join(op_list[:8]),
                    "re": reg or "",
                    "tp": "\r\n".join(tips_by_sense.get(s_idx, [])),
                    "cl": [],
                }
            )
            total_senses_exported += 1

        if not has_any_example:
            words_without_examples += 1

        # Quotes -> WordQuote pipe format: "qid|aid|Author|Role|Text" + ZannQuotes portrait metadata
        q_rows = cur.execute(
            "SELECT id, author_name, author_role, text, image_url FROM word_quotes WHERE word_id = ?",
            (wid,),
        ).fetchall()
        quotes_str_list = []
        zann_quotes = []
        for qid, a_name, a_role, q_txt, q_img in q_rows:
            quotes_str_list.append(f"{qid}|{wid}|{a_name}|{a_role}|{q_txt}")
            if q_img:
                zann_quotes.append({"Name": a_name, "Text": q_txt, "ImageSrc": q_img})

        # Videos -> WordVideo pipe format: "vid|Title|subtitles|youtubeId|startMs-endMs"
        v_rows = cur.execute(
            "SELECT id, youtube_id, title, start_ms, end_ms, subtitles_raw FROM word_videos WHERE word_id = ?",
            (wid,),
        ).fetchall()
        videos_str_list = [
            f"{vid}|{(v_title or '').replace('|', '-').replace(chr(13), ' ').replace(chr(10), ' ').strip()}|"
            f"{(sub_raw or '').replace('|', '-').replace(chr(13), ' ').replace(chr(10), ' ').strip()}|"
            f"{yt_id}|{s_ms}-{e_ms}"
            for vid, yt_id, v_title, s_ms, e_ms, sub_raw in v_rows
        ]

        # Images (main + multi-image per-sense ZannSenses, preferring gloss-matched *_sense photos,
        # hiding concept cards when real photos exist, keeping sense_index < 0 as general gallery)
        cols_img = {r[1] for r in cur.execute("PRAGMA table_info(word_images)").fetchall()}
        if "sense_index" in cols_img and "source" in cols_img:
            im_rows_raw = cur.execute(
                """
                SELECT coalesce(sense_index, 0), original_url, coalesce(source, '')
                FROM word_images
                WHERE word_id = ?
                ORDER BY
                  CASE
                    WHEN source LIKE '%_sense' THEN 0
                    WHEN source = 'concept_card' THEN 2
                    ELSE 1
                  END ASC,
                  CASE WHEN coalesce(sense_index, 0) < 0 THEN 999 ELSE coalesce(sense_index, 0) END ASC,
                  id ASC
                """,
                (wid,),
            ).fetchall()
            has_real_photo = any(
                (src or "") != "concept_card" and (u or "").strip()
                for _, u, src in im_rows_raw
            )
            im_rows = [
                (int(s_idx_img), u)
                for s_idx_img, u, src in im_rows_raw
                if not has_real_photo or (src or "") != "concept_card"
            ]
        elif "sense_index" in cols_img:
            im_rows = cur.execute(
                """
                SELECT coalesce(sense_index, 0), original_url
                FROM word_images
                WHERE word_id = ?
                ORDER BY
                  CASE WHEN coalesce(sense_index, 0) < 0 THEN 999 ELSE coalesce(sense_index, 0) END ASC,
                  id ASC
                """,
                (wid,),
            ).fetchall()
        else:
            im_rows = [
                (0, r[0])
                for r in cur.execute(
                    "SELECT original_url FROM word_images WHERE word_id = ? ORDER BY id ASC",
                    (wid,),
                ).fetchall()
            ]
        imgs_by_sense: dict[int, list[str]] = {}
        general_imgs: list[str] = []
        seen_general = set()
        for s_idx_img, img_u in im_rows:
            clean_u = (img_u or "").strip()
            if not clean_u:
                continue
            s_i = int(s_idx_img)
            if s_i < 0:
                if clean_u not in seen_general:
                    seen_general.add(clean_u)
                    general_imgs.append(clean_u)
            else:
                bucket = imgs_by_sense.setdefault(s_i, [])
                if clean_u not in bucket and len(bucket) < 3:
                    bucket.append(clean_u)

        gallery_imgs: list[str] = []
        seen_imgs = set()
        # Pass 1: primary image for each sense 0..N-1 in order
        for s_idx_s in range(len(senses_json)):
            s_imgs = imgs_by_sense.get(s_idx_s) or []
            if s_imgs and s_imgs[0] not in seen_imgs:
                seen_imgs.add(s_imgs[0])
                gallery_imgs.append(s_imgs[0])
        # Pass 2: secondary images for each sense in order
        for s_idx_s in range(len(senses_json)):
            s_imgs = imgs_by_sense.get(s_idx_s) or []
            for extra_u in s_imgs[1:]:
                if extra_u not in seen_imgs:
                    seen_imgs.add(extra_u)
                    gallery_imgs.append(extra_u)
        # Include any sense_index beyond senses_json count, then general gallery (sense_index < 0)
        for s_i in sorted(imgs_by_sense.keys()):
            if s_i >= len(senses_json):
                for extra_u in imgs_by_sense[s_i]:
                    if extra_u not in seen_imgs:
                        seen_imgs.add(extra_u)
                        gallery_imgs.append(extra_u)
        for gen_u in general_imgs:
            if gen_u not in seen_imgs:
                seen_imgs.add(gen_u)
                gallery_imgs.append(gen_u)

        main_img = (imgs_by_sense.get(0) or [None])[0] or (gallery_imgs[0] if gallery_imgs else "")
        zann_senses = []
        for s_idx_s, s_obj in enumerate(senses_json):
            s_imgs = imgs_by_sense.get(s_idx_s) or []
            if s_imgs:
                zann_senses.append(
                    {
                        "id": s_obj["id"],
                        "ImageSrc": s_imgs[0],
                        "ImageUrls": s_imgs,
                    }
                )

        # Phrases / Derived expressions (prefer enriched bilingual phrases first!)
        enriched_phrases = [p for p in (enr.get("phrases") or []) if isinstance(p, dict) and p.get("do")]
        seen_p = {p["do"].strip().lower() for p in enriched_phrases}
        phrases_json = list(enriched_phrases)
        for p in (exprs + derived):
            if len(phrases_json) >= 8:
                break
            if p and p.strip().lower() not in seen_p:
                phrases_json.append({"do": p, "de": "", "ex": "", "ty": "expression"})
                seen_p.add(p.strip().lower())

        # Audio sentences (Tatoeba native speaker recordings)
        audio_sentences_json = [
            {"id": tid, "text": txt, "audioUrl": aurl, "speaker": spk}
            for tid, txt, aurl, spk in audio_rows
        ]

        payload = {
            "WordId": wid,
            "Word": lemma,
            "Badge": badge,
            "Ipa": ipa,
            "EnglishMeaning": enr.get("en_meaning", ""),
            "Usage": enr.get("usage", ""),
            "Senses": senses_json,
            "ZannSenses": zann_senses,
            "Phrases": phrases_json,
            "Compounds": enr.get("compounds", []),
            "Quotes": quotes_str_list,
            "ZannQuotes": zann_quotes,
            "Videos": videos_str_list,
            "AudioSentences": audio_sentences_json,
            "Collocations": enr.get("collocations", []),
            "Comparisons": enr.get("comparisons", []),
            "Wisdom": enr.get("wisdom", []),
            "Facts": enr.get("facts", []),
            "Misspellings": "|".join(homophones[:5]),
            "ZannWordImage": main_img,
            "GalleryImages": gallery_imgs[:8],
        }

        canonical_str = json.dumps(payload, ensure_ascii=False, separators=(",", ":"))
        rev = (zlib.crc32(canonical_str.encode("utf-8")) & 0xFFFF) or 1
        payload["Rev"] = rev
        rev_by_id[wid] = rev

        payload_str = json.dumps(payload, ensure_ascii=False, separators=(",", ":"))
        if args.bundled_limit > 0 and rank <= args.bundled_limit:
            with open(f"{assets_dir}/words/{wid}.json", "w", encoding="utf-8") as wf:
                wf.write(payload_str)
        if api_words_dir:
            enc_bytes = encrypt_aes_cbc(
                payload_str.encode("utf-8"),
                args.encrypt_key,
                args.encrypt_iv,
            )
            with open(os.path.join(api_words_dir, f"{wid}.enc"), "wb") as ef:
                ef.write(enc_bytes)

    # Prune bundled files beyond bundled_limit (or remove assets/words/ when bundled_limit == 0)
    words_dir = f"{assets_dir}/words"
    if args.bundled_limit > 0 and os.path.isdir(words_dir):
        bundled_set = {wid for wid, _, _, rank, *_ in words if rank <= args.bundled_limit}
        for existing_name in os.listdir(words_dir):
            if existing_name.endswith(".json"):
                stem = existing_name[:-5]
                if stem.isdigit() and int(stem) not in bundled_set:
                    os.remove(os.path.join(words_dir, existing_name))
    elif os.path.isdir(words_dir):
        shutil.rmtree(words_dir, ignore_errors=True)

    # Write versions.bin (FCV1 + uint32 max_id + uint16[max_id]) & manifest.json for cloud freshness sync
    manifest_summary = ""
    if api_words_dir:
        max_id = max(rev_by_id.keys(), default=0)
        versions_buf = bytearray(b"FCV1") + struct.pack("<I", max_id)
        for wid_slot in range(1, max_id + 1):
            versions_buf += struct.pack("<H", rev_by_id.get(wid_slot, 0))
        versions_path = os.path.join(args.api_out_dir, "versions.bin")
        with open(versions_path, "wb") as vf:
            vf.write(versions_buf)
        bundle_hash = hashlib.sha256(versions_buf).hexdigest()[:16]
        manifest = {
            "version": 1,
            "generatedAt": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "wordCount": len(words),
            "maxWordId": max_id,
            "bundleHash": bundle_hash,
        }
        manifest_path = os.path.join(args.api_out_dir, "manifest.json")
        with open(manifest_path, "w", encoding="utf-8") as mf:
            json.dump(manifest, mf, separators=(",", ":"))
        manifest_summary = (
            f"manifest.json          : hash={bundle_hash}, words={len(words)}, maxId={max_id} | "
            f"versions.bin: {len(versions_buf)/1024:.1f} KB"
        )

    # Write core index files (gzipped by default for minimal app bundle size)
    # Lemma map: form -> word_id (prefer higher-frequency/lower-id lemma on collision)
    lemma_map = {}
    for form, wid in cur.execute(
        """
        SELECT wf.form, wf.word_id
        FROM word_forms wf
        JOIN words w ON w.id = wf.word_id
        ORDER BY w.rank ASC
        """
    ):
        low = form.lower()
        if low not in lemma_map:
            lemma_map[low] = wid
    for wid, lem in cur.execute("SELECT id, lemma FROM words ORDER BY rank ASC"):
        lemma_map[lem.lower()] = wid

    if not args.no_gzip_index:
        write_json_gz(f"{assets_dir}/word_dictionary.json.gz", dict_entries)
        write_json_gz(f"{assets_dir}/data/frequency_ranking.json.gz", freq_ids)
        write_json_gz(f"{assets_dir}/data/lemma_map.json.gz", lemma_map)
        for stale in (
            f"{assets_dir}/word_dictionary.json",
            f"{assets_dir}/data/frequency_ranking.json",
            f"{assets_dir}/data/lemma_map.json",
        ):
            if os.path.exists(stale):
                os.remove(stale)
        dict_label = f"word_dictionary.json.gz: {len(dict_entries)} words ({os.path.getsize(f'{assets_dir}/word_dictionary.json.gz') / 1024:.1f} KB)"
        lem_label = f"lemma_map.json.gz      : {len(lemma_map)} surface forms ({os.path.getsize(f'{assets_dir}/data/lemma_map.json.gz') / 1024:.1f} KB)"
        freq_label = f"frequency_ranking.gz   : {len(freq_ids)} ranked IDs ({os.path.getsize(f'{assets_dir}/data/frequency_ranking.json.gz') / 1024:.1f} KB)"
    else:
        with open(f"{assets_dir}/word_dictionary.json", "w", encoding="utf-8") as f:
            json.dump(dict_entries, f, ensure_ascii=False)
        with open(f"{assets_dir}/data/frequency_ranking.json", "w", encoding="utf-8") as f:
            json.dump(freq_ids, f)
        with open(f"{assets_dir}/data/lemma_map.json", "w", encoding="utf-8") as f:
            json.dump(lemma_map, f, ensure_ascii=False)
        dict_label = f"word_dictionary.json   : {len(dict_entries)} words ({os.path.getsize(f'{assets_dir}/word_dictionary.json') / 1024:.1f} KB)"
        lem_label = f"lemma_map.json         : {len(lemma_map)} surface forms ({os.path.getsize(f'{assets_dir}/data/lemma_map.json') / 1024:.1f} KB)"
        freq_label = f"frequency_ranking.json : {len(freq_ids)} ranked IDs ({os.path.getsize(f'{assets_dir}/data/frequency_ranking.json') / 1024:.1f} KB)"

    # Curriculums
    curriculums = {
        "Top_250_Essentiels": freq_ids[:250],
        "Top_500_Quotidien": freq_ids[250:500],
        "Top_1000_Avance": freq_ids[500:1000],
        "Verbes_Essentiels": verb_ids,
        "Noms_Genre_M_F": noun_ids,
        "Homophones_et_Pieges": homophone_ids,
    }
    if len(freq_ids) > 1000:
        curriculums["Top_2500_Courant"] = freq_ids[1000:2500]
    if len(freq_ids) > 2500:
        curriculums["Top_5000_Intermediaire"] = freq_ids[2500:5000]
    if len(freq_ids) > 5000:
        curriculums["Top_10000_Avance"] = freq_ids[5000:10000]
    if len(freq_ids) > 10000:
        curriculums["Top_21000_Complet"] = freq_ids[10000:]

    for cname, id_list in curriculums.items():
        with open(f"{assets_dir}/lists/{cname}.json", "w", encoding="utf-8") as f:
            json.dump({"uw": ",".join(str(x) for x in id_list)}, f)

    # Final audit
    word_files = os.listdir(words_dir) if os.path.isdir(words_dir) else []
    api_files = os.listdir(api_words_dir) if api_words_dir else []

    print("\n=== Phase 1 Export & Audit Complete ===")
    print(dict_label)
    print(freq_label)
    print(lem_label)
    print(f"assets/words/*.json    : {len(word_files)} files (bundled limit: {args.bundled_limit})")
    if api_words_dir:
        print(f"api_out/words/*.enc    : {len(api_files)} encrypted files")
        print(manifest_summary)
    print(f"Total senses exported  : {total_senses_exported}")
    print(f"Words missing example  : {words_without_examples}")
    print("Curriculums:")
    for cname, id_list in curriculums.items():
        print(f"  - {cname}.json: {len(id_list)} words")

    conn.close()


if __name__ == "__main__":
    main()
