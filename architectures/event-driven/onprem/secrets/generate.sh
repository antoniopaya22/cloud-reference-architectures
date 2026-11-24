#!/bin/sh
# Creates every secret file this compose project needs, with random values. Existing files are kept,
# so running it again never changes a password a data volume already uses.
set -eu
cd "$(dirname "$0")"
umask 077

rand() { openssl rand -hex 32; }

new() { # new <file>
  if [ -e "$1" ]; then echo "keep   $1"; else rand > "$1"; echo "create $1"; fi
}

# PostgreSQL: the superuser and one role per component.
new postgres_password
for c in orders relay billing notifications analytics; do new "${c}_db_password"; done

# Kafka (SASL/PLAIN): the admin and one user per component.
for u in admin relay billing notifications analytics dlqwatch ui; do new "kafka_${u}_password"; done

# The broker's JAAS file lists every user; rebuild it from the password files.
{
  echo 'KafkaServer {'
  echo '  org.apache.kafka.common.security.plain.PlainLoginModule required'
  echo "  username=\"admin\" password=\"$(cat kafka_admin_password)\""
  for u in admin relay billing notifications analytics dlqwatch ui; do
    echo "  user_${u}=\"$(cat "kafka_${u}_password")\""
  done
  echo '  ;'
  echo '};'
} > kafka_jaas
echo "write  kafka_jaas"

# Client settings for the admin tools (topic/ACL init, healthcheck).
cat > kafka_admin_client <<PROPS
security.protocol=SASL_PLAINTEXT
sasl.mechanism=PLAIN
sasl.jaas.config=org.apache.kafka.common.security.plain.PlainLoginModule required username="admin" password="$(cat kafka_admin_password)";
PROPS
echo "write  kafka_admin_client"

# Containers run as their own non-root users and read these through bind mounts.
chmod 0644 ./*_password kafka_jaas kafka_admin_client
