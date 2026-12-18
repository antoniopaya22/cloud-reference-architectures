# syntax=docker/dockerfile:1
# One image for the three roles: `serve` (API), `work` (worker) and supercronic (scheduler).
FROM python:3.13-slim

# supercronic: cron for containers (runs as non-root, logs to stdout, no overlapping runs by default).
# Release binaries are checked against the SHA-256 digests published with v0.2.51.
ARG SUPERCRONIC_VERSION=v0.2.51
ARG TARGETARCH
ADD https://github.com/aptible/supercronic/releases/download/${SUPERCRONIC_VERSION}/supercronic-linux-${TARGETARCH} /usr/local/bin/supercronic
RUN set -eu; \
    case "${TARGETARCH}" in \
      amd64) sum=cc232108374e8e2b537045f2d5eaa1229f619db314c3ba6a14d38b35dc0aa123 ;; \
      arm64) sum=4ae22576a78223d8ccdf5f3b3660a5cbb5288416bf0ca96afc4a36d195932b94 ;; \
      *) echo "unsupported architecture ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    echo "${sum}  /usr/local/bin/supercronic" | sha256sum -c -; \
    chmod 0755 /usr/local/bin/supercronic

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

WORKDIR /app
COPY requirements.txt .
RUN pip install -r requirements.txt

COPY app.py .

# /results is the mount point of the results volume; a new named volume inherits this ownership.
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin app \
 && install -d -o 10001 -g 10001 -m 0750 /results
USER 10001

EXPOSE 8080
ENTRYPOINT ["python", "/app/app.py"]
CMD ["serve"]
