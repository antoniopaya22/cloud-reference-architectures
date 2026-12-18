#!/bin/sh
# Langfuse reads no *_FILE variables: load the Docker secrets mounted into this container into its
# environment, then hand over to the image's own entrypoint (the command is the image's entrypoint script).
set -eu
s() { cat "/run/secrets/$1"; }
has() { [ -r "/run/secrets/$1" ]; }

export DATABASE_URL="postgresql://langfuse:$(s langfuse_db_password)@postgres:5432/langfuse"
export SALT="$(s langfuse_salt)"
export ENCRYPTION_KEY="$(s langfuse_encryption_key)"
export CLICKHOUSE_PASSWORD="$(s clickhouse_password)"
export REDIS_AUTH="$(s valkey_password)"
export LANGFUSE_S3_EVENT_UPLOAD_ACCESS_KEY_ID="$(s s3_access_key)"
export LANGFUSE_S3_EVENT_UPLOAD_SECRET_ACCESS_KEY="$(s s3_secret_key)"

if has langfuse_nextauth_secret; then # web only
  export NEXTAUTH_SECRET="$(s langfuse_nextauth_secret)"
  export LANGFUSE_INIT_PROJECT_PUBLIC_KEY="$(s langfuse_public_key)"
  export LANGFUSE_INIT_PROJECT_SECRET_KEY="$(s langfuse_secret_key)"
  export LANGFUSE_INIT_USER_PASSWORD="$(s langfuse_admin_password)"
fi

exec dumb-init -- "$@"
