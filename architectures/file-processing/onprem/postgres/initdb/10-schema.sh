#!/bin/sh
# Runs once, when the data volume is empty: database `files`, the table that holds status, results and the
# job queue, and one role per consumer with only the columns it writes. Passwords come from Docker secrets.
set -eu

api_pw="$(cat /run/secrets/db_api_password)"
worker_pw="$(cat /run/secrets/db_worker_password)"

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres \
  -v api_pw="$api_pw" -v worker_pw="$worker_pw" <<'SQL'
CREATE ROLE api LOGIN PASSWORD :'api_pw';
CREATE ROLE worker LOGIN PASSWORD :'worker_pw';
CREATE DATABASE files;
REVOKE ALL ON DATABASE files FROM PUBLIC;
GRANT CONNECT ON DATABASE files TO api, worker;

\connect files
REVOKE ALL ON SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO api, worker;

CREATE TABLE files (
  file_id       uuid PRIMARY KEY,
  tenant        text NOT NULL,
  object_key    text NOT NULL UNIQUE,
  filename      text NOT NULL,
  content_type  text NOT NULL,
  declared_size bigint NOT NULL,
  status        text NOT NULL DEFAULT 'pending'
                CHECK (status IN ('pending', 'uploaded', 'processing', 'done', 'rejected', 'review', 'failed', 'expired')),
  etag          text,
  pages         integer,
  text          text,
  truncated     boolean NOT NULL DEFAULT false,
  threat        text,
  error         text,
  attempts      integer NOT NULL DEFAULT 0,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now(),
  expires_at    timestamptz NOT NULL
);

-- The worker's queue: confirmed uploads, oldest first.
CREATE INDEX files_queue ON files (updated_at) WHERE status IN ('uploaded', 'processing');
CREATE INDEX files_pending ON files (expires_at) WHERE status = 'pending';

-- API: create records and move them from pending to uploaded; read status. No delete, no results.
GRANT SELECT ON files TO api;
GRANT INSERT (file_id, tenant, object_key, filename, content_type, declared_size, status, expires_at) ON files TO api;
GRANT UPDATE (status, updated_at) ON files TO api;

-- Worker: read jobs, write the outcome. It cannot create or delete records.
GRANT SELECT ON files TO worker;
GRANT UPDATE (status, etag, pages, text, truncated, threat, error, attempts, updated_at) ON files TO worker;
SQL
