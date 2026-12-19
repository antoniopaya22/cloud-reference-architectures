# Standard library only: no dependencies to install or patch beyond the base image.
FROM python:3.13-slim
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin forms \
 && mkdir -p /data/submissions && chown 10001:10001 /data/submissions && chmod 0750 /data/submissions
WORKDIR /app
COPY form.py app.py ./
USER 10001
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=3s CMD ["python", "-c", "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8080/healthz', timeout=2)"]
CMD ["python", "app.py"]
