#!/usr/bin/env python3
"""Creates the outbox schema and the two database logins, through the RDS Data API.

    cd environments/dev && terraform output -json | python3 ../../db/bootstrap.py

Runs as the RDS-managed master user. Idempotent: run it again after bumping db_password_version to rotate
the passwords. The passwords are read from the component secrets Terraform wrote (write-only, not in the
state) and sent to PostgreSQL as SCRAM-SHA-256 verifiers, so neither the SQL nor the DDL log holds them.
"""

import base64
import hashlib
import hmac
import json
import os
import sys
import time

import boto3

SCHEMA = [
    """CREATE TABLE IF NOT EXISTS orders (
         id           uuid PRIMARY KEY,
         customer_id  text NOT NULL,
         amount_cents integer NOT NULL CHECK (amount_cents >= 0),
         currency     char(3) NOT NULL,
         created_at   timestamptz NOT NULL DEFAULT now())""",
    """CREATE TABLE IF NOT EXISTS outbox (
         id            bigserial PRIMARY KEY,
         event_id      uuid NOT NULL UNIQUE,
         event_type    text NOT NULL,
         event_version integer NOT NULL,
         aggregate_id  text NOT NULL,
         payload       jsonb NOT NULL,
         created_at    timestamptz NOT NULL DEFAULT now(),
         published_at  timestamptz)""",
    "CREATE INDEX IF NOT EXISTS outbox_unpublished ON outbox (id) WHERE published_at IS NULL",
    "REVOKE ALL ON orders, outbox FROM PUBLIC",
]

GRANTS = {
    # The orders service only inserts; it can neither read other orders nor mark events as published.
    "orders": ["GRANT INSERT ON orders, outbox TO orders",
               "GRANT USAGE ON SEQUENCE outbox_id_seq TO orders"],
    # The relay reads and locks unsent rows, sets published_at and purges old rows. Nothing else.
    "relay": ["GRANT SELECT, DELETE ON outbox TO relay",
              "GRANT UPDATE (published_at) ON outbox TO relay"],
}


def scram_verifier(password: str, iterations: int = 4096) -> str:
    salt = os.urandom(16)
    salted = hashlib.pbkdf2_hmac("sha256", password.encode(), salt, iterations)
    client_key = hmac.new(salted, b"Client Key", "sha256").digest()
    server_key = hmac.new(salted, b"Server Key", "sha256").digest()
    b64 = lambda b: base64.b64encode(b).decode()  # noqa: E731
    return f"SCRAM-SHA-256${iterations}:{b64(salt)}${b64(hashlib.sha256(client_key).digest())}:{b64(server_key)}"


def main() -> None:
    out = {k: v["value"] for k, v in json.load(sys.stdin).items()}
    rds, secrets = boto3.client("rds-data"), boto3.client("secretsmanager")
    target = {"resourceArn": out["db_cluster_arn"], "secretArn": out["db_master_secret_arn"], "database": out["db_name"]}

    def run(sql: str) -> None:
        for attempt in range(10):
            try:
                rds.execute_statement(**target, sql=sql)
                return
            except rds.exceptions.DatabaseResumingException:  # paused at 0 ACU: wait for it
                time.sleep(5 * (attempt + 1))
        raise TimeoutError("database did not resume")

    for sql in SCHEMA:
        run(sql)

    for role, secret_arn in out["db_role_secret_arns"].items():
        password = json.loads(secrets.get_secret_value(SecretId=secret_arn)["SecretString"])["password"]
        run(f"DO $$ BEGIN IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '{role}') "
            f"THEN CREATE ROLE {role}; END IF; END $$")
        run(f"ALTER ROLE {role} WITH LOGIN PASSWORD '{scram_verifier(password)}'")
        run(f"GRANT CONNECT ON DATABASE {out['db_name']} TO {role}")
        for sql in GRANTS[role]:
            run(sql)
        print(f"role {role}: ready")

    print("schema ready")


if __name__ == "__main__":
    main()
