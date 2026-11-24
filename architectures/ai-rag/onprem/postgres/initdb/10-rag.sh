#!/bin/sh
# Runs once, when the data volume is empty. Passwords come from Docker secrets.
#   rag         vector store: pgvector, schema rag, table rag.chunks
#   rag_ingest  the ingest job: read and write chunks, nothing else
#   rag_query   the orchestrator: read chunks only
#   langfuse    Langfuse's own database (used only with the tracing profile)
set -eu

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres \
  -v ingest_pw="$(cat /run/secrets/db_ingest_password)" \
  -v query_pw="$(cat /run/secrets/db_query_password)" \
  -v langfuse_pw="$(cat /run/secrets/langfuse_db_password)" \
  -v dim="${EMBEDDING_DIM:?}" <<'SQL'
REVOKE CONNECT ON DATABASE postgres FROM PUBLIC; -- administration only
CREATE DATABASE rag;
REVOKE ALL ON DATABASE rag FROM PUBLIC;
CREATE ROLE rag_ingest LOGIN PASSWORD :'ingest_pw';
CREATE ROLE rag_query LOGIN PASSWORD :'query_pw';
GRANT CONNECT ON DATABASE rag TO rag_ingest, rag_query;

CREATE ROLE langfuse LOGIN PASSWORD :'langfuse_pw';
CREATE DATABASE langfuse OWNER langfuse;
REVOKE ALL ON DATABASE langfuse FROM PUBLIC;

\connect rag
REVOKE ALL ON SCHEMA public FROM PUBLIC;
CREATE SCHEMA rag;
CREATE EXTENSION vector SCHEMA rag; -- the type and operators live next to the table, where the app roles can use them
ALTER ROLE rag_ingest IN DATABASE rag SET search_path = rag;
ALTER ROLE rag_query IN DATABASE rag SET search_path = rag;

-- One row per chunk: the text, its vector, which embedding model produced it and who may read it.
CREATE TABLE rag.chunks (
    doc_id          text        NOT NULL,
    chunk_no        int         NOT NULL,
    content         text        NOT NULL,
    embedding       rag.vector(:dim) NOT NULL,
    allowed_groups  text[]      NOT NULL,
    embedding_model text        NOT NULL,
    updated_at      timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (doc_id, chunk_no)
);
CREATE INDEX chunks_embedding_hnsw ON rag.chunks USING hnsw (embedding rag.vector_cosine_ops);
CREATE INDEX chunks_allowed_groups ON rag.chunks USING gin (allowed_groups);

GRANT USAGE ON SCHEMA rag TO rag_ingest, rag_query;
GRANT SELECT, INSERT, UPDATE, DELETE ON rag.chunks TO rag_ingest;
GRANT SELECT ON rag.chunks TO rag_query;
SQL
