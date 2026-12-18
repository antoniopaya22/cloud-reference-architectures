"""Migrations: creates the tables and one restricted PostgreSQL role per component, mapped to its Entra identity.

Runs as the server's Entra administrator (the migrate job's identity). Safe to run after every deploy.
"""

import os
from pathlib import Path

from psycopg import sql

from db import connect

ORDERS_ROLE, RELAY_ROLE = os.environ["ORDERS_ROLE"], os.environ["RELAY_ROLE"]

GRANTS = [
    "GRANT CONNECT ON DATABASE {db} TO {orders}, {relay}",
    "GRANT USAGE ON SCHEMA public TO {orders}, {relay}",
    "GRANT INSERT ON orders, outbox TO {orders}",  # write only: no reads, no updates
    "GRANT USAGE ON SEQUENCE outbox_id_seq TO {orders}",
    "GRANT SELECT, DELETE, UPDATE (published_at) ON outbox TO {relay}",  # nothing on orders
]


def ensure_principal(conn, role: str, object_id: str) -> None:
    if not conn.execute("SELECT 1 FROM pg_roles WHERE rolname = %s", (role,)).fetchone():
        conn.execute("SELECT * FROM pgaadauth_create_principal_with_oid(%s, %s, 'service', false, false)", (role, object_id))


def main() -> None:
    with connect("postgres") as conn:  # Entra principals are created from the postgres database
        ensure_principal(conn, ORDERS_ROLE, os.environ["ORDERS_OID"])
        ensure_principal(conn, RELAY_ROLE, os.environ["RELAY_OID"])

    names = {"db": os.environ["PGDATABASE"], "orders": ORDERS_ROLE, "relay": RELAY_ROLE}
    with connect() as conn, conn.transaction():
        conn.execute(Path(__file__).with_name("schema.sql").read_text())
        for grant in GRANTS:
            conn.execute(sql.SQL(grant).format(**{k: sql.Identifier(v) for k, v in names.items()}))
    print("migrations applied")


if __name__ == "__main__":
    main()
