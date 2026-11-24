"""Pieces every component shares: secrets read from files, the database, the Kafka client and a heartbeat."""

import logging
import os
import pathlib

import psycopg

logging.basicConfig(
    level=os.environ.get("LOG_LEVEL", "INFO"),
    format="%(asctime)s %(name)s %(levelname)s %(message)s",
)

TOPIC = os.environ.get("TOPIC", "orders.events")
HEARTBEAT = pathlib.Path("/tmp/heartbeat")  # the compose healthcheck fails when this file goes stale


def secret(name: str) -> str:
    """Docker secrets are files under /run/secrets; nothing secret travels in the environment."""
    return pathlib.Path("/run/secrets", name).read_text(encoding="utf-8").strip()


def db() -> psycopg.Connection:
    """Autocommit connection: every unit of work opens an explicit `with conn.transaction()` block."""
    return psycopg.connect(
        host=os.environ.get("DB_HOST", "postgres"),
        dbname=os.environ.get("DB_NAME", "app"),
        user=os.environ["DB_USER"],
        password=secret("db_password"),
        autocommit=True,
        connect_timeout=5,
    )


def kafka_config(**extra: object) -> dict:
    """Each component authenticates as its own Kafka user; ACLs limit it to its topics and group."""
    return {
        "bootstrap.servers": os.environ.get("KAFKA_BOOTSTRAP", "kafka:9092"),
        "security.protocol": "SASL_PLAINTEXT",
        "sasl.mechanism": "PLAIN",
        "sasl.username": os.environ["KAFKA_USER"],
        "sasl.password": secret("kafka_password"),
        **extra,
    }


def beat() -> None:
    HEARTBEAT.touch()
