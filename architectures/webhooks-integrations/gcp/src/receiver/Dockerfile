# Built and deployed with: gcloud run deploy <receiver_service> --source src/receiver --region <region>
FROM python:3.13-slim
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY main.py .
USER 65532:65532
# One process, several threads: the work is I/O (Secret Manager, Firestore, Pub/Sub).
CMD exec gunicorn --bind ":${PORT:-8080}" --workers 1 --threads 8 --timeout 0 main:app
