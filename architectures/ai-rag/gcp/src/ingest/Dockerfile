FROM python:3.13-slim
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY main.py .
USER 65532:65532
# The workflow passes --object/--event; with no arguments the job re-indexes the whole bucket.
ENTRYPOINT ["python", "main.py"]
