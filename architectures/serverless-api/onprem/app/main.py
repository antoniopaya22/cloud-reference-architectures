"""Minimal items API for Knative Serving or docker compose, backed by PostgreSQL.

Connection settings come from the standard libpq variables (PGHOST, PGPORT, PGDATABASE, PGUSER,
PGPASSWORD, PGSSLMODE, PGSSLROOTCERT), so nothing here knows where the database or its password lives.
"""

import json
import logging
import sys
import uuid
from contextlib import asynccontextmanager

from fastapi import FastAPI, HTTPException, Request, Response
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from psycopg.rows import dict_row
from psycopg_pool import ConnectionPool
from pydantic import BaseModel, field_validator
from starlette.exceptions import HTTPException as StarletteHTTPException


class JsonFormatter(logging.Formatter):
    def format(self, record: logging.LogRecord) -> str:
        return json.dumps({"severity": record.levelname, "logger": record.name, "message": record.getMessage()})


handler = logging.StreamHandler(sys.stdout)
handler.setFormatter(JsonFormatter())
logging.basicConfig(level=logging.INFO, handlers=[handler])
log = logging.getLogger("items")

# Empty conninfo: libpq reads PG* environment variables.
pool = ConnectionPool(conninfo="", min_size=1, max_size=5, open=False, kwargs={"row_factory": dict_row})

SCHEMA = """
CREATE TABLE IF NOT EXISTS items (
    id         uuid PRIMARY KEY,
    name       text NOT NULL CHECK (length(name) BETWEEN 1 AND 200),
    created_at timestamptz NOT NULL DEFAULT now()
)
"""


@asynccontextmanager
async def lifespan(_app: FastAPI):
    pool.open(wait=True, timeout=30)
    with pool.connection() as conn:
        conn.execute(SCHEMA)
    yield
    pool.close()


app = FastAPI(title="items", lifespan=lifespan, docs_url=None, redoc_url=None)


# Same error shape as the cloud versions: {"error": "..."} with 400 / 404.
@app.exception_handler(RequestValidationError)
async def bad_request(_request: Request, exc: RequestValidationError) -> JSONResponse:
    not_json = any(e.get("type") == "json_invalid" or e.get("loc") == ("body",) for e in exc.errors())
    return JSONResponse(status_code=400, content={"error": "body must be JSON" if not_json else "name is required"})


@app.exception_handler(StarletteHTTPException)
async def http_error(_request: Request, exc: StarletteHTTPException) -> JSONResponse:
    return JSONResponse(status_code=exc.status_code, content={"error": str(exc.detail).lower()})


class NewItem(BaseModel):
    name: str

    @field_validator("name")
    @classmethod
    def not_blank(cls, value: str) -> str:
        value = value.strip()
        if not value:
            raise ValueError("name is required")
        return value[:200]


@app.get("/healthz", include_in_schema=False)
def healthz() -> Response:
    return Response(status_code=204)


@app.get("/items")
def list_items() -> list[dict]:
    with pool.connection() as conn:
        rows = conn.execute("SELECT id::text, name FROM items ORDER BY created_at DESC LIMIT 50").fetchall()
    return rows


@app.post("/items", status_code=201)
def create_item(item: NewItem) -> dict:
    new = {"id": str(uuid.uuid4()), "name": item.name}
    with pool.connection() as conn:
        conn.execute("INSERT INTO items (id, name) VALUES (%(id)s, %(name)s)", new)
    log.info("item created %s", new["id"])
    return new


@app.get("/items/{item_id}")
def get_item(item_id: str) -> dict:
    try:
        key = uuid.UUID(item_id)
    except ValueError:
        raise HTTPException(status_code=404, detail="not found") from None
    with pool.connection() as conn:
        row = conn.execute("SELECT id::text, name FROM items WHERE id = %s", (key,)).fetchone()
    if row is None:
        raise HTTPException(status_code=404, detail="not found")
    return row
