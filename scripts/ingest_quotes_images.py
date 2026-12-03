#!/usr/bin/env python3
"""
ingest_quotes_images.py — Phase 1 Step 3: French Quotes & Word Images

1. Fetches ~150 famous French/francophone authors from fr.wikiquote.org in 50-page
   batches (with Wikimedia Commons portrait thumbnails), extracts clean quotes, and
   matches them against our 1,000 lemmas + inflected forms in master_fr.db.
2. Fetches 500px Wikimedia Commons thumbnails via fr.wikipedia.org `pageimages`
   in 50-title batches for concrete nouns/concepts.
"""

import json
import os
import re
import sqlite3
import time
from collections import defaultdict
import requests

DB_PATH = "data_cache/master_fr.db"
QUOTES_CACHE = "data_cache/wikiquote_authors.json"
IMAGES_CACHE = "data_cache/wikipedia_images.json"
HEADERS = {
    "User-Agent": "FrenchCorePlayground/1.0 (https://github.com/derfang/french-core-playground)"
}

FRENCH_AUTHORS = [
    ("Victor Hugo", "Écrivain français"),
    ("Albert Camus", "Écrivain et philosophe français"),
    ("Voltaire", "Philosophe et écrivain français"),
    ("Molière", "Dramaturge et comédien français"),
    ("Jean-Paul Sartre", "Philosophe et écrivain français"),
    ("Simone de Beauvoir", "Philosophe et écrivaine française"),
    ("Antoine de Saint-Exupéry", "Écrivain et aviateur français"),
    ("Marcel Proust", "Écrivain français"),
    ("Charles Baudelaire", "Poète français"),
    ("Émile Zola", "Écrivain et journaliste français"),
    ("Honoré de Balzac", "Écrivain français"),
    ("Gustave Flaubert", "Écrivain français"),
    ("Stendhal", "Écrivain français"),
    ("Alexandre Dumas", "Écrivain français"),
    ("Jules Verne", "Écrivain français"),
    ("Jean de La Fontaine", "Poète et fabuliste français"),
    ("Blaise Pascal", "Mathématicien et philosophe français"),
    ("René Descartes", "Philosophe et mathématicien français"),
    ("Jean-Jacques Rousseau", "Philosophe et écrivain genevois"),
    ("Montesquieu", "Philosophe et écrivain français"),
    ("Denis Diderot", "Écrivain et philosophe français"),
    ("Michel de Montaigne", "Philosophe et écrivain français"),
    ("Colette", "Écrivaine française"),
    ("Marguerite Duras", "Écrivaine et cinéaste française"),
    ("Marguerite Yourcenar", "Écrivaine française"),
    ("George Sand", "Écrivaine française"),
    ("Françoise Sagan", "Écrivaine française"),
    ("Annie Ernaux", "Écrivaine française"),
    ("Romain Gary", "Écrivain français"),
    ("André Gide", "Écrivain français"),
    ("André Malraux", "Écrivain et homme politique français"),
    ("Boris Vian", "Écrivain et musicien français"),
    ("Jacques Prévert", "Poète et scénariste français"),
    ("Paul Éluard", "Poète français"),
    ("Arthur Rimbaud", "Poète français"),
    ("Paul Verlaine", "Poète français"),
    ("Guillaume Apollinaire", "Poète français"),
    ("André Breton", "Poète et écrivain français"),
    ("Louis Aragon", "Poète et romancier français"),
    ("Alphonse de Lamartine", "Poète et homme politique français"),
    ("Alfred de Musset", "Poète et dramaturge français"),
    ("Gérard de Nerval", "Écrivain et poète français"),
    ("Stéphane Mallarmé", "Poète français"),
    ("Paul Valéry", "Écrivain et poète français"),
    ("Guy de Maupassant", "Écrivain français"),
    ("Alphonse Daudet", "Écrivain français"),
    ("Edmond Rostand", "Dramaturge et poète français"),
    ("Pierre Corneille", "Dramaturge français"),
    ("Jean Racine", "Dramaturge français"),
    ("Beaumarchais", "Dramaturge français"),
    ("Marivaux", "Dramaturge et romancier français"),
    ("François Rabelais", "Écrivain et humaniste français"),
    ("François de La Rochefoucauld", "Moraliste français"),
    ("Jean de La Bruyère", "Moraliste français"),
    ("Nicolas Chamfort", "Moraliste français"),
    ("Sébastien-Roch Nicolas de Chamfort", "Moraliste français"),
    ("Michel Audiard", "Dialoguiste et réalisateur français"),
    ("Coluche", "Humoriste et comédien français"),
    ("Pierre Desproges", "Humoriste français"),
    ("Raymond Devos", "Humoriste français"),
    ("Sacha Guitry", "Dramaturge et cinéaste français"),
    ("Marcel Pagnol", "Écrivain et cinéaste français"),
    ("Jean Cocteau", "Poète, cinéaste et peintre français"),
    ("François Truffaut", "Cinéaste français"),
    ("Jean-Luc Godard", "Cinéaste franco-suisse"),
    ("Agnès Varda", "Cinéaste française"),
    ("Éric Rohmer", "Cinéaste français"),
    ("Georges Brassens", "Auteur-compositeur-interprète français"),
    ("Jacques Brel", "Auteur-compositeur-interprète belge"),
    ("Édith Piaf", "Chanteuse française"),
    ("Charles Aznavour", "Chanteur et acteur franco-arménien"),
    ("Serge Gainsbourg", "Auteur-compositeur-interprète français"),
    ("Léo Ferré", "Auteur-compositeur-interprète monégasque"),
    ("Renaud", "Chanteur français"),
    ("Jean d'Ormesson", "Écrivain et journaliste français"),
    ("Éric-Emmanuel Schmitt", "Écrivain franco-belge"),
    ("Amélie Nothomb", "Écrivaine belge"),
    ("Daniel Pennac", "Écrivain français"),
    ("Amin Maalouf", "Écrivain franco-libanais"),
    ("Tahar Ben Jelloun", "Écrivain franco-marocain"),
    ("Léopold Sédar Senghor", "Poète et homme d'État sénégalais"),
    ("Aimé Césaire", "Poète et homme politique français"),
    ("Gabrielle Roy", "Écrivaine canadienne"),
    ("Michel Tremblay", "Écrivain et dramaturge québécois"),
    ("Félix Leclerc", "Chanteur et écrivain québécois"),
    ("Charles de Gaulle", "Homme d'État français"),
    ("Napoléon Bonaparte", "Militaire et homme d'État français"),
    ("Georges Clemenceau", "Homme d'État français"),
    ("Jean Jaurès", "Homme politique français"),
    ("Simone Veil", "Femme d'État française"),
    ("Robert Badinter", "Avocat et homme politique français"),
    ("Marie Curie", "Physicienne et chimiste franco-polonaise"),
    ("Louis Pasteur", "Scientifique français"),
    ("Henri Poincaré", "Mathématicien et physicien français"),
    ("Albert Einstein", "Physicien"),
    ("Sénèque", "Philosophe romain"),
    ("Marc Aurèle", "Empereur et philosophe romain"),
    ("Aristote", "Philosophe grec"),
    ("Platon", "Philosophe grec"),
    ("Socrate", "Philosophe grec"),
    ("Confucius", "Philosophe chinois"),
    ("Friedrich Nietzsche", "Philosophe allemand"),
    ("Emmanuel Kant", "Philosophe allemand"),
    ("Oscar Wilde", "Écrivain irlandais"),
    ("William Shakespeare", "Dramaturge anglais"),
    ("Fiodor Dostoïevski", "Écrivain russe"),
    ("Léon Tolstoï", "Écrivain russe"),
    ("Anton Tchekhov", "Écrivain russe"),
    ("Franz Kafka", "Écrivain pragois"),
    ("Stefan Zweig", "Écrivain autrichien"),
    ("Fernando Pessoa", "Poète portugais"),
    ("Gabriel García Márquez", "Écrivain colombien"),
    ("Jorge Luis Borges", "Écrivain argentin"),
    ("Pablo Picasso", "Peintre espagnol"),
    ("Henri Matisse", "Peintre français"),
    ("Claude Monet", "Peintre français"),
    ("Auguste Rodin", "Sculpteur français"),
    ("Paul Cézanne", "Peintre français"),
    ("Edgar Degas", "Peintre et sculpteur français"),
    ("Eugène Delacroix", "Peintre français"),
    ("Gaston Bachelard", "Philosophe français"),
    ("Henri Bergson", "Philosophe français"),
    ("Alain", "Philosophe français"),
    ("Simone Weil", "Philosophe française"),
    ("Hannah Arendt", "Philosophe allemande"),
    ("Michel Foucault", "Philosophe français"),
    ("Gilles Deleuze", "Philosophe français"),
    ("Roland Barthes", "Critique littéraire français"),
    ("Edgar Morin", "Sociologue et philosophe français"),
    ("Michel Serres", "Philosophe français"),
    ("Albert Jacquard", "Biologiste et essayiste français"),
    ("Hubert Reeves", "Astrophysicien franco-canadien"),
    ("Pierre Rabhi", "Essayiste et agriculteur français"),
    ("Abbé Pierre", "Prêtre français"),
    ("Soledad", "Proverbes"),
    ("Proverbes français", "Proverbe français"),
]

TOKEN_RE = re.compile(r"[a-zàâäéèêëîïôöùûüÿçœæ]+", re.IGNORECASE)


def clean_quote_text(raw: str) -> str:
    txt = raw
    # Handle {{citation|1=...|...}} or {{citation|...}}
    txt = re.sub(r"^\s*(?:1|citation)\s*=\s*", "", txt)
    txt = re.sub(r"<poem[^>]*>|</poem>|<br\s*/?>|<ref[^>]*>[\s\S]*?</ref>|<ref[^/>]*/>", " ", txt)
    txt = re.sub(r"<!--[\s\S]*?-->", "", txt)
    txt = re.sub(r"\[\[([^|\]]+)\|([^\]]+)\]\]", r"\2", txt)
    txt = re.sub(r"\[\[([^\]]+)\]\]", r"\1", txt)
    txt = re.sub(r"\{\{(?:lang|en|la|it|de|es)\|[^|}]*\|([^}]+)\}\}", r"\1", txt)
    txt = re.sub(r"\{\{[^}]+\}\}", "", txt)
    txt = txt.replace("'''", "").replace("''", "")
    txt = re.sub(r"\s+", " ", txt).strip()
    return txt


def extract_quotes_from_wikitext(wt: str) -> list[str]:
    quotes = []
    # 1. {{citation|...}} templates (handle nested/multiline cautiously)
    for m in re.finditer(r"\{\{citation\|([^\n{}]{15,320}?)(?:\||\}\})", wt, flags=re.IGNORECASE):
        q = clean_quote_text(m.group(1))
        if 20 <= len(q) <= 260 and "{{" not in q and "|" not in q and not q.startswith("http"):
            quotes.append(q)
    # 2. French guillemets « ... » on bullet lines
    for m in re.finditer(r"^\*\s*«\s*([^»\n]{20,240}?)\s*»", wt, flags=re.MULTILINE):
        q = clean_quote_text(m.group(1))
        if 20 <= len(q) <= 260 and "{{" not in q:
            quotes.append(q)
    # Deduplicate
    seen = set()
    uniq = []
    for q in quotes:
        k = q.lower()
        if k not in seen:
            seen.add(k)
            uniq.append(q)
    return uniq


def fetch_authors():
    if os.path.exists(QUOTES_CACHE):
        with open(QUOTES_CACHE, "r", encoding="utf-8") as f:
            return json.load(f)

    role_map = dict(FRENCH_AUTHORS)
    titles = [a[0] for a in FRENCH_AUTHORS]
    results = {}

    print(f"Fetching {len(titles)} author pages from fr.wikiquote.org...")
    for i in range(0, len(titles), 50):
        batch = titles[i : i + 50]
        r = requests.get(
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
            headers=HEADERS,
            timeout=25,
        )
        r.raise_for_status()
        for p in r.json().get("query", {}).get("pages", []):
            if p.get("missing"):
                continue
            title = p.get("title", "")
            wt = p.get("revisions", [{}])[0].get("slots", {}).get("main", {}).get("content", "")
            thumb = p.get("thumbnail", {}).get("source", "")
            qs = extract_quotes_from_wikitext(wt)
            if qs:
                results[title] = {
                    "role": role_map.get(title, "Auteur"),
                    "thumb": thumb,
                    "quotes": qs,
                }
        time.sleep(1.0)

    with open(QUOTES_CACHE, "w", encoding="utf-8") as f:
        json.dump(results, f, ensure_ascii=False)
    return results


def _is_homonym_noise(extract: str) -> bool:
    low = (extract or "").lower()
    if not low:
        return False
    noise_markers = (
        "est une commune",
        "commune française",
        "est un genre d",
        "est une espèce",
        "genre de passereaux",
        "taxon",
        "est un homme politique",
        "est une femme politique",
        "est un écrivain",
        "est une écrivaine",
        "est un acteur",
        "est une actrice",
        "est un chanteur",
        "est une chanteuse",
        "est un film",
        "est une série télévisée",
        "page d'homonymie",
    )
    return any(m in low for m in noise_markers)


def fetch_wikipedia_images(lemmas: list[str]) -> dict[str, str]:
    if os.path.exists(IMAGES_CACHE):
        with open(IMAGES_CACHE, "r", encoding="utf-8") as f:
            cache = json.load(f)
    else:
        cache = {}

    missing = [w for w in lemmas if w not in cache]
    if missing:
        print(f"Fetching Wikimedia thumbnails for {len(missing)} words in batches of 50...")
        total_batches = (len(missing) + 49) // 50
        for i in range(0, len(missing), 50):
            batch = missing[i : i + 50]
            batch_num = i // 50 + 1
            for attempt in range(4):
                try:
                    r = requests.get(
                        "https://fr.wikipedia.org/w/api.php",
                        params={
                            "action": "query",
                            "prop": "pageimages|extracts",
                            "piprop": "thumbnail",
                            "pithumbsize": 500,
                            "exsentences": 1,
                            "explaintext": 1,
                            "exintro": 1,
                            "redirects": 1,
                            "titles": "|".join(batch),
                            "format": "json",
                            "formatversion": 2,
                        },
                        headers=HEADERS,
                        timeout=25,
                    )
                    if r.status_code == 429:
                        wait = int(r.headers.get("Retry-After", 5 * (attempt + 1)))
                        print(f"  Image batch {batch_num} 429, sleeping {wait}s...")
                        time.sleep(wait)
                        continue
                    r.raise_for_status()
                    data = r.json().get("query", {})
                    norm_map = {n["from"]: n["to"] for n in data.get("normalized", [])}
                    redir_map = {rd["from"]: rd["to"] for rd in data.get("redirects", [])}
                    page_thumbs = {}
                    for p in data.get("pages", []):
                        src = p.get("thumbnail", {}).get("source", "")
                        ext = p.get("extract", "")
                        if (
                            src
                            and not _is_homonym_noise(ext)
                            and not any(bad in src.lower() for bad in [".svg", "disambig", "homonymie", "pictogram", "flag_of"])
                        ):
                            page_thumbs[p["title"]] = src
                    for orig in batch:
                        t1 = norm_map.get(orig, orig)
                        t2 = redir_map.get(t1, t1)
                        cache[orig] = page_thumbs.get(t2, "")
                    if batch_num == 1 or batch_num % 25 == 0 or batch_num == total_batches:
                        print(f"  Image batch {batch_num}/{total_batches} complete")
                    break
                except Exception as e:
                    print(f"  Image batch {batch_num} error (attempt {attempt+1}): {e}")
                    time.sleep(4 * (attempt + 1))
            for orig in batch:
                cache.setdefault(orig, "")
            if batch_num % 25 == 0:
                with open(IMAGES_CACHE, "w", encoding="utf-8") as f:
                    json.dump(cache, f, ensure_ascii=False)
            time.sleep(2.2)
        with open(IMAGES_CACHE, "w", encoding="utf-8") as f:
            json.dump(cache, f, ensure_ascii=False)
    return cache


def main():
    conn = sqlite3.connect(DB_PATH)
    cur = conn.cursor()

    # Build form -> set of word_ids lookup
    form_to_wids = defaultdict(set)
    for form, wid in cur.execute("SELECT form, word_id FROM word_forms"):
        form_to_wids[form.lower()].add(wid)
    for wid, lem in cur.execute("SELECT id, lemma FROM words"):
        form_to_wids[lem.lower()].add(wid)

    # 1. Quotes
    authors_data = fetch_authors()
    total_raw_quotes = sum(len(v["quotes"]) for v in authors_data.values())
    print(f"Collected {total_raw_quotes} French quotes across {len(authors_data)} authors.")

    quotes_by_wid = defaultdict(list)
    seen_q_per_wid = defaultdict(set)

    for author, info in authors_data.items():
        role = info["role"]
        thumb = info["thumb"]
        for q_text in info["quotes"]:
            tokens = {t.lower() for t in TOKEN_RE.findall(q_text)}
            matched_wids = set()
            for tok in tokens:
                if tok in form_to_wids:
                    matched_wids.update(form_to_wids[tok])
            for wid in matched_wids:
                if len(quotes_by_wid[wid]) >= 6:
                    continue
                q_key = q_text[:60].lower()
                if q_key in seen_q_per_wid[wid]:
                    continue
                seen_q_per_wid[wid].add(q_key)
                quotes_by_wid[wid].append((author, role, q_text, thumb))

    cur.execute("DELETE FROM word_quotes")
    for wid, qlist in quotes_by_wid.items():
        for author, role, q_text, thumb in qlist:
            cur.execute(
                """
                INSERT INTO word_quotes (word_id, author_name, author_role, text, image_url, source)
                VALUES (?, ?, ?, ?, ?, 'wikiquote_fr')
                """,
                (wid, author, role, q_text, thumb),
            )

    # 2. Images: query French Wikipedia only for nouns (+ a tiny visual verb set)
    # to eliminate homonym false positives like 'passer' -> sparrow bird.
    words = cur.execute("SELECT id, lemma, primary_pos_fr FROM words ORDER BY rank").fetchall()
    lemmas_for_img = [
        lem for _, lem, pos_fr in words
        if pos_fr == "nom" or lem in ("penser", "jouer")
    ]
    allowed_img_lemmas = set(lemmas_for_img)
    img_cache = fetch_wikipedia_images(lemmas_for_img)

    cur.execute("DELETE FROM word_images WHERE source = 'wikipedia_fr' OR source = ''")
    existing_non_wiki = {
        r[0] for r in cur.execute("SELECT DISTINCT word_id FROM word_images")
    }
    img_count = 0
    for wid, lem, pos_fr in words:
        if lem not in allowed_img_lemmas or wid in existing_non_wiki:
            continue
        url = img_cache.get(lem, "")
        if url:
            cur.execute(
                """
                INSERT INTO word_images (word_id, original_url, source)
                VALUES (?, ?, 'wikipedia_fr')
                """,
                (wid, url),
            )
            img_count += 1

    conn.commit()
    print("\n=== Quotes & Images Summary ===")
    print(f"Words with >=1 quote : {len(quotes_by_wid)}/{len(words)}")
    print(f"Total quote rows     : {sum(len(v) for v in quotes_by_wid.values())}")
    print(f"Words with image     : {img_count}/{len(words)}")

    for sample_w in ["maison", "temps", "courage", "rêve", "eau"]:
        wid = cur.execute("SELECT id FROM words WHERE lemma=?", (sample_w,)).fetchone()[0]
        qs = cur.execute("SELECT author_name, text FROM word_quotes WHERE word_id=? LIMIT 2", (wid,)).fetchall()
        im = cur.execute("SELECT original_url FROM word_images WHERE word_id=?", (wid,)).fetchone()
        print(f"  [{sample_w}] quotes={len(qs)} img={bool(im)} q0={qs[0] if qs else None}")
    conn.close()


if __name__ == "__main__":
    main()
