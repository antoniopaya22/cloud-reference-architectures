# syntax=docker/dockerfile:1
# One small image for every component; the compose service picks the script
# (receiver.py, worker.py, or mock_target.py for the smoke test).
FROM python:3.13-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

WORKDIR /app
COPY requirements.txt .
RUN pip install -r requirements.txt

COPY *.py ./

RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin app
USER 10001

EXPOSE 8080
ENTRYPOINT ["python"]
CMD ["receiver.py"]
