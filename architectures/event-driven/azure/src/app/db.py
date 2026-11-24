"""PostgreSQL connections with an Entra ID token as the password: no stored credential anywhere.

Host, user, database and TLS settings come from the standard PG* environment variables.
"""

import os

import psycopg
from azure.identity import ManagedIdentityCredential

_credential = ManagedIdentityCredential(client_id=os.environ["AZURE_CLIENT_ID"])
_SCOPE = "https://ossrdbms-aad.database.windows.net/.default"


def connect(dbname: str | None = None) -> psycopg.Connection:
    """Autocommit connection: callers open explicit transactions with conn.transaction()."""
    token = _credential.get_token(_SCOPE).token  # cached and refreshed by azure-identity
    return psycopg.connect(dbname=dbname or os.environ["PGDATABASE"], password=token, autocommit=True)
