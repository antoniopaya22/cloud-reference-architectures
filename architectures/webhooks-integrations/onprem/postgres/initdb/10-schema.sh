#!/bin/sh
# Runs once, when the data volume is empty: the webhooks database owned by a NOLOGIN role, the inbox table
# (which is also the queue), and one login role per component with only the columns its code touches.
# Passwords come from Docker secrets.
set -eu

receiver_pw="$(cat /run/secrets/db_receiver_password)"
worker_pw="$(cat /run/secrets/db_worker_password)"

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres \
  -v receiver_pw="$receiver_pw" -v worker_pw="$worker_pw" <<'SQL'
CREATE ROLE webhooks_owner NOLOGIN;           -- owns the schema; nobody logs in as it
CREATE ROLE receiver LOGIN PASSWORD :'receiver_pw';
CREATE ROLE worker LOGIN PASSWORD :'worker_pw';
CREATE DATABASE webhooks OWNER webhooks_owner;
REVOKE ALL ON DATABASE webhooks FROM PUBLIC;
GRANT CONNECT ON DATABASE webhooks TO receiver, worker;
SQL

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname webhooks <<'SQL'
REVOKE ALL ON SCHEMA public FROM PUBLIC;
ALTER SCHEMA public OWNER TO webhooks_owner;
SET ROLE webhooks_owner;

-- The raw event inbox and, at the same time, the work queue.
--   received   → waiting (available_at says from when: retries are delayed)
--   processing → claimed by a worker; available_at is the end of its lease
--   processed  → effect applied; never claimed again
--   dead       → dead-letter set: attempts exhausted or a permanent failure; replay_dead() requeues
-- UNIQUE (provider, event_id) is the first defence against duplicates: a redelivery inserts nothing.
-- The table is not partitioned by date on purpose: a unique index on a partitioned table must include the
-- partition key, so (provider, event_id) could no longer be unique across days. purge_inbox() deletes instead.
CREATE TABLE inbox (
  id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  provider     text NOT NULL,
  event_id     text NOT NULL,
  content_type text,
  body         bytea NOT NULL,                         -- the untouched bytes the signature was computed over
  status       text NOT NULL DEFAULT 'received'
               CHECK (status IN ('received', 'processing', 'processed', 'dead')),
  attempts     integer NOT NULL DEFAULT 0,
  available_at timestamptz NOT NULL DEFAULT now(),
  last_error   text,
  received_at  timestamptz NOT NULL DEFAULT now(),
  processed_at timestamptz,
  expires_at   timestamptz NOT NULL,
  UNIQUE (provider, event_id)
);
CREATE INDEX inbox_queue ON inbox (available_at) WHERE status IN ('received', 'processing');
CREATE INDEX inbox_dead ON inbox (received_at) WHERE status = 'dead';
CREATE INDEX inbox_expiry ON inbox (expires_at) WHERE status IN ('processed', 'dead');

-- Retention: finished rows past expires_at, in batches. Rows still waiting are never purged.
-- SECURITY DEFINER so the worker can run it without holding DELETE on the table.
CREATE FUNCTION purge_inbox(batch integer DEFAULT 5000) RETURNS bigint
LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  WITH gone AS (
    DELETE FROM inbox WHERE id IN (
      SELECT id FROM inbox WHERE status IN ('processed', 'dead') AND expires_at < now() LIMIT batch
    ) RETURNING 1
  )
  SELECT count(*) FROM gone
$$;
REVOKE ALL ON FUNCTION purge_inbox(integer) FROM PUBLIC;

-- Replay: put dead rows back in the queue once the cause is fixed. Run as an operator (see README):
--   SELECT replay_dead();                         every dead row
--   SELECT replay_dead('example');                one provider
--   SELECT replay_dead('example', 'evt_123');     one event
CREATE FUNCTION replay_dead(p_provider text DEFAULT NULL, p_event_id text DEFAULT NULL) RETURNS bigint
LANGUAGE sql SET search_path = public, pg_temp AS $$
  WITH requeued AS (
    UPDATE inbox SET status = 'received', attempts = 0, available_at = now(), last_error = NULL
    WHERE status = 'dead'
      AND (p_provider IS NULL OR provider = p_provider)
      AND (p_event_id IS NULL OR event_id = p_event_id)
    RETURNING 1
  )
  SELECT count(*) FROM requeued
$$;
REVOKE ALL ON FUNCTION replay_dead(text, text) FROM PUBLIC;

GRANT USAGE ON SCHEMA public TO receiver, worker;
-- Receiver: stores new events and learns whether the row was new (RETURNING id). It cannot read bodies,
-- change a row after the fact, or delete anything.
GRANT INSERT (provider, event_id, content_type, body, expires_at) ON inbox TO receiver;
GRANT SELECT (id, provider, event_id) ON inbox TO receiver;
-- Worker: reads the queue and writes only the processing columns. No INSERT, no DELETE (purge goes through
-- purge_inbox), and it cannot touch the stored event itself.
GRANT SELECT ON inbox TO worker;
GRANT UPDATE (status, attempts, available_at, last_error, processed_at) ON inbox TO worker;
GRANT EXECUTE ON FUNCTION purge_inbox(integer) TO worker;
SQL
