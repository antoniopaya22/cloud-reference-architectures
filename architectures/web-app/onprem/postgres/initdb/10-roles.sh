#!/bin/sh
# Runs once, when the data volume is empty: one role and database per consumer, passwords from Docker secrets.
set -eu

app_pw="$(cat /run/secrets/db_app_password)"
kc_pw="$(cat /run/secrets/keycloak_db_password)"

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres \
  -v app_pw="$app_pw" -v kc_pw="$kc_pw" <<'SQL'
CREATE ROLE app LOGIN PASSWORD :'app_pw';
CREATE DATABASE app OWNER app;
REVOKE ALL ON DATABASE app FROM PUBLIC;

CREATE ROLE keycloak LOGIN PASSWORD :'kc_pw';
CREATE DATABASE keycloak OWNER keycloak;
REVOKE ALL ON DATABASE keycloak FROM PUBLIC;
SQL
