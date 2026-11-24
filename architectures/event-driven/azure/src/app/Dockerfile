# One image, three entry points: orders.py (service), relay.py (scheduled job), migrate.py (manual job).
FROM python:3.13-slim

WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY *.py schema.sql ./

USER 10001
EXPOSE 8080
CMD ["python", "orders.py"]
