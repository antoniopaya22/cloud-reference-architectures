"""Helpers shared by the receiver and the worker: JSON logs, Docker secrets and a tiny connection pool."""

import json
import os
import pathlib
import queue
import sys
import time
from contextlib import contextmanager

import psycopg


def log(message: str, **fields: object) -> None:
    """One JSON line per event. Identifiers only: never webhook bodies or secrets."""
    print(json.dumps({"ts": round(time.time(), 3), "message": message, **fields}, default=str), file=sys.stdout, flush=True)


def secret(name: str) -> str:
    """Value of a Docker secret whose path is in <name>_FILE."""
    return pathlib.Path(os.environ[f"{name}_FILE"]).read_text().strip()


def env_int(name: str, default: int) -> int:
    return int(os.environ.get(name) or default)


def env_float(name: str, default: float) -> float:
    return float(os.environ.get(name) or default)


def connect() -> psycopg.Connection:
    return psycopg.connect(
        host=os.environ["DB_HOST"], dbname=os.environ["DB_NAME"], user=os.environ["DB_USER"],
        password=secret("DB_PASSWORD"), connect_timeout=5, autocommit=True,
        application_name=os.environ.get("DB_USER", "app"),
    )


class Pool:
    """A handful of reusable autocommit connections, so a webhook does not pay a new login every time."""

    def __init__(self, size: int) -> None:
        self._idle: queue.LifoQueue = queue.LifoQueue(maxsize=size)

    @contextmanager
    def connection(self):
        try:
            conn = self._idle.get_nowait()
        except queue.Empty:
            conn = connect()
        try:
            yield conn
        except psycopg.Error:
            conn.close()  # possibly broken: do not hand it out again
            raise
        else:
            try:
                self._idle.put_nowait(conn)
            except queue.Full:
                conn.close()
