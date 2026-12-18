"""Applies schema.sql through the RDS Data API with the RDS-managed master secret.

Usage: python3 bootstrap.py <db_cluster_arn> <db_master_secret_arn>   (terraform output gives both)
Needs boto3 and credentials allowed to call rds-data:ExecuteStatement and read the secret.
"""

import pathlib
import sys
import time

import boto3

cluster_arn, secret_arn = sys.argv[1], sys.argv[2]
client = boto3.client("rds-data", region_name=cluster_arn.split(":")[3])


def run(sql: str) -> None:
    for attempt in range(10):  # a paused Serverless v2 cluster takes a few seconds to resume
        try:
            client.execute_statement(resourceArn=cluster_arn, secretArn=secret_arn, database="rag", sql=sql)
            return
        except client.exceptions.DatabaseResumingException:
            time.sleep(5 * (attempt + 1))
    raise SystemExit("database did not resume")


statement: list[str] = []
for line in (pathlib.Path(__file__).parent / "schema.sql").read_text().splitlines():
    if not line.strip() or line.lstrip().startswith("--"):
        continue
    statement.append(line)
    if line.rstrip().endswith(";"):
        run("\n".join(statement))
        print("ok:", statement[0][:70])
        statement = []
