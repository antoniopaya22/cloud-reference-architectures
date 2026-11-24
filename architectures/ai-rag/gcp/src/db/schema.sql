-- Vector store of the RAG case. Apply once (and again after changing EMBEDDING_DIM, which needs a re-index)
-- as one of db_admin_iam_users through the Cloud SQL Auth Proxy:
--
--   cloud-sql-proxy --private-ip --auto-iam-authn "$(terraform output -raw db_connection_name)" &
--   psql "host=127.0.0.1 dbname=rag user=admin@example.com sslmode=disable" \
--     -v orchestrator_user="$(terraform output -json db_users | jq -r .orchestrator)" \
--     -v ingest_user="$(terraform output -json db_users | jq -r .ingest)" \
--     -f src/db/schema.sql
--
-- vector(768) must match the stack's embedding_dim (EMBEDDING_DIM).

CREATE EXTENSION IF NOT EXISTS vector;   -- pgvector >= 0.8 for iterative index scans
CREATE EXTENSION IF NOT EXISTS pgaudit;  -- DDL and role changes audited (flags set by Terraform)

CREATE SCHEMA IF NOT EXISTS rag;

CREATE TABLE IF NOT EXISTS rag.chunks (
  doc_id          text        NOT NULL,          -- object name in the documents bucket
  chunk_no        int         NOT NULL,
  content         text        NOT NULL,
  embedding       vector(768) NOT NULL,
  allowed_groups  text[]      NOT NULL,          -- copied from the object's allowed-groups metadata
  embedding_model text        NOT NULL,          -- never mix vectors of two models
  updated_at      timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (doc_id, chunk_no)
);

CREATE INDEX IF NOT EXISTS chunks_embedding_hnsw ON rag.chunks USING hnsw (embedding vector_cosine_ops);
CREATE INDEX IF NOT EXISTS chunks_allowed_groups ON rag.chunks USING gin (allowed_groups);

-- Least privilege inside the database: the orchestrator only reads, ingestion writes.
REVOKE ALL ON SCHEMA rag FROM PUBLIC;
GRANT USAGE ON SCHEMA rag TO :"orchestrator_user", :"ingest_user";
GRANT SELECT ON rag.chunks TO :"orchestrator_user";
GRANT SELECT, INSERT, UPDATE, DELETE ON rag.chunks TO :"ingest_user";
