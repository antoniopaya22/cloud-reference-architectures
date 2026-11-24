# syntax=docker/dockerfile:1
FROM python:3.13-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    OTEL_SERVICE_NAME=rag-ingest

WORKDIR /app
COPY requirements.txt .
RUN pip install -r requirements.txt

COPY ingest.py .

RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin app
USER 10001

# The ingestion job passes "run", the index setup job "create-index".
ENTRYPOINT ["python", "ingest.py"]
CMD ["run"]
