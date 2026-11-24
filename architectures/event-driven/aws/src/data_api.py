"""Tiny wrapper over the RDS Data API: one transaction, named parameters, JSON rows."""

import json
import os
import time
from contextlib import contextmanager

import boto3

RDS = boto3.client("rds-data")
CLUSTER = {"resourceArn": os.environ["CLUSTER_ARN"], "secretArn": os.environ["SECRET_ARN"]}
DATABASE = os.environ["DB_NAME"]


def param(name: str, value, hint: str | None = None) -> dict:
    """Data API parameter: str → stringValue (with an optional typeHint such as UUID or JSON), int → longValue."""
    p = {"name": name, "value": {"longValue": value} if isinstance(value, int) else {"stringValue": value}}
    if hint:
        p["typeHint"] = hint
    return p


@contextmanager
def transaction():
    """Yields execute(sql, params) -> rows; commits on success, rolls back on any error."""
    tx = _begin()

    def execute(sql: str, params: list | None = None) -> list[dict]:
        out = RDS.execute_statement(
            **CLUSTER, database=DATABASE, transactionId=tx, sql=sql,
            parameters=params or [], formatRecordsAs="JSON",
        )
        return json.loads(out.get("formattedRecords") or "[]")

    try:
        yield execute
    except Exception:
        RDS.rollback_transaction(**CLUSTER, transactionId=tx)
        raise
    RDS.commit_transaction(**CLUSTER, transactionId=tx)


def _begin() -> str:
    # A cluster paused at 0 ACU answers DatabaseResumingException for a few seconds while it wakes up.
    for attempt in range(6):
        try:
            return RDS.begin_transaction(**CLUSTER, database=DATABASE)["transactionId"]
        except RDS.exceptions.DatabaseResumingException:
            time.sleep(2 * (attempt + 1))
    raise TimeoutError("database did not resume")
