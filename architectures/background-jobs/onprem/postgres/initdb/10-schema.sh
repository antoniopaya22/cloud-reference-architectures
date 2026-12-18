#!/bin/sh
# Runs once, when the data volume is empty: the jobs database, its owner, and one login role per consumer
# with only the privileges its code uses. Passwords come from Docker secrets.
set -eu

api_pw="$(cat /run/secrets/db_api_password)"
worker_pw="$(cat /run/secrets/db_worker_password)"

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres \
  -v api_pw="$api_pw" -v worker_pw="$worker_pw" <<'SQL'
CREATE ROLE jobs_owner NOLOGIN;              -- owns the schema; nobody logs in as it
CREATE ROLE api LOGIN PASSWORD :'api_pw';
CREATE ROLE worker LOGIN PASSWORD :'worker_pw';
CREATE DATABASE jobs OWNER jobs_owner;
REVOKE ALL ON DATABASE jobs FROM PUBLIC;
GRANT CONNECT ON DATABASE jobs TO api, worker;
SQL

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname jobs <<'SQL'
REVOKE ALL ON SCHEMA public FROM PUBLIC;
ALTER SCHEMA public OWNER TO jobs_owner;
SET ROLE jobs_owner;

-- job_id is the idempotency key: a uuid from the API, "<type>:<period>" from the scheduler.
CREATE TABLE jobs (
  job_id     text PRIMARY KEY,
  type       text NOT NULL,
  status     text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'running', 'succeeded', 'failed')),
  attempts   integer NOT NULL DEFAULT 0,
  result     text,
  error      text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX jobs_status_updated ON jobs (status, updated_at);

GRANT USAGE ON SCHEMA public TO api, worker;
-- API: records new jobs, reads them, and can only mark one as failed when the broker refused it.
GRANT SELECT, INSERT ON jobs TO api;
GRANT UPDATE (status, error, updated_at) ON jobs TO api;
-- Worker: creates rows for scheduled jobs, claims and completes them. No DELETE, no DDL.
GRANT SELECT, INSERT, UPDATE ON jobs TO worker;
SQL
