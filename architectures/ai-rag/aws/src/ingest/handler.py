"""Ingestion: S3 event -> text chunks -> Bedrock embeddings -> Aurora (pgvector) with the document's allowed groups."""

import json
import logging
import os
import urllib.parse

import boto3
import psycopg

ENV = os.environ
SIZE = int(ENV.get("CHUNK_SIZE_CHARS", "1000"))
OVERLAP = int(ENV.get("CHUNK_OVERLAP_CHARS", "150"))
ACL_KEY = ENV.get("ACL_METADATA_KEY", "allowed-groups")
TEXT_SUFFIXES = (".txt", ".md", ".markdown")

log = logging.getLogger()
log.setLevel(logging.INFO)
s3 = boto3.client("s3")
bedrock = boto3.client("bedrock-runtime")
rds = boto3.client("rds")


def chunks(text: str) -> list[str]:
    """Fixed-size windows with overlap, so a sentence cut at a boundary appears whole in one of them."""
    out = []
    for start in range(0, len(text), SIZE - OVERLAP):
        out.append(text[start:start + SIZE])
        if start + SIZE >= len(text):
            break
    return [c for c in out if c.strip()]


def embed(text: str) -> str:
    body = json.dumps({"inputText": text, "dimensions": int(ENV["EMBEDDING_DIM"]), "normalize": True})
    vector = json.loads(bedrock.invoke_model(modelId=ENV["EMBEDDING_MODEL"], body=body)["body"].read())["embedding"]
    return "[" + ",".join(map(str, vector)) + "]"


def replace(doc_id: str, pieces: list[str], groups: list[str]) -> None:
    """Delete and insert in one transaction: readers never see a half-indexed document."""
    vectors = [embed(p) for p in pieces]
    token = rds.generate_db_auth_token(DBHostname=ENV["DB_HOST"], Port=int(ENV["DB_PORT"]), DBUsername=ENV["DB_USER"])
    with psycopg.connect(host=ENV["DB_HOST"], port=ENV["DB_PORT"], dbname=ENV["DB_NAME"], user=ENV["DB_USER"],
                         password=token, sslmode="verify-full", sslrootcert="/opt/rds-ca.pem") as conn:
        conn.execute("DELETE FROM rag.chunks WHERE doc_id = %s", (doc_id,))
        with conn.cursor() as cur:
            cur.executemany(
                "INSERT INTO rag.chunks (doc_id, chunk_no, content, embedding, allowed_groups, embedding_model)"
                " VALUES (%s, %s, %s, %s::vector, %s, %s)",
                [(doc_id, n, p, v, groups, ENV["EMBEDDING_MODEL"]) for n, (p, v) in enumerate(zip(pieces, vectors))],
            )


def handler(event: dict, _context: object) -> None:
    for record in event["Records"]:
        bucket = record["s3"]["bucket"]["name"]
        key = urllib.parse.unquote_plus(record["s3"]["object"]["key"])

        if record["eventName"].startswith("ObjectRemoved"):
            replace(key, [], [])
            log.info(json.dumps({"doc": key, "action": "removed"}))
            continue
        if not key.lower().endswith(TEXT_SUFFIXES):
            log.info(json.dumps({"doc": key, "action": "skipped", "reason": "not a text document"}))
            continue

        head = s3.head_object(Bucket=bucket, Key=key)
        groups = [g.strip() for g in head["Metadata"].get(ACL_KEY, "").split(",") if g.strip()]
        if not groups:  # deny by default: a document nobody was granted is not searchable
            replace(key, [], [])
            log.warning(json.dumps({"doc": key, "action": "skipped", "reason": f"no {ACL_KEY} metadata"}))
            continue

        text = s3.get_object(Bucket=bucket, Key=key)["Body"].read().decode("utf-8", errors="replace")
        pieces = chunks(text)
        replace(key, pieces, groups)
        log.info(json.dumps({"doc": key, "action": "indexed", "chunks": len(pieces), "groups": len(groups)}))
