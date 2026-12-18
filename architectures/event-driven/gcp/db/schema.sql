-- Orders table, outbox table and least-privilege grants. Apply once as one of db_admin_iam_users:
--   psql "host=127.0.0.1 dbname=orders user=<you@example.com> sslmode=disable" \
--     -v orders_user=<db_iam_users.orders> -v relay_user=<db_iam_users.relay> -f db/schema.sql
-- (through the Cloud SQL Auth Proxy with --private-ip --auto-iam-authn, which encrypts the hop itself).
\set ON_ERROR_STOP on

CREATE EXTENSION IF NOT EXISTS pgaudit;

CREATE TABLE IF NOT EXISTS orders (
  id           uuid        PRIMARY KEY,
  customer_id  text        NOT NULL,
  amount_cents integer     NOT NULL CHECK (amount_cents > 0),
  currency     char(3)     NOT NULL,
  created_at   timestamptz NOT NULL DEFAULT now()
);

-- One row per event, written in the same transaction as the business change.
-- payload holds the full envelope: {id, type, version, source, occurred_at, key, data}.
CREATE TABLE IF NOT EXISTS outbox (
  id            bigserial   PRIMARY KEY,           -- publish order
  event_id      uuid        NOT NULL UNIQUE,       -- envelope id: the consumers' dedup key
  event_type    text        NOT NULL,
  event_version integer     NOT NULL,
  aggregate_id  text        NOT NULL,              -- order id: the Pub/Sub ordering key
  payload       jsonb       NOT NULL,
  created_at    timestamptz NOT NULL DEFAULT now(),
  published_at  timestamptz
);

-- The relay only ever looks for unpublished rows; this index stays small.
CREATE INDEX IF NOT EXISTS outbox_unpublished ON outbox (id) WHERE published_at IS NULL;

REVOKE ALL ON orders, outbox FROM PUBLIC;

-- orders service: insert orders and events, nothing else.
GRANT USAGE ON SCHEMA public TO :"orders_user";
GRANT INSERT ON orders, outbox TO :"orders_user";
GRANT USAGE ON SEQUENCE outbox_id_seq TO :"orders_user";

-- relay: read the outbox and stamp published_at, nothing else.
GRANT USAGE ON SCHEMA public TO :"relay_user";
GRANT SELECT ON outbox TO :"relay_user";
GRANT UPDATE (published_at) ON outbox TO :"relay_user";
