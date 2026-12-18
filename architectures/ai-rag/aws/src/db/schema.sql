-- Vector store schema. Run once as the master user: python3 src/db/bootstrap.py <cluster-arn> <secret-arn>
-- One statement ends at a line ending in ";". vector(1024) must match var.embedding_dimensions.
CREATE EXTENSION IF NOT EXISTS vector;

CREATE SCHEMA IF NOT EXISTS rag;

-- Text, embedding and the groups allowed to read each chunk live in one row, so the permission
-- filter is part of the similarity query instead of a post-filter on the top-k.
CREATE TABLE IF NOT EXISTS rag.chunks (
  doc_id          text         NOT NULL,
  chunk_no        integer      NOT NULL,
  content         text         NOT NULL,
  embedding       vector(1024) NOT NULL,
  allowed_groups  text[]       NOT NULL,
  embedding_model text         NOT NULL,
  updated_at      timestamptz  NOT NULL DEFAULT now(),
  PRIMARY KEY (doc_id, chunk_no)
);

CREATE INDEX IF NOT EXISTS chunks_embedding_hnsw ON rag.chunks USING hnsw (embedding vector_cosine_ops);

CREATE INDEX IF NOT EXISTS chunks_allowed_groups ON rag.chunks USING gin (allowed_groups);

-- Two login roles without passwords: they authenticate with IAM tokens (rds_iam).
DO $$ BEGIN CREATE ROLE rag_ingest LOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $$;

DO $$ BEGIN CREATE ROLE rag_query LOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $$;

GRANT rds_iam TO rag_ingest, rag_query;

GRANT USAGE ON SCHEMA rag TO rag_ingest, rag_query;

GRANT SELECT, INSERT, UPDATE, DELETE ON rag.chunks TO rag_ingest;

GRANT SELECT ON rag.chunks TO rag_query;
