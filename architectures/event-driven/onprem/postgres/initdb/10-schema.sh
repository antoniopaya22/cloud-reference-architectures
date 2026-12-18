#!/bin/sh
# Runs once, when the data volume is empty: database "app", one role per component, the outbox and one schema
# per consumer. postgres owns every table; components get only the privileges they use.
set -eu

pw() { cat "/run/secrets/$1"; }

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres \
  -v orders_pw="$(pw orders_db_password)" \
  -v relay_pw="$(pw relay_db_password)" \
  -v billing_pw="$(pw billing_db_password)" \
  -v notifications_pw="$(pw notifications_db_password)" \
  -v analytics_pw="$(pw analytics_db_password)" <<'SQL'
CREATE DATABASE app;
REVOKE ALL ON DATABASE app FROM PUBLIC;

CREATE ROLE orders        LOGIN PASSWORD :'orders_pw';
CREATE ROLE relay         LOGIN PASSWORD :'relay_pw';
CREATE ROLE billing       LOGIN PASSWORD :'billing_pw';
CREATE ROLE notifications LOGIN PASSWORD :'notifications_pw';
CREATE ROLE analytics     LOGIN PASSWORD :'analytics_pw';
GRANT CONNECT ON DATABASE app TO orders, relay, billing, notifications, analytics;

\connect app
REVOKE ALL ON SCHEMA public FROM PUBLIC;

-- Producer side: the order and its event are written in the same transaction.
CREATE SCHEMA sales;
CREATE TABLE sales.orders (
  id           uuid PRIMARY KEY,
  customer_id  text NOT NULL,
  amount_cents integer NOT NULL CHECK (amount_cents > 0),
  currency     char(3) NOT NULL,
  created_at   timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE sales.outbox (
  id            bigserial PRIMARY KEY,           -- publication order
  event_id      uuid NOT NULL UNIQUE,            -- envelope "id": the consumers' dedup key
  event_type    text NOT NULL,
  event_version integer NOT NULL,
  aggregate_id  text NOT NULL,                   -- Kafka message key (order id)
  payload       jsonb NOT NULL,                  -- the full envelope
  created_at    timestamptz NOT NULL DEFAULT now(),
  published_at  timestamptz
);
CREATE INDEX outbox_unpublished ON sales.outbox (id) WHERE published_at IS NULL;

GRANT USAGE ON SCHEMA sales TO orders, relay;
GRANT INSERT ON sales.orders, sales.outbox TO orders;
GRANT USAGE ON SEQUENCE sales.outbox_id_seq TO orders;
GRANT SELECT, UPDATE (published_at) ON sales.outbox TO relay;  -- FOR UPDATE needs UPDATE on one column
ALTER ROLE orders SET search_path = sales;
ALTER ROLE relay  SET search_path = sales;

-- Consumers: each one has its own schema, its own dedup table and nothing else.
CREATE SCHEMA billing;
CREATE TABLE billing.processed_events (event_id uuid PRIMARY KEY, processed_at timestamptz NOT NULL DEFAULT now());
CREATE TABLE billing.charges (
  event_id     uuid PRIMARY KEY,
  order_id     uuid NOT NULL,
  amount_cents integer NOT NULL,
  currency     char(3) NOT NULL,
  charged_at   timestamptz NOT NULL DEFAULT now()
);

CREATE SCHEMA notifications;
CREATE TABLE notifications.processed_events (event_id uuid PRIMARY KEY, processed_at timestamptz NOT NULL DEFAULT now());

-- Stand-in for the analytics warehouse (ClickHouse in the larger options).
CREATE SCHEMA analytics;
CREATE TABLE analytics.processed_events (event_id uuid PRIMARY KEY, processed_at timestamptz NOT NULL DEFAULT now());
CREATE TABLE analytics.order_events (
  event_id      uuid PRIMARY KEY,
  event_type    text NOT NULL,
  event_version integer NOT NULL,
  occurred_at   timestamptz NOT NULL,
  order_id      uuid NOT NULL,
  customer_id   text NOT NULL,
  amount_cents  integer NOT NULL,
  currency      char(3) NOT NULL,
  loaded_at     timestamptz NOT NULL DEFAULT now()
);

GRANT USAGE ON SCHEMA billing TO billing;
GRANT SELECT, INSERT ON ALL TABLES IN SCHEMA billing TO billing;
ALTER ROLE billing SET search_path = billing;

GRANT USAGE ON SCHEMA notifications TO notifications;
GRANT SELECT, INSERT ON ALL TABLES IN SCHEMA notifications TO notifications;
ALTER ROLE notifications SET search_path = notifications;

GRANT USAGE ON SCHEMA analytics TO analytics;
GRANT SELECT, INSERT ON ALL TABLES IN SCHEMA analytics TO analytics;
ALTER ROLE analytics SET search_path = analytics;
SQL
