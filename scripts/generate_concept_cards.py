#!/usr/bin/env python3
"""
generate_concept_cards.py — Zero-Cost Visual Concept Cards for Top 5,000 Gaps

For content words (nom/verbe/adjectif/adverbe) within `--max-rank` (default 5000)
that still have ZERO images after stock-photo enrichment, renders a crisp 640×420
PNG visual flashcard using Pillow and records it in `word_images` (`source='concept_card'`).

Files are written to `data_cache/concept_cards/concept_{word_id}.png` and mirrored
encrypted to Hugging Face (`derfang/french-core-media/images/co/nc/concept_{word_id}.png.enc`)
by `mirror_media_hf.py`.
"""

import argparse
import hashlib
import os
import sqlite3
import textwrap

DB_PATH = "data_cache/master_fr.db"
OUT_DIR = "data_cache/concept_cards"
HF_IMAGES_ROOT = "https://huggingface.co/datasets/derfang/french-core-media/resolve/main/images"


def concept_card_name_and_url(word_id: int) -> tuple[str, str]:
    shard = hashlib.sha1(f"concept_{word_id}".encode("utf-8")).hexdigest()[:4]
    fname = f"{shard}_concept_{word_id}.png"
    remote_url = f"{HF_IMAGES_ROOT}/{shard[:2]}/{shard[2:4]}/{fname}"
    return fname, remote_url

# Color palettes by POS / gender: (bg_top, bg_bottom, accent, badge_text)
PALETTES = {
    "n.m.": ((15, 39, 74), (24, 66, 122), (96, 165, 250)),
    "n.f.": ((68, 22, 54), (112, 34, 80), (244, 114, 182)),
    "verbe": ((30, 27, 75), (67, 56, 202), (167, 139, 250)),
    "adjectif": ((12, 54, 60), (17, 94, 89), (45, 212, 191)),
    "adverbe": ((66, 38, 12), (120, 53, 15), (251, 191, 36)),
    "pronom": ((49, 24, 72), (88, 28, 135), (192, 132, 252)),
    "préposition": ((17, 45, 78), (30, 64, 175), (96, 165, 250)),
    "conjonction": ((20, 56, 48), (21, 128, 61), (74, 222, 128)),
    "article": ((55, 48, 20), (113, 63, 18), (250, 204, 21)),
    "interjection": ((76, 29, 36), (136, 19, 55), (251, 113, 133)),
    "default": ((15, 23, 42), (30, 41, 59), (56, 189, 248)),
}


def pick_palette(pos_fr: str, gender: str):
    low = (pos_fr or "").strip().lower()
    if low == "nom":
        if gender == "f":
            return PALETTES["n.f."]
        return PALETTES["n.m."]
    if low.startswith("verbe"):
        return PALETTES["verbe"]
    if low.startswith("adjectif"):
        return PALETTES["adjectif"]
    if low.startswith("adverbe"):
        return PALETTES["adverbe"]
    if low.startswith("pronom"):
        return PALETTES["pronom"]
    if low.startswith("préposition") or low.startswith("preposition"):
        return PALETTES["préposition"]
    if low.startswith("conjonction"):
        return PALETTES["conjonction"]
    if low.startswith("article") or low.startswith("déterminant"):
        return PALETTES["article"]
    if low.startswith("interjection") or low.startswith("onomatop"):
        return PALETTES["interjection"]
    return PALETTES["default"]


def load_font(size: int, bold: bool = False):
    from PIL import ImageFont

    candidates = (
        [
            "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
            "C:\\Windows\\Fonts\\segoeuib.ttf",
            "C:\\Windows\\Fonts\\arialbd.ttf",
        ]
        if bold
        else [
            "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
            "C:\\Windows\\Fonts\\segoeui.ttf",
            "C:\\Windows\\Fonts\\arial.ttf",
        ]
    )
    for path in candidates:
        if os.path.exists(path):
            try:
                return ImageFont.truetype(path, size=size)
            except Exception:
                pass
    return ImageFont.load_default()


def render_card(out_path: str, lemma: str, badge: str, ipa: str, meaning: str, pos_fr: str, gender: str, en_gloss: str):
    from PIL import Image, ImageDraw

    w, h = 640, 420
    c_top, c_bot, accent = pick_palette(pos_fr, gender)
    img = Image.new("RGB", (w, h), c_top)
    draw = ImageDraw.Draw(img)

    # Smooth vertical gradient
    for y in range(h):
        t = y / float(h - 1)
        r = int(c_top[0] + (c_bot[0] - c_top[0]) * t)
        g = int(c_top[1] + (c_bot[1] - c_top[1]) * t)
        b = int(c_top[2] + (c_bot[2] - c_top[2]) * t)
        draw.line([(0, y), (w, y)], fill=(r, g, b))

    # Subtle decorative frame & glow circle
    draw.rounded_rectangle([18, 18, w - 18, h - 18], radius=24, outline=accent, width=2)
    draw.rounded_rectangle([42, 42, 165, 80], radius=14, fill=accent)

    font_badge = load_font(20, bold=True)
    font_lemma = load_font(54 if len(lemma) <= 12 else (42 if len(lemma) <= 18 else 32), bold=True)
    font_ipa = load_font(24, bold=False)
    font_mean = load_font(22, bold=False)
    font_gloss = load_font(17, bold=True)

    badge_txt = (badge or pos_fr or "mot").strip()[:10]
    draw.text((58, 49), badge_txt, fill=(10, 15, 28), font=font_badge)

    # Centered lemma
    bbox = draw.textbbox((0, 0), lemma, font=font_lemma)
    tw = bbox[2] - bbox[0]
    draw.text(((w - tw) / 2, 118), lemma, fill=(255, 255, 255), font=font_lemma)

    # IPA line
    if ipa:
        ipa_txt = f"/{ipa.strip('/')}/"
        ib = draw.textbbox((0, 0), ipa_txt, font=font_ipa)
        draw.text(((w - (ib[2] - ib[0])) / 2, 192), ipa_txt, fill=accent, font=font_ipa)

    # Thin divider
    draw.line([(160, 238), (w - 160, 238)], fill=(255, 255, 255), width=1)

    # Wrapped French meaning
    lines = textwrap.wrap((meaning or "").strip(), width=40)[:3]
    y_cursor = 258
    for line in lines:
        lb = draw.textbbox((0, 0), line, font=font_mean)
        draw.text(((w - (lb[2] - lb[0])) / 2, y_cursor), line, fill=(226, 232, 240), font=font_mean)
        y_cursor += 30

    # Optional English gloss footer pill
    if en_gloss:
        gt = en_gloss.strip().upper()[:28]
        gb = draw.textbbox((0, 0), gt, font=font_gloss)
        gw = gb[2] - gb[0]
        gx = (w - gw) / 2
        draw.text((gx, 362), gt, fill=accent, font=font_gloss)

    img.save(out_path, format="PNG", optimize=True)


def main():
    parser = argparse.ArgumentParser(description="Generate zero-cost concept cards for missing Top 5k images.")
    parser.add_argument("--db", default=DB_PATH)
    parser.add_argument("--out-dir", default=OUT_DIR)
    parser.add_argument("--max-rank", type=int, default=0, help="0 = all words ordered by rank ASC")
    parser.add_argument("--limit", type=int, default=1500, help="Max cards to generate per run")
    args = parser.parse_args()

    try:
        import PIL  # noqa: F401
    except ImportError:
        print("Skipping concept cards: Pillow not installed.")
        return

    os.makedirs(args.out_dir, exist_ok=True)
    conn = sqlite3.connect(args.db)
    cur = conn.cursor()

    en_gloss_by_word = {}
    if cur.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='word_enrichment'").fetchone():
        for wid_g, gloss in cur.execute(
            "SELECT word_id, en_gloss FROM word_enrichment WHERE length(trim(coalesce(en_gloss, ''))) > 0"
        ):
            en_gloss_by_word[wid_g] = gloss.strip()

    has_image = {
        r[0]
        for r in cur.execute(
            "SELECT DISTINCT word_id FROM word_images WHERE length(trim(coalesce(original_url, ''))) > 0"
        )
    }

    if args.max_rank and args.max_rank > 0:
        rows = cur.execute(
            """
            SELECT id, lemma, badge, ipa, short_meaning, primary_pos_fr, gender, rank
            FROM words
            WHERE rank <= ?
            ORDER BY rank ASC
            """,
            (args.max_rank,),
        ).fetchall()
    else:
        rows = cur.execute(
            """
            SELECT id, lemma, badge, ipa, short_meaning, primary_pos_fr, gender, rank
            FROM words
            ORDER BY rank ASC
            """
        ).fetchall()

    generated = 0
    for wid, lemma, badge, ipa, short_m, pos_fr, gender, rank in rows:
        if wid in has_image:
            continue
        if generated >= args.limit:
            break
        fname, remote_url = concept_card_name_and_url(wid)
        fpath = os.path.join(args.out_dir, fname)
        render_card(
            fpath,
            lemma or "",
            badge or "",
            ipa or "",
            short_m or "",
            pos_fr or "",
            gender or "",
            en_gloss_by_word.get(wid, ""),
        )
        cur.execute(
            "INSERT INTO word_images (word_id, sense_index, original_url, source) VALUES (?, 0, ?, 'concept_card')",
            (wid, remote_url),
        )
        has_image.add(wid)
        generated += 1

    conn.commit()
    conn.close()
    print(f"=== Concept Cards Generated: {generated} (out: {args.out_dir}) ===")


if __name__ == "__main__":
    main()
