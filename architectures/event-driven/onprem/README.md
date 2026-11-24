# Event-driven architecture on a single host

> **Scope.** This compose file is the *minimum* option of the case ("Polled outbox and managed bus"): one host,
> PostgreSQL, a relay that polls the outbox, single-broker Kafka in KRaft mode and the consumers as containers.
> The larger on-premises options in the case README (Debezium on the WAL, three brokers with Strimzi, Apicurio
> Registry, Kafka Connect into ClickHouse, Kubernetes) keep the same topics, envelope and consumer groups.

The orders service writes the order and its event to PostgreSQL in one transaction. A relay publishes the outbox
to Kafka, keyed by order id. Billing, notifications and analytics are three consumer groups on the same topic:
each one keeps its own offsets, retries, dead-letter topic and database schema, so a slow or broken consumer
never holds up the others. Every component has its own PostgreSQL role and Kafka user. Kafka denies anything an
ACL does not allow.

```
client ──HTTP (127.0.0.1)──▶ orders ──one transaction──▶ PostgreSQL: sales.orders + sales.outbox
                                                                  │ SELECT … FOR UPDATE SKIP LOCKED
                                                                  ▼
                                                     relay ──key = order_id, idempotent, acks=all──▶ Kafka (KRaft, 1 broker)
                                                                                     topic orders.events (6 partitions)
                          ┌──────────────────────────────────────┬───────────────────┴──────────────────┐
                          ▼ group billing                        ▼ group notifications                  ▼ group analytics
                 billing.charges                         email via SMTP                       analytics.order_events
                 (+ billing.processed_events)            (+ notifications.processed_events)   (+ analytics.processed_events)
                          │ after 5 attempts                     │                                      │
                          ▼                                      ▼                                      ▼
                 orders.events.billing.dlq          orders.events.notifications.dlq          orders.events.analytics.dlq
                          └──────────────────────────────────────┴──────────────▶ dlq-watch ──▶ ERROR log + webhook
   network "edge": orders (published on loopback), notifications (SMTP out), dlq-watch (webhook out), UI, Mailpit
   network "data" (internal): PostgreSQL     network "bus" (internal): Kafka
```

## What gets created

| File | Purpose |
|---|---|
| `docker-compose.yml` | Services `orders`, `relay`, `billing`, `notifications`, `analytics`, `dlq-watch`, `postgres`, `kafka`, `kafka-init` (one-shot), `kafka-ui` (profile `ui`), `mailpit` (profile `mail`); networks `edge`, internal `data` and `bus`; volumes `postgres-data`, `kafka-data`; file-based secrets |
| `app/orders.py` | `POST /orders` (validated JSON) inserts the order and the outbox row in one transaction; `GET /healthz` |
| `app/relay.py` | Locks up to 100 unpublished rows (`FOR UPDATE SKIP LOCKED`), produces them, waits for every ack, marks them `published_at`, commits; rolls back if Kafka does not confirm |
| `app/consumer.py` | One script for the three groups (`CONSUMER=…`): dedup row + side effect in one transaction, manual offset commit, retries with backoff, its own DLQ; `--redrive` reprocesses the DLQ |
| `app/dlq_watch.py` | Reads the three DLQ topics in its own group and raises one alert per dead-lettered event |
| `app/common.py`, `app/Dockerfile` | Secrets from files, Kafka client settings, heartbeat; one `python:3.13-slim` image running as UID 10001 |
| `postgres/initdb/10-schema.sh` | On first start: database `app`, roles `orders`, `relay`, `billing`, `notifications`, `analytics`, the outbox schema and one schema per consumer, with grants |
| `kafka/init.sh` | Topics `orders.events` (6 partitions, 7 days) and `orders.events.<consumer>.dlq` (30 days); ACLs per user |
| `secrets/generate.sh` | Random passwords (keeps existing ones), the broker JAAS file and the admin client properties |
| `secrets/*.example` | Shape of each kind of secret file; the real files are git-ignored by `secrets/.gitignore` |
| `.env.example` | Non-secret settings: project, Kafka cluster id, partitions, ports, SMTP, alert webhook |

## Choices

- **Transactional outbox, polled.** The orders service never talks to Kafka. The event is a row written in
  the same transaction as the order, so it is published if and only if the order commits. The relay polls
  every second. `FOR UPDATE SKIP LOCKED` lets a second relay run without blocking or double-publishing, and
  marking rows only after Kafka acknowledges means a crash in between publishes the batch again: delivery is
  at least once. Debezium on the WAL (the CDC option) removes the polling and the load on the table, but you
  then have a replication slot to look after. Published rows stay in the table. Purge them with a scheduled
  `DELETE FROM sales.outbox WHERE published_at < now() - interval '7 days'` run as the `postgres` user.
- **Event envelope, versioned.** Every message is
  `{"id", "type": "order.created", "version": 1, "source": "orders", "occurred_at", "key", "data": {"order_id",
  "customer_id", "amount_cents", "currency"}}`, with `id`, `type` and `version` also in Kafka headers. Adding
  optional fields keeps `version`. A breaking change becomes `version: 2`, published alongside v1 until every
  consumer has moved. Consumers skip event types they do not know. They send versions they do not support to
  their DLQ, so nothing is silently misread. A schema registry (Apicurio or Karapace, both open source) is the
  next step once several teams publish. Here the contract is the envelope above and the table definitions.
- **Idempotent consumers. The dedup key is the envelope `id`** (the outbox `event_id`), never the Kafka offset,
  which changes when the relay publishes the same row again. Each consumer inserts the id into its own
  `processed_events` table with `ON CONFLICT DO NOTHING`. The side effect runs in the same transaction (billing:
  a `charges` row; analytics: an `order_events` row). If the id is already there, the message is a no-op.
  Notifications marks the event and then sends the email inside that transaction. A failed send rolls back the
  mark. A crash after the send but before the commit can send the email twice, which is the accepted
  at-least-once cost.
- **Per-order ordering, not global.** The relay uses the order id as the message key, so all events of one
  order land in one partition and keep their order. The idempotent producer preserves that order across
  retries. Consumers handle one message at a time per partition, and retry it before moving on. Raise
  `EVENTS_PARTITIONS` before you need more parallelism, because adding partitions later changes which partition
  a key maps to.
- **One DLQ per consumer, not per bus.** After `MAX_ATTEMPTS` (5, exponential backoff capped at 30 s), the
  consumer copies the message to `orders.events.<consumer>.dlq` with `error` and `consumer` headers, then commits.
  Only that consumer's partition paused while it retried. The other groups never noticed.
  `docker compose run --rm billing python consumer.py --redrive` reprocesses billing's DLQ in its own group and
  stops at the first message that still fails.
- **DLQ alarm.** `dlq-watch` reads the three DLQ topics in its own consumer group. Each new dead-lettered event
  produces an `ERROR` log line and, with `ALERT_WEBHOOK_URL` (https only), a JSON POST that Slack, Teams or an
  Alertmanager receiver can take. With Prometheus, alert on consumer-group lag and on DLQ end offsets
  (kafka-exporter) instead.
- **Catching up is automatic, replay is one command.** A consumer that was down resumes from its committed
  offset while the 7-day retention lasts. To reprocess history, stop the consumer and run
  `kafka-consumer-groups.sh --reset-offsets --to-datetime … --group billing --execute`. Deduplication makes
  that safe.
- **Least privilege, in two places.** PostgreSQL: `orders` may only `INSERT` into `orders` and `outbox`.
  `relay` may only `SELECT` the outbox and `UPDATE` its `published_at` column. Each consumer may only read and
  insert in its own schema. Every table is owned by `postgres`, so no component can drop or alter it. Kafka:
  SASL/PLAIN users and `StandardAuthorizer` with `allow.everyone.if.no.acl.found=false`. The relay may only
  write `orders.events`. Each consumer may read it, use groups named after itself, and write and read its own
  DLQ. `dlqwatch` may only read the DLQs. `ui` may only read and describe. Auto topic creation is off.
- **Kafka in KRaft mode, one broker, `apache/kafka`.** It is the official Apache image and needs no ZooKeeper.
  Redpanda would start faster and use less memory, but the case is about Kafka semantics, and the larger
  options run Apache Kafka (Strimzi). A single broker means replication factor 1: losing the disk loses
  unconsumed events (the outbox still holds every event, so you can republish with
  `UPDATE sales.outbox SET published_at = NULL WHERE created_at > …` and consumers deduplicate). Use three
  brokers when you need availability.
- **The controller listener is loopback only.** In combined mode the broker reaches its own controller on
  `127.0.0.1:9093` over PLAINTEXT. The principal on that connection is `ANONYMOUS`, so it is a super user.
  Nothing outside the container can connect to that listener.
- **Encryption.** Nothing leaves the host. PostgreSQL and Kafka sit on internal bridge networks with no
  published port and no route out, and SASL/PLAIN sends passwords on that private network. Before you split
  the services across hosts, switch the listener to `SASL_SSL` and PostgreSQL to `hostssl`. Encrypt the host
  disk (LUKS) for data at rest. Kafka and PostgreSQL volumes are not encrypted by Docker.
- **Analytics into PostgreSQL, not ClickHouse via Kafka Connect.** The diagram's analytics consumer is Kafka
  Connect loading ClickHouse. On one small host, a JVM Connect worker plus ClickHouse would double the memory
  footprint for a sample. The analytics consumer is the same consumer script writing `analytics.order_events`
  in its own schema. Swap it for the ClickHouse Kafka connector (with `orders.events` as the source topic and
  the event id as the ReplacingMergeTree key) when you add the warehouse.
- **Email through SMTP.** With `SMTP_HOST` empty the email is only logged. Point it at your relay (Postfix,
  or your provider's SMTP endpoint, with STARTTLS). The `mail` profile starts Mailpit, which catches the
  messages for development.
- **Docker secrets as files, not environment variables.** Each service gets only its own secrets, mounted as
  `/run/secrets/db_password` and `/run/secrets/kafka_password`, so the code is identical for every component.
  The broker reads its users from a JAAS file that is itself a secret, generated from the password files.
  Kafka UI has no file support, so a two-line wrapper loads its password into the process environment.
- **Hardening by default.** `no-new-privileges`, all capabilities dropped, read-only root filesystems and a
  non-root user for every Python component, CPU and memory limits, rotated local logs. Ports are published on
  `127.0.0.1` only. Put the TLS proxy from `web-app/onprem` in front of `orders` to expose it.
- **Left out:** backups (`pg_dump` or pgBackRest off-host is the important one, because the outbox makes
  PostgreSQL the source of truth for events), monitoring (kafka-exporter and postgres-exporter for Prometheus),
  a schema registry, TLS between hosts, and high availability. A single host is a single point of failure: use
  the Kubernetes option (Strimzi, CloudNativePG, KEDA) or the cloud stacks for that.

## What drives the cost

One machine. 2 vCPU and 4 GB RAM are comfortable: Kafka is capped at 1 GB (512 MB heap), PostgreSQL at 1 GB,
and each Python container at 192 MB. Kafka UI adds 512 MB. Disk is the PostgreSQL volume plus Kafka retention
(7 days of events, 30 days of DLQ), plus backups. The rest is operations time: patching, watching consumer lag
and DLQ alerts, and restoring backups.

## Deploy

Prerequisites: a Linux host with Docker Engine and the Compose plugin (v2.24+), and `openssl`.

```bash
cp .env.example .env              # set PROJECT, a new KAFKA_CLUSTER_ID, SMTP and the alert webhook
./secrets/generate.sh             # random values in ./secrets (git-ignored)
docker compose up -d --build --wait
docker compose --profile ui up -d     # optional: Kafka UI (read-only) at http://127.0.0.1:8080
docker compose --profile mail up -d   # optional: Mailpit at http://127.0.0.1:8025 (set SMTP_HOST=mailpit SMTP_PORT=1025 SMTP_STARTTLS=false)

curl -s -X POST http://127.0.0.1:8000/orders -H 'content-type: application/json' \
  -d '{"customer_id":"c-1","amount_cents":1999,"currency":"EUR"}'
docker compose logs -f relay billing notifications analytics
```

Operations:

```bash
docker compose run --rm billing python consumer.py --redrive          # reprocess billing's DLQ
docker compose exec kafka /opt/kafka/bin/kafka-consumer-groups.sh --bootstrap-server kafka:9092 \
  --command-config /run/secrets/kafka_admin_client --describe --all-groups   # lag per group
```

Update the code with `docker compose up -d --build`. The data stores are not restarted.

## Checks

```bash
docker compose config -q                              # syntax and interpolation
docker compose --profile ui --profile mail config -q
```

The stack was started from a scratch copy with both profiles. Every service reported healthy. An order posted to
`/orders` was published by the relay and processed once by each consumer: one row in `billing.charges`, one in
`analytics.order_events`, and one email in Mailpit. Forcing the relay to publish the same outbox row again was
logged as `duplicate … ignored` by all three consumers. A hand-produced `version: 2` event went to the three DLQ
topics, raised three `dlq-watch` alerts, and `--redrive` left it in place. The `relay` role was refused `DELETE`
on the outbox. The `billing` Kafka user was refused writes to `orders.events`. Kafka UI listed the four topics
with its read-only user.
