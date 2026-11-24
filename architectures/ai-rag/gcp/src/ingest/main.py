"""Ingest documents from the bucket into rag.chunks (Cloud Run job).

  main.py --object NAME --event TYPE   one object, started by the workflow on a bucket event
  main.py                              the whole bucket: initial load, re-index, clean-up of deleted objects

Each object must carry metadata `allowed-groups` (comma-separated group ids). Objects without it, or that
are not plain text / Markdown, are not indexed and any earlier chunks are removed (deny by default).
"""

import argparse
import logging
import os

from google import genai
from google.cloud import storage
from google.cloud.sql.connector import Connector, IPTypes
from google.genai import types

CHUNK_SIZE, OVERLAP = 1000, 150
TEXT_SUFFIXES = (".txt", ".md", ".markdown")
EMBEDDING_MODEL = os.environ["EMBEDDING_MODEL"]
EMBEDDING_DIM = int(os.environ["EMBEDDING_DIM"])

logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
log = logging.getLogger("ingest")

llm = genai.Client(vertexai=True, project=os.environ["GOOGLE_CLOUD_PROJECT"], location=os.environ["VERTEX_LOCATION"])
bucket = storage.Client().bucket(os.environ["DOCS_BUCKET"])


def split(text: str) -> list[str]:
    step = CHUNK_SIZE - OVERLAP
    return [text[i : i + CHUNK_SIZE] for i in range(0, max(len(text) - OVERLAP, 1), step)]


def embed(text: str) -> str:
    result = llm.models.embed_content(
        model=EMBEDDING_MODEL,
        contents=text,
        config=types.EmbedContentConfig(task_type="RETRIEVAL_DOCUMENT", output_dimensionality=EMBEDDING_DIM),
    )
    return str(result.embeddings[0].values)


def remove(cur, name: str) -> None:
    cur.execute("DELETE FROM rag.chunks WHERE doc_id = %s", (name,))


def index(cur, blob: storage.Blob) -> None:
    groups = [g.strip() for g in (blob.metadata or {}).get("allowed-groups", "").split(",") if g.strip()]
    if not groups or not blob.name.lower().endswith(TEXT_SUFFIXES):
        log.warning("skipping %s: no allowed-groups metadata or not a text document", blob.name)
        remove(cur, blob.name)
        return
    parts = split(blob.download_as_text())
    vectors = [embed(p) for p in parts]  # embed first: a model error leaves the old chunks in place
    remove(cur, blob.name)  # replace, in the same transaction
    for n, (part, vector) in enumerate(zip(parts, vectors)):
        cur.execute(
            "INSERT INTO rag.chunks (doc_id, chunk_no, content, embedding, allowed_groups, embedding_model) "
            "VALUES (%s, %s, %s, %s::vector, %s::text[], %s)",
            (blob.name, n, part, vector, groups, EMBEDDING_MODEL),
        )
    log.info("indexed %s: %d chunks for groups %s", blob.name, len(parts), groups)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--object")
    parser.add_argument("--event", default="")
    args = parser.parse_args()

    connector = Connector(ip_type=IPTypes.PRIVATE)
    conn = connector.connect(
        os.environ["DB_INSTANCE_CONNECTION_NAME"],
        "pg8000",
        user=os.environ["DB_USER"],
        db=os.environ["DB_NAME"],
        enable_iam_auth=True,
    )
    cur = conn.cursor()
    try:
        if args.object:
            blob = bucket.get_blob(args.object)  # the live version, if any
            if blob is None:
                remove(cur, args.object)
                log.info("removed %s", args.object)
            elif not args.event.endswith(("archived", "deleted")):
                index(cur, blob)
            # archived/deleted while a live version exists = overwrite; its finalized event re-indexes it.
            conn.commit()
        else:
            live = set()
            for blob in bucket.list_blobs():
                live.add(blob.name)
                index(cur, blob)
                conn.commit()  # one transaction per document
            cur.execute("SELECT DISTINCT doc_id FROM rag.chunks")
            for (doc_id,) in cur.fetchall():
                if doc_id not in live:
                    remove(cur, doc_id)
            conn.commit()
    finally:
        conn.close()
        connector.close()


if __name__ == "__main__":
    main()
