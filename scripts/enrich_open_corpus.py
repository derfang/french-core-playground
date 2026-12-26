#!/usr/bin/env python3
"""
enrich_open_corpus.py — Additive Zero-Key Wikiquote & Tatoeba Corpus Boost

1. Phase 1 — French Wikiquote Theme Pages (~102 pages) + Extra Francophone & World Authors (~97 pages):
   - Fetches in polite batches of 50 with HTTP 429 retry handling.
   - Extracts {{citation|...|auteur=...}} and French guillemets « ... » lines.
   - Matches French elisions (l', d', qu', j', n', s', c', m', t') against `word_forms` + `words.lemma`.
   - Inserts ADDITIVELY into `word_quotes` (source='wikiquote_fr_ext', max 6 quotes/word, NEVER deletes).

2. Phase 2 — Widened Tatoeba Native French Audio:
   - Downloads `fra_sentences_with_audio.tsv.bz2` and `fra_sentences.tsv.bz2` into `data_cache/tatoeba/`.
   - Widens sentence length bounds from 18..105 -> 10..145 chars and matches French elisions.
   - Inserts ADDITIVELY into `word_audio_sentences` (max 4 sentences/word, NEVER deletes).
"""

import argparse
import bz2
from collections import defaultdict
import os
import re
import sqlite3
import time
import requests

DB_PATH = "data_cache/master_fr.db"
TATOEBA_DIR = "data_cache/tatoeba"
TATOEBA_BASE = "https://downloads.tatoeba.org/exports/per_language/fra"
HEADERS = {
    "User-Agent": "FrenchCorePlayground/1.0 (https://github.com/derfang/french-core-playground)"
}

TOKEN_RE = re.compile(
    r"[a-zàâäéèêëîïôöùûüÿçœæ]+(?:['’][a-zàâäéèêëîïôöùûüÿçœæ]+)?",
    re.IGNORECASE,
)
ELISION_PREFIXES = ("qu'", "l'", "d'", "j'", "n'", "s'", "c'", "m'", "t'")

THEME_PAGES = [
    "Amour", "Amitié", "Argent", "Art", "Avenir", "Beauté", "Bonheur", "Chance",
    "Cœur", "Courage", "Culture", "Dieu", "Douleur", "Droit", "Eau", "Éducation",
    "Enfant", "Espoir", "Esprit", "État", "Famille", "Femme", "Folie", "Force",
    "Guerre", "Hasard", "Histoire", "Homme", "Honneur", "Humour", "Idée",
    "Imagination", "Intelligence", "Jalousie", "Jeunesse", "Joie", "Justice",
    "Langue", "Lecture", "Liberté", "Livre", "Loi", "Lumière", "Malheur",
    "Mariage", "Mémoire", "Mensonge", "Mer", "Monde", "Mort", "Mot", "Musique",
    "Nature", "Nuit", "Oubli", "Paix", "Parole", "Passé", "Passion", "Patience",
    "Patrie", "Pauvreté", "Peur", "Philosophie", "Plaisir", "Poésie", "Politique",
    "Pouvoir", "Présent", "Progrès", "Raison", "Réalité", "Religion", "Rêve",
    "Richesse", "Rire", "Sagesse", "Santé", "Science", "Secret", "Silence",
    "Soleil", "Solitude", "Souffrance", "Souvenir", "Succès", "Temps", "Terre",
    "Tolérance", "Travail", "Tristesse", "Vérité", "Vie", "Vieillesse", "Ville",
    "Violence", "Voyage", "Proverbes africains", "Proverbes arabes",
    "Proverbes chinois", "Proverbes japonais", "Proverbes latins",
]

EXTRA_AUTHORS = [
    ("Jules Renard", "Écrivain français"),
    ("Tristan Bernard", "Romancier et dramaturge français"),
    ("Alphonse Allais", "Journaliste et humoriste français"),
    ("Georges Courteline", "Romancier et dramaturge français"),
    ("Pierre Dac", "Humoriste et comédien français"),
    ("Francis Blanche", "Acteur et humoriste français"),
    ("Jean Yanne", "Acteur et humoriste français"),
    ("Frédéric Dard", "Écrivain français"),
    ("Émile Cioran", "Philosophe et écrivain roumain"),
    ("Paul Claudel", "Dramaturge et poète français"),
    ("Jean Anouilh", "Dramaturge français"),
    ("Jean Giraudoux", "Écrivain et dramaturge français"),
    ("Jean Giono", "Écrivain français"),
    ("Marcel Aymé", "Écrivain français"),
    ("Louis-Ferdinand Céline", "Écrivain français"),
    ("Georges Bernanos", "Écrivain français"),
    ("François Mauriac", "Écrivain français"),
    ("Julien Gracq", "Écrivain français"),
    ("Joseph Kessel", "Aventurier et écrivain français"),
    ("René Char", "Poète français"),
    ("Francis Ponge", "Poète français"),
    ("Henri Michaux", "Poète et peintre franco-belge"),
    ("Raymond Queneau", "Romancier et poète français"),
    ("Georges Perec", "Écrivain français"),
    ("Italo Calvino", "Écrivain italien"),
    ("Umberto Eco", "Écrivain et sémiologue italien"),
    ("Milan Kundera", "Écrivain franco-tchèque"),
    ("Patrick Modiano", "Écrivain français"),
    ("J. M. G. Le Clézio", "Écrivain français"),
    ("Michel Houellebecq", "Écrivain français"),
    ("Bernard Werber", "Écrivain français"),
    ("Sylvain Tesson", "Écrivain voyageur français"),
    ("Christian Bobin", "Écrivain français"),
    ("Jean Gabin", "Acteur français"),
    ("Louis de Funès", "Acteur français"),
    ("Charles Trenet", "Auteur-compositeur-interprète français"),
    ("Barbara", "Auteure-compositrice-interprète française"),
    ("Jean-Jacques Goldman", "Auteur-compositeur-interprète français"),
    ("Francis Cabrel", "Auteur-compositeur-interprète français"),
    ("Alain Souchon", "Auteur-compositeur-interprète français"),
    ("Stromae", "Auteur-compositeur-interprète belge"),
    ("Céline Dion", "Chanteuse canadienne"),
    ("Gilles Vigneault", "Poète et chanteur québécois"),
    ("Léonard de Vinci", "Artiste et savant italien"),
    ("Galilée", "Astronome et physicien italien"),
    ("Isaac Newton", "Physicien et mathématicien anglais"),
    ("Charles Darwin", "Naturaliste britannique"),
    ("Sigmund Freud", "Neurologue autrichien"),
    ("Carl Gustav Jung", "Psychiatre suisse"),
    ("Arthur Schopenhauer", "Philosophe allemand"),
    ("Baruch Spinoza", "Philosophe néerlandais"),
    ("Søren Kierkegaard", "Philosophe danois"),
    ("Épicure", "Philosophe grec"),
    ("Épictète", "Philosophe grec"),
    ("Cicéron", "Homme d'État et philosophe romain"),
    ("Horace", "Poète romain"),
    ("Ovide", "Poète romain"),
    ("Virgile", "Poète romain"),
    ("Homère", "Poète grec"),
    ("Héraclite", "Philosophe grec"),
    ("Lao Tseu", "Sage chinois"),
    ("Sun Tzu", "Stratège chinois"),
    ("Bouddha", "Maître spirituel"),
    ("Mahatma Gandhi", "Dirigeant politique indien"),
    ("Nelson Mandela", "Homme d'État sud-africain"),
    ("Martin Luther King", "Pasteur et militant américain"),
    ("Abraham Lincoln", "Homme d'État américain"),
    ("Benjamin Franklin", "Écrivain et inventeur américain"),
    ("Mark Twain", "Écrivain américain"),
    ("Ernest Hemingway", "Écrivain américain"),
    ("George Orwell", "Écrivain britannique"),
    ("Virginia Woolf", "Écrivaine britannique"),
    ("Jane Austen", "Écrivaine britannique"),
    ("Charles Dickens", "Écrivain britannique"),
    ("Dany Laferrière", "Écrivain haïtien-canadien"),
    ("Wajdi Mouawad", "Écrivain et dramaturge libano-canadien"),
    ("Maryse Condé", "Écrivaine française"),
    ("Assia Djebar", "Écrivaine algérienne"),
    ("Kateb Yacine", "Écrivain algérien"),
    ("Ahmadou Kourouma", "Écrivain ivoirien"),
    ("Ousmane Sembène", "Écrivain et cinéaste sénégalais"),
    ("Édouard Glissant", "Écrivain français"),
    ("Patrick Chamoiseau", "Écrivain français"),
    ("Pierre-Joseph Proudhon", "Philosophe français"),
    ("Alexis de Tocqueville", "Philosophe et historien français"),
    ("François-René de Chateaubriand", "Écrivain français"),
    ("Madame de Staël", "Femme de lettres franco-suisse"),
    ("Madame de Sévigné", "Épistolière française"),
    ("Louise Michel", "Enseignante et militante française"),
    ("Olympe de Gouges", "Femme de lettres française"),
    ("Élisabeth Badinter", "Philosophe française"),
    ("Jacques Chirac", "Homme d'État français"),
    ("François Mitterrand", "Homme d'État français"),
    ("Léon Blum", "Homme d'État français"),
    ("Jean Moulin", "Résistant français"),
    ("Émile Durkheim", "Sociologue français"),
    ("Claude Lévi-Strauss", "Anthropologue français"),
    ("Pierre Bourdieu", "Sociologue français"),
    ("Jacques Derrida", "Philosophe français"),
]


def clean_quote_text(raw: str) -> str:
    txt = raw or ""
    txt = re.sub(r"^\s*(?:1|citation)\s*=\s*", "", txt, flags=re.IGNORECASE)
    txt = re.sub(r"<poem[^>]*>|</poem>|<br\s*/?>|<ref[^>]*>[\s\S]*?</ref>|<ref[^/>]*/>", " ", txt, flags=re.IGNORECASE)
    txt = re.sub(r"<!--[\s\S]*?-->", "", txt)
    txt = re.sub(r"\[\[([^|\]]+)\|([^\]]+)\]\]", r"\2", txt)
    txt = re.sub(r"\[\[([^\]]+)\]\]", r"\1", txt)
    txt = re.sub(r"\{\{(?:lang|en|la|it|de|es)\|[^|}]*\|([^}]+)\}\}", r"\1", txt, flags=re.IGNORECASE)
    txt = re.sub(r"\{\{[^}]+\}\}", "", txt)
    txt = txt.replace("'''", "").replace("''", "")
    txt = txt.replace("|", "-").replace("\r", " ").replace("\n", " ")
    txt = re.sub(r"\s+", " ", txt).strip()
    return txt


def extract_quotes_with_attribution(
    wt: str,
    default_author: str,
    default_role: str,
) -> list[tuple[str, str, str]]:
    """Returns deduplicated list of (author_name, author_role, quote_text)."""
    results: list[tuple[str, str, str]] = []
    seen = set()

    def add(author: str, role: str, q_raw: str):
        q = clean_quote_text(q_raw)
        if not (20 <= len(q) <= 260):
            return
        if "{{" in q or "|" in q or q.lower().startswith("http"):
            return
        key = q[:80].lower()
        if key in seen:
            return
        seen.add(key)
        a = clean_quote_text(author)[:80] or default_author
        r = clean_quote_text(role)[:80]
        results.append((a, r, q))

    # 1. {{citation|...}} templates (including optional |auteur=... parameter on theme pages)
    for m in re.finditer(r"\{\{citation\|([^}]{15,450}?)\}\}", wt, flags=re.IGNORECASE):
        body = m.group(1)
        parts = body.split("|")
        q_part = parts[0]
        author_found = ""
        for p in parts[1:]:
            p_strip = p.strip()
            am = re.match(r"^(?:auteur|author)\s*=\s*(.+)$", p_strip, flags=re.IGNORECASE)
            if am:
                author_found = am.group(1).strip()
                break
        if author_found:
            add(author_found, default_role if author_found == default_author else "Auteur", q_part)
        else:
            add(default_author, default_role, q_part)

    # 2. French guillemets « ... » bullets
    for m in re.finditer(r"^\*\s*«\s*([^»\n]{20,240}?)\s*»", wt, flags=re.MULTILINE):
        add(default_author, default_role, m.group(1))

    return results


def match_word_ids(text: str, form_to_wids: dict[str, set[int]]) -> set[int]:
    matched = set()
    for raw_tok in TOKEN_RE.findall(text):
        tok = raw_tok.lower().replace("’", "'")
        wids = form_to_wids.get(tok)
        if wids:
            matched.update(wids)
        for prefix in ELISION_PREFIXES:
            if tok.startswith(prefix) and len(tok) > len(prefix):
                stem_wids = form_to_wids.get(tok[len(prefix) :])
                if stem_wids:
                    matched.update(stem_wids)
                break
    return matched


def fetch_wikiquote_pages(titles: list[str], delay: float = 1.0) -> dict[str, dict]:
    results = {}
    session = requests.Session()
    session.headers.update(HEADERS)

    for i in range(0, len(titles), 50):
        batch = titles[i : i + 50]
        for attempt in range(4):
            try:
                r = session.get(
                    "https://fr.wikiquote.org/w/api.php",
                    params={
                        "action": "query",
                        "prop": "revisions|pageimages",
                        "rvprop": "content",
                        "rvslots": "main",
                        "piprop": "thumbnail",
                        "pithumbsize": 300,
                        "redirects": 1,
                        "titles": "|".join(batch),
                        "format": "json",
                        "formatversion": 2,
                    },
                    timeout=25,
                )
                if r.status_code == 429:
                    wait = min(int(r.headers.get("Retry-After", 6 * (attempt + 1))), 30)
                    print(f"  Wikiquote HTTP 429; sleeping {wait}s...")
                    time.sleep(wait)
                    continue
                if r.status_code != 200:
                    print(f"  Wikiquote HTTP {r.status_code} on batch {i // 50 + 1}; skipping.")
                    break
                for p in r.json().get("query", {}).get("pages", []):
                    if p.get("missing"):
                        continue
                    title = p.get("title", "")
                    wt = p.get("revisions", [{}])[0].get("slots", {}).get("main", {}).get("content", "")
                    thumb = p.get("thumbnail", {}).get("source", "")
                    if title and wt:
                        results[title] = {"wt": wt, "thumb": thumb}
                break
            except Exception as e:
                print(f"  Wikiquote error (batch {i // 50 + 1}, attempt {attempt + 1}): {e}")
                time.sleep(4 * (attempt + 1))
        time.sleep(delay)
    return results


def boost_wikiquote(conn: sqlite3.Connection, form_to_wids: dict[str, set[int]], max_per_word: int = 6):
    cur = conn.cursor()
    before_words = int(cur.execute("SELECT COUNT(DISTINCT word_id) FROM word_quotes").fetchone()[0])
    before_rows = int(cur.execute("SELECT COUNT(*) FROM word_quotes").fetchone()[0])

    existing_counts: dict[int, int] = defaultdict(int)
    seen_q_per_wid: dict[int, set[str]] = defaultdict(set)
    for wid, q_txt in cur.execute("SELECT word_id, text FROM word_quotes"):
        existing_counts[int(wid)] += 1
        seen_q_per_wid[int(wid)].add((q_txt or "")[:60].lower())

    theme_set = set(THEME_PAGES)
    role_map = dict(EXTRA_AUTHORS)
    all_titles = list(dict.fromkeys(THEME_PAGES + [a[0] for a in EXTRA_AUTHORS]))
    print(f"Phase 1: Fetching {len(all_titles)} Wikiquote pages (themes + extra authors)...")
    pages = fetch_wikiquote_pages(all_titles)
    print(f"  Retrieved {len(pages)} existing Wikiquote page(s).")

    added = 0
    for page_title, info in pages.items():
        is_theme = page_title in theme_set
        if is_theme:
            default_author = "Proverbe" if page_title.lower().startswith("proverbe") else f"Thème : {page_title}"
            default_role = "Proverbe" if page_title.lower().startswith("proverbe") else "Citation thématique"
            thumb = ""
        else:
            default_author = page_title
            default_role = role_map.get(page_title, "Auteur")
            thumb = info.get("thumb", "")

        extracted = extract_quotes_with_attribution(info["wt"], default_author, default_role)
        for author, role, q_text in extracted:
            q_key = q_text[:60].lower()
            q_thumb = thumb if (not is_theme and author == default_author) else ""
            matched_wids = match_word_ids(q_text, form_to_wids)
            for wid in matched_wids:
                if existing_counts[wid] >= max_per_word:
                    continue
                if q_key in seen_q_per_wid[wid]:
                    continue
                cur.execute(
                    """
                    INSERT INTO word_quotes (word_id, author_name, author_role, text, image_url, source)
                    VALUES (?, ?, ?, ?, ?, 'wikiquote_fr_ext')
                    """,
                    (wid, author, role, q_text, q_thumb),
                )
                seen_q_per_wid[wid].add(q_key)
                existing_counts[wid] += 1
                added += 1

    conn.commit()
    after_words = int(cur.execute("SELECT COUNT(DISTINCT word_id) FROM word_quotes").fetchone()[0])
    after_rows = int(cur.execute("SELECT COUNT(*) FROM word_quotes").fetchone()[0])
    print(
        f"  Wikiquote Boost: words {before_words} -> {after_words} (+{after_words - before_words}) | "
        f"rows {before_rows} -> {after_rows} (+{added})"
    )


def download_tatoeba_if_needed(filename: str) -> str:
    os.makedirs(TATOEBA_DIR, exist_ok=True)
    path = os.path.join(TATOEBA_DIR, filename)
    if os.path.exists(path) and os.path.getsize(path) > 1000:
        return path
    url = f"{TATOEBA_BASE}/{filename}"
    print(f"Downloading {url}...")
    r = requests.get(url, headers=HEADERS, stream=True, timeout=60)
    r.raise_for_status()
    with open(path, "wb") as f:
        for chunk in r.iter_content(chunk_size=1024 * 256):
            f.write(chunk)
    print(f"  Saved {path} ({os.path.getsize(path)} B)")
    return path


def boost_tatoeba(
    conn: sqlite3.Connection,
    form_to_wids: dict[str, set[int]],
    max_per_word: int = 4,
    min_len: int = 10,
    max_len: int = 145,
    audio_bz2_path: str = "",
    sent_bz2_path: str = "",
):
    conn.executescript(
        """
        CREATE TABLE IF NOT EXISTS word_audio_sentences (
            id          INTEGER PRIMARY KEY AUTOINCREMENT,
            word_id     INTEGER NOT NULL,
            tatoeba_id  INTEGER NOT NULL,
            text        TEXT NOT NULL,
            audio_url   TEXT NOT NULL,
            speaker     TEXT DEFAULT '',
            FOREIGN KEY(word_id) REFERENCES words(id)
        );
        CREATE INDEX IF NOT EXISTS idx_was_word ON word_audio_sentences(word_id);
        """
    )
    cur = conn.cursor()
    before_words = int(cur.execute("SELECT COUNT(DISTINCT word_id) FROM word_audio_sentences").fetchone()[0])
    before_rows = int(cur.execute("SELECT COUNT(*) FROM word_audio_sentences").fetchone()[0])

    audio_bz2 = audio_bz2_path or download_tatoeba_if_needed("fra_sentences_with_audio.tsv.bz2")
    sent_bz2 = sent_bz2_path or download_tatoeba_if_needed("fra_sentences.tsv.bz2")

    audio_ids: dict[int, str] = {}
    with bz2.open(audio_bz2, "rt", encoding="utf-8") as f:
        for line in f:
            parts = line.rstrip("\n").split("\t")
            if parts and parts[0].isdigit():
                sid = int(parts[0])
                username = parts[1] if len(parts) > 1 else ""
                if username and username != r"\N":
                    audio_ids[sid] = username
    print(f"Phase 2: Tatoeba native French audio IDs loaded: {len(audio_ids)} (bounds {min_len}..{max_len} chars)")

    existing_counts: dict[int, int] = defaultdict(int)
    existing_ids: dict[int, set[int]] = defaultdict(set)
    seen_texts: dict[int, set[str]] = defaultdict(set)
    for wid, tid, txt in cur.execute("SELECT word_id, tatoeba_id, text FROM word_audio_sentences"):
        wi = int(wid)
        existing_counts[wi] += 1
        existing_ids[wi].add(int(tid))
        seen_texts[wi].add((txt or "").strip().lower())

    added = 0
    with bz2.open(sent_bz2, "rt", encoding="utf-8") as f:
        for line in f:
            parts = line.rstrip("\n").split("\t")
            if len(parts) < 3 or not parts[0].isdigit():
                continue
            sid = int(parts[0])
            speaker = audio_ids.get(sid)
            if not speaker:
                continue
            text = parts[2].strip()
            if not (min_len <= len(text) <= max_len):
                continue
            matched_wids = match_word_ids(text, form_to_wids)
            if not matched_wids:
                continue
            low_txt = text.lower()
            audio_url = f"https://audio.tatoeba.org/sentences/fra/{sid}.mp3"
            for wid in matched_wids:
                if existing_counts[wid] >= max_per_word:
                    continue
                if sid in existing_ids[wid] or low_txt in seen_texts[wid]:
                    continue
                cur.execute(
                    """
                    INSERT INTO word_audio_sentences (word_id, tatoeba_id, text, audio_url, speaker)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                    (wid, sid, text, audio_url, speaker),
                )
                existing_ids[wid].add(sid)
                seen_texts[wid].add(low_txt)
                existing_counts[wid] += 1
                added += 1

    conn.commit()
    after_words = int(cur.execute("SELECT COUNT(DISTINCT word_id) FROM word_audio_sentences").fetchone()[0])
    after_rows = int(cur.execute("SELECT COUNT(*) FROM word_audio_sentences").fetchone()[0])
    print(
        f"  Tatoeba Boost: words {before_words} -> {after_words} (+{after_words - before_words}) | "
        f"rows {before_rows} -> {after_rows} (+{added})"
    )


def main():
    parser = argparse.ArgumentParser(description="Additive zero-key Wikiquote & Tatoeba boost.")
    parser.add_argument("--db", default=DB_PATH)
    parser.add_argument("--skip-wikiquote", action="store_true")
    parser.add_argument("--skip-tatoeba", action="store_true")
    args = parser.parse_args()

    conn = sqlite3.connect(args.db)
    form_to_wids: dict[str, set[int]] = defaultdict(set)
    for form, wid in conn.execute("SELECT form, word_id FROM word_forms"):
        if form:
            form_to_wids[form.lower()].add(int(wid))
    for wid, lem in conn.execute("SELECT id, lemma FROM words"):
        if lem:
            form_to_wids[lem.lower()].add(int(wid))

    if not args.skip_wikiquote:
        boost_wikiquote(conn, form_to_wids)
    if not args.skip_tatoeba:
        boost_tatoeba(conn, form_to_wids)

    conn.close()
    print("=== Open-Corpus Boost Complete ===")


if __name__ == "__main__":
    main()
