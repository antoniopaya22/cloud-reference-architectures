"""Ingestion job and index setup for AI Search.

  python ingest.py run            drain the queue of blob events: chunk, embed and index each document
  python ingest.py create-index   create or update the index (run by the index setup job)

Each blob's "allowed_groups" metadata (comma-separated Entra ID group object IDs) is copied to every chunk;
a blob without it is skipped. No keys: every call uses the job's managed identity.
"""

import base64
import hashlib
import json
import logging
import os
import sys

from azure.identity import DefaultAzureCredential, get_bearer_token_provider
from azure.search.documents import SearchClient
from azure.search.documents.indexes import SearchIndexClient
from azure.search.documents.indexes.models import (
    HnswAlgorithmConfiguration,
    SearchableField,
    SearchField,
    SearchFieldDataType,
    SearchIndex,
    SimpleField,
    VectorSearch,
    VectorSearchProfile,
)
from azure.storage.blob import BlobClient
from azure.storage.queue import QueueClient
from openai import AzureOpenAI

CHUNK_CHARS, OVERLAP_CHARS = 1000, 150
TEXT_SUFFIXES = (".txt", ".md", ".markdown")
MAX_ATTEMPTS = 5
EMBEDDING_DIM = int(os.environ.get("EMBEDDING_DIM", "1536"))

logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
log = logging.getLogger("ingest")
credential = DefaultAzureCredential()  # AZURE_CLIENT_ID selects the user-assigned identity
if os.environ.get("APPLICATIONINSIGHTS_CONNECTION_STRING"):
    from azure.monitor.opentelemetry import configure_azure_monitor

    configure_azure_monitor(credential=credential)

SEARCH_ENDPOINT, INDEX = os.environ["SEARCH_ENDPOINT"], os.environ["SEARCH_INDEX"]


def create_index() -> None:
    fields = [
        SimpleField(name="id", type=SearchFieldDataType.String, key=True),
        SimpleField(name="document", type=SearchFieldDataType.String, filterable=True),
        SimpleField(name="chunk", type=SearchFieldDataType.Int32),
        SearchableField(name="content", type=SearchFieldDataType.String),
        SearchField(
            name="embedding",
            type=SearchFieldDataType.Collection(SearchFieldDataType.Single),
            searchable=True,
            vector_search_dimensions=EMBEDDING_DIM,
            vector_search_profile_name="hnsw",
        ),
        # Filterable for the permission filter; never returned to callers.
        SimpleField(name="allowed_groups", type=SearchFieldDataType.Collection(SearchFieldDataType.String), filterable=True, hidden=True),
    ]
    vector_search = VectorSearch(
        algorithms=[HnswAlgorithmConfiguration(name="hnsw-config")],
        profiles=[VectorSearchProfile(name="hnsw", algorithm_configuration_name="hnsw-config")],
    )
    SearchIndexClient(SEARCH_ENDPOINT, credential).create_or_update_index(
        SearchIndex(name=INDEX, fields=fields, vector_search=vector_search)
    )
    log.info("index %s ready (%d dimensions)", INDEX, EMBEDDING_DIM)


def split(text: str) -> list[str]:
    step = CHUNK_CHARS - OVERLAP_CHARS
    return [text[i : i + CHUNK_CHARS] for i in range(0, max(len(text) - OVERLAP_CHARS, 1), step)]


def delete_chunks(search: SearchClient, name: str) -> None:
    escaped = name.replace("'", "''")
    ids = [{"id": r["id"]} for r in search.search(search_text="*", filter=f"document eq '{escaped}'", select=["id"])]
    if ids:
        search.delete_documents(ids)


def index_blob(search: SearchClient, llm: AzureOpenAI, url: str) -> None:
    blob = BlobClient.from_blob_url(url, credential=credential)
    name = blob.blob_name
    delete_chunks(search, name)  # re-ingesting replaces the previous chunks

    metadata = blob.get_blob_properties().metadata
    groups = [g.strip() for g in metadata.get("allowed_groups", "").split(",") if g.strip()]
    if not groups:
        log.warning("skipped %s: no allowed_groups metadata (deny by default)", name)
        return
    if not name.lower().endswith(TEXT_SUFFIXES):
        log.warning("skipped %s: only .txt and .md are ingested", name)
        return

    pieces = split(blob.download_blob().readall().decode("utf-8", errors="replace"))
    key = hashlib.sha256(name.encode()).hexdigest()[:32]
    docs = []
    for start in range(0, len(pieces), 16):
        batch = pieces[start : start + 16]
        vectors = llm.embeddings.create(model=os.environ["EMBEDDING_MODEL"], input=batch, dimensions=EMBEDDING_DIM).data
        for offset, (text, vec) in enumerate(zip(batch, vectors)):
            n = start + offset
            docs.append({"id": f"{key}-{n}", "document": name, "chunk": n, "content": text,
                         "embedding": vec.embedding, "allowed_groups": groups})
    search.upload_documents(docs)
    log.info("indexed %s: %d chunks for %d groups", name, len(docs), len(groups))


def decode(content: str) -> dict:
    """Event Grid writes the event as base64-encoded JSON."""
    try:
        return json.loads(content)
    except json.JSONDecodeError:
        return json.loads(base64.b64decode(content))


def run() -> None:
    queue = QueueClient.from_queue_url(os.environ["QUEUE_URL"], credential=credential)
    search = SearchClient(SEARCH_ENDPOINT, INDEX, credential)
    llm = AzureOpenAI(
        azure_endpoint=os.environ["AI_ENDPOINT"],
        api_version=os.environ["OPENAI_API_VERSION"],
        azure_ad_token_provider=get_bearer_token_provider(credential, "https://cognitiveservices.azure.com/.default"),
    )
    while batch := list(queue.receive_messages(max_messages=16, visibility_timeout=300)):
        for message in batch:
            try:
                event = decode(message.content)
                url = event["data"]["url"]
                if event["eventType"] == "Microsoft.Storage.BlobDeleted":
                    delete_chunks(search, BlobClient.from_blob_url(url).blob_name)
                    log.info("removed %s", url)
                else:
                    index_blob(search, llm, url)
                queue.delete_message(message)
            except Exception:  # noqa: BLE001 - one bad document must not stop the batch
                log.exception("failed message %s (attempt %d)", message.id, message.dequeue_count)
                if message.dequeue_count >= MAX_ATTEMPTS:
                    log.error("giving up on message %s", message.id)
                    queue.delete_message(message)


if __name__ == "__main__":
    {"run": run, "create-index": create_index}[sys.argv[1] if len(sys.argv) > 1 else "run"]()
