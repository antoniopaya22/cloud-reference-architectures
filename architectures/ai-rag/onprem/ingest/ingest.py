"""Ingestion job: syncs ./docs into rag.chunks. Run with `docker compose run --rm ingest`.

Every .md/.txt file needs a sidecar `<file>.acl` listing the groups allowed to read it (comma or newline separated).
A document without one is not indexed (deny by default), and one whose file or ACL disappeared loses its chunks.
Unchanged documents are skipped; a changed document or ACL replaces all its chunks in one transaction.
"""

import json
import logging
import os
import re
import sys
from datetime import datetime, timezone
from pathlib import Path

import httpx
import psycopg

env = os.environ.get
DOCS_DIR = Path(env("DOCS_DIR", "/docs"))
EMBEDDING_MODEL = env("EMBEDDING_MODEL", "nomic-embed-text")
EMBEDDING_DIM = int(env("EMBEDDING_DIM", "768"))
EMBEDDINGS_BASE_URL = env("EMBEDDINGS_BASE_URL", "http://ollama:11434/v1")
CHUNK_SIZE, CHUNK_OVERLAP, BATCH = 1000, 150, 32

logging.basicConfig(level=logging.INFO, stream=sys.stdout, format='{"severity":"%(levelname)s","message":"%(message)s"}')
log = logging.getLogger("ingest")
logging.getLogger("httpx").setLevel(logging.WARNING)
http = httpx.Client(timeout=300)


def split(text: str) -> list[str]:
    """~CHUNK_SIZE characters with CHUNK_OVERLAP overlap, cut at a paragraph or word boundary when possible."""
    text, chunks, start = text.strip(), [], 0
    while start < len(text):
        end = min(len(text), start + CHUNK_SIZE)
        if end < len(text):
            cut = text.rfind("\n\n", start + CHUNK_SIZE // 2, end)
            if cut == -1:
                cut = text.rfind(" ", start + CHUNK_SIZE // 2, end)
            end = cut if cut != -1 else end
        chunks.append(text[start:end].strip())
        if end >= len(text):
            break
        start = max(end - CHUNK_OVERLAP, start + 1)
    return [c for c in chunks if c]


def embed(texts: list[str]) -> list[list[float]]:
    vectors = []
    for i in range(0, len(texts), BATCH):
        response = http.post(f"{EMBEDDINGS_BASE_URL}/embeddings", json={"model": EMBEDDING_MODEL, "input": texts[i : i + BATCH]})
        response.raise_for_status()
        vectors += [item["embedding"] for item in sorted(response.json()["data"], key=lambda d: d["index"])]
    if any(len(v) != EMBEDDING_DIM for v in vectors):
        raise SystemExit(f"{EMBEDDING_MODEL} returned vectors that are not {EMBEDDING_DIM}-dimensional; fix EMBEDDING_DIM")
    return vectors


def documents() -> dict[str, tuple[Path, list[str], datetime]]:
    """doc_id -> (path, allowed groups, last change of the file or its ACL)."""
    found = {}
    for path in sorted(DOCS_DIR.rglob("*")):
        if not path.is_file() or path.suffix.lower() not in {".md", ".txt"}:
            continue
        doc_id = str(path.relative_to(DOCS_DIR))
        acl = path.with_name(path.name + ".acl")
        groups = [g.strip() for g in re.split(r"[,\n]", acl.read_text()) if g.strip()] if acl.is_file() else []
        if not groups:
            log.warning("skip %s: no ACL (add %s)", doc_id, acl.name)
            continue
        changed = datetime.fromtimestamp(max(path.stat().st_mtime, acl.stat().st_mtime), tz=timezone.utc)
        found[doc_id] = (path, groups, changed)
    return found


def main() -> None:
    password = Path(env("DB_PASSWORD_FILE", "/run/secrets/db_ingest_password")).read_text().strip()
    docs = documents()
    # autocommit: each document is its own transaction. PGHOST, PGDATABASE, PGUSER come from the environment.
    with psycopg.connect("", password=password, autocommit=True) as conn:
        indexed = {
            doc_id: (updated, model)
            for doc_id, updated, model in conn.execute(
                "SELECT doc_id, min(updated_at), min(embedding_model) FROM rag.chunks GROUP BY doc_id"
            )
        }
        for doc_id, (path, groups, changed) in docs.items():
            current = indexed.get(doc_id)
            if current and current[0] >= changed and current[1] == EMBEDDING_MODEL:
                log.info("unchanged %s", doc_id)
                continue
            chunks = split(path.read_text(encoding="utf-8", errors="replace"))
            vectors = embed(chunks) if chunks else []
            with conn.transaction():
                conn.execute("DELETE FROM rag.chunks WHERE doc_id = %s", (doc_id,))
                with conn.cursor() as cur:
                    cur.executemany(
                        "INSERT INTO rag.chunks (doc_id, chunk_no, content, embedding, allowed_groups, embedding_model) "
                        "VALUES (%s, %s, %s, %s::vector, %s, %s)",
                        [(doc_id, n, c, json.dumps(v), groups, EMBEDDING_MODEL) for n, (c, v) in enumerate(zip(chunks, vectors))],
                    )
            log.info("indexed %s: %d chunks for groups %s", doc_id, len(chunks), ",".join(groups))
        with conn.transaction():
            removed = conn.execute("DELETE FROM rag.chunks WHERE NOT (doc_id = ANY(%s))", (list(docs),)).rowcount
        log.info("removed %d chunks of documents that are gone or lost their ACL", removed)


if __name__ == "__main__":
    main()
