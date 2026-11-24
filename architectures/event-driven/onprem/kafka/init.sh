#!/bin/bash
# One-shot: creates the topics and the ACLs of every component. Safe to run again (idempotent).
set -euo pipefail

bin=/opt/kafka/bin
admin=(--bootstrap-server kafka:9092 --command-config /run/secrets/kafka_admin_client)
day=$((24 * 3600 * 1000))

topic() { # topic <name> <partitions> <retention-days>
  "$bin/kafka-topics.sh" "${admin[@]}" --create --if-not-exists --topic "$1" \
    --partitions "$2" --replication-factor 1 --config "retention.ms=$(($3 * day))"
  echo "topic $1"
}

acl() { # acl <user> <kafka-acls arguments…>
  "$bin/kafka-acls.sh" "${admin[@]}" --add --allow-principal "User:$1" "${@:2}" >/dev/null
}

# Events: the order id is the key, so one order's events share a partition and keep their order.
topic orders.events "${EVENTS_PARTITIONS:-6}" "${EVENTS_RETENTION_DAYS:-7}"

# The relay only writes the events topic (Write also covers the idempotent producer).
acl relay --operation Write --operation Describe --topic orders.events

for c in billing notifications analytics; do
  topic "orders.events.$c.dlq" 1 "${DLQ_RETENTION_DAYS:-30}"
  # Read the events, use groups "<c>" and "<c>-redrive", write and redrive its own DLQ: nothing else.
  acl "$c" --operation Read --operation Describe --topic orders.events
  acl "$c" --operation Read --resource-pattern-type prefixed --group "$c"
  acl "$c" --operation Write --operation Read --operation Describe --topic "orders.events.$c.dlq"
  acl dlqwatch --operation Read --operation Describe --topic "orders.events.$c.dlq"
done
acl dlqwatch --operation Read --group dlqwatch

# Kafka UI (profile "ui"): look, don't touch.
acl ui --operation Read --operation Describe --operation DescribeConfigs --topic '*'
acl ui --operation Describe --group '*'
acl ui --operation Describe --operation DescribeConfigs --cluster

echo "topics and ACLs ready"
