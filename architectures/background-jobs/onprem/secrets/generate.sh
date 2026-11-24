#!/bin/sh
# Creates every secret file this compose project needs. Passwords are random and kept if they already exist,
# so running it again never changes a password a data volume already uses. rabbitmq_definitions is rebuilt
# on every run (fresh salts, same passwords): it carries the broker topology and the users' password hashes.
#   JOB_DELIVERY_LIMIT=5 JOB_RETRY_MIN_MS=2000 JOB_RETRY_MAX_MS=60000 JOB_QUEUE_MAX_LENGTH=100000 ./secrets/generate.sh
set -eu
cd "$(dirname "$0")"
umask 077

delivery_limit="${JOB_DELIVERY_LIMIT:-5}"
retry_min_ms="${JOB_RETRY_MIN_MS:-2000}"
retry_max_ms="${JOB_RETRY_MAX_MS:-60000}"
max_length="${JOB_QUEUE_MAX_LENGTH:-100000}"

rand() { openssl rand -hex 32; }

new() { # new <file> <content>
  if [ -e "$1" ]; then echo "keep   $1"; else printf '%s\n' "$2" > "$1"; echo "create $1"; fi
}

new postgres_password            "$(rand)"
new db_api_password              "$(rand)"
new db_worker_password           "$(rand)"
new rabbitmq_producer_password   "$(rand)"
new rabbitmq_scheduler_password  "$(rand)"
new rabbitmq_worker_password     "$(rand)"
new rabbitmq_admin_password      "$(rand)"

# RabbitMQ password hash (rabbit_password_hashing_sha256): base64(salt || sha256(salt || password)),
# with a random 4-byte salt. Only openssl is needed.
hash() { # hash <password file>
  tmp="$(mktemp -d)"
  openssl rand 4 > "$tmp/salt"
  tr -d '\n' < "$1" > "$tmp/pw"
  cat "$tmp/salt" "$tmp/pw" | openssl dgst -sha256 -binary > "$tmp/digest"
  cat "$tmp/salt" "$tmp/digest" | openssl base64 -A
  rm -rf "$tmp"
}

user() { # user <name> <password file> <tags json>
  printf '    {"name": "%s", "password_hash": "%s", "hashing_algorithm": "rabbit_password_hashing_sha256", "tags": %s}' \
    "$1" "$(hash "$2")" "$3"
}

# Least privilege, as RabbitMQ regexes over resource names (configure / write / read):
#   producer, scheduler: publish to the "jobs" exchange, nothing else (no declare, no consume)
#   worker:              consume from the "jobs" queue, nothing else (ack/nack need no extra permission)
#   admin:               everything in the vhost, for the management API or rabbitmqadmin if you add them
cat > rabbitmq_definitions <<JSON
{
  "users": [
$(user producer rabbitmq_producer_password '[]'),
$(user scheduler rabbitmq_scheduler_password '[]'),
$(user worker rabbitmq_worker_password '[]'),
$(user admin rabbitmq_admin_password '["administrator"]')
  ],
  "vhosts": [
    {"name": "jobs", "metadata": {"description": "background jobs", "default_queue_type": "quorum"}}
  ],
  "permissions": [
    {"user": "producer",  "vhost": "jobs", "configure": "^$", "write": "^jobs\$", "read": "^$"},
    {"user": "scheduler", "vhost": "jobs", "configure": "^$", "write": "^jobs\$", "read": "^$"},
    {"user": "worker",    "vhost": "jobs", "configure": "^$", "write": "^$",      "read": "^jobs\$"},
    {"user": "admin",     "vhost": "jobs", "configure": ".*", "write": ".*",      "read": ".*"}
  ],
  "exchanges": [
    {"name": "jobs",     "vhost": "jobs", "type": "direct", "durable": true, "auto_delete": false, "internal": false, "arguments": {}},
    {"name": "jobs.dlx", "vhost": "jobs", "type": "fanout", "durable": true, "auto_delete": false, "internal": true,  "arguments": {}}
  ],
  "queues": [
    {"name": "jobs",     "vhost": "jobs", "durable": true, "auto_delete": false, "arguments": {"x-queue-type": "quorum"}},
    {"name": "jobs.dlq", "vhost": "jobs", "durable": true, "auto_delete": false, "arguments": {"x-queue-type": "quorum"}}
  ],
  "bindings": [
    {"source": "jobs",     "vhost": "jobs", "destination": "jobs",     "destination_type": "queue", "routing_key": "jobs", "arguments": {}},
    {"source": "jobs.dlx", "vhost": "jobs", "destination": "jobs.dlq", "destination_type": "queue", "routing_key": "",     "arguments": {}}
  ],
  "policies": [
    {"vhost": "jobs", "name": "jobs-retry-then-dlq", "pattern": "^jobs\$", "apply-to": "quorum_queues", "priority": 10,
     "definition": {"delivery-limit": ${delivery_limit},
                    "delayed-retry-type": "failed", "delayed-retry-min": ${retry_min_ms}, "delayed-retry-max": ${retry_max_ms},
                    "dead-letter-exchange": "jobs.dlx", "dead-letter-strategy": "at-least-once",
                    "overflow": "reject-publish", "max-length": ${max_length}}}
  ]
}
JSON
echo "write  rabbitmq_definitions (delivery limit ${delivery_limit}, retry ${retry_min_ms}-${retry_max_ms} ms, max length ${max_length})"

# Containers run as their own non-root users and read these through bind mounts.
chmod 0644 postgres_password db_api_password db_worker_password rabbitmq_producer_password \
  rabbitmq_scheduler_password rabbitmq_worker_password rabbitmq_admin_password rabbitmq_definitions
