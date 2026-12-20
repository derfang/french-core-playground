#!/usr/bin/env python3
"""
mirror_media_hf.py — Encrypted Media Mirror to Hugging Face Datasets

Downloads all unique external image URLs referenced in `master_fr.db`
(`word_images.original_url` and `word_quotes.image_url`), verifies valid image bytes
(never caching HTML 429 error pages), encrypts with AES-256-CBC PKCS7 matching Dart's
`EncryptionService.decryptBytes`, and uploads incrementally to Hugging Face Datasets
(`derfang/french-core-media/images/{p1}/{p2}/{safe_name}.enc`).
"""

import argparse
import base64
import concurrent.futures
import os
import posixpath
import shutil
import sqlite3
import tempfile
import time
from urllib.parse import unquote, urlparse
import requests
from cryptography.hazmat.primitives import padding
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
from huggingface_hub import HfApi

DB_PATH = "data_cache/master_fr.db"
HF_REPO_ID = "derfang/french-core-media"
HEADERS = {
    "User-Agent": "FrenchCorePlayground/1.0 (https://github.com/derfang/french-core-playground)"
}


def url_to_hf_relpath(original_url: str) -> str | None:
    """Exact parity with Dart `MediaCacheService.toHuggingFaceUrl`."""
    try:
        parsed = urlparse(original_url)
        seg = unquote(posixpath.basename(parsed.path)).strip()
        if not seg or "." not in seg:
            return None
        safe_name = f"img_{seg}" if seg.startswith("x00") else seg
        # Replace characters invalid on Windows/FAT or ambiguous in URLs identically
        safe_name = safe_name.replace("/", "_").replace("\\", "_").replace(":", "_")
        padded = safe_name.ljust(4, "_")
        p1 = padded[:2].lower()
        p2 = padded[2:4].lower()
        return f"images/{p1}/{p2}/{safe_name}.enc"
    except Exception:
        return None


def is_valid_image_bytes(data: bytes) -> bool:
    if len(data) < 64:
        return False
    # JPEG, PNG, GIF, WEBP
    if data[:3] == b"\xff\xd8\xff":
        return True
    if data[:8] == b"\x89PNG\r\n\x1a\n":
        return True
    if data[:6] in (b"GIF87a", b"GIF89a"):
        return True
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return True
    return False


def encrypt_bytes_aes_cbc(raw: bytes, key_b64: str, iv_b64: str) -> bytes:
    key = base64.b64decode(key_b64.strip().lstrip("\ufeff"))
    iv = base64.b64decode(iv_b64.strip().lstrip("\ufeff"))
    padder = padding.PKCS7(128).padder()
    padded = padder.update(raw) + padder.finalize()
    encryptor = Cipher(algorithms.AES(key), modes.CBC(iv)).encryptor()
    return encryptor.update(padded) + encryptor.finalize()


def download_and_encrypt(item, out_root: str, key_b64: str, iv_b64: str, session: requests.Session):
    url, relpath = item
    # If this is a locally generated concept card PNG, encrypt directly from disk!
    seg = unquote(posixpath.basename(urlparse(url).path)).strip()
    local_card = os.path.join("data_cache", "concept_cards", seg)
    if seg.startswith("concept_") and os.path.exists(local_card):
        try:
            with open(local_card, "rb") as lf:
                raw = lf.read()
            if not is_valid_image_bytes(raw):
                return ("skip", url, "invalid local concept card")
            enc = encrypt_bytes_aes_cbc(raw, key_b64, iv_b64)
            dest = os.path.join(out_root, relpath)
            os.makedirs(os.path.dirname(dest), exist_ok=True)
            with open(dest, "wb") as f:
                f.write(enc)
            return ("ok", url, len(enc))
        except Exception:
            return ("err", url, "failed encrypting local concept card")
    for attempt in range(3):
        try:
            r = session.get(url, headers=HEADERS, timeout=20)
            if r.status_code == 429:
                wait = int(r.headers.get("Retry-After", 4 * (attempt + 1)))
                time.sleep(min(wait, 15))
                continue
            if r.status_code != 200 or not is_valid_image_bytes(r.content):
                return ("skip", url, f"status={r.status_code} len={len(r.content)}")
            enc = encrypt_bytes_aes_cbc(r.content, key_b64, iv_b64)
            dest = os.path.join(out_root, relpath)
            os.makedirs(os.path.dirname(dest), exist_ok=True)
            with open(dest, "wb") as f:
                f.write(enc)
            return ("ok", url, len(enc))
        except Exception as e:
            time.sleep(2 * (attempt + 1))
    return ("err", url, "failed after retries")


def main():
    parser = argparse.ArgumentParser(description="Mirror master_fr.db media encrypted to Hugging Face.")
    parser.add_argument("--db", default=DB_PATH)
    parser.add_argument("--repo", default=HF_REPO_ID)
    parser.add_argument("--hf-token", default=os.environ.get("HF_TOKEN"))
    parser.add_argument("--encrypt-key", default=os.environ.get("API_ENC_KEY"))
    parser.add_argument("--encrypt-iv", default=os.environ.get("API_ENC_IV"))
    parser.add_argument("--max-upload", type=int, default=0, help="0 = upload all missing images")
    parser.add_argument("--workers", type=int, default=4, help="Polite concurrency (4 keeps Wikimedia happy)")
    args = parser.parse_args()

    if not args.hf_token or not args.encrypt_key or not args.encrypt_iv:
        print("Skipping HF mirror: HF_TOKEN, API_ENC_KEY, or API_ENC_IV not set.")
        return

    conn = sqlite3.connect(args.db)
    urls = set()
    for (u,) in conn.execute("SELECT DISTINCT original_url FROM word_images WHERE length(trim(coalesce(original_url, ''))) > 0"):
        urls.add(u.strip())
    for (u,) in conn.execute("SELECT DISTINCT image_url FROM word_quotes WHERE length(trim(coalesce(image_url, ''))) > 0"):
        urls.add(u.strip())
    conn.close()

    url_map = {}
    for u in sorted(urls):
        rel = url_to_hf_relpath(u)
        if rel and rel not in url_map:
            url_map[rel] = u

    print(f"Found {len(url_map)} unique image files referenced in {args.db}.")

    api = HfApi(token=args.hf_token.strip())
    api.create_repo(repo_id=args.repo, repo_type="dataset", exist_ok=True)
    existing = set(api.list_repo_files(repo_id=args.repo, repo_type="dataset"))

    todo = [(url, rel) for rel, url in url_map.items() if rel not in existing]
    if args.max_upload > 0:
        todo = todo[: args.max_upload]

    print(f"Already mirrored on HF: {len(url_map) - len(todo)} | To download & encrypt: {len(todo)}")
    if not todo:
        print("All media already mirrored on Hugging Face!")
        return

    tmp_dir = tempfile.mkdtemp(prefix="hf_media_")
    try:
        session = requests.Session()
        ok_count = 0
        skip_count = 0
        err_count = 0

        with concurrent.futures.ThreadPoolExecutor(max_workers=args.workers) as pool:
            futs = [
                pool.submit(download_and_encrypt, item, tmp_dir, args.encrypt_key, args.encrypt_iv, session)
                for item in todo
            ]
            for idx, fut in enumerate(concurrent.futures.as_completed(futs), 1):
                status, _, _ = fut.result()
                if status == "ok":
                    ok_count += 1
                elif status == "skip":
                    skip_count += 1
                else:
                    err_count += 1
                if idx % 100 == 0 or idx == len(todo):
                    print(f"  Progress {idx}/{len(todo)} (ok={ok_count}, skip={skip_count}, err={err_count})")

        if ok_count > 0:
            print(f"Uploading {ok_count} encrypted images to Hugging Face ({args.repo})...")
            api.upload_folder(
                folder_path=tmp_dir,
                repo_id=args.repo,
                repo_type="dataset",
                commit_message=f"media: mirror {ok_count} encrypted French word/author images",
            )
            print("Hugging Face media mirror upload complete!")
        else:
            print("No valid images downloaded in this run.")
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)


if __name__ == "__main__":
    main()
